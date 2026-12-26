import CoreFoundation
import Foundation
import Observation

private final class ResourceLocatorBundleAnchor {}

struct ResourceLocator: Sendable {
    static let spmResourceBundleName = "TunnelBar_TunnelBar.bundle"
    static let stringsFilename = "Localizable.strings"

    let candidateDirectories: [URL]

    init(explicitSearchRoots: [URL]? = nil) {
        self.candidateDirectories = explicitSearchRoots ?? Self.defaultCandidateDirectories()
    }

    static func defaultCandidateDirectories(
        mainResourceURL: URL? = Bundle.main.resourceURL,
        mainBundleURL: URL = Bundle.main.bundleURL,
        executableURL: URL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath(),
        anchorBundleURL: URL = Bundle(for: ResourceLocatorBundleAnchor.self).bundleURL
    ) -> [URL] {
        var candidates: [URL] = []
        func appendUnique(_ url: URL) {
            let standardized = url.standardizedFileURL
            if !candidates.contains(standardized) {
                candidates.append(standardized)
            }
        }

        if let mainResourceURL {
            appendUnique(mainResourceURL)
        }
        let bundleParents: [URL] = [
            mainResourceURL,
            mainBundleURL,
            executableURL.deletingLastPathComponent(),
            anchorBundleURL.deletingLastPathComponent(),
        ].compactMap { $0 }

        for parent in bundleParents {
            let bundleDir = parent.appendingPathComponent(spmResourceBundleName, isDirectory: true)
            appendUnique(bundleDir.appendingPathComponent("Contents/Resources", isDirectory: true))
            appendUnique(bundleDir)
        }
        return candidates
    }

    func stringsFileURL(for languageCode: String) -> URL? {
        let fm = FileManager.default
        let targetLprojLower = "\(languageCode.lowercased()).lproj"

        for directory in candidateDirectories {
            let direct = directory
                .appendingPathComponent("\(languageCode).lproj", isDirectory: true)
                .appendingPathComponent(Self.stringsFilename, isDirectory: false)
            if fm.isReadableFile(atPath: direct.path) { return direct }

            guard let entries = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries where entry.lastPathComponent.lowercased() == targetLprojLower {
                let stringsURL = entry.appendingPathComponent(Self.stringsFilename, isDirectory: false)
                if fm.isReadableFile(atPath: stringsURL.path) { return stringsURL }
            }
        }
        return nil
    }

    func loadStringsTable(for languageCode: String) -> [String: String] {
        guard let url = stringsFileURL(for: languageCode),
              let dict = NSDictionary(contentsOf: url) as? [String: String]
        else { return [:] }
        return dict
    }
}

@MainActor
@Observable
final class Localizer {
    nonisolated static let supportedLanguageCodes = ["en", "zh-Hans"]
    private nonisolated static let posixLocale = Locale(identifier: "en_US_POSIX")

    var language: AppLanguage {
        didSet { applyLanguagePreference(syncDefaults: true) }
    }

    private(set) var effectiveLanguageCode: String
    private(set) var locale: Locale

    @ObservationIgnored private let tables: [String: [String: String]]
    @ObservationIgnored private let userDefaults: UserDefaults?
    @ObservationIgnored private let systemLanguagesProvider: @Sendable () -> [String]

    init(
        language: AppLanguage = .english,
        locator: ResourceLocator = ResourceLocator(),
        userDefaults: UserDefaults? = .standard,
        systemLanguagesProvider: @escaping @Sendable () -> [String] = Localizer.readGlobalSystemLanguages,
        syncDefaultsOnInit: Bool = true
    ) {
        self.tables = Dictionary(uniqueKeysWithValues: Self.supportedLanguageCodes.map { ($0, locator.loadStringsTable(for: $0)) })
        self.userDefaults = userDefaults
        self.systemLanguagesProvider = systemLanguagesProvider
        self.language = language

        let resolved = Self.resolveEffectiveLanguage(for: language, systemLanguages: systemLanguagesProvider())
        self.effectiveLanguageCode = resolved
        self.locale = Locale(identifier: resolved)
        if syncDefaultsOnInit { syncAppleLanguagesDefaults(for: language) }
    }

