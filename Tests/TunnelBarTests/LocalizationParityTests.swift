import Foundation
import XCTest
@testable import TunnelBar

final class LocalizationParityTests: XCTestCase {
    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-l10n-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func writeStrings(_ content: String, in directory: URL, lprojName: String) throws {
        let lproj = directory.appendingPathComponent(lprojName, isDirectory: true)
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        try content.write(
            to: lproj.appendingPathComponent("Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
    }

    func testResourceLocatorSupportsAllFiveCandidatePathsAndCaseInsensitiveZhHans() throws {
        let root = try makeTempDir()

        let appResources = root.appendingPathComponent("TunnelBar.app/Contents/Resources", isDirectory: true)
        let appBundle = root.appendingPathComponent("TunnelBar.app", isDirectory: true)
        let execFile = root.appendingPathComponent("bin/TunnelBar")
        let anchorBundle = root.appendingPathComponent("tests/Anchor.xctest", isDirectory: true)

        let candidates = ResourceLocator.defaultCandidateDirectories(
            mainResourceURL: appResources,
            mainBundleURL: appBundle,
            executableURL: execFile,
            anchorBundleURL: anchorBundle
        )
        let candidatePaths = candidates.map(\.path)

        XCTAssertEqual(candidatePaths[0], appResources.standardizedFileURL.path)
        XCTAssertEqual(
            candidatePaths[1],
            appResources.appendingPathComponent("TunnelBar_TunnelBar.bundle/Contents/Resources", isDirectory: true).standardizedFileURL.path
        )
        XCTAssertEqual(
            candidatePaths[2],
            appResources.appendingPathComponent("TunnelBar_TunnelBar.bundle", isDirectory: true).standardizedFileURL.path
        )
        XCTAssertTrue(candidatePaths.contains(
            appBundle.appendingPathComponent("TunnelBar_TunnelBar.bundle/Contents/Resources", isDirectory: true).standardizedFileURL.path
        ))
        XCTAssertTrue(candidatePaths.contains(
            execFile.deletingLastPathComponent()
                .appendingPathComponent("TunnelBar_TunnelBar.bundle/Contents/Resources", isDirectory: true).standardizedFileURL.path
        ))
        XCTAssertTrue(candidatePaths.contains(
            execFile.deletingLastPathComponent()
                .appendingPathComponent("TunnelBar_TunnelBar.bundle", isDirectory: true).standardizedFileURL.path
        ))

        let path5Dir = execFile.deletingLastPathComponent()
            .appendingPathComponent("TunnelBar_TunnelBar.bundle/Contents/Resources", isDirectory: true)
        try writeStrings("\"probe\" = \"English\";\n", in: path5Dir, lprojName: "en.lproj")
        try writeStrings("\"probe\" = \"中文\";\n", in: path5Dir, lprojName: "zh-hans.lproj")

        let locator = ResourceLocator(explicitSearchRoots: candidates)
        XCTAssertEqual(locator.loadStringsTable(for: "en")["probe"], "English")
        XCTAssertEqual(locator.loadStringsTable(for: "zh-Hans")["probe"], "中文")

        try writeStrings("\"probe\" = \"AppResourcesEN\";\n", in: appResources, lprojName: "en.lproj")
        XCTAssertEqual(locator.loadStringsTable(for: "en")["probe"], "AppResourcesEN")
    }

    @MainActor
    func testDictionaryLocalizerDefaultsToEnglishSwitchesLiveAndSyncsDefaults() {
        let suiteName = "\(AppIdentity.bundleIdentifier).tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let localizer = Localizer(
            language: .english,
            locator: ResourceLocator(),
            userDefaults: defaults,
            systemLanguagesProvider: { ["zh-Hans-CN", "en-US"] }
        )

        XCTAssertEqual(localizer.effectiveLanguageCode, "en")
        XCTAssertEqual(localizer("status.connected"), "Connected")
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["en"])

        localizer.language = .simplifiedChinese
        XCTAssertEqual(localizer.effectiveLanguageCode, "zh-Hans")
        XCTAssertEqual(localizer("status.connected"), "已连接")
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["zh-Hans", "en"])

