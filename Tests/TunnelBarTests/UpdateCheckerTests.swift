import Foundation
import os
import XCTest
@testable import TunnelBar

private final class MutableClock: Sendable {
    private let current: OSAllocatedUnfairLock<Date>

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = OSAllocatedUnfairLock(initialState: start)
    }

    func now() -> Date {
        current.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private final class RequestCounter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var value: Int { count.withLock { $0 } }

    func increment() {
        count.withLock { $0 += 1 }
    }
}

final class UpdateCheckerTests: XCTestCase {
    private static func makeResponse(statusCode: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: UpdateChecker.latestReleaseAPIURL,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
    }

    func testSemanticVersionParsingAndComparison() throws {
        let v100 = try XCTUnwrap(SemanticVersion("1.0.0"))
        let v100WithV = try XCTUnwrap(SemanticVersion("v1.0.0"))
        let v100Upper = try XCTUnwrap(SemanticVersion("V1.0.0+build.42"))
        XCTAssertEqual(v100, v100WithV)
        XCTAssertEqual(v100, v100Upper)

        let beta1 = try XCTUnwrap(SemanticVersion("1.0.0-beta.1"))
        let beta2 = try XCTUnwrap(SemanticVersion("1.0.0-beta.2"))
        let beta10 = try XCTUnwrap(SemanticVersion("1.0.0-beta.10"))
        XCTAssertLessThan(beta1, v100)
        XCTAssertLessThan(beta1, beta2)
        XCTAssertLessThan(beta2, beta10)

        let v120 = try XCTUnwrap(SemanticVersion("v1.2.0"))
        let v1100 = try XCTUnwrap(SemanticVersion("v1.10.0"))
        XCTAssertGreaterThan(v1100, v120)

        XCTAssertNil(SemanticVersion(""))
        XCTAssertNil(SemanticVersion("1.2"))
        XCTAssertNil(SemanticVersion("v1.2.x"))
        XCTAssertNil(SemanticVersion("1.0.0-"))
    }

