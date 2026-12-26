import Darwin
import Foundation
import Observation
import os

enum TunnelRuntimeState: Equatable, Sendable {
    case disconnected
    case connecting(pid: pid_t?, startedAt: Date)
    case connected(pid: pid_t, connectedAt: Date)
    case disconnecting(pid: pid_t?)
    case reconnecting(
        attempt: Int,
        maxAttempts: Int,
        nextRetryAt: Date?,
        waitingForNetwork: Bool,
        lastFailure: TunnelFailure?
    )
    case failed(TunnelFailure)

    var isRunningOrPending: Bool {
        switch self {
        case .connecting, .connected, .disconnecting, .reconnecting: true
        case .disconnected, .failed: false
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isPending: Bool {
        switch self {
        case .connecting, .reconnecting, .disconnecting: true
        case .disconnected, .connected, .failed: false
        }
    }
}

enum TunnelWarning: Equatable, Sendable {
    case remoteTargetRefused(remoteHost: String, remotePort: Int, lastSeenAt: Date)
    case portShadowed(port: Int, processName: String?, pid: pid_t?, listenAddress: String)
}

enum InvalidConfigReason: Equatable, Sendable {
    case emptyHost, emptyPorts, emptyRules, unsupportedForwardType, invalidCharactersInTarget, emptyPassword
    case invalidPort(Int), duplicateLocalPort(port: Int, otherTunnelName: String), missingIdentityFile(String)
}

enum TunnelFailure: Equatable, Sendable {
    case invalidConfiguration(InvalidConfigReason)
    case localPortInUse(port: Int, pid: pid_t?, processName: String?)
    case sshConfigForwardConflict(port: Int)
    case sshConfigError(detail: String)
    case authenticationFailed(detail: String)
    case hostKeyVerificationFailed(detail: String)
    case sshDetached
    case connectionRefusedOrUnreachable(detail: String)
    case connectionTimedOut(seconds: Int)
    case connectionDropped(code: Int32, stderrTail: String)
    case reconnectExhausted(attempts: Int, lastDetail: String?)

    var isRetryable: Bool {
        switch self {
        case .connectionRefusedOrUnreachable, .connectionTimedOut, .connectionDropped: true
        default: false
        }
    }
}

protocol SSHProcessHandle: AnyObject, Sendable {
    var pid: pid_t { get }
    var hasExited: Bool { get }
    var exitCode: Int32? { get }
    var spawnEpoch: StderrRingBuffer.StreamEpoch { get }

    func waitForExit() async -> Int32
    @discardableResult
    func terminateAndDrain(timeout: Duration) async -> Int32
    func sendSIGTERMIfAlive()
    func sendSIGKILLIfAlive()
}

final class ManagedSSHProcess: SSHProcessHandle, @unchecked Sendable {
    private struct ExitState {
        var hasExited = false
        var exitCode: Int32?
        var waiters: [CheckedContinuation<Int32, Never>] = []
    }

    let pid: pid_t
    let pgid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch

    private let tunnelID: UUID?
    private let process: Process
    private let stderrPipe: Pipe
    private let exitState: OSAllocatedUnfairLock<ExitState>

    var hasExited: Bool { exitState.withLock { $0.hasExited } }
    var exitCode: Int32? { exitState.withLock { $0.exitCode } }
    private var signalTarget: pid_t { pgid == pid ? -pid : pid }

    private init(
        process: Process,
        stderrPipe: Pipe,
        tunnelID: UUID?,
        spawnEpoch: StderrRingBuffer.StreamEpoch,
        exitState: OSAllocatedUnfairLock<ExitState>
    ) {
        let pid = process.processIdentifier
        let rawPGID = Darwin.getpgid(pid)
        self.process = process
        self.stderrPipe = stderrPipe
        self.pid = pid
        self.pgid = rawPGID > 0 ? rawPGID : pid
        self.tunnelID = tunnelID
        self.spawnEpoch = spawnEpoch
        self.exitState = exitState
    }

    static func launch(
        arguments: [String],
        environment: [String: String],
        stderrBuffer: StderrRingBuffer,
        tunnelID: UUID? = nil,
        executablePath: String = SSHCommandBuilder.sshExecutablePath,
        onStderrText: (@Sendable (String) -> Void)? = nil
    ) throws -> ManagedSSHProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let epoch = stderrBuffer.beginStream()
        let exitState = OSAllocatedUnfairLock(initialState: ExitState())

        process.terminationHandler = { terminated in
            let code = terminated.terminationStatus
            let waiters: [CheckedContinuation<Int32, Never>] = exitState.withLock { s in
                guard !s.hasExited else { return [] }
                s.hasExited = true
                s.exitCode = code
                defer { s.waiters.removeAll() }
                return s.waiters
            }
            waiters.forEach { $0.resume(returning: code) }
        }

        let readHandle = stderrPipe.fileHandleForReading
        readHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                try? handle.close()
                stderrBuffer.markEOF(token: epoch.token)
                return
            }
            stderrBuffer.append(data)
            onStderrText?(String(decoding: data, as: UTF8.self))
        }

        do {
            try process.run()
        } catch {
            readHandle.readabilityHandler = nil
            stderrBuffer.markEOF(token: epoch.token)
            throw error
        }
        try? stderrPipe.fileHandleForWriting.close()
        return ManagedSSHProcess(process: process, stderrPipe: stderrPipe, tunnelID: tunnelID, spawnEpoch: epoch, exitState: exitState)
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let immediate: Int32? = exitState.withLock { s in
                if s.hasExited { return s.exitCode ?? 0 }
                s.waiters.append(continuation)
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }

