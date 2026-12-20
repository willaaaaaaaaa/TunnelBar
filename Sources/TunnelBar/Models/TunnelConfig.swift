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
        probeConnectionQuality: Bool = false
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
            probeConnectionQuality: try c.decodeOrDefault(.probeConnectionQuality, default: false)
        )
    }

    private static func clamp<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func clampDouble(_ value: Double, default fallback: Double, to range: ClosedRange<Double>) -> Double {
        clamp(value.isFinite ? value : fallback, to: range)
    }
}

struct TunnelConfig: Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String = ""
    var host: String = ""
    var sshPort: Int? = nil
    var user: String = ""
    var authMethod: SSHAuthMethod = .key
    var sshKeyPath: String = ""
    var remotePort: Int = 8080
    var localPort: Int = 8080
    var remoteBindAddress: String = "127.0.0.1"
    var enabled: Bool = false
    var autoReconnect: Bool? = nil
    var probeConnectionQuality: Bool? = nil

    var bracketedRemoteBindAddress: String {
        let trimmed = remoteBindAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = trimmed.isEmpty ? "127.0.0.1" : trimmed
        return (address.contains(":") && !(address.hasPrefix("[") && address.hasSuffix("]")))
            ? "[\(address)]"
            : address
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
        (1...65_535).contains(localPort) ? URL(string: "http://127.0.0.1:\(localPort)") : nil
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
            || remotePort != other.remotePort
            || localPort != other.localPort
            || remoteBindAddress != other.remoteBindAddress
    }
}

extension TunnelConfig: Codable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeOrDefault(.id, default: UUID())
        self.name = try c.decodeOrDefault(.name, default: "")
        self.host = try c.decodeOrDefault(.host, default: "")
        self.sshPort = try c.decodeIfPresent(Int.self, forKey: .sshPort)
        self.user = try c.decodeOrDefault(.user, default: "")
        self.authMethod = SSHAuthMethod.lenient(try c.decodeIfPresent(String.self, forKey: .authMethod))
        self.sshKeyPath = try c.decodeOrDefault(.sshKeyPath, default: "")
        self.remotePort = try c.decodeOrDefault(.remotePort, default: 8080)
        self.localPort = try c.decodeOrDefault(.localPort, default: 8080)
        self.remoteBindAddress = try c.decodeOrDefault(.remoteBindAddress, default: "127.0.0.1")
        self.enabled = try c.decodeOrDefault(.enabled, default: false)
        self.autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect)
        self.probeConnectionQuality = try c.decodeIfPresent(Bool.self, forKey: .probeConnectionQuality)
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
    static let currentSchemaVersion = 2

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
