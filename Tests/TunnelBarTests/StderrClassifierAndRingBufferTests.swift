import Foundation
import XCTest
@testable import TunnelBar

final class StderrClassifierAndRingBufferTests: XCTestCase {
    func testRingBufferWraparoundTrimsSplitMultibyteUTF8Cleanly() {
        let buffer = StderrRingBuffer(capacity: 10)
        buffer.append("中文字节边界测试测试")

        let text = buffer.snapshot()
        XCTAssertFalse(text.contains("\u{FFFD}"), "Trimmed wraparound must not produce U+FFFD: \(text)")
        XCTAssertEqual(text, "测试测试".suffix(3).description)
        XCTAssertEqual(buffer.totalBytesWritten, 30)
    }

    func testRingBuffer64KiBWraparoundAndEpochSlicing() {
        let buffer = StderrRingBuffer(capacity: 65_536)
        let epoch1 = buffer.beginStream()
        buffer.append("Permission denied (publickey).\n")
        buffer.markEOF(token: epoch1.token)

        let epoch2 = buffer.beginStream()
        let filler = String(repeating: "A", count: 70_000)
        buffer.append(filler)
        buffer.append("TAIL_MARKER\n")

        let slice2 = buffer.slice(since: epoch2.startOffset)
        XCTAssertFalse(slice2.contains("Permission denied"))
        XCTAssertTrue(slice2.hasSuffix("TAIL_MARKER\n"))
        XCTAssertLessThanOrEqual(slice2.utf8.count, 65_536)
    }

    func testRingBufferWaitForEOFResolvesPerStreamToken() async {
        let buffer = StderrRingBuffer(capacity: 1024)
        let epoch1 = buffer.beginStream()
        let epoch2 = buffer.beginStream()

        buffer.markEOF(token: epoch1.token)

        let completionTask = Task {
            try? await Task.sleep(for: .milliseconds(30))
            buffer.append("final line\n")
            buffer.markEOF(token: epoch2.token)
        }

        await buffer.waitForEOF(token: epoch2.token, timeout: .seconds(1))
        await completionTask.value
        XCTAssertEqual(buffer.slice(since: epoch2.startOffset), "final line\n")
    }

