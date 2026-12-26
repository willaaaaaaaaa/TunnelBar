import Foundation
import os
import XCTest
@testable import TunnelBar

private final class DummyConnectedHandle: SSHProcessHandle, Sendable {
    private struct State {
        var exited = false
        var waiters: [CheckedContinuation<Int32, Never>] = []
    }

    let pid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch
    private let state = OSAllocatedUnfairLock(initialState: State())

    var hasExited: Bool { state.withLock { $0.exited } }
    var exitCode: Int32? { state.withLock { $0.exited ? 0 : nil } }

    init(pid: pid_t, stderrBuffer: StderrRingBuffer) {
        self.pid = pid
        self.spawnEpoch = stderrBuffer.beginStream()
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let immediate: Int32? = state.withLock { s in
                if s.exited { return 0 }
                s.waiters.append(continuation)
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }

    @discardableResult
    func terminateAndDrain(timeout: Duration) async -> Int32 {
        let waiters: [CheckedContinuation<Int32, Never>] = state.withLock { s in
            guard !s.exited else { return [] }
            s.exited = true
            defer { s.waiters.removeAll() }
            return s.waiters
        }
        waiters.forEach { $0.resume(returning: 0) }
        return 0
    }

    func sendSIGTERMIfAlive() {}
    func sendSIGKILLIfAlive() {}
}

final class SSHConfigImporterTests: XCTestCase {
    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-import-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testParseCommandExtractsMultiRuleLocalAndDynamicIPv6QuotedKeysAndOptions() throws {
        let fakeHome = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let cmd = """
        $ /usr/bin/ssh -nN -4 -q -v \\
          -L 15432:127.0.0.1:5432 \\
          -L16379:[::1]:6379 \\
          -L [::1]:18080:internal.svc:8080 \\
          -D 1080 \\
          -D[127.0.0.1]:1081 \\
          -p 2222 \\
          -i "/Users/tester/My Keys/prod_ed25519" \\
          -o ServerAliveInterval=30 \\
          -o "StrictHostKeyChecking no" \\
          -o User=fallbackuser \\
          -l flaguser \\
          ops@bastion.example.com
        """

        let parsed = try SSHConfigImporter.parseCommand(cmd, homeDirectory: fakeHome).get()
        XCTAssertEqual(parsed.host, "bastion.example.com")
        XCTAssertEqual(parsed.user, "ops")
        XCTAssertEqual(parsed.sshPort, 2222)
        XCTAssertEqual(parsed.sshKeyPath, "~/My Keys/prod_ed25519")
        XCTAssertEqual(parsed.rules.map(\.kind), [
            .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432),
            .local(localPort: 16379, remoteBindAddress: "::1", remotePort: 6379),
            .local(localPort: 18080, remoteBindAddress: "internal.svc", remotePort: 8080),
            .dynamic(localPort: 1080),
            .dynamic(localPort: 1081),
        ])

        let autoSSHCmd = "autossh -M 20000 -fNT -l deploy -p2200 -L localhost:13306:localhost:3306 db.internal"
        let autoParsed = try SSHConfigImporter.parseCommand(autoSSHCmd, homeDirectory: fakeHome).get()
        XCTAssertEqual(autoParsed.host, "db.internal")
        XCTAssertEqual(autoParsed.user, "deploy")
        XCTAssertEqual(autoParsed.sshPort, 2200)
        XCTAssertEqual(autoParsed.rules.map(\.kind), [
            .local(localPort: 13306, remoteBindAddress: "localhost", remotePort: 3306),
        ])

