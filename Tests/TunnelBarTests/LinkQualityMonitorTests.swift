import Foundation
import os
import XCTest
@testable import TunnelBar

private final class ProbeCallTracker: Sendable {
    private struct State {
        var resolvedHosts: [String] = []
        var pingedHosts: [String] = []
        var sampleQueue: [PingBurstSample?] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var pingedHosts: [String] { state.withLock { $0.pingedHosts } }
    var resolvedCount: Int { state.withLock { $0.resolvedHosts.count } }

    func enqueue(_ samples: [PingBurstSample?]) {
        state.withLock { $0.sampleQueue.append(contentsOf: samples) }
    }

    func makeDriver(
        now: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> LinkProbeDriver {
        LinkProbeDriver(
            resolveTargetHost: { tunnel in
                let host = tunnel.host
                self.state.withLock { $0.resolvedHosts.append(host) }
                return "resolved.\(host)"
            },
            runPingBurst: { resolvedHost, timestamp in
                self.state.withLock { s in
                    s.pingedHosts.append(resolvedHost)
                    if !s.sampleQueue.isEmpty {
                        return s.sampleQueue.removeFirst()
                    }
                    return PingBurstSample(
                        timestamp: timestamp,
                        transmitted: 3,
                        received: 3,
                        avgRTTMilliseconds: 22.0,
                        stddevMilliseconds: 1.5
                    )
                }
            },
            now: { now },
            sleep: { duration in
                try await Task.sleep(for: duration)
            }
        )
    }
}

final class LinkQualityMonitorTests: XCTestCase {
    func testPingOutputParserHandlesMacOSZeroPartialFullLossAndMalformedText() {
        let zeroLoss = """
        PING 203.0.113.10 (203.0.113.10): 56 data bytes

        --- 203.0.113.10 ping statistics ---
        3 packets transmitted, 3 packets received, 0.0% packet loss
        round-trip min/avg/max/stddev = 21.123/24.456/27.890/1.642 ms
        """
        let parsedZero = PingOutputParser.parse(zeroLoss)
        XCTAssertEqual(parsedZero?.transmitted, 3)
        XCTAssertEqual(parsedZero?.received, 3)
        XCTAssertEqual(parsedZero?.avgMS ?? -1, 24.456, accuracy: 0.001)
        XCTAssertEqual(parsedZero?.stddevMS ?? -1, 1.642, accuracy: 0.001)

        let partialLoss = """
        3 packets transmitted, 2 packets received, 33.3% packet loss
        round-trip min/avg/max/stddev = 140.0/148.5/157.0/8.5 ms
        """
        let parsedPartial = PingOutputParser.parse(partialLoss)
        XCTAssertEqual(parsedPartial?.transmitted, 3)
        XCTAssertEqual(parsedPartial?.received, 2)
        XCTAssertEqual(parsedPartial?.avgMS ?? -1, 148.5, accuracy: 0.001)
        XCTAssertEqual(parsedPartial?.stddevMS ?? -1, 8.5, accuracy: 0.001)

        let fullLoss = """
        PING 192.0.2.1 (192.0.2.1): 56 data bytes

        --- 192.0.2.1 ping statistics ---
        3 packets transmitted, 0 packets received, 100.0% packet loss
        """
        let parsedFull = PingOutputParser.parse(fullLoss)
        XCTAssertEqual(parsedFull?.transmitted, 3)
        XCTAssertEqual(parsedFull?.received, 0)
        XCTAssertNil(parsedFull?.avgMS)
        XCTAssertNil(parsedFull?.stddevMS)

        XCTAssertNil(PingOutputParser.parse("ping: cannot resolve invalid.host: Unknown host"))
        XCTAssertNil(PingOutputParser.parse(""))
    }

