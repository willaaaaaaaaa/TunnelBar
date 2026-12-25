import Darwin
import Foundation

enum ControlSocketConstants: Sendable {
    static let maxFrameBytes = 16_384
    static let maxClientResponseBytes = 1_048_576
    static let defaultTimeoutSeconds: Double = 15.0
    static let minTimeoutSeconds: Double = 1.0
    static let maxTimeoutSeconds: Double = 60.0
    static let socketFilename = "control.sock"
    static let serverReadTimeoutSeconds: Double = 5.0
    static let serverWriteTimeoutSeconds: Double = 5.0
    static let maxConcurrentConnections = 32

    static var defaultSocketURL: URL {
        ConfigFileIO.defaultDirectoryURL.appendingPathComponent(socketFilename, isDirectory: false)
    }

    static func clampTimeout(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultTimeoutSeconds }
        return min(max(seconds, minTimeoutSeconds), maxTimeoutSeconds)
    }
}

enum ControlSocketError: Error, Equatable, Sendable {
    case socketPathTooLong(String)
    case insecureSocketPath(String)
    case socketAlreadyActive(String)
    case posix(operation: String, code: Int32)

    var localizedDescription: String {
        switch self {
        case let .socketPathTooLong(path):
            "Control socket path exceeds Unix domain socket limit: \(path)"
        case let .insecureSocketPath(path):
            "Refusing to replace non-socket or foreign path: \(path)"
        case let .socketAlreadyActive(path):
            "Control socket is already actively served: \(path)"
        case let .posix(operation, code):
            "\(operation) failed: \(String(cString: strerror(code))) (errno \(code))"
        }
    }
}

enum ControlTarget: Equatable, Sendable {
    case all
    case tunnel(String)
    case group(String)
}

extension ControlTarget: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "all":
            self = .all
        case "tunnel":
            let value = try container.decode(String.self, forKey: .value)
            self = .tunnel(value)
        case "group":
            let value = try container.decode(String.self, forKey: .value)
            self = .group(value)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unsupported control target kind: \(kind)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .all:
            try container.encode("all", forKey: .kind)
        case let .tunnel(value):
            try container.encode("tunnel", forKey: .kind)
            try container.encode(value, forKey: .value)
        case let .group(value):
            try container.encode("group", forKey: .kind)
            try container.encode(value, forKey: .value)
        }
    }
}

enum ControlRequest: Equatable, Sendable {
    case list(target: ControlTarget?)
    case status(target: ControlTarget?)
    case connect(target: ControlTarget, wait: Bool, timeoutSeconds: Double)
    case disconnect(target: ControlTarget)
}

extension ControlRequest: Codable {
    private enum CodingKeys: String, CodingKey {
        case command, target, wait, timeoutSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let command = try container.decode(String.self, forKey: .command)
        switch command {
        case "list":
            let target = try container.decodeIfPresent(ControlTarget.self, forKey: .target)
            self = .list(target: target)
        case "status":
            let target = try container.decodeIfPresent(ControlTarget.self, forKey: .target)
            self = .status(target: target)
        case "connect":
            let target = try container.decode(ControlTarget.self, forKey: .target)
            let wait = try container.decodeIfPresent(Bool.self, forKey: .wait) ?? false
            let rawTimeout = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds)
                ?? ControlSocketConstants.defaultTimeoutSeconds
            self = .connect(
                target: target,
                wait: wait,
                timeoutSeconds: ControlSocketConstants.clampTimeout(rawTimeout)
            )
        case "disconnect":
            let target = try container.decode(ControlTarget.self, forKey: .target)
            self = .disconnect(target: target)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .command,
                in: container,
                debugDescription: "Unsupported control command: \(command)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .list(target):
            try container.encode("list", forKey: .command)
            try container.encodeIfPresent(target, forKey: .target)
        case let .status(target):
            try container.encode("status", forKey: .command)
            try container.encodeIfPresent(target, forKey: .target)
        case let .connect(target, wait, timeoutSeconds):
            try container.encode("connect", forKey: .command)
            try container.encode(target, forKey: .target)
            try container.encode(wait, forKey: .wait)
            try container.encode(ControlSocketConstants.clampTimeout(timeoutSeconds), forKey: .timeoutSeconds)
        case let .disconnect(target):
            try container.encode("disconnect", forKey: .command)
            try container.encode(target, forKey: .target)
        }
    }
}

