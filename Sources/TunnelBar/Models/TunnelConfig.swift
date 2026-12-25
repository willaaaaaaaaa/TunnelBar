import Foundation

private extension KeyedDecodingContainer {
    func decodeOrDefault<T: Decodable>(_ key: Key, default fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}

enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case system = "system"

    static func lenient(_ raw: String?) -> AppLanguage {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "zh-hans", "zh-cn", "zh_cn", "zh": .simplifiedChinese
        case "system": .system
        default: .english
        }
    }
}

enum SSHAuthMethod: String, Codable, CaseIterable, Equatable, Sendable {
    case key = "key"
    case password = "password"

    static func lenient(_ raw: String?) -> SSHAuthMethod {
        raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "password" ? .password : .key
    }
}

struct GlobalShortcut: Codable, Equatable, Hashable, Sendable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
}

struct GlobalConfig: Codable, Equatable, Sendable {
    var appLanguage: AppLanguage
    var showMenuBarCount: Bool
    var launchAtLogin: Bool
    var autoReconnect: Bool
    var reconnectMaxAttempts: Int
    var reconnectBaseDelaySeconds: Double
    var reconnectMaxDelaySeconds: Double
    var healthCheckIntervalSeconds: Double
    var serverAliveInterval: Int
    var serverAliveCountMax: Int
    var autoCheckForUpdates: Bool
    var probeConnectionQuality: Bool
    var notifyOnTunnelEvents: Bool
    var globalShortcut: GlobalShortcut?

    init(
        appLanguage: AppLanguage = .english,
        showMenuBarCount: Bool = true,
        launchAtLogin: Bool = false,
        autoReconnect: Bool = true,
        reconnectMaxAttempts: Int = 10,
        reconnectBaseDelaySeconds: Double = 2.0,
        reconnectMaxDelaySeconds: Double = 30.0,
        healthCheckIntervalSeconds: Double = 10.0,
        serverAliveInterval: Int = 30,
        serverAliveCountMax: Int = 3,
        autoCheckForUpdates: Bool = false,
        probeConnectionQuality: Bool = false,
        notifyOnTunnelEvents: Bool = false,
        globalShortcut: GlobalShortcut? = nil
    ) {
        self.appLanguage = appLanguage
        self.showMenuBarCount = showMenuBarCount
        self.launchAtLogin = launchAtLogin
        self.autoReconnect = autoReconnect
        self.reconnectMaxAttempts = Self.clamp(reconnectMaxAttempts, to: 1...50)
        let baseDelay = Self.clampDouble(reconnectBaseDelaySeconds, default: 2.0, to: 0.5...60.0)
        self.reconnectBaseDelaySeconds = baseDelay
        self.reconnectMaxDelaySeconds = Self.clampDouble(reconnectMaxDelaySeconds, default: 30.0, to: max(baseDelay, 1.0)...300.0)
        self.healthCheckIntervalSeconds = Self.clampDouble(healthCheckIntervalSeconds, default: 10.0, to: 5.0...300.0)
        self.serverAliveInterval = Self.clamp(serverAliveInterval, to: 5...300)
        self.serverAliveCountMax = Self.clamp(serverAliveCountMax, to: 1...10)
        self.autoCheckForUpdates = autoCheckForUpdates
        self.probeConnectionQuality = probeConnectionQuality
        self.notifyOnTunnelEvents = notifyOnTunnelEvents
        self.globalShortcut = globalShortcut
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            appLanguage: AppLanguage.lenient(try c.decodeIfPresent(String.self, forKey: .appLanguage)),
            showMenuBarCount: try c.decodeOrDefault(.showMenuBarCount, default: true),
            launchAtLogin: try c.decodeOrDefault(.launchAtLogin, default: false),
            autoReconnect: try c.decodeOrDefault(.autoReconnect, default: true),
            reconnectMaxAttempts: try c.decodeOrDefault(.reconnectMaxAttempts, default: 10),
            reconnectBaseDelaySeconds: try c.decodeOrDefault(.reconnectBaseDelaySeconds, default: 2.0),
            reconnectMaxDelaySeconds: try c.decodeOrDefault(.reconnectMaxDelaySeconds, default: 30.0),
            healthCheckIntervalSeconds: try c.decodeOrDefault(.healthCheckIntervalSeconds, default: 10.0),
            serverAliveInterval: try c.decodeOrDefault(.serverAliveInterval, default: 30),
            serverAliveCountMax: try c.decodeOrDefault(.serverAliveCountMax, default: 3),
            autoCheckForUpdates: try c.decodeOrDefault(.autoCheckForUpdates, default: false),
            probeConnectionQuality: try c.decodeOrDefault(.probeConnectionQuality, default: false),
            notifyOnTunnelEvents: try c.decodeOrDefault(.notifyOnTunnelEvents, default: false),
            globalShortcut: try c.decodeIfPresent(GlobalShortcut.self, forKey: .globalShortcut)
        )
    }

    private static func clamp<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func clampDouble(_ value: Double, default fallback: Double, to range: ClosedRange<Double>) -> Double {
        clamp(value.isFinite ? value : fallback, to: range)
    }
}