    @discardableResult
    func terminateAndDrain(timeout: Duration = .seconds(2)) async -> Int32 {
        if let code = exitCode { return code }
        sendSIGTERMIfAlive()
        let escalator = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { self?.sendSIGKILLIfAlive() }
        }
        let code = await waitForExit()
        escalator.cancel()
        return code
    }

    func sendSIGTERMIfAlive() {
        exitState.withLock { if !$0.hasExited { _ = Darwin.kill(signalTarget, SIGTERM) } }
    }

    func sendSIGKILLIfAlive() {
        guard exitState.withLock({ !$0.hasExited }) else { return }
        if let tunnelID, !ProcessArgsInspector.matchesV2TunnelMarker(pid: pid, expectedID: tunnelID) {
            return
        }
        exitState.withLock { if !$0.hasExited { _ = Darwin.kill(signalTarget, SIGKILL) } }
    }
}

final class WakeSignal<Value: Sendable>: Sendable {
    private struct State {
        var nextToken: UInt64 = 0
        var activeToken: UInt64?
        var continuation: CheckedContinuation<Value, Never>?
        var pendingValue: Value?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func signal(_ value: Value) {
        let cont = state.withLock { s -> CheckedContinuation<Value, Never>? in
            guard let existing = popActive(&s, clearPending: true) else { s.pendingValue = value; return nil }
            return existing
        }
        cont?.resume(returning: value)
    }

    func reset(resolvingWith value: Value) {
        state.withLock { popActive(&$0, clearPending: true) }?.resume(returning: value)
    }

    func clearPending() { state.withLock { $0.pendingValue = nil } }

    func wait(onCancel cancelValue: Value) async -> Value {
        await wait(token: allocateToken(), onCancel: cancelValue)
    }

    func wait(
        timeout: Duration,
        timeoutValue: Value,
        cancelValue: Value,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> Value {
        let token = allocateToken()
        let timerTask = Task { [self] in
            do {
                try await sleep(timeout)
                if !Task.isCancelled { resumeIfMatching(token: token, value: timeoutValue) }
            } catch {
                resumeIfMatching(token: token, value: cancelValue)
            }
        }
        defer { timerTask.cancel() }
        return await wait(token: token, onCancel: cancelValue)
    }

    private func allocateToken() -> UInt64 {
        state.withLock { $0.nextToken &+= 1; return $0.nextToken }
    }

    private func popActive(_ s: inout State, clearPending: Bool) -> CheckedContinuation<Value, Never>? {
        if clearPending { s.pendingValue = nil }
        s.activeToken = nil
        defer { s.continuation = nil }
        return s.continuation
    }

    private func resumeIfMatching(token: UInt64, value: Value) {
        state.withLock { s -> CheckedContinuation<Value, Never>? in
            s.activeToken == token ? popActive(&s, clearPending: false) : nil
        }?.resume(returning: value)
    }

    private func wait(token: UInt64, onCancel cancelValue: Value) async -> Value {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediate: Value? = state.withLock { s in
                    if let pending = s.pendingValue { s.pendingValue = nil; return pending }
                    if Task.isCancelled { return cancelValue }
                    s.activeToken = token
                    s.continuation = continuation
                    return nil
                }
                if let immediate { continuation.resume(returning: immediate) }
            }
        } onCancel: {
            resumeIfMatching(token: token, value: cancelValue)
        }
    }
}

extension WakeSignal where Value == Void {
    func signal() { signal(()) }
    func reset() { reset(resolvingWith: ()) }
    func wait() async { await wait(onCancel: ()) }
}

@MainActor
@Observable
final class TunnelItem: Identifiable {
    nonisolated let id: UUID
    var config: TunnelConfig
    private(set) var state: TunnelRuntimeState = .disconnected
    private(set) var stateTransitionCount: UInt64 = 0
    private(set) var warning: TunnelWarning?
    private(set) var linkQuality: TunnelLinkQualitySnapshot?
    private(set) var lastConnectedAt: Date?
    var reconnectAttemptCount = 0
    private(set) var stderrRevision: UInt64 = 0
    var isLogDrawerExpanded = false

    let stderrBuffer = StderrRingBuffer(capacity: 65_536)

    @ObservationIgnored var generation: UInt64 = 0
    @ObservationIgnored var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored var activeProcess: (any SSHProcessHandle)?
    @ObservationIgnored var logFlushTask: Task<Void, Never>?
    @ObservationIgnored var shadowCheckTask: Task<Void, Never>?
    @ObservationIgnored var lastRefusedWarningOffset: UInt64 = 0

    var stderrSnapshot: String {
        _ = stderrRevision
        return stderrBuffer.snapshot()
    }

    init(config: TunnelConfig) {
        self.id = config.id
        self.config = config
    }

    func setState(_ newState: TunnelRuntimeState) {
        if state != newState { state = newState }
        stateTransitionCount &+= 1
        if !newState.isConnected, linkQuality != nil { linkQuality = nil }
    }

    func setLinkQuality(_ snapshot: TunnelLinkQualitySnapshot?) { if linkQuality != snapshot { linkQuality = snapshot } }
    func setWarning(_ newWarning: TunnelWarning?) { if warning != newWarning { warning = newWarning } }
    func setLastConnectedAt(_ date: Date?) { if lastConnectedAt != date { lastConnectedAt = date } }
    func bumpStderrRevision() { stderrRevision &+= 1 }
}
