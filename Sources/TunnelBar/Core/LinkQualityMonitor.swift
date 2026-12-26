import Darwin
import Foundation
import Observation
import os

enum LinkQualityGrade: Equatable, Sendable {
    case good, fair, poor, icmpBlocked

    var filledBarCount: Int {
        switch self {
        case .good: 4
        case .fair: 3
        case .poor: 2
        case .icmpBlocked: 0
        }
    }
}

struct PingBurstSample: Equatable, Sendable {
    let timestamp: Date
    let transmitted: Int
    let received: Int
    let avgRTTMilliseconds: Double?
    let stddevMilliseconds: Double?
}

struct TunnelLinkQualitySnapshot: Equatable, Sendable {
    let grade: LinkQualityGrade
    let latestRTTMilliseconds: Double?
    let jitterMilliseconds: Double?
    let rollingPacketLossPercent: Double
    let rttHistoryMilliseconds: [Double]
    let filledBarCount: Int
    let updatedAt: Date
}

enum PingOutputParser: Sendable {
    private static let packetRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s+packets?\s+transmitted,\s*(\d+)\s+(?:packets?\s+)?received"#,
        options: [.caseInsensitive]
    )
    private static let rttRegex = try! NSRegularExpression(
        pattern: #"round-trip\s+min/avg/max/stddev\s*=\s*([0-9]+(?:\.[0-9]+)?)/([0-9]+(?:\.[0-9]+)?)/([0-9]+(?:\.[0-9]+)?)/([0-9]+(?:\.[0-9]+)?)\s*ms"#,
        options: [.caseInsensitive]
    )

    static func parse(_ output: String) -> (transmitted: Int, received: Int, avgMS: Double?, stddevMS: Double?)? {
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        guard let packetMatch = packetRegex.firstMatch(in: output, options: [], range: range),
              packetMatch.numberOfRanges >= 3,
              let txRange = Range(packetMatch.range(at: 1), in: output),
              let rxRange = Range(packetMatch.range(at: 2), in: output),
              let transmitted = Int(output[txRange]),
              let rawReceived = Int(output[rxRange]),
              transmitted > 0, rawReceived >= 0
        else { return nil }

        var avgMS: Double?
        var stddevMS: Double?
        if let rttMatch = rttRegex.firstMatch(in: output, options: [], range: range),
           rttMatch.numberOfRanges >= 5,
           let avgRange = Range(rttMatch.range(at: 2), in: output),
           let stddevRange = Range(rttMatch.range(at: 4), in: output)
        {
            avgMS = Double(output[avgRange])
            stddevMS = Double(output[stddevRange])
        }
        return (transmitted, min(rawReceived, transmitted), avgMS, stddevMS)
    }

    static func parseSSHGTarget(_ output: String, fallbackHost: String) -> String {
        let fallback = fallbackHost.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedHostName: String?
        for (key, value) in parseSSHGKeyValues(output) {
            if key == "proxyjump", value.lowercased() != "none", let jumpHost = extractFirstJumpHost(from: value) {
                return jumpHost
            } else if key == "hostname", resolvedHostName == nil, !value.hasPrefix("-") {
                resolvedHostName = value
            }
        }
        return resolvedHostName ?? fallback
    }

    static func hasProxyJump(in output: String) -> Bool {
        parseSSHGKeyValues(output).contains { $0.key == "proxyjump" && $0.value.lowercased() != "none" }
    }

    private static func parseSSHGKeyValues(_ output: String) -> [(key: String, value: String)] {
        output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let splitIndex = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
            let value = trimmed[splitIndex...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { return nil }
            return (trimmed[..<splitIndex].lowercased(), value)
        }
    }

    private static func extractFirstJumpHost(from value: String) -> String? {
        guard let firstRaw = value.split(separator: ",", maxSplits: 1).first else { return nil }
        var entry = String(firstRaw).trimmingCharacters(in: .whitespacesAndNewlines)
        if entry.lowercased().hasPrefix("ssh://") { entry = String(entry.dropFirst(6)) }
        if let atIndex = entry.lastIndex(of: "@") { entry = String(entry[entry.index(after: atIndex)...]) }
        if entry.hasPrefix("["), let closeBracket = entry.firstIndex(of: "]") {
            let inside = String(entry[entry.index(after: entry.startIndex)..<closeBracket])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (!inside.isEmpty && !inside.hasPrefix("-")) ? inside : nil
        }
        if entry.filter({ $0 == ":" }).count == 1, let colonIndex = entry.lastIndex(of: ":") {
            entry = String(entry[..<colonIndex])
        }
        entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!entry.isEmpty && !entry.hasPrefix("-")) ? entry : nil
    }
}

