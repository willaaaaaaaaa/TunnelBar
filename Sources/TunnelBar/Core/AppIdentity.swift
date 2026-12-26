import Foundation

enum AppIdentity: Sendable {
    static let bundleIdentifier = "io.github.willaaaaaaaaa.TunnelBar"

    static var activeBundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? bundleIdentifier
    }

    static let activateExistingNotification = "\(bundleIdentifier).activateExisting"
    static let networkMonitorQueueLabel = "\(bundleIdentifier).network-monitor"
    static let controlSocketAcceptQueueLabel = "\(bundleIdentifier).control-socket-accept"
    static let controlSocketIOQueueLabel = "\(bundleIdentifier).control-socket-io"

    static var appVersionString: String {
        guard Bundle.main.bundleIdentifier == bundleIdentifier,
              let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return "1.1.0" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "1.1.0" : trimmed
    }
}
