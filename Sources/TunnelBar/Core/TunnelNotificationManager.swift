import AppKit
import Foundation
import Observation
import UserNotifications

enum TunnelNotificationKeys: Sendable {
    static let tunnelID = "tunnelID"
}

enum NotificationAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

enum TunnelNotificationKind: Equatable, Sendable {
    case failure
    case recovery
}

struct TunnelNotificationPayload: Equatable, Sendable {
    let identifier: String
    let kind: TunnelNotificationKind
    let title: String
    let body: String
    let tunnelID: UUID

    var userInfo: [String: String] {
        [TunnelNotificationKeys.tunnelID: tunnelID.uuidString]
    }
}

@MainActor
protocol TunnelNotificationDelivering: AnyObject, Sendable {
    var onOpenTunnel: (@MainActor (UUID) -> Void)? { get set }
    func authorizationState() async -> NotificationAuthorizationState
    func requestAuthorization() async -> NotificationAuthorizationState
    func deliver(_ payload: TunnelNotificationPayload) async
}

@MainActor
final class SystemTunnelNotificationSink: TunnelNotificationDelivering {
    private final class DelegateBridge: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        private let onOpen: @Sendable (UUID) -> Void

        init(onOpen: @escaping @Sendable (UUID) -> Void) {
            self.onOpen = onOpen
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            willPresent notification: UNNotification,
            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
        ) {
            completionHandler([.banner, .list, .sound])
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
               let rawID = response.notification.request.content.userInfo[TunnelNotificationKeys.tunnelID] as? String,
               let tunnelID = UUID(uuidString: rawID)
            {
                onOpen(tunnelID)
            }
            completionHandler()
        }
    }

    nonisolated static var isSupportedBundle: Bool {
        Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier
            && Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }

    var onOpenTunnel: (@MainActor (UUID) -> Void)?

    private let isSupportedBundleProvider: @Sendable () -> Bool
    private var delegateBridge: DelegateBridge?

    init(isSupportedBundleProvider: @escaping @Sendable () -> Bool = { SystemTunnelNotificationSink.isSupportedBundle }) {
        self.isSupportedBundleProvider = isSupportedBundleProvider
        if isSupportedBundleProvider() {
            installDelegateIfNeeded()
        }
    }

    func authorizationState() async -> NotificationAuthorizationState {
        guard isSupportedBundleProvider() else { return .unavailable }
        installDelegateIfNeeded()
        return await Self.fetchAuthorizationState()
    }

    func requestAuthorization() async -> NotificationAuthorizationState {
        guard isSupportedBundleProvider() else { return .unavailable }
        installDelegateIfNeeded()
        return await Self.requestSystemAuthorization()
    }

    func deliver(_ payload: TunnelNotificationPayload) async {
        guard isSupportedBundleProvider() else { return }
        installDelegateIfNeeded()
        await Self.deliverToSystemCenter(payload)
    }

    private func installDelegateIfNeeded() {
        guard delegateBridge == nil, isSupportedBundleProvider() else { return }
        let bridge = DelegateBridge { [weak self] tunnelID in
            Task { @MainActor [weak self] in
                self?.onOpenTunnel?(tunnelID)
            }
        }
        delegateBridge = bridge
        UNUserNotificationCenter.current().delegate = bridge
    }

    private nonisolated static func mapAuthorizationStatus(_ status: UNAuthorizationStatus) -> NotificationAuthorizationState {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized, .provisional, .ephemeral: .authorized
        case .denied: .denied
        @unknown default: .denied
        }
    }

    private nonisolated static func fetchAuthorizationState() async -> NotificationAuthorizationState {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return mapAuthorizationStatus(settings.authorizationStatus)
    }

    private nonisolated static func requestSystemAuthorization() async -> NotificationAuthorizationState {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            if granted { return .authorized }
        } catch {
            return .denied
        }
        return await fetchAuthorizationState()
    }

    private nonisolated static func deliverToSystemCenter(_ payload: TunnelNotificationPayload) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard mapAuthorizationStatus(settings.authorizationStatus) == .authorized else { return }

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.userInfo = payload.userInfo

        let request = UNNotificationRequest(
            identifier: payload.identifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}

@MainActor
@Observable
final class TunnelNotificationManager {
    private struct PendingFailureEvent {
        let tunnelID: UUID
        let name: String
        let host: String
        let remotePort: Int
        let failure: TunnelFailure
    }

    private struct PendingRecoveryEvent {
        let tunnelID: UUID
        let name: String
        let host: String
        let remotePort: Int
    }

    static let defaultDebounceWindow: Duration = .seconds(3)

    private(set) var authorizationState: NotificationAuthorizationState = .notDetermined
    @ObservationIgnored var onOpenTunnel: (@MainActor (UUID) -> Void)?

    @ObservationIgnored private let localizer: Localizer
    @ObservationIgnored private let sink: any TunnelNotificationDelivering
    @ObservationIgnored private let debounceWindow: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let isEnabled: @MainActor () -> Bool

