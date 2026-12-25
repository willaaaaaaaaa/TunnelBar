import Darwin
import Foundation
import os
import XCTest
@testable import TunnelBar

private final class ControlMockSSHProcessHandle: SSHProcessHandle, Sendable {
    private struct State {
        var hasExited = false
        var exitCode: Int32?
        var waiters: [CheckedContinuation<Int32, Never>] = []
    }

    let pid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch
    private let stderrBuffer: StderrRingBuffer
    private let state = OSAllocatedUnfairLock(initialState: State())

    var hasExited: Bool { state.withLock { $0.hasExited } }
    var exitCode: Int32? { state.withLock { $0.exitCode } }

    init(pid: pid_t, stderrBuffer: StderrRingBuffer) {
        self.pid = pid
        self.stderrBuffer = stderrBuffer
        self.spawnEpoch = stderrBuffer.beginStream()
    }

    func finish(exitCode: Int32) {
        stderrBuffer.markEOF(token: spawnEpoch.token)
        let waiters: [CheckedContinuation<Int32, Never>] = state.withLock { s in
            guard !s.hasExited else { return [] }
            s.hasExited = true
            s.exitCode = exitCode
            defer { s.waiters.removeAll() }
            return s.waiters
        }
        waiters.forEach { $0.resume(returning: exitCode) }
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let immediate: Int32? = state.withLock { s in
                if s.hasExited { return s.exitCode ?? 0 }
                s.waiters.append(continuation)
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }

    @discardableResult
    func terminateAndDrain(timeout: Duration) async -> Int32 {
        finish(exitCode: 0)
        return 0
    }

    func sendSIGTERMIfAlive() { finish(exitCode: 15) }
    func sendSIGKILLIfAlive() { finish(exitCode: 9) }
}

final class ControlSocketTests: XCTestCase {
    private func makeShortTempDirectory() throws -> URL {
        let shortID = String(UUID().uuidString.prefix(8))
        let candidate = FileManager.default.temporaryDirectory
            .appendingPathComponent("tb-\(shortID)", isDirectory: true)
        let socketCandidate = candidate.appendingPathComponent("c.sock", isDirectory: false)
        let baseDir: URL
        if socketCandidate.path.utf8.count < 96 {
            baseDir = candidate
        } else {
            baseDir = URL(fileURLWithPath: "/tmp/tb-\(shortID)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: baseDir) }
        return baseDir
    }

    private func runOnBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    @MainActor
    private static func makeStoreFixture(
        in dir: URL,
        tunnels: [TunnelConfig],
        busyPorts: [Int: (pid: pid_t?, processName: String?)] = [:],
        neverReadyPorts: Set<Int> = [],
        spawnCounter: OSAllocatedUnfairLock<Int> = OSAllocatedUnfairLock(initialState: 0)
    ) throws -> (store: TunnelStore, credentialStore: CredentialStore) {
        let configURL = dir.appendingPathComponent("config.json", isDirectory: false)
        let credentialURL = dir.appendingPathComponent("credentials.json", isDirectory: false)
        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: tunnels, global: GlobalConfig()))
        let configStore = ConfigStore(io: io)
        let credentialStore = CredentialStore(fileURL: credentialURL)
        let nextPID = OSAllocatedUnfairLock<pid_t>(initialState: 50_000)

        let driver = TunnelRuntimeDriver(
            preflightPorts: { ports, _ in
                for port in ports {
                    if let busy = busyPorts[port] {
                        return (port, .inUseByForeign(pid: busy.pid, processName: busy.processName))
                    }
                }
                return (ports.first ?? 0, .available)
            },
            spawnSSH: { _, _, _, stderrBuffer, _ in
                spawnCounter.withLock { $0 += 1 }
                let pid = nextPID.withLock { current -> pid_t in
                    current += 1
                    return current
                }
                return ControlMockSSHProcessHandle(pid: pid, stderrBuffer: stderrBuffer)
            },
            probeReady: { _, localPorts in
                !localPorts.contains(where: { neverReadyPorts.contains($0) })
            },
            detectShadow: { _, _ in nil },
            sweepLeftovers: { _, _ in [] },
            validateFileExists: { _ in true },
            now: { Date(timeIntervalSince1970: 1_766_672_000) },
            sleep: { try await Task.sleep(for: $0) },
            readinessTimeout: .seconds(10),
            readinessPollInterval: .milliseconds(20),
            stableUptimeThreshold: 60.0,
            stderrEOFDrainTimeout: .milliseconds(50),
            disconnectDrainTimeout: .milliseconds(200)
        )

        let store = TunnelStore(
            configStore: configStore,
            credentialStore: credentialStore,
            driver: driver,
            enableSystemMonitors: false
        )
        return (store, credentialStore)
    }