struct LinkQualityAccumulator: Sendable {
    static let maxWindowSamples = 10
    static let maxHistoryPoints = 20

    private(set) var samples: [PingBurstSample] = []
    private(set) var rttHistoryMilliseconds: [Double] = []
    private(set) var hasEverReceivedReply = false
    private(set) var shouldStopProbingForSession = false
    private(set) var latestSnapshot: TunnelLinkQualitySnapshot?

    mutating func record(_ sample: PingBurstSample) -> TunnelLinkQualitySnapshot {
        samples.append(sample)
        if samples.count > Self.maxWindowSamples {
            samples.removeFirst(samples.count - Self.maxWindowSamples)
        }

        if sample.received > 0 {
            hasEverReceivedReply = true
            if let avg = sample.avgRTTMilliseconds, avg.isFinite {
                rttHistoryMilliseconds.append(avg)
                if rttHistoryMilliseconds.count > Self.maxHistoryPoints {
                    rttHistoryMilliseconds.removeFirst(rttHistoryMilliseconds.count - Self.maxHistoryPoints)
                }
            }
        }

        let snapshot: TunnelLinkQualitySnapshot
        if !hasEverReceivedReply && samples.count >= 2 {
            shouldStopProbingForSession = true
            snapshot = TunnelLinkQualitySnapshot(
                grade: .icmpBlocked, latestRTTMilliseconds: nil, jitterMilliseconds: nil,
                rollingPacketLossPercent: 100.0, rttHistoryMilliseconds: [], filledBarCount: 0, updatedAt: sample.timestamp
            )
        } else {
            let totalTx = samples.reduce(0) { $0 + max(0, $1.transmitted) }
            let totalRx = samples.reduce(0) { $0 + min(max(0, $1.received), max(0, $1.transmitted)) }
            let rollingLoss = totalTx > 0 ? Double(max(0, totalTx - totalRx)) / Double(totalTx) * 100.0 : 0.0
            let latestRTT = samples.reversed().compactMap(\.avgRTTMilliseconds).first
            let latestJitter = samples.reversed().compactMap(\.stddevMilliseconds).first

            let (grade, filledBars): (LinkQualityGrade, Int) = if sample.transmitted > 0 && sample.received == 0 {
                (.poor, 1)
            } else if rollingLoss >= 5.0 || (latestRTT ?? 999.0) >= 220.0 {
                (.poor, (rollingLoss >= 25.0 || (latestRTT ?? 999.0) >= 380.0) ? 1 : 2)
            } else if rollingLoss > 0.0 || (latestRTT ?? 0.0) >= 100.0 || (latestJitter ?? 0.0) >= 25.0 {
                (.fair, 3)
            } else {
                (.good, 4)
            }

            snapshot = TunnelLinkQualitySnapshot(
                grade: grade, latestRTTMilliseconds: latestRTT, jitterMilliseconds: latestJitter,
                rollingPacketLossPercent: rollingLoss, rttHistoryMilliseconds: rttHistoryMilliseconds,
                filledBarCount: filledBars, updatedAt: sample.timestamp
            )
        }
        latestSnapshot = snapshot
        return snapshot
    }
}