enum ForwardKind: Equatable, Hashable, Sendable {
    case local(localPort: Int, remoteBindAddress: String, remotePort: Int)
    case dynamic(localPort: Int)
    case remote(remoteBindAddress: String, remotePort: Int, localTargetHost: String, localTargetPort: Int)
}

struct ForwardRule: Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var label: String
    var kind: ForwardKind

    init(id: UUID = UUID(), label: String = "", kind: ForwardKind) {
        self.id = id
        self.label = label
        self.kind = kind
    }

    var localBoundPort: Int? {
        switch kind {
        case let .local(localPort, _, _): localPort
        case let .dynamic(localPort): localPort
        case .remote: nil
        }
    }

    var primaryRemotePort: Int? {
        switch kind {
        case let .local(_, _, remotePort): remotePort
        case .dynamic: nil
        case let .remote(_, remotePort, _, _): remotePort
        }
    }

    var bracketedRemoteBindAddress: String {
        switch kind {
        case let .local(_, remoteBindAddress, _), let .remote(remoteBindAddress, _, _, _):
            let trimmed = remoteBindAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = trimmed.isEmpty ? "127.0.0.1" : trimmed
            return (address.contains(":") && !(address.hasPrefix("[") && address.hasSuffix("]")))
                ? "[\(address)]"
                : address
        case .dynamic:
            return "127.0.0.1"
        }
    }

    var localEndpointURL: URL? {
        switch kind {
        case let .local(localPort, _, _):
            (1...65_535).contains(localPort) ? URL(string: "http://127.0.0.1:\(localPort)") : nil
        case let .dynamic(localPort):
            (1...65_535).contains(localPort) ? URL(string: "socks5h://127.0.0.1:\(localPort)") : nil
        case .remote:
            nil
        }
    }

    var isDynamic: Bool {
        if case .dynamic = kind { return true }
        return false
    }

    var isLocal: Bool {
        if case .local = kind { return true }
        return false
    }
}

