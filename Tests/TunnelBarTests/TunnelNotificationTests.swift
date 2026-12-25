import Foundation
import os
import XCTest
@testable import TunnelBar

@MainActor
private final class MockNotificationSink: TunnelNotificationDelivering {
    var onOpenTunnel: (@MainActor (UUID) -> Void)?

    var currentAuthState: NotificationAuthorizationState
    var nextRequestResult: NotificationAuthorizationState

    private(set) var authorizationStateCallCount = 0
    private(set) var requestAuthorizationCallCount = 0
    private(set) var delivered: [TunnelNotificationPayload] = []

    init(
        currentAuthState: NotificationAuthorizationState = .notDetermined,
        nextRequestResult: NotificationAuthorizationState = .authorized
    ) {
        self.currentAuthState = currentAuthState
        self.nextRequestResult = nextRequestResult
    }

    func authorizationState() async -> NotificationAuthorizationState {
        authorizationStateCallCount += 1
        return currentAuthState
    }

    func requestAuthorization() async -> NotificationAuthorizationState {
        requestAuthorizationCallCount += 1
        currentAuthState = nextRequestResult
        return currentAuthState
    }

    func deliver(_ payload: TunnelNotificationPayload) async {
        delivered.append(payload)
    }

    func simulateBannerClick(_ payload: TunnelNotificationPayload) {
        onOpenTunnel?(payload.tunnelID)
    }

    func clearDelivered() {
        delivered.removeAll()
    }
}

private final class NotificationTestProcessHandle: SSHProcessHandle, Sendable {
    private struct State {
        var hasExited = false
        var exitCode: Int32?
        var waiters: [CheckedContinuation<Int32, Never>] = []
    }

    let pid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch
    let stderrBuffer: StderrRingBuffer
    private let state = OSAllocatedUnfairLock(initialState: State())

    var hasExited: Bool { state.withLock { $0.hasExited } }
    var exitCode: Int32? { state.withLock { $0.exitCode } }

    init(pid: pid_t, stderrBuffer: StderrRingBuffer) {
        self.pid = pid
        self.stderrBuffer = stderrBuffer
        self.spawnEpoch = stderrBuffer.beginStream()
    }

    func finish(exitCode: Int32, stderr: String = "") {
        if !stderr.isEmpty { stderrBuffer.append(stderr) }
        stderrBuffer.markEOF(token: spawnEpoch.token)
        let waiters: [CheckedContinuation<Int32, Never>] = state.withLock { s in
            guard !s.hasExited else { return [] }
            s.hasExited = true
            s.exitCode = exitCode
            defer { s.waiters.removeAll() }
            return s.waiters
        }
        waiters.forEach { $0.resume(returning: exitCode) }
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
        if !hasExited { finish(exitCode: 15) }
        return await waitForExit()
    }

    func sendSIGTERMIfAlive() { finish(exitCode: 15) }
    func sendSIGKILLIfAlive() { finish(exitCode: 9) }
}

private final class NotificationSleepGate: Sendable {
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
                if let existing = s.waiters.removeValue(forKey: id) { return existing }
                s.cancelled.insert(id)
                return nil
            }
            pending?.resume(throwing: CancellationError())
        }
    }

    func releaseAll() {
        let pending = state.withLock { s -> [CheckedContinuation<Void, Error>] in
            s.released = true
            defer { s.waiters.removeAll() }
            return Array(s.waiters.values)
        }
        pending.forEach { $0.resume() }
    }
}

private final class NotificationTestHarness: Sendable {
    private struct State {
        var nextPID: pid_t = 50_000
        var handlesByTunnelID: [UUID: [NotificationTestProcessHandle]] = [:]
        var busyPorts: [Int: (pid: pid_t, processName: String)] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func setBusyPort(_ port: Int, pid: pid_t, processName: String) {
        state.withLock { $0.busyPorts[port] = (pid, processName) }
    }

    func clearBusyPort(_ port: Int) {
        state.withLock { _ = $0.busyPorts.removeValue(forKey: port) }
    }

    func handles(for tunnelID: UUID) -> [NotificationTestProcessHandle] {
        state.withLock { $0.handlesByTunnelID[tunnelID] ?? [] }
    }

