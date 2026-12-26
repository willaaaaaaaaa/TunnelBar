import Darwin
import Foundation

struct ControlSocketClient: Sendable {
    let socketURL: URL

    init(socketURL: URL = ControlSocketConstants.defaultSocketURL) {
        self.socketURL = socketURL
    }

    func send(_ request: ControlRequest, readTimeoutSeconds: Double? = nil) -> ControlResponse {
        let payload: Data
        do {
            payload = try ControlSocketCodec.encodeLine(request)
        } catch {
            return ControlResponse.failure(.invalidRequest, message: "Failed to encode control request.")
        }

        guard payload.count <= ControlSocketConstants.maxFrameBytes else {
            return ControlResponse.failure(
                .invalidRequest,
                message: "Request exceeds \(ControlSocketConstants.maxFrameBytes)-byte frame limit."
            )
        }

        let resolvedAddr: (addr: sockaddr_un, length: socklen_t)
        do {
            resolvedAddr = try ControlSocketPOSIX.makeSockAddrUn(path: socketURL.path)
        } catch {
            return ControlResponse.failure(.invalidRequest, message: error.localizedDescription)
        }
        var addr = resolvedAddr.addr
        let addrLen = resolvedAddr.length

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return ControlResponse.failure(
                .appNotRunning,
                message: "Failed to open Unix socket: \(String(cString: strerror(errno)))."
            )
        }
        defer { _ = Darwin.close(fd) }

        ControlSocketPOSIX.configureSocketFD(fd, nonBlocking: false)
        let effectiveReadTimeout: Double
        if let readTimeoutSeconds {
            effectiveReadTimeout = max(0.25, readTimeoutSeconds)
        } else if case let .connect(_, wait, timeoutSeconds) = request, wait {
            effectiveReadTimeout = max(10.0, ControlSocketConstants.clampTimeout(timeoutSeconds) + 5.0)
        } else {
            effectiveReadTimeout = 10.0
        }
        ControlSocketPOSIX.setSocketTimeout(fd, option: SO_SNDTIMEO, seconds: 5.0)
        ControlSocketPOSIX.setSocketTimeout(fd, option: SO_RCVTIMEO, seconds: effectiveReadTimeout)

        let connectRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connectRC == 0 else {
            let err = errno
            switch err {
            case ENOENT, ECONNREFUSED, ENOTDIR, ECONNRESET:
                return ControlResponse.failure(.appNotRunning, message: "TunnelBar is not running.")
            case EACCES, EPERM:
                return ControlResponse.failure(
                    .unauthorized,
                    message: "Permission denied connecting to TunnelBar control socket."
                )
            default:
                return ControlResponse.failure(
                    .appNotRunning,
                    message: "Unable to connect to TunnelBar control socket: \(String(cString: strerror(err)))."
                )
            }
        }

        do {
            try ConfigFileIO.writeAll(payload, to: fd)
        } catch {
            return ControlResponse.failure(.appNotRunning, message: "TunnelBar closed the control connection.")
        }

        let readResult = ControlSocketPOSIX.readLineFrame(
            from: fd,
            maxBytes: ControlSocketConstants.maxClientResponseBytes
        )
        switch readResult {
        case let .frame(responseData):
            do {
                return try ControlSocketCodec.decode(ControlResponse.self, from: responseData)
            } catch {
                return ControlResponse.failure(.invalidRequest, message: "Malformed response from TunnelBar.")
            }
        case .frameTooLarge:
            return ControlResponse.failure(.invalidRequest, message: "Response exceeded maximum frame size.")
        case .eof:
            return ControlResponse.failure(.appNotRunning, message: "TunnelBar closed the control connection without a response.")
        case let .ioError(code):
            if code == EAGAIN || code == EWOULDBLOCK {
                return ControlResponse.failure(.timeout, message: "Timed out waiting for TunnelBar response.")
            }
            return ControlResponse.failure(
                .appNotRunning,
                message: "Error reading TunnelBar response: \(String(cString: strerror(code)))."
            )
        }
    }
}

enum ControlCLICommand: Equatable, Sendable {
    case help
    case version
    case launch(wait: Bool, timeoutSeconds: Double, jsonOutput: Bool)
    case skillHelp
    case skillShow(jsonOutput: Bool)
    case skillInstall(skillDirs: [String], dryRun: Bool, jsonOutput: Bool)
    case request(ControlRequest, jsonOutput: Bool)
}

struct ControlCLIParseError: Error, Equatable, Sendable {
    let message: String
    let jsonOutput: Bool
}

struct ControlCLIOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum ControlCLI: Sendable {
    static let defaultLaunchTimeoutSeconds: Double = 10.0

    private static let passwordRejectionMessage =
        "Passwords cannot be passed via CLI. Configure password authentication in TunnelBar Settings."
    private static let remoteForwardRejectionMessage =
        "Remote forwarding (-R) is not supported."

    static let usageText = """
    Usage:
      tunnelbar launch [--wait | --no-wait] [--timeout <1-60>] [--json]
      tunnelbar list [--group <name>] [--json]
      tunnelbar status [<name|uuid>] [--group <name>] [--diagnostics] [--json]
      tunnelbar connect <name|uuid> [--wait] [--timeout <sec>] [--json]
      tunnelbar connect --group <name> [--wait] [--timeout <sec>] [--json]
      tunnelbar connect --all [--wait] [--timeout <sec>] [--json]
      tunnelbar disconnect <name|uuid> [--json]
      tunnelbar disconnect --group <name> [--json]
      tunnelbar disconnect --all [--json]
      tunnelbar add [--name <name>] [--group <name>] [--host <host>] [--user <user>] [--ssh-port <1-65535>] [--key <path>] (-L|--local <spec>)... (-D|--dynamic <spec>)... [--from-ssh <cmd>] [--auto-connect | --no-auto-connect] [--auto-reconnect <inherit|on|off>] [--probe-quality <inherit|on|off>] [--dry-run] [--json]
      tunnelbar update <name|uuid> [--name <name>] [--group <name> | --clear-group] [--host <host>] [--user <user> | --clear-user] [--ssh-port <1-65535> | --clear-ssh-port] [--key <path> | --clear-key] [(-L|--local <spec> | -D|--dynamic <spec>)...] [--auto-connect | --no-auto-connect] [--auto-reconnect <inherit|on|off>] [--probe-quality <inherit|on|off>] [--dry-run] [--json]
      tunnelbar delete <name|uuid> [--dry-run] [--json]
      tunnelbar skill show [--json]
      tunnelbar skill install [--skill-dir <dir>]... [--dry-run] [--json]
      tunnelbar --version
      tunnelbar --help

    Options:
      --group <name>     Filter/target group (or set tunnel group in add/update)
      --all              Target all configured tunnels (connect/disconnect only)
      --wait             Wait until app/tunnels become ready (default for launch)
      --no-wait          Return immediately after launching TunnelBar.app
      --timeout <sec>    Wait timeout in seconds (1-60; default 10 for launch, 15 for connect)
      --diagnostics      Include linkQuality and sanitized recentStderr tail in status
      --dry-run          Validate and preview add/update/delete/skill install without mutating state
      --from-ssh <cmd>   Import host, user, port, key, and -L/-D rules from an ssh command
      --skill-dir <dir>  Target parent directory for 'skill install' (repeatable)
      --json             Emit deterministic single-line JSON output

    Exit codes:
      0  Command succeeded
      1  Tunnel failure, timeout, not found, ambiguous target, unauthorized, read-only config, or invalid config
      2  TunnelBar is not running, bundled skill not found, or CLI arguments are invalid
    """