extension ForwardRule: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, label, type
        case localPort, remoteBindAddress, remotePort
        case localTargetHost, localTargetPort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeOrDefault(.id, default: UUID())
        self.label = try c.decodeOrDefault(.label, default: "")
        let rawType = try c.decode(String.self, forKey: .type)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch rawType {
        case "local":
            let localPort = try c.decode(Int.self, forKey: .localPort)
            let remoteBindAddress = try c.decodeOrDefault(.remoteBindAddress, default: "127.0.0.1")
            let remotePort = try c.decode(Int.self, forKey: .remotePort)
            self.kind = .local(localPort: localPort, remoteBindAddress: remoteBindAddress, remotePort: remotePort)
        case "dynamic":
            let localPort = try c.decode(Int.self, forKey: .localPort)
            self.kind = .dynamic(localPort: localPort)
        case "remote":
            let remoteBindAddress = try c.decodeOrDefault(.remoteBindAddress, default: "127.0.0.1")
            let remotePort = try c.decode(Int.self, forKey: .remotePort)
            let localTargetHost = try c.decodeOrDefault(.localTargetHost, default: "127.0.0.1")
            let localTargetPort = try c.decode(Int.self, forKey: .localTargetPort)
            self.kind = .remote(
                remoteBindAddress: remoteBindAddress,
                remotePort: remotePort,
                localTargetHost: localTargetHost,
                localTargetPort: localTargetPort
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: c,
                debugDescription: "Unsupported forward rule type: \(rawType)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        switch kind {
        case let .local(localPort, remoteBindAddress, remotePort):
            try c.encode("local", forKey: .type)
            try c.encode(localPort, forKey: .localPort)
            try c.encode(remoteBindAddress, forKey: .remoteBindAddress)
            try c.encode(remotePort, forKey: .remotePort)
        case let .dynamic(localPort):
            try c.encode("dynamic", forKey: .type)
            try c.encode(localPort, forKey: .localPort)
        case let .remote(remoteBindAddress, remotePort, localTargetHost, localTargetPort):
            try c.encode("remote", forKey: .type)
            try c.encode(remoteBindAddress, forKey: .remoteBindAddress)
            try c.encode(remotePort, forKey: .remotePort)
            try c.encode(localTargetHost, forKey: .localTargetHost)
            try c.encode(localTargetPort, forKey: .localTargetPort)
        }
    }
}

