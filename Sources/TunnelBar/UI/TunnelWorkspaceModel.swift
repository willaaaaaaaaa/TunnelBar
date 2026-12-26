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

struct ForwardRuleDraft: Identifiable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Equatable, Sendable {
        case local
        case dynamic
    }

    let id: UUID
    var kind: Kind
    var label: String
    var localPortText: String
    var remoteBindAddress: String
    var remotePortText: String

    init(
        id: UUID = UUID(),
        kind: Kind = .local,
        label: String = "",
        localPortText: String = "",
        remoteBindAddress: String = "127.0.0.1",
        remotePortText: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.localPortText = localPortText
        self.remoteBindAddress = remoteBindAddress
        self.remotePortText = remotePortText
    }

    init(from rule: ForwardRule) {
        self.id = rule.id
        self.label = rule.label
        switch rule.kind {
        case let .local(localPort, remoteBindAddress, remotePort):
            self.kind = .local
            self.localPortText = localPort > 0 ? String(localPort) : ""
            self.remoteBindAddress = remoteBindAddress
            self.remotePortText = remotePort > 0 ? String(remotePort) : ""
        case let .dynamic(localPort):
            self.kind = .dynamic
            self.localPortText = localPort > 0 ? String(localPort) : ""
            self.remoteBindAddress = "127.0.0.1"
            self.remotePortText = ""
        case let .remote(remoteBindAddress, remotePort, _, localTargetPort):
            self.kind = .local
            self.localPortText = localTargetPort > 0 ? String(localTargetPort) : ""
            self.remoteBindAddress = remoteBindAddress
            self.remotePortText = remotePort > 0 ? String(remotePort) : ""
        }
    }

    func parsedRule() -> ForwardRule {
        switch kind {
        case .local:
            ForwardRule(
                id: id,
                label: label,
                kind: .local(
                    localPort: Int(localPortText) ?? 0,
                    remoteBindAddress: remoteBindAddress,
                    remotePort: Int(remotePortText) ?? 0
                )
            )
        case .dynamic:
            ForwardRule(
                id: id,
                label: label,
                kind: .dynamic(localPort: Int(localPortText) ?? 0)
            )
        }
    }

    func matchesConnectionSpec(of persisted: ForwardRule) -> Bool {
        let baseline = ForwardRuleDraft(from: persisted)
        guard kind == baseline.kind, localPortText == baseline.localPortText else { return false }
        switch kind {
        case .local:
            return remoteBindAddress == baseline.remoteBindAddress
                && remotePortText == baseline.remotePortText
        case .dynamic:
            return true
        }
    }
}