        localizer.language = .system
        XCTAssertEqual(localizer.effectiveLanguageCode, "zh-Hans")
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"])

        XCTAssertEqual(
            Localizer.resolveEffectiveLanguage(for: .system, systemLanguages: ["en-US", "fr-FR"]),
            "en"
        )
        XCTAssertEqual(
            Localizer.resolveEffectiveLanguage(for: .system, systemLanguages: ["ja-JP"]),
            "en"
        )
        XCTAssertEqual(
            Localizer.resolveEffectiveLanguage(for: .system, systemLanguages: ["zh-Hans-CN", "en-US"]),
            "zh-Hans"
        )

        localizer.language = .english
        XCTAssertEqual(localizer.count("count.connected", 1), "1 connected")
        XCTAssertEqual(localizer.count("count.connected", 3), "3 connected")

        localizer.language = .simplifiedChinese
        XCTAssertEqual(localizer.count("count.connected", 1), "1 条已连接")
        XCTAssertEqual(localizer.count("count.connected", 3), "3 条已连接")
    }

    @MainActor
    func testFormattedPortsAndPIDsNeverContainThousandsSeparators() {
        let localizer = Localizer(
            language: .english,
            locator: ResourceLocator(),
            userDefaults: nil,
            syncDefaultsOnInit: false
        )

        for lang in [AppLanguage.english, AppLanguage.simplifiedChinese] {
            localizer.language = lang
            let portInUse = localizer.describe(.localPortInUse(port: 8080, pid: 87115, processName: "python3"))
            XCTAssertTrue(portInUse.contains("8080"), "Expected 8080 without comma in \(lang): \(portInUse)")
            XCTAssertTrue(portInUse.contains("87115"), "Expected 87115 without comma in \(lang): \(portInUse)")
            XCTAssertFalse(portInUse.contains("8,080"))
            XCTAssertFalse(portInUse.contains("87,115"))

            let invalidPort = localizer.describe(.invalidPort(70000))
            XCTAssertTrue(invalidPort.contains("70000"), "Expected 70000 without comma in \(lang): \(invalidPort)")
            XCTAssertFalse(invalidPort.contains("70,000"))

            let pidLine = localizer("status.pid", Int64(87115))
            XCTAssertTrue(pidLine.contains("87115"))
            XCTAssertFalse(pidLine.contains("87,115"))

            let remoteRefused = localizer.describe(.remoteTargetRefused(remoteHost: "127.0.0.1", remotePort: 18080, lastSeenAt: Date()))
            XCTAssertTrue(remoteRefused.contains("18080"))
            XCTAssertFalse(remoteRefused.contains("18,080"))

            let shadowed = localizer.describe(.portShadowed(port: 18798, processName: "node", pid: 48210, listenAddress: "*:18798"))
            XCTAssertTrue(shadowed.contains("18798"))
            XCTAssertTrue(shadowed.contains("48210"))
            XCTAssertFalse(shadowed.contains("18,798"))
            XCTAssertFalse(shadowed.contains("48,210"))
        }

        localizer.language = .simplifiedChinese
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let duration = TunnelStatusFormatter.formatDuration(
            since: now.addingTimeInterval(-3_720),
            now: now,
            localizer: localizer
        )
        XCTAssertTrue(duration.contains("小时"))
        XCTAssertTrue(duration.contains("分"))
    }

    @MainActor
    func testDescribeCoversEveryDomainErrorAndWarningInBothLanguages() {
        let localizer = Localizer(
            language: .english,
            locator: ResourceLocator(),
            userDefaults: nil,
            syncDefaultsOnInit: false
        )

        let reasons: [InvalidConfigReason] = [
            .emptyHost,
            .emptyPorts,
            .emptyRules,
            .unsupportedForwardType,
            .invalidCharactersInTarget,
            .invalidPort(0),
            .duplicateLocalPort(port: 8080, otherTunnelName: "API"),
            .emptyPassword,
            .missingIdentityFile("~/.ssh/missing"),
        ]
        let updateFailures: [UpdateCheckFailure] = [
            .rateLimited(403),
            .httpStatus(502),
            .invalidReleaseTag("nightly"),
            .transport("Timed out"),
        ]
        let failures: [TunnelFailure] = [
            .invalidConfiguration(.emptyHost),
            .localPortInUse(port: 8080, pid: 123, processName: "node"),
            .localPortInUse(port: 8080, pid: 123, processName: nil),
            .localPortInUse(port: 8080, pid: nil, processName: nil),
            .sshConfigForwardConflict(port: 9999),
            .sshConfigError(detail: ""),
            .sshConfigError(detail: "Bad configuration option: foo"),
            .authenticationFailed(detail: ""),
            .authenticationFailed(detail: "Permission denied (publickey)"),
            .hostKeyVerificationFailed(detail: ""),
            .hostKeyVerificationFailed(detail: "Host key changed"),
            .sshDetached,
            .connectionRefusedOrUnreachable(detail: ""),
            .connectionRefusedOrUnreachable(detail: "Connection refused"),
            .connectionTimedOut(seconds: 45),
            .connectionDropped(code: 255, stderrTail: ""),
            .connectionDropped(code: 255, stderrTail: "Broken pipe"),
            .reconnectExhausted(attempts: 10, lastDetail: nil),
            .reconnectExhausted(attempts: 10, lastDetail: "Timed out"),
        ]
        let warnings: [TunnelWarning] = [
            .remoteTargetRefused(remoteHost: "127.0.0.1", remotePort: 5432, lastSeenAt: Date()),
            .portShadowed(port: 8080, processName: "node", pid: 99, listenAddress: "*:8080"),
            .portShadowed(port: 8080, processName: nil, pid: 99, listenAddress: "*:8080"),
            .portShadowed(port: 8080, processName: nil, pid: nil, listenAddress: "[::1]:8080"),
        ]
        let credentialErrors: [CredentialStoreError] = [
            .symlinkRejected,
            .insecurePermissions(mode: 0o644),
            .unexpectedOwner(uid: 502),
            .notRegularFile,
            .payloadTooLarge,
            .corruptPayload,
            .posix(EACCES),
        ]
        let importErrors: [SSHImportError] = [
            .emptyInput,
            .unterminatedQuote,
            .remoteForwardUnsupported,
            .missingHost,
            .missingForwards,
            .invalidForwardSpec("bad:spec"),
            .invalidPort("99999"),
            .invalidTargetSyntax,
            .missingOptionArgument("-L"),
        ]

        for lang in [AppLanguage.english, AppLanguage.simplifiedChinese] {
            localizer.language = lang
            for reason in reasons {
                let text = localizer.describe(reason)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.hasPrefix("error."), "Untranslated key for \(reason) in \(lang): \(text)")
            }
            for failure in failures {
                let text = localizer.describe(failure)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.hasPrefix("error."), "Untranslated key for \(failure) in \(lang): \(text)")
            }
            for warning in warnings {
                let text = localizer.describe(warning)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.hasPrefix("warning."), "Untranslated key for \(warning) in \(lang): \(text)")
            }
            for updateFailure in updateFailures {
                let text = localizer.describe(updateFailure)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.hasPrefix("about."), "Untranslated key for \(updateFailure) in \(lang): \(text)")
            }
            for credError in credentialErrors {
                let text = localizer.describe(credError)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.hasPrefix("error."), "Untranslated key for \(credError) in \(lang): \(text)")
            }
            for importError in importErrors {
                let text = localizer.describe(importError)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.hasPrefix("error."), "Untranslated key for \(importError) in \(lang): \(text)")
            }
        }
    }

    func testEnglishAndSimplifiedChineseTablesHaveExact1To1KeyAndPlaceholderParity() throws {
        let locator = ResourceLocator()
        let enTable = locator.loadStringsTable(for: "en")
        let zhTable = locator.loadStringsTable(for: "zh-Hans")

        XCTAssertGreaterThan(enTable.count, 100, "Expected full en.lproj/Localizable.strings to load")
        XCTAssertGreaterThan(zhTable.count, 100, "Expected full zh-Hans.lproj/Localizable.strings to load")

        let enKeys = Set(enTable.keys)
        let zhKeys = Set(zhTable.keys)

        let missingInZh = enKeys.subtracting(zhKeys).sorted()
        let extraInZh = zhKeys.subtracting(enKeys).sorted()
        XCTAssertTrue(missingInZh.isEmpty, "Keys missing in zh-Hans.lproj: \(missingInZh)")
        XCTAssertTrue(extraInZh.isEmpty, "Extra keys in zh-Hans.lproj: \(extraInZh)")

        let positionalRegex = try NSRegularExpression(pattern: #"%(\d+)\$(@|lld|ld|d|u|f|\.\d+f)"#)
        let nonPositionalRegex = try NSRegularExpression(pattern: #"(?<!%)%(?!\d+\$)(@|lld|ld|d|u|f)"#)

        for key in enKeys.sorted() {
            let enValue = try XCTUnwrap(enTable[key])
            let zhValue = try XCTUnwrap(zhTable[key])

            XCTAssertFalse(enValue.isEmpty, "Empty en value for key '\(key)'")
            XCTAssertFalse(zhValue.isEmpty, "Empty zh-Hans value for key '\(key)'")

            XCTAssertEqual(
                matches(nonPositionalRegex, in: enValue),
                [],
                "Non-positional placeholder in en '\(key)': \(enValue)"
            )
            XCTAssertEqual(
                matches(nonPositionalRegex, in: zhValue),
                [],
                "Non-positional placeholder in zh-Hans '\(key)': \(zhValue)"
            )

            let enSpecifiers = Set(matches(positionalRegex, in: enValue))
            let zhSpecifiers = Set(matches(positionalRegex, in: zhValue))
            XCTAssertEqual(
                enSpecifiers,
                zhSpecifiers,
                "Placeholder mismatch for key '\(key)': en=\(enSpecifiers) vs zh-Hans=\(zhSpecifiers)"
            )
        }
    }

    func testEverySourceLocalizerLiteralKeyExistsInBothTables() throws {
        let locator = ResourceLocator()
        let enTable = locator.loadStringsTable(for: "en")
        let zhTable = locator.loadStringsTable(for: "zh-Hans")

        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourcesDir = testsDir
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/TunnelBar", isDirectory: true)

        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: nil
        ))
        let directRegex = try NSRegularExpression(pattern: #"localizer\(\s*"([^"]+)""#)
        let countRegex = try NSRegularExpression(pattern: #"localizer\.count\(\s*"([^"]+)""#)

        var referencedKeys: Set<String> = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            for key in captureGroupOne(directRegex, in: source) {
                referencedKeys.insert(key)
            }
            for baseKey in captureGroupOne(countRegex, in: source) {
                referencedKeys.insert("\(baseKey).one")
                referencedKeys.insert("\(baseKey).other")
            }
        }

        XCTAssertGreaterThan(referencedKeys.count, 50)
        for key in referencedKeys.sorted() {
            XCTAssertNotNil(enTable[key], "Missing en.lproj key referenced in source: '\(key)'")
            XCTAssertNotNil(zhTable[key], "Missing zh-Hans.lproj key referenced in source: '\(key)'")
        }
    }

    private func captureGroupOne(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard match.numberOfRanges >= 2, let r = Range(match.range(at: 1), in: text) else {
                return nil
            }
            return String(text[r])
        }
    }

    private func matches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }
}
