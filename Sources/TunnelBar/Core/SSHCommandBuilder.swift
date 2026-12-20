import Foundation

enum SSHCommandBuilder: Sendable {
    static let sshExecutablePath = "/usr/bin/ssh"

    private static let safeShellCharset = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:/@="
    )

    static func validateTargetSyntax(host: String, user: String, remoteBindAddress: String) -> InvalidConfigReason? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty, hasInvalidTargetSyntax(raw: host, trimmed: trimmedHost, forbidAtSign: true) {
            return .invalidCharactersInTarget
        }
        let trimmedUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUser.isEmpty, hasInvalidTargetSyntax(raw: user, trimmed: trimmedUser, forbidAtSign: true) {
            return .invalidCharactersInTarget
        }
        let trimmedBind = remoteBindAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBind.isEmpty, containsWhitespaceOrControl(trimmedBind) || trimmedBind.hasPrefix("-") {
            return .invalidCharactersInTarget
        }
        return nil
    }

    static func validate(
        _ tunnel: TunnelConfig,
        siblings: [TunnelConfig] = [],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        hasStoredPassword: (UUID) -> Bool = { _ in true }
    ) -> InvalidConfigReason? {
        if tunnel.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .emptyHost
        }
        if let syntaxError = validateTargetSyntax(
            host: tunnel.host,
            user: tunnel.user,
            remoteBindAddress: tunnel.remoteBindAddress
        ) {
            return syntaxError
        }
        for port in [tunnel.localPort, tunnel.remotePort, tunnel.sshPort].compactMap({ $0 }) {
            if !(1...65_535).contains(port) { return .invalidPort(port) }
        }
        if let duplicate = siblings.first(where: { $0.id != tunnel.id && $0.localPort == tunnel.localPort }) {
            return .duplicateLocalPort(port: tunnel.localPort, otherTunnelName: duplicate.name)
        }
        switch tunnel.authMethod {
        case .key:
            let expandedKey = tunnel.expandedSSHKeyPath
            if !expandedKey.isEmpty, !fileExists(expandedKey) {
                return .missingIdentityFile(tunnel.sshKeyPath)
            }
        case .password:
            if !hasStoredPassword(tunnel.id) { return .emptyPassword }
        }
        return nil
    }

    static func buildArguments(
        for tunnel: TunnelConfig,
        global: GlobalConfig,
        includeOwnershipMarker: Bool = true
    ) -> [String] {
        var args = [
            "-n", "-N",
            "-L", "127.0.0.1:\(tunnel.localPort):\(tunnel.bracketedRemoteBindAddress):\(tunnel.remotePort)",
            "-o", "ClearAllForwardings=no",
            "-o", "PermitLocalCommand=no",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no",
            "-o", "RemoteCommand=none",
            "-o", "RequestTTY=no",
        ]
        switch tunnel.authMethod {
        case .key:
            args += ["-o", "BatchMode=yes"]
        case .password:
            args += [
                "-o", "BatchMode=no",
                "-o", "PreferredAuthentications=keyboard-interactive,password",
                "-o", "PubkeyAuthentication=no",
                "-o", "NumberOfPasswordPrompts=1",
            ]
        }
        args += [
            "-o", "ConnectTimeout=15",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=\(global.serverAliveInterval)",
            "-o", "ServerAliveCountMax=\(global.serverAliveCountMax)",
            "-o", "StrictHostKeyChecking=accept-new",
        ]
        if includeOwnershipMarker {
            args += ["-o", "SetEnv=TUNNELBAR_TUNNEL_ID=\(tunnel.id.uuidString)"]
        }
        if let sshPort = tunnel.sshPort {
            args += ["-p", "\(sshPort)"]
        }
        if tunnel.authMethod == .key {
            let expandedKey = tunnel.expandedSSHKeyPath
            if !expandedKey.isEmpty { args += ["-i", expandedKey, "-o", "IdentitiesOnly=yes"] }
        }
        let host = tunnel.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = tunnel.user.trimmingCharacters(in: .whitespacesAndNewlines)
        args += ["--", user.isEmpty ? host : "\(user)@\(host)"]
        return args
    }

    static func displayCommand(for tunnel: TunnelConfig, global: GlobalConfig) -> String {
        var args = buildArguments(for: tunnel, global: global, includeOwnershipMarker: false)
        if tunnel.authMethod == .password,
           let idx = args.indices.dropLast().first(where: { args[$0] == "-o" && args[$0 + 1] == "BatchMode=no" })
        {
            args.removeSubrange(idx...(idx + 1))
        }
        return ([sshExecutablePath] + args).map(shellQuote).joined(separator: " ")
    }

    private static func hasInvalidTargetSyntax(raw: String, trimmed: String, forbidAtSign: Bool) -> Bool {
        raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
            || trimmed.hasPrefix("-")
            || containsWhitespaceOrControl(trimmed)
            || (forbidAtSign && trimmed.contains("@"))
    }

    private static func containsWhitespaceOrControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0.properties.isWhitespace }
    }

    private static func shellQuote(_ arg: String) -> String {
        if !arg.isEmpty, arg.unicodeScalars.allSatisfy(safeShellCharset.contains) { return arg }
        return "'\(arg.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