struct TunnelDraft: Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var group: String
    var host: String
    var sshPortText: String
    var user: String
    var authMethod: SSHAuthMethod
    var sshKeyPath: String
    var passwordText: String
    var rules: [ForwardRuleDraft]
    var enabled: Bool
    var autoReconnect: Bool?
    var probeConnectionQuality: Bool?
    var hasAttemptedSave: Bool
    let isStagedNew: Bool

    var effectiveSSHKeyPath: String { authMethod == .key ? sshKeyPath : "" }

    var localPortText: String {
        get { rules.first?.localPortText ?? "" }
        set {
            if rules.isEmpty {
                rules = [ForwardRuleDraft(localPortText: newValue)]
            } else {
                rules[0].localPortText = newValue
            }
        }
    }

    var remoteBindAddress: String {
        get { rules.first(where: { $0.kind == .local })?.remoteBindAddress ?? "127.0.0.1" }
        set {
            if let index = rules.firstIndex(where: { $0.kind == .local }) {
                rules[index].remoteBindAddress = newValue
            } else if rules.isEmpty {
                rules = [ForwardRuleDraft(remoteBindAddress: newValue)]
            }
        }
    }

    var remotePortText: String {
        get { rules.first(where: { $0.kind == .local })?.remotePortText ?? "" }
        set {
            if let index = rules.firstIndex(where: { $0.kind == .local }) {
                rules[index].remotePortText = newValue
            } else if rules.isEmpty {
                rules = [ForwardRuleDraft(remotePortText: newValue)]
            }
        }
    }

    var primaryRemotePort: Int { Int(remotePortText) ?? 0 }

    init(from config: TunnelConfig, storedPassword: String = "", isStagedNew: Bool = false) {
        self.id = config.id
        self.name = config.name
        self.group = config.group
        self.host = config.host
        self.sshPortText = config.sshPort.map(String.init) ?? ""
        self.user = config.user
        self.authMethod = config.authMethod
        self.sshKeyPath = config.sshKeyPath
        self.passwordText = storedPassword
        self.rules = config.rules.map(ForwardRuleDraft.init(from:))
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
        let rulesChanged = rules.count != persisted.rules.count
            || zip(rules, persisted.rules).contains { !$0.matchesConnectionSpec(of: $1) }
        return host != persisted.host
            || sshPortText != (persisted.sshPort.map(String.init) ?? "")
            || user != persisted.user
            || authMethod != persisted.authMethod
            || authMaterialChanged
            || rulesChanged
    }

    func parsedConfig() -> TunnelConfig {
        TunnelConfig(
            id: id,
            name: name,
            group: group,
            host: host,
            sshPort: sshPortText.isEmpty ? nil : (Int(sshPortText) ?? 0),
            user: user,
            authMethod: authMethod,
            sshKeyPath: effectiveSSHKeyPath,
            rules: rules.map { $0.parsedRule() },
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
            remoteBindAddress: ""
        ) {
            return syntaxError
        }

        if !sshPortText.isEmpty {
            guard let sshPort = Int(sshPortText), (1...65_535).contains(sshPort) else {
                return .invalidPort(Int(sshPortText) ?? 0)
            }
        }

        var seenLocalPorts: Set<Int> = []
        for rule in rules {
            if rule.kind == .local,
               let syntaxError = SSHCommandBuilder.validateTargetSyntax(
                   host: "",
                   user: "",
                   remoteBindAddress: rule.remoteBindAddress
               )
            {
                return syntaxError
            }
            if !rule.localPortText.isEmpty {
                guard let localPort = Int(rule.localPortText), (1...65_535).contains(localPort) else {
                    return .invalidPort(Int(rule.localPortText) ?? 0)
                }
                if !seenLocalPorts.insert(localPort).inserted {
                    return .duplicateLocalPort(port: localPort, otherTunnelName: name)
                }
                if let duplicate = siblings.first(where: { $0.id != id && $0.locallyBoundPorts.contains(localPort) }) {
                    return .duplicateLocalPort(port: localPort, otherTunnelName: duplicate.name)
                }
            }
            if rule.kind == .local, !rule.remotePortText.isEmpty {
                guard let remotePort = Int(rule.remotePortText), (1...65_535).contains(remotePort) else {
                    return .invalidPort(Int(rule.remotePortText) ?? 0)
                }
            }
        }

        if authMethod == .key {
            let expandedKey = parsedConfig().expandedSSHKeyPath
            if !expandedKey.isEmpty, !fileExists(expandedKey) {
                return .missingIdentityFile(effectiveSSHKeyPath)
            }
        }
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyHost }
        if rules.isEmpty { return .emptyRules }
        for rule in rules {
            if rule.localPortText.isEmpty || (rule.kind == .local && rule.remotePortText.isEmpty) {
                return .emptyPorts
            }
        }
        if authMethod == .password, passwordText.isEmpty { return .emptyPassword }
        return nil
    }
}

struct TunnelGroupSection: Identifiable {
    let name: String
    let items: [TunnelItem]

    var id: String { name }
    var isNamedGroup: Bool { !name.isEmpty }
    @MainActor var connectedCount: Int { items.filter { $0.state.isConnected }.count }
    @MainActor var activeOrPendingCount: Int { items.filter { $0.state.isRunningOrPending }.count }
    @MainActor var isPartiallyActive: Bool { activeOrPendingCount > 0 && activeOrPendingCount < items.count }
}

