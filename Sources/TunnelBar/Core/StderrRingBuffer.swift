import Foundation
import os

final class StderrRingBuffer: Sendable {
    struct StreamEpoch: Equatable, Sendable {
        let token: UInt64
        let startOffset: UInt64
    }

    private struct State {
        let capacity: Int
        var buffer: [UInt8] = []
        var writeCursor = 0
        var count = 0
        var totalBytesWritten: UInt64 = 0
        var currentToken: UInt64 = 0
        var completedTokens: [UInt64] = []
        var eofWaiters: [UInt64: [UUID: CheckedContinuation<Void, Never>]] = [:]

        init(capacity: Int) {
            self.capacity = max(capacity, 1)
        }
    }

    let capacity: Int
    private let state: OSAllocatedUnfairLock<State>

    init(capacity: Int = 65_536) {
        let normalized = max(capacity, 1)
        self.capacity = normalized
        self.state = OSAllocatedUnfairLock(initialState: State(capacity: normalized))
    }

    var totalBytesWritten: UInt64 { state.withLock { $0.totalBytesWritten } }
    var allocatedByteCount: Int { state.withLock { $0.buffer.count } }

    func beginStream() -> StreamEpoch {
        state.withLock { s in
            s.currentToken &+= 1
            return StreamEpoch(token: s.currentToken, startOffset: s.totalBytesWritten)
        }
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        state.withLock { s in
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
                let bytes = UnsafeBufferPointer(start: base, count: rawBuffer.count)
                let cap = s.capacity
                let incomingCount = bytes.count
                s.totalBytesWritten &+= UInt64(incomingCount)

                if incomingCount >= cap {
                    let tail = bytes[(incomingCount - cap)..<incomingCount]
                    if s.buffer.count == cap {
                        s.buffer.replaceSubrange(0..<cap, with: tail)
                    } else {
                        s.buffer = Array(tail)
                    }
                    s.writeCursor = 0
                    s.count = cap
                    return
                }

                if s.buffer.count < cap {
                    let growRoom = cap - s.buffer.count
                    if incomingCount <= growRoom {
                        s.buffer.append(contentsOf: bytes)
                        s.count = s.buffer.count
                        s.writeCursor = s.count % cap
                        return
                    }
                    s.buffer.append(contentsOf: bytes[0..<growRoom])
                    let remaining = incomingCount - growRoom
                    s.buffer.replaceSubrange(0..<remaining, with: bytes[growRoom..<incomingCount])
                    s.writeCursor = remaining % cap
                    s.count = cap
                    return
                }

                let firstChunk = min(incomingCount, cap - s.writeCursor)
                s.buffer.replaceSubrange(s.writeCursor..<(s.writeCursor + firstChunk), with: bytes[0..<firstChunk])
                let remaining = incomingCount - firstChunk
                if remaining > 0 {
                    s.buffer.replaceSubrange(0..<remaining, with: bytes[firstChunk..<incomingCount])
                }
                s.writeCursor = (s.writeCursor + incomingCount) % cap
                s.count = min(s.count + incomingCount, cap)
            }
        }
    }

    func append(_ string: String) { append(Data(string.utf8)) }

    func clear() {
        state.withLock {
            $0.buffer.removeAll(keepingCapacity: false)
            $0.writeCursor = 0
            $0.count = 0
        }
    }

    func markEOF(token: UInt64? = nil) {
        let waiters: [CheckedContinuation<Void, Never>] = state.withLock { s in
            let target = token ?? s.currentToken
            if !s.completedTokens.contains(target) {
                s.completedTokens.append(target)
                if s.completedTokens.count > 32 { s.completedTokens.removeFirst(s.completedTokens.count - 32) }
            }
            return Array((s.eofWaiters.removeValue(forKey: target) ?? [:]).values)
        }
        waiters.forEach { $0.resume() }
    }

    func waitForEOF(token: UInt64? = nil, timeout: Duration = .milliseconds(500)) async {
        let waiterID = UUID()
        let (resolvedToken, alreadyDone): (UInt64, Bool) = state.withLock { s in
            let target = token ?? s.currentToken
            return (target, s.completedTokens.contains(target))
        }
        if alreadyDone { return }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let immediate: Bool = state.withLock { s in
                    if s.completedTokens.contains(resolvedToken) || Task.isCancelled { return true }
                    s.eofWaiters[resolvedToken, default: [:]][waiterID] = continuation
                    return false
                }
                if immediate {
                    continuation.resume()
                    return
                }
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.resumeWaiterIfPresent(token: resolvedToken, waiterID: waiterID)
                }
            }
        } onCancel: {
            self.resumeWaiterIfPresent(token: resolvedToken, waiterID: waiterID)
        }
    }

    func snapshot() -> String { slice(since: 0) }

    func slice(since offset: UInt64) -> String {
        Self.decodeUTF8TrimmingLeadingContinuations(readRawBytes(since: offset))
    }

    private func readRawBytes(since offset: UInt64) -> [UInt8] {
        state.withLock { s in
            guard s.count > 0, offset < s.totalBytesWritten else { return [] }
            let cap = s.buffer.count
            let oldestAvailable = s.totalBytesWritten - UInt64(s.count)
            let skip = Int(max(offset, oldestAvailable) - oldestAvailable)
            let bytesToRead = s.count - skip
            guard bytesToRead > 0 else { return [] }

            let startIndex = ((s.writeCursor - s.count + cap) % cap + skip) % cap
            var out: [UInt8] = []
            out.reserveCapacity(bytesToRead)
            let firstChunk = min(bytesToRead, cap - startIndex)
            out.append(contentsOf: s.buffer[startIndex..<(startIndex + firstChunk)])
            if bytesToRead > firstChunk {
                out.append(contentsOf: s.buffer[0..<(bytesToRead - firstChunk)])
            }
            return out
        }
    }

    private func resumeWaiterIfPresent(token: UInt64, waiterID: UUID) {
        let waiter: CheckedContinuation<Void, Never>? = state.withLock { s in
            guard var map = s.eofWaiters[token], let pending = map.removeValue(forKey: waiterID) else { return nil }
            s.eofWaiters[token] = map.isEmpty ? nil : map
            return pending
        }
        waiter?.resume()
    }

    private static func decodeUTF8TrimmingLeadingContinuations(_ bytes: [UInt8]) -> String {
        let start = bytes.firstIndex(where: { ($0 & 0b1100_0000) != 0b1000_0000 }) ?? bytes.count
        return start < bytes.count ? String(decoding: bytes[start...], as: UTF8.self) : ""
    }
}