    func testClassifierAppliesNonRetryableRulesInBothConnectingAndConnectedPhases() {
        let remoteForwardFail = StderrClassifier.classify(
            stderrSlice: "Warning: remote port forwarding failed for listen port 9999\n",
            exitCode: 255,
            phase: .connected,
            localPort: 18080
        )
        XCTAssertEqual(remoteForwardFail, .sshConfigForwardConflict(port: 9999))
        XCTAssertFalse(remoteForwardFail.isRetryable)

        let otherPortConflict = StderrClassifier.classify(
            stderrSlice: "bind [127.0.0.1]:29999: Address already in use\nchannel_setup_fwd_listener_tcpip: cannot listen to port: 29999\n",
            exitCode: 255,
            phase: .connected,
            localPort: 18080
        )
        XCTAssertEqual(otherPortConflict, .sshConfigForwardConflict(port: 29999))
        XCTAssertFalse(otherPortConflict.isRetryable)

        let ownPortConflict = StderrClassifier.classify(
            stderrSlice: "bind [127.0.0.1]:18080: Address already in use\nchannel_setup_fwd_listener_tcpip: cannot listen to port: 18080\nCould not request local forwarding.\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        XCTAssertEqual(ownPortConflict, .localPortInUse(port: 18080, pid: nil, processName: nil))
        XCTAssertFalse(ownPortConflict.isRetryable)

        let hostKey = StderrClassifier.classify(
            stderrSlice: "@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@\nHost key verification failed.\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        if case .hostKeyVerificationFailed = hostKey {
            XCTAssertFalse(hostKey.isRetryable)
        } else {
            XCTFail("Expected hostKeyVerificationFailed, got \(hostKey)")
        }

        let authFail = StderrClassifier.classify(
            stderrSlice: "user@example.com: Permission denied (publickey,keyboard-interactive).\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        if case .authenticationFailed = authFail {
            XCTAssertFalse(authFail.isRetryable)
        } else {
            XCTFail("Expected authenticationFailed, got \(authFail)")
        }

        let detached = StderrClassifier.classify(
            stderrSlice: "",
            exitCode: 0,
            phase: .connecting,
            localPort: 18080
        )
        XCTAssertEqual(detached, .sshDetached)
        XCTAssertFalse(detached.isRetryable)

        for configStderr in [
            "~/.ssh/config: line 4: Bad configuration option: foo\n",
            "Bad owner or permissions on ~/.ssh/config\n",
            "~/.ssh/config line 2: Bad port 'abc'.\n~/.ssh/config: terminating, 1 bad configuration options\n",
        ] {
            let result = StderrClassifier.classify(
                stderrSlice: configStderr,
                exitCode: 255,
                phase: .connecting,
                localPort: 18080
            )
            if case .sshConfigError = result {
                XCTAssertFalse(result.isRetryable)
            } else {
                XCTFail("Expected non-retryable .sshConfigError for '\(configStderr)', got \(result)")
            }
        }
    }

    func testClassifierDoesNotMisclassifyNonFatalSSHStartupWarningsAsConfigError() {
        let unsupportedThenBrokenPipe = StderrClassifier.classify(
            stderrSlice: "~/.ssh/config line 4: Unsupported option \"rsaauthentication\"\nclient_loop: send disconnect: Broken pipe\n",
            exitCode: 255,
            phase: .connected,
            localPort: 18080
        )
        if case .connectionDropped = unsupportedThenBrokenPipe {
            XCTAssertTrue(unsupportedThenBrokenPipe.isRetryable)
        } else {
            XCTFail("Expected retryable .connectionDropped, got \(unsupportedThenBrokenPipe)")
        }

        let missingIdentityThenTimeout = StderrClassifier.classify(
            stderrSlice: "no such identity: ~/.ssh/id_missing: No such file or directory\nConnection to example.com closed by remote host.\nTimeout, server not responding.\n",
            exitCode: 255,
            phase: .connected,
            localPort: 18080
        )
        if case .connectionDropped = missingIdentityThenTimeout {
            XCTAssertTrue(missingIdentityThenTimeout.isRetryable)
        } else {
            XCTFail("Expected retryable .connectionDropped, got \(missingIdentityThenTimeout)")
        }

        let unsupportedThenUnreachable = StderrClassifier.classify(
            stderrSlice: "~/.ssh/config line 4: Unsupported option \"rsaauthentication\"\nssh: connect to host example.com port 22: Network is unreachable\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        if case .connectionRefusedOrUnreachable = unsupportedThenUnreachable {
            XCTAssertTrue(unsupportedThenUnreachable.isRetryable)
        } else {
            XCTFail("Expected retryable .connectionRefusedOrUnreachable, got \(unsupportedThenUnreachable)")
        }

        let missingIdentityThenAuthFail = StderrClassifier.classify(
            stderrSlice: "no such identity: ~/.ssh/id_missing: No such file or directory\nuser@example.com: Permission denied (publickey).\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        if case .authenticationFailed = missingIdentityThenAuthFail {
            XCTAssertFalse(missingIdentityThenAuthFail.isRetryable)
        } else {
            XCTFail("Expected .authenticationFailed, got \(missingIdentityThenAuthFail)")
        }
    }

    func testClassifierTreatsFirewallEACCESAndFakeIPKexErrorsAsRetryable() {
        let firewallEACCES = StderrClassifier.classify(
            stderrSlice: "ssh: connect to host bastion.example.com port 22: Permission denied\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        if case .connectionRefusedOrUnreachable = firewallEACCES {
            XCTAssertTrue(firewallEACCES.isRetryable)
        } else {
            XCTFail("Expected retryable connectionRefusedOrUnreachable, got \(firewallEACCES)")
        }

        let kexClosed = StderrClassifier.classify(
            stderrSlice: "kex_exchange_identification: Connection closed by remote host\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        if case .connectionRefusedOrUnreachable = kexClosed {
            XCTAssertTrue(kexClosed.isRetryable)
        } else {
            XCTFail("Expected connectionRefusedOrUnreachable for kex_exchange_identification, got \(kexClosed)")
        }

        let kexReadDrop = StderrClassifier.classify(
            stderrSlice: "kex_exchange_identification: read: Connection reset by peer\n",
            exitCode: 255,
            phase: .connected,
            localPort: 18080
        )
        if case .connectionDropped = kexReadDrop {
            XCTAssertTrue(kexReadDrop.isRetryable)
        } else {
            XCTFail("Expected connectionDropped, got \(kexReadDrop)")
        }

        let timedOut = StderrClassifier.classify(
            stderrSlice: "ssh: connect to host example.com port 22: Operation timed out\n",
            exitCode: 255,
            phase: .connecting,
            localPort: 18080
        )
        XCTAssertEqual(timedOut, .connectionTimedOut(seconds: 15))
        XCTAssertTrue(timedOut.isRetryable)
    }

    func testDetectsLiveRemoteTargetRefusedWarning() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let warning = StderrClassifier.detectRemoteTargetRefused(
            in: "channel 3: open failed: connect failed: Connection refused\n",
            remoteHost: "127.0.0.1",
            remotePort: 5432,
            now: now
        )
        XCTAssertEqual(
            warning,
            .remoteTargetRefused(remoteHost: "127.0.0.1", remotePort: 5432, lastSeenAt: now)
        )
        XCTAssertNil(
            StderrClassifier.detectRemoteTargetRefused(
                in: "debug1: normal output\n",
                remoteHost: "127.0.0.1",
                remotePort: 5432,
                now: now
            )
        )
    }

