import AppKit
import Foundation
import Observation

enum SettingsTab: String, CaseIterable, Sendable {
    case tunnels, general, about

    var titleKey: String {
        switch self {
        case .tunnels: "settings.tab.tunnels"
        case .general: "settings.tab.general"
        case .about: "settings.tab.about"
        }
    }

    var symbolName: String {
        switch self {
        case .tunnels: "point.3.connected.trianglepath.dotted"
        case .general: "gearshape"
        case .about: "info.circle"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier { NSToolbarItem.Identifier(rawValue) }

    init?(toolbarIdentifier: NSToolbarItem.Identifier) {
        self.init(rawValue: toolbarIdentifier.rawValue)
    }
}

struct TunnelDraft: Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var host: String
    var sshPortText: String
    var user: String
    var authMethod: SSHAuthMethod
    var sshKeyPath: String
    var passwordText: String
    var localPortText: String
    var remoteBindAddress: String
    var remotePortText: String
    var enabled: Bool
    var autoReconnect: Bool?
    var probeConnectionQuality: Bool?
    var hasAttemptedSave: Bool
    let isStagedNew: Bool

    var effectiveSSHKeyPath: String { authMethod == .key ? sshKeyPath : "" }

    init(from config: TunnelConfig, storedPassword: String = "", isStagedNew: Bool = false) {
        self.id = config.id
        self.name = config.name
        self.host = config.host
        self.sshPortText = config.sshPort.map(String.init) ?? ""
        self.user = config.user
        self.authMethod = config.authMethod
        self.sshKeyPath = config.sshKeyPath
        self.passwordText = storedPassword
        self.localPortText = config.localPort > 0 ? String(config.localPort) : ""
        self.remoteBindAddress = config.remoteBindAddress
        self.remotePortText = config.remotePort > 0 ? String(config.remotePort) : ""
        self.enabled = config.enabled
        self.autoReconnect = config.autoReconnect
        self.probeConnectionQuality = config.probeConnectionQuality
        self.hasAttemptedSave = false
        self.isStagedNew = isStagedNew
    }

    func hasConnectionChanges(comparedTo persisted: TunnelConfig, persistedPassword: String = "") -> Bool {
        let authMaterialChanged = authMethod == .key
            ? sshKeyPath != persisted.sshKeyPath
            : passwordText != persistedPassword
        return host != persisted.host
            || sshPortText != (persisted.sshPort.map(String.init) ?? "")
            || user != persisted.user
            || authMethod != persisted.authMethod
            || authMaterialChanged
            || localPortText != String(persisted.localPort)
            || remoteBindAddress != persisted.remoteBindAddress
            || remotePortText != String(persisted.remotePort)
    }

    func parsedConfig() -> TunnelConfig {
        TunnelConfig(
            id: id,
            name: name,
            host: host,
            sshPort: sshPortText.isEmpty ? nil : (Int(sshPortText) ?? 0),
            user: user,
            authMethod: authMethod,
            sshKeyPath: effectiveSSHKeyPath,
            remotePort: Int(remotePortText) ?? 0,
            localPort: Int(localPortText) ?? 0,
            remoteBindAddress: remoteBindAddress,
            enabled: enabled,
            autoReconnect: autoReconnect,
            probeConnectionQuality: probeConnectionQuality
        )
    }

    func validate(
        siblings: [TunnelConfig],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> InvalidConfigReason? {
        if let syntaxError = SSHCommandBuilder.validateTargetSyntax(
            host: host,
            user: user,
            remoteBindAddress: remoteBindAddress
        ) {
            return syntaxError
        }

        if !localPortText.isEmpty {
            guard let localPort = Int(localPortText), (1...65_535).contains(localPort) else {
                return .invalidPort(Int(localPortText) ?? 0)
            }
            if let duplicate = siblings.first(where: { $0.id != id && $0.locallyBoundPorts.contains(localPort) }) {
                return .duplicateLocalPort(port: localPort, otherTunnelName: duplicate.name)
            }
        }
        for portText in [remotePortText, sshPortText] where !portText.isEmpty {
            guard let port = Int(portText), (1...65_535).contains(port) else {
                return .invalidPort(Int(portText) ?? 0)
            }
        }

        if authMethod == .key {
            let expandedKey = parsedConfig().expandedSSHKeyPath
            if !expandedKey.isEmpty, !fileExists(expandedKey) {
                return .missingIdentityFile(effectiveSSHKeyPath)
            }
        }
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyHost }
        if localPortText.isEmpty || remotePortText.isEmpty { return .emptyPorts }
        if authMethod == .password, passwordText.isEmpty { return .emptyPassword }
        return nil
    }
}

@MainActor
@Observable
final class TunnelWorkspaceModel {
    let store: TunnelStore
    let configStore: ConfigStore
    let updateChecker: UpdateChecker