enum TunnelListGrouping {
    @MainActor
    static func hasNamedGroups(in items: [TunnelItem]) -> Bool {
        items.contains { !$0.config.normalizedGroup.isEmpty }
    }

    @MainActor
    static func matches(item: TunnelItem, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let config = item.config
        if config.name.localizedCaseInsensitiveContains(trimmed)
            || config.normalizedGroup.localizedCaseInsensitiveContains(trimmed)
            || config.host.localizedCaseInsensitiveContains(trimmed)
            || config.user.localizedCaseInsensitiveContains(trimmed)
        {
            return true
        }
        let lowerQuery = trimmed.lowercased()
        for rule in config.rules {
            switch rule.kind {
            case let .local(localPort, remoteBindAddress, remotePort):
                if String(localPort).contains(lowerQuery)
                    || String(remotePort).contains(lowerQuery)
                    || remoteBindAddress.localizedCaseInsensitiveContains(trimmed)
                {
                    return true
                }
            case let .dynamic(localPort):
                if String(localPort).contains(lowerQuery)
                    || "socks5".contains(lowerQuery)
                    || "-d".contains(lowerQuery)
                {
                    return true
                }
            case let .remote(_, remotePort, _, localTargetPort):
                if String(remotePort).contains(lowerQuery) || String(localTargetPort).contains(lowerQuery) {
                    return true
                }
            }
        }
        return false
    }

    @MainActor
    static func sections(from items: [TunnelItem], query: String = "") -> [TunnelGroupSection] {
        let filtered = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? items
            : items.filter { matches(item: $0, query: query) }
        guard !filtered.isEmpty else { return [] }

        var ungrouped: [TunnelItem] = []
        var groupOrder: [String] = []
        var grouped: [String: [TunnelItem]] = [:]

        for item in filtered {
            let group = item.config.normalizedGroup
            if group.isEmpty {
                ungrouped.append(item)
            } else {
                if grouped[group] == nil {
                    groupOrder.append(group)
                }
                grouped[group, default: []].append(item)
            }
        }

        var result: [TunnelGroupSection] = []
        if !ungrouped.isEmpty {
            result.append(TunnelGroupSection(name: "", items: ungrouped))
        }
        for name in groupOrder {
            if let groupItems = grouped[name], !groupItems.isEmpty {
                result.append(TunnelGroupSection(name: name, items: groupItems))
            }
        }
        return result
    }
}

@MainActor
@Observable
final class TunnelWorkspaceModel {
    static let collapsedGroupsDefaultsKey = "TunnelBarCollapsedGroups"

    let store: TunnelStore
    let configStore: ConfigStore
    let updateChecker: UpdateChecker

    var selectedTab: SettingsTab = .tunnels
    var selectedTunnelID: UUID?
    var isSettingsWindowVisible = false {
        didSet {
            if !isSettingsWindowVisible { cachedSSHConfigAliases = nil }
        }
    }
    private(set) var drafts: [UUID: TunnelDraft] = [:]
    private(set) var stagedNewDraft: TunnelDraft?
    private(set) var collapsedGroups: Set<String>

    @ObservationIgnored private let localizer: Localizer?
    @ObservationIgnored private let uiStateDefaults: UserDefaults?
    @ObservationIgnored private let sshAliasesProvider: () -> [String]
    @ObservationIgnored private var cachedSSHConfigAliases: [String]?
    @ObservationIgnored private var pendingNameSaveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingNameSaveIDs: Set<UUID> = []
    @ObservationIgnored private var passwordCache: [UUID: String] = [:]
    @ObservationIgnored private var freePortSuggestionCache: [FreePortSuggestionKey: Int?] = [:]

    private struct FreePortSuggestionKey: Hashable {
        let busyPort: Int
        let reservedPorts: Set<Int>
    }