    static let skillUsageText = """
    Usage:
      tunnelbar skill show [--json]
      tunnelbar skill install [--skill-dir <dir>]... [--dry-run] [--json]
      tunnelbar skill --help

    Commands:
      show               Print the bundled 'tunnelbar' Agent Skill (SKILL.md)
      install            Install the bundled 'tunnelbar' Agent Skill into local skill directories

    Options:
      --skill-dir <dir>  Target parent directory for the 'tunnelbar' skill (repeatable;
                         defaults to existing ~/.agents/skills, ~/.claude/skills,
                         ~/.codex/skills, ~/.gemini/config/skills, or ~/.agents/skills)
      --dry-run          Validate target directories and print planned paths without writing
      --json             Emit deterministic single-line JSON output
    """

    static func parse(arguments: [String]) -> Result<ControlCLICommand, ControlCLIParseError>? {
        let filtered = arguments.dropFirst().filter { !$0.hasPrefix("-psn_") }
        guard let subcommand = filtered.first else {
            return nil
        }

        let rest = Array(filtered.dropFirst())
        let wantsJSON = rest.contains("--json")

        switch subcommand {
        case "help", "--help", "-h":
            return .success(.help)
        case "--version":
            return .success(.version)
        case "launch":
            return parseLaunch(rest)
        case "list":
            return parseList(rest)
        case "status":
            return parseStatus(rest)
        case "connect":
            return parseConnect(rest)
        case "disconnect":
            return parseDisconnect(rest)
        case "add":
            return parseAdd(rest)
        case "update":
            return parseUpdate(rest)
        case "delete":
            return parseDelete(rest)
        case "skill":
            return parseSkill(rest)
        default:
            return .failure(
                ControlCLIParseError(
                    message: "Unknown command '\(subcommand)'. Run 'tunnelbar --help' for usage.",
                    jsonOutput: wantsJSON
                )
            )
        }
    }

    static func exitCode(for response: ControlResponse) -> Int32 {
        if response.ok { return 0 }
        switch response.error {
        case .appNotRunning, .invalidRequest:
            return 2
        case .notFound, .ambiguousTarget, .timeout, .tunnelFailed, .unauthorized, .readOnlyConfig, .invalidConfiguration, .none:
            return 1
        }
    }

