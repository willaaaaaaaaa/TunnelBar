import Darwin
import Foundation
import os

struct ProcessBSDInfo: Equatable, Sendable {
    let pid: pid_t
    let ppid: pid_t
    let uid: uid_t
    let name: String
    let comm: String

    var isSSH: Bool { name == "ssh" || comm == "ssh" }
}

enum ProcessArgsInspector: Sendable {
    private static let tunnelIDOptionPrefix = "SetEnv=TUNNELBAR_TUNNEL_ID="

    static func bsdInfo(for pid: pid_t) -> ProcessBSDInfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard Darwin.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize) == expectedSize else { return nil }

        let longName = cString(from: info.pbi_name)
        let shortName = cString(from: info.pbi_comm)
        return ProcessBSDInfo(
            pid: pid,
            ppid: pid_t(info.pbi_ppid),
            uid: info.pbi_uid,
            name: longName.isEmpty ? shortName : longName,
            comm: shortName
        )
    }

    static func argv(for pid: pid_t) -> [String]? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard Darwin.sysctl(&mib, 3, nil, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else { return nil }

        var buffer = [UInt8](repeating: 0, count: size)
        guard Darwin.sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else { return nil }
        if size < buffer.count { buffer.removeSubrange(size..<buffer.count) }
        return parseProcArgs2(buffer)
    }

    /// Parses Darwin KERN_PROCARGS2 layout: [int32 argc][exec_path\0][padding \0*][argv[0]\0 ... argv[argc-1]\0]
    /// Stops strictly after `argc` arguments and never reads the trailing environment block.
    static func parseProcArgs2(_ buffer: [UInt8]) -> [String]? {
        let int32Size = MemoryLayout<Int32>.size
        guard buffer.count >= int32Size else { return nil }

        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc >= 0, argc <= 4096 else { return nil }

        var index = int32Size
        while index < buffer.count && buffer[index] != 0 { index += 1 }
        guard index < buffer.count else { return nil }
        while index < buffer.count && buffer[index] == 0 { index += 1 }

        var args: [String] = []
        args.reserveCapacity(Int(argc))
        for _ in 0..<Int(argc) {
            guard index < buffer.count else { return nil }
            let start = index
            while index < buffer.count && buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            if index < buffer.count { index += 1 }
        }
        return args
    }

    static func extractV2TunnelID(from argv: [String]) -> UUID? {
        guard argv.first == SSHCommandBuilder.sshExecutablePath, argv.count >= 3 else { return nil }
        for i in 1..<(argv.count - 1) where argv[i] == "-o" {
            let value = argv[i + 1]
            guard value.hasPrefix(tunnelIDOptionPrefix) else { continue }
            let uuidString = String(value.dropFirst(tunnelIDOptionPrefix.count))
            if uuidString.count == 36, let uuid = UUID(uuidString: uuidString) { return uuid }
        }
        return nil
    }

    static func matchesV2TunnelMarker(pid: pid_t, expectedID: UUID) -> Bool {
        guard pid > 1,
              let info = bsdInfo(for: pid),
              info.uid == Darwin.getuid(),
              let argv = argv(for: pid)
        else { return false }
        return extractV2TunnelID(from: argv) == expectedID
    }

    static func matchesV1MigrationArgv(
        _ argv: [String],
        tunnel: TunnelConfig,
        rawServerAliveInterval: Int,
        rawServerAliveCountMax: Int
    ) -> Bool {
        var expected = [
            SSHCommandBuilder.sshExecutablePath,
            "-N",
            "-L", "\(tunnel.localPort):\(tunnel.remoteBindAddress):\(tunnel.remotePort)",
            "-o", "ServerAliveInterval=\(rawServerAliveInterval)",
            "-o", "ServerAliveCountMax=\(rawServerAliveCountMax)",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "StrictHostKeyChecking=accept-new",
        ]
        if !tunnel.sshKeyPath.isEmpty { expected += ["-i", tunnel.sshKeyPath] }
        expected.append("\(tunnel.user)@\(tunnel.host)")
        return argv == expected
    }

    static func listUserPIDs(uid: uid_t = Darwin.getuid()) -> [pid_t] {
        let initialBytes = Darwin.proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard initialBytes > 0 else { return [] }

        let capacity = Int(initialBytes) / MemoryLayout<pid_t>.size + 32
        var pids = [pid_t](repeating: 0, count: capacity)
        let returnedBytes = pids.withUnsafeMutableBytes { raw in
            Darwin.proc_listpids(UInt32(PROC_UID_ONLY), uid, raw.baseAddress, Int32(capacity * MemoryLayout<pid_t>.size))
        }
        guard returnedBytes > 0 else { return [] }
        return Array(pids.prefix(Int(returnedBytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 })
    }

    private static func cString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return String(decoding: bytes.prefix(bytes.firstIndex(of: 0) ?? bytes.count), as: UTF8.self)
        }
    }
}

