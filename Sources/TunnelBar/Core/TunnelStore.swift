import Darwin
import Foundation
import Observation
import os

struct HealthCheckSession: Sendable {
    let pid: pid_t
    let localPorts: [Int]
}

struct TunnelRuntimeDriver: Sendable {
    typealias SpawnSSHHandler = @Sendable (
        _ tunnel: TunnelConfig,
        _ global: GlobalConfig,
        _ credentialStoreURL: URL,
        _ stderrBuffer: StderrRingBuffer,
        _ onStderrText: @escaping @Sendable (String) -> Void
    ) async throws -> any SSHProcessHandle

    var preflightPorts: @Sendable (_ ports: [Int], _ livePIDs: Set<pid_t>) async -> (port: Int, result: PortPreflightResult)
    var spawnSSH: SpawnSSHHandler
    var probeReady: @Sendable (_ pid: pid_t, _ localPorts: [Int]) async -> Bool
    var detectShadow: @Sendable (_ ports: [Int], _ excludingPIDs: Set<pid_t>) async -> (port: Int, info: PortShadowInfo)?
    var sweepLeftovers: @Sendable (_ livePIDs: Set<pid_t>, _ v1MigrationSnapshot: V1MigrationSnapshot?) async -> [pid_t]
    var validateFileExists: @Sendable (_ path: String) -> Bool
    var now: @Sendable () -> Date
    var sleep: @Sendable (Duration) async throws -> Void
    var readinessTimeout: Duration
    var readinessPollInterval: Duration
    var stableUptimeThreshold: TimeInterval
    var stderrEOFDrainTimeout: Duration
    var disconnectDrainTimeout: Duration
    var isSessionHealthy: (@Sendable (_ pid: pid_t, _ localPorts: [Int]) async -> Bool)? = nil
    var checkSessionsHealth: (@Sendable (_ sessions: [HealthCheckSession]) async -> [Bool])? = nil
    var monotonicNow: (@Sendable () -> TimeInterval)? = nil
    var backoffJitter: @Sendable () -> Double = { 1.0 }
    var hostStaggerDelay: Duration = .zero

    static let live = TunnelRuntimeDriver(
        preflightPorts: { await PortInspector.preflightLocalPorts($0, excludingPIDs: $1) },
        spawnSSH: { tunnel, global, credentialStoreURL, stderrBuffer, onStderrText in
            let args = SSHCommandBuilder.buildArguments(for: tunnel, global: global)
            let env = await SSHAgentHelper.buildEnvironmentAsync(
                authMethod: tunnel.authMethod,
                tunnelID: tunnel.id,
                credentialStoreURL: credentialStoreURL
            )
            return try ManagedSSHProcess.launch(
                arguments: args,
                environment: env,
                stderrBuffer: stderrBuffer,
                tunnelID: tunnel.id,
                onStderrText: onStderrText
            )
        },
        probeReady: { SocketReadinessProbe.isListening(pid: $0, localPorts: $1) },
        detectShadow: { await PortInspector.detectPortShadowing(ports: $0, excludingPIDs: $1) },
        sweepLeftovers: { await PortInspector.sweepOrphanedLeftovers(liveChildPIDs: $0, v1MigrationSnapshot: $1) },
        validateFileExists: { FileManager.default.fileExists(atPath: $0) },
        now: { Date() },
        sleep: { try await Task.sleep(for: $0) },
        readinessTimeout: .seconds(45),
        readinessPollInterval: .milliseconds(100),
        stableUptimeThreshold: 60.0,
        stderrEOFDrainTimeout: .milliseconds(500),
        disconnectDrainTimeout: .seconds(2),
        isSessionHealthy: { PortInspector.isHealthy(pid: $0, localPorts: $1) },
        checkSessionsHealth: { sessions in
            guard !sessions.isEmpty else { return [] }
            let outbound = PortInspector.activeOutboundAddresses()
            return sessions.map { session in
                PortInspector.isHealthy(
                    pid: session.pid,
                    localPorts: session.localPorts,
                    activeIPv4: outbound.ipv4,
                    activeIPv6: outbound.ipv6
                )
            }
        },
        monotonicNow: { ProcessInfo.processInfo.systemUptime },
        backoffJitter: { Double.random(in: 0.8...1.2) },
        hostStaggerDelay: .milliseconds(60)
    )

    func checkSessionHealth(pid: pid_t, localPorts: [Int]) async -> Bool {
        await (isSessionHealthy ?? probeReady)(pid, localPorts)
    }