    func testParseSSHGTargetPrefersProxyJumpFirstHopThenHostNameThenFallback() {
        let directHostOutput = """
        user deploy
        hostname 203.0.113.42
        port 2222
        proxyjump none
        """
        XCTAssertEqual(
            PingOutputParser.parseSSHGTarget(directHostOutput, fallbackHost: "prod-alias"),
            "203.0.113.42"
        )

        let proxyJumpOutput = """
        hostname 10.0.1.50
        proxyjump ops@jump1.example.com:2222,admin@jump2.example.com:22
        """
        XCTAssertEqual(
            PingOutputParser.parseSSHGTarget(proxyJumpOutput, fallbackHost: "internal-db"),
            "jump1.example.com"
        )

        let ipv6JumpOutput = """
        hostname 10.0.1.50
        proxyjump ops@[2001:db8::1]:2222
        """
        XCTAssertEqual(
            PingOutputParser.parseSSHGTarget(ipv6JumpOutput, fallbackHost: "internal-db"),
            "2001:db8::1"
        )

        XCTAssertEqual(
            PingOutputParser.parseSSHGTarget("user root\n", fallbackHost: "fallback.example.com"),
            "fallback.example.com"
        )
    }

    func testLinkQualityAccumulatorClassificationRollingLossAndICMPBlockedStop() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        var goodAcc = LinkQualityAccumulator()
        let goodSnap = goodAcc.record(PingBurstSample(
            timestamp: t0,
            transmitted: 3,
            received: 3,
            avgRTTMilliseconds: 24.0,
            stddevMilliseconds: 1.6
        ))
        XCTAssertEqual(goodSnap.grade, .good)
        XCTAssertEqual(goodSnap.filledBarCount, 4)
        XCTAssertEqual(goodSnap.rollingPacketLossPercent, 0.0, accuracy: 0.01)
        XCTAssertFalse(goodAcc.shouldStopProbingForSession)

        var fairAcc = LinkQualityAccumulator()
        let fairSnap = fairAcc.record(PingBurstSample(
            timestamp: t0,
            transmitted: 3,
            received: 3,
            avgRTTMilliseconds: 148.0,
            stddevMilliseconds: 8.2
        ))
        XCTAssertEqual(fairSnap.grade, .fair)
        XCTAssertEqual(fairSnap.filledBarCount, 3)

        var poorAcc = LinkQualityAccumulator()
        let poorTwoBars = poorAcc.record(PingBurstSample(
            timestamp: t0,
            transmitted: 3,
            received: 3,
            avgRTTMilliseconds: 250.0,
            stddevMilliseconds: 12.0
        ))
        XCTAssertEqual(poorTwoBars.grade, .poor)
        XCTAssertEqual(poorTwoBars.filledBarCount, 2)

        let poorOneBar = poorAcc.record(PingBurstSample(
            timestamp: t0.addingTimeInterval(5),
            transmitted: 3,
            received: 3,
            avgRTTMilliseconds: 410.0,
            stddevMilliseconds: 20.0
        ))
        XCTAssertEqual(poorOneBar.grade, .poor)
        XCTAssertEqual(poorOneBar.filledBarCount, 1)

        var rollingAcc = LinkQualityAccumulator()
        for idx in 0..<9 {
            _ = rollingAcc.record(PingBurstSample(
                timestamp: t0.addingTimeInterval(Double(idx * 5)),
                transmitted: 3,
                received: 3,
                avgRTTMilliseconds: 25.0,
                stddevMilliseconds: 1.0
            ))
        }
        let tenthBurst = rollingAcc.record(PingBurstSample(
            timestamp: t0.addingTimeInterval(45),
            transmitted: 3,
            received: 2,
            avgRTTMilliseconds: 28.0,
            stddevMilliseconds: 2.0
        ))
        XCTAssertEqual(tenthBurst.rollingPacketLossPercent, (1.0 / 30.0) * 100.0, accuracy: 0.01)
        XCTAssertEqual(tenthBurst.grade, .fair)
        XCTAssertEqual(tenthBurst.filledBarCount, 3)

        let dropAfterGood = rollingAcc.record(PingBurstSample(
            timestamp: t0.addingTimeInterval(50),
            transmitted: 3,
            received: 0,
            avgRTTMilliseconds: nil,
            stddevMilliseconds: nil
        ))
        XCTAssertEqual(dropAfterGood.grade, .poor)
        XCTAssertEqual(dropAfterGood.filledBarCount, 1)
        XCTAssertEqual(dropAfterGood.latestRTTMilliseconds, 28.0)
        XCTAssertFalse(rollingAcc.shouldStopProbingForSession)