enum ProcessSocketInspector: Sendable {
    static func forEachTCPSocket(pid: pid_t, _ visit: (tcp_sockinfo) -> Bool) {
        guard pid > 0 else { return }
        let fdBufferBytes = Darwin.proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard fdBufferBytes > 0 else { return }

        let fdEntrySize = MemoryLayout<proc_fdinfo>.size
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(fdBufferBytes) / fdEntrySize)
        let returnedBytes = fds.withUnsafeMutableBytes { raw in
            Darwin.proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, fdBufferBytes)
        }
        guard returnedBytes > 0 else { return }

        let actualCount = Int(returnedBytes) / fdEntrySize
        let socketInfoSize = Int32(MemoryLayout<socket_fdinfo>.size)
        var socketInfo = socket_fdinfo()

        for i in 0..<actualCount where fds[i].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            let readSize = Darwin.proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &socketInfo, socketInfoSize)
            guard readSize == socketInfoSize, socketInfo.psi.soi_kind == SOCKINFO_TCP else { continue }
            if visit(socketInfo.psi.soi_proto.pri_tcp) { return }
        }
    }
}

enum SocketReadinessProbe: Sendable {
    static func isListening(pid: pid_t, localPort: Int) -> Bool {
        isListening(pid: pid, localPorts: [localPort])
    }

    static func isListening(pid: pid_t, localPorts: [Int]) -> Bool {
        guard pid > 0, !localPorts.isEmpty else { return false }
        var remaining: Set<UInt16> = []
        remaining.reserveCapacity(localPorts.count)
        for port in localPorts {
            guard (1...65_535).contains(port) else { return false }
            remaining.insert(UInt16(port))
        }
        ProcessSocketInspector.forEachTCPSocket(pid: pid) { tcpInfo in
            guard tcpInfo.tcpsi_state == TSI_S_LISTEN else { return false }
            let boundPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcpInfo.tcpsi_ini.insi_lport))
            remaining.remove(boundPort)
            return remaining.isEmpty
        }
        return remaining.isEmpty
    }
}

enum SubprocessRunner: Sendable {
    typealias Output = (status: Int32, stdout: Data)
    private typealias Delivery = (continuation: CheckedContinuation<Output?, Never>?, output: Output?)

    private static let baseQueue = DispatchQueue(
        label: "com.tunnelbar.subprocess",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private final class Session: @unchecked Sendable {
        struct State {
            var reaped = false
            var processExited = false
            var exitStatus: Int32 = -1
            var stdoutEOF = false
            var aborted = false
            var finished = false
            var output = Data()
            var result: Output?
            var continuation: CheckedContinuation<Output?, Never>?
        }

        let pid: pid_t
        let maxOutputBytes: Int
        let serialQueue: DispatchQueue
        let readSource: any DispatchSourceRead
        let procSource: any DispatchSourceProcess
        let state = OSAllocatedUnfairLock(initialState: State())

        init(pid: pid_t, readFD: Int32, maxOutputBytes: Int) {
            self.pid = pid
            self.maxOutputBytes = maxOutputBytes
            self.serialQueue = DispatchQueue(label: "com.tunnelbar.subprocess.\(pid)", target: SubprocessRunner.baseQueue)
            self.readSource = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: serialQueue)
            self.procSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: serialQueue)
        }