        let dashOAndPostfix = """
        ssh 'ops-host' -o Port=2225 -o User=o-user -o IdentityFile="/Users/tester/.ssh/alt_key" \
        -o "LocalForward 19000 127.0.0.1:9000" -o DynamicForward=1090 -N
        """
        let dashOParsed = try SSHConfigImporter.parseCommand(dashOAndPostfix, homeDirectory: fakeHome).get()
        XCTAssertEqual(dashOParsed.host, "ops-host")
        XCTAssertEqual(dashOParsed.user, "o-user")
        XCTAssertEqual(dashOParsed.sshPort, 2225)
        XCTAssertEqual(dashOParsed.sshKeyPath, "~/.ssh/alt_key")
        XCTAssertEqual(dashOParsed.rules.map(\.kind), [
            .local(localPort: 19000, remoteBindAddress: "127.0.0.1", remotePort: 9000),
            .dynamic(localPort: 1090),
        ])

        let uriCmd = "ssh -N -L 8080:127.0.0.1:80 ssh://alice@edge.example.com:2202"
        let uriParsed = try SSHConfigImporter.parseCommand(uriCmd, homeDirectory: fakeHome).get()
        XCTAssertEqual(uriParsed.host, "edge.example.com")
        XCTAssertEqual(uriParsed.user, "alice")
        XCTAssertEqual(uriParsed.sshPort, 2202)
    }

