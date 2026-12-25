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
            effectiveReadTimeout = max(1.0, readTimeoutSeconds)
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
    static let usageText = """
    Usage:
      tunnelbar list [--group <name>] [--json]
      tunnelbar status [<name|uuid>] [--group <name>] [--json]
      tunnelbar connect <name|uuid> [--wait] [--timeout <sec>] [--json]
      tunnelbar connect --group <name> [--wait] [--timeout <sec>] [--json]
      tunnelbar connect --all [--wait] [--timeout <sec>] [--json]
      tunnelbar disconnect <name|uuid> [--json]
      tunnelbar disconnect --group <name> [--json]
      tunnelbar disconnect --all [--json]
      tunnelbar --version
      tunnelbar --help

    Options:
      --group <name>     Target all tunnels in the named group
      --all              Target all configured tunnels
      --wait             Wait until targeted tunnels reach connected or failed state
      --timeout <sec>    Wait timeout in seconds (1-60, default 15; used with --wait)
      --json             Emit deterministic single-line JSON output

    Exit codes:
      0  Command succeeded
      1  Tunnel failure, timeout, not found, ambiguous target, or unauthorized
      2  TunnelBar is not running or CLI arguments are invalid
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
        case "list":
            return parseList(rest)
        case "status":
            return parseStatus(rest)
        case "connect":
            return parseConnect(rest)
        case "disconnect":
            return parseDisconnect(rest)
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
        case .notFound, .ambiguousTarget, .timeout, .tunnelFailed, .unauthorized, .none:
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
            stdout = renderTable(response.tunnels)
        } else if response.ok {
            stdout = (response.message ?? "No tunnels configured.") + "\n"
        }

        if !response.ok {
            let errorMessage = response.message ?? response.error?.rawValue ?? "Command failed."
            stderr = "Error: \(errorMessage)\n"
        }
        return (stdout, stderr)
    }

    static func execute(
        arguments: [String],
        socketURL: URL = ControlSocketConstants.defaultSocketURL,
        versionProvider: () -> String = { AppIdentity.appVersionString }
    ) -> ControlCLIOutput? {
        guard let parsed = parse(arguments: arguments) else {
            return nil
        }

        switch parsed {
        case .success(.help):
            return ControlCLIOutput(exitCode: 0, stdout: usageText + "\n", stderr: "")

        case .success(.version):
            return ControlCLIOutput(exitCode: 0, stdout: "TunnelBar \(versionProvider())\n", stderr: "")

        case let .failure(error):
            if error.jsonOutput {
                let response = ControlResponse.failure(.invalidRequest, message: error.message)
                return ControlCLIOutput(exitCode: 2, stdout: formatJSON(response), stderr: "")
            }
            return ControlCLIOutput(exitCode: 2, stdout: "", stderr: "Error: \(error.message)\n")

        case let .success(.request(request, jsonOutput)):
            let client = ControlSocketClient(socketURL: socketURL)
            let response = client.send(request)
            let code = exitCode(for: response)
            if jsonOutput {
                return ControlCLIOutput(exitCode: code, stdout: formatJSON(response), stderr: "")
            }
            let rendered = formatHuman(response)
            return ControlCLIOutput(exitCode: code, stdout: rendered.stdout, stderr: rendered.stderr)
        }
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

        return .success(.request(.status(target: target), jsonOutput: jsonOutput))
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
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
