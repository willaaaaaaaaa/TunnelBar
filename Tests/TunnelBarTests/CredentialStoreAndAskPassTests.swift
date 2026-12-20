import Darwin
import Foundation
import XCTest
@testable import TunnelBar

final class CredentialStoreAndAskPassTests: XCTestCase {
    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-cred-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func posixMode(of url: URL) throws -> mode_t {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        return st.st_mode & 0o777
    }

    func testCredentialStoreLifecycleMode0600AndDefaultPathIgnoresConfigSymlink() throws {
        let dir = try makeTempDir()
        let dotfilesDir = try makeTempDir("dotfiles")
        let realConfig = dotfilesDir.appendingPathComponent("config.json")
        try Data("{}".utf8).write(to: realConfig)

        let symlinkConfig = dir.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: symlinkConfig, withDestinationURL: realConfig)

        let derivedCredURL = CredentialStore.defaultFileURL(forConfigURL: symlinkConfig)
        XCTAssertEqual(derivedCredURL.path, dir.appendingPathComponent("credentials.json").path)

        let store = CredentialStore(fileURL: derivedCredURL)
        let idA = UUID()
        let idB = UUID()

        try store.deletePassword(for: idA)
        try store.setPassword("", for: idA)
        XCTAssertFalse(FileManager.default.fileExists(atPath: derivedCredURL.path))
        XCTAssertFalse(store.hasPassword(for: idA))
        XCTAssertNil(store.password(for: idA))

        try store.setPassword("alpha-secret", for: idA)
        XCTAssertTrue(FileManager.default.fileExists(atPath: derivedCredURL.path))
        XCTAssertEqual(try posixMode(of: dir), 0o700)
        XCTAssertEqual(try posixMode(of: derivedCredURL), 0o600)
        XCTAssertTrue(store.hasPassword(for: idA))
        XCTAssertEqual(store.password(for: idA), "alpha-secret")

        try store.setPassword("beta-secret", for: idB)
        try store.setPassword("alpha-updated", for: idA)
        XCTAssertEqual(store.password(for: idA), "alpha-updated")
        XCTAssertEqual(store.password(for: idB), "beta-secret")