struct TunnelConfig: Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var group: String
    var host: String
    var sshPort: Int?
    var user: String
    var authMethod: SSHAuthMethod
    var sshKeyPath: String
    var rules: [ForwardRule]
    var enabled: Bool
    var autoReconnect: Bool?
    var probeConnectionQuality: Bool?

    init(
        id: UUID = UUID(),
        name: String = "",
        group: String = "",
        host: String = "",
        sshPort: Int? = nil,
        user: String = "",
        authMethod: SSHAuthMethod = .key,
        sshKeyPath: String = "",
        remotePort: Int = 8080,
        localPort: Int = 8080,
        remoteBindAddress: String = "127.0.0.1",
        enabled: Bool = false,
        autoReconnect: Bool? = nil,
        probeConnectionQuality: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.host = host
        self.sshPort = sshPort
        self.user = user
        self.authMethod = authMethod
        self.sshKeyPath = sshKeyPath
        self.rules = [
            ForwardRule(kind: .local(localPort: localPort, remoteBindAddress: remoteBindAddress, remotePort: remotePort))
        ]
        self.enabled = enabled
        self.autoReconnect = autoReconnect
        self.probeConnectionQuality = probeConnectionQuality
    }

    init(
        id: UUID = UUID(),
        name: String = "",
        group: String = "",
        host: String = "",
        sshPort: Int? = nil,
        user: String = "",
        authMethod: SSHAuthMethod = .key,
        sshKeyPath: String = "",
        rules: [ForwardRule],
        enabled: Bool = false,
        autoReconnect: Bool? = nil,
        probeConnectionQuality: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.host = host
        self.sshPort = sshPort
        self.user = user
        self.authMethod = authMethod
        self.sshKeyPath = sshKeyPath
        self.rules = rules
        self.enabled = enabled
        self.autoReconnect = autoReconnect
        self.probeConnectionQuality = probeConnectionQuality
    }

    var normalizedGroup: String {
        group.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var locallyBoundPorts: [Int] {
        rules.compactMap(\.localBoundPort)
    }

    var isDynamicOnly: Bool {
        !rules.isEmpty && rules.allSatisfy(\.isDynamic)
    }

    var localPort: Int {
        get { rules.first?.localBoundPort ?? 0 }
        set {
            guard !rules.isEmpty else {
                rules = [ForwardRule(kind: .local(localPort: newValue, remoteBindAddress: "127.0.0.1", remotePort: 8080))]
                return
            }
            switch rules[0].kind {
            case let .local(_, remoteBindAddress, remotePort):
                rules[0].kind = .local(localPort: newValue, remoteBindAddress: remoteBindAddress, remotePort: remotePort)
            case .dynamic:
                rules[0].kind = .dynamic(localPort: newValue)
            case .remote:
                break
            }
        }
    }

    var remotePort: Int {
        get { rules.first(where: { $0.primaryRemotePort != nil })?.primaryRemotePort ?? 0 }
        set {
            guard let index = rules.firstIndex(where: \.isLocal) else {
                if rules.isEmpty {
                    rules = [ForwardRule(kind: .local(localPort: 8080, remoteBindAddress: "127.0.0.1", remotePort: newValue))]
                }
                return
            }
            if case let .local(localPort, remoteBindAddress, _) = rules[index].kind {
                rules[index].kind = .local(localPort: localPort, remoteBindAddress: remoteBindAddress, remotePort: newValue)
            }
        }
    }

    var remoteBindAddress: String {
        get {
            guard let localRule = rules.first(where: \.isLocal),
                  case let .local(_, remoteBindAddress, _) = localRule.kind
            else { return "127.0.0.1" }
            return remoteBindAddress
        }
        set {
            guard let index = rules.firstIndex(where: \.isLocal) else {
                if rules.isEmpty {
                    rules = [ForwardRule(kind: .local(localPort: 8080, remoteBindAddress: newValue, remotePort: 8080))]
                }
                return
            }
            if case let .local(localPort, _, remotePort) = rules[index].kind {
                rules[index].kind = .local(localPort: localPort, remoteBindAddress: newValue, remotePort: remotePort)
            }
        }
    }

    var bracketedRemoteBindAddress: String {
        rules.first(where: \.isLocal)?.bracketedRemoteBindAddress ?? "127.0.0.1"
    }

    var expandedSSHKeyPath: String {
        let trimmed = sshKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed == "~" { return FileManager.default.homeDirectoryForCurrentUser.path }
        if trimmed.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(String(trimmed.dropFirst(2))).path
        }
        return trimmed
    }

    var localEndpointURL: URL? {
        rules.first?.localEndpointURL
    }

    func isQualityProbeEnabled(global: GlobalConfig) -> Bool {
        probeConnectionQuality ?? global.probeConnectionQuality
    }

    func connectionIdentityChanged(comparedTo other: TunnelConfig) -> Bool {
        host != other.host
            || sshPort != other.sshPort
            || user != other.user
            || authMethod != other.authMethod
            || sshKeyPath != other.sshKeyPath
            || rules.map(\.kind) != other.rules.map(\.kind)
    }
}