    var selectedTab: SettingsTab = .tunnels
    var selectedTunnelID: UUID?
    var isSettingsWindowVisible = false
    private(set) var drafts: [UUID: TunnelDraft] = [:]
    private(set) var stagedNewDraft: TunnelDraft?

    @ObservationIgnored private let localizer: Localizer?
    @ObservationIgnored private var pendingNameSaveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingNameSaveIDs: Set<UUID> = []
    @ObservationIgnored private var passwordCache: [UUID: String] = [:]

    init(
        store: TunnelStore,
        configStore: ConfigStore,
        updateChecker: UpdateChecker? = nil,
        localizer: Localizer? = nil
    ) {
        self.store = store
        self.configStore = configStore
        self.updateChecker = updateChecker ?? UpdateChecker()
        self.localizer = localizer
        self.selectedTunnelID = store.items.first?.id
    }

    var activeDraft: TunnelDraft? { selectedTunnelID.flatMap(draft(for:)) }
    var activeItem: TunnelItem? { selectedTunnelID.flatMap(store.item(for:)) }

    func draft(for id: UUID) -> TunnelDraft? {
        if let staged = stagedNewDraft, staged.id == id { return staged }
        if let existing = drafts[id] { return existing }
        guard let item = store.item(for: id) else { return nil }
        return TunnelDraft(from: item.config, storedPassword: persistedPassword(for: id))
    }

    func isDirty(id: UUID) -> Bool {
        if let staged = stagedNewDraft, staged.id == id { return true }
        guard let draft = drafts[id], let item = store.item(for: id) else { return false }
        return draft.hasConnectionChanges(comparedTo: item.config, persistedPassword: persistedPassword(for: id))
    }

    func validationError(for draft: TunnelDraft) -> InvalidConfigReason? {
        draft.validate(siblings: store.items.map(\.config))
    }

    func ensureValidSelection() {
        if let selectedTunnelID, stagedNewDraft?.id == selectedTunnelID || store.item(for: selectedTunnelID) != nil {
            return
        }
        selectedTunnelID = store.items.first?.id ?? stagedNewDraft?.id
    }

    func flushSelectionIfLeavingTunnels(to targetTab: SettingsTab) {
        guard selectedTab == .tunnels, targetTab != .tunnels, let currentID = selectedTunnelID else { return }
        flushPendingNameSave(for: currentID)
        commitIdleDraftIfValid(for: currentID)
    }

    func selectTunnel(id: UUID?) {
        if let previousID = selectedTunnelID, previousID != id {
            flushPendingNameSave(for: previousID)
            commitIdleDraftIfValid(for: previousID)
        }
        selectedTunnelID = id
    }

    func stageNewTunnel(defaultName: String = "") {
        guard !configStore.isReadOnly else { return }
        if let previousID = selectedTunnelID {
            flushPendingNameSave(for: previousID)
            commitIdleDraftIfValid(for: previousID)
        }
        selectedTab = .tunnels
        if let existingStaged = stagedNewDraft {
            selectedTunnelID = existingStaged.id
            return
        }
        let fresh = TunnelConfig(name: defaultName, remotePort: 0, localPort: 0)
        stagedNewDraft = TunnelDraft(from: fresh, storedPassword: "", isStagedNew: true)
        selectedTunnelID = fresh.id
    }