    func testSocketPermissionsAre0600AndPeerUIDMatchesCurrentUser() async throws {
        let dir = try makeShortTempDirectory()
        let socketDir = dir.appendingPathComponent("sock", isDirectory: true)
        let socketURL = socketDir.appendingPathComponent("control.sock", isDirectory: false)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [])
        }

        let observedPeerUID = OSAllocatedUnfairLock<uid_t?>(initialState: nil)
        let server = ControlSocketServer(
            store: store,
            socketURL: socketURL,
            peerUIDResolver: { fd in
                let uid = ControlSocketPeerAuth.peerEffectiveUID(for: fd)
                observedPeerUID.withLock { $0 = uid }
                return uid
            }
        )
        try server.start()
        defer { server.stop() }

        var socketStat = stat()
        XCTAssertEqual(Darwin.lstat(socketURL.path, &socketStat), 0)
        XCTAssertEqual(socketStat.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(socketStat.st_mode & 0o777, 0o600)

        var dirStat = stat()
        XCTAssertEqual(Darwin.lstat(socketDir.path, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & 0o777, 0o700)

        let response = await runOnBackground {
            ControlSocketClient(socketURL: socketURL).send(.list(target: nil))
        }
        XCTAssertTrue(response.ok)
        XCTAssertEqual(observedPeerUID.withLock { $0 }, Darwin.getuid())
    }

    func testPeerUIDAuthorizationRejectsMismatchedUIDWithoutTouchingStore() async throws {
        let currentUID = Darwin.getuid()
        XCTAssertTrue(ControlSocketPeerAuth.isAuthorizedPeerUID(currentUID, expectedUID: currentUID))
        XCTAssertFalse(ControlSocketPeerAuth.isAuthorizedPeerUID(currentUID &+ 1, expectedUID: currentUID))
        XCTAssertFalse(ControlSocketPeerAuth.isAuthorizedPeerUID(nil, expectedUID: currentUID))

        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let spawnCounter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let tunnel = TunnelConfig(
            name: "staging-db",
            group: "Staging",
            host: "bastion.example.com",
            remotePort: 5432,
            localPort: 15432
        )
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [tunnel], spawnCounter: spawnCounter)
        }

        let server = ControlSocketServer(
            store: store,
            socketURL: socketURL,
            expectedUID: currentUID,
            peerUIDResolver: { _ in currentUID &+ 1 }
        )
        try server.start()
        defer { server.stop() }