    func makeDriver(
        sleepGate: NotificationSleepGate? = nil,
        sleepDuration: Duration = .milliseconds(5)
    ) -> TunnelRuntimeDriver {
        TunnelRuntimeDriver(
            preflightPorts: { ports, _ in
                self.state.withLock { s in
                    for port in ports {
                        if let busy = s.busyPorts[port] {
                            return (port: port, result: .inUseByForeign(pid: busy.pid, processName: busy.processName))
                        }
                    }
                    return (port: ports.first ?? 0, result: .available)
                }
            },
            spawnSSH: { tunnel, _, _, stderrBuffer, _ in
                let handle = self.state.withLock { s -> NotificationTestProcessHandle in
                    s.nextPID += 1
                    let proc = NotificationTestProcessHandle(pid: s.nextPID, stderrBuffer: stderrBuffer)
                    s.handlesByTunnelID[tunnel.id, default: []].append(proc)
                    return proc
                }
                return handle
            },
            probeReady: { _, _ in true },
            detectShadow: { _, _ in nil },
            sweepLeftovers: { _, _ in [] },
            validateFileExists: { _ in true },
            now: { Date() },
            sleep: { _ in
                if let sleepGate {
                    try await sleepGate.wait()
                } else {
                    try await Task.sleep(for: sleepDuration)
                }
            },
            readinessTimeout: .seconds(15),
            readinessPollInterval: .milliseconds(5),
            stableUptimeThreshold: 60.0,
            stderrEOFDrainTimeout: .milliseconds(100),
            disconnectDrainTimeout: .seconds(2),
            hostStaggerDelay: .zero
        )
    }
}

@MainActor
final class TunnelNotificationTests: XCTestCase {
    private func makeLocalizer(language: AppLanguage = .english) -> Localizer {
        Localizer(
            language: language,
            locator: ResourceLocator(),
            userDefaults: nil,
            syncDefaultsOnInit: false
        )
    }

