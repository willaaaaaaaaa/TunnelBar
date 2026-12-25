import Darwin
import Foundation

enum SSHImportError: Error, Equatable, Sendable {
    case emptyInput
    case unterminatedQuote
    case remoteForwardUnsupported
    case missingHost
    case missingForwards
    case invalidForwardSpec(String)
    case invalidPort(String)
    case invalidTargetSyntax
    case missingOptionArgument(String)
}

struct ParsedSSHImport: Equatable, Sendable {
    let host: String
    let user: String
    let sshPort: Int?
    let sshKeyPath: String
    let rules: [ForwardRule]

    func toTunnelConfig(name: String = "", group: String = "") -> TunnelConfig {
        TunnelConfig(
            name: name,
            group: group,
            host: host,
            sshPort: sshPort,
            user: user,
            authMethod: .key,
            sshKeyPath: sshKeyPath,
            rules: rules
        )
    }
}

struct ResolvedSSHHostPreview: Equatable, Sendable {
    let alias: String
    let resolvedHostName: String
    let user: String
    let port: Int?
    let proxyJump: String?
    let identityFiles: [String]
    let explicitIdentityFile: String?
    let importedRules: [ForwardRule]
    let hasConfigForwardCollisionRisk: Bool
    let configForwardPorts: [Int]

    var canDetachToResolvedHost: Bool {
        proxyJump == nil
            && !resolvedHostName.isEmpty
            && resolvedHostName != alias
            && SSHCommandBuilder.validateTargetSyntax(host: resolvedHostName, user: user, remoteBindAddress: "") == nil
    }

    func toTunnelConfig(useAlias: Bool, name: String? = nil, group: String = "") -> TunnelConfig {
        let finalRules = importedRules.isEmpty
            ? [ForwardRule(kind: .local(localPort: 0, remoteBindAddress: "127.0.0.1", remotePort: 0))]
            : importedRules
        let resolvedName = name ?? alias
        if useAlias {
            return TunnelConfig(
                name: resolvedName,
                group: group,
                host: alias,
                sshPort: nil,
                user: "",
                authMethod: .key,
                sshKeyPath: "",
                rules: finalRules
            )
        }
        return TunnelConfig(
            name: resolvedName,
            group: group,
            host: resolvedHostName.isEmpty ? alias : resolvedHostName,
            sshPort: port == 22 ? nil : port,
            user: user,
            authMethod: .key,
            sshKeyPath: explicitIdentityFile ?? "",
            rules: finalRules
        )
    }
}

enum SSHConfigImporter: Sendable {
    typealias SSHGOutputRunner = @Sendable (_ arguments: [String]) async -> String?

    private static let maxIncludeDepth = 4
    private static let maxVisitedFiles = 64
    private static let maxConfigFileBytes = 1_048_576

    // OpenSSH ssh(1) short option sets: boolean flags vs flags requiring an argument.
    private static let sshBooleanFlags: Set<Character> = [
        "1", "2", "4", "6", "A", "a", "C", "f", "G", "g", "K", "k", "M", "N", "n", "q", "s", "T", "t", "V", "v", "X", "x", "Y", "y",
    ]
    private static let sshIgnoredArgFlags: Set<Character> = [
        "B", "b", "c", "E", "e", "F", "I", "J", "m", "O", "P", "Q", "S", "W", "w",
    ]
    private static let defaultOpenSSHIdentityPaths: Set<String> = [
        "~/.ssh/id_rsa",
        "~/.ssh/id_dsa",
        "~/.ssh/id_ecdsa",
        "~/.ssh/id_ecdsa_sk",
        "~/.ssh/id_ed25519",
        "~/.ssh/id_ed25519_sk",
        "~/.ssh/id_xmss",
        "~/.ssh/id_mldsa44_ed25519",
    ]