        let response = await runOnBackground {
            ControlSocketClient(socketURL: socketURL).send(.connect(target: .tunnel("staging-db"), wait: true, timeoutSeconds: 5))
        }
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, .unauthorized)
        XCTAssertTrue(response.tunnels.isEmpty)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 0)
    }

    func testOversizedPayloadRejectedCleanlyWithoutCrashingServer() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let tunnel = TunnelConfig(name: "api", host: "api.example.com", remotePort: 8080, localPort: 18080)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [tunnel])
        }

        let server = ControlSocketServer(store: store, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let oversizedResponse: ControlResponse? = await runOnBackground {
            guard let resolved = try? ControlSocketPOSIX.makeSockAddrUn(path: socketURL.path) else {
                return nil
            }
            var addr = resolved.addr
            let addrLen = resolved.length
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            defer { _ = Darwin.close(fd) }
            ControlSocketPOSIX.configureSocketFD(fd, nonBlocking: false)
            ControlSocketPOSIX.setSocketTimeout(fd, option: SO_RCVTIMEO, seconds: 5.0)
            ControlSocketPOSIX.setSocketTimeout(fd, option: SO_SNDTIMEO, seconds: 5.0)

            let rc = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, addrLen)
                }
            }
            guard rc == 0 else { return nil }

            let oversized = Data(repeating: UInt8(ascii: "A"), count: ControlSocketConstants.maxFrameBytes + 2048) + Data([0x0A])
            _ = try? ConfigFileIO.writeAll(oversized, to: fd)

            if case let .frame(data) = ControlSocketPOSIX.readLineFrame(from: fd, maxBytes: ControlSocketConstants.maxClientResponseBytes) {
                return try? ControlSocketCodec.decode(ControlResponse.self, from: data)
            }
            return nil
        }

        XCTAssertEqual(oversizedResponse?.ok, false)
        XCTAssertEqual(oversizedResponse?.error, .invalidRequest)

        let malformedResponse: ControlResponse? = await runOnBackground {
            guard let resolved = try? ControlSocketPOSIX.makeSockAddrUn(path: socketURL.path) else {
                return nil
            }
            var addr = resolved.addr
            let addrLen = resolved.length
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            defer { _ = Darwin.close(fd) }
            ControlSocketPOSIX.configureSocketFD(fd, nonBlocking: false)
            ControlSocketPOSIX.setSocketTimeout(fd, option: SO_RCVTIMEO, seconds: 5.0)
            let rc = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, addrLen)
                }
            }
            guard rc == 0 else { return nil }
            try? ConfigFileIO.writeAll(Data("{not valid json\n".utf8), to: fd)
            if case let .frame(data) = ControlSocketPOSIX.readLineFrame(from: fd, maxBytes: ControlSocketConstants.maxClientResponseBytes) {
                return try? ControlSocketCodec.decode(ControlResponse.self, from: data)
            }
            return nil
        }
        XCTAssertEqual(malformedResponse?.ok, false)
        XCTAssertEqual(malformedResponse?.error, .invalidRequest)

        // Confirm server still responds normally after oversized & malformed frames.
        let followUp = await runOnBackground {
            ControlSocketClient(socketURL: socketURL).send(.list(target: nil))
        }
        XCTAssertTrue(followUp.ok)
        XCTAssertEqual(followUp.tunnels.map(\.name), ["api"])
    }

    func testEndToEndListStatusConnectWaitFailuresGroupDisconnectAndZeroCredentialLeak() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let secretPassword = "super-secret-password-999"

        let dbID = UUID()
        let stagingDB = TunnelConfig(
            id: dbID,
            name: "staging-db",
            group: "Staging",
            host: "bastion.staging.example",
            user: "ops",
            authMethod: .password,
            rules: [
                ForwardRule(kind: .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432)),
                ForwardRule(kind: .dynamic(localPort: 1080)),
            ]
        )
        let stagingAPI = TunnelConfig(
            name: "staging-api",
            group: "Staging",
            host: "bastion.staging.example",
            authMethod: .key,
            sshKeyPath: "~/.ssh/id_ed25519_staging_secret",
            remotePort: 8080,
            localPort: 18080
        )
        let busyDB = TunnelConfig(
            name: "busy-db",
            group: "Analytics",
            host: "analytics.example",
            remotePort: 5432,
            localPort: 15433
        )
        let slowBox = TunnelConfig(
            name: "slow-box",
            group: "Ops",
            host: "slow.example",
            remotePort: 9000,
            localPort: 19000
        )

        let spawnCounter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let (store, credentialStore) = try await MainActor.run {
            let fixture = try Self.makeStoreFixture(
                in: dir,
                tunnels: [stagingDB, stagingAPI, busyDB, slowBox],
                busyPorts: [15433: (pid: 4242, processName: "postgres")],
                neverReadyPorts: [19000],
                spawnCounter: spawnCounter
            )
            try fixture.credentialStore.setPassword(secretPassword, for: dbID)
            return fixture
        }
        XCTAssertTrue(credentialStore.hasPassword(for: dbID))

        let server = ControlSocketServer(store: store, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        // 1. list --json and verify zero credential/key fields leak
        let listOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "list", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(listOut?.exitCode, 0)
        XCTAssertEqual(listOut?.stderr, "")
        let rawListJSON = try XCTUnwrap(listOut?.stdout)
        XCTAssertFalse(rawListJSON.contains(secretPassword))
        XCTAssertFalse(rawListJSON.contains("id_ed25519_staging_secret"))
        XCTAssertFalse(rawListJSON.contains("\"password\""))
        XCTAssertFalse(rawListJSON.contains("\"sshKeyPath\""))
        XCTAssertFalse(rawListJSON.contains("\"authMethod\""))
        XCTAssertFalse(rawListJSON.contains("\"credentials\""))

        let decodedList = try ControlSocketCodec.decode(ControlResponse.self, from: Data(rawListJSON.utf8))
        XCTAssertTrue(decodedList.ok)
        XCTAssertEqual(decodedList.tunnels.count, 4)
        let listedDB = try XCTUnwrap(decodedList.tunnels.first { $0.id == dbID.uuidString })
        XCTAssertEqual(listedDB.group, "Staging")
        XCTAssertEqual(listedDB.forwards, [
            ControlForwardSummary(kind: "local", bind: "127.0.0.1:15432", target: "127.0.0.1:5432", endpoint: "http://127.0.0.1:15432"),
            ControlForwardSummary(kind: "dynamic", bind: "127.0.0.1:1080", target: nil, endpoint: "socks5h://127.0.0.1:1080"),
        ])

        // 2. status by UUID, case-insensitive name, unique host fallback, ambiguous host, and missing target
        let statusByUUID = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", dbID.uuidString, "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(statusByUUID?.exitCode, 0)

        let statusByHost = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "analytics.example", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(statusByHost?.exitCode, 0)
        let decodedHostStatus = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(statusByHost?.stdout).utf8))
        XCTAssertEqual(decodedHostStatus.tunnels.map(\.name), ["busy-db"])

        let ambiguousHost = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "bastion.staging.example", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(ambiguousHost?.exitCode, 1)
        let decodedAmbiguous = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(ambiguousHost?.stdout).utf8))
        XCTAssertEqual(decodedAmbiguous.error, .ambiguousTarget)

        let notFoundStatus = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "does-not-exist", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(notFoundStatus?.exitCode, 1)
        let decodedNotFound = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(notFoundStatus?.stdout).utf8))
        XCTAssertEqual(decodedNotFound.error, .notFound)

        // 3. connect --wait success + idempotency
        let connectDB = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "STAGING-DB", "--wait", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectDB?.exitCode, 0)
        let decodedConnectDB = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(connectDB?.stdout).utf8))
        XCTAssertTrue(decodedConnectDB.ok)
        XCTAssertEqual(decodedConnectDB.tunnels.count, 1)
        XCTAssertEqual(decodedConnectDB.tunnels[0].state, "connected")
        XCTAssertNotNil(decodedConnectDB.tunnels[0].pid)
        XCTAssertNotNil(decodedConnectDB.tunnels[0].connectedAt)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 1)

        // Re-running connect on already-connected tunnel is idempotent (no respawn)
        let connectDBAgain = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "staging-db", "--wait", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectDBAgain?.exitCode, 0)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 1)

        // 4. connect --group --wait connects remaining tunnel in group
        let connectGroup = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "--group", "staging", "--wait", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectGroup?.exitCode, 0)
        let decodedGroup = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(connectGroup?.stdout).utf8))
        XCTAssertTrue(decodedGroup.ok)
        XCTAssertEqual(decodedGroup.tunnels.map(\.name), ["staging-db", "staging-api"])
        XCTAssertTrue(decodedGroup.tunnels.allSatisfy { $0.state == "connected" })
        XCTAssertEqual(spawnCounter.withLock { $0 }, 2)

        // 5. connect --wait structured failure on localPortInUse (including repeated attempt from .failed state)
        for _ in 0..<2 {
            let connectBusy = await runOnBackground {
                ControlCLI.execute(arguments: ["tunnelbar", "connect", "busy-db", "--wait", "--json"], socketURL: socketURL)
            }
            XCTAssertEqual(connectBusy?.exitCode, 1)
            let decodedBusy = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(connectBusy?.stdout).utf8))
            XCTAssertFalse(decodedBusy.ok)
            XCTAssertEqual(decodedBusy.error, .tunnelFailed)
            XCTAssertEqual(decodedBusy.tunnels.count, 1)
            XCTAssertEqual(decodedBusy.tunnels[0].state, "failed")
            XCTAssertEqual(decodedBusy.tunnels[0].failure?.code, "local_port_in_use")
            XCTAssertEqual(decodedBusy.tunnels[0].failure?.port, 15433)
            XCTAssertEqual(decodedBusy.tunnels[0].failure?.ownerPID, 4242)
            XCTAssertEqual(decodedBusy.tunnels[0].failure?.ownerProcess, "postgres")
        }

        // 6. connect --wait timeout
        let connectTimeout = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "slow-box", "--wait", "--timeout", "1", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectTimeout?.exitCode, 1)
        let decodedTimeout = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(connectTimeout?.stdout).utf8))
        XCTAssertFalse(decodedTimeout.ok)
        XCTAssertEqual(decodedTimeout.error, .timeout)
        XCTAssertEqual(decodedTimeout.tunnels.first?.state, "connecting")

        // 7. human table output includes GROUP when groups exist and failure detail lines
        let humanList = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "list"], socketURL: socketURL)
        }
        XCTAssertEqual(humanList?.exitCode, 0)
        XCTAssertTrue(humanList?.stdout.contains("GROUP") == true)
        XCTAssertTrue(humanList?.stdout.contains("SOCKS5 127.0.0.1:1080") == true)
        XCTAssertTrue(humanList?.stdout.contains("failure: Local port 15433 is already in use by postgres (PID 4242).") == true)

        // 8. disconnect --group and disconnect single tunnel
        let disconnectGroup = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "disconnect", "--group", "Staging", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(disconnectGroup?.exitCode, 0)
        let decodedDiscGroup = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(disconnectGroup?.stdout).utf8))
        XCTAssertTrue(decodedDiscGroup.ok)
        XCTAssertTrue(decodedDiscGroup.tunnels.allSatisfy { $0.state == "disconnected" })

        let disconnectSlow = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "disconnect", "slow-box", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(disconnectSlow?.exitCode, 0)
        let decodedDiscSlow = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(disconnectSlow?.stdout).utf8))
        XCTAssertEqual(decodedDiscSlow.tunnels.first?.state, "disconnected")

        // 9. list --group <missing> returns empty ok list, while status --group <missing> returns not_found
        let emptyGroupList = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "list", "--group", "NonExistent", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(emptyGroupList?.exitCode, 0)
        let decodedEmptyGroupList = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(emptyGroupList?.stdout).utf8))
        XCTAssertTrue(decodedEmptyGroupList.ok)
        XCTAssertTrue(decodedEmptyGroupList.tunnels.isEmpty)

        let missingGroupStatus = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "--group", "NonExistent", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(missingGroupStatus?.exitCode, 1)
        let decodedMissingGroupStatus = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(missingGroupStatus?.stdout).utf8))
        XCTAssertEqual(decodedMissingGroupStatus.error, .notFound)
    }

    func testFlatHumanTableOmitsGroupColumnAndInvalidConfigSettlesImmediately() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let invalidTunnel = TunnelConfig(name: "broken", group: "", host: "", remotePort: 5432, localPort: 15432)
        let okTunnel = TunnelConfig(name: "db", group: "", host: "db.example", remotePort: 5432, localPort: 15434)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [okTunnel, invalidTunnel])
        }

        let server = ControlSocketServer(store: store, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let humanOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "list"], socketURL: socketURL)
        }
        XCTAssertEqual(humanOut?.exitCode, 0)
        XCTAssertFalse(humanOut?.stdout.contains("GROUP") == true)
        XCTAssertTrue(humanOut?.stdout.contains("127.0.0.1:15434 -> 127.0.0.1:5432") == true)

        // Repeated connect --wait on invalid config settles immediately even when failure repeats
        for _ in 0..<2 {
            let started = Date()
            let invalidOut = await runOnBackground {
                ControlCLI.execute(arguments: ["tunnelbar", "connect", "broken", "--wait", "--timeout", "5", "--json"], socketURL: socketURL)
            }
            XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
            XCTAssertEqual(invalidOut?.exitCode, 1)
            let decoded = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(invalidOut?.stdout).utf8))
            XCTAssertEqual(decoded.error, .tunnelFailed)
            XCTAssertEqual(decoded.tunnels.first?.failure?.code, "invalid_configuration")
        }

        // connect --all (without --wait) and disconnect --all (must not stall on already-failed tunnels)
        let connectAllOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "--all", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectAllOut?.exitCode, 0)

        let disconnectStarted = Date()
        let disconnectAllOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "disconnect", "--all", "--json"], socketURL: socketURL)
        }
        XCTAssertLessThan(Date().timeIntervalSince(disconnectStarted), 1.0)
        XCTAssertEqual(disconnectAllOut?.exitCode, 0)
        let decodedDiscAll = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(disconnectAllOut?.stdout).utf8))
        XCTAssertEqual(decodedDiscAll.tunnels.first(where: { $0.name == "db" })?.state, "disconnected")
        XCTAssertTrue(decodedDiscAll.tunnels.allSatisfy { $0.state == "disconnected" || $0.state == "failed" })
    }

    func testStaleSocketRecoveryActiveGuardNonSocketGuardAndCleanUnlink() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [])
        }

        // 1. Refuse to unlink a non-socket file sitting at socketURL
        try Data("do-not-delete".utf8).write(to: socketURL)
        let nonSocketServer = ControlSocketServer(store: store, socketURL: socketURL)
        XCTAssertThrowsError(try nonSocketServer.start()) { error in
            XCTAssertEqual(error as? ControlSocketError, .insecureSocketPath(socketURL.path))
        }
        XCTAssertEqual(try Data(contentsOf: socketURL), Data("do-not-delete".utf8))
        try FileManager.default.removeItem(at: socketURL)

        // 2. Create a stale Unix socket (bound then closed without unlink)
        let staleFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(staleFD, 0)
        let staleResolved = try ControlSocketPOSIX.makeSockAddrUn(path: socketURL.path)
        var addr = staleResolved.addr
        let addrLen = staleResolved.length
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(staleFD, sockPtr, addrLen)
            }
        }
        XCTAssertEqual(bindRC, 0)
        _ = Darwin.close(staleFD)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))

        // Client against stale socket gets app_not_running immediately (exit code 2)
        let staleClientOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(staleClientOut?.exitCode, 2)
        let decodedStale = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(staleClientOut?.stdout).utf8))
        XCTAssertEqual(decodedStale.error, .appNotRunning)

        // 3. Server recovers stale socket cleanly
        let server = ControlSocketServer(store: store, socketURL: socketURL)
        try server.start()
        let healthy = await runOnBackground {
            ControlSocketClient(socketURL: socketURL).send(.list(target: nil))
        }
        XCTAssertTrue(healthy.ok)

        // 4. Second server refuses to clobber active socket
        let secondServer = ControlSocketServer(store: store, socketURL: socketURL)
        XCTAssertThrowsError(try secondServer.start()) { error in
            XCTAssertEqual(error as? ControlSocketError, .socketAlreadyActive(socketURL.path))
        }

        // 5. stop() cleanly unlinks socket
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
    }

    func testMissingSocketReturnsAppNotRunningImmediately() throws {
        let dir = try makeShortTempDirectory()
        let missingSocket = dir.appendingPathComponent("missing.sock", isDirectory: false)

        let started = Date()
        let jsonOutput = ControlCLI.execute(
            arguments: ["tunnelbar", "status", "--json"],
            socketURL: missingSocket
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThan(elapsed, 1.0)
        XCTAssertEqual(jsonOutput?.exitCode, 2)
        XCTAssertEqual(jsonOutput?.stderr, "")
        let decoded = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(jsonOutput?.stdout).utf8))
        XCTAssertFalse(decoded.ok)
        XCTAssertEqual(decoded.error, .appNotRunning)
        XCTAssertEqual(decoded.message, "TunnelBar is not running.")
        XCTAssertTrue(decoded.tunnels.isEmpty)

        let humanOutput = ControlCLI.execute(
            arguments: ["tunnelbar", "status"],
            socketURL: missingSocket
        )
        XCTAssertEqual(humanOutput?.exitCode, 2)
        XCTAssertEqual(humanOutput?.stdout, "")
        XCTAssertEqual(humanOutput?.stderr, "Error: TunnelBar is not running.\n")
    }

    func testCLIArgumentParserAndFinderPSNPassthrough() {
        // GUI launch passthrough: empty args and macOS Finder -psn_* args return nil
        XCTAssertNil(ControlCLI.parse(arguments: ["/Applications/TunnelBar.app/Contents/MacOS/TunnelBar"]))
        XCTAssertNil(ControlCLI.parse(arguments: ["/Applications/TunnelBar.app/Contents/MacOS/TunnelBar", "-psn_0_12345"]))
        XCTAssertNil(ControlCLI.execute(arguments: ["TunnelBar", "-psn_0_99999"]))

        // -psn_* ignored before CLI command
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["TunnelBar", "-psn_0_12345", "list", "--json"]),
            .success(.request(.list(target: nil), jsonOutput: true))
        )

        // Help and version
        XCTAssertEqual(ControlCLI.parse(arguments: ["tunnelbar", "--help"]), .success(.help))
        XCTAssertEqual(ControlCLI.parse(arguments: ["tunnelbar", "-h"]), .success(.help))
        XCTAssertEqual(ControlCLI.parse(arguments: ["tunnelbar", "help"]), .success(.help))
        XCTAssertEqual(ControlCLI.parse(arguments: ["tunnelbar", "connect", "--help"]), .success(.help))
        XCTAssertEqual(ControlCLI.parse(arguments: ["tunnelbar", "--version"]), .success(.version))

        let versionOut = ControlCLI.execute(arguments: ["tunnelbar", "--version"], versionProvider: { "1.2.3" })
        XCTAssertEqual(versionOut, ControlCLIOutput(exitCode: 0, stdout: "TunnelBar 1.2.3\n", stderr: ""))

        // list / status / connect / disconnect variations
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "list", "--group", "Staging", "--json"]),
            .success(.request(.list(target: .group("Staging")), jsonOutput: true))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "list", "--group=Prod"]),
            .success(.request(.list(target: .group("Prod")), jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "status"]),
            .success(.request(.status(target: nil), jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "status", "staging-db", "--json"]),
            .success(.request(.status(target: .tunnel("staging-db")), jsonOutput: true))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "status", "--", "-leading-dash"]),
            .success(.request(.status(target: .tunnel("-leading-dash")), jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "connect", "staging-db", "--wait", "--timeout", "25", "--json"]),
            .success(.request(.connect(target: .tunnel("staging-db"), wait: true, timeoutSeconds: 25), jsonOutput: true))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "connect", "--group=Staging", "--wait", "--timeout=120"]),
            .success(.request(.connect(target: .group("Staging"), wait: true, timeoutSeconds: 60), jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "connect", "--all", "--wait"]),
            .success(.request(.connect(target: .all, wait: true, timeoutSeconds: 15), jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "disconnect", "--all", "--json"]),
            .success(.request(.disconnect(target: .all), jsonOutput: true))
        )

        // Invalid CLI arguments exit with code 2
        let invalidCases: [[String]] = [
            ["tunnelbar", "bogus"],
            ["tunnelbar", "list", "extra-arg"],
            ["tunnelbar", "status", "db", "--group", "Staging"],
            ["tunnelbar", "connect"],
            ["tunnelbar", "connect", "--all", "--group", "Staging"],
            ["tunnelbar", "connect", "db", "--timeout", "0"],
            ["tunnelbar", "connect", "db", "--timeout", "abc"],
            ["tunnelbar", "disconnect"],
            ["tunnelbar", "disconnect", "db", "--wait"],
            ["tunnelbar", "connect", "--group", ""],
        ]
        for args in invalidCases {
            let output = ControlCLI.execute(arguments: args)
            XCTAssertEqual(output?.exitCode, 2, "Expected exit code 2 for \(args)")
        }

        // Invalid CLI arguments with --json return structured JSON error with exit code 2
        let jsonErrOut = ControlCLI.execute(arguments: ["tunnelbar", "connect", "--json"])
        XCTAssertEqual(jsonErrOut?.exitCode, 2)
        XCTAssertTrue(jsonErrOut?.stdout.contains("\"error\":\"invalid_request\"") == true)
    }
}