struct LinkProbeDriver: Sendable {
    var resolveTargetHost: @Sendable (_ tunnel: TunnelConfig) async -> String
    var runPingBurst: @Sendable (_ resolvedHost: String, _ now: Date) async -> PingBurstSample?
    var now: @Sendable () -> Date
    var sleep: @Sendable (Duration) async throws -> Void

    private struct ResolvedHostCacheState {
        var sshConfigMTime: (sec: Int, nsec: Int) = (0, 0)
        var entries: [String: String] = [:]
    }

    private static let resolvedHostCache = OSAllocatedUnfairLock(initialState: ResolvedHostCacheState())

    static func resetResolvedHostCacheForTesting() {
        resolvedHostCache.withLock {
            $0.sshConfigMTime = (0, 0)
            $0.entries.removeAll()
        }
    }

    static func resolveCachedHost(
        cacheKey: String,
        sshConfigPath: String = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config").path,
        resolver: () async -> String
    ) async -> String {
        let currentMTime = fileMTime(atPath: sshConfigPath)
        if let cached = resolvedHostCache.withLock({ state -> String? in
            if state.sshConfigMTime != currentMTime {
                state.sshConfigMTime = currentMTime
                state.entries.removeAll()
                return nil
            }
            return state.entries[cacheKey]
        }) {
            return cached
        }

        let resolved = await resolver()
        resolvedHostCache.withLock { state in
            if state.sshConfigMTime == currentMTime { state.entries[cacheKey] = resolved }
        }
        return resolved
    }

    private static func fileMTime(atPath path: String) -> (sec: Int, nsec: Int) {
        var st = stat()
        guard Darwin.fstatat(AT_FDCWD, path, &st, 0) == 0 else { return (0, 0) }
        return (st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec)
    }

    private static func runSSHG(arguments: [String]) async -> String? {
        guard let res = await SubprocessRunner.run(
            executable: SSHCommandBuilder.sshExecutablePath,
            arguments: arguments,
            timeout: .milliseconds(1_500)
        ), !res.stdout.isEmpty else { return nil }
        return String(decoding: res.stdout, as: UTF8.self)
    }

    static let live = LinkProbeDriver(
        resolveTargetHost: { tunnel in
            let host = tunnel.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let user = tunnel.user.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeHostToken(host) else { return "" }

            let cacheKey = "\(user)|\(host)|\(tunnel.sshPort ?? 0)"
            return await resolveCachedHost(cacheKey: cacheKey) {
                var args = ["-G"]
                if let sshPort = tunnel.sshPort { args += ["-p", "\(sshPort)"] }
                args += ["--", user.isEmpty ? host : "\(user)@\(host)"]

                guard let output = await runSSHG(arguments: args) else { return host }
                let firstPass = PingOutputParser.parseSSHGTarget(output, fallbackHost: host)
                if PingOutputParser.hasProxyJump(in: output),
                   isSafeHostToken(firstPass),
                   !looksLikeIPAddress(firstPass),
                   let jumpOutput = await runSSHG(arguments: ["-G", "--", firstPass])
                {
                    return PingOutputParser.parseSSHGTarget(jumpOutput, fallbackHost: firstPass)
                }
                return firstPass
            }
        },
        runPingBurst: { resolvedHost, now in
            let host = resolvedHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeHostToken(host),
                  let res = await SubprocessRunner.run(
                      executable: "/sbin/ping",
                      arguments: ["-n", "-q", "-c", "3", "-i", "0.2", "-W", "1000", "--", host],
                      timeout: .seconds(4)
                  ),
                  !res.stdout.isEmpty,
                  let parsed = PingOutputParser.parse(String(decoding: res.stdout, as: UTF8.self))
            else { return nil }

            return PingBurstSample(
                timestamp: now,
                transmitted: parsed.transmitted,
                received: parsed.received,
                avgRTTMilliseconds: parsed.avgMS,
                stddevMilliseconds: parsed.stddevMS
            )
        },
        now: { Date() },
        sleep: { try await Task.sleep(for: $0) }
    )