    @MainActor
    func testCheckNowReportsUpdateAvailableWithValidatedURLAndNotes() async {
        let clock = MutableClock()
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v1.2.0",
          "published_at": "2026-12-20T12:00:00Z",
          "body": "### Highlights\\n- New preference toolbar\\n- Improved popover layout"
        }
        """
        let checker = UpdateChecker(
            currentVersion: "1.0.0",
            currentBuild: "1",
            now: { clock.now() },
            transport: { _ in (Data(json.utf8), Self.makeResponse(statusCode: 200)) }
        )

        await checker.checkNow()

        guard case let .updateAvailable(info, checkedAt) = checker.state else {
            return XCTFail("Expected .updateAvailable, got \(checker.state)")
        }
        XCTAssertEqual(info.version, "1.2.0")
        XCTAssertEqual(info.tagName, "v1.2.0")
        XCTAssertEqual(
            info.htmlURL.absoluteString,
            "https://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v1.2.0"
        )
        XCTAssertNotNil(info.publishedAt)
        XCTAssertTrue(info.notesSummary.contains("New preference toolbar"))
        XCTAssertEqual(checkedAt, clock.now())
        XCTAssertEqual(checker.lastCheckedAt, clock.now())
    }

    @MainActor
    func testCheckNowRejectsUntrustedReleaseURLAndFallsBackToReleasesPage() async {
        let untrustedCases = [
            "https://evil.example.com/willaaaaaaaaa/TunnelBar/releases/tag/v2.0.0",
            "http://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v2.0.0",
            "https://github.com/other-owner/TunnelBar/releases/tag/v2.0.0",
            "https://github.com/willaaaaaaaaa/TunnelBar/../../other/repo",
            "javascript:alert(1)",
        ]

        for rawURL in untrustedCases {
            let json = """
            {
              "tag_name": "v2.0.0",
              "html_url": "\(rawURL)",
              "body": "Release notes"
            }
            """
            let checker = UpdateChecker(
                currentVersion: "1.0.0",
                currentBuild: "1",
                transport: { _ in (Data(json.utf8), Self.makeResponse(statusCode: 200)) }
            )

            await checker.checkNow()
            guard case let .updateAvailable(info, _) = checker.state else {
                return XCTFail("Expected .updateAvailable for \(rawURL), got \(checker.state)")
            }
            XCTAssertEqual(
                info.htmlURL,
                UpdateChecker.releasesPageURL,
                "Expected untrusted URL '\(rawURL)' to fall back to releasesPageURL"
            )
        }
    }

    @MainActor
    func testCheckNowTransitionsToUpToDateForEqualOlderAndHTTP404() async {
        let clock = MutableClock()

        let sameVersionJSON = """
        { "tag_name": "v1.0.0", "html_url": "https://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v1.0.0" }
        """
        let sameChecker = UpdateChecker(
            currentVersion: "1.0.0",
            now: { clock.now() },
            transport: { _ in (Data(sameVersionJSON.utf8), Self.makeResponse(statusCode: 200)) }
        )
        await sameChecker.checkNow()
        XCTAssertEqual(sameChecker.state, .upToDate(version: "1.0.0", checkedAt: clock.now()))

        let olderVersionJSON = """
        { "tag_name": "v0.9.5", "html_url": "https://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v0.9.5" }
        """
        let olderChecker = UpdateChecker(
            currentVersion: "1.0.0",
            now: { clock.now() },
            transport: { _ in (Data(olderVersionJSON.utf8), Self.makeResponse(statusCode: 200)) }
        )
        await olderChecker.checkNow()
        XCTAssertEqual(olderChecker.state, .upToDate(version: "1.0.0", checkedAt: clock.now()))

        let notFoundChecker = UpdateChecker(
            currentVersion: "1.0.0",
            now: { clock.now() },
            transport: { _ in (Data("{\"message\":\"Not Found\"}".utf8), Self.makeResponse(statusCode: 404)) }
        )
        await notFoundChecker.checkNow()
        XCTAssertEqual(notFoundChecker.state, .upToDate(version: "1.0.0", checkedAt: clock.now()))
    }

    @MainActor
    func testCheckNowTransitionsToFailedOnNetworkAndHTTPErrors() async {
        let networkChecker = UpdateChecker(
            currentVersion: "1.0.0",
            transport: { _ in throw URLError(.notConnectedToInternet) }
        )
        await networkChecker.checkNow()
        guard case let .failed(.transport(networkMessage)) = networkChecker.state else {
            return XCTFail("Expected .failed(.transport) on network error, got \(networkChecker.state)")
        }
        XCTAssertFalse(networkMessage.isEmpty)

        let rateLimitedChecker = UpdateChecker(
            currentVersion: "1.0.0",
            transport: { _ in (Data(), Self.makeResponse(statusCode: 403)) }
        )
        await rateLimitedChecker.checkNow()
        XCTAssertEqual(rateLimitedChecker.state, .failed(.rateLimited(403)))

        let serverErrorChecker = UpdateChecker(
            currentVersion: "1.0.0",
            transport: { _ in (Data(), Self.makeResponse(statusCode: 502)) }
        )
        await serverErrorChecker.checkNow()
        XCTAssertEqual(serverErrorChecker.state, .failed(.httpStatus(502)))

        let badTagChecker = UpdateChecker(
            currentVersion: "1.0.0",
            transport: { _ in (Data("{\"tag_name\":\"nightly\"}".utf8), Self.makeResponse(statusCode: 200)) }
        )
        await badTagChecker.checkNow()
        XCTAssertEqual(badTagChecker.state, .failed(.invalidReleaseTag("nightly")))
    }

    @MainActor
    func testAutoCheckDisabledAnd24HourThrottling() async {
        let clock = MutableClock()
        let counter = RequestCounter()
        let json = """
        { "tag_name": "v1.0.0", "html_url": "https://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v1.0.0" }
        """
        let checker = UpdateChecker(
            currentVersion: "1.0.0",
            now: { clock.now() },
            transport: { _ in
                counter.increment()
                return (Data(json.utf8), Self.makeResponse(statusCode: 200))
            }
        )

        XCTAssertNil(checker.checkAutomaticallyIfEnabled(isEnabled: false))
        XCTAssertEqual(counter.value, 0)

        let firstTask = checker.checkAutomaticallyIfEnabled(isEnabled: true)
        XCTAssertNotNil(firstTask)
        await firstTask?.value
        XCTAssertEqual(counter.value, 1)

        clock.advance(by: 60 * 60)
        XCTAssertNil(checker.checkAutomaticallyIfEnabled(isEnabled: true))
        XCTAssertEqual(counter.value, 1)

        clock.advance(by: 24 * 60 * 60)
        let secondTask = checker.checkAutomaticallyIfEnabled(isEnabled: true)
        XCTAssertNotNil(secondTask)
        await secondTask?.value
        XCTAssertEqual(counter.value, 2)
    }

    func testGlobalConfigAutoCheckForUpdatesDefaultsFalseOnLegacyJSON() throws {
        let legacyJSON = """
        {
          "version": 2,
          "tunnels": [],
          "global": {
            "appLanguage": "en",
            "showMenuBarCount": true
          }
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.version, 2)
        XCTAssertFalse(decoded.global.autoCheckForUpdates)
        XCTAssertFalse(decoded.global.notifyOnTunnelEvents)
        XCTAssertNil(decoded.global.globalShortcut)

        var updated = decoded
        updated.global.autoCheckForUpdates = true
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(AppConfig.self, from: encoded)
        XCTAssertTrue(roundTripped.global.autoCheckForUpdates)
    }
}