    static func formatJSON(_ response: ControlResponse) -> String {
        guard let data = try? ControlSocketCodec.encodeLine(response) else {
            return "{\"error\":\"invalid_request\",\"message\":\"Failed to encode JSON response.\",\"ok\":false,\"tunnels\":[]}\n"
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func formatHuman(_ response: ControlResponse) -> (stdout: String, stderr: String) {
        var stdout = ""
        var stderr = ""

        if !response.tunnels.isEmpty {
            if response.ok, let message = response.message, !message.isEmpty {
                stdout = message + "\n" + renderTable(response.tunnels)
            } else {
                stdout = renderTable(response.tunnels)
            }
        } else if response.ok {
            stdout = (response.message ?? "No tunnels configured.") + "\n"
        }

        if !response.ok {
            let errorMessage = response.message ?? response.error?.rawValue ?? "Command failed."
            stderr = "Error: \(errorMessage)\n"
        }
        return (stdout, stderr)
    }

    static func resolveAppBundleURL(
        executableURL: URL? = Bundle.main.executableURL,
        fallbackBundleURL: URL = URL(fileURLWithPath: "/Applications/TunnelBar.app", isDirectory: true),
        fileManager: FileManager = .default
    ) -> URL? {
        if let execURL = executableURL?.resolvingSymlinksInPath() {
            var cursor = execURL.deletingLastPathComponent()
            for _ in 0..<4 {
                if cursor.pathExtension == "app" {
                    var isDir: ObjCBool = false
                    if fileManager.fileExists(atPath: cursor.path, isDirectory: &isDir), isDir.boolValue {
                        return cursor
                    }
                }
                let parent = cursor.deletingLastPathComponent()
                if parent == cursor { break }
                cursor = parent
            }
        }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: fallbackBundleURL.path, isDirectory: &isDir), isDir.boolValue {
            return fallbackBundleURL
        }
        return nil
    }

    static func defaultLaunchAppBundle(at bundleURL: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-a", bundleURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        let deadline = Date().addingTimeInterval(5.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }

    static func execute(
        arguments: [String],
        socketURL: URL = ControlSocketConstants.defaultSocketURL,
        versionProvider: () -> String = { AppIdentity.appVersionString },
        appBundleURLProvider: () -> URL? = { resolveAppBundleURL() },
        appLauncher: (URL) -> Bool = { defaultLaunchAppBundle(at: $0) },
        pollIntervalSeconds: Double = 0.05,
        skillDirectoryProvider: () -> URL? = { ControlSkillManager.locateBundledSkillDirectory() },
        defaultSkillDirsProvider: () -> [URL] = { ControlSkillManager.defaultSkillParentDirectories() }
    ) -> ControlCLIOutput? {
        guard let parsed = parse(arguments: arguments) else {
            return nil
        }

        switch parsed {
        case .success(.help):
            return ControlCLIOutput(exitCode: 0, stdout: usageText + "\n", stderr: "")

        case .success(.version):
            return ControlCLIOutput(exitCode: 0, stdout: "TunnelBar \(versionProvider())\n", stderr: "")

        case .success(.skillHelp):
            return ControlCLIOutput(exitCode: 0, stdout: skillUsageText + "\n", stderr: "")

        case let .success(.skillShow(jsonOutput)):
            return executeSkillShow(
                jsonOutput: jsonOutput,
                skillDirectoryProvider: skillDirectoryProvider
            )

        case let .success(.skillInstall(skillDirs, dryRun, jsonOutput)):
            return executeSkillInstall(
                skillDirs: skillDirs,
                dryRun: dryRun,
                jsonOutput: jsonOutput,
                skillDirectoryProvider: skillDirectoryProvider,
                defaultSkillDirsProvider: defaultSkillDirsProvider
            )

        case let .failure(error):
            if error.jsonOutput {
                let response = ControlResponse.failure(.invalidRequest, message: error.message)
                return ControlCLIOutput(exitCode: 2, stdout: formatJSON(response), stderr: "")
            }
            return ControlCLIOutput(exitCode: 2, stdout: "", stderr: "Error: \(error.message)\n")

        case let .success(.launch(wait, timeoutSeconds, jsonOutput)):
            let response = executeLaunch(
                socketURL: socketURL,
                wait: wait,
                timeoutSeconds: timeoutSeconds,
                appBundleURLProvider: appBundleURLProvider,
                appLauncher: appLauncher,
                pollIntervalSeconds: pollIntervalSeconds
            )
            return renderOutput(response, jsonOutput: jsonOutput)

        case let .success(.request(request, jsonOutput)):
            let client = ControlSocketClient(socketURL: socketURL)
            let response = client.send(request)
            return renderOutput(response, jsonOutput: jsonOutput)
        }
    }

    private static func formatJSONValue<T: Encodable>(_ value: T) -> String {
        guard let data = try? ControlSocketCodec.encodeLine(value) else {
            return "{\"error\":\"invalid_request\",\"message\":\"Failed to encode JSON response.\",\"ok\":false,\"tunnels\":[]}\n"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func renderSkillError(_ error: ControlSkillError, jsonOutput: Bool) -> ControlCLIOutput {
        let code: Int32
        switch error {
        case .bundledSkillNotFound:
            code = 2
        case .invalidTargetDirectory, .selfOverwriteForbidden, .ioFailed:
            code = 1
        }
        if jsonOutput {
            let response = ControlResponse.failure(.invalidRequest, message: error.message)
            return ControlCLIOutput(exitCode: code, stdout: formatJSON(response), stderr: "")
        }
        return ControlCLIOutput(exitCode: code, stdout: "", stderr: "Error: \(error.message)\n")
    }

    private static func executeSkillShow(
        jsonOutput: Bool,
        skillDirectoryProvider: () -> URL?
    ) -> ControlCLIOutput {
        guard let skillDirectory = skillDirectoryProvider() else {
            return renderSkillError(.bundledSkillNotFound, jsonOutput: jsonOutput)
        }
        do {
            let result = try ControlSkillManager.loadSkill(from: skillDirectory)
            if jsonOutput {
                return ControlCLIOutput(exitCode: 0, stdout: formatJSONValue(result), stderr: "")
            }
            let text = result.content.hasSuffix("\n") ? result.content : result.content + "\n"
            return ControlCLIOutput(exitCode: 0, stdout: text, stderr: "")
        } catch let error as ControlSkillError {
            return renderSkillError(error, jsonOutput: jsonOutput)
        } catch {
            return renderSkillError(.ioFailed(error.localizedDescription), jsonOutput: jsonOutput)
        }
    }

    private static func executeSkillInstall(
        skillDirs: [String],
        dryRun: Bool,
        jsonOutput: Bool,
        skillDirectoryProvider: () -> URL?,
        defaultSkillDirsProvider: () -> [URL]
    ) -> ControlCLIOutput {
        guard let skillDirectory = skillDirectoryProvider() else {
            return renderSkillError(.bundledSkillNotFound, jsonOutput: jsonOutput)
        }
        let targetDirs: [URL] = skillDirs.isEmpty
            ? defaultSkillDirsProvider()
            : skillDirs.map(expandSkillDirPath)
        do {
            let result = try ControlSkillManager.installSkill(
                from: skillDirectory,
                into: targetDirs,
                dryRun: dryRun
            )
            if jsonOutput {
                return ControlCLIOutput(exitCode: 0, stdout: formatJSONValue(result), stderr: "")
            }
            let versionSuffix = result.version.map { " (v\($0))" } ?? ""
            let header = result.dryRun
                ? "[dry-run] Would install skill '\(result.skill)'\(versionSuffix) to:"
                : "Installed skill '\(result.skill)'\(versionSuffix):"
            let lines = [header] + result.installedPaths.map { "  \($0)" }
            return ControlCLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n", stderr: "")
        } catch let error as ControlSkillError {
            return renderSkillError(error, jsonOutput: jsonOutput)
        } catch {
            return renderSkillError(.ioFailed(error.localizedDescription), jsonOutput: jsonOutput)
        }
    }

    private static func expandSkillDirPath(_ raw: String) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let expanded: String
        if raw == "~" {
            expanded = home
        } else if raw.hasPrefix("~/") {
            expanded = home + String(raw.dropFirst())
        } else {
            expanded = raw
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    private static func renderOutput(_ response: ControlResponse, jsonOutput: Bool) -> ControlCLIOutput {
        let code = exitCode(for: response)
        if jsonOutput {
            return ControlCLIOutput(exitCode: code, stdout: formatJSON(response), stderr: "")
        }
        let rendered = formatHuman(response)
        return ControlCLIOutput(exitCode: code, stdout: rendered.stdout, stderr: rendered.stderr)
    }

    private static func executeLaunch(
        socketURL: URL,
        wait: Bool,
        timeoutSeconds: Double,
        appBundleURLProvider: () -> URL?,
        appLauncher: (URL) -> Bool,
        pollIntervalSeconds: Double
    ) -> ControlResponse {
        let client = ControlSocketClient(socketURL: socketURL)
        let initialProbe = client.send(.list(target: nil), readTimeoutSeconds: 1.5)
        if initialProbe.ok {
            return ControlResponse.success(message: "TunnelBar is already running.")
        }
        if initialProbe.error == .unauthorized {
            return initialProbe
        }

        guard let bundleURL = appBundleURLProvider() else {
            return ControlResponse.failure(
                .appNotRunning,
                message: "TunnelBar.app could not be found. Install TunnelBar in /Applications or launch it manually."
            )
        }

        guard appLauncher(bundleURL) else {
            return ControlResponse.failure(
                .appNotRunning,
                message: "Failed to launch TunnelBar at \(bundleURL.path)."
            )
        }

        guard wait else {
            return ControlResponse.success(message: "Launched TunnelBar.")
        }

        let clampedTimeout = ControlSocketConstants.clampTimeout(timeoutSeconds)
        let deadline = Date().addingTimeInterval(clampedTimeout)
        let interval = max(0.005, pollIntervalSeconds)

        while true {
            let remaining = deadline.timeIntervalSinceNow
            let probe = client.send(.list(target: nil), readTimeoutSeconds: min(1.5, max(0.25, remaining)))
            if probe.ok {
                return ControlResponse.success(message: "TunnelBar is running.")
            }
            if probe.error == .unauthorized {
                return probe
            }
            let afterProbeRemaining = deadline.timeIntervalSinceNow
            if afterProbeRemaining <= 0 {
                break
            }
            Thread.sleep(forTimeInterval: min(interval, afterProbeRemaining))
        }

        let label = formatMetric(clampedTimeout)
        return ControlResponse.failure(
            .timeout,
            message: "Timed out after \(label)s waiting for TunnelBar to become ready."
        )
    }

    @discardableResult
    static func runIfCLIMode(
        arguments: [String] = CommandLine.arguments,
        socketURL: URL = ControlSocketConstants.defaultSocketURL
    ) -> Bool {
        guard let output = execute(arguments: arguments, socketURL: socketURL) else {
            return false
        }
        if !output.stdout.isEmpty {
            try? ConfigFileIO.writeAll(Data(output.stdout.utf8), to: STDOUT_FILENO)
        }
        if !output.stderr.isEmpty {
            try? ConfigFileIO.writeAll(Data(output.stderr.utf8), to: STDERR_FILENO)
        }
        Darwin.exit(output.exitCode)
    }

    private static func parseLaunch(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var explicitWait: Bool?
        var timeoutSeconds = defaultLaunchTimeoutSeconds
        var i = 0

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "-h", "--help":
                return .success(.help)
            case "--json":
                jsonOutput = true
                i += 1
            case "--wait":
                if explicitWait == false {
                    return .failure(ControlCLIParseError(message: "Specify either --wait or --no-wait, not both.", jsonOutput: wantsJSON))
                }
                explicitWait = true
                i += 1
            case "--no-wait":
                if explicitWait == true {
                    return .failure(ControlCLIParseError(message: "Specify either --wait or --no-wait, not both.", jsonOutput: wantsJSON))
                }
                explicitWait = false
                i += 1
            case "--timeout":
                guard i + 1 < args.count else {
                    return .failure(ControlCLIParseError(message: "--timeout requires a positive number of seconds.", jsonOutput: wantsJSON))
                }
                guard let parsedTimeout = parsePositiveSeconds(args[i + 1]) else {
                    return .failure(ControlCLIParseError(message: "Invalid --timeout value '\(args[i + 1])'.", jsonOutput: wantsJSON))
                }
                timeoutSeconds = ControlSocketConstants.clampTimeout(parsedTimeout)
                i += 2
            default:
                if let value = extractEqualsOption(arg, prefix: "--timeout=") {
                    guard let parsedTimeout = parsePositiveSeconds(value) else {
                        return .failure(ControlCLIParseError(message: "Invalid --timeout value '\(value)'.", jsonOutput: wantsJSON))
                    }
                    timeoutSeconds = ControlSocketConstants.clampTimeout(parsedTimeout)
                    i += 1
                } else if arg.hasPrefix("-") {
                    return .failure(ControlCLIParseError(message: "Unknown option '\(arg)' for 'launch'.", jsonOutput: wantsJSON))
                } else {
                    return .failure(ControlCLIParseError(message: "Unexpected argument '\(arg)' for 'launch'.", jsonOutput: wantsJSON))
                }
            }
        }

        return .success(.launch(
            wait: explicitWait ?? true,
            timeoutSeconds: timeoutSeconds,
            jsonOutput: jsonOutput
        ))
    }

    private static func parseList(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var groupName: String?
        var i = 0

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "-h", "--help":
                return .success(.help)
            case "--json":
                jsonOutput = true
                i += 1
            case "--group":
                guard i + 1 < args.count else {
                    return .failure(ControlCLIParseError(message: "--group requires a group name.", jsonOutput: wantsJSON))
                }
                let value = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else {
                    return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                }
                if groupName != nil {
                    return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                }
                groupName = value
                i += 2
            default:
                if let value = extractEqualsOption(arg, prefix: "--group=") {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                    }
                    if groupName != nil {
                        return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                    }
                    groupName = trimmed
                    i += 1
                } else {
                    return .failure(ControlCLIParseError(message: "Unexpected argument '\(arg)' for 'list'.", jsonOutput: wantsJSON))
                }
            }
        }

        let target = groupName.map(ControlTarget.group)
        return .success(.request(.list(target: target), jsonOutput: jsonOutput))
    }