        var blockedAcc = LinkQualityAccumulator()
        let firstZero = blockedAcc.record(PingBurstSample(
            timestamp: t0,
            transmitted: 3,
            received: 0,
            avgRTTMilliseconds: nil,
            stddevMilliseconds: nil
        ))
        XCTAssertEqual(firstZero.grade, .poor)
        XCTAssertFalse(blockedAcc.shouldStopProbingForSession)

        let secondZero = blockedAcc.record(PingBurstSample(
            timestamp: t0.addingTimeInterval(5),
            transmitted: 3,
            received: 0,
            avgRTTMilliseconds: nil,
            stddevMilliseconds: nil
        ))
        XCTAssertEqual(secondZero.grade, .icmpBlocked)
        XCTAssertEqual(secondZero.filledBarCount, 0)
        XCTAssertNil(secondZero.latestRTTMilliseconds)
        XCTAssertTrue(blockedAcc.shouldStopProbingForSession)
    }

    @MainActor
    func testMonitorRespectsDefaultOffPerTunnelOverrideICMPStopAndClearsOnDisconnectOrToggleOff() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-lqm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let t1 = TunnelConfig(name: "Follow Global", host: "one.example.com", localPort: 18091)
        let t2 = TunnelConfig(
            name: "Forced On",
            host: "two.example.com",
            localPort: 18092,
            probeConnectionQuality: true
        )
        let t3 = TunnelConfig(
            name: "Forced Off",
            host: "three.example.com",
            localPort: 18093,
            probeConnectionQuality: false
        )

        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(
            version: 2,
            tunnels: [t1, t2, t3],
            global: GlobalConfig(probeConnectionQuality: false)
        ))
        let configStore = ConfigStore(io: io)
        let tracker = ProbeCallTracker()
        let store = TunnelStore(
            configStore: configStore,
            linkProbeDriver: tracker.makeDriver(),
            enableSystemMonitors: false
        )

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        store.item(for: t1.id)?.setState(.connected(pid: 1001, connectedAt: now))
        store.item(for: t2.id)?.setState(.connected(pid: 1002, connectedAt: now))
        store.item(for: t3.id)?.setState(.connected(pid: 1003, connectedAt: now))

        await store.linkQualityMonitor.probeOnceNow()
        XCTAssertEqual(tracker.pingedHosts, ["resolved.two.example.com"])
        XCTAssertNil(store.item(for: t1.id)?.linkQuality)
        XCTAssertEqual(store.item(for: t2.id)?.linkQuality?.grade, .good)
        XCTAssertNil(store.item(for: t3.id)?.linkQuality)

        var globalOn = configStore.config.global
        globalOn.probeConnectionQuality = true
        configStore.updateGlobal(globalOn)
        await store.linkQualityMonitor.probeOnceNow()
        XCTAssertEqual(store.item(for: t1.id)?.linkQuality?.grade, .good)
        XCTAssertNil(store.item(for: t3.id)?.linkQuality)

        var globalOff = configStore.config.global
        globalOff.probeConnectionQuality = false
        configStore.updateGlobal(globalOff)
        store.linkQualityMonitor.refreshPolicyNow()
        XCTAssertNil(store.item(for: t1.id)?.linkQuality)
        XCTAssertNotNil(store.item(for: t2.id)?.linkQuality)

        store.item(for: t2.id)?.setState(.disconnected)
        XCTAssertNil(store.item(for: t2.id)?.linkQuality)

        let blockedTracker = ProbeCallTracker()
        blockedTracker.enqueue([
            PingBurstSample(timestamp: now, transmitted: 3, received: 0, avgRTTMilliseconds: nil, stddevMilliseconds: nil),
            PingBurstSample(timestamp: now.addingTimeInterval(5), transmitted: 3, received: 0, avgRTTMilliseconds: nil, stddevMilliseconds: nil),
            PingBurstSample(timestamp: now.addingTimeInterval(10), transmitted: 3, received: 3, avgRTTMilliseconds: 20, stddevMilliseconds: 1),
        ])
        let blockedMonitor = LinkQualityMonitor(store: store, driver: blockedTracker.makeDriver(now: now))
        store.item(for: t2.id)?.setState(.connected(pid: 1004, connectedAt: now.addingTimeInterval(10)))

