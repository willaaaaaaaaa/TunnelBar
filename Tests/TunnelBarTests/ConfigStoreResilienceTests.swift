import Darwin
import Foundation
import XCTest
@testable import TunnelBar

final class ConfigStoreResilienceTests: XCTestCase {
    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-cfg-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func posixMode(of url: URL) throws -> mode_t {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        return st.st_mode & 0o777
    }

    @MainActor
    func testMissingConfigInitializesEmptyWritableV2WithoutPrematureWrite() throws {
        let dir = try makeTempDir()
        let configURL = dir.appendingPathComponent("config.json")
        let store = ConfigStore(io: ConfigFileIO(fileURL: configURL))

        XCTAssertEqual(store.loadState, .writable)
        XCTAssertFalse(store.isReadOnly)
        XCTAssertEqual(store.config.version, AppConfig.currentSchemaVersion)
        XCTAssertTrue(store.config.tunnels.isEmpty)
        XCTAssertEqual(store.config.global.appLanguage, .english)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path))

        store.addTunnel(TunnelConfig(name: "Web", host: "web.example.com", localPort: 18080))
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))
        XCTAssertEqual(try posixMode(of: configURL), 0o600)
    }

    @MainActor
    func testV1MigrationCreatesOneTimeV1BackupBeforeFirstV2Save() throws {
        let dir = try makeTempDir()
        let configURL = dir.appendingPathComponent("config.json")
        let v1JSON = """
        {
          "version": 1,
          "tunnels": [
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "name": "Legacy DB",
              "host": "db.example.com",
              "user": "root",
              "sshKeyPath": "",
              "remotePort": 5432,
              "localPort": 15432,
              "remoteBindAddress": "127.0.0.1",
              "enabled": true
            }
          ],
          "global": {
            "appLanguage": "zh-Hant",
            "launchAtLogin": false,
            "autoReconnect": true,
            "reconnectMaxAttempts": 999,
            "reconnectBaseDelaySeconds": 10.0,
            "reconnectMaxDelaySeconds": 5.0,
            "healthCheckIntervalSeconds": 2.0,
            "serverAliveInterval": 1,
            "serverAliveCountMax": 99
          }
        }
        """
        let v1Data = Data(v1JSON.utf8)
        try v1Data.write(to: configURL)

        let io = ConfigFileIO(fileURL: configURL)
        let store = ConfigStore(io: io)

        XCTAssertEqual(store.loadState, .writable)
        XCTAssertTrue(store.needsV1LeftoverMigration)
        XCTAssertEqual(store.config.tunnels.count, 1)
        XCTAssertEqual(store.config.tunnels.first?.user, "root")
        XCTAssertEqual(store.config.global.appLanguage, .english)
        XCTAssertEqual(store.config.global.reconnectMaxAttempts, 50)
        XCTAssertEqual(store.config.global.reconnectBaseDelaySeconds, 10.0)
        XCTAssertEqual(store.config.global.reconnectMaxDelaySeconds, 10.0)
        XCTAssertEqual(store.config.global.healthCheckIntervalSeconds, 5.0)
        XCTAssertEqual(store.config.global.serverAliveInterval, 5)
        XCTAssertEqual(store.config.global.serverAliveCountMax, 10)
        XCTAssertEqual(store.v1MigrationSnapshot?.rawServerAliveInterval, 1)
        XCTAssertEqual(store.v1MigrationSnapshot?.rawServerAliveCountMax, 99)
        XCTAssertFalse(FileManager.default.fileExists(atPath: io.v1BackupURL.path))

        store.markV1LeftoverMigrationCompleted()
        XCTAssertFalse(store.needsV1LeftoverMigration)
        XCTAssertTrue(FileManager.default.fileExists(atPath: io.v1BackupURL.path))
        XCTAssertEqual(try posixMode(of: io.v1BackupURL), 0o600)
        XCTAssertEqual(try Data(contentsOf: io.v1BackupURL), v1Data)

        let secondLaunchStore = ConfigStore(io: io)
        XCTAssertFalse(secondLaunchStore.needsV1LeftoverMigration)

        var updatedGlobal = store.config.global
        updatedGlobal.showMenuBarCount = false
        store.updateGlobal(updatedGlobal)

        let reloaded = io.load()
        XCTAssertEqual(reloaded.loadedVersion, AppConfig.currentSchemaVersion)
        XCTAssertEqual(reloaded.config.global.showMenuBarCount, false)
        XCTAssertFalse(reloaded.needsV1Backup)
        XCTAssertFalse(reloaded.needsV2Backup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: io.v2BackupURL.path))
    }

    @MainActor
    func testV2MigrationToV3CreatesOneTimeV2BackupPreservesSymlinkAndMode0600() throws {
        let dirA = try makeTempDir("v2linkDir")
        let dirB = try makeTempDir("v2targetDir")
        let realTarget = dirB.appendingPathComponent("real-config.json")
        let symlinkURL = dirA.appendingPathComponent("config.json")
        let v2JSON = """
        {
          "version": 2,
          "tunnels": [
            {
              "id": "22222222-3333-4444-5555-666666666666",
              "name": "Staging DB",
              "host": "bastion.example.com",
              "sshPort": 2222,
              "user": "ops",
              "authMethod": "key",
              "sshKeyPath": "~/.ssh/id_ed25519",
              "remotePort": 5432,
              "localPort": 15432,
              "remoteBindAddress": "127.0.0.1",
              "enabled": true,
              "autoReconnect": true,
              "probeConnectionQuality": true
            }
          ],
          "global": {
            "appLanguage": "zh-Hans",
            "showMenuBarCount": true,
            "autoCheckForUpdates": true,
            "probeConnectionQuality": false
          }
        }
        """
        let v2Data = Data(v2JSON.utf8)
        try v2Data.write(to: realTarget)
        XCTAssertEqual(Darwin.chmod(realTarget.path, 0o644), 0)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realTarget)

        let io = ConfigFileIO(fileURL: symlinkURL)
        let store = ConfigStore(io: io)

        XCTAssertEqual(store.loadState, .writable)
        XCTAssertEqual(store.config.version, 3)
        XCTAssertFalse(store.needsV1LeftoverMigration)
        XCTAssertEqual(store.config.tunnels.count, 1)

        let migrated = try XCTUnwrap(store.config.tunnels.first)
        XCTAssertEqual(migrated.name, "Staging DB")
        XCTAssertEqual(migrated.group, "")
        XCTAssertEqual(migrated.normalizedGroup, "")
        XCTAssertEqual(migrated.rules.count, 1)
        XCTAssertEqual(
            migrated.rules.first?.kind,
            .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432)
        )
        XCTAssertEqual(store.config.global.appLanguage, .simplifiedChinese)
        XCTAssertEqual(store.config.global.notifyOnTunnelEvents, false)
        XCTAssertNil(store.config.global.globalShortcut)
        XCTAssertFalse(FileManager.default.fileExists(atPath: io.v2BackupURL.path))

        var updatedGlobal = store.config.global
        updatedGlobal.notifyOnTunnelEvents = true
        updatedGlobal.globalShortcut = GlobalShortcut(keyCode: 17, carbonModifiers: 768)
        store.updateGlobal(updatedGlobal)

        var linkStat = stat()
        XCTAssertEqual(Darwin.lstat(symlinkURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try posixMode(of: realTarget), 0o600)
        XCTAssertTrue(FileManager.default.fileExists(atPath: io.v2BackupURL.path))
        XCTAssertEqual(try posixMode(of: io.v2BackupURL), 0o600)
        XCTAssertEqual(try Data(contentsOf: io.v2BackupURL), v2Data)

        let reloaded = io.load()
        XCTAssertEqual(reloaded.loadedVersion, 3)
        XCTAssertFalse(reloaded.needsV2Backup)
        XCTAssertEqual(reloaded.config.global.notifyOnTunnelEvents, true)
        XCTAssertEqual(reloaded.config.global.globalShortcut, GlobalShortcut(keyCode: 17, carbonModifiers: 768))

        store.addTunnel(TunnelConfig(name: "Extra", host: "extra.example.com", localPort: 18088))
        XCTAssertEqual(try Data(contentsOf: io.v2BackupURL), v2Data, ".v2.bak must remain untouched after subsequent saves")
    }

    @MainActor
    func testSchemaV3MultiRuleRoundTripPartialRecoveryAndV4ReadOnlyGuard() throws {
        let dir = try makeTempDir()
        let configURL = dir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: configURL)

        let localRuleID = UUID()
        let ipv6RuleID = UUID()
        let dynamicRuleID = UUID()
        let reservedRemoteID = UUID()
        let multi = TunnelConfig(
            name: "Prod Bastion",
            group: "  Production  ",
            host: "bastion.prod.example.com",
            sshPort: 2222,
            user: "deploy",
            rules: [
                ForwardRule(id: localRuleID, label: "Postgres", kind: .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432)),
                ForwardRule(id: ipv6RuleID, label: "Redis", kind: .local(localPort: 16379, remoteBindAddress: "::1", remotePort: 6379)),
                ForwardRule(id: dynamicRuleID, label: "SOCKS5", kind: .dynamic(localPort: 1080)),
                ForwardRule(id: reservedRemoteID, label: "Reserved", kind: .remote(remoteBindAddress: "0.0.0.0", remotePort: 9000, localTargetHost: "127.0.0.1", localTargetPort: 3000)),
            ],
            enabled: true
        )
        let global = GlobalConfig(
            notifyOnTunnelEvents: true,
            globalShortcut: GlobalShortcut(keyCode: 49, carbonModifiers: 2304)
        )
        try io.save(AppConfig(version: 3, tunnels: [multi], global: global))

        let rawText = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(rawText.contains("\"type\" : \"local\""))
        XCTAssertTrue(rawText.contains("\"type\" : \"dynamic\""))
        XCTAssertTrue(rawText.contains("\"type\" : \"remote\""))
        XCTAssertTrue(rawText.contains("\"notifyOnTunnelEvents\" : true"))
        XCTAssertTrue(rawText.contains("\"globalShortcut\""))

        let reloaded = io.load()
        XCTAssertEqual(reloaded.loadState, .writable)
        XCTAssertEqual(reloaded.loadedVersion, 3)
        let decoded = try XCTUnwrap(reloaded.config.tunnels.first)
        XCTAssertEqual(decoded, multi)
        XCTAssertEqual(decoded.normalizedGroup, "Production")
        XCTAssertEqual(decoded.locallyBoundPorts, [15432, 16379, 1080])
        XCTAssertEqual(reloaded.config.global.notifyOnTunnelEvents, true)
        XCTAssertEqual(reloaded.config.global.globalShortcut, GlobalShortcut(keyCode: 49, carbonModifiers: 2304))

        let partialV3URL = dir.appendingPathComponent("partial-v3.json")
        let partialV3JSON = """
        {
          "version": 3,
          "tunnels": [
            {
              "name": "Valid Dynamic",
              "group": "Proxy",
              "host": "proxy.example.com",
              "rules": [{ "type": "dynamic", "localPort": 1080 }]
            },
            {
              "name": "Corrupt Rule",
              "host": "bad.example.com",
              "rules": [{ "type": "unknown-kind", "localPort": 9999 }]
            }
          ]
        }
        """
        try Data(partialV3JSON.utf8).write(to: partialV3URL)
        let partialStore = ConfigStore(io: ConfigFileIO(fileURL: partialV3URL))
        guard case let .partialRecovery(droppedCount, _) = partialStore.loadState else {
            return XCTFail("Expected .partialRecovery for invalid v3 rule type, got \(partialStore.loadState)")
        }
        XCTAssertEqual(droppedCount, 1)
        XCTAssertEqual(partialStore.config.tunnels.map(\.name), ["Valid Dynamic"])
        XCTAssertTrue(partialStore.config.tunnels.first?.isDynamicOnly == true)

        let v4URL = dir.appendingPathComponent("v4.json")
        let v4Data = Data("""
        {
          "version": 4,
          "tunnels": [
            { "name": "Future", "host": "future.example.com", "rules": [{ "type": "dynamic", "localPort": 1081 }] }
          ]
        }
        """.utf8)
        try v4Data.write(to: v4URL)
        let v4Store = ConfigStore(io: ConfigFileIO(fileURL: v4URL))
        XCTAssertEqual(v4Store.loadState, .readOnlyNewerSchema(version: 4))
        XCTAssertTrue(v4Store.isReadOnly)
        v4Store.addTunnel(TunnelConfig(name: "Blocked", host: "blocked.example.com"))
        XCTAssertEqual(try Data(contentsOf: v4URL), v4Data)
    }

    func testLenientAppLanguageDecoding() {
        XCTAssertEqual(AppLanguage.lenient(nil), .english)
        XCTAssertEqual(AppLanguage.lenient(""), .english)
        XCTAssertEqual(AppLanguage.lenient("en"), .english)
        XCTAssertEqual(AppLanguage.lenient("en_US"), .english)
        XCTAssertEqual(AppLanguage.lenient("zh-Hans"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.lenient("zh_CN"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.lenient("zh"), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.lenient("system"), .system)
        XCTAssertEqual(AppLanguage.lenient("zh-Hant"), .english)
        XCTAssertEqual(AppLanguage.lenient("fr-FR"), .english)
    }

    @MainActor
    func testPartialRecoveryKeepsValidTunnelsBacksUpOriginalAndLocksUntilDismissed() throws {
        let dir = try makeTempDir()
        let configURL = dir.appendingPathComponent("config.json")
        let partialJSON = """
        {
          "version": 2,
          "tunnels": [
            { "name": "Good One", "host": "one.example.com", "localPort": 18081, "remotePort": 8081 },
            { "name": "Broken", "host": "bad.example.com", "localPort": "not-a-number" },
            { "name": "Good Two", "host": "two.example.com", "localPort": 18082, "remotePort": 8082 }
          ],
          "global": { "appLanguage": "en" }
        }
        """
        let originalData = Data(partialJSON.utf8)
        try originalData.write(to: configURL)

        let store = ConfigStore(io: ConfigFileIO(fileURL: configURL))

        guard case let .partialRecovery(droppedCount, backupURL) = store.loadState else {
            return XCTFail("Expected .partialRecovery, got \(store.loadState)")
        }
        XCTAssertEqual(droppedCount, 1)
        XCTAssertEqual(store.config.tunnels.map(\.name), ["Good One", "Good Two"])
        XCTAssertTrue(store.isReadOnly)

        let resolvedBackup = try XCTUnwrap(backupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolvedBackup.path))
        XCTAssertEqual(try posixMode(of: resolvedBackup), 0o600)
        XCTAssertEqual(try Data(contentsOf: resolvedBackup), originalData)
        XCTAssertEqual(try Data(contentsOf: configURL), originalData)

        store.addTunnel(TunnelConfig(name: "Blocked", host: "blocked.example.com"))
        XCTAssertEqual(store.config.tunnels.count, 2)

        store.dismissPartialRecoveryBanner()
        XCTAssertEqual(store.loadState, .writable)
        XCTAssertFalse(store.isReadOnly)

        let reloaded = ConfigFileIO(fileURL: configURL).load()
        XCTAssertEqual(reloaded.loadState, .writable)
        XCTAssertEqual(reloaded.config.tunnels.map(\.name), ["Good One", "Good Two"])
    }

    @MainActor
    func testNewerSchemaEntersReadOnlyAndPreservesFileAndVisibleTunnels() throws {
        let dir = try makeTempDir()
        let configURL = dir.appendingPathComponent("config.json")
        let futureJSON = """
        {
          "version": 9,
          "futurePayload": { "nested": [1, 2, 3] },
          "tunnels": [
            { "name": "Visible In Downgrade", "host": "future.example.com", "localPort": 19090, "remotePort": 9090 }
          ]
        }
        """
        let futureData = Data(futureJSON.utf8)
        try futureData.write(to: configURL)

        let store = ConfigStore(io: ConfigFileIO(fileURL: configURL))
        XCTAssertEqual(store.loadState, .readOnlyNewerSchema(version: 9))
        XCTAssertTrue(store.isReadOnly)
        XCTAssertEqual(store.config.tunnels.map(\.name), ["Visible In Downgrade"])

        store.addTunnel(TunnelConfig(name: "ShouldNotWrite", host: "h.example.com"))
        XCTAssertEqual(try Data(contentsOf: configURL), futureData)
    }

    @MainActor
    func testCorruptJSONPreservesOriginalCreatesBackupAndAllowsExplicitReset() throws {
        let dir = try makeTempDir()
        let configURL = dir.appendingPathComponent("config.json")
        let corruptData = Data("{ not valid json !!!".utf8)
        try corruptData.write(to: configURL)

        let store = ConfigStore(io: ConfigFileIO(fileURL: configURL))
        guard case let .readOnlyCorrupt(_, backupURL) = store.loadState else {
            return XCTFail("Expected .readOnlyCorrupt, got \(store.loadState)")
        }
        XCTAssertTrue(store.isReadOnly)

        let resolvedBackup = try XCTUnwrap(backupURL)
        XCTAssertTrue(resolvedBackup.lastPathComponent.hasPrefix("config.json.corrupt-"))
        XCTAssertEqual(try posixMode(of: resolvedBackup), 0o600)
        XCTAssertEqual(try Data(contentsOf: resolvedBackup), corruptData)
        XCTAssertEqual(try Data(contentsOf: configURL), corruptData)

        store.resetCorruptConfigToDefault()
        XCTAssertEqual(store.loadState, .writable)
        XCTAssertFalse(store.isReadOnly)
        XCTAssertEqual(try posixMode(of: configURL), 0o600)

        let reloaded = ConfigFileIO(fileURL: configURL).load()
        XCTAssertEqual(reloaded.loadState, .writable)
        XCTAssertEqual(reloaded.loadedVersion, AppConfig.currentSchemaVersion)
    }

    func testAtomicSaveFixes0644PermissionsAndPreservesSymlinkTarget() throws {
        let dirA = try makeTempDir("linkDir")
        let dirB = try makeTempDir("targetDir")
        let realTarget = dirB.appendingPathComponent("real-config.json")
        let symlinkURL = dirA.appendingPathComponent("config.json")

        try Data("{}".utf8).write(to: realTarget)
        XCTAssertEqual(Darwin.chmod(dirB.path, 0o755), 0)
        XCTAssertEqual(Darwin.chmod(realTarget.path, 0o644), 0)
        XCTAssertEqual(try posixMode(of: dirB), 0o755)
        XCTAssertEqual(try posixMode(of: realTarget), 0o644)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realTarget)

        let io = ConfigFileIO(fileURL: symlinkURL)
        let config = AppConfig(
            tunnels: [TunnelConfig(name: "Symlinked", host: "sym.example.com", localPort: 18888)]
        )
        try io.save(config)

        var linkStat = stat()
        XCTAssertEqual(Darwin.lstat(symlinkURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)

        XCTAssertEqual(try posixMode(of: dirB), 0o700)
        XCTAssertEqual(try posixMode(of: realTarget), 0o600)
        let reloaded = io.load()
        XCTAssertEqual(reloaded.loadState, .writable)
        XCTAssertEqual(reloaded.config.tunnels.first?.name, "Symlinked")
    }

    func testInstanceLockExclusiveAcquireAndRelease() throws {
        let dir = try makeTempDir("lock")
        let first = InstanceLock.acquire(directory: dir)
        guard case let .acquired(lock) = first else {
            return XCTFail("Expected initial lock acquisition to succeed")
        }

        let second = InstanceLock.acquire(directory: dir)
        guard case let .alreadyRunning(holderPID) = second else {
            return XCTFail("Expected second acquisition to report alreadyRunning")
        }
        XCTAssertEqual(holderPID, Darwin.getpid())

        lock.release()

        let third = InstanceLock.acquire(directory: dir)
        guard case let .acquired(reacquired) = third else {
            return XCTFail("Expected re-acquisition after release to succeed")
        }
        reacquired.release()
    }

    @MainActor
    func testReorderTunnelsPersistsAtomicallyAndRejectsMismatchedIDSetsOrReadOnly() throws {
        let dir = try makeTempDir("reorder")
        let configURL = dir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: configURL)

        let t1 = TunnelConfig(name: "First", host: "one.lab.example", remotePort: 8001, localPort: 18001)
        let t2 = TunnelConfig(name: "Second", host: "two.lab.example", remotePort: 8002, localPort: 18002)
        let t3 = TunnelConfig(name: "Third", host: "three.lab.example", remotePort: 8003, localPort: 18003)
        try io.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: [t1, t2, t3]))

        let store = ConfigStore(io: io)
        let rev0 = store.configRevision

        // Identical order is a no-op
        store.reorderTunnels([t1, t2, t3])
        XCTAssertEqual(store.configRevision, rev0)

        // Dropped tunnel rejected
        store.reorderTunnels([t1, t2])
        XCTAssertEqual(store.configRevision, rev0)
        XCTAssertEqual(store.config.tunnels.map(\.id), [t1.id, t2.id, t3.id])

        // Duplicate tunnel ID with matching count rejected
        store.reorderTunnels([t1, t1, t3])
        XCTAssertEqual(store.configRevision, rev0)
        XCTAssertEqual(store.config.tunnels.map(\.id), [t1.id, t2.id, t3.id])

        // Unknown tunnel ID rejected
        let stranger = TunnelConfig(name: "Stranger", host: "stranger.lab.example", remotePort: 8004, localPort: 18004)
        store.reorderTunnels([t1, t2, stranger])
        XCTAssertEqual(store.configRevision, rev0)
        XCTAssertEqual(store.config.tunnels.map(\.id), [t1.id, t2.id, t3.id])

        // Valid reorder persists atomically with 0o600 mode and survives reload
        var movedT3 = t3
        movedT3.group = "AI Lab"
        store.reorderTunnels([movedT3, t1, t2])
        XCTAssertEqual(store.configRevision, rev0 + 1)
        XCTAssertEqual(store.config.tunnels.map(\.id), [t3.id, t1.id, t2.id])
        XCTAssertEqual(try posixMode(of: configURL), 0o600)

        let reloaded = ConfigStore(io: io)
        XCTAssertEqual(reloaded.config.tunnels.map(\.id), [t3.id, t1.id, t2.id])
        XCTAssertEqual(reloaded.config.tunnels.first?.group, "AI Lab")

        // Read-only schema v4 config rejects reorderTunnels without writing
        let v4URL = dir.appendingPathComponent("v4-reorder.json")
        let v4Data = Data("""
        {
          "version": 4,
          "tunnels": [
            { "id": "\(t1.id.uuidString)", "name": "One", "host": "one.lab.example", "rules": [{ "type": "local", "localPort": 18001, "remoteBindAddress": "127.0.0.1", "remotePort": 8001 }] },
            { "id": "\(t2.id.uuidString)", "name": "Two", "host": "two.lab.example", "rules": [{ "type": "local", "localPort": 18002, "remoteBindAddress": "127.0.0.1", "remotePort": 8002 }] }
          ]
        }
        """.utf8)
        try v4Data.write(to: v4URL)
        let v4Store = ConfigStore(io: ConfigFileIO(fileURL: v4URL))
        XCTAssertTrue(v4Store.isReadOnly)
        v4Store.reorderTunnels(Array(v4Store.config.tunnels.reversed()))
        XCTAssertEqual(v4Store.config.tunnels.map(\.id), [t1.id, t2.id])
        XCTAssertEqual(try Data(contentsOf: v4URL), v4Data)
    }
}