    init(
        store: TunnelStore,
        configStore: ConfigStore,
        updateChecker: UpdateChecker? = nil,
        localizer: Localizer? = nil,
        uiStateDefaults: UserDefaults? = nil,
        sshAliasesProvider: @escaping () -> [String] = { [] }
    ) {
        self.store = store
        self.configStore = configStore
        self.updateChecker = updateChecker ?? UpdateChecker()
        self.localizer = localizer
        self.uiStateDefaults = uiStateDefaults
        self.sshAliasesProvider = sshAliasesProvider
        let savedCollapsed = uiStateDefaults?.stringArray(forKey: Self.collapsedGroupsDefaultsKey) ?? []
        self.collapsedGroups = Set(savedCollapsed)
        self.selectedTunnelID = store.items.first?.id
    }

    func loadSSHConfigAliases() -> [String] {
        if let cached = cachedSSHConfigAliases { return cached }
        let aliases = sshAliasesProvider()
        if isSettingsWindowVisible { cachedSSHConfigAliases = aliases }
        return aliases
    }

    var activeDraft: TunnelDraft? { selectedTunnelID.flatMap(draft(for:)) }
    var activeItem: TunnelItem? { selectedTunnelID.flatMap(store.item(for:)) }

    var existingGroupNames: [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for item in store.items {
            let normalized = item.config.normalizedGroup
            if !normalized.isEmpty, seen.insert(normalized).inserted {
                names.append(normalized)
            }
        }
        return names
    }

    func isGroupCollapsed(_ group: String) -> Bool {
        let normalized = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        return collapsedGroups.contains(normalized)
    }

    func toggleGroupCollapsed(_ group: String) {
        let normalized = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        setGroupCollapsed(!collapsedGroups.contains(normalized), for: normalized)
    }

    func setGroupCollapsed(_ collapsed: Bool, for group: String) {
        let normalized = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        if collapsed {
            collapsedGroups.insert(normalized)
        } else {
            collapsedGroups.remove(normalized)
        }
        uiStateDefaults?.set(collapsedGroups.sorted(), forKey: Self.collapsedGroupsDefaultsKey)
    }

    func suggestedFreePort(for busyPort: Int) -> Int? {
        let reserved = Set(configStore.config.tunnels.flatMap(\.locallyBoundPorts))
        let key = FreePortSuggestionKey(busyPort: busyPort, reservedPorts: reserved)
        if let cached = freePortSuggestionCache[key] {
            return cached
        }
        let suggested = PortInspector.nextAvailableLocalPort(startingAfter: busyPort, excluding: reserved)
        freePortSuggestionCache[key] = suggested
        return suggested
    }

    func invalidateFreePortSuggestions() {
        freePortSuggestionCache.removeAll()
    }

    @discardableResult
    func resolvePortConflict(for id: UUID, busyPort: Int, newLocalPort: Int) -> Bool {
        guard !configStore.isReadOnly,
              (1...65_535).contains(newLocalPort),
              let item = store.item(for: id)
        else { return false }

        var updated = item.config
        guard let ruleIndex = updated.rules.firstIndex(where: { $0.localBoundPort == busyPort }) else {
            return false
        }

        let existingPorts = Set(
            configStore.config.tunnels
                .filter { $0.id != id }
                .flatMap(\.locallyBoundPorts)
        ).union(
            updated.rules.enumerated().compactMap { index, rule in
                index == ruleIndex ? nil : rule.localBoundPort
            }
        )
        guard !existingPorts.contains(newLocalPort) else { return false }

        let targetRule = updated.rules[ruleIndex]
        switch targetRule.kind {
        case let .local(_, remoteBindAddress, remotePort):
            updated.rules[ruleIndex].kind = .local(
                localPort: newLocalPort,
                remoteBindAddress: remoteBindAddress,
                remotePort: remotePort
            )
        case .dynamic:
            updated.rules[ruleIndex].kind = .dynamic(localPort: newLocalPort)
        case .remote:
            return false
        }

        if var openDraft = drafts[id],
           let draftRuleIdx = openDraft.rules.firstIndex(where: { $0.id == targetRule.id })
        {
            openDraft.rules[draftRuleIdx].localPortText = String(newLocalPort)
            if openDraft.hasConnectionChanges(comparedTo: updated, persistedPassword: persistedPassword(for: id)) {
                drafts[id] = openDraft
            } else {
                drafts.removeValue(forKey: id)
            }
        }

        invalidateFreePortSuggestions()
        store.applyConnectionUpdateAndReconnect(updated)
        store.connect(id: id, resetRetryBudget: true)
        return true
    }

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