    private static func parseStatus(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var includeDiagnostics = false
        var groupName: String?
        var positional: String?
        var endOfOptions = false
        var i = 0

        while i < args.count {
            let arg = args[i]
            if !endOfOptions {
                switch arg {
                case "-h", "--help":
                    return .success(.help)
                case "--json":
                    jsonOutput = true
                    i += 1
                    continue
                case "--diagnostics":
                    includeDiagnostics = true
                    i += 1
                    continue
                case "--":
                    endOfOptions = true
                    i += 1
                    continue
                case "--group":
                    guard i + 1 < args.count else {
                        return .failure(ControlCLIParseError(message: "--group requires a group name.", jsonOutput: wantsJSON))
                    }
                    let value = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else {
                        return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                    }
                    if groupName != nil {
                        return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                    }
                    groupName = value
                    i += 2
                    continue
                default:
                    if let value = extractEqualsOption(arg, prefix: "--group=") {
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                        }
                        if groupName != nil {
                            return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                        }
                        groupName = trimmed
                        i += 1
                        continue
                    }
                    if arg.hasPrefix("-") {
                        return .failure(ControlCLIParseError(message: "Unknown option '\(arg)' for 'status'.", jsonOutput: wantsJSON))
                    }
                }
            }

            if positional != nil {
                return .failure(ControlCLIParseError(message: "Unexpected extra target '\(arg)' for 'status'.", jsonOutput: wantsJSON))
            }
            positional = arg
            i += 1
        }

        if groupName != nil, positional != nil {
            return .failure(ControlCLIParseError(message: "Specify either a tunnel target or --group, not both.", jsonOutput: wantsJSON))
        }