extension TunnelConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, group, host, sshPort, user, authMethod, sshKeyPath, rules
        case enabled, autoReconnect, probeConnectionQuality
        case localPort, remoteBindAddress, remotePort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeOrDefault(.id, default: UUID())
        self.name = try c.decodeOrDefault(.name, default: "")
        self.group = try c.decodeOrDefault(.group, default: "")
        self.host = try c.decodeOrDefault(.host, default: "")
        self.sshPort = try c.decodeIfPresent(Int.self, forKey: .sshPort)
        self.user = try c.decodeOrDefault(.user, default: "")
        self.authMethod = SSHAuthMethod.lenient(try c.decodeIfPresent(String.self, forKey: .authMethod))
        self.sshKeyPath = try c.decodeOrDefault(.sshKeyPath, default: "")
        if let decodedRules = try c.decodeIfPresent([ForwardRule].self, forKey: .rules) {
            self.rules = decodedRules
        } else {
            let localPort = try c.decodeOrDefault(.localPort, default: 8080)
            let remoteBindAddress = try c.decodeOrDefault(.remoteBindAddress, default: "127.0.0.1")
            let remotePort = try c.decodeOrDefault(.remotePort, default: 8080)
            self.rules = [
                ForwardRule(kind: .local(localPort: localPort, remoteBindAddress: remoteBindAddress, remotePort: remotePort))
            ]
        }
        self.enabled = try c.decodeOrDefault(.enabled, default: false)
        self.autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect)
        self.probeConnectionQuality = try c.decodeIfPresent(Bool.self, forKey: .probeConnectionQuality)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(group, forKey: .group)
        try c.encode(host, forKey: .host)
        try c.encodeIfPresent(sshPort, forKey: .sshPort)
        try c.encode(user, forKey: .user)
        try c.encode(authMethod, forKey: .authMethod)
        try c.encode(sshKeyPath, forKey: .sshKeyPath)
        try c.encode(rules, forKey: .rules)
        try c.encode(enabled, forKey: .enabled)
        try c.encodeIfPresent(autoReconnect, forKey: .autoReconnect)
        try c.encodeIfPresent(probeConnectionQuality, forKey: .probeConnectionQuality)
    }
}

struct LossyTunnelDecodingResult: Equatable, Sendable {
    let tunnels: [TunnelConfig]
    let droppedCount: Int
    let errors: [String]
}

struct V1MigrationSnapshot: Equatable, Sendable {
    let tunnels: [TunnelConfig]
    let rawServerAliveInterval: Int
    let rawServerAliveCountMax: Int
}

private struct LossyDecodableElement<Element: Decodable>: Decodable {
    let value: Element?
    let errorDescription: String?

    init(from decoder: Decoder) {
        do {
            value = try Element(from: decoder)
            errorDescription = nil
        } catch {
            value = nil
            errorDescription = error.localizedDescription
        }
    }
}

private struct RawConfigEnvelope: Decodable {
    struct RawKeepAlive: Decodable {
        let serverAliveInterval: Int?
        let serverAliveCountMax: Int?
    }

    let version: Int?
    let global: RawKeepAlive?
}

private struct LossyAppConfigEnvelope: Decodable {
    let version: Int?
    let tunnels: [LossyDecodableElement<TunnelConfig>]?
    let global: GlobalConfig?
}

struct AppConfig: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 3

    var version: Int = AppConfig.currentSchemaVersion
    var tunnels: [TunnelConfig] = []
    var global: GlobalConfig = GlobalConfig()

    static func probeSchemaVersion(from data: Data) throws -> Int {
        try JSONDecoder().decode(RawConfigEnvelope.self, from: data).version ?? 1
    }

    static func extractRawV1KeepAlive(from data: Data) -> (interval: Int, countMax: Int) {
        let raw = try? JSONDecoder().decode(RawConfigEnvelope.self, from: data)
        return (raw?.global?.serverAliveInterval ?? 30, raw?.global?.serverAliveCountMax ?? 3)
    }

    static func decodeLossy(from data: Data) throws -> (config: AppConfig, lossy: LossyTunnelDecodingResult) {
        let envelope = try JSONDecoder().decode(LossyAppConfigEnvelope.self, from: data)
        var validTunnels: [TunnelConfig] = []
        var errors: [String] = []
        for element in envelope.tunnels ?? [] {
            if let tunnel = element.value { validTunnels.append(tunnel) }
            else { errors.append(element.errorDescription ?? "Invalid tunnel entry") }
        }
        let config = AppConfig(version: envelope.version ?? 1, tunnels: validTunnels, global: envelope.global ?? GlobalConfig())
        return (config, LossyTunnelDecodingResult(tunnels: validTunnels, droppedCount: errors.count, errors: errors))
    }
}