        func start(readFD: Int32) {
            readSource.setCancelHandler { _ = Darwin.close(readFD) }
            readSource.setEventHandler { [self] in
                var buffer = [UInt8](repeating: 0, count: 4_096)
                var batch = Data()
                var eof = false
                while true {
                    let count = Darwin.read(readFD, &buffer, buffer.count)
                    if count > 0 {
                        if batch.count < maxOutputBytes {
                            batch.append(buffer, count: min(count, maxOutputBytes - batch.count))
                        }
                    } else if count < 0 && errno == EINTR {
                        continue
                    } else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        break
                    } else {
                        eof = true
                        break
                    }
                }
                let finalBatch = batch
                let reachedEOF = eof
                let delivery: Delivery? = state.withLock { s in
                    if !finalBatch.isEmpty {
                        let remaining = maxOutputBytes - s.output.count
                        if remaining > 0 { s.output.append(finalBatch.prefix(remaining)) }
                    }
                    guard reachedEOF else { return nil }
                    s.stdoutEOF = true
                    return Self.completeIfReady(&s)
                }
                if reachedEOF { readSource.cancel() }
                delivery?.continuation?.resume(returning: delivery?.output)
            }

            procSource.setEventHandler { [self] in reapIfExited() }
            readSource.resume()
            procSource.resume()
            serialQueue.async { [self] in reapIfExited() }
        }

        func attach(_ continuation: CheckedContinuation<Output?, Never>) {
            let immediate: Output?? = state.withLock { s in
                if s.finished { return .some(s.result) }
                s.continuation = continuation
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }

        func abort() {
            let (alreadyAborted, delivery): (Bool, Delivery?) = state.withLock { s in
                if s.finished { return (true, nil) }
                let wasAborted = s.aborted
                s.aborted = true
                if !s.reaped {
                    PortInspector.signalProcessGroup(pid: pid, signal: SIGTERM)
                    PortInspector.signalProcessGroup(pid: pid, signal: SIGKILL)
                    return (wasAborted, nil)
                }
                _ = Darwin.kill(-pid, SIGTERM)
                _ = Darwin.kill(-pid, SIGKILL)
                return (wasAborted, Self.completeIfReady(&s))
            }
            readSource.cancel()
            if let delivery {
                delivery.continuation?.resume(returning: delivery.output)
                return
            }
            if !alreadyAborted {
                serialQueue.asyncAfter(deadline: .now() + .milliseconds(150)) { [self] in
                    let fallback = state.withLock { Self.finish(&$0, output: nil) }
                    if let fallback {
                        procSource.cancel()
                        fallback.continuation?.resume(returning: nil)
                    }
                }
            }
        }

        private func reapIfExited() {
            let (reapedNow, delivery): (Bool, Delivery?) = state.withLock { s in
                guard !s.reaped else { return (false, nil) }
                var rawStatus: Int32 = 0
                let waited = Darwin.waitpid(pid, &rawStatus, WNOHANG)
                guard waited == pid || (waited < 0 && errno == ECHILD) else { return (false, nil) }
                s.reaped = true
                s.processExited = true
                if waited == pid {
                    s.exitStatus = (rawStatus & 0x7f) == 0 ? ((rawStatus >> 8) & 0xff) : (128 + (rawStatus & 0x7f))
                }
                return (true, Self.completeIfReady(&s))
            }
            if reapedNow { procSource.cancel() }
            delivery?.continuation?.resume(returning: delivery?.output)
        }

        private static func finish(_ s: inout State, output: Output?) -> Delivery? {
            guard !s.finished else { return nil }
            s.finished = true
            s.result = output
            defer { s.continuation = nil }
            return (s.continuation, output)
        }

        private static func completeIfReady(_ s: inout State) -> Delivery? {
            if s.aborted && s.reaped { return finish(&s, output: nil) }
            if !s.aborted && s.stdoutEOF && s.processExited { return finish(&s, output: (s.exitStatus, s.output)) }
            return nil
        }
    }

    static func run(
        executable: String,
        arguments: [String],
        maxOutputBytes: Int = 65_536,
        timeout: Duration
    ) async -> Output? {
        guard !Task.isCancelled else { return nil }

        var pipeFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&pipeFDs) == 0 else { return nil }
        _ = Darwin.fcntl(pipeFDs[0], F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(pipeFDs[1], F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        Darwin.posix_spawn_file_actions_init(&fileActions)
        defer { Darwin.posix_spawn_file_actions_destroy(&fileActions) }
        _ = Darwin.posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        _ = Darwin.posix_spawn_file_actions_adddup2(&fileActions, pipeFDs[1], STDOUT_FILENO)
        _ = Darwin.posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        _ = Darwin.posix_spawn_file_actions_addclose(&fileActions, pipeFDs[0])
        _ = Darwin.posix_spawn_file_actions_addclose(&fileActions, pipeFDs[1])

        var attr: posix_spawnattr_t?
        Darwin.posix_spawnattr_init(&attr)
        defer { Darwin.posix_spawnattr_destroy(&attr) }
        _ = Darwin.posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        _ = Darwin.posix_spawnattr_setpgroup(&attr, 0)

        let cArgv = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { cArgv.forEach { free($0) } }
        let cEnvp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cEnvp.forEach { free($0) } }

        var childPID: pid_t = 0
        let spawnErr = Darwin.posix_spawn(&childPID, executable, &fileActions, &attr, cArgv, cEnvp)
        _ = Darwin.close(pipeFDs[1])
        guard spawnErr == 0, childPID > 0 else {
            _ = Darwin.close(pipeFDs[0])
            return nil
        }

        let readFD = pipeFDs[0]
        let existingFlags = Darwin.fcntl(readFD, F_GETFL)
        if existingFlags >= 0 { _ = Darwin.fcntl(readFD, F_SETFL, existingFlags | O_NONBLOCK) }

        let session = Session(pid: childPID, readFD: readFD, maxOutputBytes: maxOutputBytes)
        session.start(readFD: readFD)

        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { session.abort() }
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { session.attach($0) }
        } onCancel: { session.abort() }
    }
}