    func testParseCommandRejectsRemoteForwardsMalformedInputAndOptionInjection() {
        XCTAssertEqual(SSHConfigImporter.parseCommand("   \n\t "), .failure(.emptyInput))
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -L 15432:127.0.0.1:5432 -i \"/tmp/unclosed ops@host"),
            .failure(.unterminatedQuote)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -N -R 8080:127.0.0.1:80 ops@bastion"),
            .failure(.remoteForwardUnsupported)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -NR8080:127.0.0.1:80 ops@bastion"),
            .failure(.remoteForwardUnsupported)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -o \"RemoteForward 8080 127.0.0.1:80\" ops@bastion"),
            .failure(.remoteForwardUnsupported)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -N -L 15432:127.0.0.1:5432"),
            .failure(.missingHost)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -N ops@bastion"),
            .failure(.missingForwards)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -L 15432:127.0.0.1:5432 -- -oProxyCommand=evil"),
            .failure(.invalidTargetSyntax)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -L 15432:127.0.0.1:5432 -l -baduser bastion"),
            .failure(.invalidTargetSyntax)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -L 15432:-badremote:5432 bastion"),
            .failure(.invalidTargetSyntax)
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -L 70000:127.0.0.1:5432 bastion"),
            .failure(.invalidForwardSpec("70000:127.0.0.1:5432"))
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -p 0 -L 15432:127.0.0.1:5432 bastion"),
            .failure(.invalidPort("0"))
        )
        XCTAssertEqual(
            SSHConfigImporter.parseCommand("ssh -L"),
            .failure(.missingOptionArgument("-L"))
        )
    }

    func testScanHostAliasesFollowsIncludeGlobsFiltersWildcardsAndGuardsCycles() throws {
        let fakeHome = try makeTempDir("scan")
        let sshDir = fakeHome.appendingPathComponent(".ssh", isDirectory: true)
        let confD = sshDir.appendingPathComponent("conf.d", isDirectory: true)
        let extraDir = fakeHome.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: confD, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: extraDir, withIntermediateDirectories: true)

        let configURL = sshDir.appendingPathComponent("config")
        try """
        # Global comment
        Include conf.d/*.conf
        Include ~/extra/tilde.conf
        Include depth1.conf

        Host prod-db prod-cache *.prod.internal !prod-skip -evil-host
            User ops

        Host=staging-web # inline comment
            HostName 10.0.0.20

        Host *
            ServerAliveInterval 60
        """.write(to: configURL, atomically: true, encoding: .utf8)

        try """
        Host alpha-jump web-?
            HostName 10.0.1.1
        Include ../config
        """.write(to: confD.appendingPathComponent("01-alpha.conf"), atomically: true, encoding: .utf8)

        try """
        Host beta-api prod-db
            HostName 10.0.1.2
        """.write(to: confD.appendingPathComponent("02-beta.conf"), atomically: true, encoding: .utf8)

        // Symlink cycle back to root config must terminate cleanly.
        try FileManager.default.createSymbolicLink(
            at: confD.appendingPathComponent("03-cycle.conf"),
            withDestinationURL: configURL
        )

        try """
        Host tilde-host
            HostName 10.0.2.1
        """.write(to: extraDir.appendingPathComponent("tilde.conf"), atomically: true, encoding: .utf8)

        // Depth chain: root (0) -> depth1 (1) -> depth2 (2) -> depth3 (3) -> depth4 (4) -> depth5 (5, excluded)
        for level in 1...5 {
            let nextInclude = level < 5 ? "Include depth\(level + 1).conf\n" : ""
            try """
            Host depth-\(level)-host
                HostName 10.0.3.\(level)
            \(nextInclude)
            """.write(to: sshDir.appendingPathComponent("depth\(level).conf"), atomically: true, encoding: .utf8)
        }

        let aliases = SSHConfigImporter.scanHostAliases(configURL: configURL, homeDirectory: fakeHome)
        XCTAssertEqual(aliases, [
            "alpha-jump",
            "beta-api",
            "prod-db",
            "tilde-host",
            "depth-1-host",
            "depth-2-host",
            "depth-3-host",
            "depth-4-host",
            "prod-cache",
            "staging-web",
        ])
    }

    func testResolveAliasParsesSSHGOutputCollisionRiskAndConversionHelpers() async throws {
        let fakeHome = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let configURL = fakeHome.appendingPathComponent(".ssh/custom_config")

        final class CapturedArgs: @unchecked Sendable {
            var values: [String]?
        }
        let captured = CapturedArgs()

        let sshGOutput = """
        user ops
        hostname 10.0.1.50
        port 2222
        identityfile /Users/tester/.ssh/ops_ed25519
        localforward 15432 [127.0.0.1]:5432
        localforward [127.0.0.1]:16379 [::1]:6379
        dynamicforward [127.0.0.1]:1080
        """

        let resolvedPreview = await SSHConfigImporter.resolveAlias("staging-db", configURL: configURL, homeDirectory: fakeHome) { args in
            captured.values = args
            return sshGOutput
        }
        let preview = try XCTUnwrap(resolvedPreview)
        XCTAssertEqual(captured.values, ["-F", configURL.path, "-G", "--", "staging-db"])
        XCTAssertEqual(preview.alias, "staging-db")
        XCTAssertEqual(preview.resolvedHostName, "10.0.1.50")
        XCTAssertEqual(preview.user, "ops")
        XCTAssertEqual(preview.port, 2222)
        XCTAssertNil(preview.proxyJump)
        XCTAssertEqual(preview.explicitIdentityFile, "~/.ssh/ops_ed25519")
        XCTAssertTrue(preview.hasConfigForwardCollisionRisk)
        XCTAssertEqual(preview.configForwardPorts, [15432, 16379, 1080])
        XCTAssertTrue(preview.canDetachToResolvedHost)
        XCTAssertEqual(preview.importedRules.map(\.kind), [
            .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432),
            .local(localPort: 16379, remoteBindAddress: "::1", remotePort: 6379),
            .dynamic(localPort: 1080),
        ])

        let asAlias = preview.toTunnelConfig(useAlias: true)
        XCTAssertEqual(asAlias.name, "staging-db")
        XCTAssertEqual(asAlias.host, "staging-db")
        XCTAssertEqual(asAlias.user, "")
        XCTAssertNil(asAlias.sshPort)
        XCTAssertEqual(asAlias.sshKeyPath, "")
        XCTAssertEqual(asAlias.rules.map(\.kind), preview.importedRules.map(\.kind))

        let detached = preview.toTunnelConfig(useAlias: false)
        XCTAssertEqual(detached.name, "staging-db")
        XCTAssertEqual(detached.host, "10.0.1.50")
        XCTAssertEqual(detached.user, "ops")
        XCTAssertEqual(detached.sshPort, 2222)
        XCTAssertEqual(detached.sshKeyPath, "~/.ssh/ops_ed25519")
        XCTAssertEqual(detached.rules.map(\.kind), preview.importedRules.map(\.kind))

        // ProxyJump disables detaching; Unix-socket LocalForward echoed by OpenSSH under dynamicforward is filtered cleanly.
        let jumpAndSocketOutput = """
        user deploy
        hostname internal.db
        port 22
        proxyjump bastion.example.com:2200
        identityfile ~/.ssh/id_ed25519
        localforward 15432 /var/run/pg.sock
        dynamicforward 15432
        """
        let jumpPreview = SSHConfigImporter.parseSSHGPreview(alias: "private-db", output: jumpAndSocketOutput, homeDirectory: fakeHome)
        XCTAssertEqual(jumpPreview.proxyJump, "bastion.example.com:2200")
        XCTAssertFalse(jumpPreview.canDetachToResolvedHost)
        XCTAssertNil(jumpPreview.explicitIdentityFile)
        XCTAssertTrue(jumpPreview.hasConfigForwardCollisionRisk)
        XCTAssertEqual(jumpPreview.configForwardPorts, [15432])
        XCTAssertTrue(jumpPreview.importedRules.isEmpty)

        // Clean host without config forwards has no collision risk and produces a blank placeholder rule.
        let cleanPreview = SSHConfigImporter.parseSSHGPreview(
            alias: "plain-box",
            output: "user alice\nhostname 198.51.100.10\nport 22\nidentityfile ~/.ssh/id_ed25519\n",
            homeDirectory: fakeHome
        )
        XCTAssertFalse(cleanPreview.hasConfigForwardCollisionRisk)
        XCTAssertTrue(cleanPreview.configForwardPorts.isEmpty)
        XCTAssertNil(cleanPreview.toTunnelConfig(useAlias: false).sshPort)
        XCTAssertEqual(cleanPreview.toTunnelConfig(useAlias: true).rules.count, 1)
        XCTAssertEqual(cleanPreview.toTunnelConfig(useAlias: true).localPort, 0)

        // Unsafe leading-dash alias is rejected before invoking runner.
        let rejected = await SSHConfigImporter.resolveAlias("-oProxyCommand=evil") { _ in
            XCTFail("Runner must not be invoked for unsafe alias")
            return nil
        }
        XCTAssertNil(rejected)
    }

    @MainActor
    func testWorkspaceMultiRuleDraftGroupMetadataImportAndMultiPortDuplication() async throws {
        let dir = try makeTempDir("workspace")
        let configURL = dir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: configURL)
        let existing = TunnelConfig(
            name: "Existing DB",
            group: "Production",
            host: "db.example.com",
            remotePort: 5432,
            localPort: 15432
        )
        try io.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: [existing], global: GlobalConfig()))

        final class SpawnCounter: @unchecked Sendable { var count = 0 }
        let spawns = SpawnCounter()
        let configStore = ConfigStore(io: io)
        let driver = TunnelRuntimeDriver(
            preflightPorts: { ports, _ in (ports.first ?? 0, .available) },
            spawnSSH: { _, _, _, buffer, _ in
                spawns.count += 1
                return DummyConnectedHandle(pid: 55000 + pid_t(spawns.count), stderrBuffer: buffer)
            },
            probeReady: { _, _ in true },
            detectShadow: { _, _ in nil },
            sweepLeftovers: { _, _ in [] },
            validateFileExists: { _ in true },
            now: { Date() },
            sleep: { _ in },
            readinessTimeout: .seconds(5),
            readinessPollInterval: .milliseconds(10),
            stableUptimeThreshold: 60,
            stderrEOFDrainTimeout: .milliseconds(50),
            disconnectDrainTimeout: .milliseconds(50)
        )
        let store = TunnelStore(configStore: configStore, driver: driver, enableSystemMonitors: false)
        let model = TunnelWorkspaceModel(store: store, configStore: configStore)

        // Running tunnel group metadata updates persist immediately without triggering reconnect.
        store.connect(id: existing.id)
        for _ in 0..<50 where store.item(for: existing.id)?.state.isConnected != true {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(spawns.count, 1)
        XCTAssertEqual(model.existingGroupNames, ["Production"])

        model.updateGroup(for: existing.id, group: "Core Data")
        XCTAssertEqual(store.item(for: existing.id)?.config.group, "Core Data")
        XCTAssertEqual(configStore.config.tunnels.first?.group, "Core Data")
        XCTAssertEqual(model.existingGroupNames, ["Core Data"])
        XCTAssertFalse(model.isDirty(id: existing.id))
        XCTAssertEqual(spawns.count, 1)

        // applyImport fills an active staged draft while preserving a custom name already entered.
        model.stageNewTunnel(defaultName: "Bastion Bundle")
        let stagedID = try XCTUnwrap(model.stagedNewDraft?.id)
        let imported = try SSHConfigImporter.parseCommand(
            "ssh -N -L 16379:127.0.0.1:6379 -D 1080 -p 2222 ops@bastion.example.com"
        ).get().toTunnelConfig()
        model.applyImport(imported, to: stagedID)

        let populatedDraft = try XCTUnwrap(model.stagedNewDraft)
        XCTAssertEqual(populatedDraft.name, "Bastion Bundle")
        XCTAssertEqual(populatedDraft.host, "bastion.example.com")
        XCTAssertEqual(populatedDraft.user, "ops")
        XCTAssertEqual(populatedDraft.sshPortText, "2222")
        XCTAssertEqual(populatedDraft.rules.count, 2)
        XCTAssertEqual(populatedDraft.rules[0].kind, .local)
        XCTAssertEqual(populatedDraft.rules[1].kind, .dynamic)
        XCTAssertNil(model.validationError(for: populatedDraft))

        // Intra-tunnel duplicate local port validation.
        model.updateConnectionField(for: stagedID) { $0.rules[1].localPortText = "16379" }
        XCTAssertEqual(
            model.stagedNewDraft.flatMap { model.validationError(for: $0) },
            .duplicateLocalPort(port: 16379, otherTunnelName: "Bastion Bundle")
        )

        // Sibling duplicate local port validation on rule #2.
        model.updateConnectionField(for: stagedID) { $0.rules[1].localPortText = "15432" }
        XCTAssertEqual(
            model.stagedNewDraft.flatMap { model.validationError(for: $0) },
            .duplicateLocalPort(port: 15432, otherTunnelName: "Existing DB")
        )

        // Fix port and save multi-rule tunnel.
        model.updateConnectionField(for: stagedID) { $0.rules[1].localPortText = "1080" }
        XCTAssertTrue(model.saveStagedNewTunnel())
        XCTAssertEqual(store.items.count, 2)

        // Duplicating a multi-rule tunnel allocates distinct non-colliding ports for every rule.
        model.duplicateTunnel(id: stagedID, copiedName: "Bastion Bundle Copy")
        let dupID = try XCTUnwrap(model.selectedTunnelID)
        let dupConfig = try XCTUnwrap(store.item(for: dupID)?.config)
        XCTAssertEqual(dupConfig.rules.count, 2)
        let dupPorts = dupConfig.locallyBoundPorts
        XCTAssertEqual(Set(dupPorts).count, 2)
        XCTAssertFalse(dupPorts.contains(16379))
        XCTAssertFalse(dupPorts.contains(1080))
        XCTAssertFalse(dupPorts.contains(15432))

        // stageImportedTunnel creates a fresh staged draft cleanly.
        model.stageImportedTunnel(imported)
        XCTAssertNotNil(model.stagedNewDraft)
        XCTAssertEqual(model.stagedNewDraft?.rules.count, 2)

        store.disconnectAll()
        for _ in 0..<50 where store.item(for: existing.id)?.state != .disconnected {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testScanHostAliases200HostFixturePerformanceAndRealSSHGResolution() async throws {
        let fakeHome = try makeTempDir("perf200")
        let sshDir = fakeHome.appendingPathComponent(".ssh", isDirectory: true)
        let confD = sshDir.appendingPathComponent("conf.d", isDirectory: true)
        try FileManager.default.createDirectory(at: confD, withIntermediateDirectories: true)

        var mainLines: [String] = ["Include conf.d/*.conf", ""]
        for i in 1...160 {
            mainLines.append("""
            Host host-\(i)
                HostName 10.10.\(i / 256).\(i % 256)
                User dev-\(i)
                Port \(2200 + (i % 100))
            """)
        }
        mainLines.append("""
        Host host-100-fwd
            HostName 10.10.0.100
            User ops
            Port 2222
            LocalForward 15432 127.0.0.1:5432
            DynamicForward 1080
        """)
        let configURL = sshDir.appendingPathComponent("config")
        try mainLines.joined(separator: "\n").write(to: configURL, atomically: true, encoding: .utf8)

        var includedLines: [String] = []
        for i in 161...199 {
            includedLines.append("""
            Host host-\(i)
                HostName 10.20.0.\(i - 160)
                User staging
            """)
        }
        try includedLines.joined(separator: "\n").write(
            to: confD.appendingPathComponent("extra.conf"),
            atomically: true,
            encoding: .utf8
        )

        // Warmup run + 7 timed runs.
        let warmup = SSHConfigImporter.scanHostAliases(configURL: configURL, homeDirectory: fakeHome)
        XCTAssertEqual(warmup.count, 200)

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        for _ in 0..<7 {
            let start = clock.now
            let found = SSHConfigImporter.scanHostAliases(configURL: configURL, homeDirectory: fakeHome)
            let elapsed = start.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
            XCTAssertEqual(found.count, 200)
            samplesMs.append(ms)
        }
        let sorted = samplesMs.sorted()
        let medianMs = sorted[sorted.count / 2]
        let minMs = sorted.first ?? 0
        let maxMs = sorted.last ?? 0
        print(String(
            format: "[Perf] scanHostAliases(200 hosts, n=7): median=%.3f ms (range=%.3f..%.3f ms)",
            medianMs,
            minMs,
            maxMs
        ))
        XCTAssertLessThan(medianMs, 50.0, "200-host in-memory scan exceeded 50.0 ms budget: \(medianMs) ms")

        // Offline `/usr/bin/ssh -F <temp> -G` end-to-end check on isolated fixture (never opens a socket or touches real ~/.ssh).
        var sshGSamplesMs: [Double] = []
        var lastLivePreview: ResolvedSSHHostPreview?
        for _ in 0..<7 {
            let start = clock.now
            let resolved = await SSHConfigImporter.resolveAlias("host-100-fwd", configURL: configURL, homeDirectory: fakeHome)
            let elapsed = start.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
            XCTAssertNotNil(resolved)
            sshGSamplesMs.append(ms)
            lastLivePreview = resolved
        }
        let sshGSorted = sshGSamplesMs.sorted()
        let sshGMedianMs = sshGSorted[sshGSorted.count / 2]
        print(String(
            format: "[Perf] resolveAlias(ssh -G, n=7): median=%.3f ms (range=%.3f..%.3f ms)",
            sshGMedianMs,
            sshGSorted.first ?? 0,
            sshGSorted.last ?? 0
        ))
        XCTAssertLessThan(sshGMedianMs, 250.0, "Single-alias ssh -G preview exceeded 250.0 ms budget: \(sshGMedianMs) ms")

        let livePreview = try XCTUnwrap(lastLivePreview)
        XCTAssertEqual(livePreview.resolvedHostName, "10.10.0.100")
        XCTAssertEqual(livePreview.user, "ops")
        XCTAssertEqual(livePreview.port, 2222)
        XCTAssertTrue(livePreview.hasConfigForwardCollisionRisk)
        XCTAssertEqual(livePreview.configForwardPorts, [15432, 1080])
        XCTAssertEqual(livePreview.importedRules.map(\.kind), [
            .local(localPort: 15432, remoteBindAddress: "127.0.0.1", remotePort: 5432),
            .dynamic(localPort: 1080),
        ])
    }
}