    func discardStagedNewTunnel() {
        guard let staged = stagedNewDraft else { return }
        stagedNewDraft = nil
        if selectedTunnelID == staged.id { selectedTunnelID = store.items.first?.id }
    }

    @discardableResult
    func saveStagedNewTunnel() -> Bool {
        guard !configStore.isReadOnly, let staged = stagedNewDraft else { return false }
        if validationError(for: staged) != nil {
            stagedNewDraft?.hasAttemptedSave = true
            return false
        }
        guard persistCredential(for: staged) else { return false }
        let config = staged.parsedConfig()
        store.addTunnel(config)
        stagedNewDraft = nil
        selectedTunnelID = config.id
        return true
    }

    func updateName(for id: UUID, name: String) {
        mutateDraft(for: id) { $0.name = name } syncPersisted: { item, _ in
            var updated = item.config
            updated.name = name
            store.applyMetadataUpdate(updated, persist: false)
            pendingNameSaveIDs.insert(id)
            pendingNameSaveTasks[id]?.cancel()
            pendingNameSaveTasks[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { self?.flushPendingNameSave(for: id) }
            }
            return updated
        }
    }

    func flushPendingNameSave(for id: UUID) {
        pendingNameSaveTasks.removeValue(forKey: id)?.cancel()
        guard pendingNameSaveIDs.remove(id) != nil, !configStore.isReadOnly, let item = store.item(for: id) else { return }
        store.applyMetadataUpdate(item.config, persist: true)
    }

    func updateMetadata(for id: UUID, _ mutate: (inout TunnelDraft) -> Void) {
        mutateDraft(for: id, mutate: mutate) { item, current in
            pendingNameSaveTasks.removeValue(forKey: id)?.cancel()
            pendingNameSaveIDs.remove(id)
            var updated = item.config
            updated.name = current.name
            updated.enabled = current.enabled
            updated.autoReconnect = current.autoReconnect
            updated.probeConnectionQuality = current.probeConnectionQuality
            store.applyMetadataUpdate(updated, persist: true)
            return updated
        }
    }

    func updateConnectionField(for id: UUID, _ mutate: (inout TunnelDraft) -> Void) {
        mutateDraft(for: id, mutate: mutate) { item, _ in item.config }
    }

    func commitOnSubmit(for id: UUID) {
        if let staged = stagedNewDraft, staged.id == id {
            _ = saveStagedNewTunnel()
            return
        }
        flushPendingNameSave(for: id)
        commitIdleDraftIfValid(for: id)
    }

    func commitIdleDraftIfValid(for id: UUID) {
        _ = commitMergedDraft(for: id, requireIdle: true)
    }

    @discardableResult
    func applyConnectionChanges(for id: UUID) -> Bool {
        commitMergedDraft(for: id, requireIdle: false)
    }

    func revertDraft(for id: UUID) {
        if let staged = stagedNewDraft, staged.id == id {
            discardStagedNewTunnel()
            return
        }
        drafts.removeValue(forKey: id)
    }

    func flushValidIdleDraftsOnClose() {
        Array(pendingNameSaveIDs).forEach(flushPendingNameSave(for:))
        Array(drafts.keys).forEach(commitIdleDraftIfValid(for:))
    }

    func duplicateTunnel(id: UUID, copiedName: String) {
        guard !configStore.isReadOnly, let source = store.item(for: id)?.config else { return }
        if let currentID = selectedTunnelID {
            flushPendingNameSave(for: currentID)
            commitIdleDraftIfValid(for: currentID)
        }
        var copy = source
        copy.id = UUID()
        copy.name = copiedName
        copy.localPort = nextAvailableLocalPort(startingAt: source.localPort + 1)
        copy.enabled = false

        if source.authMethod == .password {
            do {
                if let sourcePassword = try store.credentialStore.loadPasswordStrict(for: id), !sourcePassword.isEmpty {
                    try store.credentialStore.setPassword(sourcePassword, for: copy.id)
                    passwordCache[copy.id] = sourcePassword
                }
            } catch {
                reportCredentialError(error)
                return
            }
        }
        store.addTunnel(copy)
        selectedTunnelID = copy.id
    }

