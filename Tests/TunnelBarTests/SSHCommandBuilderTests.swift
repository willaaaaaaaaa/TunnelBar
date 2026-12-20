import Foundation
import XCTest
@testable import TunnelBar

final class SSHCommandBuilderTests: XCTestCase {
    func testHardenedArgumentsAndOptionalFlags() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let tunnel = TunnelConfig(
            id: id,
            name: "API",
            host: "bastion.example.com",
            sshPort: 2222,
            user: "deploy",
            sshKeyPath: "/tmp/test_id_ed25519",
            remotePort: 9000,
            localPort: 19000,
            remoteBindAddress: "127.0.0.1"
        )
        let global = GlobalConfig(serverAliveInterval: 45, serverAliveCountMax: 4)

        let args = SSHCommandBuilder.buildArguments(for: tunnel, global: global)

        XCTAssertEqual(args, [
            "-n",
            "-N",
            "-L", "127.0.0.1:19000:127.0.0.1:9000",
            "-o", "ClearAllForwardings=no",
            "-o", "PermitLocalCommand=no",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no",
            "-o", "RemoteCommand=none",
            "-o", "RequestTTY=no",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=15",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=45",
            "-o", "ServerAliveCountMax=4",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "SetEnv=TUNNELBAR_TUNNEL_ID=11111111-2222-3333-4444-555555555555",
            "-p", "2222",
            "-i", "/tmp/test_id_ed25519",
            "-o", "IdentitiesOnly=yes",
            "--",
            "deploy@bastion.example.com",
        ])
    }

    func testOmitsUserAndOptionalFlagsWhenEmptyAndBracketsIPv6() {
        let tunnel = TunnelConfig(
            name: "IPv6 Service",
            host: "prod-alias",
            sshPort: nil,
            user: "",
            sshKeyPath: "",
            remotePort: 8080,
            localPort: 18080,
            remoteBindAddress: "::1"
        )
        let args = SSHCommandBuilder.buildArguments(for: tunnel, global: GlobalConfig())

        XCTAssertTrue(args.contains("127.0.0.1:18080:[::1]:8080"))
        XCTAssertFalse(args.contains("-p"))
        XCTAssertFalse(args.contains("-i"))
        XCTAssertFalse(args.contains("IdentitiesOnly=yes"))
        XCTAssertEqual(args.suffix(2), ["--", "prod-alias"])

        let alreadyBracketed = TunnelConfig(host: "h", remoteBindAddress: "[::1]")
        XCTAssertEqual(alreadyBracketed.bracketedRemoteBindAddress, "[::1]")
    }

    func testValidationRejectsHostileAndInvalidInputs() {
        let existingSibling = TunnelConfig(name: "Existing", host: "ok.example.com", localPort: 18080)

        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "   ")),
            .emptyHost
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "-oProxyCommand=evil")),
            .invalidCharactersInTarget
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "good.example.com", user: "-root")),
            .invalidCharactersInTarget
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "good.example.com\nEvil")),
            .invalidCharactersInTarget
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "good.example.com", localPort: 0)),
            .invalidPort(0)
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "good.example.com", remotePort: 70000)),
            .invalidPort(70000)
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(TunnelConfig(host: "good.example.com", sshPort: 0)),
            .invalidPort(0)
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(
                TunnelConfig(host: "good.example.com", localPort: 18080),
                siblings: [existingSibling]
            ),
            .duplicateLocalPort(port: 18080, otherTunnelName: "Existing")
        )
        XCTAssertEqual(
            SSHCommandBuilder.validate(
                TunnelConfig(host: "good.example.com", sshKeyPath: "/nonexistent/key"),
                fileExists: { _ in false }
            ),
            .missingIdentityFile("/nonexistent/key")
        )
        XCTAssertNil(
            SSHCommandBuilder.validate(
                TunnelConfig(host: "good.example.com", sshKeyPath: "/valid/key", localPort: 18081),
                siblings: [existingSibling],
                fileExists: { $0 == "/valid/key" }
            )
        )
    }

    func testConnectionIdentityChangedIgnoresMetadataOnlyEdits() {
        let base = TunnelConfig(
            name: "Alpha",
            host: "example.com",
            sshPort: 22,
            user: "ops",
            sshKeyPath: "~/.ssh/id_ed25519",
            remotePort: 5432,
            localPort: 15432,
            remoteBindAddress: "127.0.0.1",
            enabled: false,
            autoReconnect: nil
        )
        var metadataOnly = base
        metadataOnly.name = "Beta"
        metadataOnly.enabled = true
        metadataOnly.autoReconnect = true
        XCTAssertFalse(base.connectionIdentityChanged(comparedTo: metadataOnly))

        var changedPort = base
        changedPort.localPort = 15433
        XCTAssertTrue(base.connectionIdentityChanged(comparedTo: changedPort))

        var changedSSHPort = base
        changedSSHPort.sshPort = 2222
        XCTAssertTrue(base.connectionIdentityChanged(comparedTo: changedSSHPort))
    }

    func testDisplayCommandQuotesSpacesAndIPv6BracketsAndOmitsOwnershipMarker() {
        let tunnel = TunnelConfig(
            host: "example.com",
            sshKeyPath: "/tmp/my ssh keys/id_ed25519",
            remotePort: 8080,
            localPort: 18080,
            remoteBindAddress: "::1"
        )
        let cmd = SSHCommandBuilder.displayCommand(for: tunnel, global: GlobalConfig())
        XCTAssertTrue(cmd.hasPrefix("/usr/bin/ssh "))
        XCTAssertTrue(cmd.contains("'/tmp/my ssh keys/id_ed25519'"))
        XCTAssertTrue(cmd.contains("'127.0.0.1:18080:[::1]:8080'"))
        XCTAssertFalse(cmd.contains("TUNNELBAR_TUNNEL_ID"))
    }

    func testOpenSSHMinusGAgainstHostileSSHConfig() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-ssh-g-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hostileConfigURL = tempDir.appendingPathComponent("hostile_ssh_config")
        let hostileConfig = """
        Host *
            ClearAllForwardings yes
            PermitLocalCommand yes
            LocalCommand echo SHOULD_NEVER_RUN
            ControlMaster auto
            ControlPath /tmp/tunnelbar-test-cm-%r@%h:%p
            ControlPersist 10m
            ForkAfterAuthentication yes
            RemoteCommand /bin/sh
            RequestTTY force
            BatchMode no
            ExitOnForwardFailure no
            LocalForward 127.0.0.1:29999 127.0.0.1:9999
        """
        try hostileConfig.write(to: hostileConfigURL, atomically: true, encoding: .utf8)

        let tunnel = TunnelConfig(
            id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            name: "HostileCheck",
            host: "example.invalid",
            remotePort: 8080,
            localPort: 18080
        )
        let builtArgs = SSHCommandBuilder.buildArguments(for: tunnel, global: GlobalConfig())

        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHCommandBuilder.sshExecutablePath)
        process.arguments = ["-F", hostileConfigURL.path, "-G"] + builtArgs
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        try process.run()
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        XCTAssertEqual(
            process.terminationStatus,
            0,
            "ssh -G failed: \(String(decoding: errData, as: UTF8.self))"
        )

        let output = String(decoding: outData, as: UTF8.self)
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }

        XCTAssertTrue(lines.contains("clearallforwardings no"), "Expected clearallforwardings no")
        XCTAssertTrue(lines.contains("permitlocalcommand no"), "Expected permitlocalcommand no")
        XCTAssertTrue(lines.contains("controlmaster false"), "Expected controlmaster false")
        XCTAssertTrue(lines.contains("controlpersist no"), "Expected controlpersist no")
        XCTAssertTrue(lines.contains("forkafterauthentication no"), "Expected forkafterauthentication no")
        XCTAssertTrue(lines.contains("requesttty false"), "Expected requesttty false")
        XCTAssertTrue(lines.contains("stdinnull yes"), "Expected stdinnull yes")
        XCTAssertTrue(lines.contains("batchmode yes"), "Expected batchmode yes")
        XCTAssertTrue(lines.contains("exitonforwardfailure yes"), "Expected exitonforwardfailure yes")

        let localForwards = lines.filter { $0.hasPrefix("localforward ") }
        XCTAssertTrue(
            localForwards.contains { $0.contains("18080") && $0.contains("8080") },
            "Our CLI -L forward must be preserved: \(localForwards)"
        )
        XCTAssertTrue(
            localForwards.contains { $0.contains("29999") && $0.contains("9999") },
            "User ~/.ssh/config LocalForward is additive in OpenSSH (handled via .sshConfigForwardConflict): \(localForwards)"
        )
    }
}