enum LocalPortBindCheck: Equatable, Sendable {
    case available, inUse, error(Int32)
}

enum PortPreflightResult: Equatable, Sendable {
    case available, reclaimedLeftover(pid: pid_t), inUseByForeign(pid: pid_t?, processName: String?)
}

struct PortShadowInfo: Equatable, Sendable {
    let processName: String?
    let pid: pid_t
    let listenAddress: String
}

enum PortInspector: Sendable {
    static func signalProcessGroup(pid: pid_t, signal: Int32) {
        let pgid = Darwin.getpgid(pid)
        _ = Darwin.kill(pgid == pid ? -pid : pid, signal)
    }

    static func checkLocalIPv4Bindable(port: Int) -> LocalPortBindCheck {
        guard (1...65_535).contains(port) else { return .error(EINVAL) }
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return .error(errno) }
        defer { _ = Darwin.close(sock) }

        var reuseAddr: Int32 = 1
        _ = Darwin.setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return .available }
        return errno == EADDRINUSE ? .inUse : .error(errno)
    }

    static func preflightLocalPort(_ port: Int, liveChildPIDs: Set<pid_t>) async -> PortPreflightResult {
        if case .available = checkLocalIPv4Bindable(port: port) { return .available }

        let listenerPIDs = await listeningPIDs(onPort: port)
        let currentUID = Darwin.getuid()

        for pid in listenerPIDs where !liveChildPIDs.contains(pid) {
            guard let argv = orphanSSHArgv(for: pid, currentUID: currentUID),
                  let tunnelID = ProcessArgsInspector.extractV2TunnelID(from: argv)
            else { continue }

            let terminated = await terminateProcess(pid: pid, expectedMarker: {
                ProcessArgsInspector.extractV2TunnelID(from: $0) == tunnelID
            })
            if terminated, case .available = checkLocalIPv4Bindable(port: port) {
                return .reclaimedLeftover(pid: pid)
            }
        }

        if let foreignPID = listenerPIDs.first(where: { !liveChildPIDs.contains($0) }) {
            return .inUseByForeign(pid: foreignPID, processName: ProcessArgsInspector.bsdInfo(for: foreignPID)?.name)
        }
        return .inUseByForeign(pid: nil, processName: nil)
    }

    static func preflightLocalPorts(
        _ ports: [Int],
        excludingPIDs: Set<pid_t>
    ) async -> (port: Int, result: PortPreflightResult) {
        var seen: Set<Int> = []
        for port in ports where seen.insert(port).inserted {
            let result = await preflightLocalPort(port, liveChildPIDs: excludingPIDs)
            if case .inUseByForeign = result {
                return (port: port, result: result)
            }
        }
        return (port: ports.first ?? 0, result: .available)
    }

    static func nextAvailableLocalPort(
        startingAfter preferredPort: Int,
        excluding reservedPorts: Set<Int> = [],
        bindCheck: (Int) -> LocalPortBindCheck = checkLocalIPv4Bindable(port:)
    ) -> Int? {
        let minPort = 1_024
        let maxPort = 65_535
        let start = (minPort..<maxPort).contains(preferredPort) ? preferredPort + 1 : minPort

        for candidate in start...maxPort {
            if !reservedPorts.contains(candidate), case .available = bindCheck(candidate) {
                return candidate
            }
        }
        if start > minPort {
            for candidate in minPort..<start {
                if !reservedPorts.contains(candidate), case .available = bindCheck(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    static func terminateProcess(
        pid: pid_t,
        expectedMarker: @escaping @Sendable ([String]) -> Bool,
        gracePeriod: Duration = .milliseconds(1_500)
    ) async -> Bool {
        let currentUID = Darwin.getuid()
        guard matchesOwnedMarker(pid: pid, uid: currentUID, expectedMarker: expectedMarker) else { return false }

        signalProcessGroup(pid: pid, signal: SIGTERM)
        if await waitForProcessExit(pid: pid, timeout: gracePeriod) { return true }
        if Task.isCancelled { return false }

        // Re-verify marker before SIGKILL so a recycled PID is never signaled.
        if Darwin.kill(pid, 0) == 0,
           matchesOwnedMarker(pid: pid, uid: currentUID, expectedMarker: expectedMarker)
        {
            signalProcessGroup(pid: pid, signal: SIGKILL)
            _ = await waitForProcessExit(pid: pid, timeout: .milliseconds(500))
        }
        return Darwin.kill(pid, 0) != 0
    }

    static func sweepOrphanedLeftovers(
        liveChildPIDs: Set<pid_t>,
        v1MigrationSnapshot: V1MigrationSnapshot?
    ) async -> [pid_t] {
        let currentPID = Darwin.getpid()
        let currentUID = Darwin.getuid()
        var swept: [pid_t] = []

        for pid in ProcessArgsInspector.listUserPIDs(uid: currentUID) {
            if Task.isCancelled { break }
            guard pid > 1, pid != currentPID, !liveChildPIDs.contains(pid),
                  let argv = orphanSSHArgv(for: pid, currentUID: currentUID)
            else { continue }

            if let tunnelID = ProcessArgsInspector.extractV2TunnelID(from: argv) {
                if await terminateProcess(pid: pid, expectedMarker: { ProcessArgsInspector.extractV2TunnelID(from: $0) == tunnelID }) {
                    swept.append(pid)
                }
            } else if let v1 = v1MigrationSnapshot {
                let (rawInterval, rawCountMax) = (v1.rawServerAliveInterval, v1.rawServerAliveCountMax)
                let matchesV1: @Sendable ([String], TunnelConfig) -> Bool = { args, tunnel in
                    ProcessArgsInspector.matchesV1MigrationArgv(
                        args, tunnel: tunnel, rawServerAliveInterval: rawInterval, rawServerAliveCountMax: rawCountMax
                    )
                }
                if let matchedTunnel = v1.tunnels.first(where: { matchesV1(argv, $0) }),
                   await terminateProcess(pid: pid, expectedMarker: { matchesV1($0, matchedTunnel) })
                {
                    swept.append(pid)
                }
            }
        }
        return swept
    }

    static func listeningPIDs(onPort port: Int) async -> [pid_t] {
        guard (1...65_535).contains(port) else { return [] }
        var pids: [pid_t] = []
        for pid in ProcessArgsInspector.listUserPIDs() {
            if Task.isCancelled { break }
            if SocketReadinessProbe.isListening(pid: pid, localPort: port), !pids.contains(pid) {
                pids.append(pid)
            }
        }
        return pids
    }

    static func detectPortShadowing(port: Int, excludingPIDs: Set<pid_t>) async -> PortShadowInfo? {
        await detectPortShadowing(ports: [port], excludingPIDs: excludingPIDs)?.info
    }

    static func detectPortShadowing(ports: [Int], excludingPIDs: Set<pid_t>) async -> (port: Int, info: PortShadowInfo)? {
        let validPorts = Set(ports.filter { (1...65_535).contains($0) })
        guard !validPorts.isEmpty else { return nil }
        for pid in ProcessArgsInspector.listUserPIDs() {
            if Task.isCancelled { return nil }
            guard !excludingPIDs.contains(pid) else { continue }
            var matched: (port: Int, address: String)?
            ProcessSocketInspector.forEachTCPSocket(pid: pid) { tcpInfo in
                guard tcpInfo.tcpsi_state == TSI_S_LISTEN else { return false }
                let boundPort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcpInfo.tcpsi_ini.insi_lport)))
                guard validPorts.contains(boundPort),
                      let address = shadowListenAddress(from: tcpInfo.tcpsi_ini, port: boundPort)
                else { return false }
                matched = (boundPort, address)
                return true
            }
            if let matched {
                let name = ProcessArgsInspector.bsdInfo(for: pid)?.name
                return (
                    port: matched.port,
                    info: PortShadowInfo(
                        processName: (name?.isEmpty == false) ? name : nil,
                        pid: pid,
                        listenAddress: matched.address
                    )
                )
            }
        }
        return nil
    }

    static func activeOutboundAddresses() -> (ipv4: Set<UInt32>, ipv6: Set<[UInt8]>) {
        var ipv4: Set<UInt32> = []
        var ipv6: Set<[UInt8]> = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard Darwin.getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return (ipv4, ipv6) }
        defer { Darwin.freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, let sa = current.pointee.ifa_addr {
                switch Int32(sa.pointee.sa_family) {
                case AF_INET:
                    let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                    if addr != 0, !isIPv4Loopback(addr) { ipv4.insert(addr) }
                case AF_INET6:
                    let bytes = normalizedIPv6Bytes(sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr })
                    if !isIPv6Unspecified(bytes), !isIPv6Loopback(bytes) { ipv6.insert(bytes) }
                default:
                    break
                }
            }
            cursor = current.pointee.ifa_next
        }
        return (ipv4, ipv6)
    }

    static func hasValidOutboundInterface(
        pid: pid_t,
        activeIPv4: Set<UInt32>? = nil,
        activeIPv6: Set<[UInt8]>? = nil,
        ignoreLoopback: Bool = true
    ) -> Bool {
        guard pid > 0 else { return false }
        var cachedSystemAddrs: (ipv4: Set<UInt32>, ipv6: Set<[UInt8]>)?
        func resolvedAddrs() -> (ipv4: Set<UInt32>, ipv6: Set<[UInt8]>) {
            if let activeIPv4, let activeIPv6 { return (activeIPv4, activeIPv6) }
            let sys = cachedSystemAddrs ?? {
                let fresh = activeOutboundAddresses()
                cachedSystemAddrs = fresh
                return fresh
            }()
            return (activeIPv4 ?? sys.ipv4, activeIPv6 ?? sys.ipv6)
        }

        var healthy = true
        ProcessSocketInspector.forEachTCPSocket(pid: pid) { tcpInfo in
            guard tcpInfo.tcpsi_state == TSI_S_ESTABLISHED else { return false }
            if !isEstablishedSocketOutboundValid(
                ini: tcpInfo.tcpsi_ini,
                resolvedAddrs: resolvedAddrs,
                ignoreLoopback: ignoreLoopback
            ) {
                healthy = false
                return true
            }
            return false
        }
        return healthy
    }

    static func isHealthy(
        pid: pid_t,
        localPorts: [Int],
        activeIPv4: Set<UInt32>? = nil,
        activeIPv6: Set<[UInt8]>? = nil,
        ignoreLoopback: Bool = true
    ) -> Bool {
        guard pid > 0, !localPorts.isEmpty else { return false }
        var remainingPorts: Set<UInt16> = []
        remainingPorts.reserveCapacity(localPorts.count)
        for port in localPorts {
            guard (1...65_535).contains(port) else { return false }
            remainingPorts.insert(UInt16(port))
        }

        var cachedSystemAddrs: (ipv4: Set<UInt32>, ipv6: Set<[UInt8]>)?
        func resolvedAddrs() -> (ipv4: Set<UInt32>, ipv6: Set<[UInt8]>) {
            if let activeIPv4, let activeIPv6 { return (activeIPv4, activeIPv6) }
            let sys = cachedSystemAddrs ?? {
                let fresh = activeOutboundAddresses()
                cachedSystemAddrs = fresh
                return fresh
            }()
            return (activeIPv4 ?? sys.ipv4, activeIPv6 ?? sys.ipv6)
        }

        var outboundHealthy = true
        ProcessSocketInspector.forEachTCPSocket(pid: pid) { tcpInfo in
            if tcpInfo.tcpsi_state == TSI_S_LISTEN {
                let boundPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcpInfo.tcpsi_ini.insi_lport))
                remainingPorts.remove(boundPort)
                return false
            }
            if tcpInfo.tcpsi_state == TSI_S_ESTABLISHED {
                if !isEstablishedSocketOutboundValid(
                    ini: tcpInfo.tcpsi_ini,
                    resolvedAddrs: resolvedAddrs,
                    ignoreLoopback: ignoreLoopback
                ) {
                    outboundHealthy = false
                    return true
                }
            }
            return false
        }
        return outboundHealthy && remainingPorts.isEmpty
    }

    private static func isEstablishedSocketOutboundValid(
        ini: in_sockinfo,
        resolvedAddrs: () -> (ipv4: Set<UInt32>, ipv6: Set<[UInt8]>),
        ignoreLoopback: Bool
    ) -> Bool {
        if (ini.insi_vflag & UInt8(INI_IPV6)) != 0 {
            let addr6 = normalizedIPv6Bytes(ini.insi_laddr.ina_6)
            if isIPv6Unspecified(addr6) || (ignoreLoopback && isIPv6Loopback(addr6)) { return true }
            let (valid4, valid6) = resolvedAddrs()
            if let mapped4 = ipv4FromMappedIPv6(addr6) {
                if ignoreLoopback && isIPv4Loopback(mapped4) { return true }
                return valid4.contains(mapped4) || valid6.contains(addr6)
            }
            return valid6.contains(addr6)
        } else if (ini.insi_vflag & UInt8(INI_IPV4)) != 0 {
            let addr4 = ini.insi_laddr.ina_46.i46a_addr4.s_addr
            if addr4 == 0 || (ignoreLoopback && isIPv4Loopback(addr4)) { return true }
            return resolvedAddrs().ipv4.contains(addr4)
        }
        return true
    }

    private static func orphanSSHArgv(for pid: pid_t, currentUID: uid_t) -> [String]? {
        guard let info = ProcessArgsInspector.bsdInfo(for: pid), info.uid == currentUID, info.ppid == 1, info.isSSH else {
            return nil
        }
        return ProcessArgsInspector.argv(for: pid)
    }

    private static func matchesOwnedMarker(pid: pid_t, uid: uid_t, expectedMarker: ([String]) -> Bool) -> Bool {
        guard pid > 1, let info = ProcessArgsInspector.bsdInfo(for: pid), info.uid == uid,
              let argv = ProcessArgsInspector.argv(for: pid)
        else { return false }
        return expectedMarker(argv)
    }

    private static func waitForProcessExit(pid: pid_t, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock().now.advanced(by: timeout)
        while ContinuousClock().now < deadline {
            if Darwin.kill(pid, 0) != 0 && errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return false }
        }
        return Darwin.kill(pid, 0) != 0 && errno == ESRCH
    }

    private static func isIPv4Loopback(_ networkOrderAddr: UInt32) -> Bool { (UInt32(bigEndian: networkOrderAddr) >> 24) == 127 }
    private static func isIPv6Unspecified(_ bytes: [UInt8]) -> Bool { bytes.count == 16 && bytes.allSatisfy { $0 == 0 } }
    private static func isIPv6Loopback(_ bytes: [UInt8]) -> Bool { bytes.count == 16 && bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1 }

    private static func normalizedIPv6Bytes(_ addr: in6_addr) -> [UInt8] {
        var bytes = withUnsafeBytes(of: addr) { Array($0) }
        if bytes.count == 16, bytes[0] == 0xfe, (bytes[1] & 0xc0) == 0x80 {
            bytes[2] = 0
            bytes[3] = 0
        }
        return bytes
    }

    private static func ipv4FromMappedIPv6(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count == 16, bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff else { return nil }
        return bytes[12..<16].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }

    private static func shadowListenAddress(from ini: in_sockinfo, port: Int) -> String? {
        if (ini.insi_vflag & UInt8(INI_IPV6)) != 0 {
            let bytes = withUnsafeBytes(of: ini.insi_laddr.ina_6) { Array($0) }
            if isIPv6Unspecified(bytes) { return "[::]:\(port)" }
            if isIPv6Loopback(bytes) { return "[::1]:\(port)" }
        }
        if (ini.insi_vflag & UInt8(INI_IPV4)) != 0, ini.insi_laddr.ina_46.i46a_addr4.s_addr == 0 {
            return "0.0.0.0:\(port)"
        }
        return nil
    }
}
