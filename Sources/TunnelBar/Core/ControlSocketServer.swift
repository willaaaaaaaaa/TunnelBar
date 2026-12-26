import Darwin
import Dispatch
import Foundation
import Observation
import os

enum ControlTargetResolutionError: Error, Equatable, Sendable {
    case notFound(String)
    case ambiguous(String)
    case invalidQuery(String)

    var errorCode: ControlErrorCode {
        switch self {
        case .notFound: .notFound
        case .ambiguous: .ambiguousTarget
        case .invalidQuery: .invalidRequest
        }
    }

    var message: String {
        switch self {
        case let .notFound(msg), let .ambiguous(msg), let .invalidQuery(msg): msg
        }
    }
}

enum ControlTargetResolver {
    @MainActor
    static func resolve(_ target: ControlTarget, in items: [TunnelItem]) -> Result<[TunnelItem], ControlTargetResolutionError> {
        switch target {
        case .all:
            return .success(items)

        case let .group(rawGroup):
            let query = rawGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return .failure(.invalidQuery("Group name cannot be empty."))
            }

            let exact = items.filter { $0.config.normalizedGroup == query }
            if !exact.isEmpty {
                return .success(exact)
            }

            let caseInsensitive = items.filter {
                let normalized = $0.config.normalizedGroup
                return !normalized.isEmpty && normalized.caseInsensitiveCompare(query) == .orderedSame
            }
            if !caseInsensitive.isEmpty {
                let distinctNames = Set(caseInsensitive.map(\.config.normalizedGroup))
                if distinctNames.count > 1 {
                    let sorted = distinctNames.sorted().joined(separator: ", ")
                    return .failure(.ambiguous("Group '\(query)' matches multiple groups: \(sorted)."))
                }
                return .success(caseInsensitive)
            }
            return .failure(.notFound("No tunnels found in group '\(query)'."))

        case let .tunnel(rawQuery):
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return .failure(.invalidQuery("Tunnel name or UUID cannot be empty."))
            }

            if let uuid = UUID(uuidString: query), let match = items.first(where: { $0.id == uuid }) {
                return .success([match])
            }

            let nameMatches = items.filter {
                let name = $0.config.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty && name.caseInsensitiveCompare(query) == .orderedSame
            }
            if nameMatches.count == 1 {
                return .success(nameMatches)
            }
            if nameMatches.count > 1 {
                let exactCaseMatches = nameMatches.filter {
                    $0.config.name.trimmingCharacters(in: .whitespacesAndNewlines) == query
                }
                if exactCaseMatches.count == 1 {
                    return .success(exactCaseMatches)
                }
                return .failure(.ambiguous("Multiple tunnels match name '\(query)'; specify a tunnel UUID."))
            }

            let hostMatches = items.filter {
                let host = $0.config.host.trimmingCharacters(in: .whitespacesAndNewlines)
                return !host.isEmpty && host.caseInsensitiveCompare(query) == .orderedSame
            }
            if hostMatches.count == 1 {
                return .success(hostMatches)
            }
            if hostMatches.count > 1 {
                return .failure(.ambiguous("Multiple tunnels share host '\(query)'; specify a tunnel name or UUID."))
            }

            return .failure(.notFound("No tunnel matching '\(query)'."))
        }
    }
}

final class ControlSocketServer: @unchecked Sendable {
    private struct SocketIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    private struct State {
        var isRunning = false
        var acceptSource: DispatchSourceRead?
        var boundIdentity: SocketIdentity?
        var activeConnections = 0
        var activeWaiters: [UUID: WakeSignal<Void>] = [:]
    }

    let socketURL: URL