    @ObservationIgnored private var awaitingRecovery: Set<UUID> = []
    @ObservationIgnored private var pendingFailures: [PendingFailureEvent] = []
    @ObservationIgnored private var pendingFailureIDs: Set<UUID> = []
    @ObservationIgnored private var pendingRecoveries: [PendingRecoveryEvent] = []
    @ObservationIgnored private var pendingRecoveryIDs: Set<UUID> = []
    @ObservationIgnored private var failureFlushTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryFlushTask: Task<Void, Never>?
    @ObservationIgnored private var deliverySequence: UInt64 = 0
    @ObservationIgnored private var isStopped = false

    init(
        localizer: Localizer,
        sink: any TunnelNotificationDelivering = SystemTunnelNotificationSink(),
        debounceWindow: Duration = TunnelNotificationManager.defaultDebounceWindow,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        isEnabled: @escaping @MainActor () -> Bool,
        onOpenTunnel: (@MainActor (UUID) -> Void)? = nil
    ) {
        self.localizer = localizer
        self.sink = sink
        self.debounceWindow = debounceWindow
        self.sleep = sleep
        self.isEnabled = isEnabled
        self.onOpenTunnel = onOpenTunnel

        self.sink.onOpenTunnel = { [weak self] tunnelID in
            self?.handleOpenTunnel(tunnelID)
        }
    }