    private func makeConfigStore(tunnels: [TunnelConfig], global: GlobalConfig) throws -> ConfigStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-notify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let io = ConfigFileIO(fileURL: dir.appendingPathComponent("config.json"))
        try io.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: tunnels, global: global))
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
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    func testDisabledByDefaultNeverRequestsAuthorizationOrDeliversNotifications() async throws {
        let tunnel = TunnelConfig(name: "Prod Postgres", host: "db.example.com", remotePort: 5432, localPort: 15432)
        let configStore = try makeConfigStore(tunnels: [tunnel], global: GlobalConfig())
        XCTAssertFalse(configStore.config.global.notifyOnTunnelEvents)

        let sink = MockNotificationSink(currentAuthState: .notDetermined, nextRequestResult: .authorized)
        let manager = TunnelNotificationManager(
            localizer: makeLocalizer(),
            sink: sink,
            debounceWindow: .milliseconds(30),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let harness = NotificationTestHarness()
        harness.setBusyPort(15432, pid: 48210, processName: "postgres")
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        let authResult = await manager.requestAuthorizationIfNeeded()
        XCTAssertEqual(authResult, .notDetermined)
        XCTAssertEqual(sink.authorizationStateCallCount, 0)
        XCTAssertEqual(sink.requestAuthorizationCallCount, 0)

        store.connect(id: tunnel.id)
        let failed = await waitUntil { store.item(for: tunnel.id)?.state.isFailed == true }
        XCTAssertTrue(failed)

        harness.clearBusyPort(15432)
        store.connect(id: tunnel.id)
        let connected = await waitUntil { store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertTrue(connected)

        harness.handles(for: tunnel.id).first?.finish(exitCode: 255, stderr: "Connection reset by peer\n")
        let recovered = await waitUntil { harness.handles(for: tunnel.id).count == 2 && store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertTrue(recovered)

        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(sink.requestAuthorizationCallCount, 0)
        XCTAssertEqual(sink.authorizationStateCallCount, 0)
        XCTAssertTrue(sink.delivered.isEmpty)

        // Verify the real SystemTunnelNotificationSink guards UNUserNotificationCenter in swift test.
        XCTAssertFalse(SystemTunnelNotificationSink.isSupportedBundle)
        let systemSink = SystemTunnelNotificationSink()
        let sysAuth = await systemSink.authorizationState()
        let sysRequested = await systemSink.requestAuthorization()
        XCTAssertEqual(sysAuth, .unavailable)
        XCTAssertEqual(sysRequested, .unavailable)
        await systemSink.deliver(TunnelNotificationPayload(
            identifier: "test",
            kind: .failure,
            title: "Test",
            body: "Body",
            tunnelID: tunnel.id
        ))
    }

    func testAuthorizationOptInRequestsOnceAndTracksDeniedState() async throws {
        let configStore = try makeConfigStore(tunnels: [], global: GlobalConfig(notifyOnTunnelEvents: false))
        let sink = MockNotificationSink(currentAuthState: .notDetermined, nextRequestResult: .denied)
        let manager = TunnelNotificationManager(
            localizer: makeLocalizer(),
            sink: sink,
            debounceWindow: .milliseconds(30),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        _ = await manager.requestAuthorizationIfNeeded()
        XCTAssertEqual(sink.requestAuthorizationCallCount, 0)

        var updated = configStore.config.global
        updated.notifyOnTunnelEvents = true
        configStore.updateGlobal(updated)

        let first = await manager.requestAuthorizationIfNeeded()
        XCTAssertEqual(first, .denied)
        XCTAssertEqual(manager.authorizationState, .denied)
        XCTAssertEqual(sink.requestAuthorizationCallCount, 1)

        let second = await manager.requestAuthorizationIfNeeded()
        XCTAssertEqual(second, .denied)
        XCTAssertEqual(sink.requestAuthorizationCallCount, 1)

        sink.currentAuthState = .authorized
        let refreshed = await manager.refreshAuthorizationState()
        XCTAssertEqual(refreshed, .authorized)
        XCTAssertEqual(manager.authorizationState, .authorized)
        XCTAssertEqual(sink.requestAuthorizationCallCount, 1)
    }

    func testZeroNotificationsOnNormalConnectManualDisconnectAndPostDisconnectConnect() async throws {
        let tunnel = TunnelConfig(name: "Prod API", host: "api.example.com", remotePort: 8080, localPort: 18080)
        let configStore = try makeConfigStore(
            tunnels: [tunnel],
            global: GlobalConfig(autoReconnect: true, reconnectMaxAttempts: 3, notifyOnTunnelEvents: true)
        )
        let sink = MockNotificationSink(currentAuthState: .authorized)
        let manager = TunnelNotificationManager(
            localizer: makeLocalizer(),
            sink: sink,
            debounceWindow: .milliseconds(30),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let sleepGate = NotificationSleepGate()
        defer { sleepGate.releaseAll() }
        let harness = NotificationTestHarness()
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(sleepGate: sleepGate),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        // Normal initial .disconnected -> .connecting -> .connected produces 0 notifications.
        store.connect(id: tunnel.id)
        let connected = await waitUntil { store.item(for: tunnel.id)?.state.isConnected == true }
        XCTAssertTrue(connected)
        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertTrue(sink.delivered.isEmpty)

        // Manual disconnect produces 0 notifications.
        store.disconnect(id: tunnel.id)
        let disconnected = await waitUntil { store.item(for: tunnel.id)?.state == .disconnected }
        XCTAssertTrue(disconnected)
        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertTrue(sink.delivered.isEmpty)

        // Drop enters .reconnecting, user manually disconnects, then manually reconnects: 0 notifications.
        store.connect(id: tunnel.id)
        let reconnectedFirst = await waitUntil {
            harness.handles(for: tunnel.id).count == 2 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertTrue(reconnectedFirst)

        harness.handles(for: tunnel.id)[1].finish(exitCode: 255, stderr: "Connection reset by peer\n")
        let enteredReconnecting = await waitUntil {
            if case .reconnecting = store.item(for: tunnel.id)?.state { return true }
            return false
        }
        XCTAssertTrue(enteredReconnecting)

        store.disconnect(id: tunnel.id)
        let manualStopped = await waitUntil { store.item(for: tunnel.id)?.state == .disconnected }
        XCTAssertTrue(manualStopped)

        store.connect(id: tunnel.id)
        let manualReconnected = await waitUntil {
            harness.handles(for: tunnel.id).count == 3 && store.item(for: tunnel.id)?.state.isConnected == true
        }
        XCTAssertTrue(manualReconnected)

        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertTrue(sink.delivered.isEmpty)
    }

    func testSingleFailureNotificationCarriesTunnelIDAndLocalizedEnAndZhHansCopy() async throws {
        let enTunnel = TunnelConfig(name: "Prod Postgres", host: "db.example.com", remotePort: 5432, localPort: 15432)
        let zhTunnel = TunnelConfig(name: "生产数据库", host: "db2.example.com", remotePort: 5432, localPort: 15433)
        let configStore = try makeConfigStore(
            tunnels: [enTunnel, zhTunnel],
            global: GlobalConfig(notifyOnTunnelEvents: true)
        )
        let localizer = makeLocalizer(language: .english)
        let sink = MockNotificationSink(currentAuthState: .authorized)
        let manager = TunnelNotificationManager(
            localizer: localizer,
            sink: sink,
            debounceWindow: .milliseconds(35),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let harness = NotificationTestHarness()
        harness.setBusyPort(15432, pid: 48210, processName: "postgres")
        harness.setBusyPort(15433, pid: 48210, processName: "postgres")
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        store.connect(id: enTunnel.id)
        let enDelivered = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(enDelivered)

        let first = try XCTUnwrap(sink.delivered.first)
        XCTAssertEqual(first.kind, .failure)
        XCTAssertEqual(first.tunnelID, enTunnel.id)
        XCTAssertEqual(first.userInfo[TunnelNotificationKeys.tunnelID], enTunnel.id.uuidString)
        XCTAssertEqual(first.title, "Prod Postgres failed")
        XCTAssertEqual(first.body, "Local port 15432 is already in use by postgres (PID 48210).")

        localizer.language = .simplifiedChinese
        store.connect(id: zhTunnel.id)
        let zhDelivered = await waitUntil { sink.delivered.count == 2 }
        XCTAssertTrue(zhDelivered)

        let second = sink.delivered[1]
        XCTAssertEqual(second.kind, .failure)
        XCTAssertEqual(second.tunnelID, zhTunnel.id)
        XCTAssertEqual(second.userInfo[TunnelNotificationKeys.tunnelID], zhTunnel.id.uuidString)
        XCTAssertEqual(second.title, "生产数据库 连接失败")
        XCTAssertEqual(second.body, "本地端口 15433 已被 postgres（PID 48210）占用。")
    }

    func testBurstOfFiveSimultaneousFailuresCoalescesIntoOneSummaryNotification() async throws {
        let tunnels = (1...5).map { idx in
            TunnelConfig(name: "Tunnel \(idx)", host: "host\(idx).example.com", remotePort: 5432, localPort: 16000 + idx)
        }
        let configStore = try makeConfigStore(tunnels: tunnels, global: GlobalConfig(notifyOnTunnelEvents: true))
        let localizer = makeLocalizer(language: .english)
        let sink = MockNotificationSink(currentAuthState: .authorized)
        let manager = TunnelNotificationManager(
            localizer: localizer,
            sink: sink,
            debounceWindow: .milliseconds(50),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let harness = NotificationTestHarness()
        for tunnel in tunnels {
            harness.setBusyPort(tunnel.localPort, pid: 55100, processName: "redis-server")
        }
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        store.connectAll()

        let deliveredOnce = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(deliveredOnce)
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(sink.delivered.count, 1, "All 5 simultaneous failures must coalesce into exactly 1 banner")

        let summary = try XCTUnwrap(sink.delivered.first)
        XCTAssertEqual(summary.kind, .failure)
        XCTAssertEqual(summary.title, "5 tunnels failed")
        XCTAssertTrue(summary.body.contains("(+2 more)"), "Expected overflow indicator in body: \(summary.body)")
        XCTAssertTrue(summary.body.contains("redis-server"), "Expected concise failure detail in body: \(summary.body)")
        XCTAssertTrue(tunnels.map(\.id).contains(summary.tunnelID))
        XCTAssertEqual(summary.userInfo[TunnelNotificationKeys.tunnelID], summary.tunnelID.uuidString)

        // Verify zh-Hans multi-tunnel coalescing wording as well.
        sink.clearDelivered()
        localizer.language = .simplifiedChinese
        for idx in 0..<3 {
            let t = tunnels[idx]
            manager.handleStateTransition(
                tunnel: t,
                from: .connecting(pid: nil, startedAt: Date()),
                to: .failed(.authenticationFailed(detail: "Permission denied"))
            )
        }
        let zhDelivered = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(zhDelivered)
        let zhSummary = try XCTUnwrap(sink.delivered.first)
        XCTAssertEqual(zhSummary.title, "3 条隧道连接失败")
        XCTAssertEqual(zhSummary.tunnelID, tunnels[0].id)
        XCTAssertTrue(zhSummary.body.hasPrefix("Tunnel 1、Tunnel 2、Tunnel 3："), "Unexpected zh-Hans batch body: \(zhSummary.body)")
    }

    func testRecoveryNotificationFiresOnlyAfterReconnectingAndCoalescesWakeRecoveries() async throws {
        let t1 = TunnelConfig(name: "Prod Postgres", host: "db.example.com", remotePort: 5432, localPort: 17001)
        let t2 = TunnelConfig(name: "Staging Redis", host: "redis.example.com", remotePort: 6379, localPort: 17002)
        let t3 = TunnelConfig(name: "Metrics", host: "metrics.example.com", remotePort: 3000, localPort: 17003)
        let configStore = try makeConfigStore(
            tunnels: [t1, t2, t3],
            global: GlobalConfig(
                autoReconnect: true,
                reconnectMaxAttempts: 5,
                reconnectBaseDelaySeconds: 10.0,
                reconnectMaxDelaySeconds: 30.0,
                notifyOnTunnelEvents: true
            )
        )
        let sink = MockNotificationSink(currentAuthState: .authorized)
        let manager = TunnelNotificationManager(
            localizer: makeLocalizer(language: .english),
            sink: sink,
            debounceWindow: .milliseconds(50),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let sleepGate = NotificationSleepGate()
        defer { sleepGate.releaseAll() }
        let harness = NotificationTestHarness()
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(sleepGate: sleepGate),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        // Initial connect of all 3 must produce zero notifications.
        store.connectAll()
        let allConnected = await waitUntil { store.connectedCount == 3 }
        XCTAssertTrue(allConnected)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(sink.delivered.isEmpty)

        // Single drop -> reconnecting -> wake recovers 1 tunnel.
        harness.handles(for: t1.id).first?.finish(exitCode: 255, stderr: "Broken pipe\n")
        let t1Reconnecting = await waitUntil {
            if case .reconnecting = store.item(for: t1.id)?.state { return true }
            return false
        }
        XCTAssertTrue(t1Reconnecting)

        store.handleDidWake()
        let singleRecovered = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(singleRecovered)
        let singlePayload = try XCTUnwrap(sink.delivered.first)
        XCTAssertEqual(singlePayload.kind, .recovery)
        XCTAssertEqual(singlePayload.title, "Prod Postgres reconnected")
        XCTAssertEqual(singlePayload.body, "Tunnel connection restored.")
        XCTAssertEqual(singlePayload.tunnelID, t1.id)
        XCTAssertEqual(singlePayload.userInfo[TunnelNotificationKeys.tunnelID], t1.id.uuidString)

        // Multi-tunnel wake recovery: all 3 drop into .reconnecting, then wake together -> 1 coalesced banner.
        sink.clearDelivered()
        harness.handles(for: t1.id).last?.finish(exitCode: 255, stderr: "Connection reset\n")
        harness.handles(for: t2.id).last?.finish(exitCode: 255, stderr: "Connection reset\n")
        harness.handles(for: t3.id).last?.finish(exitCode: 255, stderr: "Connection reset\n")

        let allReconnecting = await waitUntil {
            [t1.id, t2.id, t3.id].allSatisfy { id in
                if case .reconnecting = store.item(for: id)?.state { return true }
                return false
            }
        }
        XCTAssertTrue(allReconnecting)

        store.handleDidWake()
        let batchRecovered = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(batchRecovered)
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(sink.delivered.count, 1, "All 3 wake recoveries must coalesce into 1 summary banner")

        let batchPayload = try XCTUnwrap(sink.delivered.first)
        XCTAssertEqual(batchPayload.kind, .recovery)
        XCTAssertEqual(batchPayload.title, "3 tunnels reconnected")
        XCTAssertTrue(batchPayload.body.contains("Prod Postgres"))
        XCTAssertTrue(batchPayload.body.contains("Staging Redis"))
        XCTAssertTrue(batchPayload.body.contains("Metrics"))
    }

    func testOfflineStallRecoveryNotifiesOnceAndStopCancelsPendingFlush() async throws {
        let tunnel = TunnelConfig(name: "Offline DB", host: "db.example.com", remotePort: 5432, localPort: 17100)
        let configStore = try makeConfigStore(
            tunnels: [tunnel],
            global: GlobalConfig(autoReconnect: true, notifyOnTunnelEvents: true)
        )
        let sink = MockNotificationSink(currentAuthState: .authorized)
        let manager = TunnelNotificationManager(
            localizer: makeLocalizer(),
            sink: sink,
            debounceWindow: .milliseconds(40),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let harness = NotificationTestHarness()
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: false, interfaceSignature: ""))
        store.connect(id: tunnel.id)
        let waitingOffline = await waitUntil {
            if case .reconnecting(_, _, _, let waiting, _) = store.item(for: tunnel.id)?.state {
                return waiting
            }
            return false
        }
        XCTAssertTrue(waitingOffline)

        store.handleNetworkPathChange(NetworkPathSnapshot(isReachable: true, interfaceSignature: "en0:wifi"))
        let deliveredRecovery = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(deliveredRecovery)
        XCTAssertEqual(sink.delivered.first?.title, "Offline DB reconnected")

        // Pending failure cancelled cleanly on disconnectAllForExit() / stop().
        sink.clearDelivered()
        store.transition(try XCTUnwrap(store.item(for: tunnel.id)), to: .failed(.sshDetached))
        store.disconnectAllForExit()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(sink.delivered.isEmpty, "stop() must cancel pending debounce flushes")
    }

    func testBannerClickHandlerInvokesOnOpenTunnelAndExpandsDiagnostics() async throws {
        let tunnel = TunnelConfig(name: "Analytics DB", host: "analytics.example.com", remotePort: 5432, localPort: 17200)
        let configStore = try makeConfigStore(tunnels: [tunnel], global: GlobalConfig(notifyOnTunnelEvents: true))
        let sink = MockNotificationSink(currentAuthState: .authorized)
        var openedIDs: [UUID] = []

        let manager = TunnelNotificationManager(
            localizer: makeLocalizer(),
            sink: sink,
            debounceWindow: .milliseconds(25),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let store = TunnelStore(
            configStore: configStore,
            driver: NotificationTestHarness().makeDriver(),
            enableSystemMonitors: false,
            notificationManager: manager
        )
        manager.onOpenTunnel = { [weak store] id in
            openedIDs.append(id)
            store?.setLogDrawerExpanded(true, for: id)
        }

        let item = try XCTUnwrap(store.item(for: tunnel.id))
        XCTAssertFalse(item.isLogDrawerExpanded)

        store.transition(item, to: .failed(.authenticationFailed(detail: "Permission denied")))
        let delivered = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(delivered)
        let payload = try XCTUnwrap(sink.delivered.first)

        // Click via sink delegate callback.
        sink.simulateBannerClick(payload)
        XCTAssertEqual(openedIDs, [tunnel.id])
        XCTAssertTrue(item.isLogDrawerExpanded)

        // Direct userInfo handling + malformed userInfo rejection.
        XCTAssertTrue(manager.handleNotificationResponse(userInfo: payload.userInfo))
        XCTAssertEqual(openedIDs, [tunnel.id, tunnel.id])
        XCTAssertFalse(manager.handleNotificationResponse(userInfo: [TunnelNotificationKeys.tunnelID: "not-a-uuid"]))
        XCTAssertFalse(manager.handleNotificationResponse(userInfo: [:]))
        XCTAssertEqual(openedIDs.count, 2)
    }

    func testStaleCancellationManualRetryAfterFailureUntitledFallbackAndMixedBuckets() async throws {
        let t1 = TunnelConfig(name: "Retryable", host: "retry.example.com", remotePort: 5432, localPort: 17301)
        let t2 = TunnelConfig(name: "", host: "unnamed.example.com", remotePort: 6379, localPort: 17302)
        let t3 = TunnelConfig(name: "", host: "", remotePort: 0, localPort: 17303)
        let configStore = try makeConfigStore(tunnels: [t1, t2, t3], global: GlobalConfig(notifyOnTunnelEvents: true))
        let localizer = makeLocalizer(language: .english)
        let sink = MockNotificationSink(currentAuthState: .authorized)
        let manager = TunnelNotificationManager(
            localizer: localizer,
            sink: sink,
            debounceWindow: .milliseconds(45),
            isEnabled: { configStore.config.global.notifyOnTunnelEvents }
        )
        defer { manager.stop() }

        let harness = NotificationTestHarness()
        harness.setBusyPort(17301, pid: 88100, processName: "postgres")
        let store = TunnelStore(
            configStore: configStore,
            driver: harness.makeDriver(),
            enableSystemMonitors: false,
            notificationManager: manager
        )

        // Fail, then immediately recover before debounce expires: stale failure is suppressed.
        let item1 = try XCTUnwrap(store.item(for: t1.id))
        store.transition(item1, to: .failed(.sshDetached))
        store.transition(item1, to: .connected(pid: 9001, connectedAt: Date()))
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(sink.delivered.isEmpty)

        // Manual retry after terminal failure must NOT fire a recovery banner.
        store.disconnect(id: t1.id)
        store.connect(id: t1.id)
        let failedDelivered = await waitUntil { sink.delivered.count == 1 }
        XCTAssertTrue(failedDelivered)
        XCTAssertEqual(sink.delivered.first?.kind, .failure)

        harness.clearBusyPort(17301)
        store.connect(id: t1.id)
        let manuallyRecovered = await waitUntil { store.item(for: t1.id)?.state.isConnected == true }
        XCTAssertTrue(manuallyRecovered)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(sink.delivered.count, 1, "Manual connect after .failed must not emit a recovery banner")

        // Mixed failure + recovery within same window deliver cleanly in separate buckets, with untitled fallbacks.
        sink.clearDelivered()
        manager.handleStateTransition(
            tunnel: t2,
            from: .connecting(pid: nil, startedAt: Date()),
            to: .failed(.sshDetached)
        )
        manager.handleStateTransition(
            tunnel: t3,
            from: .connected(pid: 9002, connectedAt: Date()),
            to: .reconnecting(attempt: 1, maxAttempts: 5, nextRetryAt: nil, waitingForNetwork: false, lastFailure: nil)
        )
        manager.handleStateTransition(
            tunnel: t3,
            from: .connecting(pid: 9003, startedAt: Date()),
            to: .connected(pid: 9003, connectedAt: Date())
        )
        let bothDelivered = await waitUntil { sink.delivered.count == 2 }
        XCTAssertTrue(bothDelivered)
        let failureBanner = try XCTUnwrap(sink.delivered.first { $0.kind == .failure })
        let recoveryBanner = try XCTUnwrap(sink.delivered.first { $0.kind == .recovery })
        XCTAssertEqual(failureBanner.title, "unnamed.example.com:6379 failed")
        XCTAssertEqual(recoveryBanner.title, "Untitled Tunnel reconnected")
    }

    func testTwentySimultaneousFailureTransitionsStayUnderTwoMillisecondsOnMainActor() async throws {
        let localizer = makeLocalizer(language: .english)
        let clock = ContinuousClock()
        var baselineSamplesMs: [Double] = []
        var enabledSamplesMs: [Double] = []

        func durationMs(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000.0
                + Double(duration.components.attoseconds) / 1e15
        }

        // 1 warmup + 7 interleaved runs comparing baseline (no manager) vs enabled notifications.
        for run in 0..<8 {
            let tunnels = (1...20).map { idx in
                TunnelConfig(name: "Service \(idx)", host: "svc\(idx).example.com", remotePort: 5000 + idx, localPort: 20000 + idx)
            }
            let connectingState = TunnelRuntimeState.connecting(pid: 60000, startedAt: Date())

            let baseConfigStore = try makeConfigStore(tunnels: tunnels, global: GlobalConfig(notifyOnTunnelEvents: false))
            let baseStore = TunnelStore(
                configStore: baseConfigStore,
                driver: NotificationTestHarness().makeDriver(),
                enableSystemMonitors: false,
                notificationManager: nil
            )
            let baseItems = baseStore.items
            for item in baseItems { item.setState(connectingState) }

            let baseStart = clock.now
            for (idx, item) in baseItems.enumerated() {
                baseStore.transition(
                    item,
                    to: .failed(.localPortInUse(port: 20001 + idx, pid: pid_t(70000 + idx), processName: "node"))
                )
            }
            let baseMs = durationMs(baseStart.duration(to: clock.now))
            XCTAssertEqual(baseStore.failedCount, 20)

            let configStore = try makeConfigStore(tunnels: tunnels, global: GlobalConfig(notifyOnTunnelEvents: true))
            let sink = MockNotificationSink(currentAuthState: .authorized)
            let manager = TunnelNotificationManager(
                localizer: localizer,
                sink: sink,
                debounceWindow: .milliseconds(25),
                isEnabled: { configStore.config.global.notifyOnTunnelEvents }
            )
            let store = TunnelStore(
                configStore: configStore,
                driver: NotificationTestHarness().makeDriver(),
                enableSystemMonitors: false,
                notificationManager: manager
            )
            let items = store.items
            for item in items { item.setState(connectingState) }

            let start = clock.now
            for (idx, item) in items.enumerated() {
                store.transition(
                    item,
                    to: .failed(.localPortInUse(port: 20001 + idx, pid: pid_t(70000 + idx), processName: "node"))
                )
            }
            let elapsedMs = durationMs(start.duration(to: clock.now))

            XCTAssertEqual(store.failedCount, 20)
            let flushed = await waitUntil { sink.delivered.count == 1 }
            XCTAssertTrue(flushed)
            XCTAssertEqual(sink.delivered.first?.title, "20 tunnels failed")
            manager.stop()

            if run > 0 {
                baselineSamplesMs.append(baseMs)
                enabledSamplesMs.append(elapsedMs)
            }
        }

        let sortedBase = baselineSamplesMs.sorted()
        let baseMedianMs = sortedBase[sortedBase.count / 2]
        let baseMinMs = try XCTUnwrap(sortedBase.first)
        let baseMaxMs = try XCTUnwrap(sortedBase.last)

        let sortedEnabled = enabledSamplesMs.sorted()
        let medianMs = sortedEnabled[sortedEnabled.count / 2]
        let minMs = try XCTUnwrap(sortedEnabled.first)
        let maxMs = try XCTUnwrap(sortedEnabled.last)

        print(
            "[Perf] notify20SimultaneousFailures(n=7): enabled median=\(String(format: "%.3f", medianMs)) ms "
                + "(range=\(String(format: "%.3f", minMs))..\(String(format: "%.3f", maxMs)) ms) "
                + "vs baseline median=\(String(format: "%.3f", baseMedianMs)) ms "
                + "(range=\(String(format: "%.3f", baseMinMs))..\(String(format: "%.3f", baseMaxMs)) ms)"
        )

        XCTAssertLessThan(medianMs, 2.0, "20 simultaneous failure transitions exceeded 2.0 ms median: \(medianMs) ms (range \(minMs)...\(maxMs) ms)")
        XCTAssertLessThan(maxMs, 2.0, "20 simultaneous failure transitions exceeded 2.0 ms max: \(maxMs) ms")
    }
}