    func stageImportedTunnel(_ config: TunnelConfig) {
        guard !configStore.isReadOnly else { return }
        if let previousID = selectedTunnelID {
            flushPendingNameSave(for: previousID)
            commitIdleDraftIfValid(for: previousID)
        }
        selectedTab = .tunnels
        var imported = config
        imported.id = UUID()
        imported.enabled = false
        imported.rules = imported.rules.isEmpty
            ? [ForwardRule(kind: .local(localPort: 0, remoteBindAddress: "127.0.0.1", remotePort: 0))]
            : imported.rules.map { ForwardRule(id: UUID(), label: $0.label, kind: $0.kind) }
        stagedNewDraft = TunnelDraft(from: imported, storedPassword: "", isStagedNew: true)
        selectedTunnelID = imported.id
    }

    func applyImport(_ config: TunnelConfig, to targetID: UUID? = nil) {
        guard !configStore.isReadOnly else { return }
        let resolvedID = targetID ?? selectedTunnelID
        if let resolvedID, var staged = stagedNewDraft, staged.id == resolvedID {
            let trimmedCurrentName = staged.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedCurrentName.isEmpty && !config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                staged.name = config.name
            }
            if staged.group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !config.normalizedGroup.isEmpty {
                staged.group = config.group
            }
            staged.host = config.host
            staged.sshPortText = config.sshPort.map(String.init) ?? ""
            staged.user = config.user
            staged.authMethod = config.authMethod
            staged.sshKeyPath = config.sshKeyPath
            if !config.rules.isEmpty {
                staged.rules = config.rules.map { ForwardRuleDraft(from: ForwardRule(id: UUID(), label: $0.label, kind: $0.kind)) }
            }
            staged.hasAttemptedSave = false
            stagedNewDraft = staged
            selectedTab = .tunnels
            selectedTunnelID = staged.id
            return
        }
        if let resolvedID, let item = store.item(for: resolvedID) {
            if item.config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                updateName(for: resolvedID, name: config.name)
            }
            if item.config.normalizedGroup.isEmpty && !config.normalizedGroup.isEmpty {
                updateGroup(for: resolvedID, group: config.group)
            }
            updateConnectionField(for: resolvedID) { draft in
                draft.host = config.host
                draft.sshPortText = config.sshPort.map(String.init) ?? ""
                draft.user = config.user
                draft.authMethod = config.authMethod
                draft.sshKeyPath = config.sshKeyPath
                if !config.rules.isEmpty {
                    draft.rules = config.rules.map { ForwardRuleDraft(from: ForwardRule(id: UUID(), label: $0.label, kind: $0.kind)) }
                }
            }
            selectedTab = .tunnels
            selectedTunnelID = resolvedID
            return
        }
        stageImportedTunnel(config)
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

    func updateGroup(for id: UUID, group: String) {
        updateMetadata(for: id) { $0.group = group }
    }

    @discardableResult
    func moveTunnel(id draggedID: UUID, relativeTo targetID: UUID, edge: TunnelDropEdge) -> Bool {
        guard !configStore.isReadOnly else { return false }
        let moved = store.moveTunnel(id: draggedID, relativeTo: targetID, edge: edge)
        if moved, let updatedGroup = store.item(for: draggedID)?.config.group {
            syncDraftGroup(for: draggedID, group: updatedGroup)
            if !updatedGroup.isEmpty, isGroupCollapsed(updatedGroup) {
                setGroupCollapsed(false, for: updatedGroup)
            }
        }
        return moved
    }

    @discardableResult
    func moveTunnel(id draggedID: UUID, toGroup groupName: String) -> Bool {
        guard !configStore.isReadOnly else { return false }
        let normalized = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        let moved = store.moveTunnel(id: draggedID, toGroup: normalized)
        if moved, let updatedGroup = store.item(for: draggedID)?.config.group {
            syncDraftGroup(for: draggedID, group: updatedGroup)
        }
        if !normalized.isEmpty,
           isGroupCollapsed(normalized),
           store.item(for: draggedID)?.config.normalizedGroup == normalized
        {
            setGroupCollapsed(false, for: normalized)
        }
        return moved
    }

    @discardableResult
    func moveGroup(named sourceGroup: String, relativeTo targetGroup: String, edge: TunnelDropEdge) -> Bool {
        guard !configStore.isReadOnly else { return false }
        return store.moveGroup(named: sourceGroup, relativeTo: targetGroup, edge: edge)
    }

    private func syncDraftGroup(for id: UUID, group: String) {
        guard var openDraft = drafts[id] else { return }
        openDraft.group = group
        drafts[id] = openDraft
    }

    func updateMetadata(for id: UUID, _ mutate: (inout TunnelDraft) -> Void) {
        mutateDraft(for: id, mutate: mutate) { item, current in
            pendingNameSaveTasks.removeValue(forKey: id)?.cancel()
            pendingNameSaveIDs.remove(id)
            var updated = item.config
            updated.name = current.name
            updated.group = current.group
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
        var reservedPorts = Set(store.items.flatMap(\.config.locallyBoundPorts))
        copy.rules = source.rules.map { rule in
            switch rule.kind {
            case let .local(localPort, remoteBindAddress, remotePort):
                let freshPort = nextAvailableLocalPort(startingAt: localPort + 1, excluding: reservedPorts)
                reservedPorts.insert(freshPort)
                return ForwardRule(
                    id: UUID(),
                    label: rule.label,
                    kind: .local(localPort: freshPort, remoteBindAddress: remoteBindAddress, remotePort: remotePort)
                )
            case let .dynamic(localPort):
                let freshPort = nextAvailableLocalPort(startingAt: localPort + 1, excluding: reservedPorts)
                reservedPorts.insert(freshPort)
                return ForwardRule(id: UUID(), label: rule.label, kind: .dynamic(localPort: freshPort))
            case .remote:
                return ForwardRule(id: UUID(), label: rule.label, kind: rule.kind)
            }
        }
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

    func syncExternalAdd(id: UUID) {
        invalidateFreePortSuggestions()
        ensureValidSelection()
    }

    func syncExternalUpdate(config: TunnelConfig) {
        pendingNameSaveTasks.removeValue(forKey: config.id)?.cancel()
        pendingNameSaveIDs.remove(config.id)
        drafts.removeValue(forKey: config.id)
        passwordCache.removeValue(forKey: config.id)
        invalidateFreePortSuggestions()
        ensureValidSelection()
    }

    func syncExternalDelete(id: UUID) {
        pendingNameSaveTasks.removeValue(forKey: id)?.cancel()
        pendingNameSaveIDs.remove(id)
        drafts.removeValue(forKey: id)
        passwordCache.removeValue(forKey: id)
        invalidateFreePortSuggestions()
        ensureValidSelection()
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

    private func nextAvailableLocalPort(startingAt preferred: Int = 8080, excluding extraReserved: Set<Int> = []) -> Int {
        let used = Set(store.items.flatMap(\.config.locallyBoundPorts)).union(extraReserved)
        let start = (1_024...65_535).contains(preferred) ? preferred : 1_024
        for candidate in start...65_535 where !used.contains(candidate) {
            return candidate
        }
        if start > 1_024 {
            for candidate in 1_024..<start where !used.contains(candidate) {
                return candidate
            }
        }
        return 8080
    }
}