enum ControlErrorCode: String, Codable, Equatable, Sendable {
    case appNotRunning = "app_not_running"
    case notFound = "not_found"
    case ambiguousTarget = "ambiguous_target"
    case timeout = "timeout"
    case invalidRequest = "invalid_request"
    case tunnelFailed = "tunnel_failed"
    case unauthorized = "unauthorized"
}

struct ControlForwardSummary: Codable, Equatable, Sendable {
    let kind: String
    let bind: String
    let target: String?
    let endpoint: String?

    static func from(_ rule: ForwardRule) -> ControlForwardSummary? {
        switch rule.kind {
        case let .local(localPort, _, remotePort):
            let bind = "127.0.0.1:\(localPort)"
            let target = "\(rule.bracketedRemoteBindAddress):\(remotePort)"
            return ControlForwardSummary(
                kind: "local",
                bind: bind,
                target: target,
                endpoint: rule.localEndpointURL?.absoluteString
            )
        case let .dynamic(localPort):
            let bind = "127.0.0.1:\(localPort)"
            return ControlForwardSummary(
                kind: "dynamic",
                bind: bind,
                target: nil,
                endpoint: rule.localEndpointURL?.absoluteString
            )
        case .remote:
            return nil
        }
    }
}

struct ControlFailureDetail: Codable, Equatable, Sendable {
    let code: String
    let message: String
    let port: Int?
    let ownerPID: Int32?
    let ownerProcess: String?

    init(
        code: String,
        message: String,
        port: Int? = nil,
        ownerPID: Int32? = nil,
        ownerProcess: String? = nil
    ) {
        self.code = code
        self.message = message
        self.port = port
        self.ownerPID = ownerPID
        self.ownerProcess = ownerProcess
    }

    static func from(_ failure: TunnelFailure) -> ControlFailureDetail {
        switch failure {
        case let .invalidConfiguration(reason):
            switch reason {
            case .emptyHost:
                return ControlFailureDetail(code: "invalid_configuration", message: "SSH host cannot be empty.")
            case .emptyPorts:
                return ControlFailureDetail(code: "invalid_configuration", message: "Local and remote ports are required.")
            case .emptyRules:
                return ControlFailureDetail(code: "invalid_configuration", message: "At least one forwarding rule is required.")
            case .unsupportedForwardType:
                return ControlFailureDetail(code: "invalid_configuration", message: "Remote forwarding (-R) is not supported.")
            case .invalidCharactersInTarget:
                return ControlFailureDetail(code: "invalid_configuration", message: "SSH host, user, or remote bind address contains invalid characters.")
            case .emptyPassword:
                return ControlFailureDetail(code: "invalid_configuration", message: "Password authentication requires a saved password.")
            case let .invalidPort(port):
                return ControlFailureDetail(code: "invalid_configuration", message: "Port \(port) must be between 1 and 65535.", port: port)
            case let .duplicateLocalPort(port, otherTunnelName):
                let owner = otherTunnelName.isEmpty ? "another tunnel" : otherTunnelName
                return ControlFailureDetail(
                    code: "invalid_configuration",
                    message: "Local port \(port) conflicts with \(owner).",
                    port: port
                )
            case let .missingIdentityFile(path):
                return ControlFailureDetail(code: "invalid_configuration", message: "SSH identity file not found: \(path)")
            }
        case let .localPortInUse(port, pid, processName):
            let message: String
            if let pid, let processName, !processName.isEmpty {
                message = "Local port \(port) is already in use by \(processName) (PID \(pid))."
            } else if let pid {
                message = "Local port \(port) is already in use by PID \(pid)."
            } else {
                message = "Local port \(port) is already in use."
            }
            return ControlFailureDetail(
                code: "local_port_in_use",
                message: message,
                port: port,
                ownerPID: pid,
                ownerProcess: processName
            )
        case let .sshConfigForwardConflict(port):
            return ControlFailureDetail(
                code: "ssh_config_forward_conflict",
                message: "Local port \(port) conflicts with a LocalForward or DynamicForward rule in ~/.ssh/config.",
                port: port
            )
        case let .sshConfigError(detail):
            return ControlFailureDetail(
                code: "ssh_config_error",
                message: detail.isEmpty ? "SSH configuration error." : "SSH configuration error: \(detail)"
            )
        case let .authenticationFailed(detail):
            return ControlFailureDetail(
                code: "authentication_failed",
                message: detail.isEmpty ? "SSH authentication failed." : "SSH authentication failed: \(detail)"
            )
        case let .hostKeyVerificationFailed(detail):
            return ControlFailureDetail(
                code: "host_key_verification_failed",
                message: detail.isEmpty ? "SSH host key verification failed." : "SSH host key verification failed: \(detail)"
            )
        case .sshDetached:
            return ControlFailureDetail(
                code: "ssh_detached",
                message: "SSH exited cleanly without keeping the foreground tunnel open."
            )
        case let .connectionRefusedOrUnreachable(detail):
            return ControlFailureDetail(
                code: "connection_unreachable",
                message: detail.isEmpty ? "SSH host is unreachable or refused the connection." : "SSH host unreachable: \(detail)"
            )
        case let .connectionTimedOut(seconds):
            return ControlFailureDetail(
                code: "connection_timed_out",
                message: "Connection timed out after \(seconds)s."
            )
        case let .connectionDropped(code, stderrTail):
            return ControlFailureDetail(
                code: "connection_dropped",
                message: stderrTail.isEmpty
                    ? "SSH exited unexpectedly with status \(code)."
                    : "SSH exited with status \(code): \(stderrTail)"
            )
        case let .reconnectExhausted(attempts, lastDetail):
            let message = (lastDetail?.isEmpty == false)
                ? "Reconnection failed after \(attempts) attempts: \(lastDetail!)"
                : "Reconnection failed after \(attempts) attempts."
            return ControlFailureDetail(code: "reconnect_exhausted", message: message)
        }
    }
}

