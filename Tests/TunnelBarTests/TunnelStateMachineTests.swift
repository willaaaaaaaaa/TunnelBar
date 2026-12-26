import AppKit
import Foundation
import os
import XCTest
@testable import TunnelBar

private final class FakeClock: Sendable {
    private let current: OSAllocatedUnfairLock<Date>

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = OSAllocatedUnfairLock(initialState: start)
    }

    func now() -> Date {
        current.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private final class MockSSHProcessHandle: SSHProcessHandle, Sendable {
    private struct State {
        var hasExited = false
        var exitCode: Int32?
        var waiters: [CheckedContinuation<Int32, Never>] = []
        var sigtermCount = 0
        var sigkillCount = 0
        var drainStartedCount = 0
        var blockDrain = false
        var drainReleaseWaiters: [CheckedContinuation<Void, Never>] = []
    }

    let pid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch
    let stderrBuffer: StderrRingBuffer
    let onStderrText: @Sendable (String) -> Void
    private let state: OSAllocatedUnfairLock<State>

    var hasExited: Bool { state.withLock { $0.hasExited } }
    var exitCode: Int32? { state.withLock { $0.exitCode } }
    var sigtermCount: Int { state.withLock { $0.sigtermCount } }
    var drainStartedCount: Int { state.withLock { $0.drainStartedCount } }

    init(
        pid: pid_t,
        stderrBuffer: StderrRingBuffer,
        onStderrText: @escaping @Sendable (String) -> Void,
        blockDrain: Bool = false
    ) {
        self.pid = pid
        self.stderrBuffer = stderrBuffer
        self.spawnEpoch = stderrBuffer.beginStream()
        self.onStderrText = onStderrText
        var initial = State()
        initial.blockDrain = blockDrain
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    func emitStderr(_ text: String) {
        stderrBuffer.append(text)
        onStderrText(text)
    }

    func finish(exitCode: Int32, stderr: String = "") {
        if !stderr.isEmpty {
            emitStderr(stderr)
        }
        stderrBuffer.markEOF(token: spawnEpoch.token)
        let waiters: [CheckedContinuation<Int32, Never>] = state.withLock { s in
            guard !s.hasExited else { return [] }
            s.hasExited = true
            s.exitCode = exitCode
            let pending = s.waiters
            s.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume(returning: exitCode)
        }
    }

    func releaseDrain(exitCode: Int32 = 15) {
        let drainWaiters: [CheckedContinuation<Void, Never>] = state.withLock { s in
            s.blockDrain = false
            let pending = s.drainReleaseWaiters
            s.drainReleaseWaiters.removeAll()
            return pending
        }
        for w in drainWaiters { w.resume() }
        finish(exitCode: exitCode)
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let immediate: Int32? = state.withLock { s in
                if s.hasExited { return s.exitCode ?? 0 }
                s.waiters.append(continuation)
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }

    @discardableResult
    func terminateAndDrain(timeout: Duration) async -> Int32 {
        let shouldWaitForDrainRelease: Bool = state.withLock { s in
            s.drainStartedCount += 1
            s.sigtermCount += 1
            return s.blockDrain && !s.hasExited
        }

        if shouldWaitForDrainRelease {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let alreadyUnblocked: Bool = state.withLock { s in
                    if !s.blockDrain || s.hasExited { return true }
                    s.drainReleaseWaiters.append(continuation)
                    return false
                }
                if alreadyUnblocked { continuation.resume() }
            }
        } else if !hasExited {
            finish(exitCode: 15)
        }

        return await waitForExit()
    }

    func sendSIGTERMIfAlive() {
        state.withLock { s in
            guard !s.hasExited else { return }
            s.sigtermCount += 1
        }
        if !state.withLock({ $0.blockDrain }) {
            finish(exitCode: 15)
        }
    }

    func sendSIGKILLIfAlive() {
        state.withLock { s in
            guard !s.hasExited else { return }
            s.sigkillCount += 1
        }
        finish(exitCode: 9)
    }
}

private final class SleepGate: Sendable {
    private struct State {
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        var cancelled: Set<UUID> = []
        var released = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enum Decision { case wait, cancel, release }
                let decision: Decision = state.withLock { s in
                    if s.cancelled.remove(id) != nil { return .cancel }
                    if s.released { return .release }
                    s.waiters[id] = continuation
                    return .wait
                }
                switch decision {
                case .wait: break
                case .cancel: continuation.resume(throwing: CancellationError())
                case .release: continuation.resume()
                }
            }
        } onCancel: {
            let pending: CheckedContinuation<Void, Error>? = state.withLock { s in
                if let existing = s.waiters.removeValue(forKey: id) {
                    return existing
                }
                s.cancelled.insert(id)
                return nil
            }
            pending?.resume(throwing: CancellationError())
        }
    }

    func releaseAll() {
        let pending = state.withLock { s -> [CheckedContinuation<Void, Error>] in
            s.released = true
            let list = Array(s.waiters.values)
            s.waiters.removeAll()
            return list
        }
        for continuation in pending {
            continuation.resume()
        }
    }
}

private final class MockHarness: Sendable {
    private struct State {
        var nextPID: pid_t = 40_000
        var readyPIDs: Set<pid_t> = []
        var autoReady: Bool = true
        var blockNextDrain: Bool = false
        var sessionHealthy: Bool = true
        var spawnedHandles: [MockSSHProcessHandle] = []
        var probeCount: Int = 0
        var probedPortLists: [[Int]] = []
        var preflightedPortLists: [[Int]] = []
        var shadowedPortLists: [[Int]] = []
        var sleepDurations: [Duration] = []
        var busyPort: Int? = nil
        var shadowPort: Int? = nil
    }

    let clock = FakeClock()
    private let state = OSAllocatedUnfairLock(initialState: State())

    var spawnedHandles: [MockSSHProcessHandle] {
        state.withLock { $0.spawnedHandles }
    }

    var probeCount: Int {
        state.withLock { $0.probeCount }
    }

    var probedPortLists: [[Int]] {
        state.withLock { $0.probedPortLists }
    }

    var preflightedPortLists: [[Int]] {
        state.withLock { $0.preflightedPortLists }
    }

    var shadowedPortLists: [[Int]] {
        state.withLock { $0.shadowedPortLists }
    }

    var sleepDurations: [Duration] {
        state.withLock { $0.sleepDurations }
    }

    func setAutoReady(_ enabled: Bool) {
        state.withLock { $0.autoReady = enabled }
    }

    func markReady(pid: pid_t) {
        state.withLock { _ = $0.readyPIDs.insert(pid) }
    }

    func unmarkReady(pid: pid_t) {
        state.withLock { _ = $0.readyPIDs.remove(pid) }
    }

    func setBlockNextDrain(_ block: Bool) {
        state.withLock { $0.blockNextDrain = block }
    }