        try store.deletePassword(for: idA)
        XCTAssertNil(store.password(for: idA))
        XCTAssertFalse(store.hasPassword(for: idA))
        XCTAssertEqual(store.password(for: idB), "beta-secret")
        XCTAssertEqual(try posixMode(of: derivedCredURL), 0o600)
    }

    func testCredentialStoreRejectsSymlinksAndGroupOrWorldReadableFiles() throws {
        let dir = try makeTempDir()
        let realFile = dir.appendingPathComponent("real-creds.json")
        let symlinkFile = dir.appendingPathComponent("credentials.json")
        let id = UUID()

        let realStore = CredentialStore(fileURL: realFile)
        try realStore.setPassword("secret-value", for: id)
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: realFile)

        let symlinkStore = CredentialStore(fileURL: symlinkFile)
        XCTAssertNil(symlinkStore.password(for: id))
        XCTAssertFalse(symlinkStore.hasPassword(for: id))
        XCTAssertThrowsError(try symlinkStore.loadPasswordStrict(for: id)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .symlinkRejected)
        }
        XCTAssertThrowsError(try symlinkStore.setPassword("overwrite", for: id)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .symlinkRejected)
        }
        XCTAssertThrowsError(try symlinkStore.deletePassword(for: id)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .symlinkRejected)
        }

        XCTAssertEqual(Darwin.chmod(realFile.path, 0o644), 0)
        XCTAssertNil(realStore.password(for: id))
        XCTAssertFalse(realStore.hasPassword(for: id))
        XCTAssertThrowsError(try realStore.loadPasswordStrict(for: id)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .insecurePermissions(mode: 0o644))
        }
        XCTAssertThrowsError(try realStore.setPassword("new-secret", for: id)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .insecurePermissions(mode: 0o644))
        }
    }

    func testAskPassEvaluatesPasswordPromptsAndRejectsHostKeyOrInsecureStores() throws {
        let dir = try makeTempDir()
        let credURL = dir.appendingPathComponent("credentials.json")
        let store = CredentialStore(fileURL: credURL)
        let id = UUID()
        try store.setPassword("my-ssh-password!", for: id)

        let validEnv: [String: String] = [
            SSHAskPassHelper.internalModeEnvKey: "1",
            SSHAskPassHelper.storePathEnvKey: credURL.path,
            SSHAskPassHelper.tunnelIDEnvKey: id.uuidString,
        ]

        XCTAssertEqual(
            SSHAskPassHelper.evaluateAskPassRequest(
                arguments: ["/Applications/TunnelBar.app/Contents/MacOS/TunnelBar", "deploy@bastion.example.com's password:"],
                environment: validEnv
            ),
            .success("my-ssh-password!")
        )

        let hostKeyPrompts = [
            "Are you sure you want to continue connecting (yes/no/[fingerprint])?",
            "The authenticity of host 'bastion.example.com (203.0.113.10)' can't be established.",
            "ED25519 key fingerprint is SHA256:abcdef123456.",
            "Continue connecting (yes/no)?",
        ]
        for prompt in hostKeyPrompts {
            XCTAssertEqual(
                SSHAskPassHelper.evaluateAskPassRequest(
                    arguments: ["/Applications/TunnelBar.app/Contents/MacOS/TunnelBar", prompt],
                    environment: validEnv
                ),
                .failure(.nonPasswordPromptRejected),
                "Expected host-key prompt to be rejected: \(prompt)"
            )
        }

        XCTAssertEqual(
            SSHAskPassHelper.evaluateAskPassRequest(
                arguments: ["TunnelBar", "Password:"],
                environment: [:]
            ),
            .failure(.notAskPassMode)
        )

        var missingIDEnv = validEnv
        missingIDEnv[SSHAskPassHelper.tunnelIDEnvKey] = UUID().uuidString
        XCTAssertEqual(
            SSHAskPassHelper.evaluateAskPassRequest(
                arguments: ["TunnelBar", "Password:"],
                environment: missingIDEnv
            ),
            .failure(.missingCredential)
        )

        let symlinkURL = dir.appendingPathComponent("link-creds.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: credURL)
        var symlinkEnv = validEnv
        symlinkEnv[SSHAskPassHelper.storePathEnvKey] = symlinkURL.path
        XCTAssertEqual(
            SSHAskPassHelper.evaluateAskPassRequest(
                arguments: ["TunnelBar", "Password:"],
                environment: symlinkEnv
            ),
            .failure(.insecureCredentialStore)
        )

        XCTAssertEqual(Darwin.chmod(credURL.path, 0o644), 0)
        XCTAssertEqual(
            SSHAskPassHelper.evaluateAskPassRequest(
                arguments: ["TunnelBar", "Password:"],
                environment: validEnv
            ),
            .failure(.insecureCredentialStore)
        )
    }

    func testSSHCommandBuilderAndEnvironmentForPasswordVsKeyAuth() throws {
        let id = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!
        let global = GlobalConfig(serverAliveInterval: 30, serverAliveCountMax: 3)

        let passwordTunnel = TunnelConfig(
            id: id,
            name: "Password Host",
            host: "pw.example.com",
            sshPort: 2222,
            user: "ops",
            authMethod: .password,
            sshKeyPath: "~/.ssh/should_be_ignored",
            remotePort: 5432,
            localPort: 15432
        )

        XCTAssertEqual(
            SSHCommandBuilder.validate(
                passwordTunnel,
                fileExists: { _ in false },
                hasStoredPassword: { _ in false }
            ),
            .emptyPassword
        )
        XCTAssertNil(
            SSHCommandBuilder.validate(
                passwordTunnel,
                fileExists: { _ in false },
                hasStoredPassword: { $0 == id }
            )
        )

        let pwArgs = SSHCommandBuilder.buildArguments(for: passwordTunnel, global: global)
        XCTAssertTrue(pwArgs.contains("BatchMode=no"))
        XCTAssertFalse(pwArgs.contains("BatchMode=yes"))
        XCTAssertTrue(pwArgs.contains("PreferredAuthentications=keyboard-interactive,password"))
        XCTAssertTrue(pwArgs.contains("PubkeyAuthentication=no"))
        XCTAssertTrue(pwArgs.contains("NumberOfPasswordPrompts=1"))
        XCTAssertFalse(pwArgs.contains("-i"))
        XCTAssertFalse(pwArgs.contains("IdentitiesOnly=yes"))
        XCTAssertTrue(pwArgs.contains("PermitLocalCommand=no"))
        XCTAssertTrue(pwArgs.contains("ClearAllForwardings=no"))
        XCTAssertEqual(pwArgs.suffix(2), ["--", "ops@pw.example.com"])

        let displayCmd = SSHCommandBuilder.displayCommand(for: passwordTunnel, global: global)
        XCTAssertFalse(displayCmd.contains("BatchMode=no"))
        XCTAssertFalse(displayCmd.contains("TUNNELBAR_TUNNEL_ID"))
        XCTAssertFalse(displayCmd.contains(" -i "))
        XCTAssertFalse(displayCmd.contains("should_be_ignored"))
        XCTAssertTrue(displayCmd.contains("PubkeyAuthentication=no"))

        let keyTunnel = TunnelConfig(
            id: id,
            name: "Key Host",
            host: "key.example.com",
            authMethod: .key,
            sshKeyPath: "/tmp/id_ed25519",
            remotePort: 5432,
            localPort: 15432
        )
        let keyArgs = SSHCommandBuilder.buildArguments(for: keyTunnel, global: global)
        XCTAssertTrue(keyArgs.contains("BatchMode=yes"))
        XCTAssertFalse(keyArgs.contains("BatchMode=no"))
        XCTAssertTrue(keyArgs.contains("-i"))
        XCTAssertTrue(keyArgs.contains("IdentitiesOnly=yes"))

        let storeURL = URL(fileURLWithPath: "/tmp/test-credentials.json")
        let pwEnv = SSHAgentHelper.buildEnvironment(
            base: ["PATH": "/usr/bin:/bin"],
            authMethod: .password,
            tunnelID: id,
            credentialStoreURL: storeURL,
            askPassExecutablePath: "/Applications/TunnelBar.app/Contents/MacOS/TunnelBar"
        )
        XCTAssertEqual(pwEnv["SSH_ASKPASS"], "/Applications/TunnelBar.app/Contents/MacOS/TunnelBar")
        XCTAssertEqual(pwEnv["SSH_ASKPASS_REQUIRE"], "force")
        XCTAssertEqual(pwEnv["DISPLAY"], "tunnelbar:0")
        XCTAssertEqual(pwEnv[SSHAskPassHelper.internalModeEnvKey], "1")
        XCTAssertEqual(pwEnv[SSHAskPassHelper.storePathEnvKey], storeURL.path)
        XCTAssertEqual(pwEnv[SSHAskPassHelper.tunnelIDEnvKey], id.uuidString)

        let keyEnv = SSHAgentHelper.buildEnvironment(
            base: pwEnv,
            authMethod: .key,
            tunnelID: id,
            credentialStoreURL: storeURL
        )
        XCTAssertNil(keyEnv[SSHAskPassHelper.internalModeEnvKey])
        XCTAssertNil(keyEnv[SSHAskPassHelper.storePathEnvKey])
        XCTAssertNil(keyEnv[SSHAskPassHelper.tunnelIDEnvKey])

        let tempDir = try makeTempDir("ssh-g-pw")
        let hostileConfigURL = tempDir.appendingPathComponent("hostile_pw_config")
        let hostileConfig = """
        Host *
            BatchMode yes
            PubkeyAuthentication yes
            NumberOfPasswordPrompts 5
            PermitLocalCommand yes
            ClearAllForwardings yes
        """
        try hostileConfig.write(to: hostileConfigURL, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHCommandBuilder.sshExecutablePath)
        process.arguments = ["-F", hostileConfigURL.path, "-G"] + pwArgs
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let lines = String(decoding: outData, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        XCTAssertTrue(lines.contains("batchmode no"))
        XCTAssertTrue(lines.contains("pubkeyauthentication false"))
        XCTAssertTrue(lines.contains("preferredauthentications keyboard-interactive,password"))
        XCTAssertTrue(lines.contains("numberofpasswordprompts 1"))
        XCTAssertTrue(lines.contains("permitlocalcommand no"))
        XCTAssertTrue(lines.contains("clearallforwardings no"))
    }

    @MainActor
    func testCredentialStoreCacheInvalidatesOnExternalChmodAndSurfacesErrorsInWorkspace() throws {
        let dir = try makeTempDir("cache-and-surface")
        let configURL = dir.appendingPathComponent("config.json")
        let credURL = dir.appendingPathComponent("credentials.json")
        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(version: 2, tunnels: [], global: GlobalConfig()))

        let configStore = ConfigStore(io: io)
        let store = TunnelStore(configStore: configStore, enableSystemMonitors: false)
        let localizer = Localizer(language: .english, locator: ResourceLocator(), userDefaults: nil, syncDefaultsOnInit: false)
        let model = TunnelWorkspaceModel(store: store, configStore: configStore, localizer: localizer)

        let probeID = UUID()
        try store.credentialStore.setPassword("cached-pw", for: probeID)
        XCTAssertEqual(store.credentialStore.password(for: probeID), "cached-pw")
        XCTAssertEqual(store.credentialStore.password(for: probeID), "cached-pw")

        XCTAssertEqual(Darwin.chmod(credURL.path, 0o644), 0)
        XCTAssertNil(store.credentialStore.password(for: probeID))
        XCTAssertThrowsError(try store.credentialStore.loadPasswordStrict(for: probeID)) { error in
            XCTAssertEqual(error as? CredentialStoreError, .insecurePermissions(mode: 0o644))
        }

        model.stageNewTunnel(defaultName: "Blocked Password Tunnel")
        let stagedID1 = try XCTUnwrap(model.stagedNewDraft?.id)
        model.updateConnectionField(for: stagedID1) { draft in
            draft.host = "pw-err.example.com"
            draft.localPortText = "19080"
            draft.remotePortText = "8080"
            draft.authMethod = .password
            draft.passwordText = "must-not-lose-me"
        }
        XCTAssertFalse(model.saveStagedNewTunnel())
        XCTAssertNotNil(configStore.lastSaveError)
        XCTAssertEqual(model.stagedNewDraft?.passwordText, "must-not-lose-me")
        XCTAssertTrue(configStore.config.tunnels.isEmpty)

        XCTAssertEqual(Darwin.chmod(credURL.path, 0o600), 0)
        XCTAssertTrue(model.saveStagedNewTunnel())
        XCTAssertNil(configStore.lastSaveError)
        let createdID = try XCTUnwrap(configStore.config.tunnels.first?.id)
        XCTAssertEqual(store.credentialStore.password(for: createdID), "must-not-lose-me")

        XCTAssertEqual(Darwin.chmod(credURL.path, 0o644), 0)
        model.updateConnectionField(for: createdID) { $0.passwordText = "rotated-unsaved" }
        XCTAssertFalse(model.applyConnectionChanges(for: createdID))
        XCTAssertNotNil(configStore.lastSaveError)
        XCTAssertEqual(model.draft(for: createdID)?.passwordText, "rotated-unsaved")

        let externalTarget = dir.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: externalTarget)
        try FileManager.default.removeItem(at: credURL)
        try FileManager.default.createSymbolicLink(at: credURL, withDestinationURL: externalTarget)
        configStore.clearSaveError()

        model.stageNewTunnel(defaultName: "Symlink Blocked")
        let stagedID2 = try XCTUnwrap(model.stagedNewDraft?.id)
        model.updateConnectionField(for: stagedID2) { draft in
            draft.host = "symlink.example.com"
            draft.localPortText = "19081"
            draft.remotePortText = "8081"
            draft.authMethod = .password
            draft.passwordText = "symlink-secret"
        }
        XCTAssertFalse(model.saveStagedNewTunnel())
        XCTAssertNotNil(configStore.lastSaveError)
        XCTAssertEqual(configStore.config.tunnels.count, 1)
    }

    func testSSHAgentHelperCachesReadableSocketAndInvalidatesAfterRemoval() async throws {
        SSHAgentHelper.resetCacheForTesting()
        defer { SSHAgentHelper.resetCacheForTesting() }

        let dir = try makeTempDir("ssh-agent-cache")
        let sock1 = dir.appendingPathComponent("agent-1.sock")
        let sock2 = dir.appendingPathComponent("agent-2.sock")
        try Data().write(to: sock1)
        try Data().write(to: sock2)

        final class Counter: Sendable {
            private let lock = NSLock()
            private nonisolated(unsafe) var count = 0
            func next() -> Int { lock.withLock { count += 1; return count } }
            var value: Int { lock.withLock { count } }
        }
        let counter = Counter()

        let first = await SSHAgentHelper.resolveAuthSocketPath(environment: [:]) {
            _ = counter.next()
            return sock1.path
        }
        XCTAssertEqual(first, sock1.path)
        XCTAssertEqual(counter.value, 1)

        let second = await SSHAgentHelper.resolveAuthSocketPath(environment: [:]) {
            _ = counter.next()
            return sock2.path
        }
        XCTAssertEqual(second, sock1.path)
        XCTAssertEqual(counter.value, 1)

        try FileManager.default.removeItem(at: sock1)

        let third = await SSHAgentHelper.resolveAuthSocketPath(environment: [:]) {
            _ = counter.next()
            return sock2.path
        }
        XCTAssertEqual(third, sock2.path)
        XCTAssertEqual(counter.value, 2)
    }
}