    private static func isSafeHostToken(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("-") else { return false }
        return !token.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0.properties.isWhitespace }
    }

    private static func looksLikeIPAddress(_ host: String) -> Bool {
        var addr4 = in_addr()
        var addr6 = in6_addr()
        return host.withCString { Darwin.inet_pton(AF_INET, $0, &addr4) == 1 || Darwin.inet_pton(AF_INET6, $0, &addr6) == 1 }
    }
}

@MainActor
final class LinkQualityMonitor {
    private struct SessionState {
        let connectedAt: Date
        var resolvedHost: String?
        var accumulator = LinkQualityAccumulator()
    }

    private typealias ProbeTarget = (id: UUID, connectedAt: Date, config: TunnelConfig, cachedHost: String?)

    private weak var store: TunnelStore?
    private let driver: LinkProbeDriver
    private let visibleIntervalSeconds: Double
    private let backgroundIntervalSeconds: Double?

    private(set) var isRunning = false
    private(set) var isInteractiveSurfaceVisible = false

    private var monitorTask: Task<Void, Never>?
    private var sessions: [UUID: SessionState] = [:]
    private let loopSignal = WakeSignal<Void>()

    private var activePollingIntervalSeconds: Double? {
        isInteractiveSurfaceVisible ? visibleIntervalSeconds : backgroundIntervalSeconds
    }

    init(
        store: TunnelStore,
        driver: LinkProbeDriver = .live,
        visibleIntervalSeconds: Double = 5.0,
        backgroundIntervalSeconds: Double? = nil
    ) {
        self.store = store
        self.driver = driver
        self.visibleIntervalSeconds = visibleIntervalSeconds
        self.backgroundIntervalSeconds = backgroundIntervalSeconds
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        reconcileSessions()
        observeStoreChanges()
        monitorTask = Task { [weak self] in await self?.runMonitorLoop() }
    }

    func stop() {
        isRunning = false
        monitorTask?.cancel()
        monitorTask = nil
        loopSignal.reset()
        sessions.removeAll()
    }

    func setInteractiveSurfaceVisible(_ visible: Bool) {
        let wasVisible = isInteractiveSurfaceVisible
        isInteractiveSurfaceVisible = visible
        if wasVisible != visible && isRunning { loopSignal.signal() }
    }

    func refreshPolicyNow() {
        reconcileSessions()
        if isRunning { loopSignal.signal() }
    }