    func setSessionHealthy(_ healthy: Bool) {
        state.withLock { $0.sessionHealthy = healthy }
    }

    func setBusyPort(_ port: Int?) {
        state.withLock { $0.busyPort = port }
    }

    func setShadowPort(_ port: Int?) {
        state.withLock { $0.shadowPort = port }
    }

    func makeDriver(
        sleepDuration: Duration = .milliseconds(5),
        sleepGate: SleepGate? = nil,
        hostStaggerDelay: Duration = .zero
    ) -> TunnelRuntimeDriver {
        TunnelRuntimeDriver(
            preflightPorts: { ports, _ in
                self.state.withLock { s in
                    s.preflightedPortLists.append(ports)
                    if let busy = s.busyPort, ports.contains(busy) {
                        return (port: busy, result: .inUseByForeign(pid: 9999, processName: "busy-proc"))
                    }
                    return (port: ports.first ?? 0, result: .available)
                }
            },
            spawnSSH: { _, _, _, stderrBuffer, onStderrText in
                let (pid, blockDrain) = self.state.withLock { s -> (pid_t, Bool) in
                    s.nextPID += 1
                    let block = s.blockNextDrain
                    s.blockNextDrain = false
                    return (s.nextPID, block)
                }
                let handle = MockSSHProcessHandle(
                    pid: pid,
                    stderrBuffer: stderrBuffer,
                    onStderrText: onStderrText,
                    blockDrain: blockDrain
                )
                self.state.withLock { s in
                    s.spawnedHandles.append(handle)
                    if s.autoReady {
                        s.readyPIDs.insert(pid)
                    }
                }
                return handle
            },
            probeReady: { pid, ports in
                self.state.withLock {
                    $0.probeCount += 1
                    $0.probedPortLists.append(ports)
                    return $0.readyPIDs.contains(pid)
                }
            },
            detectShadow: { ports, _ in
                self.state.withLock { s in
                    s.shadowedPortLists.append(ports)
                    if let shadow = s.shadowPort, ports.contains(shadow) {
                        return (port: shadow, info: PortShadowInfo(processName: "node", pid: 4321, listenAddress: "0.0.0.0:\(shadow)"))
                    }
                    return nil
                }
            },
            sweepLeftovers: { _, _ in [] },
            validateFileExists: { _ in true },
            now: { self.clock.now() },
            sleep: { duration in
                self.state.withLock { $0.sleepDurations.append(duration) }
                if let sleepGate {
                    try await sleepGate.wait()
                } else {
                    try await Task.sleep(for: sleepDuration)
                }
            },
            readinessTimeout: .seconds(45),
            readinessPollInterval: .milliseconds(5),
            stableUptimeThreshold: 60.0,
            stderrEOFDrainTimeout: .milliseconds(200),
            disconnectDrainTimeout: .seconds(2),
            isSessionHealthy: { pid, ports in
                self.state.withLock {
                    $0.probeCount += 1
                    $0.probedPortLists.append(ports)
                    return $0.readyPIDs.contains(pid) && $0.sessionHealthy
                }
            },
            hostStaggerDelay: hostStaggerDelay
        )
    }
}