enum StderrClassifier: Sendable {
    enum ExitPhase: Equatable, Sendable {
        case connecting
        case connected
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let remoteForwardFailedRegex = regex(#"remote port forwarding failed for listen port (\d+)"#)
    private static let cannotListenPortRegex = regex(#"cannot listen to port:\s*(\d+)"#)
    private static let bindAddressInUseRegex = regex(#"bind\s+\[?127\.0\.0\.1\]?:(\d+):\s*address already in use"#)
    private static let badConfigTermRegex = regex(#"terminating,\s*\d+\s+bad configuration options?"#)
    private static let connectionClosedByPortRegex = regex(#"connection closed by .+ port"#)
    private static let connectPermissionDeniedRegex = regex(#"connect to host .+: permission denied"#)

    private static let hostKeySubstrings = ["Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED"]
    private static let sshConfigSubstrings = ["Bad configuration option", "Bad owner or permissions on"]
    // Tightened auth patterns avoid misclassifying socket EACCES ("connect to host ...: Permission denied").
    private static let authFailureSubstrings = [
        "Permission denied (",
        "Permission denied, please try again",
        "Too many authentication failures",
        "No more authentication methods to try",
    ]
    private static let timeoutSubstrings = ["Operation timed out", "Connection timed out"]
    private static let retryableNetworkSubstrings = [
        "kex_exchange_identification: Connection closed",
        "kex_exchange_identification: Connection reset",
        "kex_exchange_identification: read:",
        "Connection refused",
        "Network is unreachable",
        "No route to host",
        "Could not resolve hostname",
        "nodename nor servname provided",
        "Connection reset by peer",
    ]

    static func classify(stderrSlice: String, exitCode: Int32, phase: ExitPhase, localPort: Int) -> TunnelFailure {
        classify(stderrSlice: stderrSlice, exitCode: exitCode, phase: phase, localPorts: [localPort])
    }

    static func classify(stderrSlice: String, exitCode: Int32, phase: ExitPhase, localPorts: [Int]) -> TunnelFailure {
        let tail = conciseTail(from: stderrSlice)
        if let terminal = classifyNonRetryable(
            stderrSlice: stderrSlice,
            tail: tail,
            exitCode: exitCode,
            phase: phase,
            localPorts: localPorts
        ) {
            return terminal
        }
        if containsAnyCaseInsensitive(stderrSlice, timeoutSubstrings) {
            return .connectionTimedOut(seconds: 15)
        }
        if phase == .connecting,
           containsAnyCaseInsensitive(stderrSlice, retryableNetworkSubstrings)
            || matches(connectionClosedByPortRegex, in: stderrSlice)
            || matches(connectPermissionDeniedRegex, in: stderrSlice)
        {
            return .connectionRefusedOrUnreachable(detail: tail)
        }
        return .connectionDropped(code: exitCode, stderrTail: tail)
    }

    private static func classifyNonRetryable(
        stderrSlice: String,
        tail: String,
        exitCode: Int32,
        phase: ExitPhase,
        localPorts: [Int]
    ) -> TunnelFailure? {
        if let conflictedPort = matchFirstPort(remoteForwardFailedRegex, in: stderrSlice) {
            return .sshConfigForwardConflict(port: conflictedPort)
        }
        if let listenPort = matchFirstPort(cannotListenPortRegex, in: stderrSlice) {
            return localPorts.contains(listenPort)
                ? .localPortInUse(port: listenPort, pid: nil, processName: nil)
                : .sshConfigForwardConflict(port: listenPort)
        }
        if let boundPort = matchFirstPort(bindAddressInUseRegex, in: stderrSlice) {
            return localPorts.contains(boundPort)
                ? .localPortInUse(port: boundPort, pid: nil, processName: nil)
                : .sshConfigForwardConflict(port: boundPort)
        }
        if containsCaseInsensitive(stderrSlice, "Could not request local forwarding") {
            return .localPortInUse(port: localPorts.first ?? 0, pid: nil, processName: nil)
        }
        if containsAnyCaseInsensitive(stderrSlice, hostKeySubstrings) {
            return .hostKeyVerificationFailed(detail: tail)
        }
        if phase == .connecting,
           containsAnyCaseInsensitive(stderrSlice, sshConfigSubstrings) || matches(badConfigTermRegex, in: stderrSlice)
        {
            return .sshConfigError(detail: tail)
        }
        if containsAnyCaseInsensitive(stderrSlice, authFailureSubstrings) {
            return .authenticationFailed(detail: tail)
        }
        return (phase == .connecting && exitCode == 0) ? .sshDetached : nil
    }

    static func detectRemoteTargetRefused(in chunk: String, remoteHost: String, remotePort: Int, now: Date = Date()) -> TunnelWarning? {
        containsCaseInsensitive(chunk, "open failed: connect failed:")
            ? .remoteTargetRefused(remoteHost: remoteHost, remotePort: remotePort, lastSeenAt: now)
            : nil
    }

    static func detectRemoteTargetRefused(in chunk: String, rules: [ForwardRule], now: Date = Date()) -> TunnelWarning? {
        guard let localRule = rules.first(where: \.isLocal),
              case let .local(_, _, remotePort) = localRule.kind
        else { return nil }
        return detectRemoteTargetRefused(
            in: chunk,
            remoteHost: localRule.bracketedRemoteBindAddress,
            remotePort: remotePort,
            now: now
        )
    }

    static func conciseTail(from text: String, maxLines: Int = 3, maxChars: Int = 240) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        let joined = lines.suffix(maxLines).joined(separator: " / ")
        return joined.count <= maxChars ? joined : String(joined.prefix(maxChars - 1)) + "…"
    }

    private static func containsCaseInsensitive(_ haystack: String, _ needle: String) -> Bool {
        haystack.range(of: needle, options: .caseInsensitive) != nil
    }

    private static func containsAnyCaseInsensitive(_ haystack: String, _ needles: [String]) -> Bool {
        needles.contains { containsCaseInsensitive(haystack, $0) }
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }

    private static func matchFirstPort(_ regex: NSRegularExpression, in text: String) -> Int? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return Int(text[captureRange])
    }
}
