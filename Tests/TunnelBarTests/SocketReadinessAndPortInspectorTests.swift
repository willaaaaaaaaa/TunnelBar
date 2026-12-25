import Darwin
import Foundation
import XCTest
@testable import TunnelBar

final class SocketReadinessAndPortInspectorTests: XCTestCase {
    private func spawnPythonListener(ipv6: Bool, bindHost: String? = nil) throws -> (process: Process, port: Int) {
        let host = bindHost ?? (ipv6 ? "::1" : "127.0.0.1")
        let family = ipv6 ? "socket.AF_INET6" : "socket.AF_INET"
        let script = """
        import socket, sys, time
        s = socket.socket(\(family), socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(('\(host)', 0))
        s.listen(1)
        print(s.getsockname()[1], flush=True)
        time.sleep(30)
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()

        let handle = outPipe.fileHandleForReading
        var lineData = Data()
        while true {
            let chunk = handle.readData(ofLength: 1)
            if chunk.isEmpty { break }
            lineData.append(chunk)
            if chunk.first == UInt8(ascii: "\n") { break }
        }
        let portString = String(decoding: lineData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(portString), port > 0 else {
            process.terminate()
            throw NSError(domain: "TestError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to read bound port: '\(portString)'"])
        }
        return (process, port)
    }

    func testSocketReadinessProbeDetectsIPv4AndIPv6ChildListeners() throws {
        let (ipv4Proc, ipv4Port) = try spawnPythonListener(ipv6: false)
        defer {
            if ipv4Proc.isRunning {
                ipv4Proc.terminate()
                ipv4Proc.waitUntilExit()
            }
        }

        XCTAssertTrue(SocketReadinessProbe.isListening(pid: ipv4Proc.processIdentifier, localPort: ipv4Port))
        XCTAssertFalse(SocketReadinessProbe.isListening(pid: ipv4Proc.processIdentifier, localPort: (ipv4Port == 65535 ? 65534 : ipv4Port + 1)))
        XCTAssertEqual(PortInspector.checkLocalIPv4Bindable(port: ipv4Port), .inUse)

        let (ipv6Proc, ipv6Port) = try spawnPythonListener(ipv6: true)
        defer {
            if ipv6Proc.isRunning {
                ipv6Proc.terminate()
                ipv6Proc.waitUntilExit()
            }
        }

        XCTAssertTrue(SocketReadinessProbe.isListening(pid: ipv6Proc.processIdentifier, localPort: ipv6Port))
    }

    func testSO_REUSEADDRPreflightRejectsActiveListenAndPassesAcrossTIME_WAIT() throws {
        let serverSock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverSock, 0)
        var serverClosed = false
        defer { if !serverClosed { _ = Darwin.close(serverSock) } }

        var reuse: Int32 = 1
        XCTAssertEqual(
            Darwin.setsockopt(serverSock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)),
            0
        )

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(serverSock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverSock, 1), 0)

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(serverSock, $0, &boundLen)
            }
        }
        XCTAssertEqual(nameRes, 0)
        let ephemeralPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        XCTAssertGreaterThan(ephemeralPort, 0)

        XCTAssertEqual(PortInspector.checkLocalIPv4Bindable(port: ephemeralPort), .inUse)

        let clientSock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(clientSock, 0)
        defer { _ = Darwin.close(clientSock) }

        let connectRes = withUnsafePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(clientSock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connectRes, 0)

        let acceptedSock = Darwin.accept(serverSock, nil, nil)
        XCTAssertGreaterThanOrEqual(acceptedSock, 0)

        _ = Darwin.close(serverSock)
        serverClosed = true
        _ = Darwin.close(acceptedSock)

        var drainByte: UInt8 = 0
        _ = Darwin.read(clientSock, &drainByte, 1)

        XCTAssertEqual(PortInspector.checkLocalIPv4Bindable(port: ephemeralPort), .available)
    }

    func testProcArgs2ParserStopsAtArgcAndIgnoresTrailingEnvBlock() {
        let tunnelID = UUID(uuidString: "12345678-1234-1234-1234-1234567890AB")!

        let envOnlyBuffer = makeSyntheticProcArgs2(
            execPath: "/usr/bin/ssh",
            argv: ["/usr/bin/ssh", "-f", "-N", "-L", "8080:127.0.0.1:80", "user@host"],
            envp: ["SetEnv=TUNNELBAR_TUNNEL_ID=\(tunnelID.uuidString)", "TUNNELBAR_TUNNEL_ID=\(tunnelID.uuidString)"]
        )
        let parsedEnvOnly = ProcessArgsInspector.parseProcArgs2(envOnlyBuffer)
        XCTAssertEqual(parsedEnvOnly, ["/usr/bin/ssh", "-f", "-N", "-L", "8080:127.0.0.1:80", "user@host"])
        XCTAssertNil(ProcessArgsInspector.extractV2TunnelID(from: parsedEnvOnly ?? []))

        let validBuffer = makeSyntheticProcArgs2(
            execPath: "/usr/bin/ssh",
            argv: [
                "/usr/bin/ssh",
                "-n", "-N",
                "-o", "SetEnv=TUNNELBAR_TUNNEL_ID=\(tunnelID.uuidString)",
                "--", "example.com",
            ],
            envp: ["PATH=/usr/bin"]
        )
        let parsedValid = ProcessArgsInspector.parseProcArgs2(validBuffer)
        XCTAssertEqual(ProcessArgsInspector.extractV2TunnelID(from: parsedValid ?? []), tunnelID)
    }

    func testExactV2MarkerRejectsNonAdjacentOrNonSSHTampering() {
        let validUUID = UUID().uuidString

        XCTAssertNil(ProcessArgsInspector.extractV2TunnelID(from: [
            "/usr/bin/ssh", "-o", "BatchMode=yes", "SetEnv=TUNNELBAR_TUNNEL_ID=\(validUUID)", "host",
        ]))
        XCTAssertNil(ProcessArgsInspector.extractV2TunnelID(from: [
            "/usr/local/bin/ssh", "-o", "SetEnv=TUNNELBAR_TUNNEL_ID=\(validUUID)", "host",
        ]))
        XCTAssertNil(ProcessArgsInspector.extractV2TunnelID(from: [
            "/usr/bin/ssh", "-o", "SetEnv=TUNNELBAR_TUNNEL_ID=not-a-uuid", "host",
        ]))
        XCTAssertNil(ProcessArgsInspector.extractV2TunnelID(from: [
            "/usr/bin/ssh", "-f", "-N", "-L", "127.0.0.1:8080:127.0.0.1:8080", "example.com",
        ]))
    }

    func testV1MigrationExactTupleMatcher() {
        let tunnelWithoutKey = TunnelConfig(
            name: "V1",
            host: "example.com",
            user: "root",
            sshKeyPath: "",
            remotePort: 8080,
            localPort: 8080,
            remoteBindAddress: "127.0.0.1"
        )
        let exactV1ArgvNoKey = [
            "/usr/bin/ssh",
            "-N",
            "-L", "8080:127.0.0.1:8080",
            "-o", "ServerAliveInterval=0",
            "-o", "ServerAliveCountMax=3",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "root@example.com",
        ]
        XCTAssertTrue(
            ProcessArgsInspector.matchesV1MigrationArgv(
                exactV1ArgvNoKey,
                tunnel: tunnelWithoutKey,
                rawServerAliveInterval: 0,
                rawServerAliveCountMax: 3
            )
        )
        XCTAssertFalse(
            ProcessArgsInspector.matchesV1MigrationArgv(
                exactV1ArgvNoKey + ["-v"],
                tunnel: tunnelWithoutKey,
                rawServerAliveInterval: 0,
                rawServerAliveCountMax: 3
            )
        )

        var tunnelWithKey = tunnelWithoutKey
        tunnelWithKey.sshKeyPath = "/tmp/id_ed25519"
        let exactV1ArgvWithKey = [
            "/usr/bin/ssh",
            "-N",
            "-L", "8080:127.0.0.1:8080",
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-i", "/tmp/id_ed25519",
            "root@example.com",
        ]
        XCTAssertTrue(
            ProcessArgsInspector.matchesV1MigrationArgv(
                exactV1ArgvWithKey,
                tunnel: tunnelWithKey,
                rawServerAliveInterval: 30,
                rawServerAliveCountMax: 3
            )
        )
        XCTAssertFalse(
            ProcessArgsInspector.matchesV1MigrationArgv(
                exactV1ArgvNoKey,
                tunnel: tunnelWithKey,
                rawServerAliveInterval: 30,
                rawServerAliveCountMax: 3
            )
        )
    }

    func testLiveCurrentProcessBSDInfoAndArgvInspection() {
        let myPID = Darwin.getpid()
        let info = ProcessArgsInspector.bsdInfo(for: myPID)
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.pid, myPID)
        XCTAssertEqual(info?.uid, Darwin.getuid())

        let argv = ProcessArgsInspector.argv(for: myPID)
        XCTAssertNotNil(argv)
        XCTAssertFalse(argv?.isEmpty ?? true)
    }

    func testInProcessPortInspectionAndShadowingDetection() async throws {
        let (wildcardProc, wildcardPort) = try spawnPythonListener(ipv6: false, bindHost: "0.0.0.0")
        defer {
            if wildcardProc.isRunning {
                wildcardProc.terminate()
                wildcardProc.waitUntilExit()
            }
        }

        let wildcardPIDs = await PortInspector.listeningPIDs(onPort: wildcardPort)
        XCTAssertTrue(wildcardPIDs.contains(wildcardProc.processIdentifier))

        let wildcardShadow = await PortInspector.detectPortShadowing(port: wildcardPort, excludingPIDs: [])
        XCTAssertEqual(wildcardShadow?.pid, wildcardProc.processIdentifier)
        XCTAssertNotNil(wildcardShadow?.processName)
        XCTAssertEqual(wildcardShadow?.listenAddress, "0.0.0.0:\(wildcardPort)")

        let excludedWildcard = await PortInspector.detectPortShadowing(
            port: wildcardPort,
            excludingPIDs: [wildcardProc.processIdentifier]
        )
        XCTAssertNil(excludedWildcard)

        let (ipv6Proc, ipv6Port) = try spawnPythonListener(ipv6: true, bindHost: "::1")
        defer {
            if ipv6Proc.isRunning {
                ipv6Proc.terminate()
                ipv6Proc.waitUntilExit()
            }
        }

        let ipv6PIDs = await PortInspector.listeningPIDs(onPort: ipv6Port)
        XCTAssertTrue(ipv6PIDs.contains(ipv6Proc.processIdentifier))

        let ipv6Shadow = await PortInspector.detectPortShadowing(port: ipv6Port, excludingPIDs: [])
        XCTAssertEqual(ipv6Shadow?.pid, ipv6Proc.processIdentifier)
        XCTAssertEqual(ipv6Shadow?.listenAddress, "[::1]:\(ipv6Port)")

        let excludedIPv6 = await PortInspector.detectPortShadowing(
            port: ipv6Port,
            excludingPIDs: [ipv6Proc.processIdentifier]
        )
        XCTAssertNil(excludedIPv6)
    }

    func testSubprocessRunnerConcurrentStdoutTruncationAndTimeoutProcessGroupKill() async throws {
        let burst = await SubprocessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "i=1; while [ $i -le 256 ]; do echo line-$i; i=$((i + 1)); done"],
            timeout: .seconds(5)
        )
        let burstResult = try XCTUnwrap(burst)
        XCTAssertEqual(burstResult.status, 0)
        let lines = String(decoding: burstResult.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertEqual(lines.count, 256)
        XCTAssertEqual(lines.first, "line-1")
        XCTAssertEqual(lines.last, "line-256")

        let truncated = await SubprocessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "i=1; while [ $i -le 256 ]; do echo line-$i; i=$((i + 1)); done"],
            maxOutputBytes: 64,
            timeout: .seconds(5)
        )
        let truncatedResult = try XCTUnwrap(truncated)
        XCTAssertEqual(truncatedResult.status, 0)
        XCTAssertLessThanOrEqual(truncatedResult.stdout.count, 64)

        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-subproc-pgid-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let timedOut = await SubprocessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 30 & echo $! > \"$1\"; wait", "_", pidFile.path],
            timeout: .milliseconds(350)
        )
        XCTAssertNil(timedOut)

        let pidText = try String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let grandchildPID = try XCTUnwrap(pid_t(pidText))
        defer { _ = Darwin.kill(grandchildPID, SIGKILL) }

        let deadline = ContinuousClock().now.advanced(by: .seconds(1))
        var isReaped = false
        while ContinuousClock().now < deadline {
            if Darwin.kill(grandchildPID, 0) != 0 && errno == ESRCH {
                isReaped = true
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(isReaped, "Expected grandchild PID \(grandchildPID) to be killed with process group")
    }

    func testManagedSSHProcessSIGKILLBlockedWhenV2MarkerMissing() async throws {
        let buffer = StderrRingBuffer()
        let proc = try ManagedSSHProcess.launch(
            arguments: ["30"],
            environment: [:],
            stderrBuffer: buffer,
            tunnelID: UUID(),
            executablePath: "/bin/sleep",
            onStderrText: { _ in }
        )
        defer {
            _ = Darwin.kill(proc.pid, SIGKILL)
        }

        proc.sendSIGKILLIfAlive()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(Darwin.kill(proc.pid, 0), 0, "SIGKILL should be refused when argv lacks TunnelBar v2 SSH marker")

        _ = Darwin.kill(proc.pid, SIGKILL)
        _ = await proc.waitForExit()
    }

    func testHasValidOutboundInterfaceDetectsStaleSocketSourceAddress() throws {
        let script = """
        import socket, time
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(('127.0.0.1', 0))
        srv.listen(1)
        port = srv.getsockname()[1]
        cli = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        cli.connect(('127.0.0.1', port))
        conn, _ = srv.accept()
        print('ready', flush=True)
        time.sleep(30)
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        let handle = outPipe.fileHandleForReading
        var lineData = Data()
        while true {
            let chunk = handle.readData(ofLength: 1)
            if chunk.isEmpty { break }
            lineData.append(chunk)
            if chunk.first == UInt8(ascii: "\n") { break }
        }
        XCTAssertEqual(String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "ready")

        let pid = process.processIdentifier
        XCTAssertTrue(PortInspector.hasValidOutboundInterface(pid: pid, activeIPv4: [], activeIPv6: []))
        XCTAssertTrue(PortInspector.hasValidOutboundInterface(
            pid: pid,
            activeIPv4: [INADDR_LOOPBACK.bigEndian],
            activeIPv6: [],
            ignoreLoopback: false
        ))
        XCTAssertFalse(PortInspector.hasValidOutboundInterface(
            pid: pid,
            activeIPv4: [],
            activeIPv6: [],
            ignoreLoopback: false
        ))
    }

