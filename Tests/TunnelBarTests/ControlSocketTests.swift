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

    func testLaunchIdempotencyColdWaitNoWaitMissingBundleAndTimeout() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let fakeBundleURL = dir.appendingPathComponent("TunnelBar.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: fakeBundleURL.appendingPathComponent("Contents/MacOS", isDirectory: true),
            withIntermediateDirectories: true
        )
        let fakeExec = fakeBundleURL.appendingPathComponent("Contents/MacOS/TunnelBar", isDirectory: false)
        try Data().write(to: fakeExec)
        let symlinkExec = dir.appendingPathComponent("tunnelbar-link", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkExec, withDestinationURL: fakeExec)

        // Enclosing .app resolution works through symlinks and falls back when outside an .app
        XCTAssertEqual(
            ControlCLI.resolveAppBundleURL(executableURL: symlinkExec, fallbackBundleURL: dir.appendingPathComponent("Missing.app")),
            fakeBundleURL.resolvingSymlinksInPath()
        )
        XCTAssertNil(
            ControlCLI.resolveAppBundleURL(
                executableURL: dir.appendingPathComponent("bare-bin"),
                fallbackBundleURL: dir.appendingPathComponent("Missing.app")
            )
        )

        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [])
        }

        // 1. Missing app bundle -> exit 2 app_not_running
        let missingBundleOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "launch", "--json"],
                socketURL: socketURL,
                appBundleURLProvider: { nil },
                appLauncher: { _ in
                    XCTFail("Launcher must not be invoked when bundle is missing")
                    return false
                }
            )
        }
        XCTAssertEqual(missingBundleOut?.exitCode, 2)
        let decodedMissing = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(missingBundleOut?.stdout).utf8))
        XCTAssertEqual(decodedMissing.error, .appNotRunning)

        // 2. Launcher failure -> exit 2 app_not_running
        let launchFailOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "launch", "--json"],
                socketURL: socketURL,
                appBundleURLProvider: { fakeBundleURL },
                appLauncher: { _ in false }
            )
        }
        XCTAssertEqual(launchFailOut?.exitCode, 2)
        let decodedFail = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(launchFailOut?.stdout).utf8))
        XCTAssertEqual(decodedFail.error, .appNotRunning)

        // 3. --no-wait succeeds immediately without waiting for socket
        let noWaitLaunched = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let noWaitOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "launch", "--no-wait", "--json"],
                socketURL: socketURL,
                appBundleURLProvider: { fakeBundleURL },
                appLauncher: { url in
                    noWaitLaunched.withLock { $0 = url }
                    return true
                }
            )
        }
        XCTAssertEqual(noWaitOut?.exitCode, 0)
        XCTAssertEqual(noWaitLaunched.withLock { $0 }, fakeBundleURL)
        let decodedNoWait = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(noWaitOut?.stdout).utf8))
        XCTAssertTrue(decodedNoWait.ok)
        XCTAssertEqual(decodedNoWait.message, "Launched TunnelBar.")

        // 4. Cold launch timeout -> exit 1 .timeout
        let timeoutOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "launch", "--timeout", "1", "--json"],
                socketURL: socketURL,
                appBundleURLProvider: { fakeBundleURL },
                appLauncher: { _ in true },
                pollIntervalSeconds: 0.02
            )
        }
        XCTAssertEqual(timeoutOut?.exitCode, 1)
        let decodedTimeout = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(timeoutOut?.stdout).utf8))
        XCTAssertEqual(decodedTimeout.error, .timeout)

        // 5. Cold launch + --wait succeeds once server comes up
        let server = ControlSocketServer(store: store, socketURL: socketURL)
        defer { server.stop() }
        let launchCount = OSAllocatedUnfairLock<Int>(initialState: 0)

        let coldWaitOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "launch", "--wait", "--timeout", "5", "--json"],
                socketURL: socketURL,
                appBundleURLProvider: { fakeBundleURL },
                appLauncher: { _ in
                    launchCount.withLock { $0 += 1 }
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08) {
                        try? server.start()
                    }
                    return true
                },
                pollIntervalSeconds: 0.02
            )
        }
        XCTAssertEqual(coldWaitOut?.exitCode, 0)
        XCTAssertEqual(launchCount.withLock { $0 }, 1)
        let decodedCold = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(coldWaitOut?.stdout).utf8))
        XCTAssertTrue(decodedCold.ok)
        XCTAssertEqual(decodedCold.message, "TunnelBar is running.")

        // 6. Idempotent launch when already running skips appLauncher completely
        let alreadyRunningOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "launch", "--json"],
                socketURL: socketURL,
                appBundleURLProvider: { nil },
                appLauncher: { _ in
                    XCTFail("Launcher must not be invoked when TunnelBar is already running")
                    return false
                }
            )
        }
        XCTAssertEqual(alreadyRunningOut?.exitCode, 0)
        let decodedAlready = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(alreadyRunningOut?.stdout).utf8))
        XCTAssertTrue(decodedAlready.ok)
        XCTAssertEqual(decodedAlready.message, "TunnelBar is already running.")

        // 7. launch argument parsing validation
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "launch", "--timeout=120"]),
            .success(.launch(wait: true, timeoutSeconds: 60, jsonOutput: false))
        )
        XCTAssertEqual(ControlCLI.execute(arguments: ["tunnelbar", "launch", "--wait", "--no-wait"])?.exitCode, 2)
        XCTAssertEqual(ControlCLI.execute(arguments: ["tunnelbar", "launch", "--timeout", "0"])?.exitCode, 2)
        XCTAssertEqual(ControlCLI.execute(arguments: ["tunnelbar", "launch", "extra"])?.exitCode, 2)
    }

    func testStatusDiagnosticsSanitizationLinkQualityAndDefaultOmission() async throws {
        // 1. Pure sanitizer checks: ANSI/control stripping, home redaction, password redaction, line & byte caps
        let rawStderr = [
            "\u{1B}[31mLoad key \"/Users/alice/.ssh/id_ed25519\": bad permissions\u{1B}[0m",
            "\u{1B}]0;ssh bastion\u{07}\tBad owner on /Users/alice/.ssh/config\u{00}\u{07}",
            "Safe sibling path /Users/alice2/.ssh/config stays intact; exact /Users/alice",
            "alice@bastion's password: super-secret-password",
            "Enter passphrase for key '/Users/alice/.ssh/id_rsa': top-secret-passphrase",
            "TUNNELBAR_PASSWORD=inline-secret",
            "Permission denied (publickey,password).",
            "debug1: Authentications that can continue: publickey,password",
            "   \u{1B}[0m\t   ",
            String(repeating: "x", count: 300),
        ].joined(separator: "\n")

        let sanitized = ControlDiagnosticsSanitizer.sanitizeStderr(rawStderr, homeDirectory: "/Users/alice")
        XCTAssertEqual(sanitized.count, 9)
        XCTAssertEqual(sanitized[0], "Load key \"~/.ssh/id_ed25519\": bad permissions")
        XCTAssertEqual(sanitized[1], "Bad owner on ~/.ssh/config")
        XCTAssertEqual(sanitized[2], "Safe sibling path /Users/alice2/.ssh/config stays intact; exact ~")
        XCTAssertEqual(sanitized[3], "[redacted]")
        XCTAssertEqual(sanitized[4], "[redacted]")
        XCTAssertEqual(sanitized[5], "[redacted]")
        XCTAssertEqual(sanitized[6], "Permission denied (publickey,password).")
        XCTAssertEqual(sanitized[7], "debug1: Authentications that can continue: publickey,password")
        XCTAssertEqual(sanitized[8].count, 240)
        XCTAssertTrue(sanitized[8].hasSuffix("…"))
        XCTAssertFalse(sanitized.joined(separator: "\n").contains("super-secret-password"))
        XCTAssertFalse(sanitized.joined(separator: "\n").contains("top-secret-passphrase"))
        XCTAssertFalse(sanitized.joined(separator: "\n").contains("inline-secret"))

        // 20-line tail cap
        let thirtyLines = (1...30).map { "log line \($0)" }.joined(separator: "\n")
        let cappedLines = ControlDiagnosticsSanitizer.sanitizeStderr(thirtyLines, homeDirectory: "/Users/alice")
        XCTAssertEqual(cappedLines.count, 20)
        XCTAssertEqual(cappedLines.first, "log line 11")
        XCTAssertEqual(cappedLines.last, "log line 30")

        // 4 KiB UTF-8 byte budget cap keeps the newest tail
        let longLines = (1...25).map { idx in
            let prefix = String(format: "%02d-", idx)
            return prefix + String(repeating: "a", count: 237)
        }.joined(separator: "\n")
        let byteCapped = ControlDiagnosticsSanitizer.sanitizeStderr(longLines, homeDirectory: "/Users/alice")
        XCTAssertLessThanOrEqual(byteCapped.count, 20)
        XCTAssertTrue(byteCapped.last?.hasPrefix("25-") == true)
        let joinedUTF8Bytes = byteCapped.joined(separator: "\n").utf8.count
        XCTAssertLessThanOrEqual(joinedUTF8Bytes, ControlDiagnosticsSanitizer.maxTotalBytes)
        XCTAssertGreaterThan(byteCapped.count, 10)

        // Backward-compatible legacy status request without includeDiagnostics
        let legacyDecoded = try ControlSocketCodec.decode(
            ControlRequest.self,
            from: Data(#"{"command":"status","target":{"kind":"tunnel","value":"db"}}"#.utf8)
        )
        XCTAssertEqual(legacyDecoded, .status(target: .tunnel("db"), includeDiagnostics: false))

        // 2. End-to-end socket status --diagnostics vs default status and list
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let tunnel = TunnelConfig(name: "diag-db", host: "bastion.example", remotePort: 5432, localPort: 15432)
        let blockedTunnel = TunnelConfig(name: "icmp-box", host: "icmp.example", remotePort: 8080, localPort: 18080)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [tunnel, blockedTunnel])
        }

        let currentHome = NSHomeDirectory()
        await MainActor.run {
            let item = store.items[0]
            item.setState(.connected(pid: 51_000, connectedAt: Date(timeIntervalSince1970: 1_766_672_000)))
            item.setLinkQuality(TunnelLinkQualitySnapshot(
                grade: .good,
                latestRTTMilliseconds: 12.5,
                jitterMilliseconds: 1.2,
                rollingPacketLossPercent: 0.0,
                rttHistoryMilliseconds: [12.5],
                filledBarCount: 4,
                updatedAt: Date(timeIntervalSince1970: 1_766_672_000)
            ))
            item.stderrBuffer.append(
                "\u{1B}[33mWarning: reading \(currentHome)/.ssh/known_hosts\u{1B}[0m\n"
                    + "ops@bastion's password: secret-never-shown\n"
                    + "channel 3: open failed: connect failed: Connection refused\n"
            )

            let blockedItem = store.items[1]
            blockedItem.setState(.connected(pid: 51_001, connectedAt: Date(timeIntervalSince1970: 1_766_672_000)))
            blockedItem.setLinkQuality(TunnelLinkQualitySnapshot(
                grade: .icmpBlocked,
                latestRTTMilliseconds: nil,
                jitterMilliseconds: nil,
                rollingPacketLossPercent: 100.0,
                rttHistoryMilliseconds: [],
                filledBarCount: 0,
                updatedAt: Date(timeIntervalSince1970: 1_766_672_000)
            ))
        }

        let server = ControlSocketServer(store: store, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        // Default status and list omit linkQuality and recentStderr
        for cmd in [["tunnelbar", "status", "diag-db", "--json"], ["tunnelbar", "list", "--json"]] {
            let out = await runOnBackground {
                ControlCLI.execute(arguments: cmd, socketURL: socketURL)
            }
            XCTAssertEqual(out?.exitCode, 0)
            let raw = try XCTUnwrap(out?.stdout)
            XCTAssertFalse(raw.contains("\"linkQuality\""))
            XCTAssertFalse(raw.contains("\"recentStderr\""))
            let decoded = try ControlSocketCodec.decode(ControlResponse.self, from: Data(raw.utf8))
            XCTAssertNil(decoded.tunnels.first?.linkQuality)
            XCTAssertNil(decoded.tunnels.first?.recentStderr)
        }

        // status --diagnostics --json includes linkQuality & sanitized recentStderr
        let diagJSONOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "diag-db", "--diagnostics", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(diagJSONOut?.exitCode, 0)
        let diagRaw = try XCTUnwrap(diagJSONOut?.stdout)
        XCTAssertFalse(diagRaw.contains("secret-never-shown"))
        XCTAssertFalse(diagRaw.contains(currentHome))
        let decodedDiag = try ControlSocketCodec.decode(ControlResponse.self, from: Data(diagRaw.utf8))
        XCTAssertEqual(
            decodedDiag.tunnels.first?.linkQuality,
            ControlLinkQualitySummary(grade: "good", rttMs: 12.5, jitterMs: 1.2, packetLossPercent: 0.0)
        )
        XCTAssertEqual(decodedDiag.tunnels.first?.recentStderr, [
            "Warning: reading ~/.ssh/known_hosts",
            "[redacted]",
            "channel 3: open failed: connect failed: Connection refused",
        ])

        // status --diagnostics human output formats link telemetry and stderr lines
        let diagHumanOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "status", "--diagnostics"], socketURL: socketURL)
        }
        XCTAssertEqual(diagHumanOut?.exitCode, 0)
        let humanText = try XCTUnwrap(diagHumanOut?.stdout)
        XCTAssertTrue(humanText.contains("  link: good 12.5 ms (jitter ±1.2 ms, loss 0%)"))
        XCTAssertTrue(humanText.contains("  link: icmp_blocked (loss 100%)"))
        XCTAssertTrue(humanText.contains("  stderr:\n    Warning: reading ~/.ssh/known_hosts"))
    }

    func testAddCommandDryRunExplicitFromSSHValidationAndSecurityGuards() async throws {
        // ControlForwardSpec rejects remote type in JSON decoding
        XCTAssertThrowsError(try ControlSocketCodec.decode(
            ControlForwardSpec.self,
            from: Data(#"{"type":"remote","localPort":8080,"remotePort":80}"#.utf8)
        ))

        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let existing = TunnelConfig(name: "existing", host: "existing.example", remotePort: 5432, localPort: 15432)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [existing])
        }
        let existingKeyPath = dir.appendingPathComponent("id_ed25519_secret_key", isDirectory: false).path

        let server = ControlSocketServer(
            store: store,
            socketURL: socketURL,
            fileExists: { $0 == existingKeyPath }
        )
        try server.start()
        defer { server.stop() }

        let configURL = dir.appendingPathComponent("config.json", isDirectory: false)
        let beforeDryRunData = try Data(contentsOf: configURL)

        // 1. --dry-run validates & previews without mutating store or config.json
        let dryRunOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "add",
                    "--name", "preview-db",
                    "--group", "Staging",
                    "--host", "bastion.example",
                    "--user", "ops",
                    "--ssh-port", "2222",
                    "--key", existingKeyPath,
                    "-L", "16432:[::1]:5432",
                    "-D", "11080",
                    "--auto-connect",
                    "--auto-reconnect", "on",
                    "--probe-quality", "off",
                    "--dry-run",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(dryRunOut?.exitCode, 0)
        let dryRaw = try XCTUnwrap(dryRunOut?.stdout)
        XCTAssertFalse(dryRaw.contains("id_ed25519_secret_key"))
        XCTAssertFalse(dryRaw.contains("\"sshKeyPath\""))
        XCTAssertFalse(dryRaw.contains("\"authMethod\""))
        let decodedDry = try ControlSocketCodec.decode(ControlResponse.self, from: Data(dryRaw.utf8))
        XCTAssertTrue(decodedDry.ok)
        XCTAssertEqual(decodedDry.message, "Dry run: tunnel would be added.")
        XCTAssertEqual(decodedDry.tunnels.first?.forwards, [
            ControlForwardSummary(kind: "local", bind: "127.0.0.1:16432", target: "[::1]:5432", endpoint: "http://127.0.0.1:16432"),
            ControlForwardSummary(kind: "dynamic", bind: "127.0.0.1:11080", target: nil, endpoint: "socks5h://127.0.0.1:11080"),
        ])
        let countAfterDry = await MainActor.run { store.items.count }
        XCTAssertEqual(countAfterDry, 1)
        XCTAssertEqual(try Data(contentsOf: configURL), beforeDryRunData)

        // 2. Live add with explicit -L (IPv6) + -D persists key-auth tunnel and leaks no key path
        let liveAddOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "add",
                    "--name", "multi-db",
                    "--group", "Staging",
                    "--host", "bastion.example",
                    "--user", "ops",
                    "--ssh-port", "2222",
                    "--key", existingKeyPath,
                    "-L", "16432:[::1]:5432",
                    "-D", "11080",
                    "--auto-connect",
                    "--auto-reconnect", "on",
                    "--probe-quality", "off",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(liveAddOut?.exitCode, 0)
        let liveRaw = try XCTUnwrap(liveAddOut?.stdout)
        XCTAssertFalse(liveRaw.contains("id_ed25519_secret_key"))
        XCTAssertFalse(liveRaw.contains("\"password\""))
        XCTAssertFalse(liveRaw.contains("\"sshKeyPath\""))
        XCTAssertFalse(liveRaw.contains("\"authMethod\""))
        XCTAssertFalse(liveRaw.contains("\"credentials\""))

        let persistedConfig = ConfigFileIO(fileURL: configURL).load().config
        let addedTunnel = try XCTUnwrap(persistedConfig.tunnels.first { $0.name == "multi-db" })
        XCTAssertEqual(addedTunnel.authMethod, .key)
        XCTAssertEqual(addedTunnel.group, "Staging")
        XCTAssertEqual(addedTunnel.host, "bastion.example")
        XCTAssertEqual(addedTunnel.user, "ops")
        XCTAssertEqual(addedTunnel.sshPort, 2222)
        XCTAssertEqual(addedTunnel.sshKeyPath, existingKeyPath)
        XCTAssertEqual(addedTunnel.enabled, true)
        XCTAssertEqual(addedTunnel.autoReconnect, true)
        XCTAssertEqual(addedTunnel.probeConnectionQuality, false)
        XCTAssertEqual(addedTunnel.rules.map(\.kind), [
            .local(localPort: 16432, remoteBindAddress: "::1", remotePort: 5432),
            .dynamic(localPort: 11080),
        ])

        // 3. --from-ssh with explicit overrides and extra -D forward
        let fromSSHOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "add",
                    "--name", "imported-api",
                    "--group", "Prod",
                    "--from-ssh", "ssh -N -L 17000:10.0.0.5:8080 -p 2200 ops@old.example",
                    "--host", "jump.prod.example",
                    "-D", "17080",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(fromSSHOut?.exitCode, 0)
        let persistedAfterImport = ConfigFileIO(fileURL: configURL).load().config
        let importedTunnel = try XCTUnwrap(persistedAfterImport.tunnels.first { $0.name == "imported-api" })
        XCTAssertEqual(importedTunnel.host, "jump.prod.example")
        XCTAssertEqual(importedTunnel.user, "ops")
        XCTAssertEqual(importedTunnel.sshPort, 2200)
        XCTAssertEqual(importedTunnel.group, "Prod")
        XCTAssertEqual(importedTunnel.rules.map(\.kind), [
            .local(localPort: 17000, remoteBindAddress: "10.0.0.5", remotePort: 8080),
            .dynamic(localPort: 17080),
        ])

        // 4. Duplicate local port (cross-tunnel and intra-tunnel) -> invalid_configuration exit 1
        for dupArgs in [
            [
                "tunnelbar", "add",
                "--name", "dup",
                "--host", "bastion.example",
                "-L", "15432:127.0.0.1:5432",
                "--json",
            ],
            [
                "tunnelbar", "add",
                "--name", "intra-dup",
                "--host", "bastion.example",
                "-L", "19500:127.0.0.1:80",
                "-L", "19500:127.0.0.1:81",
                "--json",
            ],
        ] {
            let dupPortOut = await runOnBackground {
                ControlCLI.execute(arguments: dupArgs, socketURL: socketURL)
            }
            XCTAssertEqual(dupPortOut?.exitCode, 1)
            let decodedDup = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(dupPortOut?.stdout).utf8))
            XCTAssertEqual(decodedDup.error, .invalidConfiguration)
        }

        // 5. Missing identity file -> invalid_configuration exit 1
        let missingKeyOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "add",
                    "--name", "bad-key",
                    "--host", "bastion.example",
                    "--key", "/nonexistent/id_rsa",
                    "-D", "19080",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(missingKeyOut?.exitCode, 1)
        let decodedMissingKey = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(missingKeyOut?.stdout).utf8))
        XCTAssertEqual(decodedMissingKey.error, .invalidConfiguration)

        // 6. -R and --password rejected at CLI boundary with exit 2
        let rejectedAddCases: [[String]] = [
            ["tunnelbar", "add", "--host", "h", "-R", "8080:127.0.0.1:80", "--json"],
            ["tunnelbar", "add", "--host", "h", "-R8080:127.0.0.1:80", "--json"],
            ["tunnelbar", "add", "--from-ssh", "ssh -N -R 8080:127.0.0.1:80 h", "--json"],
            ["tunnelbar", "add", "--host", "h", "-D", "1080", "--password", "secret", "--json"],
            ["tunnelbar", "add", "--host", "h", "-D", "1080", "--password=secret", "--json"],
            ["tunnelbar", "add", "--host", "h", "--json"],
            ["tunnelbar", "add", "-D", "1080", "--json"],
        ]
        for args in rejectedAddCases {
            let out = ControlCLI.execute(arguments: args, socketURL: socketURL)
            XCTAssertEqual(out?.exitCode, 2, "Expected exit 2 for \(args)")
        }
    }

    func testUpdateMetadataPreservesSessionConnectionReconnectsDryRunAndPasswordAuthGuards() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let configURL = dir.appendingPathComponent("config.json", isDirectory: false)
        let secretPassword = "pw-auth-secret-keep-intact"

        let keyTunnelID = UUID()
        let keyTunnel = TunnelConfig(
            id: keyTunnelID,
            name: "app-db",
            group: "Staging",
            host: "bastion.example",
            sshPort: 2222,
            user: "ops",
            authMethod: .key,
            sshKeyPath: "/valid/key",
            remotePort: 5432,
            localPort: 15432
        )
        let pwTunnelID = UUID()
        let pwTunnel = TunnelConfig(
            id: pwTunnelID,
            name: "legacy-pw",
            group: "Legacy",
            host: "legacy.example",
            user: "admin",
            authMethod: .password,
            remotePort: 3306,
            localPort: 13306
        )

        let spawnCounter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let (store, credentialStore) = try await MainActor.run {
            let fixture = try Self.makeStoreFixture(
                in: dir,
                tunnels: [keyTunnel, pwTunnel],
                spawnCounter: spawnCounter
            )
            try fixture.credentialStore.setPassword(secretPassword, for: pwTunnelID)
            return fixture
        }

        let server = ControlSocketServer(
            store: store,
            socketURL: socketURL,
            fileExists: { _ in true }
        )
        try server.start()
        defer { server.stop() }

        // Connect keyTunnel so we can verify metadata vs connection updates on an active session
        let connectOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "app-db", "--wait", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectOut?.exitCode, 0)
        let initialPID = try ControlSocketCodec.decode(
            ControlResponse.self,
            from: Data(try XCTUnwrap(connectOut?.stdout).utf8)
        ).tunnels.first?.pid
        XCTAssertNotNil(initialPID)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 1)

        // 1. Metadata-only --dry-run leaves config and active session untouched
        let beforeDryData = try Data(contentsOf: configURL)
        let metaDryOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "update", "app-db", "--group", "Prod", "--dry-run", "--json"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(metaDryOut?.exitCode, 0)
        let decodedMetaDry = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(metaDryOut?.stdout).utf8))
        XCTAssertEqual(decodedMetaDry.message, "Dry run: tunnel would be updated.")
        XCTAssertEqual(decodedMetaDry.tunnels.first?.group, "Prod")
        XCTAssertEqual(try Data(contentsOf: configURL), beforeDryData)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 1)

        // 2. Live metadata-only update preserves live SSH session without respawn
        let metaLiveOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "update", "app-db",
                    "--name", "app-db-renamed",
                    "--clear-group",
                    "--auto-connect",
                    "--auto-reconnect", "off",
                    "--probe-quality", "on",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(metaLiveOut?.exitCode, 0)
        let decodedMetaLive = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(metaLiveOut?.stdout).utf8))
        XCTAssertEqual(decodedMetaLive.tunnels.first?.name, "app-db-renamed")
        XCTAssertEqual(decodedMetaLive.tunnels.first?.group, "")
        XCTAssertEqual(decodedMetaLive.tunnels.first?.state, "connected")
        XCTAssertEqual(decodedMetaLive.tunnels.first?.pid, initialPID)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 1)

        let persistedAfterMeta = ConfigFileIO(fileURL: configURL).load().config
        let metaItem = try XCTUnwrap(persistedAfterMeta.tunnels.first { $0.id == keyTunnelID })
        XCTAssertEqual(metaItem.name, "app-db-renamed")
        XCTAssertEqual(metaItem.group, "")
        XCTAssertEqual(metaItem.enabled, true)
        XCTAssertEqual(metaItem.autoReconnect, false)
        XCTAssertEqual(metaItem.probeConnectionQuality, true)

        // 3. Connection-spec --dry-run warns about reconnect without mutating or respawning
        let beforeConnDryData = try Data(contentsOf: configURL)
        let connDryOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "update", "app-db-renamed",
                    "-L", "15433:127.0.0.1:5432",
                    "--dry-run",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(connDryOut?.exitCode, 0)
        let decodedConnDry = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(connDryOut?.stdout).utf8))
        XCTAssertEqual(decodedConnDry.message, "Dry run: tunnel would be updated and reconnected.")
        XCTAssertEqual(try Data(contentsOf: configURL), beforeConnDryData)
        XCTAssertEqual(spawnCounter.withLock { $0 }, 1)

        // 4. Live connection-spec update reconnects active tunnel
        let connLiveOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "update", "app-db-renamed",
                    "--host", "bastion2.example",
                    "--clear-user",
                    "--clear-ssh-port",
                    "--clear-key",
                    "-L", "15433:127.0.0.1:5432",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(connLiveOut?.exitCode, 0)
        // Wait briefly for async reconnect spawn to complete
        let deadline = Date().addingTimeInterval(2.0)
        while spawnCounter.withLock({ $0 }) < 2 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(spawnCounter.withLock { $0 }, 2)
        let persistedAfterConn = ConfigFileIO(fileURL: configURL).load().config
        let connItem = try XCTUnwrap(persistedAfterConn.tunnels.first { $0.id == keyTunnelID })
        XCTAssertEqual(connItem.host, "bastion2.example")
        XCTAssertEqual(connItem.user, "")
        XCTAssertNil(connItem.sshPort)
        XCTAssertEqual(connItem.sshKeyPath, "")
        XCTAssertEqual(connItem.locallyBoundPorts, [15433])

        // Verify --auto-reconnect inherit & --probe-quality inherit clear per-tunnel overrides back to nil
        let inheritOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "update", "app-db-renamed",
                    "--auto-reconnect=inherit",
                    "--probe-quality=inherit",
                    "--no-auto-connect",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(inheritOut?.exitCode, 0)
        let persistedAfterInherit = ConfigFileIO(fileURL: configURL).load().config
        let inheritItem = try XCTUnwrap(persistedAfterInherit.tunnels.first { $0.id == keyTunnelID })
        XCTAssertNil(inheritItem.autoReconnect)
        XCTAssertNil(inheritItem.probeConnectionQuality)
        XCTAssertEqual(inheritItem.enabled, false)

        // 5. Password-auth tunnel: --key and --clear-key rejected with invalid_configuration exit 1
        for keyArgs in [
            ["tunnelbar", "update", "legacy-pw", "--key", "/some/key", "--json"],
            ["tunnelbar", "update", "legacy-pw", "--clear-key", "--json"],
        ] {
            let out = await runOnBackground {
                ControlCLI.execute(arguments: keyArgs, socketURL: socketURL)
            }
            XCTAssertEqual(out?.exitCode, 1)
            let decoded = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(out?.stdout).utf8))
            XCTAssertEqual(decoded.error, .invalidConfiguration)
        }

        // 6. Password-auth tunnel: metadata & port update succeeds and preserves authMethod + saved password
        let pwUpdateOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "update", "legacy-pw",
                    "--group", "Ops",
                    "-L", "13307:127.0.0.1:3306",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(pwUpdateOut?.exitCode, 0)
        let pwRaw = try XCTUnwrap(pwUpdateOut?.stdout)
        XCTAssertFalse(pwRaw.contains(secretPassword))
        let persistedPW = try XCTUnwrap(ConfigFileIO(fileURL: configURL).load().config.tunnels.first { $0.id == pwTunnelID })
        XCTAssertEqual(persistedPW.authMethod, .password)
        XCTAssertEqual(persistedPW.group, "Ops")
        XCTAssertEqual(persistedPW.locallyBoundPorts, [13307])
        XCTAssertEqual(credentialStore.password(for: pwTunnelID), secretPassword)

        // 7. Invalid CLI forms for update exit 2
        let invalidUpdateCases: [[String]] = [
            ["tunnelbar", "update"],
            ["tunnelbar", "update", "legacy-pw"],
            ["tunnelbar", "update", "legacy-pw", "--dry-run"],
            ["tunnelbar", "update", "--all", "--group", "Prod"],
            ["tunnelbar", "update", "legacy-pw", "--group", "A", "--clear-group"],
            ["tunnelbar", "update", "legacy-pw", "--password", "secret"],
            ["tunnelbar", "update", "legacy-pw", "-R", "8080:127.0.0.1:80"],
        ]
        for args in invalidUpdateCases {
            XCTAssertEqual(ControlCLI.execute(arguments: args, socketURL: socketURL)?.exitCode, 2, "Expected exit 2 for \(args)")
        }
    }

    func testDeleteDryRunLiveDrainCredentialScrubAndBulkRejection() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let configURL = dir.appendingPathComponent("config.json", isDirectory: false)
        let pwID = UUID()
        let pwTunnel = TunnelConfig(
            id: pwID,
            name: "ephemeral-db",
            group: "Temp",
            host: "db.example",
            authMethod: .password,
            remotePort: 5432,
            localPort: 15432
        )

        let (store, credentialStore) = try await MainActor.run {
            let fixture = try Self.makeStoreFixture(in: dir, tunnels: [pwTunnel])
            try fixture.credentialStore.setPassword("scrub-me-secret", for: pwID)
            return fixture
        }

        let server = ControlSocketServer(store: store, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        // Connect tunnel so it has a live active process
        let connectOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "connect", "ephemeral-db", "--wait", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(connectOut?.exitCode, 0)
        let liveProcess = await MainActor.run { store.item(for: pwID)?.activeProcess }
        XCTAssertNotNil(liveProcess)
        XCTAssertEqual(liveProcess?.hasExited, false)

        // 1. --dry-run leaves tunnel, active process, config.json, and credential untouched
        let beforeDryData = try Data(contentsOf: configURL)
        let dryOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "delete", "ephemeral-db", "--dry-run", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(dryOut?.exitCode, 0)
        let decodedDry = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(dryOut?.stdout).utf8))
        XCTAssertEqual(decodedDry.message, "Dry run: tunnel would be deleted.")
        XCTAssertEqual(decodedDry.tunnels.first?.id, pwID.uuidString)
        XCTAssertEqual(liveProcess?.hasExited, false)
        XCTAssertEqual(try Data(contentsOf: configURL), beforeDryData)
        XCTAssertTrue(credentialStore.hasPassword(for: pwID))
        let countAfterDry = await MainActor.run { store.items.count }
        XCTAssertEqual(countAfterDry, 1)

        // 2. Reject --all and --group on delete (exit 2)
        for args in [
            ["tunnelbar", "delete", "--all", "--json"],
            ["tunnelbar", "delete", "--group", "Temp", "--json"],
            ["tunnelbar", "delete", "--group=Temp", "--json"],
            ["tunnelbar", "delete", "--json"],
        ] {
            XCTAssertEqual(ControlCLI.execute(arguments: args, socketURL: socketURL)?.exitCode, 2, "Expected exit 2 for \(args)")
        }

        // 3. Live delete terminates active process, removes tunnel from config.json, and scrubs password
        let deleteOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "delete", "ephemeral-db", "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(deleteOut?.exitCode, 0)
        let decodedDelete = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(deleteOut?.stdout).utf8))
        XCTAssertTrue(decodedDelete.ok)
        XCTAssertEqual(decodedDelete.tunnels.first?.id, pwID.uuidString)
        XCTAssertEqual(liveProcess?.hasExited, true)
        let remainingCount = await MainActor.run { store.items.count }
        XCTAssertEqual(remainingCount, 0)
        let persistedAfterDelete = ConfigFileIO(fileURL: configURL).load().config
        XCTAssertTrue(persistedAfterDelete.tunnels.isEmpty)
        XCTAssertFalse(credentialStore.hasPassword(for: pwID))

        // 4. Verify -- separator supports leading-dash tunnel names in update & delete and human output shows message
        let dashAddOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "add", "--name", "-dash-box", "--host", "dash.example", "-D", "19090"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(dashAddOut?.exitCode, 0)
        XCTAssertTrue(dashAddOut?.stdout.contains("Added tunnel '-dash-box'.") == true)
        XCTAssertTrue(dashAddOut?.stdout.contains("SOCKS5 127.0.0.1:19090") == true)

        let dashUpdateOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "update", "--group", "Edge", "--", "-dash-box", "--json"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(dashUpdateOut?.exitCode, 2, "Options after -- must be treated as positional arguments")

        let dashUpdateValidOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "update", "--group", "Edge", "--json", "--", "-dash-box"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(dashUpdateValidOut?.exitCode, 0)

        let dashDeleteOut = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "delete", "--json", "--", "-dash-box"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(dashDeleteOut?.exitCode, 0)
        let remainingAfterDashDelete = await MainActor.run { store.items.count }
        XCTAssertEqual(remainingAfterDashDelete, 0)
    }

    func testReadOnlyNewerSchemaConfigRejectsAddUpdateAndDeleteWithoutModifyingDisk() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let configURL = dir.appendingPathComponent("config.json", isDirectory: false)
        let tunnelID = UUID()
        let v4Payload = """
        {
          "version": 4,
          "tunnels": [
            {
              "id": "\(tunnelID.uuidString)",
              "name": "future-db",
              "group": "Future",
              "host": "future.example",
              "rules": [
                {
                  "type": "local",
                  "localPort": 15432,
                  "remoteBindAddress": "127.0.0.1",
                  "remotePort": 5432
                }
              ]
            }
          ],
          "global": {}
        }
        """
        let originalBytes = Data(v4Payload.utf8)
        try originalBytes.write(to: configURL)

        let store = await MainActor.run {
            let configStore = ConfigStore(io: ConfigFileIO(fileURL: configURL))
            XCTAssertTrue(configStore.isReadOnly)
            return TunnelStore(
                configStore: configStore,
                credentialStore: CredentialStore(fileURL: dir.appendingPathComponent("credentials.json")),
                enableSystemMonitors: false
            )
        }

        let server = ControlSocketServer(store: store, socketURL: socketURL, fileExists: { _ in true })
        try server.start()
        defer { server.stop() }

        let mutations: [[String]] = [
            ["tunnelbar", "add", "--name", "new", "--host", "h.example", "-D", "1080", "--json"],
            ["tunnelbar", "add", "--name", "new", "--host", "h.example", "-D", "1080", "--dry-run", "--json"],
            ["tunnelbar", "update", "future-db", "--name", "changed", "--json"],
            ["tunnelbar", "update", "future-db", "--name", "changed", "--dry-run", "--json"],
            ["tunnelbar", "delete", "future-db", "--json"],
            ["tunnelbar", "delete", "future-db", "--dry-run", "--json"],
        ]

        for args in mutations {
            let out = await runOnBackground {
                ControlCLI.execute(arguments: args, socketURL: socketURL)
            }
            XCTAssertEqual(out?.exitCode, 1, "Expected exit 1 for \(args)")
            let decoded = try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(out?.stdout).utf8))
            XCTAssertFalse(decoded.ok)
            XCTAssertEqual(decoded.error, .readOnlyConfig, "Expected read_only_config for \(args)")
        }

        XCTAssertEqual(try Data(contentsOf: configURL), originalBytes)
    }

    func testWorkspaceModelExternalMutationSyncClearsStaleDraftsAndUpdatesSelection() async throws {
        let dir = try makeShortTempDirectory()
        let socketURL = dir.appendingPathComponent("control.sock", isDirectory: false)
        let (store, _) = try await MainActor.run {
            try Self.makeStoreFixture(in: dir, tunnels: [])
        }
        let workspace = await MainActor.run {
            TunnelWorkspaceModel(store: store, configStore: store.configStore)
        }

        let server = ControlSocketServer(
            store: store,
            socketURL: socketURL,
            fileExists: { _ in true },
            onMutation: { [weak workspace] mutation in
                switch mutation {
                case let .added(id):
                    workspace?.syncExternalAdd(id: id)
                case let .updated(config):
                    workspace?.syncExternalUpdate(config: config)
                case let .deleted(id):
                    workspace?.syncExternalDelete(id: id)
                }
            }
        )
        try server.start()
        defer { server.stop() }

        // 1. Adding first tunnel via CLI populates selectedTunnelID on empty workspace
        let add1Out = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "add", "--name", "first", "--host", "one.example", "-L", "15432:127.0.0.1:5432", "--json"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(add1Out?.exitCode, 0)
        let firstIDString = try XCTUnwrap(
            try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(add1Out?.stdout).utf8)).tunnels.first?.id
        )
        let firstID = try XCTUnwrap(UUID(uuidString: firstIDString))
        let selectedAfterFirstAdd = await MainActor.run { workspace.selectedTunnelID }
        XCTAssertEqual(selectedAfterFirstAdd, firstID)

        // Adding second tunnel preserves current valid selection
        let add2Out = await runOnBackground {
            ControlCLI.execute(
                arguments: ["tunnelbar", "add", "--name", "second", "--host", "two.example", "-D", "11080", "--json"],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(add2Out?.exitCode, 0)
        let secondIDString = try XCTUnwrap(
            try ControlSocketCodec.decode(ControlResponse.self, from: Data(try XCTUnwrap(add2Out?.stdout).utf8)).tunnels.first?.id
        )
        let secondID = try XCTUnwrap(UUID(uuidString: secondIDString))
        let selectedAfterSecondAdd = await MainActor.run { workspace.selectedTunnelID }
        XCTAssertEqual(selectedAfterSecondAdd, firstID)

        // 2. Dirty draft + pending debounced name save are cleared/cancelled by external update
        await MainActor.run {
            workspace.updateConnectionField(for: firstID) { $0.host = "stale-unsaved.example" }
            workspace.updateName(for: firstID, name: "stale-pending-name")
            XCTAssertTrue(workspace.isDirty(id: firstID))
        }

        let updateOut = await runOnBackground {
            ControlCLI.execute(
                arguments: [
                    "tunnelbar", "update", firstID.uuidString,
                    "--name", "cli-updated",
                    "--host", "fresh.example",
                    "--json",
                ],
                socketURL: socketURL
            )
        }
        XCTAssertEqual(updateOut?.exitCode, 0)

        // Sleep past the 300ms debounce timer to prove the stale name save task was cancelled
        try await Task.sleep(for: .milliseconds(400))

        await MainActor.run {
            XCTAssertFalse(workspace.isDirty(id: firstID))
            XCTAssertNil(workspace.drafts[firstID])
            XCTAssertEqual(workspace.draft(for: firstID)?.host, "fresh.example")
            XCTAssertEqual(workspace.draft(for: firstID)?.name, "cli-updated")
            XCTAssertEqual(store.item(for: firstID)?.config.name, "cli-updated")
        }

        // 3. External delete clears draft for deleted tunnel and moves selection to remaining valid tunnel
        await MainActor.run {
            workspace.updateConnectionField(for: firstID) { $0.host = "another-stale-draft.example" }
            XCTAssertTrue(workspace.isDirty(id: firstID))
        }

        let deleteFirstOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "delete", firstID.uuidString, "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(deleteFirstOut?.exitCode, 0)

        await MainActor.run {
            XCTAssertNil(workspace.drafts[firstID])
            XCTAssertEqual(workspace.selectedTunnelID, secondID)
        }

        // Deleting the final tunnel clears selection to nil
        let deleteSecondOut = await runOnBackground {
            ControlCLI.execute(arguments: ["tunnelbar", "delete", secondID.uuidString, "--json"], socketURL: socketURL)
        }
        XCTAssertEqual(deleteSecondOut?.exitCode, 0)
        let selectedWhenEmpty = await MainActor.run { workspace.selectedTunnelID }
        XCTAssertNil(selectedWhenEmpty)
    }

    func testSkillCLIArgumentParsingAndHelpOutput() throws {
        // Main help includes skill subcommands
        let mainHelp = ControlCLI.execute(arguments: ["tunnelbar", "--help"])
        XCTAssertEqual(mainHelp?.exitCode, 0)
        XCTAssertTrue(mainHelp?.stdout.contains("tunnelbar skill show [--json]") == true)
        XCTAssertTrue(mainHelp?.stdout.contains("tunnelbar skill install [--skill-dir <dir>]... [--dry-run] [--json]") == true)

        // Skill help variants
        for helpArgs in [
            ["tunnelbar", "skill"],
            ["tunnelbar", "skill", "--help"],
            ["tunnelbar", "skill", "-h"],
            ["tunnelbar", "skill", "help"],
            ["tunnelbar", "skill", "show", "--help"],
            ["tunnelbar", "skill", "install", "-h"],
        ] {
            XCTAssertEqual(ControlCLI.parse(arguments: helpArgs), .success(.skillHelp), "Expected skillHelp for \(helpArgs)")
            let out = ControlCLI.execute(arguments: helpArgs)
            XCTAssertEqual(out?.exitCode, 0)
            XCTAssertEqual(out?.stderr, "")
            XCTAssertTrue(out?.stdout.contains("tunnelbar skill show [--json]") == true)
            XCTAssertTrue(out?.stdout.contains("tunnelbar skill install [--skill-dir <dir>]... [--dry-run] [--json]") == true)
        }

        // Valid skill show & install parses
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "skill", "show"]),
            .success(.skillShow(jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "skill", "show", "--json"]),
            .success(.skillShow(jsonOutput: true))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: ["tunnelbar", "skill", "install"]),
            .success(.skillInstall(skillDirs: [], dryRun: false, jsonOutput: false))
        )
        XCTAssertEqual(
            ControlCLI.parse(arguments: [
                "tunnelbar", "skill", "install",
                "--skill-dir", "/tmp/skills-a",
                "--skill-dir=/tmp/skills-b",
                "--dry-run",
                "--json",
            ]),
            .success(.skillInstall(
                skillDirs: ["/tmp/skills-a", "/tmp/skills-b"],
                dryRun: true,
                jsonOutput: true
            ))
        )

        // Unknown subcommands, flags, and missing/empty values exit 2
        let invalidCases: [[String]] = [
            ["tunnelbar", "skill", "bogus"],
            ["tunnelbar", "skill", "--unknown"],
            ["tunnelbar", "skill", "show", "--dry-run"],
            ["tunnelbar", "skill", "show", "extra"],
            ["tunnelbar", "skill", "install", "--unknown"],
            ["tunnelbar", "skill", "install", "extra"],
            ["tunnelbar", "skill", "install", "--skill-dir"],
            ["tunnelbar", "skill", "install", "--skill-dir", ""],
            ["tunnelbar", "skill", "install", "--skill-dir", "   "],
            ["tunnelbar", "skill", "install", "--skill-dir="],
        ]
        for args in invalidCases {
            let out = ControlCLI.execute(arguments: args)
            XCTAssertEqual(out?.exitCode, 2, "Expected exit code 2 for \(args)")
            XCTAssertEqual(out?.stdout, "")
            XCTAssertTrue(out?.stderr.hasPrefix("Error: ") == true)
        }

        let jsonInvalid = ControlCLI.execute(arguments: ["tunnelbar", "skill", "bogus", "--json"])
        XCTAssertEqual(jsonInvalid?.exitCode, 2)
        XCTAssertEqual(jsonInvalid?.stderr, "")
        let decodedErr = try ControlSocketCodec.decode(
            ControlResponse.self,
            from: Data(try XCTUnwrap(jsonInvalid?.stdout).utf8)
        )
        XCTAssertFalse(decodedErr.ok)
        XCTAssertEqual(decodedErr.error, .invalidRequest)
    }

    func testSkillShowHumanJSONVersionParsingAndMissingBundle() throws {
        // YAML frontmatter version parsing edge cases
        XCTAssertEqual(
            ControlSkillManager.parseVersion(fromSkillMarkdown: "---\nname: tunnelbar\nversion: 2.0.0\n---\n# Body\n"),
            "2.0.0"
        )
        XCTAssertEqual(
            ControlSkillManager.parseVersion(fromSkillMarkdown: "\u{FEFF}---\r\nversion: \"2.1.0\"\r\n---\r\nBody"),
            "2.1.0"
        )
        XCTAssertEqual(
            ControlSkillManager.parseVersion(fromSkillMarkdown: "---\nmetadata:\n  version: 9.9.9\nversion: '2.2.0'\n---\nversion: 3.0.0\n"),
            "2.2.0"
        )
        XCTAssertNil(ControlSkillManager.parseVersion(fromSkillMarkdown: "---\nmetadata:\n  version: 9.9.9\n---\nversion: 3.0.0\n"))
        XCTAssertNil(ControlSkillManager.parseVersion(fromSkillMarkdown: "---\nversion: \"\"\n---\n"))
        XCTAssertNil(ControlSkillManager.parseVersion(fromSkillMarkdown: "---\nversion: 2.0.0\n"))
        XCTAssertNil(ControlSkillManager.parseVersion(fromSkillMarkdown: "# No frontmatter\nversion: 2.0.0\n"))

        let dir = try makeShortTempDirectory()
        let missingSocket = dir.appendingPathComponent("does-not-exist.sock", isDirectory: false)
        let skillDir = dir.appendingPathComponent("bundled-skill", isDirectory: true)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)

        let markdown = """
        ---
        name: tunnelbar
        description: Test bundled skill.
        version: 2.0.0
        ---

        # TunnelBar CLI control
        """
        try Data(markdown.utf8).write(to: skillDir.appendingPathComponent("SKILL.md", isDirectory: false))

        // Human output emits raw SKILL.md verbatim with trailing newline, completely offline
        let humanOut = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "show"],
            socketURL: missingSocket,
            skillDirectoryProvider: { skillDir }
        )
        XCTAssertEqual(humanOut?.exitCode, 0)
        XCTAssertEqual(humanOut?.stderr, "")
        XCTAssertEqual(humanOut?.stdout, markdown + "\n")

        // JSON output is single-line deterministic JSON decoding into ControlSkillShowResult
        let jsonOut = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "show", "--json"],
            socketURL: missingSocket,
            skillDirectoryProvider: { skillDir }
        )
        XCTAssertEqual(jsonOut?.exitCode, 0)
        XCTAssertEqual(jsonOut?.stderr, "")
        let rawJSON = try XCTUnwrap(jsonOut?.stdout)
        XCTAssertTrue(rawJSON.hasSuffix("\n"))
        XCTAssertFalse(rawJSON.dropLast().contains("\n"))
        let decodedShow = try ControlSocketCodec.decode(ControlSkillShowResult.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(decodedShow.ok, true)
        XCTAssertEqual(decodedShow.skill, "tunnelbar")
        XCTAssertEqual(decodedShow.version, "2.0.0")
        XCTAssertEqual(decodedShow.source, skillDir.resolvingSymlinksInPath().standardizedFileURL.path)
        XCTAssertEqual(decodedShow.content, markdown)

        // Missing bundled skill -> exit 2 in both human and JSON modes
        let missingHuman = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "show"],
            socketURL: missingSocket,
            skillDirectoryProvider: { nil }
        )
        XCTAssertEqual(missingHuman?.exitCode, 2)
        XCTAssertEqual(missingHuman?.stdout, "")
        XCTAssertTrue(missingHuman?.stderr.hasPrefix("Error: ") == true)

        let missingJSON = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "show", "--json"],
            socketURL: missingSocket,
            skillDirectoryProvider: { nil }
        )
        XCTAssertEqual(missingJSON?.exitCode, 2)
        XCTAssertEqual(missingJSON?.stderr, "")
        let decodedMissing = try ControlSocketCodec.decode(
            ControlResponse.self,
            from: Data(try XCTUnwrap(missingJSON?.stdout).utf8)
        )
        XCTAssertFalse(decodedMissing.ok)
        XCTAssertEqual(decodedMissing.error, .invalidRequest)

        // Symlinked SKILL.md is rejected with exit 1
        let symlinkSkillDir = dir.appendingPathComponent("symlink-skill", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkSkillDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkSkillDir.appendingPathComponent("SKILL.md", isDirectory: false),
            withDestinationURL: skillDir.appendingPathComponent("SKILL.md", isDirectory: false)
        )
        let symlinkShow = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "show"],
            socketURL: missingSocket,
            skillDirectoryProvider: { symlinkSkillDir }
        )
        XCTAssertEqual(symlinkShow?.exitCode, 1)
        XCTAssertTrue(symlinkShow?.stderr.hasPrefix("Error: ") == true)
    }

    func testSkillInstallDryRunLiveFilteringIdempotencyDeduplicationRollbackAndSelfOverwriteGuards() throws {
        let fm = FileManager.default
        let dir = try makeShortTempDirectory()
        let missingSocket = dir.appendingPathComponent("missing.sock", isDirectory: false)

        // Build source skill directory with valid files + excluded junk + symlinks
        let sourceParent = dir.appendingPathComponent("source-parent", isDirectory: true)
        let sourceSkill = sourceParent.appendingPathComponent("tunnelbar", isDirectory: true)
        let sourceEvals = sourceSkill.appendingPathComponent("evals", isDirectory: true)
        let sourcePycache = sourceSkill.appendingPathComponent("__pycache__", isDirectory: true)
        let sourceOnlyJunk = sourceSkill.appendingPathComponent("only-junk", isDirectory: true)
        let outsideDir = dir.appendingPathComponent("outside-secret", isDirectory: true)

        for folder in [sourceEvals, sourcePycache, sourceOnlyJunk, outsideDir] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        let skillMarkdown = "---\nname: tunnelbar\nversion: 2.0.0\n---\n\n# TunnelBar Skill\n"
        let triggerJSON = "{\"cases\":[{\"prompt\":\"list tunnels\"}]}\n"
        try Data(skillMarkdown.utf8).write(to: sourceSkill.appendingPathComponent("SKILL.md"))
        try Data(triggerJSON.utf8).write(to: sourceEvals.appendingPathComponent("trigger_cases.json"))
        try Data("junk".utf8).write(to: sourceSkill.appendingPathComponent(".DS_Store"))
        try Data("junk".utf8).write(to: sourceEvals.appendingPathComponent(".DS_Store"))
        try Data("bytecode".utf8).write(to: sourceEvals.appendingPathComponent("helper.pyc"))
        try Data("bytecode".utf8).write(to: sourcePycache.appendingPathComponent("mod.pyc"))
        try Data("ignored".utf8).write(to: sourcePycache.appendingPathComponent("readme.txt"))
        try Data("junk".utf8).write(to: sourceOnlyJunk.appendingPathComponent(".DS_Store"))
        try Data("secret".utf8).write(to: outsideDir.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(
            at: sourceSkill.appendingPathComponent("link.md"),
            withDestinationURL: sourceSkill.appendingPathComponent("SKILL.md")
        )
        try fm.createSymbolicLink(
            at: sourceEvals.appendingPathComponent("outside-link"),
            withDestinationURL: outsideDir
        )

        // 1. Default skill parent directory detection against disposable fake home
        let fakeHome = dir.appendingPathComponent("fake-home", isDirectory: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        XCTAssertEqual(
            ControlSkillManager.defaultSkillParentDirectories(homeDirectory: fakeHome),
            [fakeHome.appendingPathComponent(".agents/skills", isDirectory: true)]
        )
        let fakeClaude = fakeHome.appendingPathComponent(".claude/skills", isDirectory: true)
        let fakeGemini = fakeHome.appendingPathComponent(".gemini/config/skills", isDirectory: true)
        let fakeCodexFile = fakeHome.appendingPathComponent(".codex/skills", isDirectory: false)
        try fm.createDirectory(at: fakeClaude, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeGemini, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHome.appendingPathComponent(".codex", isDirectory: true), withIntermediateDirectories: true)
        try Data("not-a-dir".utf8).write(to: fakeCodexFile)
        XCTAssertEqual(
            ControlSkillManager.defaultSkillParentDirectories(homeDirectory: fakeHome),
            [fakeClaude, fakeGemini]
        )

        // 2. --dry-run creates zero files/dirs and emits expected human & JSON output
        let dryParent = dir.appendingPathComponent("nonexistent/agent-skills", isDirectory: true)
        let expectedDryPath = dir.resolvingSymlinksInPath()
            .appendingPathComponent("nonexistent/agent-skills/tunnelbar", isDirectory: false).path

        let dryHuman = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "install", "--skill-dir", dryParent.path, "--dry-run"],
            socketURL: missingSocket,
            skillDirectoryProvider: { sourceSkill }
        )
        XCTAssertEqual(dryHuman?.exitCode, 0)
        XCTAssertEqual(dryHuman?.stderr, "")
        XCTAssertEqual(
            dryHuman?.stdout,
            "[dry-run] Would install skill 'tunnelbar' (v2.0.0) to:\n  \(expectedDryPath)\n"
        )
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("nonexistent").path))

        let dryJSON = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "install", "--skill-dir=\(dryParent.path)", "--dry-run", "--json"],
            socketURL: missingSocket,
            skillDirectoryProvider: { sourceSkill }
        )
        XCTAssertEqual(dryJSON?.exitCode, 0)
        let decodedDry = try ControlSocketCodec.decode(
            ControlSkillInstallResult.self,
            from: Data(try XCTUnwrap(dryJSON?.stdout).utf8)
        )
        XCTAssertTrue(decodedDry.ok)
        XCTAssertEqual(decodedDry.skill, "tunnelbar")
        XCTAssertEqual(decodedDry.version, "2.0.0")
        XCTAssertTrue(decodedDry.dryRun)
        XCTAssertEqual(decodedDry.installedPaths, [expectedDryPath])
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("nonexistent").path))

        // 3. Live install copies regular files only, skips junk/symlinks, and deduplicates symlink-equivalent targets
        let targetA = dir.appendingPathComponent("target-a", isDirectory: true)
        let targetB = dir.appendingPathComponent("target-b", isDirectory: true)
        let targetASymlink = dir.appendingPathComponent("target-a-alias", isDirectory: true)
        try fm.createDirectory(at: targetA, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: targetASymlink, withDestinationURL: targetA)

        let liveOut = ControlCLI.execute(
            arguments: [
                "tunnelbar", "skill", "install",
                "--skill-dir", targetA.path,
                "--skill-dir=\(targetASymlink.path)",
                "--skill-dir", targetB.path,
            ],
            socketURL: missingSocket,
            skillDirectoryProvider: { sourceSkill }
        )
        XCTAssertEqual(liveOut?.exitCode, 0)
        XCTAssertEqual(liveOut?.stderr, "")
        let canonicalTargetADest = targetA.resolvingSymlinksInPath().appendingPathComponent("tunnelbar").path
        let canonicalTargetBDest = targetB.resolvingSymlinksInPath().appendingPathComponent("tunnelbar").path
        XCTAssertEqual(
            liveOut?.stdout,
            "Installed skill 'tunnelbar' (v2.0.0):\n  \(canonicalTargetADest)\n  \(canonicalTargetBDest)\n"
        )

        for destRootPath in [canonicalTargetADest, canonicalTargetBDest] {
            let destRoot = URL(fileURLWithPath: destRootPath, isDirectory: true)
            let copiedSkill = destRoot.appendingPathComponent("SKILL.md")
            let copiedEvals = destRoot.appendingPathComponent("evals/trigger_cases.json")

            var skillStat = stat()
            XCTAssertEqual(Darwin.lstat(copiedSkill.path, &skillStat), 0)
            XCTAssertEqual(skillStat.st_mode & S_IFMT, S_IFREG)
            XCTAssertEqual(try String(contentsOf: copiedSkill, encoding: .utf8), skillMarkdown)

            var evalsStat = stat()
            XCTAssertEqual(Darwin.lstat(copiedEvals.path, &evalsStat), 0)
            XCTAssertEqual(evalsStat.st_mode & S_IFMT, S_IFREG)
            XCTAssertEqual(try String(contentsOf: copiedEvals, encoding: .utf8), triggerJSON)

            // Excluded files, directories, and symlinks must not be copied
            XCTAssertFalse(fm.fileExists(atPath: destRoot.appendingPathComponent(".DS_Store").path))
            XCTAssertFalse(fm.fileExists(atPath: destRoot.appendingPathComponent("evals/.DS_Store").path))
            XCTAssertFalse(fm.fileExists(atPath: destRoot.appendingPathComponent("evals/helper.pyc").path))
            XCTAssertFalse(fm.fileExists(atPath: destRoot.appendingPathComponent("__pycache__").path))
            XCTAssertFalse(fm.fileExists(atPath: destRoot.appendingPathComponent("only-junk").path))

            var linkStat = stat()
            XCTAssertNotEqual(Darwin.lstat(destRoot.appendingPathComponent("link.md").path, &linkStat), 0)
            XCTAssertNotEqual(Darwin.lstat(destRoot.appendingPathComponent("evals/outside-link").path, &linkStat), 0)
        }

        // Zero leftover .tunnelbar-skill-stage-* directories
        for parent in [targetA, targetB] {
            let entries = try fm.contentsOfDirectory(atPath: parent.path)
            XCTAssertFalse(entries.contains { $0.hasPrefix(".tunnelbar-skill-stage-") })
        }

        // 4. Idempotent rerun removes stale files, replaces dangling symlinks cleanly, and leaves no stage dirs
        let staleFile = targetA.appendingPathComponent("tunnelbar/obsolete.txt")
        try Data("stale".utf8).write(to: staleFile)
        try fm.removeItem(at: targetB.appendingPathComponent("tunnelbar"))
        try fm.createSymbolicLink(
            at: targetB.appendingPathComponent("tunnelbar"),
            withDestinationURL: dir.appendingPathComponent("dangling-target")
        )

        let rerunJSON = ControlCLI.execute(
            arguments: [
                "tunnelbar", "skill", "install",
                "--skill-dir", targetA.path,
                "--skill-dir", targetB.path,
                "--json",
            ],
            socketURL: missingSocket,
            skillDirectoryProvider: { sourceSkill }
        )
        XCTAssertEqual(rerunJSON?.exitCode, 0)
        let decodedRerun = try ControlSocketCodec.decode(
            ControlSkillInstallResult.self,
            from: Data(try XCTUnwrap(rerunJSON?.stdout).utf8)
        )
        XCTAssertFalse(decodedRerun.dryRun)
        XCTAssertEqual(decodedRerun.installedPaths, [canonicalTargetADest, canonicalTargetBDest])
        XCTAssertFalse(fm.fileExists(atPath: staleFile.path))
        var replacedStat = stat()
        XCTAssertEqual(Darwin.lstat(canonicalTargetBDest, &replacedStat), 0)
        XCTAssertEqual(replacedStat.st_mode & S_IFMT, S_IFDIR)
        for parent in [targetA, targetB] {
            let entries = try fm.contentsOfDirectory(atPath: parent.path)
            XCTAssertFalse(entries.contains { $0.hasPrefix(".tunnelbar-skill-stage-") })
        }

        // 5. Rollback restores previous skill directory intact if atomic swap fails
        let rollbackParent = dir.appendingPathComponent("rollback-target", isDirectory: true)
        let rollbackDest = rollbackParent.appendingPathComponent("tunnelbar", isDirectory: true)
        try fm.createDirectory(at: rollbackDest, withIntermediateDirectories: true)
        let previousContent = "previous-installed-skill-content"
        try Data(previousContent.utf8).write(to: rollbackDest.appendingPathComponent("SKILL.md"))

        XCTAssertThrowsError(
            try ControlSkillManager.installSkill(
                from: sourceSkill,
                into: [rollbackParent],
                dryRun: false,
                renameStagedIntoDestination: { _, _ in EACCES }
            )
        ) { error in
            guard case .ioFailed = error as? ControlSkillError else {
                return XCTFail("Expected .ioFailed, got \(error)")
            }
        }
        XCTAssertEqual(
            try String(contentsOf: rollbackDest.appendingPathComponent("SKILL.md"), encoding: .utf8),
            previousContent
        )
        let rollbackEntries = try fm.contentsOfDirectory(atPath: rollbackParent.path)
        XCTAssertFalse(rollbackEntries.contains { $0.hasPrefix(".tunnelbar-skill-stage-") })

        // 6. Invalid target directories (regular file, non-directory ancestor, broken symlink) -> exit 1
        let regularFile = dir.appendingPathComponent("not-a-dir", isDirectory: false)
        try Data("hello".utf8).write(to: regularFile)
        let brokenParentLink = dir.appendingPathComponent("broken-parent-link", isDirectory: true)
        try fm.createSymbolicLink(at: brokenParentLink, withDestinationURL: dir.appendingPathComponent("no-such-dir"))

        let invalidFileOut = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "install", "--skill-dir", regularFile.path, "--json"],
            socketURL: missingSocket,
            skillDirectoryProvider: { sourceSkill }
        )
        XCTAssertEqual(invalidFileOut?.exitCode, 1)
        let decodedInvalidFile = try ControlSocketCodec.decode(
            ControlResponse.self,
            from: Data(try XCTUnwrap(invalidFileOut?.stdout).utf8)
        )
        XCTAssertEqual(decodedInvalidFile.error, .invalidRequest)

        for badParent in [
            regularFile,
            regularFile.appendingPathComponent("nested", isDirectory: true),
            brokenParentLink,
        ] {
            XCTAssertThrowsError(
                try ControlSkillManager.installSkill(from: sourceSkill, into: [badParent], dryRun: false)
            ) { error in
                guard case .invalidTargetDirectory = error as? ControlSkillError else {
                    return XCTFail("Expected .invalidTargetDirectory for \(badParent.path), got \(error)")
                }
            }
        }

        // 7. Self-overwrite protection (direct, inside source, and symlinked aliases) -> exit 1
        let symlinkToSourceParent = dir.appendingPathComponent("alias-source-parent", isDirectory: true)
        let symlinkToSourceSkill = dir.appendingPathComponent("alias-source-skill", isDirectory: true)
        let targetWithSourceSymlinkChild = dir.appendingPathComponent("target-child-points-to-source", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkToSourceParent, withDestinationURL: sourceParent)
        try fm.createSymbolicLink(at: symlinkToSourceSkill, withDestinationURL: sourceSkill)
        try fm.createDirectory(at: targetWithSourceSymlinkChild, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: targetWithSourceSymlinkChild.appendingPathComponent("tunnelbar"),
            withDestinationURL: sourceSkill
        )

        let forbiddenTargets: [URL] = [
            sourceParent,
            symlinkToSourceParent,
            sourceSkill,
            symlinkToSourceSkill,
            sourceEvals,
            sourceSkill.appendingPathComponent("new-nested/sub", isDirectory: true),
            symlinkToSourceSkill.appendingPathComponent("new-nested/sub", isDirectory: true),
            targetWithSourceSymlinkChild,
        ]
        for forbidden in forbiddenTargets {
            XCTAssertThrowsError(
                try ControlSkillManager.installSkill(from: sourceSkill, into: [forbidden], dryRun: false),
                "Expected self-overwrite rejection for \(forbidden.path)"
            ) { error in
                guard case .selfOverwriteForbidden = error as? ControlSkillError else {
                    return XCTFail("Expected .selfOverwriteForbidden for \(forbidden.path), got \(error)")
                }
            }

            let cliForbidden = ControlCLI.execute(
                arguments: ["tunnelbar", "skill", "install", "--skill-dir", forbidden.path, "--json"],
                socketURL: missingSocket,
                skillDirectoryProvider: { sourceSkill }
            )
            XCTAssertEqual(cliForbidden?.exitCode, 1, "Expected exit 1 for forbidden target \(forbidden.path)")
        }

        // Source SKILL.md remains intact after all rejected attempts
        XCTAssertEqual(try String(contentsOf: sourceSkill.appendingPathComponent("SKILL.md"), encoding: .utf8), skillMarkdown)

        // 8. Default dirs provider integration when --skill-dir is omitted
        let defaultInstallTarget = dir.appendingPathComponent("default-target", isDirectory: true)
        let defaultInstallOut = ControlCLI.execute(
            arguments: ["tunnelbar", "skill", "install", "--json"],
            socketURL: missingSocket,
            skillDirectoryProvider: { sourceSkill },
            defaultSkillDirsProvider: { [defaultInstallTarget] }
        )
        XCTAssertEqual(defaultInstallOut?.exitCode, 0)
        XCTAssertTrue(fm.fileExists(atPath: defaultInstallTarget.appendingPathComponent("tunnelbar/SKILL.md").path))
    }

    func testLocateBundledSkillDirectoryResolutionOrderAndSymlinkedExecutable() throws {
        let fm = FileManager.default
        let dir = try makeShortTempDirectory()

        func writeSkill(at skillDir: URL, marker: String) throws {
            try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
            let content = "---\nname: tunnelbar\nversion: 2.0.0\n---\n\(marker)\n"
            try Data(content.utf8).write(to: skillDir.appendingPathComponent("SKILL.md"))
        }

        // 1. Enclosing .app bundle resolved through symlinked executable (e.g. /opt/homebrew/bin/tunnelbar)
        let appBundle = dir.appendingPathComponent("Apps/TunnelBar.app", isDirectory: true)
        let appExec = appBundle.appendingPathComponent("Contents/MacOS/TunnelBar", isDirectory: false)
        let appSkill = appBundle.appendingPathComponent("Contents/Resources/skills/tunnelbar", isDirectory: true)
        try fm.createDirectory(at: appExec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: appExec)
        try writeSkill(at: appSkill, marker: "from-enclosing-app")

        let binDir = dir.appendingPathComponent("homebrew/bin", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        let symlinkedCLI = binDir.appendingPathComponent("tunnelbar", isDirectory: false)
        try fm.createSymbolicLink(at: symlinkedCLI, withDestinationURL: appExec)

        // Create competing candidates for priorities 2, 3, and 4
        let resourceRoot = dir.appendingPathComponent("main-res", isDirectory: true)
        let resourceSkill = resourceRoot.appendingPathComponent("skills/tunnelbar", isDirectory: true)
        try writeSkill(at: resourceSkill, marker: "from-main-resource")

        let fallbackBundle = dir.appendingPathComponent("fallback/TunnelBar.app", isDirectory: true)
        let fallbackSkill = fallbackBundle.appendingPathComponent("Contents/Resources/skills/tunnelbar", isDirectory: true)
        try writeSkill(at: fallbackSkill, marker: "from-fallback-app")

        let checkoutRoot = dir.appendingPathComponent("checkout", isDirectory: true)
        let checkoutSkill = checkoutRoot.appendingPathComponent("skills/tunnelbar", isDirectory: true)
        try writeSkill(at: checkoutSkill, marker: "from-checkout")
        let nestedCWD = checkoutRoot.appendingPathComponent("Sources/TunnelBar/Core", isDirectory: true)
        try fm.createDirectory(at: nestedCWD, withIntermediateDirectories: true)

        let emptyDir = dir.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let bareExec = emptyDir.appendingPathComponent("bare-bin", isDirectory: false)
        try Data().write(to: bareExec)

        // Priority 1: enclosing .app via symlinked executable beats everything else
        let located1 = ControlSkillManager.locateBundledSkillDirectory(
            executableURL: symlinkedCLI,
            mainResourceURL: resourceRoot,
            fallbackBundleURL: fallbackBundle,
            currentDirectoryURL: nestedCWD
        )
        XCTAssertEqual(located1, appSkill.resolvingSymlinksInPath().standardizedFileURL)

        // Priority 2: mainResourceURL beats fallback bundle and checkout
        let located2 = ControlSkillManager.locateBundledSkillDirectory(
            executableURL: bareExec,
            mainResourceURL: resourceRoot,
            fallbackBundleURL: fallbackBundle,
            currentDirectoryURL: nestedCWD
        )
        XCTAssertEqual(located2, resourceSkill.resolvingSymlinksInPath().standardizedFileURL)

        // Priority 3: fallbackBundleURL beats checkout
        let located3 = ControlSkillManager.locateBundledSkillDirectory(
            executableURL: bareExec,
            mainResourceURL: emptyDir,
            fallbackBundleURL: fallbackBundle,
            currentDirectoryURL: nestedCWD
        )
        XCTAssertEqual(located3, fallbackSkill.resolvingSymlinksInPath().standardizedFileURL)

        // Priority 4a: ancestor checkout walk from currentDirectoryURL
        let located4a = ControlSkillManager.locateBundledSkillDirectory(
            executableURL: bareExec,
            mainResourceURL: nil,
            fallbackBundleURL: emptyDir.appendingPathComponent("Missing.app", isDirectory: true),
            currentDirectoryURL: nestedCWD
        )
        XCTAssertEqual(located4a, checkoutSkill.resolvingSymlinksInPath().standardizedFileURL)

        // Priority 4b: ancestor checkout walk from executableURL (.build/arm64-apple-macosx/debug/TunnelBar)
        let swiftBuildExec = checkoutRoot
            .appendingPathComponent(".build/arm64-apple-macosx/debug/TunnelBar", isDirectory: false)
        try fm.createDirectory(at: swiftBuildExec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: swiftBuildExec)
        let located4b = ControlSkillManager.locateBundledSkillDirectory(
            executableURL: swiftBuildExec,
            mainResourceURL: nil,
            fallbackBundleURL: emptyDir.appendingPathComponent("Missing.app", isDirectory: true),
            currentDirectoryURL: emptyDir
        )
        XCTAssertEqual(located4b, checkoutSkill.resolvingSymlinksInPath().standardizedFileURL)

        // Symlinked SKILL.md is rejected during lookup
        let symlinkResRoot = dir.appendingPathComponent("symlink-res", isDirectory: true)
        let symlinkSkillDir = symlinkResRoot.appendingPathComponent("skills/tunnelbar", isDirectory: true)
        try fm.createDirectory(at: symlinkSkillDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: symlinkSkillDir.appendingPathComponent("SKILL.md"),
            withDestinationURL: checkoutSkill.appendingPathComponent("SKILL.md")
        )
        let locatedSymlinkOnly = ControlSkillManager.locateBundledSkillDirectory(
            executableURL: bareExec,
            mainResourceURL: symlinkResRoot,
            fallbackBundleURL: emptyDir.appendingPathComponent("Missing.app", isDirectory: true),
            currentDirectoryURL: emptyDir
        )
        XCTAssertNil(locatedSymlinkOnly)
    }
}