struct ControlTunnelStatus: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let group: String
    let host: String
    let state: String
    let pid: Int32?
    let connectedAt: String?
    let forwards: [ControlForwardSummary]
    let failure: ControlFailureDetail?
    let warning: String?

    @MainActor
    static func from(_ item: TunnelItem) -> ControlTunnelStatus {
        let stateName: String
        let pid: Int32?
        let connectedAt: String?
        let failure: ControlFailureDetail?

        switch item.state {
        case .disconnected:
            stateName = "disconnected"
            pid = nil
            connectedAt = nil
            failure = nil
        case let .connecting(activePID, _):
            stateName = "connecting"
            pid = activePID
            connectedAt = nil
            failure = nil
        case let .connected(activePID, date):
            stateName = "connected"
            pid = activePID
            connectedAt = Self.formatISO8601UTC(date)
            failure = nil
        case let .disconnecting(activePID):
            stateName = "disconnecting"
            pid = activePID
            connectedAt = nil
            failure = nil
        case let .reconnecting(_, _, _, _, lastFailure):
            stateName = "reconnecting"
            pid = nil
            connectedAt = nil
            failure = lastFailure.map(ControlFailureDetail.from)
        case let .failed(tunnelFailure):
            stateName = "failed"
            pid = nil
            connectedAt = nil
            failure = ControlFailureDetail.from(tunnelFailure)
        }

        let warningText: String? = item.warning.map { warning in
            switch warning {
            case let .remoteTargetRefused(remoteHost, remotePort, _):
                return "Remote target \(remoteHost):\(remotePort) refused forwarded connections."
            case let .portShadowed(port, processName, shadowPID, listenAddress):
                let owner = processName.flatMap { $0.isEmpty ? nil : $0 } ?? "another process"
                let pidSuffix = shadowPID.map { " (PID \($0))" } ?? ""
                return "Local port \(port) may be shadowed by \(owner)\(pidSuffix) on \(listenAddress)."
            }
        }

        return ControlTunnelStatus(
            id: item.id.uuidString,
            name: item.config.name,
            group: item.config.normalizedGroup,
            host: item.config.host,
            state: stateName,
            pid: pid,
            connectedAt: connectedAt,
            forwards: item.config.rules.compactMap(ControlForwardSummary.from),
            failure: failure,
            warning: warningText
        )
    }

    private static func formatISO8601UTC(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .omitted))
    }
}