    func checkBatchSessionHealth(_ sessions: [HealthCheckSession]) async -> [Bool] {
        if let checkSessionsHealth {
            return await checkSessionsHealth(sessions)
        }
        var results: [Bool] = []
        results.reserveCapacity(sessions.count)
        for session in sessions {
            results.append(await checkSessionHealth(pid: session.pid, localPorts: session.localPorts))
        }
        return results
    }

    func currentMonotonicTime() -> TimeInterval {
        monotonicNow?() ?? now().timeIntervalSinceReferenceDate
    }
}

enum TunnelDropEdge: Equatable, Sendable {
    case before
    case after
}

private enum BackoffWakeReason: Sendable {
    case elapsed, networkOffline, wakeNow, cancelled
}

@MainActor
@Observable
final class TunnelStore {
    let configStore: ConfigStore
    let credentialStore: CredentialStore
    let notificationManager: TunnelNotificationManager?
    private(set) var items: [TunnelItem]
    private(set) var isNetworkReachable = true
    private(set) var isTerminating = false

    @ObservationIgnored private let driver: TunnelRuntimeDriver
    @ObservationIgnored private let networkWakeMonitor: NetworkWakeMonitor?
    @ObservationIgnored private var _linkQualityMonitor: LinkQualityMonitor?
    @ObservationIgnored private var lastInterfaceSignature = ""
    @ObservationIgnored private var networkOnlineWaiters: [UUID: WakeSignal<Bool>] = [:]
    @ObservationIgnored private var backoffWaiters: [UUID: WakeSignal<BackoffWakeReason>] = [:]
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var healthCheckTask: Task<Void, Never>?
    @ObservationIgnored private var sleptAt: TimeInterval?

    var linkQualityMonitor: LinkQualityMonitor { _linkQualityMonitor! }
    var totalCount: Int { items.count }
    var connectedCount: Int { items.filter { $0.state.isConnected }.count }
    var pendingCount: Int { items.filter { $0.state.isPending }.count }
    var failedCount: Int { items.filter { $0.state.isFailed }.count }
    var canDisconnectAll: Bool { items.contains { $0.state.isRunningOrPending } }
    var canConnectAll: Bool { items.contains(where: canConnect(_:)) }

    func canConnectGroup(_ group: String) -> Bool {
        items(inGroup: group).contains(where: canConnect(_:))
    }

    func canDisconnectGroup(_ group: String) -> Bool {
        items(inGroup: group).contains { $0.state.isRunningOrPending }
    }

    init(
        configStore: ConfigStore,
        credentialStore: CredentialStore? = nil,
        driver: TunnelRuntimeDriver = .live,
        linkProbeDriver: LinkProbeDriver = .live,
        enableSystemMonitors: Bool = true,
        notificationManager: TunnelNotificationManager? = nil
    ) {
        self.configStore = configStore
        self.credentialStore = credentialStore
            ?? CredentialStore(fileURL: CredentialStore.defaultFileURL(forConfigURL: configStore.configURL))
        self.notificationManager = notificationManager
        self.driver = driver
        self.items = configStore.config.tunnels.map(TunnelItem.init)

        if enableSystemMonitors {
            let monitor = NetworkWakeMonitor()
            self.networkWakeMonitor = monitor
            monitor.onNetworkChange = { [weak self] in self?.handleNetworkPathChange($0) }
            monitor.onWillSleep = { [weak self] in self?.handleWillSleep() }
            monitor.onDidWake = { [weak self] in self?.handleDidWake() }
        } else {
            self.networkWakeMonitor = nil
        }

        self._linkQualityMonitor = LinkQualityMonitor(store: self, driver: linkProbeDriver)
    }

    func item(for id: UUID) -> TunnelItem? { items.first { $0.id == id } }