    nonisolated static func readGlobalSystemLanguages() -> [String] {
        if let raw = CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication) as? [String],
           !raw.isEmpty
        {
            return raw
        }
        return Locale.preferredLanguages
    }

    nonisolated static func resolveEffectiveLanguage(for preference: AppLanguage, systemLanguages: [String]) -> String {
        switch preference {
        case .english: "en"
        case .simplifiedChinese: "zh-Hans"
        case .system: Bundle.preferredLocalizations(from: supportedLanguageCodes, forPreferences: systemLanguages).first ?? "en"
        }
    }

    func refreshSystemLanguage() {
        guard language == .system else { return }
        applyLanguagePreference(syncDefaults: false)
    }

    func callAsFunction(_ key: String, _ args: CVarArg...) -> String {
        let template = tables[effectiveLanguageCode]?[key] ?? tables["en"]?[key] ?? key
        guard !args.isEmpty else { return template }
        return String(format: template, locale: Self.posixLocale, arguments: args)
    }

    func count(_ baseKey: String, _ n: Int) -> String {
        self("\(baseKey).\(n == 1 ? "one" : "other")", Int64(n))
    }

    func describe(_ reason: InvalidConfigReason) -> String {
        switch reason {
        case .emptyHost: self("error.config.empty_host")
        case .emptyPorts: self("error.config.empty_ports")
        case .emptyRules: self("error.config.empty_rules")
        case .unsupportedForwardType: self("error.config.unsupported_forward_type")
        case .invalidCharactersInTarget: self("error.config.invalid_characters")
        case let .invalidPort(port): self("error.config.invalid_port", Int64(port))
        case let .duplicateLocalPort(port, otherTunnelName):
            self("error.config.duplicate_local_port", Int64(port), otherTunnelName.isEmpty ? self("tunnel.untitled") : otherTunnelName)
        case .emptyPassword: self("error.config.empty_password")
        case let .missingIdentityFile(path): self("error.config.missing_key_file", path)
        }
    }

    func describe(_ error: CredentialStoreError) -> String {
        switch error {
        case .symlinkRejected: self("error.credentials.symlink")
        case let .insecurePermissions(mode): self("error.credentials.insecure_permissions", String(format: "%04o", mode))
        case let .unexpectedOwner(uid): self("error.credentials.unexpected_owner", Int64(uid))
        case .notRegularFile: self("error.credentials.not_regular_file")
        case .payloadTooLarge: self("error.credentials.payload_too_large")
        case .corruptPayload: self("error.credentials.corrupt_payload")
        case let .posix(code): self("error.credentials.posix", String(cString: strerror(code)), Int64(code))
        }
    }

    func describe(_ error: SSHImportError) -> String {
        switch error {
        case .emptyInput: self("error.import.empty_input")
        case .unterminatedQuote: self("error.import.unterminated_quote")
        case .remoteForwardUnsupported: self("error.import.remote_forward_unsupported")
        case .missingHost: self("error.import.missing_host")
        case .missingForwards: self("error.import.missing_forwards")
        case let .invalidForwardSpec(spec): self("error.import.invalid_forward_spec", spec)
        case let .invalidPort(rawPort): self("error.import.invalid_port", rawPort)
        case .invalidTargetSyntax: self("error.import.invalid_target_syntax")
        case let .missingOptionArgument(flag): self("error.import.missing_option_argument", flag)
        }
    }

    func describe(_ failure: UpdateCheckFailure) -> String {
        switch failure {
        case let .rateLimited(statusCode): self("about.updates.failed.rate_limit", Int64(statusCode))
        case let .httpStatus(statusCode): self("about.updates.failed.http", Int64(statusCode))
        case let .invalidReleaseTag(tag): self("about.updates.failed.invalid_tag", tag)
        case let .transport(detail): self("about.updates.failed", detail)
        }
    }

    func describe(_ failure: TunnelFailure) -> String {
        switch failure {
        case let .invalidConfiguration(reason):
            return describe(reason)
        case let .localPortInUse(port, pid, processName):
            if let pid, let processName, !processName.isEmpty {
                return self("error.tunnel.port_in_use_named", Int64(port), processName, Int64(pid))
            }
            return pid.map { self("error.tunnel.port_in_use_pid", Int64(port), Int64($0)) }
                ?? self("error.tunnel.port_in_use_generic", Int64(port))
        case let .sshConfigForwardConflict(port):
            return self("error.tunnel.ssh_config_forward_conflict", Int64(port))
        case let .sshConfigError(detail):
            return withDetail("error.tunnel.ssh_config_error", detailKey: "error.tunnel.ssh_config_error_detail", detail)
        case let .authenticationFailed(detail):
            return withDetail("error.tunnel.auth_failed", detailKey: "error.tunnel.auth_failed_detail", detail)
        case let .hostKeyVerificationFailed(detail):
            return withDetail("error.tunnel.host_key_failed", detailKey: "error.tunnel.host_key_failed_detail", detail)
        case .sshDetached:
            return self("error.tunnel.ssh_detached")
        case let .connectionRefusedOrUnreachable(detail):
            return withDetail("error.tunnel.unreachable", detailKey: "error.tunnel.unreachable_detail", detail)
        case let .connectionTimedOut(seconds):
            return self("error.tunnel.timed_out", Int64(seconds))
        case let .connectionDropped(code, stderrTail):
            return stderrTail.isEmpty
                ? self("error.tunnel.dropped", Int64(code))
                : self("error.tunnel.dropped_detail", Int64(code), stderrTail)
        case let .reconnectExhausted(attempts, lastDetail):
            return (lastDetail?.isEmpty == false)
                ? self("error.tunnel.reconnect_exhausted_detail", Int64(attempts), lastDetail!)
                : self("error.tunnel.reconnect_exhausted", Int64(attempts))
        }
    }

    func describe(_ warning: TunnelWarning) -> String {
        switch warning {
        case let .remoteTargetRefused(remoteHost, remotePort, _):
            return self("warning.remote_target_refused", remoteHost, Int64(remotePort))
        case let .portShadowed(port, processName, pid, listenAddress):
            if let processName, !processName.isEmpty, let pid {
                return self("warning.port_shadowed_named", Int64(port), processName, Int64(pid), listenAddress)
            }
            if let pid {
                return self("warning.port_shadowed_pid", Int64(port), Int64(pid), listenAddress)
            }
            return self("warning.port_shadowed_address", Int64(port), listenAddress)
        }
    }

    private func withDetail(_ baseKey: String, detailKey: String, _ detail: String) -> String {
        detail.isEmpty ? self(baseKey) : self(detailKey, detail)
    }

    private func applyLanguagePreference(syncDefaults: Bool) {
        let resolved = Self.resolveEffectiveLanguage(for: language, systemLanguages: systemLanguagesProvider())
        if effectiveLanguageCode != resolved {
            effectiveLanguageCode = resolved
            locale = Locale(identifier: resolved)
        }
        if syncDefaults { syncAppleLanguagesDefaults(for: language) }
    }

    private func syncAppleLanguagesDefaults(for preference: AppLanguage) {
        guard let userDefaults else { return }
        switch preference {
        case .english: userDefaults.set(["en"], forKey: "AppleLanguages")
        case .simplifiedChinese: userDefaults.set(["zh-Hans", "en"], forKey: "AppleLanguages")
        case .system: userDefaults.removeObject(forKey: "AppleLanguages")
        }
    }
}