        let target: ControlTarget?
        if let groupName {
            target = .group(groupName)
        } else if let positional {
            let trimmed = positional.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(ControlCLIParseError(message: "Tunnel target cannot be empty.", jsonOutput: wantsJSON))
            }
            target = .tunnel(trimmed)
        } else {
            target = nil
        }

        return .success(.request(.status(target: target, includeDiagnostics: includeDiagnostics), jsonOutput: jsonOutput))
    }

    private static func parseConnect(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var wait = false
        var timeoutSeconds = ControlSocketConstants.defaultTimeoutSeconds
        var targetAll = false
        var groupName: String?
        var positional: String?
        var endOfOptions = false
        var i = 0

        while i < args.count {
            let arg = args[i]
            if !endOfOptions {
                switch arg {
                case "-h", "--help":
                    return .success(.help)
                case "--json":
                    jsonOutput = true
                    i += 1
                    continue
                case "--wait":
                    wait = true
                    i += 1
                    continue
                case "--all":
                    targetAll = true
                    i += 1
                    continue
                case "--":
                    endOfOptions = true
                    i += 1
                    continue
                case "--group":
                    guard i + 1 < args.count else {
                        return .failure(ControlCLIParseError(message: "--group requires a group name.", jsonOutput: wantsJSON))
                    }
                    let value = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else {
                        return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                    }
                    if groupName != nil {
                        return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                    }
                    groupName = value
                    i += 2
                    continue
                case "--timeout":
                    guard i + 1 < args.count else {
                        return .failure(ControlCLIParseError(message: "--timeout requires a positive number of seconds.", jsonOutput: wantsJSON))
                    }
                    guard let parsedTimeout = parsePositiveSeconds(args[i + 1]) else {
                        return .failure(ControlCLIParseError(message: "Invalid --timeout value '\(args[i + 1])'.", jsonOutput: wantsJSON))
                    }
                    timeoutSeconds = ControlSocketConstants.clampTimeout(parsedTimeout)
                    i += 2
                    continue
                default:
                    if let value = extractEqualsOption(arg, prefix: "--group=") {
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                        }
                        if groupName != nil {
                            return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                        }
                        groupName = trimmed
                        i += 1
                        continue
                    }
                    if let value = extractEqualsOption(arg, prefix: "--timeout=") {
                        guard let parsedTimeout = parsePositiveSeconds(value) else {
                            return .failure(ControlCLIParseError(message: "Invalid --timeout value '\(value)'.", jsonOutput: wantsJSON))
                        }
                        timeoutSeconds = ControlSocketConstants.clampTimeout(parsedTimeout)
                        i += 1
                        continue
                    }
                    if arg.hasPrefix("-") {
                        return .failure(ControlCLIParseError(message: "Unknown option '\(arg)' for 'connect'.", jsonOutput: wantsJSON))
                    }
                }
            }

            if positional != nil {
                return .failure(ControlCLIParseError(message: "Unexpected extra target '\(arg)' for 'connect'.", jsonOutput: wantsJSON))
            }
            positional = arg
            i += 1
        }

        switch resolveRequiredTarget(
            command: "connect",
            targetAll: targetAll,
            groupName: groupName,
            positional: positional,
            wantsJSON: wantsJSON
        ) {
        case let .success(target):
            return .success(.request(.connect(target: target, wait: wait, timeoutSeconds: timeoutSeconds), jsonOutput: jsonOutput))
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func parseDisconnect(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var targetAll = false
        var groupName: String?
        var positional: String?
        var endOfOptions = false
        var i = 0

        while i < args.count {
            let arg = args[i]
            if !endOfOptions {
                switch arg {
                case "-h", "--help":
                    return .success(.help)
                case "--json":
                    jsonOutput = true
                    i += 1
                    continue
                case "--all":
                    targetAll = true
                    i += 1
                    continue
                case "--":
                    endOfOptions = true
                    i += 1
                    continue
                case "--group":
                    guard i + 1 < args.count else {
                        return .failure(ControlCLIParseError(message: "--group requires a group name.", jsonOutput: wantsJSON))
                    }
                    let value = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else {
                        return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                    }
                    if groupName != nil {
                        return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                    }
                    groupName = value
                    i += 2
                    continue
                default:
                    if let value = extractEqualsOption(arg, prefix: "--group=") {
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            return .failure(ControlCLIParseError(message: "--group cannot be empty.", jsonOutput: wantsJSON))
                        }
                        if groupName != nil {
                            return .failure(ControlCLIParseError(message: "--group may only be specified once.", jsonOutput: wantsJSON))
                        }
                        groupName = trimmed
                        i += 1
                        continue
                    }
                    if arg.hasPrefix("-") {
                        return .failure(ControlCLIParseError(message: "Unknown option '\(arg)' for 'disconnect'.", jsonOutput: wantsJSON))
                    }
                }
            }

            if positional != nil {
                return .failure(ControlCLIParseError(message: "Unexpected extra target '\(arg)' for 'disconnect'.", jsonOutput: wantsJSON))
            }
            positional = arg
            i += 1
        }

        switch resolveRequiredTarget(
            command: "disconnect",
            targetAll: targetAll,
            groupName: groupName,
            positional: positional,
            wantsJSON: wantsJSON
        ) {
        case let .success(target):
            return .success(.request(.disconnect(target: target), jsonOutput: jsonOutput))
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func splitFlagToken(_ arg: String) -> (flag: String, inlineValue: String?) {
        if arg.hasPrefix("--"), let eqIdx = arg.firstIndex(of: "=") {
            return (String(arg[..<eqIdx]), String(arg[arg.index(after: eqIdx)...]))
        }
        if arg.hasPrefix("-L"), arg.count > 2 {
            return ("-L", String(arg.dropFirst(2)))
        }
        if arg.hasPrefix("-D"), arg.count > 2 {
            return ("-D", String(arg.dropFirst(2)))
        }
        return (arg, nil)
    }

    private static func parseAdd(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var dryRun = false
        var name: String?
        var group: String?
        var host: String?
        var user: String?
        var sshPort: Int?
        var sshKeyPath: String?
        var fromSSHCommand: String?
        var explicitForwards: [ControlForwardSpec] = []
        var autoConnect: Bool?
        var autoReconnect: ControlOptionalPatch<Bool> = .unchanged
        var probeQuality: ControlOptionalPatch<Bool> = .unchanged
        var i = 0

        func fail(_ message: String) -> Result<ControlCLICommand, ControlCLIParseError> {
            .failure(ControlCLIParseError(message: message, jsonOutput: wantsJSON))
        }

        func takeValue(inline: String?) -> String? {
            if let inline {
                i += 1
                return inline
            }
            guard i + 1 < args.count else { return nil }
            let val = args[i + 1]
            i += 2
            return val
        }

        while i < args.count {
            let arg = args[i]
            if isForbiddenPasswordOption(arg) {
                return fail(passwordRejectionMessage)
            }
            if isForbiddenRemoteForwardOption(arg) {
                return fail(remoteForwardRejectionMessage)
            }

            let (flag, inlineValue) = splitFlagToken(arg)
            switch flag {
            case "-h" where inlineValue == nil, "--help" where inlineValue == nil:
                return .success(.help)
            case "--json" where inlineValue == nil:
                jsonOutput = true
                i += 1
            case "--dry-run" where inlineValue == nil:
                dryRun = true
                i += 1
            case "--auto-connect" where inlineValue == nil:
                if autoConnect == false {
                    return fail("Specify either --auto-connect or --no-auto-connect, not both.")
                }
                autoConnect = true
                i += 1
            case "--no-auto-connect" where inlineValue == nil:
                if autoConnect == true {
                    return fail("Specify either --auto-connect or --no-auto-connect, not both.")
                }
                autoConnect = false
                i += 1
            case "--name":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--name requires a value.") }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return fail("--name cannot be empty.") }
                guard name == nil else { return fail("--name may only be specified once.") }
                name = trimmed
            case "--group":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--group requires a group name.") }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return fail("--group cannot be empty.") }
                guard group == nil else { return fail("--group may only be specified once.") }
                group = trimmed
            case "--host":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--host requires a hostname or SSH alias.") }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return fail("--host cannot be empty.") }
                guard host == nil else { return fail("--host may only be specified once.") }
                host = trimmed
            case "--user":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--user requires a username.") }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return fail("--user cannot be empty.") }
                guard user == nil else { return fail("--user may only be specified once.") }
                user = trimmed
            case "--ssh-port":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--ssh-port requires a port between 1 and 65535.") }
                guard let parsed = parsePortNumber(raw) else {
                    return fail("Invalid --ssh-port value '\(raw)'; expected an integer between 1 and 65535.")
                }
                guard sshPort == nil else { return fail("--ssh-port may only be specified once.") }
                sshPort = parsed
            case "--key":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--key requires a file path.") }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return fail("--key cannot be empty.") }
                guard sshKeyPath == nil else { return fail("--key may only be specified once.") }
                sshKeyPath = trimmed
            case "--from-ssh":
                guard let raw = takeValue(inline: inlineValue) else { return fail("--from-ssh requires an ssh command string.") }
                guard fromSSHCommand == nil else { return fail("--from-ssh may only be specified once.") }
                fromSSHCommand = raw
            case "-L", "--local":
                guard let spec = takeValue(inline: inlineValue) else { return fail("\(flag) requires a local forward specification.") }
                switch parseLocalForwardSpec(spec, wantsJSON: wantsJSON) {
                case let .success(parsed): explicitForwards.append(parsed)
                case let .failure(err): return .failure(err)
                }
            case "-D", "--dynamic":
                guard let spec = takeValue(inline: inlineValue) else { return fail("\(flag) requires a dynamic forward port.") }
                switch parseDynamicForwardSpec(spec, wantsJSON: wantsJSON) {
                case let .success(parsed): explicitForwards.append(parsed)
                case let .failure(err): return .failure(err)
                }
            case "--auto-reconnect":
                guard let raw = takeValue(inline: inlineValue) else {
                    return fail("--auto-reconnect requires inherit, on, or off.")
                }
                guard let parsed = parseTriState(raw) else {
                    return fail("Invalid --auto-reconnect value '\(raw)'; expected inherit, on, or off.")
                }
                guard !autoReconnect.isChanged else { return fail("--auto-reconnect may only be specified once.") }
                autoReconnect = parsed
            case "--probe-quality":
                guard let raw = takeValue(inline: inlineValue) else {
                    return fail("--probe-quality requires inherit, on, or off.")
                }
                guard let parsed = parseTriState(raw) else {
                    return fail("Invalid --probe-quality value '\(raw)'; expected inherit, on, or off.")
                }
                guard !probeQuality.isChanged else { return fail("--probe-quality may only be specified once.") }
                probeQuality = parsed
            default:
                if arg.hasPrefix("-") {
                    return fail("Unknown option '\(arg)' for 'add'.")
                }
                return fail("Unexpected positional argument '\(arg)' for 'add'.")
            }
        }

        var imported: ParsedSSHImport?
        if let fromSSHCommand {
            switch SSHConfigImporter.parseCommand(fromSSHCommand) {
            case let .success(parsed):
                imported = parsed
            case let .failure(error):
                return fail(describeSSHImportError(error, context: "--from-ssh"))
            }
        }

        let resolvedHost = host ?? imported?.host ?? ""
        guard !resolvedHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fail("'add' requires --host <host> or --from-ssh <cmd>.")
        }

        let importedForwards = imported?.rules.compactMap(ControlForwardSpec.from) ?? []
        let allForwards = importedForwards + explicitForwards
        guard !allForwards.isEmpty else {
            return fail("'add' requires at least one -L/--local, -D/--dynamic, or --from-ssh forwarding rule.")
        }

        let spec = ControlTunnelCreateSpec(
            name: name ?? "",
            group: group ?? "",
            host: resolvedHost,
            sshPort: sshPort ?? imported?.sshPort,
            user: user ?? imported?.user ?? "",
            sshKeyPath: sshKeyPath ?? imported?.sshKeyPath ?? "",
            forwards: allForwards,
            enabled: autoConnect ?? false,
            autoReconnect: autoReconnect.applied(to: nil),
            probeConnectionQuality: probeQuality.applied(to: nil)
        )
        return .success(.request(.add(spec: spec, dryRun: dryRun), jsonOutput: jsonOutput))
    }

    private static func parseUpdate(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var dryRun = false
        var positional: String?
        var endOfOptions = false
        var patch = ControlTunnelUpdatePatch()
        var explicitForwards: [ControlForwardSpec] = []
        var groupSet = false
        var groupCleared = false
        var userSet = false
        var userCleared = false
        var sshPortSet = false
        var sshPortCleared = false
        var keySet = false
        var keyCleared = false
        var autoConnect: Bool?
        var i = 0

        func fail(_ message: String) -> Result<ControlCLICommand, ControlCLIParseError> {
            .failure(ControlCLIParseError(message: message, jsonOutput: wantsJSON))
        }

        func takeValue(inline: String?) -> String? {
            if let inline {
                i += 1
                return inline
            }
            guard i + 1 < args.count else { return nil }
            let val = args[i + 1]
            i += 2
            return val
        }

        while i < args.count {
            let arg = args[i]
            if !endOfOptions {
                if isForbiddenPasswordOption(arg) {
                    return fail(passwordRejectionMessage)
                }
                if isForbiddenRemoteForwardOption(arg) {
                    return fail(remoteForwardRejectionMessage)
                }

                let (flag, inlineValue) = splitFlagToken(arg)
                switch flag {
                case "-h" where inlineValue == nil, "--help" where inlineValue == nil:
                    return .success(.help)
                case "--" where inlineValue == nil:
                    endOfOptions = true
                    i += 1
                    continue
                case "--all" where inlineValue == nil:
                    return fail("'update' only supports a single tunnel target; --all is not allowed.")
                case "--json" where inlineValue == nil:
                    jsonOutput = true
                    i += 1
                    continue
                case "--dry-run" where inlineValue == nil:
                    dryRun = true
                    i += 1
                    continue
                case "--auto-connect" where inlineValue == nil:
                    if autoConnect == false {
                        return fail("Specify either --auto-connect or --no-auto-connect, not both.")
                    }
                    autoConnect = true
                    patch.enabled = true
                    i += 1
                    continue
                case "--no-auto-connect" where inlineValue == nil:
                    if autoConnect == true {
                        return fail("Specify either --auto-connect or --no-auto-connect, not both.")
                    }
                    autoConnect = false
                    patch.enabled = false
                    i += 1
                    continue
                case "--name":
                    guard let raw = takeValue(inline: inlineValue) else { return fail("--name requires a value.") }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return fail("--name cannot be empty.") }
                    guard patch.name == nil else { return fail("--name may only be specified once.") }
                    patch.name = trimmed
                    continue
                case "--group":
                    guard !groupCleared else { return fail("Specify either --group or --clear-group, not both.") }
                    guard let raw = takeValue(inline: inlineValue) else { return fail("--group requires a group name.") }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return fail("--group cannot be empty; use --clear-group to unset.") }
                    guard !groupSet else { return fail("--group may only be specified once.") }
                    groupSet = true
                    patch.group = trimmed
                    continue
                case "--clear-group" where inlineValue == nil:
                    guard !groupSet else { return fail("Specify either --group or --clear-group, not both.") }
                    groupCleared = true
                    patch.group = ""
                    i += 1
                    continue
                case "--host":
                    guard let raw = takeValue(inline: inlineValue) else { return fail("--host requires a hostname or SSH alias.") }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return fail("--host cannot be empty.") }
                    guard patch.host == nil else { return fail("--host may only be specified once.") }
                    patch.host = trimmed
                    continue
                case "--user":
                    guard !userCleared else { return fail("Specify either --user or --clear-user, not both.") }
                    guard let raw = takeValue(inline: inlineValue) else { return fail("--user requires a username.") }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return fail("--user cannot be empty; use --clear-user to unset.") }
                    guard !userSet else { return fail("--user may only be specified once.") }
                    userSet = true
                    patch.user = trimmed
                    continue
                case "--clear-user" where inlineValue == nil:
                    guard !userSet else { return fail("Specify either --user or --clear-user, not both.") }
                    userCleared = true
                    patch.user = ""
                    i += 1
                    continue
                case "--ssh-port":
                    guard !sshPortCleared else { return fail("Specify either --ssh-port or --clear-ssh-port, not both.") }
                    guard let raw = takeValue(inline: inlineValue) else { return fail("--ssh-port requires a port between 1 and 65535.") }
                    guard let parsed = parsePortNumber(raw) else {
                        return fail("Invalid --ssh-port value '\(raw)'; expected an integer between 1 and 65535.")
                    }
                    guard !sshPortSet else { return fail("--ssh-port may only be specified once.") }
                    sshPortSet = true
                    patch.sshPort = .set(parsed)
                    continue
                case "--clear-ssh-port" where inlineValue == nil:
                    guard !sshPortSet else { return fail("Specify either --ssh-port or --clear-ssh-port, not both.") }
                    sshPortCleared = true
                    patch.sshPort = .clear
                    i += 1
                    continue
                case "--key":
                    guard !keyCleared else { return fail("Specify either --key or --clear-key, not both.") }
                    guard let raw = takeValue(inline: inlineValue) else { return fail("--key requires a file path.") }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return fail("--key cannot be empty; use --clear-key to unset.") }
                    guard !keySet else { return fail("--key may only be specified once.") }
                    keySet = true
                    patch.sshKeyPath = trimmed
                    continue
                case "--clear-key" where inlineValue == nil:
                    guard !keySet else { return fail("Specify either --key or --clear-key, not both.") }
                    keyCleared = true
                    patch.sshKeyPath = ""
                    i += 1
                    continue
                case "-L", "--local":
                    guard let spec = takeValue(inline: inlineValue) else { return fail("\(flag) requires a local forward specification.") }
                    switch parseLocalForwardSpec(spec, wantsJSON: wantsJSON) {
                    case let .success(parsed): explicitForwards.append(parsed)
                    case let .failure(err): return .failure(err)
                    }
                    continue
                case "-D", "--dynamic":
                    guard let spec = takeValue(inline: inlineValue) else { return fail("\(flag) requires a dynamic forward port.") }
                    switch parseDynamicForwardSpec(spec, wantsJSON: wantsJSON) {
                    case let .success(parsed): explicitForwards.append(parsed)
                    case let .failure(err): return .failure(err)
                    }
                    continue
                case "--auto-reconnect":
                    guard let raw = takeValue(inline: inlineValue) else {
                        return fail("--auto-reconnect requires inherit, on, or off.")
                    }
                    guard let parsed = parseTriState(raw) else {
                        return fail("Invalid --auto-reconnect value '\(raw)'; expected inherit, on, or off.")
                    }
                    guard !patch.autoReconnect.isChanged else { return fail("--auto-reconnect may only be specified once.") }
                    patch.autoReconnect = parsed
                    continue
                case "--probe-quality":
                    guard let raw = takeValue(inline: inlineValue) else {
                        return fail("--probe-quality requires inherit, on, or off.")
                    }
                    guard let parsed = parseTriState(raw) else {
                        return fail("Invalid --probe-quality value '\(raw)'; expected inherit, on, or off.")
                    }
                    guard !patch.probeConnectionQuality.isChanged else { return fail("--probe-quality may only be specified once.") }
                    patch.probeConnectionQuality = parsed
                    continue
                default:
                    if arg.hasPrefix("-") {
                        return fail("Unknown option '\(arg)' for 'update'.")
                    }
                }
            }

            if positional != nil {
                return fail("Unexpected extra target '\(arg)' for 'update'.")
            }
            positional = arg
            i += 1
        }

        if !explicitForwards.isEmpty {
            patch.forwards = explicitForwards
        }

        guard let rawTarget = positional?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty else {
            return fail("'update' requires a tunnel <name|uuid>.")
        }
        guard !patch.isEmpty else {
            return fail("'update' requires at least one field option to modify.")
        }

        return .success(.request(.update(target: .tunnel(rawTarget), patch: patch, dryRun: dryRun), jsonOutput: jsonOutput))
    }

    private static func parseDelete(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var dryRun = false
        var positional: String?
        var endOfOptions = false
        var i = 0

        func fail(_ message: String) -> Result<ControlCLICommand, ControlCLIParseError> {
            .failure(ControlCLIParseError(message: message, jsonOutput: wantsJSON))
        }

        while i < args.count {
            let arg = args[i]
            if !endOfOptions {
                switch arg {
                case "-h", "--help":
                    return .success(.help)
                case "--":
                    endOfOptions = true
                    i += 1
                    continue
                case "--json":
                    jsonOutput = true
                    i += 1
                    continue
                case "--dry-run":
                    dryRun = true
                    i += 1
                    continue
                case "--all", "--group":
                    return fail("'delete' only supports a single tunnel target; --all and --group are not allowed.")
                default:
                    if arg.hasPrefix("--group=") {
                        return fail("'delete' only supports a single tunnel target; --all and --group are not allowed.")
                    }
                    if arg.hasPrefix("-") {
                        return fail("Unknown option '\(arg)' for 'delete'.")
                    }
                }
            }

            if positional != nil {
                return fail("Unexpected extra target '\(arg)' for 'delete'.")
            }
            positional = arg
            i += 1
        }

        guard let rawTarget = positional?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty else {
            return fail("'delete' requires a tunnel <name|uuid>.")
        }

        return .success(.request(.delete(target: .tunnel(rawTarget), dryRun: dryRun), jsonOutput: jsonOutput))
    }

    private static func parseSkill(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        guard let sub = args.first else {
            return .success(.skillHelp)
        }
        let rest = Array(args.dropFirst())
        let wantsJSON = args.contains("--json")

        switch sub {
        case "help", "--help", "-h":
            return .success(.skillHelp)
        case "show":
            return parseSkillShow(rest)
        case "install":
            return parseSkillInstall(rest)
        default:
            return .failure(
                ControlCLIParseError(
                    message: "Unknown 'skill' subcommand '\(sub)'. Run 'tunnelbar skill --help' for usage.",
                    jsonOutput: wantsJSON
                )
            )
        }
    }

    private static func parseSkillShow(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false

        for arg in args {
            switch arg {
            case "-h", "--help":
                return .success(.skillHelp)
            case "--json":
                jsonOutput = true
            default:
                if arg.hasPrefix("-") {
                    return .failure(ControlCLIParseError(message: "Unknown option '\(arg)' for 'skill show'.", jsonOutput: wantsJSON))
                }
                return .failure(ControlCLIParseError(message: "Unexpected argument '\(arg)' for 'skill show'.", jsonOutput: wantsJSON))
            }
        }

        return .success(.skillShow(jsonOutput: jsonOutput))
    }

    private static func parseSkillInstall(_ args: [String]) -> Result<ControlCLICommand, ControlCLIParseError> {
        let wantsJSON = args.contains("--json")
        var jsonOutput = false
        var dryRun = false
        var skillDirs: [String] = []
        var i = 0

        func fail(_ message: String) -> Result<ControlCLICommand, ControlCLIParseError> {
            .failure(ControlCLIParseError(message: message, jsonOutput: wantsJSON))
        }

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "-h", "--help":
                return .success(.skillHelp)
            case "--json":
                jsonOutput = true
                i += 1
            case "--dry-run":
                dryRun = true
                i += 1
            case "--skill-dir":
                guard i + 1 < args.count else {
                    return fail("--skill-dir requires a directory path.")
                }
                let raw = args[i + 1]
                guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return fail("--skill-dir cannot be empty.")
                }
                skillDirs.append(raw)
                i += 2
            default:
                if let raw = extractEqualsOption(arg, prefix: "--skill-dir=") {
                    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return fail("--skill-dir cannot be empty.")
                    }
                    skillDirs.append(raw)
                    i += 1
                } else if arg.hasPrefix("-") {
                    return fail("Unknown option '\(arg)' for 'skill install'.")
                } else {
                    return fail("Unexpected argument '\(arg)' for 'skill install'.")
                }
            }
        }

        return .success(.skillInstall(skillDirs: skillDirs, dryRun: dryRun, jsonOutput: jsonOutput))
    }

    private static func isForbiddenPasswordOption(_ arg: String) -> Bool {
        arg == "--password"
            || arg.hasPrefix("--password=")
            || arg == "--passwd"
            || arg.hasPrefix("--passwd=")
    }

    private static func isForbiddenRemoteForwardOption(_ arg: String) -> Bool {
        arg == "-R"
            || (arg.hasPrefix("-R") && arg.count > 2)
            || arg == "--remote"
            || arg.hasPrefix("--remote=")
    }

    private static func parseLocalForwardSpec(_ spec: String, wantsJSON: Bool) -> Result<ControlForwardSpec, ControlCLIParseError> {
        switch SSHConfigImporter.parseLocalForwardFlag(spec) {
        case let .success(rule):
            guard let forward = ControlForwardSpec.from(rule) else {
                return .failure(ControlCLIParseError(message: remoteForwardRejectionMessage, jsonOutput: wantsJSON))
            }
            return .success(forward)
        case let .failure(error):
            return .failure(ControlCLIParseError(
                message: describeSSHImportError(error, context: "-L/--local"),
                jsonOutput: wantsJSON
            ))
        }
    }

    private static func parseDynamicForwardSpec(_ spec: String, wantsJSON: Bool) -> Result<ControlForwardSpec, ControlCLIParseError> {
        switch SSHConfigImporter.parseDynamicForwardFlag(spec) {
        case let .success(rule):
            guard let forward = ControlForwardSpec.from(rule) else {
                return .failure(ControlCLIParseError(message: remoteForwardRejectionMessage, jsonOutput: wantsJSON))
            }
            return .success(forward)
        case let .failure(error):
            return .failure(ControlCLIParseError(
                message: describeSSHImportError(error, context: "-D/--dynamic"),
                jsonOutput: wantsJSON
            ))
        }
    }

    private static func describeSSHImportError(_ error: SSHImportError, context: String) -> String {
        switch error {
        case .emptyInput:
            "\(context) cannot be empty."
        case .unterminatedQuote:
            "\(context) contains an unterminated quote."
        case .remoteForwardUnsupported:
            remoteForwardRejectionMessage
        case .missingHost:
            "\(context) is missing a destination SSH host."
        case .missingForwards:
            "\(context) must include at least one -L or -D forwarding rule."
        case let .invalidForwardSpec(spec):
            "Invalid forward specification '\(spec)'."
        case let .invalidPort(raw):
            "Invalid port '\(raw)'; expected an integer between 1 and 65535."
        case .invalidTargetSyntax:
            "\(context) contains invalid SSH target or option syntax."
        case let .missingOptionArgument(flag):
            "\(context) is missing an argument for '\(flag)'."
        }
    }

    private static func parsePortNumber(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(trimmed),
              (1...65_535).contains(port)
        else { return nil }
        return port
    }

    private static func parseTriState(_ raw: String) -> ControlOptionalPatch<Bool>? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "inherit": .clear
        case "on": .set(true)
        case "off": .set(false)
        default: nil
        }
    }

    private static func resolveRequiredTarget(
        command: String,
        targetAll: Bool,
        groupName: String?,
        positional: String?,
        wantsJSON: Bool
    ) -> Result<ControlTarget, ControlCLIParseError> {
        let count = (targetAll ? 1 : 0) + (groupName != nil ? 1 : 0) + (positional != nil ? 1 : 0)
        if count == 0 {
            return .failure(
                ControlCLIParseError(
                    message: "'\(command)' requires <name|uuid>, --group <name>, or --all.",
                    jsonOutput: wantsJSON
                )
            )
        }
        if count > 1 {
            return .failure(
                ControlCLIParseError(
                    message: "Specify only one of <name|uuid>, --group <name>, or --all for '\(command)'.",
                    jsonOutput: wantsJSON
                )
            )
        }
        if targetAll { return .success(.all) }
        if let groupName { return .success(.group(groupName)) }
        let trimmed = (positional ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(ControlCLIParseError(message: "Tunnel target cannot be empty.", jsonOutput: wantsJSON))
        }
        return .success(.tunnel(trimmed))
    }

    private static func extractEqualsOption(_ arg: String, prefix: String) -> String? {
        guard arg.hasPrefix(prefix) else { return nil }
        return String(arg.dropFirst(prefix.count))
    }

    private static func parsePositiveSeconds(_ raw: String) -> Double? {
        guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite,
              value > 0
        else { return nil }
        return value
    }

    private static func renderTable(_ tunnels: [ControlTunnelStatus]) -> String {
        let showGroup = tunnels.contains { !$0.group.isEmpty }
        let headers = showGroup
            ? ["NAME", "GROUP", "STATE", "HOST", "FORWARDS"]
            : ["NAME", "STATE", "HOST", "FORWARDS"]

        let rows: [[String]] = tunnels.map { tunnel in
            let displayName = tunnel.name.isEmpty ? String(tunnel.id.prefix(8)) : tunnel.name
            let forwardsText = tunnel.forwards.map { forward -> String in
                if forward.kind == "dynamic" {
                    return "SOCKS5 \(forward.bind)"
                }
                if let target = forward.target {
                    return "\(forward.bind) -> \(target)"
                }
                return forward.bind
            }.joined(separator: ", ")

            if showGroup {
                return [displayName, tunnel.group.isEmpty ? "-" : tunnel.group, tunnel.state, tunnel.host, forwardsText]
            }
            return [displayName, tunnel.state, tunnel.host, forwardsText]
        }

        var widths = headers.map(\.count)
        for row in rows {
            for (index, cell) in row.enumerated() where index < widths.count {
                widths[index] = max(widths[index], cell.count)
            }
        }

        func formatRow(_ cells: [String]) -> String {
            cells.enumerated().map { index, cell in
                if index == cells.count - 1 { return cell }
                let pad = max(0, widths[index] - cell.count)
                return cell + String(repeating: " ", count: pad)
            }.joined(separator: "  ")
        }

        var lines: [String] = [formatRow(headers)]
        for (index, row) in rows.enumerated() {
            lines.append(formatRow(row))
            let tunnel = tunnels[index]
            if let failure = tunnel.failure {
                lines.append("  failure: \(failure.message)")
            }
            if let warning = tunnel.warning {
                lines.append("  warning: \(warning)")
            }
            if let quality = tunnel.linkQuality {
                lines.append("  link: \(formatLinkQuality(quality))")
            }
            if let stderrLines = tunnel.recentStderr, !stderrLines.isEmpty {
                lines.append("  stderr:")
                for stderrLine in stderrLines {
                    lines.append("    \(stderrLine)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatLinkQuality(_ quality: ControlLinkQualitySummary) -> String {
        let lossText = formatMetric(quality.packetLossPercent)
        if let rtt = quality.rttMs {
            let rttText = formatMetric(rtt)
            if let jitter = quality.jitterMs {
                return "\(quality.grade) \(rttText) ms (jitter ±\(formatMetric(jitter)) ms, loss \(lossText)%)"
            }
            return "\(quality.grade) \(rttText) ms (loss \(lossText)%)"
        }
        return "\(quality.grade) (loss \(lossText)%)"
    }

    private static func formatMetric(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