        await blockedMonitor.probeOnceNow()
        await blockedMonitor.probeOnceNow()
        XCTAssertEqual(store.item(for: t2.id)?.linkQuality?.grade, .icmpBlocked)
        let pingsAfterBlocked = blockedTracker.pingedHosts.count
        await blockedMonitor.probeOnceNow()
        XCTAssertEqual(blockedTracker.pingedHosts.count, pingsAfterBlocked)
    }

    @MainActor
    func testMonitorLoopWakesImmediatelyOnToggleOnAndVisibilityChange() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-lqm-loop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let tunnel = TunnelConfig(name: "Live", host: "live.example.com", localPort: 18099)
        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(
            version: 2,
            tunnels: [tunnel],
            global: GlobalConfig(probeConnectionQuality: false)
        ))

        let configStore = ConfigStore(io: io)
        let tracker = ProbeCallTracker()
        let store = TunnelStore(
            configStore: configStore,
            linkProbeDriver: tracker.makeDriver(),
            enableSystemMonitors: false
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        store.item(for: tunnel.id)?.setState(.connected(pid: 2001, connectedAt: now))

        let monitor = LinkQualityMonitor(
            store: store,
            driver: tracker.makeDriver(now: now),
            visibleIntervalSeconds: 60.0,
            backgroundIntervalSeconds: 60.0
        )
        monitor.start()
        defer { monitor.stop() }

        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(tracker.pingedHosts.isEmpty)

        var enabledGlobal = configStore.config.global
        enabledGlobal.probeConnectionQuality = true
        configStore.updateGlobal(enabledGlobal)

        let probedOnToggle = await waitUntil { tracker.pingedHosts.count == 1 }
        XCTAssertTrue(probedOnToggle)
        XCTAssertEqual(store.item(for: tunnel.id)?.linkQuality?.grade, .good)

        monitor.setInteractiveSurfaceVisible(true)
        let probedOnShow = await waitUntil { tracker.pingedHosts.count >= 2 }
        XCTAssertTrue(probedOnShow)

        var disabledGlobal = configStore.config.global
        disabledGlobal.probeConnectionQuality = false
        configStore.updateGlobal(disabledGlobal)

        let clearedOnOff = await waitUntil { store.item(for: tunnel.id)?.linkQuality == nil }
        XCTAssertTrue(clearedOnOff)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func testSchemaV2LenientDecodingForAuthMethodAndProbeConnectionQuality() throws {
        let legacyV2JSON = """
        {
          "version": 2,
          "tunnels": [
            { "name": "Existing", "host": "old.example.com", "localPort": 18080, "remotePort": 8080 },
            { "name": "UnknownAuth", "host": "u.example.com", "authMethod": "kerberos", "localPort": 18081, "remotePort": 8081 },
            { "name": "PasswordAuth", "host": "p.example.com", "authMethod": "password", "probeConnectionQuality": true, "localPort": 18082, "remotePort": 8082 }
          ],
          "global": { "appLanguage": "en" }
        }
        """
        let (config, lossy) = try AppConfig.decodeLossy(from: Data(legacyV2JSON.utf8))
        XCTAssertEqual(lossy.droppedCount, 0)
        XCTAssertEqual(config.global.probeConnectionQuality, false)
        XCTAssertEqual(config.tunnels.count, 3)
        XCTAssertEqual(config.tunnels[0].authMethod, .key)
        XCTAssertNil(config.tunnels[0].probeConnectionQuality)
        XCTAssertEqual(config.tunnels[0].isQualityProbeEnabled(global: config.global), false)
        XCTAssertEqual(config.tunnels[1].authMethod, .key)
        XCTAssertEqual(config.tunnels[2].authMethod, .password)
        XCTAssertEqual(config.tunnels[2].probeConnectionQuality, true)
        XCTAssertEqual(config.tunnels[2].isQualityProbeEnabled(global: config.global), true)
    }

    func testResolveCachedHostInvalidatesOnSSHConfigMTimeChange() async throws {
        LinkProbeDriver.resetResolvedHostCacheForTesting()
        defer { LinkProbeDriver.resetResolvedHostCacheForTesting() }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-sshcfg-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let sshConfig = dir.appendingPathComponent("config")
        try "Host bastion\n  HostName 203.0.113.10\n".write(to: sshConfig, atomically: true, encoding: .utf8)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: t1], ofItemAtPath: sshConfig.path)

        let callCount = OSAllocatedUnfairLock(initialState: 0)
        let first = await LinkProbeDriver.resolveCachedHost(cacheKey: "ops|bastion|22", sshConfigPath: sshConfig.path) {
            callCount.withLock { $0 += 1 }
            return "203.0.113.10"
        }
        XCTAssertEqual(first, "203.0.113.10")
        XCTAssertEqual(callCount.withLock { $0 }, 1)

        let second = await LinkProbeDriver.resolveCachedHost(cacheKey: "ops|bastion|22", sshConfigPath: sshConfig.path) {
            callCount.withLock { $0 += 1 }
            return "should-not-be-called"
        }
        XCTAssertEqual(second, "203.0.113.10")
        XCTAssertEqual(callCount.withLock { $0 }, 1)

        try "Host bastion\n  HostName 203.0.113.20\n".write(to: sshConfig, atomically: true, encoding: .utf8)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        try FileManager.default.setAttributes([.modificationDate: t2], ofItemAtPath: sshConfig.path)

        let third = await LinkProbeDriver.resolveCachedHost(cacheKey: "ops|bastion|22", sshConfigPath: sshConfig.path) {
            callCount.withLock { $0 += 1 }
            return "203.0.113.20"
        }
        XCTAssertEqual(third, "203.0.113.20")
        XCTAssertEqual(callCount.withLock { $0 }, 2)
    }

    @MainActor
    func testMonitorPausesInBackgroundByDefaultAndDeduplicatesSameResolvedHost() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-lqm-bg-dedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let t1 = TunnelConfig(name: "DB", host: "bastion.example.com", remotePort: 5432, localPort: 15432)
        let t2 = TunnelConfig(name: "Redis", host: "bastion.example.com", remotePort: 6379, localPort: 16379)
        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(
            version: AppConfig.currentSchemaVersion,
            tunnels: [t1, t2],
            global: GlobalConfig(probeConnectionQuality: true)
        ))

        let configStore = ConfigStore(io: io)
        let tracker = ProbeCallTracker()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = TunnelStore(
            configStore: configStore,
            linkProbeDriver: tracker.makeDriver(now: now),
            enableSystemMonitors: false
        )
        store.item(for: t1.id)?.setState(.connected(pid: 3001, connectedAt: now))
        store.item(for: t2.id)?.setState(.connected(pid: 3002, connectedAt: now))

        // Default backgroundIntervalSeconds == nil: zero probes while no UI surface is visible.
        let monitor = LinkQualityMonitor(
            store: store,
            driver: tracker.makeDriver(now: now),
            visibleIntervalSeconds: 0.05
        )
        monitor.start()
        defer { monitor.stop() }

        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(tracker.pingedHosts.isEmpty)
        XCTAssertEqual(tracker.resolvedCount, 0)

        // Direct probeOnceNow deduplicates both host resolution and ping burst across tunnels sharing a resolved host.
        await monitor.probeOnceNow()
        XCTAssertEqual(tracker.resolvedCount, 1)
        XCTAssertEqual(tracker.pingedHosts, ["resolved.bastion.example.com"])
        XCTAssertEqual(store.item(for: t1.id)?.linkQuality?.grade, .good)
        XCTAssertEqual(store.item(for: t2.id)?.linkQuality?.grade, .good)

        // Making the interactive surface visible wakes polling immediately; hiding it pauses polling again.
        monitor.setInteractiveSurfaceVisible(true)
        let probedWhileVisible = await waitUntil { tracker.pingedHosts.count >= 2 }
        XCTAssertTrue(probedWhileVisible)

        monitor.setInteractiveSurfaceVisible(false)
        try? await Task.sleep(for: .milliseconds(40))
        let countAfterHide = tracker.pingedHosts.count
        try? await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(tracker.pingedHosts.count, countAfterHide)
    }
}