    func testMultiPortClassifierIdentifiesExactConflictingPortAndIgnoresDynamicRemoteRefused() {
        let ports = [15432, 16379, 1080]

        let secondPortConflict = StderrClassifier.classify(
            stderrSlice: "bind [127.0.0.1]:16379: Address already in use\nchannel_setup_fwd_listener_tcpip: cannot listen to port: 16379\nCould not request local forwarding.\n",
            exitCode: 255,
            phase: .connecting,
            localPorts: ports
        )
        XCTAssertEqual(secondPortConflict, .localPortInUse(port: 16379, pid: nil, processName: nil))

        let dynamicBindOnlyConflict = StderrClassifier.classify(
            stderrSlice: "bind 127.0.0.1:1080: Address already in use\n",
            exitCode: 255,
            phase: .connecting,
            localPorts: ports
        )
        XCTAssertEqual(dynamicBindOnlyConflict, .localPortInUse(port: 1080, pid: nil, processName: nil))

        let foreignConfigConflict = StderrClassifier.classify(
            stderrSlice: "bind [127.0.0.1]:29999: Address already in use\n",
            exitCode: 255,
            phase: .connecting,
            localPorts: ports
        )
        XCTAssertEqual(foreignConfigConflict, .sshConfigForwardConflict(port: 29999))

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let dynamicOnlyRules = [ForwardRule(kind: .dynamic(localPort: 1080))]
        XCTAssertNil(
            StderrClassifier.detectRemoteTargetRefused(
                in: "channel 4: open failed: connect failed: Connection refused\n",
                rules: dynamicOnlyRules,
                now: now
            )
        )

        let mixedRules = [
            ForwardRule(kind: .dynamic(localPort: 1080)),
            ForwardRule(kind: .local(localPort: 15432, remoteBindAddress: "::1", remotePort: 5432)),
        ]
        XCTAssertEqual(
            StderrClassifier.detectRemoteTargetRefused(
                in: "channel 4: open failed: connect failed: Connection refused\n",
                rules: mixedRules,
                now: now
            ),
            .remoteTargetRefused(remoteHost: "[::1]", remotePort: 5432, lastSeenAt: now)
        )
    }

    func testRingBufferAllocatesLazilyWrapsAcrossCapacityAndFreesOnClear() {
        let largeBuffer = StderrRingBuffer(capacity: 65_536)
        XCTAssertEqual(largeBuffer.allocatedByteCount, 0)
        XCTAssertEqual(largeBuffer.snapshot(), "")

        largeBuffer.append("hello\n")
        XCTAssertEqual(largeBuffer.allocatedByteCount, 6)
        XCTAssertEqual(largeBuffer.snapshot(), "hello\n")

        largeBuffer.clear()
        XCTAssertEqual(largeBuffer.allocatedByteCount, 0)
        XCTAssertEqual(largeBuffer.snapshot(), "")

        let smallBuffer = StderrRingBuffer(capacity: 10)
        let epoch1 = smallBuffer.beginStream()
        smallBuffer.append("0123456")
        XCTAssertEqual(smallBuffer.allocatedByteCount, 7)
        XCTAssertEqual(smallBuffer.slice(since: epoch1.startOffset), "0123456")

        smallBuffer.append("abcde")
        XCTAssertEqual(smallBuffer.allocatedByteCount, 10)
        XCTAssertEqual(smallBuffer.snapshot(), "23456abcde")

        let epoch2 = smallBuffer.beginStream()
        smallBuffer.append("XYZ")
        XCTAssertEqual(smallBuffer.snapshot(), "56abcdeXYZ")
        XCTAssertEqual(smallBuffer.slice(since: epoch2.startOffset), "XYZ")

        smallBuffer.clear()
        XCTAssertEqual(smallBuffer.allocatedByteCount, 0)
        let epoch3 = smallBuffer.beginStream()
        smallBuffer.append("ok")
        XCTAssertEqual(smallBuffer.allocatedByteCount, 2)
        XCTAssertEqual(smallBuffer.slice(since: epoch3.startOffset), "ok")
    }
}