    func deleteTunnel(id: UUID) {
        if let staged = stagedNewDraft, staged.id == id {
            discardStagedNewTunnel()
            return
        }
        guard !configStore.isReadOnly else { return }
        let items = store.items
        var nextSelection: UUID?
        if let index = items.firstIndex(where: { $0.id == id }) {
            nextSelection = (index + 1 < items.count) ? items[index + 1].id : (index > 0 ? items[index - 1].id : nil)
        }
        pendingNameSaveTasks.removeValue(forKey: id)?.cancel()
        pendingNameSaveIDs.remove(id)
        drafts.removeValue(forKey: id)
        passwordCache.removeValue(forKey: id)
        if let credentialError = store.deleteTunnel(id: id) { reportCredentialError(credentialError) }
        if selectedTunnelID == id { selectedTunnelID = nextSelection ?? stagedNewDraft?.id }
    }

    func resetAfterConfigReload() {
        pendingNameSaveTasks.values.forEach { $0.cancel() }
        pendingNameSaveTasks.removeAll()
        pendingNameSaveIDs.removeAll()
        drafts.removeAll()
        passwordCache.removeAll()
        stagedNewDraft = nil
        selectedTunnelID = store.items.first?.id
    }

    private func mutateDraft(
        for id: UUID,
        mutate: (inout TunnelDraft) -> Void,
        syncPersisted: (TunnelItem, TunnelDraft) -> TunnelConfig
    ) {
        if var staged = stagedNewDraft, staged.id == id {
            mutate(&staged)
            stagedNewDraft = staged
            return
        }
        guard !configStore.isReadOnly, let item = store.item(for: id) else { return }
        let savedPassword = persistedPassword(for: id)
        var current = drafts[id] ?? TunnelDraft(from: item.config, storedPassword: savedPassword)
        mutate(&current)
        let persisted = syncPersisted(item, current)
        if current.hasConnectionChanges(comparedTo: persisted, persistedPassword: savedPassword) {
            drafts[id] = current
        } else {
            drafts.removeValue(forKey: id)
        }
    }

    private func commitMergedDraft(for id: UUID, requireIdle: Bool) -> Bool {
        guard !configStore.isReadOnly,
              let draft = drafts[id],
              let item = store.item(for: id),
              (!requireIdle || !item.state.isRunningOrPending),
              validationError(for: draft) == nil,
              persistCredential(for: draft)
        else { return false }

        var merged = draft.parsedConfig()
        merged.name = item.config.name
        merged.group = item.config.group
        merged.enabled = item.config.enabled
        merged.autoReconnect = item.config.autoReconnect
        merged.probeConnectionQuality = item.config.probeConnectionQuality
        store.applyConnectionUpdateAndReconnect(merged)
        drafts.removeValue(forKey: id)
        return true
    }

    private func persistedPassword(for id: UUID) -> String {
        if let cached = passwordCache[id] { return cached }
        let loaded = store.credentialStore.password(for: id) ?? ""
        passwordCache[id] = loaded
        return loaded
    }

    private func persistCredential(for draft: TunnelDraft) -> Bool {
        do {
            switch draft.authMethod {
            case .password:
                try store.credentialStore.setPassword(draft.passwordText, for: draft.id)
                passwordCache[draft.id] = draft.passwordText
            case .key:
                try store.credentialStore.deletePassword(for: draft.id)
                passwordCache[draft.id] = ""
            }
            return true
        } catch {
            reportCredentialError(error)
            return false
        }
    }

    private func reportCredentialError(_ error: Error) {
        if let credError = error as? CredentialStoreError, let localizer {
            configStore.reportSaveError(localizer.describe(credError))
        } else {
            configStore.reportSaveError(error.localizedDescription)
        }
    }

    private func nextAvailableLocalPort(startingAt preferred: Int = 8080) -> Int {
        let used = Set(store.items.flatMap(\.config.locallyBoundPorts))
        var candidate = max(1024, min(preferred, 65_535))
        while used.contains(candidate), candidate < 65_535 { candidate += 1 }
        if !used.contains(candidate) { return candidate }
        return (8080...65_535).first { !used.contains($0) } ?? 8080
    }
}