    static func openSystemSettingsNotifications() {
        if let url = URL(string: "x-apple.systemsettings:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    func refreshAuthorizationState() async -> NotificationAuthorizationState {
        guard !isStopped else { return authorizationState }
        let current = await sink.authorizationState()
        authorizationState = current
        return current
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> NotificationAuthorizationState {
        guard !isStopped, isEnabled() else { return authorizationState }
        let current = await sink.authorizationState()
        if current == .notDetermined {
            let requested = await sink.requestAuthorization()
            authorizationState = requested
            return requested
        }
        authorizationState = current
        return current
    }

    func handleStateTransition(
        tunnel: TunnelConfig,
        from previousState: TunnelRuntimeState,
        to newState: TunnelRuntimeState
    ) {
        guard !isStopped, previousState != newState else { return }
        let id = tunnel.id

        switch newState {
        case .disconnected, .disconnecting:
            clearState(for: id)
        case .connecting:
            break
        case .reconnecting:
            awaitingRecovery.insert(id)
            removePendingFailure(for: id)
            removePendingRecovery(for: id)
        case let .failed(failure):
            awaitingRecovery.remove(id)
            removePendingRecovery(for: id)
            guard !previousState.isFailed, isEnabled() else { return }
            enqueueFailure(tunnel: tunnel, failure: failure)
        case .connected:
            let wasRecovering = awaitingRecovery.remove(id) != nil
            removePendingFailure(for: id)
            guard wasRecovering, isEnabled() else { return }
            enqueueRecovery(tunnel: tunnel)
        }
    }

    func clearRecoveryTracking(for id: UUID) {
        awaitingRecovery.remove(id)
    }

    func clearState(for id: UUID) {
        awaitingRecovery.remove(id)
        removePendingFailure(for: id)
        removePendingRecovery(for: id)
    }

    func cancelPendingDeliveries() {
        failureFlushTask?.cancel()
        failureFlushTask = nil
        recoveryFlushTask?.cancel()
        recoveryFlushTask = nil
        pendingFailures.removeAll(keepingCapacity: false)
        pendingFailureIDs.removeAll(keepingCapacity: false)
        pendingRecoveries.removeAll(keepingCapacity: false)
        pendingRecoveryIDs.removeAll(keepingCapacity: false)
    }

    func stop() {
        isStopped = true
        cancelPendingDeliveries()
        awaitingRecovery.removeAll(keepingCapacity: false)
    }

    func handleOpenTunnel(_ tunnelID: UUID) {
        onOpenTunnel?(tunnelID)
    }

    @discardableResult
    func handleNotificationResponse(userInfo: [AnyHashable: Any]) -> Bool {
        guard let rawID = userInfo[TunnelNotificationKeys.tunnelID] as? String,
              let tunnelID = UUID(uuidString: rawID)
        else { return false }
        handleOpenTunnel(tunnelID)
        return true
    }

    private func enqueueFailure(tunnel: TunnelConfig, failure: TunnelFailure) {
        let event = PendingFailureEvent(
            tunnelID: tunnel.id,
            name: tunnel.name,
            host: tunnel.host,
            remotePort: tunnel.remotePort,
            failure: failure
        )
        if pendingFailureIDs.insert(tunnel.id).inserted {
            pendingFailures.append(event)
        } else if let idx = pendingFailures.firstIndex(where: { $0.tunnelID == tunnel.id }) {
            pendingFailures[idx] = event
        }
        scheduleFailureFlushIfNeeded()
    }

    private func enqueueRecovery(tunnel: TunnelConfig) {
        let event = PendingRecoveryEvent(
            tunnelID: tunnel.id,
            name: tunnel.name,
            host: tunnel.host,
            remotePort: tunnel.remotePort
        )
        if pendingRecoveryIDs.insert(tunnel.id).inserted {
            pendingRecoveries.append(event)
        } else if let idx = pendingRecoveries.firstIndex(where: { $0.tunnelID == tunnel.id }) {
            pendingRecoveries[idx] = event
        }
        scheduleRecoveryFlushIfNeeded()
    }

    private func removePendingFailure(for id: UUID) {
        guard pendingFailureIDs.remove(id) != nil else { return }
        pendingFailures.removeAll { $0.tunnelID == id }
        if pendingFailures.isEmpty {
            failureFlushTask?.cancel()
            failureFlushTask = nil
        }
    }

    private func removePendingRecovery(for id: UUID) {
        guard pendingRecoveryIDs.remove(id) != nil else { return }
        pendingRecoveries.removeAll { $0.tunnelID == id }
        if pendingRecoveries.isEmpty {
            recoveryFlushTask?.cancel()
            recoveryFlushTask = nil
        }
    }

    private func scheduleFailureFlushIfNeeded() {
        guard failureFlushTask == nil, !isStopped else { return }
        let delay = debounceWindow
        let sleepFn = sleep
        failureFlushTask = Task { @MainActor [weak self] in
            if delay > .zero {
                do { try await sleepFn(delay) } catch { return }
            }
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            await self.flushPendingFailures()
        }
    }

    private func scheduleRecoveryFlushIfNeeded() {
        guard recoveryFlushTask == nil, !isStopped else { return }
        let delay = debounceWindow
        let sleepFn = sleep
        recoveryFlushTask = Task { @MainActor [weak self] in
            if delay > .zero {
                do { try await sleepFn(delay) } catch { return }
            }
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            await self.flushPendingRecoveries()
        }
    }

    private func flushPendingFailures() async {
        failureFlushTask = nil
        let batch = pendingFailures
        pendingFailures.removeAll(keepingCapacity: false)
        pendingFailureIDs.removeAll(keepingCapacity: false)
        guard !batch.isEmpty, !isStopped, isEnabled() else { return }
        let payload = makeFailurePayload(for: batch)
        await sink.deliver(payload)
    }

    private func flushPendingRecoveries() async {
        recoveryFlushTask = nil
        let batch = pendingRecoveries
        pendingRecoveries.removeAll(keepingCapacity: false)
        pendingRecoveryIDs.removeAll(keepingCapacity: false)
        guard !batch.isEmpty, !isStopped, isEnabled() else { return }
        let payload = makeRecoveryPayload(for: batch)
        await sink.deliver(payload)
    }

    private func makeFailurePayload(for batch: [PendingFailureEvent]) -> TunnelNotificationPayload {
        deliverySequence &+= 1
        let first = batch[0]
        let identifier = "tunnelbar.failure.\(deliverySequence)"
        if batch.count == 1 {
            let name = displayName(name: first.name, host: first.host, remotePort: first.remotePort)
            return TunnelNotificationPayload(
                identifier: identifier,
                kind: .failure,
                title: localizer("notification.failure.single.title", name),
                body: localizer.describe(first.failure),
                tunnelID: first.tunnelID
            )
        }
        let names = batch.map { displayName(name: $0.name, host: $0.host, remotePort: $0.remotePort) }
        let nameSummary = formatNameSummary(names)
        let detail = localizer.describe(first.failure)
        return TunnelNotificationPayload(
            identifier: identifier,
            kind: .failure,
            title: localizer("notification.failure.batch.title", Int64(batch.count)),
            body: localizer("notification.failure.batch.body", nameSummary, detail),
            tunnelID: first.tunnelID
        )
    }

    private func makeRecoveryPayload(for batch: [PendingRecoveryEvent]) -> TunnelNotificationPayload {
        deliverySequence &+= 1
        let first = batch[0]
        let identifier = "tunnelbar.recovery.\(deliverySequence)"
        if batch.count == 1 {
            let name = displayName(name: first.name, host: first.host, remotePort: first.remotePort)
            return TunnelNotificationPayload(
                identifier: identifier,
                kind: .recovery,
                title: localizer("notification.recovery.single.title", name),
                body: localizer("notification.recovery.single.body"),
                tunnelID: first.tunnelID
            )
        }
        let names = batch.map { displayName(name: $0.name, host: $0.host, remotePort: $0.remotePort) }
        let nameSummary = formatNameSummary(names)
        return TunnelNotificationPayload(
            identifier: identifier,
            kind: .recovery,
            title: localizer("notification.recovery.batch.title", Int64(batch.count)),
            body: localizer("notification.recovery.batch.body", nameSummary),
            tunnelID: first.tunnelID
        )
    }

    private func displayName(name: String, host: String, remotePort: Int) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty {
            return remotePort > 0 ? "\(trimmedHost):\(remotePort)" : trimmedHost
        }
        return localizer("tunnel.untitled")
    }

    private func formatNameSummary(_ names: [String]) -> String {
        let limit = 3
        let separator = localizer("notification.list.separator")
        if names.count <= limit {
            return names.joined(separator: separator)
        }
        let prefix = names.prefix(limit).joined(separator: separator)
        let remaining = names.count - limit
        return localizer("notification.list.overflow", prefix, Int64(remaining))
    }
}