    static func defaultSSHConfigURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory.appendingPathComponent(".ssh/config", isDirectory: false)
    }

    // MARK: - Command Paste Parser

    static func parseCommand(
        _ raw: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Result<ParsedSSHImport, SSHImportError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyInput) }

        let tokens: [String]
        switch tokenizeShellCommand(trimmed) {
        case let .success(parsedTokens):
            tokens = parsedTokens
        case let .failure(error):
            return .failure(error)
        }
        guard !tokens.isEmpty else { return .failure(.emptyInput) }

        var index = 0
        if tokens[index] == "$", tokens.count >= 2, isSSHOrAutoSSHCommand(tokens[1]) {
            index += 1
        }

        var isAutoSSH = false
        if index < tokens.count {
            let basename = URL(fileURLWithPath: tokens[index]).lastPathComponent
            if basename == "autossh" {
                isAutoSSH = true
                index += 1
            } else if basename == "ssh" {
                index += 1
            }
        }

        var host = ""
        var userFromDestination = ""
        var userFromFlag = ""
        var userFromOption = ""
        var sshPort: Int?
        var sshKeyPath = ""
        var rules: [ForwardRule] = []
        var stopOptions = false
        var hasDestination = false

        while index < tokens.count {
            let token = tokens[index]

            if !stopOptions && token == "--" {
                stopOptions = true
                index += 1
                continue
            }

            if !stopOptions && token.hasPrefix("-") && token.count > 1 {
                if token.hasPrefix("--") {
                    return .failure(.invalidTargetSyntax)
                }

                let chars = Array(token.dropFirst())
                var charIndex = 0
                var consumedNextToken = false

                while charIndex < chars.count {
                    let flag = chars[charIndex]
                    let remainder = charIndex + 1 < chars.count ? String(chars[(charIndex + 1)...]) : nil

                    func nextOptionValue() -> Result<String, SSHImportError> {
                        if let remainder {
                            charIndex = chars.count
                            return .success(remainder)
                        }
                        guard index + 1 < tokens.count else {
                            return .failure(.missingOptionArgument("-\(flag)"))
                        }
                        consumedNextToken = true
                        charIndex = chars.count
                        return .success(tokens[index + 1])
                    }

                    if isAutoSSH && flag == "M" {
                        switch nextOptionValue() {
                        case .success:
                            isAutoSSH = false
                            continue
                        case let .failure(error):
                            return .failure(error)
                        }
                    }

                    switch flag {
                    case "R":
                        return .failure(.remoteForwardUnsupported)
                    case "L":
                        switch nextOptionValue() {
                        case let .success(spec):
                            switch parseLocalForwardFlag(spec) {
                            case let .success(rule): rules.append(rule)
                            case let .failure(error): return .failure(error)
                            }
                        case let .failure(error):
                            return .failure(error)
                        }
                    case "D":
                        switch nextOptionValue() {
                        case let .success(spec):
                            switch parseDynamicForwardFlag(spec) {
                            case let .success(rule): rules.append(rule)
                            case let .failure(error): return .failure(error)
                            }
                        case let .failure(error):
                            return .failure(error)
                        }
                    case "p":
                        switch nextOptionValue() {
                        case let .success(rawPort):
                            guard let parsed = parseValidPort(rawPort) else { return .failure(.invalidPort(rawPort)) }
                            sshPort = parsed
                        case let .failure(error):
                            return .failure(error)
                        }
                    case "i":
                        switch nextOptionValue() {
                        case let .success(rawPath):
                            if sshKeyPath.isEmpty {
                                sshKeyPath = abbreviateHomePath(rawPath, homeDirectory: homeDirectory)
                            }
                        case let .failure(error):
                            return .failure(error)
                        }
                    case "l":
                        switch nextOptionValue() {
                        case let .success(rawUser):
                            userFromFlag = rawUser
                        case let .failure(error):
                            return .failure(error)
                        }
                    case "o":
                        switch nextOptionValue() {
                        case let .success(optionSpec):
                            if let error = applyDashOOption(
                                optionSpec,
                                homeDirectory: homeDirectory,
                                sshPort: &sshPort,
                                userFromOption: &userFromOption,
                                sshKeyPath: &sshKeyPath,
                                rules: &rules
                            ) {
                                return .failure(error)
                            }
                        case let .failure(error):
                            return .failure(error)
                        }
                    default:
                        if sshIgnoredArgFlags.contains(flag) {
                            switch nextOptionValue() {
                            case .success:
                                continue
                            case let .failure(error):
                                return .failure(error)
                            }
                        } else if sshBooleanFlags.contains(flag) {
                            charIndex += 1
                        } else {
                            return .failure(.invalidTargetSyntax)
                        }
                    }
                }

                index += consumedNextToken ? 2 : 1
                continue
            }

            if !hasDestination {
                switch parseDestination(token, currentSSHPort: sshPort) {
                case let .success(parsedDest):
                    host = parsedDest.host
                    userFromDestination = parsedDest.user
                    if let destPort = parsedDest.port {
                        sshPort = destPort
                    }
                    hasDestination = true
                case let .failure(error):
                    return .failure(error)
                }
            }
            index += 1
        }

        guard hasDestination, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.missingHost)
        }
        guard !rules.isEmpty else {
            return .failure(.missingForwards)
        }

        let effectiveUser = !userFromDestination.isEmpty
            ? userFromDestination
            : (!userFromFlag.isEmpty ? userFromFlag : userFromOption)

        if SSHCommandBuilder.validateTargetSyntax(host: host, user: effectiveUser, remoteBindAddress: "") != nil {
            return .failure(.invalidTargetSyntax)
        }
        for rule in rules {
            if case let .local(_, remoteBindAddress, _) = rule.kind,
               SSHCommandBuilder.validateTargetSyntax(host: "", user: "", remoteBindAddress: remoteBindAddress) != nil
            {
                return .failure(.invalidTargetSyntax)
            }
        }

        return .success(ParsedSSHImport(
            host: host,
            user: effectiveUser,
            sshPort: sshPort,
            sshKeyPath: sshKeyPath,
            rules: rules
        ))
    }

    // MARK: - In-Memory ~/.ssh/config Host Scanner

    private struct FileIdentity: Hashable {
        let dev: dev_t
        let ino: UInt64
    }

    static func scanHostAliases(
        configURL: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        let rootURL = configURL ?? defaultSSHConfigURL(homeDirectory: homeDirectory)
        let relativeBaseDir = rootURL.deletingLastPathComponent()

        var visitedFiles: Set<FileIdentity> = []
        var seenAliases: Set<String> = []
        var orderedAliases: [String] = []

        scanConfigFile(
            at: rootURL,
            relativeBaseDir: relativeBaseDir,
            homeDirectory: homeDirectory,
            depth: 0,
            visitedFiles: &visitedFiles,
            seenAliases: &seenAliases,
            orderedAliases: &orderedAliases
        )
        return orderedAliases
    }

    private static func scanConfigFile(
        at url: URL,
        relativeBaseDir: URL,
        homeDirectory: URL,
        depth: Int,
        visitedFiles: inout Set<FileIdentity>,
        seenAliases: inout Set<String>,
        orderedAliases: inout [String]
    ) {
        guard depth <= maxIncludeDepth, visitedFiles.count < maxVisitedFiles else { return }

        var st = stat()
        guard Darwin.fstatat(AT_FDCWD, url.path, &st, 0) == 0 else { return }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return }
        guard st.st_size >= 0, st.st_size <= maxConfigFileBytes else { return }

        let identity = FileIdentity(dev: st.st_dev, ino: st.st_ino)
        guard visitedFiles.insert(identity).inserted else { return }

        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return }

        for rawLine in content.split(whereSeparator: \.isNewline) {
            guard let (keyword, valueSubstring) = parseSSHConfigDirective(rawLine) else { continue }
            if equalsASCII(keyword, "host") {
                for alias in splitSSHConfigArguments(valueSubstring) {
                    guard isConcreteHostAlias(alias) else { continue }
                    if seenAliases.insert(alias).inserted {
                        orderedAliases.append(alias)
                    }
                }
            } else if equalsASCII(keyword, "include") {
                guard depth < maxIncludeDepth, visitedFiles.count < maxVisitedFiles else { continue }
                for rawPattern in splitSSHConfigArguments(valueSubstring) {
                    let expandedPattern = expandIncludePattern(
                        rawPattern,
                        relativeBaseDir: relativeBaseDir,
                        homeDirectory: homeDirectory
                    )
                    for matchURL in expandGlobMatches(pattern: expandedPattern) {
                        if visitedFiles.count >= maxVisitedFiles { break }
                        scanConfigFile(
                            at: matchURL,
                            relativeBaseDir: relativeBaseDir,
                            homeDirectory: homeDirectory,
                            depth: depth + 1,
                            visitedFiles: &visitedFiles,
                            seenAliases: &seenAliases,
                            orderedAliases: &orderedAliases
                        )
                    }
                }
            }
        }
    }

    // MARK: - Lazy Single-Alias `ssh -G` Preview

    static func resolveAlias(
        _ alias: String,
        configURL: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: SSHGOutputRunner? = nil
    ) async -> ResolvedSSHHostPreview? {
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAlias.isEmpty,
              SSHCommandBuilder.validateTargetSyntax(host: trimmedAlias, user: "", remoteBindAddress: "") == nil
        else { return nil }

        var arguments: [String] = []
        if let configURL {
            arguments += ["-F", configURL.path]
        }
        arguments += ["-G", "--", trimmedAlias]

        let output: String?
        if let runner {
            output = await runner(arguments)
        } else if let result = await SubprocessRunner.run(
            executable: SSHCommandBuilder.sshExecutablePath,
            arguments: arguments,
            timeout: .milliseconds(2_000)
        ), result.status == 0, !result.stdout.isEmpty {
            output = String(decoding: result.stdout, as: UTF8.self)
        } else {
            output = nil
        }

        guard let output, !output.isEmpty else { return nil }
        return parseSSHGPreview(alias: trimmedAlias, output: output, homeDirectory: homeDirectory)
    }

    static func parseSSHGPreview(
        alias: String,
        output: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ResolvedSSHHostPreview {
        var resolvedHostName = ""
        var user = ""
        var port: Int?
        var proxyJump: String?
        var identityFiles: [String] = []
        var seenIdentityFiles: Set<String> = []
        var localForwardValues: [String] = []
        var dynamicForwardValues: [String] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let splitIndex = trimmed.firstIndex(where: \.isWhitespace) else { continue }
            let key = trimmed[..<splitIndex].lowercased()
            let value = trimmed[splitIndex...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }

            switch key {
            case "hostname":
                if resolvedHostName.isEmpty { resolvedHostName = value }
            case "user":
                if user.isEmpty { user = value }
            case "port":
                if port == nil { port = parseValidPort(value) }
            case "proxyjump":
                if proxyJump == nil && value.lowercased() != "none" {
                    proxyJump = value
                }
            case "identityfile":
                let abbreviated = abbreviateHomePath(value, homeDirectory: homeDirectory)
                if seenIdentityFiles.insert(abbreviated).inserted {
                    identityFiles.append(abbreviated)
                }
            case "localforward":
                localForwardValues.append(value)
            case "dynamicforward":
                dynamicForwardValues.append(value)
            default:
                break
            }
        }

        var hasConfigForwardCollisionRisk = false
        var configForwardPorts: [Int] = []
        var seenConfigPorts: Set<Int> = []
        var importedRules: [ForwardRule] = []
        var seenRulePorts: Set<Int> = []
        var seenLocalForwardListenSpecs: Set<String> = []

        for value in localForwardValues {
            hasConfigForwardCollisionRisk = true
            let parts = splitFirstTwoWhitespaceParts(value)
            if let listenSpec = parts?.first {
                seenLocalForwardListenSpecs.insert(listenSpec)
                if case let .success(listenPort) = parseListenPort(listenSpec),
                   seenConfigPorts.insert(listenPort).inserted
                {
                    configForwardPorts.append(listenPort)
                }
            }
            if case let .success(rule) = parseLocalForwardConfigOption(value),
               let boundPort = rule.localBoundPort,
               seenRulePorts.insert(boundPort).inserted
            {
                importedRules.append(rule)
            }
        }

        for value in dynamicForwardValues {
            // OpenSSH `ssh -G` echoes Unix-socket LocalForward listen specs under `dynamicforward`.
            if seenLocalForwardListenSpecs.contains(value) { continue }
            hasConfigForwardCollisionRisk = true
            if case let .success(rule) = parseDynamicForwardFlag(value),
               let boundPort = rule.localBoundPort
            {
                if seenConfigPorts.insert(boundPort).inserted {
                    configForwardPorts.append(boundPort)
                }
                if seenRulePorts.insert(boundPort).inserted {
                    importedRules.append(rule)
                }
            }
        }

        let explicitIdentityFile = identityFiles.first { !defaultOpenSSHIdentityPaths.contains($0) }

        return ResolvedSSHHostPreview(
            alias: alias,
            resolvedHostName: resolvedHostName.isEmpty ? alias : resolvedHostName,
            user: user,
            port: port,
            proxyJump: proxyJump,
            identityFiles: identityFiles,
            explicitIdentityFile: explicitIdentityFile,
            importedRules: importedRules,
            hasConfigForwardCollisionRisk: hasConfigForwardCollisionRisk,
            configForwardPorts: configForwardPorts
        )
    }

    // MARK: - Private Parsing Helpers

    private static func isSSHOrAutoSSHCommand(_ token: String) -> Bool {
        let name = URL(fileURLWithPath: token).lastPathComponent
        return name == "ssh" || name == "autossh"
    }

    private static func tokenizeShellCommand(_ raw: String) -> Result<[String], SSHImportError> {
        var tokens: [String] = []
        var current = ""
        var hasCurrentToken = false
        var quoteMode: Character?
        let scalars = Array(raw.unicodeScalars)
        var i = 0

        while i < scalars.count {
            let scalar = scalars[i]
            let ch = Character(scalar)

            if let activeQuote = quoteMode {
                if activeQuote == "'" {
                    if ch == "'" {
                        quoteMode = nil
                    } else {
                        current.append(ch)
                    }
                    i += 1
                    continue
                } else {
                    if ch == "\"" {
                        quoteMode = nil
                        i += 1
                        continue
                    }
                    if ch == "\\", i + 1 < scalars.count {
                        let next = scalars[i + 1]
                        if next == "\n" {
                            i += 2
                            continue
                        }
                        if next == "\r", i + 2 < scalars.count, scalars[i + 2] == "\n" {
                            i += 3
                            continue
                        }
                        if next == "\"" || next == "\\" || next == "$" || next == "`" {
                            current.append(Character(next))
                            i += 2
                            continue
                        }
                    }
                    current.append(ch)
                    i += 1
                    continue
                }
            }

            if scalar.properties.isWhitespace {
                if hasCurrentToken {
                    tokens.append(current)
                    current = ""
                    hasCurrentToken = false
                }
                i += 1
                continue
            }

            if ch == "'" || ch == "\"" {
                quoteMode = ch
                hasCurrentToken = true
                i += 1
                continue
            }

            if ch == "\\" {
                if i + 1 < scalars.count {
                    let next = scalars[i + 1]
                    if next == "\n" {
                        i += 2
                        continue
                    }
                    if next == "\r", i + 2 < scalars.count, scalars[i + 2] == "\n" {
                        i += 3
                        continue
                    }
                    current.append(Character(next))
                    hasCurrentToken = true
                    i += 2
                    continue
                }
                current.append("\\")
                hasCurrentToken = true
                i += 1
                continue
            }

            current.append(ch)
            hasCurrentToken = true
            i += 1
        }

        if quoteMode != nil {
            return .failure(.unterminatedQuote)
        }
        if hasCurrentToken {
            tokens.append(current)
        }
        return .success(tokens)
    }

    private static func applyDashOOption(
        _ optionSpec: String,
        homeDirectory: URL,
        sshPort: inout Int?,
        userFromOption: inout String,
        sshKeyPath: inout String,
        rules: inout [ForwardRule]
    ) -> SSHImportError? {
        let trimmed = optionSpec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key: String
        let value: String
        if let sepIdx = trimmed.firstIndex(where: { $0 == "=" || $0.isWhitespace }) {
            key = trimmed[..<sepIdx].trimmingCharacters(in: .whitespaces).lowercased()
            var rest = trimmed[trimmed.index(after: sepIdx)...].trimmingCharacters(in: .whitespaces)
            if trimmed[sepIdx] != "=", rest.hasPrefix("=") {
                rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            value = stripMatchingQuotes(rest)
        } else {
            return nil
        }

        switch key {
        case "remoteforward":
            return .remoteForwardUnsupported
        case "port":
            guard let parsed = parseValidPort(value) else { return .invalidPort(value) }
            sshPort = parsed
        case "user":
            if !value.isEmpty { userFromOption = value }
        case "identityfile":
            if sshKeyPath.isEmpty && !value.isEmpty {
                sshKeyPath = abbreviateHomePath(value, homeDirectory: homeDirectory)
            }
        case "localforward":
            switch parseLocalForwardConfigOption(value) {
            case let .success(rule): rules.append(rule)
            case let .failure(error): return error
            }
        case "dynamicforward":
            switch parseDynamicForwardFlag(value) {
            case let .success(rule): rules.append(rule)
            case let .failure(error): return error
            }
        default:
            break
        }
        return nil
    }

    private static func parseDestination(
        _ rawToken: String,
        currentSSHPort: Int?
    ) -> Result<(host: String, user: String, port: Int?), SSHImportError> {
        var entry = rawToken
        var extractedPort: Int?

        if entry.lowercased().hasPrefix("ssh://") {
            entry = String(entry.dropFirst(6))
            if let slashIdx = entry.firstIndex(of: "/") {
                entry = String(entry[..<slashIdx])
            }
            var userPart = ""
            var hostPortPart = entry
            if let atIdx = entry.lastIndex(of: "@") {
                userPart = String(entry[..<atIdx])
                hostPortPart = String(entry[entry.index(after: atIdx)...])
            }
            if hostPortPart.hasPrefix("["), let closeIdx = hostPortPart.firstIndex(of: "]") {
                let innerHost = String(hostPortPart[hostPortPart.index(after: hostPortPart.startIndex)..<closeIdx])
                let after = hostPortPart[hostPortPart.index(after: closeIdx)...]
                if after.hasPrefix(":") {
                    let rawPort = String(after.dropFirst())
                    guard let port = parseValidPort(rawPort) else { return .failure(.invalidPort(rawPort)) }
                    extractedPort = port
                } else if !after.isEmpty {
                    return .failure(.invalidTargetSyntax)
                }
                return .success((host: innerHost, user: userPart, port: currentSSHPort ?? extractedPort))
            }
            if hostPortPart.filter({ $0 == ":" }).count == 1, let colonIdx = hostPortPart.lastIndex(of: ":") {
                let rawPort = String(hostPortPart[hostPortPart.index(after: colonIdx)...])
                guard let port = parseValidPort(rawPort) else { return .failure(.invalidPort(rawPort)) }
                extractedPort = port
                hostPortPart = String(hostPortPart[..<colonIdx])
            }
            return .success((host: hostPortPart, user: userPart, port: currentSSHPort ?? extractedPort))
        }

        if let atIdx = entry.lastIndex(of: "@") {
            let userPart = String(entry[..<atIdx])
            let hostPart = unbracketHost(String(entry[entry.index(after: atIdx)...]))
            guard !userPart.isEmpty, !hostPart.isEmpty else { return .failure(.invalidTargetSyntax) }
            return .success((host: hostPart, user: userPart, port: nil))
        }
        return .success((host: unbracketHost(entry), user: "", port: nil))
    }

    private static func parseLocalForwardFlag(_ spec: String) -> Result<ForwardRule, SSHImportError> {
        guard let parts = splitRespectingBrackets(spec), parts.count == 3 || parts.count == 4 else {
            return .failure(.invalidForwardSpec(spec))
        }

        let bindAddressRaw: String?
        let localPortRaw: String
        let remoteHostRaw: String
        let remotePortRaw: String
        if parts.count == 3 {
            bindAddressRaw = nil
            localPortRaw = parts[0]
            remoteHostRaw = parts[1]
            remotePortRaw = parts[2]
        } else {
            bindAddressRaw = parts[0]
            localPortRaw = parts[1]
            remoteHostRaw = parts[2]
            remotePortRaw = parts[3]
        }

        if let bindAddressRaw, !isValidOptionalBindAddress(bindAddressRaw) {
            return .failure(.invalidTargetSyntax)
        }
        guard let localPort = parseValidPort(localPortRaw),
              let remotePort = parseValidPort(remotePortRaw)
        else {
            return .failure(.invalidForwardSpec(spec))
        }
        let remoteHost = unbracketHost(remoteHostRaw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remoteHost.isEmpty else { return .failure(.invalidForwardSpec(spec)) }
        if SSHCommandBuilder.validateTargetSyntax(host: "", user: "", remoteBindAddress: remoteHost) != nil {
            return .failure(.invalidTargetSyntax)
        }

        return .success(ForwardRule(kind: .local(
            localPort: localPort,
            remoteBindAddress: remoteHost,
            remotePort: remotePort
        )))
    }

    private static func parseLocalForwardConfigOption(_ value: String) -> Result<ForwardRule, SSHImportError> {
        guard let (listenSpec, targetSpec) = splitFirstTwoWhitespaceParts(value) else {
            return .failure(.invalidForwardSpec(value))
        }
        let localPort: Int
        switch parseListenPort(listenSpec) {
        case let .success(port): localPort = port
        case let .failure(error): return .failure(error)
        }

        guard let targetParts = splitRespectingBrackets(targetSpec), targetParts.count == 2 else {
            return .failure(.invalidForwardSpec(value))
        }
        let remoteHost = unbracketHost(targetParts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remoteHost.isEmpty, let remotePort = parseValidPort(targetParts[1]) else {
            return .failure(.invalidForwardSpec(value))
        }
        if SSHCommandBuilder.validateTargetSyntax(host: "", user: "", remoteBindAddress: remoteHost) != nil {
            return .failure(.invalidTargetSyntax)
        }

        return .success(ForwardRule(kind: .local(
            localPort: localPort,
            remoteBindAddress: remoteHost,
            remotePort: remotePort
        )))
    }

    private static func parseDynamicForwardFlag(_ spec: String) -> Result<ForwardRule, SSHImportError> {
        switch parseListenPort(spec) {
        case let .success(localPort):
            return .success(ForwardRule(kind: .dynamic(localPort: localPort)))
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func parseListenPort(_ spec: String) -> Result<Int, SSHImportError> {
        guard let parts = splitRespectingBrackets(spec), parts.count == 1 || parts.count == 2 else {
            return .failure(.invalidForwardSpec(spec))
        }
        let portRaw: String
        if parts.count == 1 {
            portRaw = parts[0]
        } else {
            if !isValidOptionalBindAddress(parts[0]) {
                return .failure(.invalidTargetSyntax)
            }
            portRaw = parts[1]
        }
        guard let port = parseValidPort(portRaw) else {
            return .failure(.invalidForwardSpec(spec))
        }
        return .success(port)
    }

    private static func splitRespectingBrackets(_ spec: String) -> [String]? {
        var parts: [String] = []
        var current = ""
        var inBracket = false

        for ch in spec {
            switch ch {
            case "[":
                guard !inBracket else { return nil }
                inBracket = true
                current.append(ch)
            case "]":
                guard inBracket else { return nil }
                inBracket = false
                current.append(ch)
            case ":" where !inBracket:
                parts.append(current)
                current = ""
            default:
                current.append(ch)
            }
        }
        guard !inBracket else { return nil }
        parts.append(current)
        return parts
    }

    private static func splitFirstTwoWhitespaceParts(_ value: String) -> (first: String, second: String)? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sep = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
        let first = String(trimmed[..<sep])
        let second = trimmed[sep...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !second.isEmpty else { return nil }
        return (first, second)
    }

    private static func unbracketHost(_ raw: String) -> String {
        if raw.hasPrefix("["), raw.hasSuffix("]"), raw.count >= 2 {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }

    private static func isValidOptionalBindAddress(_ raw: String) -> Bool {
        let unbracketed = unbracketHost(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if unbracketed.isEmpty || unbracketed == "*" { return true }
        return SSHCommandBuilder.validateTargetSyntax(host: "", user: "", remoteBindAddress: unbracketed) == nil
    }

    private static func parseValidPort(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), let port = Int(trimmed), (1...65_535).contains(port) else {
            return nil
        }
        return port
    }

    private static func stripMatchingQuotes(_ value: String) -> String {
        if value.count >= 2,
           (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))
        {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    static func abbreviateHomePath(_ path: String, homeDirectory: URL) -> String {
        let homePath = homeDirectory.path.hasSuffix("/") ? String(homeDirectory.path.dropLast()) : homeDirectory.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") {
            return "~/" + String(path.dropFirst(homePath.count + 1))
        }
        return path
    }

    private static func parseSSHConfigDirective(_ line: Substring) -> (keyword: Substring, rest: Substring)? {
        var start = line.startIndex
        while start < line.endIndex, line[start] == " " || line[start] == "\t" {
            start = line.index(after: start)
        }
        guard start < line.endIndex, line[start] != "#" else { return nil }

        var keyEnd = start
        while keyEnd < line.endIndex {
            let c = line[keyEnd]
            if c == " " || c == "\t" || c == "=" { break }
            keyEnd = line.index(after: keyEnd)
        }
        guard keyEnd > start else { return nil }
        let keyword = line[start..<keyEnd]

        var valStart = keyEnd
        while valStart < line.endIndex, line[valStart] == " " || line[valStart] == "\t" {
            valStart = line.index(after: valStart)
        }
        if valStart < line.endIndex, line[valStart] == "=" {
            valStart = line.index(after: valStart)
            while valStart < line.endIndex, line[valStart] == " " || line[valStart] == "\t" {
                valStart = line.index(after: valStart)
            }
        }
        guard valStart < line.endIndex else { return nil }
        return (keyword, line[valStart...])
    }

    private static func splitSSHConfigArguments(_ raw: Substring) -> [String] {
        var args: [String] = []
        var i = raw.startIndex
        let end = raw.endIndex

        while i < end {
            while i < end, raw[i] == " " || raw[i] == "\t" {
                i = raw.index(after: i)
            }
            guard i < end, raw[i] != "#" else { break }

            if raw[i] == "\"" {
                i = raw.index(after: i)
                let start = i
                while i < end, raw[i] != "\"" {
                    i = raw.index(after: i)
                }
                args.append(String(raw[start..<i]))
                if i < end { i = raw.index(after: i) }
            } else {
                let start = i
                while i < end, raw[i] != " " && raw[i] != "\t" && raw[i] != "#" {
                    i = raw.index(after: i)
                }
                args.append(String(raw[start..<i]))
            }
        }
        return args
    }

    private static func equalsASCII(_ value: Substring, _ lowerTarget: StaticString) -> Bool {
        let lhs = value.utf8
        let rhsLen = lowerTarget.utf8CodeUnitCount
        guard lhs.count == rhsLen else { return false }
        return lowerTarget.withUTF8Buffer { rhs in
            var idx = lhs.startIndex
            for i in 0..<rhsLen {
                var byte = lhs[idx]
                if byte >= 65 && byte <= 90 { byte &+= 32 }
                if byte != rhs[i] { return false }
                idx = lhs.index(after: idx)
            }
            return true
        }
    }

    private static func isConcreteHostAlias(_ alias: String) -> Bool {
        guard !alias.isEmpty,
              !alias.hasPrefix("!"),
              !alias.hasPrefix("-"),
              !alias.contains("*"),
              !alias.contains("?")
        else { return false }
        return SSHCommandBuilder.validateTargetSyntax(host: alias, user: "", remoteBindAddress: "") == nil
    }

    private static func expandIncludePattern(_ pattern: String, relativeBaseDir: URL, homeDirectory: URL) -> String {
        if pattern == "~" {
            return homeDirectory.path
        }
        if pattern.hasPrefix("~/") {
            return homeDirectory.appendingPathComponent(String(pattern.dropFirst(2))).path
        }
        if pattern.hasPrefix("/") {
            return pattern
        }
        return relativeBaseDir.appendingPathComponent(pattern).path
    }

    private static func expandGlobMatches(pattern: String) -> [URL] {
        if !pattern.contains("*"), !pattern.contains("?"), !pattern.contains("[") {
            return [URL(fileURLWithPath: pattern)]
        }
        var globResult = glob_t()
        let status = Darwin.glob(pattern, 0, nil, &globResult)
        defer { Darwin.globfree(&globResult) }
        guard status == 0, let pathv = globResult.gl_pathv else { return [] }

        var urls: [URL] = []
        urls.reserveCapacity(Int(globResult.gl_pathc))
        for idx in 0..<Int(globResult.gl_pathc) {
            if let cPath = pathv[idx] {
                urls.append(URL(fileURLWithPath: String(cString: cPath)))
            }
        }
        return urls
    }
}