    func startOnLaunch() {
        guard !isTerminating else { return }
        networkWakeMonitor?.start()
        if networkWakeMonitor != nil { linkQualityMonitor.start() }
        startPeriodicHealthCheckIfEnabled()

        let v1Snapshot = configStore.needsV1LeftoverMigration ? configStore.v1MigrationSnapshot : nil
        startupTask?.cancel()
        startupTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.driver.sweepLeftovers(self.currentLivePIDs(), v1Snapshot)
            if v1Snapshot != nil { self.configStore.markV1LeftoverMigrationCompleted() }
            guard !Task.isCancelled, !self.isTerminating else { return }
            self.connectBatch(self.items.filter(\.config.enabled).map { ($0.id, $0.config.host, true) })
        }
    }

    func connect(id: UUID, resetRetryBudget: Bool = true, initialDelay: Duration = .zero) {
        guard !isTerminating, let item = item(for: id) else { return }
        let gen = cancelItemTasks(item)
        if resetRetryBudget { item.reconnectAttemptCount = 0 }
        item.setWarning(nil)
        notificationManager?.clearRecoveryTracking(for: id)
        item.lifecycleTask = Task { [weak self] in
            await self?.runConnectFlow(id: id, generation: gen, initialDelay: initialDelay)
        }
    }

    func disconnect(id: UUID) {
        guard let item = item(for: id) else { return }
        let gen = cancelItemTasks(item)
        item.setWarning(nil)
        guard item.activeProcess != nil else {
            transition(item, to: .disconnected)
            return
        }
        item.lifecycleTask = Task { [weak self] in
            guard let self else { return }
            await self.drainActiveProcess(for: item)
            if item.generation == gen { self.transition(item, to: .disconnected) }
        }
    }

    func toggle(id: UUID) {
        guard let item = item(for: id) else { return }
        if item.state.isRunningOrPending { disconnect(id: id) } else { connect(id: id, resetRetryBudget: true) }
    }

    func connectAll() {
        let targets = items.compactMap { item -> (UUID, String, Bool)? in
            canConnect(item) ? (item.id, item.config.host, true) : nil
        }
        connectBatch(targets)
    }

    func disconnectAll() {
        for item in items where item.state.isRunningOrPending { disconnect(id: item.id) }
    }

    func connectGroup(_ group: String) {
        let targets = items(inGroup: group).compactMap { item -> (UUID, String, Bool)? in
            canConnect(item) ? (item.id, item.config.host, true) : nil
        }
        connectBatch(targets)
    }

    func disconnectGroup(_ group: String) {
        for item in items(inGroup: group) where item.state.isRunningOrPending { disconnect(id: item.id) }
    }

    func addTunnel(_ config: TunnelConfig) {
        guard !configStore.isReadOnly else { return }
        configStore.addTunnel(config)
        items.append(TunnelItem(config: config))
    }

    @discardableResult
    func deleteTunnel(id: UUID) -> Error? {
        guard !configStore.isReadOnly else { return nil }
        notificationManager?.clearState(for: id)
        if let item = item(for: id) {
            _ = cancelItemTasks(item, clearLogFlush: true)
            if let proc = item.activeProcess {
                item.activeProcess = nil
                Task { [driver] in _ = await proc.terminateAndDrain(timeout: driver.disconnectDrainTimeout) }
            }
            items.removeAll { $0.id == id }
        }
        configStore.deleteTunnel(id: id)
        do {
            try credentialStore.deletePassword(for: id)
            return nil
        } catch {
            configStore.reportSaveError(error.localizedDescription)
            return error
        }
    }

    func applyMetadataUpdate(_ updated: TunnelConfig, persist: Bool = true) {
        guard !configStore.isReadOnly else { return }
        if persist { configStore.updateTunnel(updated) }
        if let item = item(for: updated.id) { item.config = updated }
        _linkQualityMonitor?.refreshPolicyNow()
    }

    func applyConnectionUpdateAndReconnect(_ updated: TunnelConfig) {
        guard !configStore.isReadOnly else { return }
        configStore.updateTunnel(updated)
        guard let item = item(for: updated.id) else { return }
        let wasActive = item.state.isRunningOrPending || item.activeProcess != nil
        item.config = updated
        if wasActive {
            connect(id: updated.id, resetRetryBudget: true)
        } else if case .failed(.invalidConfiguration) = item.state {
            transition(item, to: .disconnected)
        }
    }

    @discardableResult
    func moveTunnel(id draggedID: UUID, relativeTo targetID: UUID, edge: TunnelDropEdge) -> Bool {
        guard !configStore.isReadOnly,
              draggedID != targetID,
              let sourceIndex = items.firstIndex(where: { $0.id == draggedID }),
              let targetItem = items.first(where: { $0.id == targetID })
        else { return false }

        let targetGroup = targetItem.config.normalizedGroup
        var reordered = items
        let draggedItem = reordered.remove(at: sourceIndex)
        guard let targetIndex = reordered.firstIndex(where: { $0.id == targetID }) else { return false }
        let insertionIndex = edge == .before ? targetIndex : targetIndex + 1
        reordered.insert(draggedItem, at: insertionIndex)

        let orderChanged = reordered.map(\.id) != items.map(\.id)
        let groupChanged = draggedItem.config.group != targetGroup
        guard orderChanged || groupChanged else { return false }

        if groupChanged {
            var updatedConfig = draggedItem.config
            updatedConfig.group = targetGroup
            draggedItem.config = updatedConfig
        }
        items = reordered
        configStore.reorderTunnels(items.map(\.config))
        return true
    }

    @discardableResult
    func moveTunnel(id draggedID: UUID, toGroup groupName: String) -> Bool {
        guard !configStore.isReadOnly,
              let sourceIndex = items.firstIndex(where: { $0.id == draggedID })
        else { return false }

        let normalizedTarget = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        var reordered = items
        let draggedItem = reordered.remove(at: sourceIndex)

        let insertionIndex: Int
        if let lastIndexInTarget = reordered.lastIndex(where: { $0.config.normalizedGroup == normalizedTarget }) {
            insertionIndex = lastIndexInTarget + 1
        } else if draggedItem.config.normalizedGroup == normalizedTarget {
            insertionIndex = sourceIndex
        } else if normalizedTarget.isEmpty {
            insertionIndex = 0
        } else {
            insertionIndex = reordered.count
        }
        reordered.insert(draggedItem, at: insertionIndex)

        let orderChanged = reordered.map(\.id) != items.map(\.id)
        let groupChanged = draggedItem.config.group != normalizedTarget
        guard orderChanged || groupChanged else { return false }

        if groupChanged {
            var updatedConfig = draggedItem.config
            updatedConfig.group = normalizedTarget
            draggedItem.config = updatedConfig
        }
        items = reordered
        configStore.reorderTunnels(items.map(\.config))
        return true
    }

    @discardableResult
    func moveGroup(named sourceGroup: String, relativeTo targetGroup: String, edge: TunnelDropEdge) -> Bool {
        let normalizedSource = sourceGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTarget = targetGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !configStore.isReadOnly,
              !normalizedSource.isEmpty,
              !normalizedTarget.isEmpty,
              normalizedSource != normalizedTarget
        else { return false }

        let sourceItems = items.filter { $0.config.normalizedGroup == normalizedSource }
        guard !sourceItems.isEmpty,
              items.contains(where: { $0.config.normalizedGroup == normalizedTarget })
        else { return false }

        var remaining = items.filter { $0.config.normalizedGroup != normalizedSource }
        let insertionIndex: Int
        switch edge {
        case .before:
            guard let firstTargetIndex = remaining.firstIndex(where: { $0.config.normalizedGroup == normalizedTarget }) else {
                return false
            }
            insertionIndex = firstTargetIndex
        case .after:
            guard let lastTargetIndex = remaining.lastIndex(where: { $0.config.normalizedGroup == normalizedTarget }) else {
                return false
            }
            insertionIndex = lastTargetIndex + 1
        }

        remaining.insert(contentsOf: sourceItems, at: insertionIndex)
        guard remaining.map(\.id) != items.map(\.id) else { return false }

        items = remaining
        configStore.reorderTunnels(items.map(\.config))
        return true
    }

    func reloadFromConfigStore() {
        let currentByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let updatedConfigs = configStore.config.tunnels
        let updatedIDs = Set(updatedConfigs.map(\.id))
        for item in items where !updatedIDs.contains(item.id) {
            disconnect(id: item.id)
            notificationManager?.clearState(for: item.id)
        }
        items = updatedConfigs.map { config in
            if let existing = currentByID[config.id] {
                existing.config = config
                return existing
            }
            return TunnelItem(config: config)
        }
    }

    func setLogDrawerExpanded(_ expanded: Bool, for id: UUID) {
        if let item = item(for: id) {
            item.isLogDrawerExpanded = expanded
            if expanded { item.bumpStderrRevision() } else { item.logFlushTask?.cancel(); item.logFlushTask = nil }
        }
    }

    func clearLogs(for id: UUID) {
        guard let item = item(for: id) else { return }
        item.stderrBuffer.clear()
        item.bumpStderrRevision()
    }

    func handleNetworkPathChange(_ snapshot: NetworkPathSnapshot) {
        let wasReachable = isNetworkReachable
        let previousSignature = lastInterfaceSignature
        isNetworkReachable = snapshot.isReachable
        lastInterfaceSignature = snapshot.interfaceSignature

        if !snapshot.isReachable {
            drainWaiters(&backoffWaiters, with: .networkOffline)
            return
        }
        drainWaiters(&networkOnlineWaiters, with: true)

        if wasReachable,
           !previousSignature.isEmpty,
           !snapshot.interfaceSignature.isEmpty,
           previousSignature != snapshot.interfaceSignature
        {
            proactivelyVerifyConnectedTunnels()
        }
    }

    func handleWillSleep() { sleptAt = driver.currentMonotonicTime() }

    func handleDidWake() {
        let now = driver.now()
        let sleepDuration = sleptAt.map { max(0, driver.currentMonotonicTime() - $0) } ?? 0
        sleptAt = nil
        guard !isTerminating else { return }

        if isNetworkReachable { drainWaiters(&backoffWaiters, with: .wakeNow) }

        if sleepDuration >= Double(configStore.config.global.serverAliveInterval) {
            let reconnectTargets = items.compactMap { item -> (UUID, String, Bool)? in
                guard case let .connected(_, connectedAt) = item.state else { return nil }
                return (item.id, item.config.host, now.timeIntervalSince(connectedAt) >= driver.stableUptimeThreshold)
            }
            connectBatch(reconnectTargets)
        } else {
            proactivelyVerifyConnectedTunnels()
        }
    }

    func disconnectAllForExit() {
        isTerminating = true
        startupTask?.cancel()
        healthCheckTask?.cancel()
        healthCheckTask = nil
        notificationManager?.stop()
        _linkQualityMonitor?.stop()
        networkWakeMonitor?.stop()

        drainWaiters(&networkOnlineWaiters, with: false)
        drainWaiters(&backoffWaiters, with: .cancelled)

        var handles: [any SSHProcessHandle] = []
        for item in items {
            _ = cancelItemTasks(item, clearLogFlush: true)
            item.lifecycleTask = nil
            if let proc = item.activeProcess {
                handles.append(proc)
                item.activeProcess = nil
            }
            transition(item, to: .disconnected)
        }
        guard !handles.isEmpty else { return }

        handles.forEach { $0.sendSIGTERMIfAlive() }
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if handles.allSatisfy({ $0.hasExited || Darwin.kill($0.pid, 0) != 0 }) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        for proc in handles where !proc.hasExited { proc.sendSIGKILLIfAlive() }
    }

    func proactivelyVerifyConnectedTunnels() {
        let now = driver.now()
        var pendingChecks: [(item: TunnelItem, proc: any SSHProcessHandle, generation: UInt64, session: HealthCheckSession)] = []
        for item in items {
            guard case let .connected(pid, _) = item.state, let proc = item.activeProcess else { continue }
            if case let .remoteTargetRefused(_, _, lastSeenAt) = item.warning, now.timeIntervalSince(lastSeenAt) >= 90 {
                item.setWarning(nil)
            }
            if proc.hasExited {
                proc.sendSIGTERMIfAlive()
                continue
            }
            pendingChecks.append((
                item: item,
                proc: proc,
                generation: item.generation,
                session: HealthCheckSession(pid: pid, localPorts: item.config.locallyBoundPorts)
            ))
        }
        guard !pendingChecks.isEmpty else { return }

        let sessions = pendingChecks.map(\.session)
        Task { [weak self] in
            guard let self else { return }
            let results = await self.driver.checkBatchSessionHealth(sessions)
            for (check, healthy) in zip(pendingChecks, results) {
                guard self.isStillCurrent(check.item, generation: check.generation),
                      check.item.activeProcess === check.proc
                else { continue }
                if !healthy { check.proc.sendSIGTERMIfAlive() }
            }
        }
    }

    private func items(inGroup group: String) -> [TunnelItem] {
        let target = group.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { $0.config.normalizedGroup == target }
    }

    private func canConnect(_ item: TunnelItem) -> Bool {
        switch item.state {
        case .connected, .connecting: false
        case .disconnected, .failed, .reconnecting, .disconnecting: true
        }
    }

    private func connectBatch(_ entries: [(id: UUID, host: String, resetRetryBudget: Bool)]) {
        var hostCounts: [String: Int] = [:]
        for entry in entries {
            let hostKey = entry.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rank = hostCounts[hostKey, default: 0]
            hostCounts[hostKey] = rank + 1
            let delay: Duration = (rank > 0 && driver.hostStaggerDelay > .zero) ? driver.hostStaggerDelay * rank : .zero
            connect(id: entry.id, resetRetryBudget: entry.resetRetryBudget, initialDelay: delay)
        }
    }

    @discardableResult
    private func cancelItemTasks(_ item: TunnelItem, clearLogFlush: Bool = false) -> UInt64 {
        item.generation &+= 1
        item.lifecycleTask?.cancel()
        item.shadowCheckTask?.cancel()
        item.shadowCheckTask = nil
        if clearLogFlush {
            item.logFlushTask?.cancel()
            item.logFlushTask = nil
        }
        return item.generation
    }

    private func drainWaiters<T: Sendable>(_ map: inout [UUID: WakeSignal<T>], with value: T) {
        let waiters = Array(map.values)
        map.removeAll()
        waiters.forEach { $0.signal(value) }
    }

    private func runConnectFlow(id: UUID, generation: UInt64, initialDelay: Duration = .zero) async {
        guard let item = item(for: id) else { return }
        await drainActiveProcess(for: item)
        guard isStillCurrent(item, generation: generation) else { return }

        if initialDelay > .zero {
            transition(item, to: .connecting(pid: nil, startedAt: driver.now()))
            do { try await driver.sleep(initialDelay) } catch { return }
            guard isStillCurrent(item, generation: generation) else { return }
        }

        while isStillCurrent(item, generation: generation) {
            let tunnel = item.config
            let global = configStore.config.global

            if let reason = SSHCommandBuilder.validate(
                tunnel,
                siblings: configStore.config.tunnels,
                fileExists: driver.validateFileExists,
                hasStoredPassword: { [credentialStore] in credentialStore.hasPassword(for: $0) }
            ) {
                transition(item, to: .failed(.invalidConfiguration(reason)))
                return
            }

            if !isNetworkReachable, (tunnel.autoReconnect ?? global.autoReconnect) {
                transition(item, to: .reconnecting(
                    attempt: item.reconnectAttemptCount, maxAttempts: global.reconnectMaxAttempts,
                    nextRetryAt: nil, waitingForNetwork: true, lastFailure: nil
                ))
                guard await waitForNetworkOnline(), isStillCurrent(item, generation: generation) else { return }
                continue
            }

            let startedAt = driver.now()
            transition(item, to: .connecting(pid: nil, startedAt: startedAt))

            let localPorts = tunnel.locallyBoundPorts
            let preflight = await driver.preflightPorts(localPorts, currentLivePIDs())
            guard isStillCurrent(item, generation: generation) else { return }
            if case let .inUseByForeign(pid, processName) = preflight.result {
                transition(item, to: .failed(.localPortInUse(port: preflight.port, pid: pid, processName: processName)))
                return
            }

            let rules = tunnel.rules
            let handle: any SSHProcessHandle
            do {
                handle = try await driver.spawnSSH(tunnel, global, credentialStore.fileURL, item.stderrBuffer) { [weak self] chunk in
                    Task { @MainActor [weak self] in
                        self?.handleStderrChunk(chunk, tunnelID: id, generation: generation, rules: rules)
                    }
                }
            } catch {
                let failure = TunnelFailure.connectionDropped(code: -1, stderrTail: error.localizedDescription)
                if !(await handleRetryOrFail(item: item, generation: generation, failure: failure, stderrSlice: error.localizedDescription, stableUptimeReached: false)) {
                    return
                }
                continue
            }

            item.activeProcess = handle
            transition(item, to: .connecting(pid: handle.pid, startedAt: startedAt))

            let outcome = await awaitReadiness(item: item, handle: handle, generation: generation, localPorts: localPorts)
            guard isStillCurrent(item, generation: generation) else { return }

            switch outcome {
            case .cancelled:
                return
            case let .exitedEarly(exitCode):
                clearActiveProcess(handle, from: item)
                if !(await drainStderrAndRetry(item: item, handle: handle, generation: generation, stableUptimeReached: false) { slice in
                    StderrClassifier.classify(stderrSlice: slice, exitCode: exitCode, phase: .connecting, localPorts: localPorts)
                }) { return }
            case .timedOut:
                await drainSpecificProcess(handle, for: item)
                guard isStillCurrent(item, generation: generation) else { return }
                let timeoutSeconds = max(1, Int(driver.readinessTimeout.components.seconds))
                if !(await drainStderrAndRetry(item: item, handle: handle, generation: generation, stableUptimeReached: false) { _ in
                    .connectionTimedOut(seconds: timeoutSeconds)
                }) { return }
            case .ready:
                let connectedAt = driver.now()
                item.setLastConnectedAt(connectedAt)
                transition(item, to: .connected(pid: handle.pid, connectedAt: connectedAt))
                scheduleAdvisoryShadowCheck(item: item, generation: generation, pid: handle.pid, ports: localPorts)

                let exitCode = await handle.waitForExit()
                guard isStillCurrent(item, generation: generation) else { return }
                item.shadowCheckTask?.cancel()
                item.shadowCheckTask = nil
                clearActiveProcess(handle, from: item)

                let stableUptimeReached = driver.now().timeIntervalSince(connectedAt) >= driver.stableUptimeThreshold
                if !(await drainStderrAndRetry(item: item, handle: handle, generation: generation, stableUptimeReached: stableUptimeReached) { slice in
                    StderrClassifier.classify(stderrSlice: slice, exitCode: exitCode, phase: .connected, localPorts: localPorts)
                }) { return }
            }
        }
    }

    private func drainStderrAndRetry(
        item: TunnelItem,
        handle: any SSHProcessHandle,
        generation: UInt64,
        stableUptimeReached: Bool,
        classify: (String) -> TunnelFailure
    ) async -> Bool {
        await item.stderrBuffer.waitForEOF(token: handle.spawnEpoch.token, timeout: driver.stderrEOFDrainTimeout)
        guard isStillCurrent(item, generation: generation) else { return false }
        let slice = item.stderrBuffer.slice(since: handle.spawnEpoch.startOffset)
        return await handleRetryOrFail(
            item: item,
            generation: generation,
            failure: classify(slice),
            stderrSlice: slice,
            stableUptimeReached: stableUptimeReached
        )
    }

    private enum ReadinessOutcome {
        case ready, exitedEarly(Int32), timedOut, cancelled
    }

    private func awaitReadiness(
        item: TunnelItem,
        handle: any SSHProcessHandle,
        generation: UInt64,
        localPorts: [Int]
    ) async -> ReadinessOutcome {
        let deadline = driver.now().addingTimeInterval(durationToSeconds(driver.readinessTimeout))
        let maxPoll = max(.milliseconds(1), driver.readinessPollInterval)
        var pollDelay = min(.milliseconds(4), maxPoll)

        while true {
            guard isStillCurrent(item, generation: generation) else { return .cancelled }
            if handle.hasExited { return .exitedEarly(handle.exitCode ?? -1) }

            let listening = await driver.probeReady(handle.pid, localPorts)
            guard isStillCurrent(item, generation: generation) else { return .cancelled }
            if handle.hasExited { return .exitedEarly(handle.exitCode ?? -1) }
            if listening { return .ready }
            if driver.now() >= deadline { return .timedOut }

            do { try await driver.sleep(pollDelay) } catch { return .cancelled }
            if pollDelay < maxPoll { pollDelay = min(pollDelay * 2, maxPoll) }
        }
    }

    private func handleRetryOrFail(
        item: TunnelItem,
        generation: UInt64,
        failure: TunnelFailure,
        stderrSlice: String,
        stableUptimeReached: Bool
    ) async -> Bool {
        if stableUptimeReached { item.reconnectAttemptCount = 0 }

        let global = configStore.config.global
        guard failure.isRetryable, (item.config.autoReconnect ?? global.autoReconnect) else {
            transition(item, to: .failed(failure))
            return false
        }

        item.reconnectAttemptCount += 1
        let maxAttempts = global.reconnectMaxAttempts
        if item.reconnectAttemptCount > maxAttempts {
            let tail = StderrClassifier.conciseTail(from: stderrSlice)
            transition(item, to: .failed(.reconnectExhausted(attempts: maxAttempts, lastDetail: tail.isEmpty ? nil : tail)))
            return false
        }

        let attempt = item.reconnectAttemptCount
        let delaySeconds = computeBackoffDelay(
            attempt: attempt,
            baseDelay: global.reconnectBaseDelaySeconds,
            maxDelay: global.reconnectMaxDelaySeconds
        )

        while isStillCurrent(item, generation: generation) {
            if !isNetworkReachable {
                transition(item, to: .reconnecting(
                    attempt: attempt, maxAttempts: maxAttempts,
                    nextRetryAt: nil, waitingForNetwork: true, lastFailure: failure
                ))
                return await waitForNetworkOnline() && isStillCurrent(item, generation: generation)
            }

            transition(item, to: .reconnecting(
                attempt: attempt, maxAttempts: maxAttempts,
                nextRetryAt: driver.now().addingTimeInterval(delaySeconds), waitingForNetwork: false, lastFailure: failure
            ))

            switch await sleepBackoff(duration: secondsToDuration(delaySeconds)) {
            case .elapsed, .wakeNow: return isStillCurrent(item, generation: generation)
            case .networkOffline: continue
            case .cancelled: return false
            }
        }
        return false
    }

    func transition(_ item: TunnelItem, to newState: TunnelRuntimeState) {
        let previousState = item.state
        item.setState(newState)
        guard !isTerminating else { return }
        notificationManager?.handleStateTransition(tunnel: item.config, from: previousState, to: newState)
    }

    private func drainActiveProcess(for item: TunnelItem) async {
        if let existing = item.activeProcess { await drainSpecificProcess(existing, for: item) }
    }

    private func drainSpecificProcess(_ proc: any SSHProcessHandle, for item: TunnelItem) async {
        transition(item, to: .disconnecting(pid: proc.pid))
        _ = await proc.terminateAndDrain(timeout: driver.disconnectDrainTimeout)
        clearActiveProcess(proc, from: item)
    }

    private func clearActiveProcess(_ proc: any SSHProcessHandle, from item: TunnelItem) {
        if item.activeProcess === proc { item.activeProcess = nil }
    }

    private func isStillCurrent(_ item: TunnelItem, generation: UInt64) -> Bool {
        !isTerminating && !Task.isCancelled && item.generation == generation
    }

    private func currentLivePIDs() -> Set<pid_t> {
        Set(items.compactMap { ($0.activeProcess?.hasExited == false) ? $0.activeProcess?.pid : nil })
    }

    private func handleStderrChunk(_ chunk: String, tunnelID: UUID, generation: UInt64, rules: [ForwardRule]) {
        guard let item = item(for: tunnelID), item.generation == generation else { return }

        if item.state.isConnected, rules.contains(where: \.isLocal) {
            let totalWritten = item.stderrBuffer.totalBytesWritten
            let startOffset = item.activeProcess?.spawnEpoch.startOffset ?? 0
            let recentStart = totalWritten &- min(512, totalWritten)
            let scanStart = max(startOffset, max(item.lastRefusedWarningOffset, recentStart))
            let tailSlice = item.stderrBuffer.slice(since: scanStart)
            if let matchRange = tailSlice.range(of: "open failed: connect failed:", options: [.caseInsensitive, .backwards]),
               let warning = StderrClassifier.detectRemoteTargetRefused(in: tailSlice, rules: rules, now: driver.now())
            {
                let remainingUTF8 = UInt64(tailSlice[matchRange.upperBound...].utf8.count)
                item.lastRefusedWarningOffset = totalWritten &- min(remainingUTF8, totalWritten)
                item.setWarning(warning)
            }
        }

        if item.isLogDrawerExpanded, item.logFlushTask == nil {
            item.logFlushTask = Task { [weak self, weak item] in
                guard let self else { return }
                try? await self.driver.sleep(.milliseconds(250))
                guard let item else { return }
                item.logFlushTask = nil
                if item.isLogDrawerExpanded { item.bumpStderrRevision() }
            }
        }
    }

    private func scheduleAdvisoryShadowCheck(item: TunnelItem, generation: UInt64, pid: pid_t, ports: [Int]) {
        item.shadowCheckTask?.cancel()
        item.shadowCheckTask = Task { [weak self, weak item] in
            guard let self, let item,
                  let shadow = await self.driver.detectShadow(ports, Set([pid])),
                  !Task.isCancelled,
                  self.isStillCurrent(item, generation: generation),
                  item.state.isConnected
            else { return }
            item.setWarning(.portShadowed(port: shadow.port, processName: shadow.info.processName, pid: shadow.info.pid, listenAddress: shadow.info.listenAddress))
        }
    }

    private func startPeriodicHealthCheckIfEnabled() {
        guard networkWakeMonitor != nil, healthCheckTask == nil else { return }
        healthCheckTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.isTerminating {
                let interval = max(5.0, self.configStore.config.global.healthCheckIntervalSeconds)
                do { try await self.driver.sleep(self.secondsToDuration(interval)) } catch { break }
                guard !Task.isCancelled, !self.isTerminating else { break }
                if self.connectedCount > 0 { self.proactivelyVerifyConnectedTunnels() }
            }
        }
    }

    private func registerWaiter<T: Sendable>(
        in keyPath: ReferenceWritableKeyPath<TunnelStore, [UUID: WakeSignal<T>]>,
        _ wait: (WakeSignal<T>) async -> T
    ) async -> T {
        let waiterID = UUID()
        let waiter = WakeSignal<T>()
        self[keyPath: keyPath][waiterID] = waiter
        defer { self[keyPath: keyPath].removeValue(forKey: waiterID) }
        return await wait(waiter)
    }

    private func waitForNetworkOnline() async -> Bool {
        if isNetworkReachable { return true }
        return await registerWaiter(in: \.networkOnlineWaiters) { await $0.wait(onCancel: false) }
    }

    private func sleepBackoff(duration: Duration) async -> BackoffWakeReason {
        let sleepFn = driver.sleep
        return await registerWaiter(in: \.backoffWaiters) {
            await $0.wait(timeout: duration, timeoutValue: .elapsed, cancelValue: .cancelled, sleep: sleepFn)
        }
    }

    private func computeBackoffDelay(attempt: Int, baseDelay: Double, maxDelay: Double) -> Double {
        max(0.1, min(baseDelay * pow(2.0, Double(max(attempt - 1, 0))), maxDelay) * driver.backoffJitter())
    }

    private func durationToSeconds(_ duration: Duration) -> TimeInterval {
        TimeInterval(duration.components.seconds) + TimeInterval(duration.components.attoseconds) / 1e18
    }

    private func secondsToDuration(_ seconds: Double) -> Duration {
        .nanoseconds(Int64((max(seconds, 0) * 1_000_000_000).rounded()))
    }
}