@MainActor
final class TunnelStateMachineTests: XCTestCase {
    private func makeConfigStore(tunnels: [TunnelConfig], global: GlobalConfig = GlobalConfig()) throws -> ConfigStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-sm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: url)
        try io.save(AppConfig(version: 2, tunnels: tunnels, global: global))
        return ConfigStore(io: io)
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func assertEventually(
        timeout: Duration = .seconds(3),
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: @MainActor () -> Bool
    ) async {
        let matched = await waitUntil(timeout: timeout, condition: condition)
        XCTAssertTrue(matched, file: file, line: line)
    }

    func testConnectingPromotesToConnectedAndSurfacesLiveRemoteRefusedWarning() async throws {
        let tunnel = TunnelConfig(name: "API", host: "api.example.com", remotePort: 8080, localPort: 18080)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        harness.setAutoReady(false)
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)

        let spawned = await waitUntil { harness.spawnedHandles.count == 1 }
        XCTAssertTrue(spawned)
        let handle = try XCTUnwrap(harness.spawnedHandles.first)

        guard case let .connecting(pid, _) = store.item(for: tunnel.id)?.state else {
            return XCTFail("Expected .connecting, got \(String(describing: store.item(for: tunnel.id)?.state))")
        }
        XCTAssertEqual(pid, handle.pid)

        harness.markReady(pid: handle.pid)

        let becameConnected = await waitUntil {
            store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertTrue(becameConnected)

        handle.emitStderr("channel 2: open failed: connect failed: Connection refused\n")
        let sawWarning = await waitUntil {
            if case .remoteTargetRefused = store.item(for: tunnel.id)?.warning { return true }
            return false
        }
        XCTAssertTrue(sawWarning)
    }

    func testConnectingExitZeroTransitionsToNonRetryableSSHDetached() async throws {
        let tunnel = TunnelConfig(name: "Detached", host: "host.example.com", localPort: 18081)
        let configStore = try makeConfigStore(tunnels: [tunnel], global: GlobalConfig(autoReconnect: true, reconnectMaxAttempts: 5))
        let harness = MockHarness()
        harness.setAutoReady(false)
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        let spawned = await waitUntil { harness.spawnedHandles.count == 1 }
        XCTAssertTrue(spawned)

        harness.spawnedHandles[0].finish(exitCode: 0)

        let reachedFailed = await waitUntil {
            store.item(for: tunnel.id)?.state == .failed(.sshDetached)
        }
        XCTAssertTrue(reachedFailed)
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(harness.spawnedHandles.count, 1, "Non-retryable .sshDetached must never auto-reconnect")
    }

    func testConnectedExitWithRemoteForwardConflictFailsWithoutReconnecting() async throws {
        let tunnel = TunnelConfig(name: "Conflict", host: "host.example.com", localPort: 18082)
        let configStore = try makeConfigStore(tunnels: [tunnel], global: GlobalConfig(autoReconnect: true, reconnectMaxAttempts: 5))
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        let connected = await waitUntil { store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertTrue(connected)

        harness.spawnedHandles[0].finish(
            exitCode: 255,
            stderr: "Warning: remote port forwarding failed for listen port 9999\n"
        )

        let reachedFailed = await waitUntil {
            store.item(for: tunnel.id)?.state == .failed(.sshConfigForwardConflict(port: 9999))
        }
        XCTAssertTrue(reachedFailed)
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(harness.spawnedHandles.count, 1)
    }

    func testDisconnectingDrainsBeforeRestartAndMetadataUpdateDoesNotRestart() async throws {
        let tunnel = TunnelConfig(name: "DB", host: "db.example.com", localPort: 15432)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        harness.setBlockNextDrain(true)
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        let connected = await waitUntil { store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertTrue(connected)
        let firstHandle = try XCTUnwrap(harness.spawnedHandles.first)

        var renamed = tunnel
        renamed.name = "Primary DB"
        renamed.enabled = true
        store.applyMetadataUpdate(renamed)
        XCTAssertEqual(harness.spawnedHandles.count, 1)
        XCTAssertEqual(store.item(for: tunnel.id)?.config.name, "Primary DB")

        var changedPort = renamed
        changedPort.localPort = 15433
        store.applyConnectionUpdateAndReconnect(changedPort)

        let enteredDisconnecting = await waitUntil {
            if case .disconnecting(let pid) = store.item(for: tunnel.id)?.state {
                return pid == firstHandle.pid
            }
            return false
        }
        XCTAssertTrue(enteredDisconnecting)
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(harness.spawnedHandles.count, 1, "Second SSH process must wait for first process to finish draining")

        firstHandle.releaseDrain()

        let restarted = await waitUntil {
            harness.spawnedHandles.count == 2 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertTrue(restarted)
    }

    func testStableUptimeResetsRetryBudgetWhileShortFlapsExhaustAttempts() async throws {
        let tunnel = TunnelConfig(name: "Flap", host: "flap.example.com", localPort: 18083)
        let global = GlobalConfig(
            autoReconnect: true,
            reconnectMaxAttempts: 2,
            reconnectBaseDelaySeconds: 0.5,
            reconnectMaxDelaySeconds: 1.0
        )
        let configStore = try makeConfigStore(tunnels: [tunnel], global: global)
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(sleepDuration: .milliseconds(5)), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        await assertEventually { harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true }

        harness.clock.advance(by: 10)
        harness.spawnedHandles[0].finish(exitCode: 255, stderr: "Connection reset by peer\n")
        await assertEventually { harness.spawnedHandles.count == 2 && store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 1)

        harness.clock.advance(by: 65)
        harness.spawnedHandles[1].finish(exitCode: 255, stderr: "Connection reset by peer\n")
        await assertEventually { harness.spawnedHandles.count == 3 && store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 1)

        harness.clock.advance(by: 5)
        harness.spawnedHandles[2].finish(exitCode: 255, stderr: "Connection reset by peer\n")
        await assertEventually { harness.spawnedHandles.count == 4 && store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 2)

        harness.clock.advance(by: 5)
        harness.spawnedHandles[3].finish(exitCode: 255, stderr: "Connection reset by peer\n")

        let exhausted = await waitUntil {
            if case .failed(.reconnectExhausted(let attempts, _)) = store.item(for: tunnel.id)?.state {
                return attempts == 2
            }
            return false
        }
        XCTAssertTrue(exhausted)
    }

    func testRapidToggleGenerationCancellationPreventsStaleStateOverwrite() async throws {
        let tunnel = TunnelConfig(name: "Toggle", host: "toggle.example.com", localPort: 18084)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        harness.setAutoReady(false)
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        await assertEventually { harness.spawnedHandles.count == 1 }
        let staleHandle = harness.spawnedHandles[0]

        store.disconnect(id: tunnel.id)
        store.connect(id: tunnel.id)
        await assertEventually { harness.spawnedHandles.count == 2 }
        let currentHandle = harness.spawnedHandles[1]

        staleHandle.finish(exitCode: 255, stderr: "Permission denied (publickey).\n")
        harness.markReady(pid: currentHandle.pid)

        let connectedCurrent = await waitUntil {
            if case .connected(let pid, _) = store.item(for: tunnel.id)?.state {
                return pid == currentHandle.pid
            }
            return false
        }
        XCTAssertTrue(connectedCurrent)
    }

    func testNWPathMonitorOfflinePausesBackoffWithoutConsumingAttemptsAndResumesOnline() async throws {
        let tunnel = TunnelConfig(name: "Offline", host: "offline.example.com", localPort: 18085)
        let global = GlobalConfig(autoReconnect: true, reconnectMaxAttempts: 5, reconnectBaseDelaySeconds: 2.0, reconnectMaxDelaySeconds: 10.0)
        let configStore = try makeConfigStore(tunnels: [tunnel], global: global)
        let harness = MockHarness()
        let sleepGate = SleepGate()
        defer { sleepGate.releaseAll() }
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(sleepGate: sleepGate),
            enableSystemMonitors: false
        )

        store.connect(id: tunnel.id)
        await assertEventually { harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true }

        harness.spawnedHandles[0].finish(exitCode: 255, stderr: "Connection reset by peer\n")
        let enteredReconnecting = await waitUntil {
            if case .reconnecting(let attempt, _, _, let waiting, _) = store.item(for: tunnel.id)?.state {
                return attempt == 1 && !waiting
            }
            return false
        }
        XCTAssertTrue(enteredReconnecting)

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: false, interfaceSignature: ""))
        let enteredOfflineWait = await waitUntil {
            if case .reconnecting(let attempt, _, let nextRetryAt, let waiting, _) = store.item(for: tunnel.id)?.state {
                return attempt == 1 && waiting && nextRetryAt == nil
            }
            return false
        }
        XCTAssertTrue(enteredOfflineWait)
        XCTAssertEqual(harness.spawnedHandles.count, 1)

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: true, interfaceSignature: "en0:wifi"))
        let reconnected = await waitUntil {
            harness.spawnedHandles.count == 2 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertTrue(reconnected)
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 1)
    }

    func testDisconnectAllForExitTerminatesActiveProcessesAndSetsTerminating() async throws {
        let tunnel = TunnelConfig(name: "Exit", host: "exit.example.com", localPort: 18086)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        await assertEventually { store.item(for: tunnel.id)?.state.isConnected == true }
        let handle = try XCTUnwrap(harness.spawnedHandles.first)

        store.disconnectAllForExit()

        XCTAssertTrue(store.isTerminating)
        XCTAssertEqual(handle.sigtermCount, 1)
        XCTAssertTrue(handle.hasExited)
        XCTAssertEqual(store.item(for: tunnel.id)?.state, .disconnected)
    }

    func testLongSleepProactivelyReconnectsWhileShortSleepVerifiesLiveness() async throws {
        let tunnel = TunnelConfig(name: "Wake", host: "wake.example.com", localPort: 18087)
        let global = GlobalConfig(
            autoReconnect: true,
            reconnectMaxAttempts: 5,
            serverAliveInterval: 30
        )
        let configStore = try makeConfigStore(tunnels: [tunnel], global: global)
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        let firstHandle = try XCTUnwrap(harness.spawnedHandles.first)
        let probesBeforeShortSleep = harness.probeCount

        store.handleWillSleep()
        harness.clock.advance(by: 10)
        store.handleDidWake()

        await assertEventually { harness.probeCount > probesBeforeShortSleep }
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(harness.spawnedHandles.count, 1)
        XCTAssertEqual(firstHandle.sigtermCount, 0)
        if case .connected(let pid, _) = store.item(for: tunnel.id)?.state {
            XCTAssertEqual(pid, firstHandle.pid)
        } else {
            XCTFail("Expected tunnel to remain connected after healthy short sleep")
        }

        store.item(for: tunnel.id)?.reconnectAttemptCount = 2
        store.handleWillSleep()
        harness.clock.advance(by: 35)
        store.handleDidWake()

        await assertEventually {
            harness.spawnedHandles.count == 2 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertEqual(firstHandle.sigtermCount, 1)
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 2)

        harness.clock.advance(by: 40)
        store.handleWillSleep()
        harness.clock.advance(by: 35)
        store.handleDidWake()

        await assertEventually {
            harness.spawnedHandles.count == 3 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 0)

        let thirdHandle = harness.spawnedHandles[2]
        harness.unmarkReady(pid: thirdHandle.pid)
        store.handleWillSleep()
        harness.clock.advance(by: 5)
        store.handleDidWake()

        await assertEventually {
            harness.spawnedHandles.count == 4 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertEqual(thirdHandle.sigtermCount, 1)
    }

    func testWorkspaceDraftContractAndPortSanitization() async throws {
        XCTAssertEqual(PortTextField.sanitize("18,798"), "18798")
        XCTAssertEqual(PortTextField.sanitize("abc8080xyz"), "8080")
        XCTAssertEqual(PortTextField.sanitize("1234567"), "12345")
        XCTAssertEqual(PortTextField.sanitize("０１２３"), "0123")
        XCTAssertEqual(PortTextField.sanitize("１８，７９８"), "18798")

        let t1 = TunnelConfig(name: "API", host: "api.example.com", remotePort: 8080, localPort: 18080)
        let t2 = TunnelConfig(name: "DB", host: "db.example.com", remotePort: 5432, localPort: 15432)
        let configStore = try makeConfigStore(tunnels: [t1, t2])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)
        let model = TunnelWorkspaceModel(store: store, configStore: configStore)

        XCTAssertEqual(model.selectedTunnelID, t1.id)

        model.updateConnectionField(for: t1.id) { $0.localPortText = "18090" }
        XCTAssertTrue(model.isDirty(id: t1.id))
        model.selectTunnel(id: t2.id)
        XCTAssertFalse(model.isDirty(id: t1.id))
        XCTAssertEqual(store.item(for: t1.id)?.config.localPort, 18090)

        model.updateConnectionField(for: t2.id) { $0.localPortText = "18090" }
        XCTAssertTrue(model.isDirty(id: t2.id))
        model.selectTunnel(id: t1.id)
        XCTAssertTrue(model.isDirty(id: t2.id))
        XCTAssertEqual(store.item(for: t2.id)?.config.localPort, 15432)
        model.revertDraft(for: t2.id)
        XCTAssertFalse(model.isDirty(id: t2.id))

        store.connect(id: t1.id)
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: t1.id)?.state.isConnected == true
        }
        model.updateMetadata(for: t1.id) { $0.name = "Prod API" }
        XCTAssertEqual(store.item(for: t1.id)?.config.name, "Prod API")
        XCTAssertEqual(harness.spawnedHandles.count, 1)

        model.updateConnectionField(for: t1.id) { $0.remotePortText = "9090" }
        XCTAssertTrue(model.isDirty(id: t1.id))
        model.selectTunnel(id: t2.id)
        model.flushValidIdleDraftsOnClose()
        XCTAssertTrue(model.isDirty(id: t1.id), "Active tunnel draft must stay uncommitted until explicit Apply & Reconnect")
        XCTAssertEqual(harness.spawnedHandles.count, 1)

        XCTAssertTrue(model.applyConnectionChanges(for: t1.id))
        XCTAssertFalse(model.isDirty(id: t1.id))
        await assertEventually {
            harness.spawnedHandles.count == 2 && store.item(for: t1.id)?.state.isConnected == true
        }
        XCTAssertEqual(store.item(for: t1.id)?.config.remotePort, 9090)

        model.stageNewTunnel()
        let stagedID = try XCTUnwrap(model.stagedNewDraft?.id)
        XCTAssertEqual(model.selectedTunnelID, stagedID)
        XCTAssertEqual(model.stagedNewDraft?.localPortText, "")
        XCTAssertEqual(model.stagedNewDraft?.remotePortText, "")
        XCTAssertEqual(model.stagedNewDraft?.authMethod, .key)
        XCTAssertEqual(model.stagedNewDraft?.hasAttemptedSave, false)
        XCTAssertFalse(model.saveStagedNewTunnel())
        XCTAssertEqual(model.stagedNewDraft?.hasAttemptedSave, true)
        model.updateConnectionField(for: stagedID) {
            $0.host = "cache.example.com"
        }
        XCTAssertEqual(model.stagedNewDraft.flatMap { model.validationError(for: $0) }, .emptyPorts)
        model.updateConnectionField(for: stagedID) {
            $0.localPortText = "16379"
            $0.remotePortText = "6379"
        }
        model.updateMetadata(for: stagedID) { $0.name = "Redis" }
        XCTAssertTrue(model.saveStagedNewTunnel())
        XCTAssertNil(model.stagedNewDraft)
        XCTAssertEqual(store.items.count, 3)

        model.deleteTunnel(id: stagedID)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(model.selectedTunnelID, t2.id)
    }

    func testTunnelAuthMethodDraftSwitchingCredentialSavingAndScrubbing() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let keyURL = dir.appendingPathComponent("id_test")
        try Data("fake-key".utf8).write(to: keyURL)

        let tunnel = TunnelConfig(name: "KeyOrPass", host: "auth.example.com", remotePort: 5432, localPort: 15432)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)
        let model = TunnelWorkspaceModel(store: store, configStore: configStore)

        let initialDraft = try XCTUnwrap(model.draft(for: tunnel.id))
        XCTAssertEqual(initialDraft.authMethod, .key)
        XCTAssertEqual(initialDraft.effectiveSSHKeyPath, "")
        XCTAssertNil(model.validationError(for: initialDraft))

        model.updateConnectionField(for: tunnel.id) { $0.sshKeyPath = keyURL.path }
        let keyDraft = try XCTUnwrap(model.draft(for: tunnel.id))
        XCTAssertEqual(keyDraft.effectiveSSHKeyPath, keyURL.path)
        XCTAssertNil(keyDraft.validate(siblings: []))
        model.commitIdleDraftIfValid(for: tunnel.id)
        XCTAssertEqual(store.item(for: tunnel.id)?.config.sshKeyPath, keyURL.path)

        model.updateConnectionField(for: tunnel.id) { $0.authMethod = .password }
        XCTAssertTrue(model.isDirty(id: tunnel.id))
        let emptyPasswordDraft = try XCTUnwrap(model.draft(for: tunnel.id))
        XCTAssertEqual(emptyPasswordDraft.validate(siblings: []), .emptyPassword)
        XCTAssertEqual(emptyPasswordDraft.effectiveSSHKeyPath, "")

        model.updateConnectionField(for: tunnel.id) { $0.passwordText = "s3cr3t pass!" }
        let validPasswordDraft = try XCTUnwrap(model.draft(for: tunnel.id))
        XCTAssertNil(validPasswordDraft.validate(siblings: []))
        model.commitIdleDraftIfValid(for: tunnel.id)
        XCTAssertEqual(store.item(for: tunnel.id)?.config.authMethod, .password)
        XCTAssertEqual(store.item(for: tunnel.id)?.config.sshKeyPath, "")
        XCTAssertEqual(store.credentialStore.password(for: tunnel.id), "s3cr3t pass!")

        let savedConfigData = try Data(contentsOf: configStore.configURL)
        let savedConfigJSON = String(decoding: savedConfigData, as: UTF8.self)
        XCTAssertFalse(savedConfigJSON.contains("s3cr3t pass!"))

        store.connect(id: tunnel.id)
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true
        }

        model.updateConnectionField(for: tunnel.id) { $0.passwordText = "rotated-pass-2" }
        XCTAssertTrue(model.isDirty(id: tunnel.id))
        XCTAssertTrue(model.applyConnectionChanges(for: tunnel.id))
        XCTAssertEqual(store.credentialStore.password(for: tunnel.id), "rotated-pass-2")
        await assertEventually {
            harness.spawnedHandles.count == 2 && store.item(for: tunnel.id)?.state.isConnected == true
        }

        model.duplicateTunnel(id: tunnel.id, copiedName: "KeyOrPass Copy")
        let duplicateID = try XCTUnwrap(model.selectedTunnelID)
        XCTAssertNotEqual(duplicateID, tunnel.id)
        XCTAssertEqual(store.credentialStore.password(for: duplicateID), "rotated-pass-2")

        model.deleteTunnel(id: duplicateID)
        XCTAssertNil(store.credentialStore.password(for: duplicateID))

        store.disconnect(id: tunnel.id)
        await assertEventually { store.item(for: tunnel.id)?.state == .disconnected }

        model.updateConnectionField(for: tunnel.id) { $0.authMethod = .key }
        model.commitIdleDraftIfValid(for: tunnel.id)
        XCTAssertEqual(store.item(for: tunnel.id)?.config.authMethod, .key)
        XCTAssertNil(store.credentialStore.password(for: tunnel.id))
    }

    func testTunnelServiceKindAndDisplayNameFormatter() {
        XCTAssertEqual(TunnelServiceKind(remotePort: 5432), .database)
        XCTAssertEqual(TunnelServiceKind(remotePort: 3306).symbolName, "cylinder.split.1x2")
        XCTAssertEqual(TunnelServiceKind(remotePort: 6379), .cache)
        XCTAssertEqual(TunnelServiceKind(remotePort: 11211).symbolName, "memorychip")
        XCTAssertEqual(TunnelServiceKind(remotePort: 443), .web)
        XCTAssertEqual(TunnelServiceKind(remotePort: 8080).symbolName, "globe")
        XCTAssertEqual(TunnelServiceKind(remotePort: 3000), .devServer)
        XCTAssertEqual(TunnelServiceKind(remotePort: 5173).symbolName, "macwindow")
        XCTAssertEqual(TunnelServiceKind(remotePort: 22), .remoteShell)
        XCTAssertEqual(TunnelServiceKind(remotePort: 2222).symbolName, "terminal")
        XCTAssertEqual(TunnelServiceKind(remotePort: 44444), .generic)
        XCTAssertEqual(TunnelServiceKind(remotePort: 44444).symbolName, "point.3.connected.trianglepath.dotted")

        let localizer = Localizer(
            language: .english,
            locator: ResourceLocator(),
            userDefaults: nil,
            syncDefaultsOnInit: false
        )
        XCTAssertEqual(
            TunnelStatusFormatter.displayName(name: "  Primary DB  ", host: "db.example.com", remotePort: 5432, localizer: localizer),
            "Primary DB"
        )
        XCTAssertEqual(
            TunnelStatusFormatter.displayName(name: "   ", host: "db.example.com", remotePort: 5432, localizer: localizer),
            "db.example.com:5432"
        )
        XCTAssertEqual(
            TunnelStatusFormatter.displayName(name: "", host: "bastion.example.com", remotePort: 0, localizer: localizer),
            "bastion.example.com"
        )
        XCTAssertEqual(
            TunnelStatusFormatter.displayName(name: "", host: "  ", remotePort: 5432, localizer: localizer),
            "Untitled Tunnel"
        )

        localizer.language = .simplifiedChinese
        XCTAssertEqual(
            TunnelStatusFormatter.displayName(name: "", host: "", remotePort: 0, localizer: localizer),
            "未命名隧道"
        )
    }

    func testDebouncedNameSaveFlushesImmediatelyOnAppExitClose() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-flush-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: url)
        let tunnel = TunnelConfig(name: "Before", host: "host.example.com", remotePort: 8080, localPort: 18080)
        try io.save(AppConfig(version: 2, tunnels: [tunnel], global: GlobalConfig()))

        let configStore = ConfigStore(io: io)
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)
        let model = TunnelWorkspaceModel(store: store, configStore: configStore)

        store.connect(id: tunnel.id)
        await assertEventually { store.item(for: tunnel.id)?.state.isConnected == true }

        model.updateName(for: tunnel.id, name: "After")
        XCTAssertEqual(io.load().config.tunnels.first?.name, "Before")

        model.flushValidIdleDraftsOnClose()
        XCTAssertEqual(io.load().config.tunnels.first?.name, "After")
    }

    func testPopoverToggleGuardHandlesNonMouseEventsAndSuppressesSameMouseEvent() throws {
        var guardState = PopoverToggleGuard()

        let keyDown = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 100.0,
            windowNumber: 0,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ))
        XCTAssertNil(PopoverToggleGuard.mouseEventNumber(for: keyDown))
        guardState.recordClose(event: keyDown)

        let appKitDefined = try XCTUnwrap(NSEvent.otherEvent(
            with: .appKitDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 101.0,
            windowNumber: 0,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        ))
        XCTAssertNil(PopoverToggleGuard.mouseEventNumber(for: appKitDefined))
        guardState.recordClose(event: appKitDefined)

        let clickAfterAppSwitch = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 101.2,
            windowNumber: 0,
            context: nil,
            eventNumber: 42,
            clickCount: 1,
            pressure: 1.0
        ))
        XCTAssertEqual(PopoverToggleGuard.mouseEventNumber(for: clickAfterAppSwitch), 42)
        XCTAssertFalse(guardState.shouldSuppressOpen(for: clickAfterAppSwitch))

        guardState.recordClose(event: clickAfterAppSwitch)

        let sameEventHeldLong = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 101.4,
            windowNumber: 0,
            context: nil,
            eventNumber: 42,
            clickCount: 1,
            pressure: 1.0
        ))
        XCTAssertTrue(guardState.shouldSuppressOpen(for: sameEventHeldLong))

        let nextClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 101.4,
            windowNumber: 0,
            context: nil,
            eventNumber: 43,
            clickCount: 1,
            pressure: 1.0
        ))
        XCTAssertFalse(guardState.shouldSuppressOpen(for: nextClick))

        guardState.recordClose(event: nil, fallbackUptime: 200.0)
        let rapidClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 200.02,
            windowNumber: 0,
            context: nil,
            eventNumber: 44,
            clickCount: 1,
            pressure: 1.0
        ))
        XCTAssertTrue(guardState.shouldSuppressOpen(for: rapidClick))
    }

    func testNetworkInterfaceChangeProactivelyReconnectsUnhealthySession() async throws {
        let tunnel = TunnelConfig(name: "VPN", host: "vpn.example.com", remotePort: 5432, localPort: 15432)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: true, interfaceSignature: "en0:192.168.1.10"))
        store.connect(id: tunnel.id)
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        let firstHandle = try XCTUnwrap(harness.spawnedHandles.first)

        harness.setSessionHealthy(false)
        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: true, interfaceSignature: "utun4:10.8.0.2"))

        await assertEventually {
            harness.spawnedHandles.count == 2 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertGreaterThanOrEqual(firstHandle.sigtermCount, 1)
    }

    func testCrossChunkRemoteRefusedWarningAutoClearsAndDoesNotRetrigger() async throws {
        let tunnel = TunnelConfig(name: "Chunked", host: "chunk.example.com", remotePort: 8080, localPort: 18088)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.connect(id: tunnel.id)
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        let handle = try XCTUnwrap(harness.spawnedHandles.first)

        handle.emitStderr("channel 3: open failed: ")
        handle.emitStderr("connect failed: Connection refused\n")
        await assertEventually {
            if case .remoteTargetRefused = store.item(for: tunnel.id)?.warning { return true }
            return false
        }

        harness.clock.advance(by: 95)
        store.proactivelyVerifyConnectedTunnels()
        XCTAssertNil(store.item(for: tunnel.id)?.warning)

        handle.emitStderr("debug1: keepalive ok\n")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertNil(store.item(for: tunnel.id)?.warning)
    }

    func testOfflineFirstConnectWaitsForNetworkWithoutConsumingAttempts() async throws {
        let tunnel = TunnelConfig(name: "OfflineStart", host: "offline.example.com", remotePort: 6379, localPort: 16379)
        let configStore = try makeConfigStore(tunnels: [tunnel])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: false, interfaceSignature: ""))
        store.connect(id: tunnel.id)

        await assertEventually {
            store.item(for: tunnel.id)?.state == .reconnecting(
                attempt: 0,
                maxAttempts: configStore.config.global.reconnectMaxAttempts,
                nextRetryAt: nil,
                waitingForNetwork: true,
                lastFailure: nil
            )
        }
        XCTAssertTrue(harness.spawnedHandles.isEmpty)
        XCTAssertEqual(store.item(for: tunnel.id)?.reconnectAttemptCount, 0)

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: true, interfaceSignature: "en0:192.168.1.10"))
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: tunnel.id)?.state.isConnected == true
        }
    }

    func testStatusItemContextMenuUsesConciseQuitLabelInBothLanguages() {
        let localizer = Localizer(
            language: .simplifiedChinese,
            locator: ResourceLocator(),
            userDefaults: nil,
            syncDefaultsOnInit: false
        )

        let zhMenu = StatusItemController.makeContextMenu(
            localizer: localizer,
            canConnectAll: false,
            canDisconnectAll: true,
            target: nil
        )
        let zhItems = zhMenu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(zhItems.map(\.title), ["全部连接", "全部断开", "设置…", "关于 TunnelBar", "退出"])
        XCTAssertFalse(zhItems[0].isEnabled)
        XCTAssertTrue(zhItems[1].isEnabled)
        XCTAssertEqual(zhItems.last?.keyEquivalent, "q")

        localizer.language = .english
        let enMenu = StatusItemController.makeContextMenu(
            localizer: localizer,
            canConnectAll: true,
            canDisconnectAll: false,
            target: nil
        )
        let enItems = enMenu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(enItems.map(\.title), ["Connect All", "Disconnect All", "Settings…", "About TunnelBar", "Quit"])
        XCTAssertTrue(enItems[0].isEnabled)
        XCTAssertFalse(enItems[1].isEnabled)
        XCTAssertEqual(enItems.last?.keyEquivalent, "q")
    }

    func testConnectGroupAndDisconnectGroupIsolateNamedGroupsAndStaggerSameHost() async throws {
        let stagingA = TunnelConfig(name: "Staging DB", group: "Staging", host: "bastion.staging.example.com", remotePort: 5432, localPort: 15432)
        let stagingB = TunnelConfig(name: "Staging Cache", group: "  Staging  ", host: "bastion.staging.example.com", remotePort: 6379, localPort: 16379)
        let prod = TunnelConfig(name: "Prod Web", group: "Production", host: "prod.example.com", remotePort: 443, localPort: 18443)
        let ungrouped = TunnelConfig(name: "Scratch", group: "", host: "scratch.example.com", remotePort: 8080, localPort: 18080)

        let configStore = try makeConfigStore(tunnels: [stagingA, stagingB, prod, ungrouped])
        let harness = MockHarness()
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(sleepDuration: .milliseconds(2), hostStaggerDelay: .milliseconds(60)),
            enableSystemMonitors: false
        )

        XCTAssertTrue(store.canConnectGroup("Staging"))
        XCTAssertFalse(store.canDisconnectGroup("Staging"))
        XCTAssertFalse(store.canConnectGroup("NonExistent"))
        XCTAssertFalse(store.canDisconnectGroup("NonExistent"))

        store.connectGroup("  Staging ")
        await assertEventually {
            store.item(for: stagingA.id)?.state.isConnected == true
                && store.item(for: stagingB.id)?.state.isConnected == true
        }
        XCTAssertEqual(store.item(for: prod.id)?.state, .disconnected)
        XCTAssertEqual(store.item(for: ungrouped.id)?.state, .disconnected)
        XCTAssertFalse(store.canConnectGroup("Staging"))
        XCTAssertTrue(store.canDisconnectGroup("Staging"))
        XCTAssertTrue(store.canConnectGroup("Production"))
        XCTAssertFalse(store.canDisconnectGroup("Production"))
        XCTAssertTrue(
            harness.sleepDurations.contains(.milliseconds(60)),
            "Same-host tunnels in a group batch must receive 60ms stagger: \(harness.sleepDurations)"
        )

        store.connectGroup("Production")
        await assertEventually { store.item(for: prod.id)?.state.isConnected == true }
        XCTAssertEqual(store.item(for: ungrouped.id)?.state, .disconnected)

        store.disconnectGroup("Staging")
        await assertEventually {
            store.item(for: stagingA.id)?.state == .disconnected
                && store.item(for: stagingB.id)?.state == .disconnected
        }
        XCTAssertTrue(store.item(for: prod.id)?.state.isConnected == true)
        XCTAssertTrue(store.canConnectGroup("Staging"))
        XCTAssertFalse(store.canDisconnectGroup("Staging"))
        XCTAssertTrue(store.canDisconnectGroup("Production"))
    }

    func testMultiRuleTunnelPreflightsProbesShadowsAndSuppressesDynamicRemoteRefused() async throws {
        let multi = TunnelConfig(
            name: "Multi Bastion",
            group: "Dev",
            host: "bastion.example.com",
            rules: [
                ForwardRule(kind: .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432)),
                ForwardRule(kind: .dynamic(localPort: 1080)),
            ]
        )
        let dynamicOnly = TunnelConfig(
            name: "SOCKS Proxy",
            group: "Dev",
            host: "proxy.example.com",
            rules: [
                ForwardRule(kind: .dynamic(localPort: 1081)),
            ]
        )

        let configStore = try makeConfigStore(tunnels: [multi, dynamicOnly])
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)

        harness.setBusyPort(1080)
        store.connect(id: multi.id)
        await assertEventually {
            store.item(for: multi.id)?.state == .failed(.localPortInUse(port: 1080, pid: 9999, processName: "busy-proc"))
        }
        XCTAssertTrue(harness.preflightedPortLists.contains([15432, 1080]))

        harness.setBusyPort(nil)
        harness.setShadowPort(1080)
        store.connect(id: multi.id)
        await assertEventually {
            store.item(for: multi.id)?.state.isConnected == true
                && store.item(for: multi.id)?.warning == .portShadowed(port: 1080, processName: "node", pid: 4321, listenAddress: "0.0.0.0:1080")
        }
        XCTAssertTrue(harness.probedPortLists.contains([15432, 1080]))
        XCTAssertTrue(harness.shadowedPortLists.contains([15432, 1080]))

        harness.setShadowPort(nil)
        store.connect(id: dynamicOnly.id)
        await assertEventually {
            store.item(for: dynamicOnly.id)?.state.isConnected == true
        }
        let dynamicHandle = try XCTUnwrap(harness.spawnedHandles.last)
        dynamicHandle.emitStderr("channel 2: open failed: connect failed: Connection refused\n")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertNil(
            store.item(for: dynamicOnly.id)?.warning,
            "Dynamic-only SOCKS5 tunnels must not raise remoteTargetRefused warnings"
        )
    }

    func testPersistentTunnelAndGroupReorderingPreservesActiveSessionsAndSyncsOpenDrafts() async throws {
        // 1. Flat mode reorder persists to config.json and survives reload
        let flatA = TunnelConfig(name: "Flat A", host: "a.lab.example", remotePort: 8001, localPort: 18001)
        let flatB = TunnelConfig(name: "Flat B", host: "b.lab.example", remotePort: 8002, localPort: 18002)
        let flatC = TunnelConfig(name: "Flat C", host: "c.lab.example", remotePort: 8003, localPort: 18003)

        let flatConfigStore = try makeConfigStore(tunnels: [flatA, flatB, flatC])
        let flatIO = ConfigFileIO(fileURL: flatConfigStore.configURL)
        let flatStore = TunnelStore(configStore: flatConfigStore, enableSystemMonitors: false)
        let flatWorkspace = TunnelWorkspaceModel(store: flatStore, configStore: flatConfigStore)

        let flatRev0 = flatConfigStore.configRevision
        XCTAssertFalse(flatWorkspace.moveTunnel(id: flatA.id, relativeTo: flatB.id, edge: .before))
        XCTAssertEqual(flatConfigStore.configRevision, flatRev0)

        XCTAssertTrue(flatWorkspace.moveTunnel(id: flatC.id, relativeTo: flatA.id, edge: .before))
        XCTAssertEqual(flatStore.items.map(\.id), [flatC.id, flatA.id, flatB.id])
        XCTAssertEqual(ConfigStore(io: flatIO).config.tunnels.map(\.id), [flatC.id, flatA.id, flatB.id])

        // 2. Grouped reorder (intra-group, cross-group, group header) preserves live SSH session & syncs open draft
        let a1 = TunnelConfig(name: "vLLM & Jupyter", group: "AI Lab", host: "h100-01.lab.example", remotePort: 8000, localPort: 8000)
        let a2 = TunnelConfig(name: "Lab SOCKS5", group: "AI Lab", host: "jump.lab.example", rules: [ForwardRule(kind: .dynamic(localPort: 1080))])
        let h1 = TunnelConfig(name: "ClickHouse Edge", group: "Homelab", host: "nas.home.example", remotePort: 8123, localPort: 8123)
        let h2 = TunnelConfig(name: "Forgejo Git", group: "Homelab", host: "git.home.example", remotePort: 3000, localPort: 3080)
        let e1 = TunnelConfig(name: "Edge Gateway", group: "Edge Proxy", host: "edge.proxy.example", rules: [ForwardRule(kind: .dynamic(localPort: 1081))])

        let configStore = try makeConfigStore(tunnels: [a1, a2, h1, h2, e1])
        let io = ConfigFileIO(fileURL: configStore.configURL)
        let harness = MockHarness()
        let store = TunnelStore(configStore: configStore, driver: harness.makeDriver(), enableSystemMonitors: false)
        let workspace = TunnelWorkspaceModel(store: store, configStore: configStore)

        store.connect(id: a1.id)
        await assertEventually {
            harness.spawnedHandles.count == 1 && store.item(for: a1.id)?.state.isConnected == true
        }
        let liveHandle = try XCTUnwrap(harness.spawnedHandles.first)

        // Intra-group reorder keeps group, persists, and does NOT interrupt live tunnel
        XCTAssertTrue(workspace.moveTunnel(id: a2.id, relativeTo: a1.id, edge: .before))
        XCTAssertEqual(store.items.map(\.id), [a2.id, a1.id, h1.id, h2.id, e1.id])
        XCTAssertEqual(store.item(for: a2.id)?.config.group, "AI Lab")
        XCTAssertEqual(store.item(for: a1.id)?.config.group, "AI Lab")
        XCTAssertEqual(ConfigStore(io: io).config.tunnels.map(\.id), [a2.id, a1.id, h1.id, h2.id, e1.id])
        XCTAssertEqual(store.item(for: a1.id)?.state.isConnected, true)
        XCTAssertTrue(store.item(for: a1.id)?.activeProcess === liveHandle)
        XCTAssertEqual(liveHandle.sigtermCount, 0)
        XCTAssertEqual(harness.spawnedHandles.count, 1)

        // Cross-group drop onto collapsed group header updates group, syncs open draft, expands header, keeps tunnel live
        workspace.updateConnectionField(for: a1.id) { $0.localPortText = "18000" }
        XCTAssertTrue(workspace.isDirty(id: a1.id))
        workspace.setGroupCollapsed(true, for: "Homelab")
        XCTAssertTrue(workspace.isGroupCollapsed("Homelab"))

        XCTAssertTrue(workspace.moveTunnel(id: a1.id, toGroup: "Homelab"))
        XCTAssertEqual(store.items.map(\.id), [a2.id, h1.id, h2.id, a1.id, e1.id])
        XCTAssertEqual(store.item(for: a1.id)?.config.group, "Homelab")
        XCTAssertEqual(workspace.drafts[a1.id]?.group, "Homelab")
        XCTAssertFalse(workspace.isGroupCollapsed("Homelab"))
        XCTAssertEqual(store.item(for: a1.id)?.state.isConnected, true)
        XCTAssertTrue(store.item(for: a1.id)?.activeProcess === liveHandle)
        XCTAssertEqual(liveHandle.sigtermCount, 0)

        let reloadedAfterGroupDrop = ConfigStore(io: io)
        XCTAssertEqual(reloadedAfterGroupDrop.config.tunnels.map(\.id), [a2.id, h1.id, h2.id, a1.id, e1.id])
        XCTAssertEqual(reloadedAfterGroupDrop.config.tunnels.first { $0.id == a1.id }?.group, "Homelab")

        // Cross-group drop onto a tunnel row moves into target row's group without marking clean draft dirty
        workspace.revertDraft(for: a1.id)
        XCTAssertFalse(workspace.isDirty(id: a1.id))
        XCTAssertTrue(workspace.moveTunnel(id: a1.id, relativeTo: a2.id, edge: .before))
        XCTAssertEqual(store.items.map(\.id), [a1.id, a2.id, h1.id, h2.id, e1.id])
        XCTAssertEqual(store.item(for: a1.id)?.config.group, "AI Lab")
        XCTAssertFalse(workspace.isDirty(id: a1.id))
        XCTAssertEqual(workspace.draft(for: a1.id)?.group, "AI Lab")
        XCTAssertEqual(store.item(for: a1.id)?.state.isConnected, true)
        XCTAssertEqual(liveHandle.sigtermCount, 0)

        // Dropping sole group member onto its own group header is a safe no-op (does not move group position)
        XCTAssertFalse(workspace.moveTunnel(id: e1.id, toGroup: "Edge Proxy"))
        XCTAssertEqual(store.items.map(\.id), [a1.id, a2.id, h1.id, h2.id, e1.id])

        // Group header reorder moves entire contiguous block before/after target group and persists across reload
        XCTAssertTrue(workspace.moveGroup(named: "Homelab", relativeTo: "AI Lab", edge: .before))
        XCTAssertEqual(store.items.map(\.id), [h1.id, h2.id, a1.id, a2.id, e1.id])
        XCTAssertEqual(
            TunnelListGrouping.sections(from: store.items).map(\.name),
            ["Homelab", "AI Lab", "Edge Proxy"]
        )
        XCTAssertEqual(store.item(for: a1.id)?.state.isConnected, true)
        XCTAssertTrue(store.item(for: a1.id)?.activeProcess === liveHandle)
        XCTAssertEqual(liveHandle.sigtermCount, 0)
        XCTAssertEqual(harness.spawnedHandles.count, 1)

        let reloadedAfterGroupBefore = ConfigStore(io: io)
        let reloadedStore = TunnelStore(configStore: reloadedAfterGroupBefore, enableSystemMonitors: false)
        XCTAssertEqual(
            TunnelListGrouping.sections(from: reloadedStore.items).map(\.name),
            ["Homelab", "AI Lab", "Edge Proxy"]
        )
        XCTAssertEqual(reloadedAfterGroupBefore.config.tunnels.map(\.id), [h1.id, h2.id, a1.id, a2.id, e1.id])

        XCTAssertTrue(workspace.moveGroup(named: "Homelab", relativeTo: "Edge Proxy", edge: .after))
        XCTAssertEqual(store.items.map(\.id), [a1.id, a2.id, e1.id, h1.id, h2.id])
        XCTAssertEqual(
            TunnelListGrouping.sections(from: store.items).map(\.name),
            ["AI Lab", "Edge Proxy", "Homelab"]
        )
        XCTAssertEqual(ConfigStore(io: io).config.tunnels.map(\.id), [a1.id, a2.id, e1.id, h1.id, h2.id])
        XCTAssertEqual(store.item(for: a1.id)?.state.isConnected, true)
        XCTAssertEqual(liveHandle.sigtermCount, 0)
    }

    func testProactiveHealthCheckBatchesSessionsInSinglePass() async throws {
        let t1 = TunnelConfig(name: "Healthy", host: "h1.example.com", remotePort: 5432, localPort: 19432)
        let t2 = TunnelConfig(name: "Stale", host: "h2.example.com", remotePort: 6379, localPort: 19379)
        let configStore = try makeConfigStore(tunnels: [t1, t2])
        let harness = MockHarness()
        var driver = harness.makeDriver()

        let recordedBatches = OSAllocatedUnfairLock<[[HealthCheckSession]]>(initialState: [])
        driver.checkSessionsHealth = { sessions in
            recordedBatches.withLock { $0.append(sessions) }
            return sessions.map { $0.localPorts != [19379] }
        }

        let store = TunnelStore(configStore: configStore, driver: driver, enableSystemMonitors: false)
        store.connect(id: t1.id)
        store.connect(id: t2.id)

        await assertEventually {
            store.item(for: t1.id)?.state.isConnected == true && store.item(for: t2.id)?.state.isConnected == true
        }

        let healthyHandle = try XCTUnwrap(store.item(for: t1.id)?.activeProcess as? MockSSHProcessHandle)
        let staleHandle = try XCTUnwrap(store.item(for: t2.id)?.activeProcess as? MockSSHProcessHandle)

        store.proactivelyVerifyConnectedTunnels()

        await assertEventually { staleHandle.sigtermCount == 1 }
        XCTAssertEqual(healthyHandle.sigtermCount, 0)
        let batches = recordedBatches.withLock { $0 }
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches[0].map(\.pid), [healthyHandle.pid, staleHandle.pid])
        XCTAssertEqual(batches[0].map(\.localPorts), [[19432], [19379]])

        store.disconnectAllForExit()
    }
}