    private weak var store: TunnelStore?
    private let expectedUID: uid_t
    private let peerUIDResolver: @Sendable (Int32) -> uid_t?
    private let disconnectWaitSeconds: Double
    private let fileExists: @Sendable (String) -> Bool
    private let onMutation: (@MainActor @Sendable (ControlTunnelMutation) -> Void)?
    private let acceptQueue = DispatchQueue(label: AppIdentity.controlSocketAcceptQueueLabel, qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: AppIdentity.controlSocketIOQueueLabel, qos: .userInitiated, attributes: .concurrent)
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        store: TunnelStore,
        socketURL: URL = ControlSocketConstants.defaultSocketURL,
        expectedUID: uid_t = Darwin.getuid(),
        peerUIDResolver: @escaping @Sendable (Int32) -> uid_t? = ControlSocketPeerAuth.peerEffectiveUID(for:),
        disconnectWaitSeconds: Double = 3.0,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        onMutation: (@MainActor @Sendable (ControlTunnelMutation) -> Void)? = nil
    ) {
        self.store = store
        self.socketURL = socketURL
        self.expectedUID = expectedUID
        self.peerUIDResolver = peerUIDResolver
        self.disconnectWaitSeconds = max(0.1, disconnectWaitSeconds)
        self.fileExists = fileExists
        self.onMutation = onMutation
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        state.withLock { $0.isRunning }
    }

    func start() throws {
        if isRunning { return }

        let parentDir = socketURL.deletingLastPathComponent()
        try ConfigFileIO.ensureDirectory0700(parentDir)

        let resolvedAddr = try ControlSocketPOSIX.makeSockAddrUn(path: socketURL.path)
        var addr = resolvedAddr.addr
        let addrLen = resolvedAddr.length
        try removeStaleSocketIfPresent(at: socketURL.path, address: addr, addressLength: addrLen)

        let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else {
            throw ControlSocketError.posix(operation: "socket", code: errno)
        }
        ControlSocketPOSIX.configureSocketFD(listenFD, nonBlocking: true)

        var bound = false
        var handoffToSource = false
        defer {
            if !handoffToSource {
                _ = Darwin.close(listenFD)
                if bound {
                    _ = Darwin.unlink(socketURL.path)
                }
            }
        }

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(listenFD, sockPtr, addrLen)
            }
        }
        guard bindRC == 0 else {
            throw ControlSocketError.posix(operation: "bind", code: errno)
        }
        bound = true

        guard Darwin.chmod(socketURL.path, 0o600) == 0 else {
            throw ControlSocketError.posix(operation: "chmod", code: errno)
        }

        guard Darwin.listen(listenFD, 16) == 0 else {
            throw ControlSocketError.posix(operation: "listen", code: errno)
        }

        var st = stat()
        let identity: SocketIdentity? = (Darwin.lstat(socketURL.path, &st) == 0)
            ? SocketIdentity(dev: st.st_dev, ino: st.st_ino)
            : nil

        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listenFD: listenFD)
        }
        source.setCancelHandler {
            _ = Darwin.close(listenFD)
        }

        let started: Bool = state.withLock { s in
            guard !s.isRunning else { return false }
            s.isRunning = true
            s.acceptSource = source
            s.boundIdentity = identity
            return true
        }
        guard started else { return }

        handoffToSource = true
        source.resume()
    }

    func stop() {
        let teardown: (source: DispatchSourceRead?, identity: SocketIdentity?, waiters: [WakeSignal<Void>]) = state.withLock { s in
            let wasRunning = s.isRunning || s.acceptSource != nil || s.boundIdentity != nil
            guard wasRunning else { return (nil, nil, []) }
            s.isRunning = false
            let source = s.acceptSource
            let identity = s.boundIdentity
            let waiters = Array(s.activeWaiters.values)
            s.acceptSource = nil
            s.boundIdentity = nil
            s.activeWaiters.removeAll()
            return (source, identity, waiters)
        }

        teardown.waiters.forEach { $0.signal() }
        teardown.source?.cancel()

        if let expectedIdentity = teardown.identity {
            var st = stat()
            if Darwin.lstat(socketURL.path, &st) == 0,
               (st.st_mode & S_IFMT) == S_IFSOCK,
               st.st_dev == expectedIdentity.dev,
               st.st_ino == expectedIdentity.ino
            {
                _ = Darwin.unlink(socketURL.path)
            }
        }
    }

    private func removeStaleSocketIfPresent(
        at path: String,
        address: sockaddr_un,
        addressLength: socklen_t
    ) throws {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else {
            if errno == ENOENT { return }
            throw ControlSocketError.posix(operation: "lstat", code: errno)
        }

        guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == expectedUID else {
            throw ControlSocketError.insecureSocketPath(path)
        }

        let probeFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeFD >= 0 else {
            throw ControlSocketError.posix(operation: "socket", code: errno)
        }
        defer { _ = Darwin.close(probeFD) }
        ControlSocketPOSIX.configureSocketFD(probeFD, nonBlocking: true)

        var mutableAddr = address
        let rc = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(probeFD, sockPtr, addressLength)
            }
        }
        if rc == 0 {
            throw ControlSocketError.socketAlreadyActive(path)
        }
        let connectErrno = errno
        if connectErrno == ECONNREFUSED || connectErrno == ENOENT {
            guard Darwin.unlink(path) == 0 || errno == ENOENT else {
                throw ControlSocketError.posix(operation: "unlink", code: errno)
            }
            return
        }
        throw ControlSocketError.socketAlreadyActive(path)
    }

    private func acceptPendingConnections(listenFD: Int32) {
        while isRunning {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                let err = errno
                if err == EINTR { continue }
                break
            }

            // macOS/BSD accepted sockets inherit O_NONBLOCK from listenFD; clear it for timeout-bounded blocking I/O.
            ControlSocketPOSIX.configureSocketFD(clientFD, nonBlocking: false)
            ControlSocketPOSIX.setSocketTimeout(clientFD, option: SO_RCVTIMEO, seconds: ControlSocketConstants.serverReadTimeoutSeconds)
            ControlSocketPOSIX.setSocketTimeout(clientFD, option: SO_SNDTIMEO, seconds: ControlSocketConstants.serverWriteTimeoutSeconds)

            let peerUID = peerUIDResolver(clientFD)
            guard ControlSocketPeerAuth.isAuthorizedPeerUID(peerUID, expectedUID: expectedUID) else {
                writeResponseBestEffort(
                    ControlResponse.failure(.unauthorized, message: "Unauthorized peer UID."),
                    to: clientFD
                )
                _ = Darwin.close(clientFD)
                continue
            }

            let acceptedSlot: Bool = state.withLock { s in
                guard s.isRunning, s.activeConnections < ControlSocketConstants.maxConcurrentConnections else {
                    return false
                }
                s.activeConnections += 1
                return true
            }
            guard acceptedSlot else {
                writeResponseBestEffort(
                    ControlResponse.failure(.invalidRequest, message: "Control socket server is busy."),
                    to: clientFD
                )
                _ = Darwin.close(clientFD)
                continue
            }

            ioQueue.async { [weak self] in
                guard let self else {
                    _ = Darwin.close(clientFD)
                    return
                }
                self.handleAuthorizedClient(clientFD: clientFD)
            }
        }
    }

    private func handleAuthorizedClient(clientFD: Int32) {
        let releaseSlot: @Sendable () -> Void = { [weak self] in
            self?.state.withLock { s in
                if s.activeConnections > 0 { s.activeConnections -= 1 }
            }
        }

        let readResult = ControlSocketPOSIX.readLineFrame(
            from: clientFD,
            maxBytes: ControlSocketConstants.maxFrameBytes
        )
        switch readResult {
        case .eof, .ioError:
            _ = Darwin.close(clientFD)
            releaseSlot()
            return

        case .frameTooLarge:
            writeResponseBestEffort(
                ControlResponse.failure(
                    .invalidRequest,
                    message: "Request exceeds \(ControlSocketConstants.maxFrameBytes)-byte frame limit."
                ),
                to: clientFD
            )
            _ = Darwin.close(clientFD)
            releaseSlot()
            return

        case let .frame(frameData):
            let request: ControlRequest
            do {
                request = try ControlSocketCodec.decode(ControlRequest.self, from: frameData)
            } catch {
                writeResponseBestEffort(
                    ControlResponse.failure(.invalidRequest, message: "Invalid control request JSON."),
                    to: clientFD
                )
                _ = Darwin.close(clientFD)
                releaseSlot()
                return
            }

            Task { [weak self] in
                guard let self else {
                    _ = Darwin.close(clientFD)
                    releaseSlot()
                    return
                }
                let response = await self.dispatchRequest(request)
                self.ioQueue.async {
                    self.writeResponseBestEffort(response, to: clientFD)
                    _ = Darwin.close(clientFD)
                    releaseSlot()
                }
            }
        }
    }

    private func writeResponseBestEffort(_ response: ControlResponse, to fd: Int32) {
        guard let payload = try? ControlSocketCodec.encodeLine(response) else { return }
        try? ConfigFileIO.writeAll(payload, to: fd)
    }

    @MainActor
    private func dispatchRequest(_ request: ControlRequest) async -> ControlResponse {
        guard let store, !store.isTerminating else {
            return ControlResponse.failure(.appNotRunning, message: "TunnelBar is shutting down.")
        }

        switch request {
        case let .list(target):
            let effectiveTarget = target ?? .all
            switch ControlTargetResolver.resolve(effectiveTarget, in: store.items) {
            case let .success(matches):
                return ControlResponse.success(tunnels: matches.map { ControlTunnelStatus.from($0) })
            case .failure(.notFound):
                return ControlResponse.success(tunnels: [])
            case let .failure(error):
                return ControlResponse.failure(error.errorCode, message: error.message)
            }

        case let .status(target, includeDiagnostics):
            let effectiveTarget = target ?? .all
            switch ControlTargetResolver.resolve(effectiveTarget, in: store.items) {
            case let .success(matches):
                return ControlResponse.success(
                    tunnels: matches.map { ControlTunnelStatus.from($0, includeDiagnostics: includeDiagnostics) }
                )
            case let .failure(error):
                return ControlResponse.failure(error.errorCode, message: error.message)
            }

        case let .connect(target, wait, timeoutSeconds):
            return await handleConnect(
                store: store,
                target: target,
                wait: wait,
                timeoutSeconds: ControlSocketConstants.clampTimeout(timeoutSeconds)
            )

        case let .disconnect(target):
            return await handleDisconnect(store: store, target: target)

        case let .add(spec, dryRun):
            return handleAdd(store: store, spec: spec, dryRun: dryRun)

        case let .update(target, patch, dryRun):
            return handleUpdate(store: store, target: target, patch: patch, dryRun: dryRun)

        case let .delete(target, dryRun):
            return await handleDelete(store: store, target: target, dryRun: dryRun)
        }
    }

    @MainActor
    private func handleAdd(
        store: TunnelStore,
        spec: ControlTunnelCreateSpec,
        dryRun: Bool
    ) -> ControlResponse {
        guard !store.configStore.isReadOnly else {
            return ControlResponse.failure(
                .readOnlyConfig,
                message: "Configuration is read-only; resolve config recovery in TunnelBar Settings before modifying tunnels."
            )
        }

        let candidate = spec.toTunnelConfig()
        if let reason = SSHCommandBuilder.validate(
            candidate,
            siblings: store.items.map(\.config),
            fileExists: fileExists
        ) {
            let detail = ControlFailureDetail.from(.invalidConfiguration(reason))
            return ControlResponse.failure(.invalidConfiguration, message: detail.message)
        }

        if dryRun {
            return ControlResponse.success(
                tunnels: [ControlTunnelStatus.from(TunnelItem(config: candidate))],
                message: "Dry run: tunnel would be added."
            )
        }

        store.addTunnel(candidate)
        onMutation?(.added(candidate.id))
        let addedStatus = store.item(for: candidate.id).map { ControlTunnelStatus.from($0) }
            ?? ControlTunnelStatus.from(TunnelItem(config: candidate))
        let label = candidate.name.isEmpty ? candidate.id.uuidString : candidate.name
        return ControlResponse.success(
            tunnels: [addedStatus],
            message: "Added tunnel '\(label)'."
        )
    }

    @MainActor
    private func handleUpdate(
        store: TunnelStore,
        target: ControlTarget,
        patch: ControlTunnelUpdatePatch,
        dryRun: Bool
    ) -> ControlResponse {
        guard !store.configStore.isReadOnly else {
            return ControlResponse.failure(
                .readOnlyConfig,
                message: "Configuration is read-only; resolve config recovery in TunnelBar Settings before modifying tunnels."
            )
        }
        guard case .tunnel = target else {
            return ControlResponse.failure(.invalidRequest, message: "'update' requires a single tunnel name or UUID.")
        }
        guard !patch.isEmpty else {
            return ControlResponse.failure(.invalidRequest, message: "No update fields specified.")
        }

        let item: TunnelItem
        switch ControlTargetResolver.resolve(target, in: store.items) {
        case let .success(matches):
            guard let first = matches.first else {
                return ControlResponse.failure(.notFound, message: "Tunnel not found.")
            }
            item = first
        case let .failure(error):
            return ControlResponse.failure(error.errorCode, message: error.message)
        }

        if item.config.authMethod == .password, patch.sshKeyPath != nil {
            return ControlResponse.failure(
                .invalidConfiguration,
                message: "Cannot modify --key on a password-authenticated tunnel via CLI; switch authentication method in TunnelBar Settings."
            )
        }

        let updated = patch.applied(to: item.config)
        if let reason = SSHCommandBuilder.validate(
            updated,
            siblings: store.items.map(\.config),
            fileExists: fileExists,
            hasStoredPassword: { [credentialStore = store.credentialStore] in
                credentialStore.hasPassword(for: $0)
            }
        ) {
            let detail = ControlFailureDetail.from(.invalidConfiguration(reason))
            return ControlResponse.failure(.invalidConfiguration, message: detail.message)
        }

        let connectionSpecChanged = updated.connectionIdentityChanged(comparedTo: item.config)
        if dryRun {
            let previewItem = TunnelItem(config: updated)
            previewItem.setState(item.state)
            previewItem.setWarning(item.warning)
            let message = (connectionSpecChanged && item.state.isRunningOrPending)
                ? "Dry run: tunnel would be updated and reconnected."
                : "Dry run: tunnel would be updated."
            return ControlResponse.success(
                tunnels: [ControlTunnelStatus.from(previewItem)],
                message: message
            )
        }

        let willReconnect = connectionSpecChanged && (item.state.isRunningOrPending || item.activeProcess != nil)
        if connectionSpecChanged {
            store.applyConnectionUpdateAndReconnect(updated)
        } else {
            store.applyMetadataUpdate(updated, persist: true)
        }
        onMutation?(.updated(updated))

        let updatedStatus = store.item(for: updated.id).map { ControlTunnelStatus.from($0) }
            ?? ControlTunnelStatus.from(TunnelItem(config: updated))
        let label = updated.name.isEmpty ? updated.id.uuidString : updated.name
        let message = willReconnect
            ? "Updated tunnel '\(label)' and triggered reconnect."
            : "Updated tunnel '\(label)'."
        return ControlResponse.success(
            tunnels: [updatedStatus],
            message: message
        )
    }

    @MainActor
    private func handleDelete(
        store: TunnelStore,
        target: ControlTarget,
        dryRun: Bool
    ) async -> ControlResponse {
        guard !store.configStore.isReadOnly else {
            return ControlResponse.failure(
                .readOnlyConfig,
                message: "Configuration is read-only; resolve config recovery in TunnelBar Settings before modifying tunnels."
            )
        }
        guard case .tunnel = target else {
            return ControlResponse.failure(.invalidRequest, message: "'delete' requires a single tunnel name or UUID.")
        }

        let item: TunnelItem
        switch ControlTargetResolver.resolve(target, in: store.items) {
        case let .success(matches):
            guard let first = matches.first else {
                return ControlResponse.failure(.notFound, message: "Tunnel not found.")
            }
            item = first
        case let .failure(error):
            return ControlResponse.failure(error.errorCode, message: error.message)
        }

        let currentStatus = ControlTunnelStatus.from(item)
        if dryRun {
            return ControlResponse.success(
                tunnels: [currentStatus],
                message: "Dry run: tunnel would be deleted."
            )
        }

        let activeProcess = item.activeProcess
        _ = store.deleteTunnel(id: item.id)
        onMutation?(.deleted(item.id))

        if let activeProcess, !activeProcess.hasExited {
            let drainDuration = Duration.milliseconds(Int64((disconnectWaitSeconds * 1000.0).rounded()))
            _ = await activeProcess.terminateAndDrain(timeout: drainDuration)
        }

        let label = currentStatus.name.isEmpty ? currentStatus.id : currentStatus.name
        return ControlResponse.success(
            tunnels: [currentStatus],
            message: "Deleted tunnel '\(label)'."
        )
    }

    @MainActor
    private func handleConnect(
        store: TunnelStore,
        target: ControlTarget,
        wait: Bool,
        timeoutSeconds: Double
    ) async -> ControlResponse {
        let matches: [TunnelItem]
        switch ControlTargetResolver.resolve(target, in: store.items) {
        case let .success(resolved):
            matches = resolved
        case let .failure(error):
            return ControlResponse.failure(error.errorCode, message: error.message)
        }

        guard !matches.isEmpty else {
            return ControlResponse.success(tunnels: [], message: "No tunnels configured.")
        }

        let targetIDs = matches.map(\.id)
        var alreadyConnectedIDs = Set<UUID>()
        var startedIDs = Set<UUID>()
        var baselineTransitions: [UUID: UInt64] = [:]

        for item in matches {
            switch item.state {
            case .connected:
                alreadyConnectedIDs.insert(item.id)
            case .connecting:
                break
            case .disconnected, .failed, .reconnecting, .disconnecting:
                startedIDs.insert(item.id)
                baselineTransitions[item.id] = item.stateTransitionCount
            }
        }

        switch target {
        case .all:
            store.connectAll()
        case .group:
            if let canonicalGroup = matches.first?.config.normalizedGroup {
                store.connectGroup(canonicalGroup)
            }
        case .tunnel:
            if let item = matches.first, startedIDs.contains(item.id) {
                store.connect(id: item.id, resetRetryBudget: true)
            }
        }

        guard wait else {
            return ControlResponse.success(tunnels: snapshotStatuses(for: targetIDs, in: store))
        }

        let timedOut = await waitUntil(timeoutSeconds: timeoutSeconds) {
            guard !store.isTerminating, self.isRunning else { return true }
            _ = store.items
            var allSettled = true
            for id in targetIDs {
                if alreadyConnectedIDs.contains(id) { continue }
                guard let item = store.item(for: id) else { continue }
                let transitionCount = item.stateTransitionCount
                let currentState = item.state
                if startedIDs.contains(id), transitionCount <= (baselineTransitions[id] ?? 0) {
                    allSettled = false
                    continue
                }
                switch currentState {
                case .connected, .failed, .disconnected:
                    break
                case .connecting, .disconnecting, .reconnecting:
                    allSettled = false
                }
            }
            return allSettled
        }

        let statuses = snapshotStatuses(for: targetIDs, in: store)
        if !timedOut, statuses.count == targetIDs.count, statuses.allSatisfy({ $0.state == "connected" }) {
            return ControlResponse.success(tunnels: statuses)
        }

        if timedOut {
            let pendingNames = statuses
                .filter { $0.state != "connected" && $0.state != "failed" }
                .map { $0.name.isEmpty ? $0.id : $0.name }
            if !pendingNames.isEmpty {
                let formattedSeconds = Self.formatTimeoutLabel(timeoutSeconds)
                let message = "Timed out after \(formattedSeconds)s waiting for \(pendingNames.joined(separator: ", "))."
                return ControlResponse.failure(.timeout, message: message, tunnels: statuses)
            }
        }

        if let firstFailure = statuses.compactMap(\.failure).first {
            return ControlResponse.failure(.tunnelFailed, message: firstFailure.message, tunnels: statuses)
        }

        return ControlResponse.failure(
            .tunnelFailed,
            message: "One or more tunnels failed to reach connected state.",
            tunnels: statuses
        )
    }

    @MainActor
    private func handleDisconnect(
        store: TunnelStore,
        target: ControlTarget
    ) async -> ControlResponse {
        let matches: [TunnelItem]
        switch ControlTargetResolver.resolve(target, in: store.items) {
        case let .success(resolved):
            matches = resolved
        case let .failure(error):
            return ControlResponse.failure(error.errorCode, message: error.message)
        }

        guard !matches.isEmpty else {
            return ControlResponse.success(tunnels: [], message: "No tunnels configured.")
        }

        let targetIDs = matches.map(\.id)
        switch target {
        case .all:
            store.disconnectAll()
        case .group:
            if let canonicalGroup = matches.first?.config.normalizedGroup {
                store.disconnectGroup(canonicalGroup)
            }
        case .tunnel:
            if let item = matches.first {
                store.disconnect(id: item.id)
            }
        }

        _ = await waitUntil(timeoutSeconds: disconnectWaitSeconds) {
            guard !store.isTerminating, self.isRunning else { return true }
            _ = store.items
            var allSettled = true
            for id in targetIDs {
                guard let item = store.item(for: id) else { continue }
                if item.state.isRunningOrPending {
                    allSettled = false
                }
            }
            return allSettled
        }

        return ControlResponse.success(tunnels: snapshotStatuses(for: targetIDs, in: store))
    }

    @MainActor
    private func snapshotStatuses(for targetIDs: [UUID], in store: TunnelStore) -> [ControlTunnelStatus] {
        targetIDs.compactMap { store.item(for: $0).map { ControlTunnelStatus.from($0) } }
    }

    @MainActor
    private func waitUntil(timeoutSeconds: Double, condition: @MainActor () -> Bool) async -> Bool {
        let waiterID = UUID()
        let signal = WakeSignal<Void>()
        state.withLock { $0.activeWaiters[waiterID] = signal }
        defer {
            state.withLock { _ = $0.activeWaiters.removeValue(forKey: waiterID) }
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let timeoutTask = Task {
            let nanoseconds = UInt64((max(timeoutSeconds, 0.05) * 1_000_000_000.0).rounded())
            try? await Task.sleep(nanoseconds: nanoseconds)
            signal.signal()
        }
        defer { timeoutTask.cancel() }

        while true {
            signal.clearPending()
            let satisfied = withObservationTracking {
                condition()
            } onChange: {
                signal.signal()
            }

            if satisfied {
                return false
            }
            if Date() >= deadline || Task.isCancelled || !isRunning {
                return true
            }
            await signal.wait()
        }
    }

    private static func formatTimeoutLabel(_ seconds: Double) -> String {
        if seconds.rounded() == seconds {
            return String(Int(seconds))
        }
        return String(format: "%.1f", seconds)
    }
}