struct ControlResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let error: ControlErrorCode?
    let message: String?
    let tunnels: [ControlTunnelStatus]

    init(
        ok: Bool,
        error: ControlErrorCode? = nil,
        message: String? = nil,
        tunnels: [ControlTunnelStatus] = []
    ) {
        self.ok = ok
        self.error = error
        self.message = message
        self.tunnels = tunnels
    }

    static func success(tunnels: [ControlTunnelStatus] = [], message: String? = nil) -> ControlResponse {
        ControlResponse(ok: true, error: nil, message: message, tunnels: tunnels)
    }

    static func failure(
        _ error: ControlErrorCode,
        message: String,
        tunnels: [ControlTunnelStatus] = []
    ) -> ControlResponse {
        ControlResponse(ok: false, error: error, message: message, tunnels: tunnels)
    }
}

enum ControlSocketCodec: Sendable {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        var data = try makeEncoder().encode(value)
        data.append(0x0A)
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

enum ControlSocketPeerAuth: Sendable {
    static func peerEffectiveUID(for fd: Int32) -> uid_t? {
        var cred = xucred()
        var length = socklen_t(MemoryLayout<xucred>.size)
        let rc = withUnsafeMutableBytes(of: &cred) { rawBuffer in
            Darwin.getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, rawBuffer.baseAddress, &length)
        }
        guard rc == 0,
              Int(length) == MemoryLayout<xucred>.size,
              cred.cr_version == XUCRED_VERSION
        else {
            return nil
        }
        return cred.cr_uid
    }

    static func isAuthorizedPeerUID(_ peerUID: uid_t?, expectedUID: uid_t = Darwin.getuid()) -> Bool {
        guard let peerUID else { return false }
        return peerUID == expectedUID
    }
}

enum ControlSocketFrameReadResult: Equatable, Sendable {
    case frame(Data)
    case eof
    case frameTooLarge
    case ioError(Int32)
}

enum ControlSocketPOSIX: Sendable {
    static func makeSockAddrUn(path: String) throws -> (addr: sockaddr_un, length: socklen_t) {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxCapacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < maxCapacity else {
            throw ControlSocketError.socketPathTooLong(path)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawBuffer[index] = byte
            }
        }
        let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 2
        let length = socklen_t(pathOffset + pathBytes.count + 1)
        addr.sun_len = UInt8(length)
        return (addr, length)
    }

    static func configureSocketFD(_ fd: Int32, nonBlocking: Bool) {
        let fdFlags = Darwin.fcntl(fd, F_GETFD)
        if fdFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC)
        }
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let statusFlags = Darwin.fcntl(fd, F_GETFL)
        if statusFlags >= 0 {
            if nonBlocking {
                _ = Darwin.fcntl(fd, F_SETFL, statusFlags | O_NONBLOCK)
            } else if (statusFlags & O_NONBLOCK) != 0 {
                _ = Darwin.fcntl(fd, F_SETFL, statusFlags & ~O_NONBLOCK)
            }
        }
    }

    static func setSocketTimeout(_ fd: Int32, option: Int32, seconds: Double) {
        let clamped = max(0.1, seconds)
        let wholeSeconds = Int(clamped)
        let microSeconds = Int32(((clamped - Double(wholeSeconds)) * 1_000_000.0).rounded())
        var tv = timeval(tv_sec: wholeSeconds, tv_usec: microSeconds)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, option, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func readLineFrame(from fd: Int32, maxBytes: Int) -> ControlSocketFrameReadResult {
        var buffer = Data()
        buffer.reserveCapacity(min(maxBytes, 1024))
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let remainingBudget = maxBytes - buffer.count + 1
            if remainingBudget <= 0 {
                return .frameTooLarge
            }
            let toRead = min(chunk.count, remainingBudget)
            let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(fd, rawBuffer.baseAddress, toRead)
            }

            if bytesRead > 0 {
                let startIndex = buffer.count
                buffer.append(contentsOf: chunk.prefix(bytesRead))
                if let newlineIndex = buffer[startIndex...].firstIndex(of: 0x0A) {
                    if newlineIndex + 1 > maxBytes {
                        return .frameTooLarge
                    }
                    var endIndex = newlineIndex
                    if endIndex > 0, buffer[endIndex - 1] == 0x0D {
                        endIndex -= 1
                    }
                    return .frame(Data(buffer[..<endIndex]))
                }
                if buffer.count > maxBytes {
                    return .frameTooLarge
                }
            } else if bytesRead == 0 {
                if buffer.isEmpty { return .eof }
                if buffer.count > maxBytes { return .frameTooLarge }
                return .frame(buffer)
            } else {
                let err = errno
                if err == EINTR { continue }
                return .ioError(err)
            }
        }
    }
}