    func testMultiPortSocketReadinessProbeRequiresAllSequentiallyBoundPorts() throws {
        let script = """
        import socket, sys, time
        socks = []
        ports = []
        for _ in range(3):
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(('127.0.0.1', 0))
            socks.append(s)
            ports.append(str(s.getsockname()[1]))
        print(','.join(ports), flush=True)
        for idx, s in enumerate(socks):
            line = sys.stdin.readline()
            if not line:
                break
            s.listen(1)
            print(f'listening:{idx + 1}', flush=True)
        time.sleep(30)
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script]
        let outPipe = Pipe()
        let inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardInput = inPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        func readLine() throws -> String {
            let handle = outPipe.fileHandleForReading
            var lineData = Data()
            while true {
                let chunk = handle.readData(ofLength: 1)
                if chunk.isEmpty { break }
                lineData.append(chunk)
                if chunk.first == UInt8(ascii: "\n") { break }
            }
            return String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let pid = process.processIdentifier
        let parsedPorts = try readLine().split(separator: ",").compactMap { Int($0) }
        XCTAssertEqual(parsedPorts.count, 3)
        let (port1, port2, port3) = (parsedPorts[0], parsedPorts[1], parsedPorts[2])

        XCTAssertFalse(SocketReadinessProbe.isListening(pid: pid, localPorts: []))
        XCTAssertFalse(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1]))
        XCTAssertFalse(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port2, port3]))

        inPipe.fileHandleForWriting.write(Data("1\n".utf8))
        XCTAssertEqual(try readLine(), "listening:1")
        XCTAssertTrue(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1]))
        XCTAssertFalse(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port2, port3]))

        inPipe.fileHandleForWriting.write(Data("2\n".utf8))
        XCTAssertEqual(try readLine(), "listening:2")
        XCTAssertTrue(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port2]))
        XCTAssertFalse(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port2, port3]))

        inPipe.fileHandleForWriting.write(Data("3\n".utf8))
        XCTAssertEqual(try readLine(), "listening:3")
        XCTAssertTrue(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port2, port3]))
        XCTAssertTrue(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port1, port2, port3]))
        XCTAssertFalse(SocketReadinessProbe.isListening(pid: pid, localPorts: [port1, port2, port3, 0]))

        let extraPort = try XCTUnwrap(
            PortInspector.nextAvailableLocalPort(startingAfter: 48_000, excluding: Set(parsedPorts))
        )
        XCTAssertTrue(PortInspector.isHealthy(pid: pid, localPorts: [port1, port2, port3], activeIPv4: [], activeIPv6: []))
        XCTAssertFalse(PortInspector.isHealthy(pid: pid, localPorts: [port1, port2, extraPort], activeIPv4: [], activeIPv6: []))
        XCTAssertFalse(PortInspector.isHealthy(pid: pid, localPorts: [], activeIPv4: [], activeIPv6: []))
    }

    func testPreflightLocalPortsNextAvailableLocalPortAndMultiPortShadowing() async throws {
        let (busyProc, busyPort) = try spawnPythonListener(ipv6: false, bindHost: "127.0.0.1")
        defer {
            if busyProc.isRunning {
                busyProc.terminate()
                busyProc.waitUntilExit()
            }
        }

        let freePort1 = try XCTUnwrap(PortInspector.nextAvailableLocalPort(startingAfter: 49_000, excluding: [busyPort]))
        let freePort2 = try XCTUnwrap(PortInspector.nextAvailableLocalPort(startingAfter: freePort1, excluding: [busyPort, freePort1]))

        let allFree = await PortInspector.preflightLocalPorts([freePort1, freePort2], excludingPIDs: [])
        XCTAssertEqual(allFree.result, .available)

        let secondBusy = await PortInspector.preflightLocalPorts([freePort1, busyPort, freePort2], excludingPIDs: [])
        XCTAssertEqual(secondBusy.port, busyPort)
        if case let .inUseByForeign(pid, _) = secondBusy.result {
            XCTAssertEqual(pid, busyProc.processIdentifier)
        } else {
            XCTFail("Expected .inUseByForeign on port \(busyPort), got \(secondBusy)")
        }

        let suggestedAroundBusy = PortInspector.nextAvailableLocalPort(startingAfter: busyPort - 1, excluding: [])
        XCTAssertNotNil(suggestedAroundBusy)
        XCTAssertNotEqual(suggestedAroundBusy, busyPort)

        XCTAssertEqual(
            PortInspector.nextAvailableLocalPort(
                startingAfter: 15_432,
                excluding: [15_433, 15_434],
                bindCheck: { $0 == 15_435 ? .inUse : .available }
            ),
            15_436
        )
        XCTAssertEqual(
            PortInspector.nextAvailableLocalPort(
                startingAfter: 65_535,
                excluding: [1_024],
                bindCheck: { _ in .available }
            ),
            1_025
        )
        XCTAssertEqual(
            PortInspector.nextAvailableLocalPort(
                startingAfter: 80,
                excluding: [],
                bindCheck: { _ in .available }
            ),
            1_024
        )
        XCTAssertNil(
            PortInspector.nextAvailableLocalPort(
                startingAfter: 8_080,
                excluding: [],
                bindCheck: { _ in .inUse }
            )
        )

        let (wildcardProc, wildcardPort) = try spawnPythonListener(ipv6: false, bindHost: "0.0.0.0")
        defer {
            if wildcardProc.isRunning {
                wildcardProc.terminate()
                wildcardProc.waitUntilExit()
            }
        }

        let multiShadow = await PortInspector.detectPortShadowing(ports: [freePort1, wildcardPort], excludingPIDs: [])
        XCTAssertEqual(multiShadow?.port, wildcardPort)
        XCTAssertEqual(multiShadow?.info.pid, wildcardProc.processIdentifier)
        XCTAssertEqual(multiShadow?.info.listenAddress, "0.0.0.0:\(wildcardPort)")
    }

    private func makeSyntheticProcArgs2(execPath: String, argv: [String], envp: [String]) -> [UInt8] {
        var bytes: [UInt8] = []
        var argc = Int32(argv.count)
        withUnsafeBytes(of: &argc) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: execPath.utf8)
        bytes.append(contentsOf: [0, 0, 0, 0])
        for arg in argv {
            bytes.append(contentsOf: arg.utf8)
            bytes.append(0)
        }
        for env in envp {
            bytes.append(contentsOf: env.utf8)
            bytes.append(0)
        }
        return bytes
    }
}