    func probeOnceNow() async {
        guard let store else { return }
        reconcileSessions()
        guard store.isNetworkReachable else { return }
        let targets = eligibleTargets()
        guard !targets.isEmpty else { return }

        let probeDriver = driver

        var resolvedByTargetID: [UUID: String] = [:]
        resolvedByTargetID.reserveCapacity(targets.count)
        var unresolvedConfigsByKey: [String: TunnelConfig] = [:]
        var keyByTargetID: [UUID: String] = [:]

        for target in targets {
            if let cached = target.cachedHost, !cached.isEmpty {
                resolvedByTargetID[target.id] = cached
            } else {
                let host = target.config.host.trimmingCharacters(in: .whitespacesAndNewlines)
                let user = target.config.user.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "\(user)|\(host)|\(target.config.sshPort ?? 0)"
                keyByTargetID[target.id] = key
                if unresolvedConfigsByKey[key] == nil {
                    unresolvedConfigsByKey[key] = target.config
                }
            }
        }

        if !unresolvedConfigsByKey.isEmpty {
            let resolvedKeys = await withTaskGroup(of: (String, String).self) { group in
                for (key, config) in unresolvedConfigsByKey {
                    group.addTask { (key, await probeDriver.resolveTargetHost(config)) }
                }
                var map: [String: String] = [:]
                for await (key, host) in group { map[key] = host }
                return map
            }
            for (targetID, key) in keyByTargetID {
                resolvedByTargetID[targetID] = resolvedKeys[key] ?? ""
            }
        }

        let uniqueHosts = Set(resolvedByTargetID.values.filter { !$0.isEmpty })
        let samplesByHost = await withTaskGroup(of: (String, PingBurstSample?).self) { group in
            for host in uniqueHosts {
                group.addTask { (host, await probeDriver.runPingBurst(host, probeDriver.now())) }
            }
            var map: [String: PingBurstSample?] = [:]
            for await (host, sample) in group { map[host] = sample }
            return map
        }

        let global = store.configStore.config.global
        for target in targets {
            let resolvedHost = resolvedByTargetID[target.id] ?? ""
            let sample = resolvedHost.isEmpty ? nil : (samplesByHost[resolvedHost] ?? nil)
            guard let item = store.item(for: target.id),
                  case let .connected(_, currentConnectedAt) = item.state,
                  currentConnectedAt == target.connectedAt,
                  item.config.isQualityProbeEnabled(global: global)
            else { continue }

            var session = sessions[target.id] ?? SessionState(connectedAt: target.connectedAt)
            if !resolvedHost.isEmpty { session.resolvedHost = resolvedHost }
            if let sample { item.setLinkQuality(session.accumulator.record(sample)) }
            sessions[target.id] = session
        }
    }

    private func runMonitorLoop() async {
        while isRunning && !Task.isCancelled {
            reconcileSessions()
            guard activePollingIntervalSeconds != nil,
                  !eligibleTargets().isEmpty,
                  store?.isNetworkReachable == true
            else {
                await loopSignal.wait()
                continue
            }

            loopSignal.clearPending()
            await probeOnceNow()
            guard isRunning && !Task.isCancelled else { break }

            reconcileSessions()
            guard let interval = activePollingIntervalSeconds,
                  !eligibleTargets().isEmpty,
                  store?.isNetworkReachable == true
            else { continue }

            let duration = Duration.nanoseconds(Int64((max(interval, 0.05) * 1_000_000_000).rounded()))
            _ = await loopSignal.wait(timeout: duration, timeoutValue: (), cancelValue: (), sleep: driver.sleep)
        }
    }

    private func reconcileSessions() {
        guard let store else { sessions.removeAll(); return }
        let global = store.configStore.config.global
        let activeIDs = Set(store.items.map(\.id))

        for item in store.items {
            guard case let .connected(_, connectedAt) = item.state,
                  item.config.isQualityProbeEnabled(global: global),
                  sessions[item.id]?.connectedAt ?? connectedAt == connectedAt
            else {
                sessions.removeValue(forKey: item.id)
                item.setLinkQuality(nil)
                continue
            }
        }
        sessions = sessions.filter { activeIDs.contains($0.key) }
    }

    private func eligibleTargets() -> [ProbeTarget] {
        guard let store else { return [] }
        let global = store.configStore.config.global
        return store.items.compactMap { item in
            guard case let .connected(_, connectedAt) = item.state,
                  item.config.isQualityProbeEnabled(global: global)
            else { return nil }
            let existing = sessions[item.id]?.connectedAt == connectedAt ? sessions[item.id] : nil
            if existing?.accumulator.shouldStopProbingForSession == true { return nil }
            return (item.id, connectedAt, item.config, existing?.resolvedHost)
        }
    }

    private func observeStoreChanges() {
        guard isRunning, let store else { return }
        withObservationTracking {
            _ = store.isNetworkReachable
            _ = store.configStore.config.global.probeConnectionQuality
            for item in store.items {
                _ = item.state
                _ = item.config.probeConnectionQuality
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refreshPolicyNow()
                self.observeStoreChanges()
            }
        }
    }
}
