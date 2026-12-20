import Foundation

enum AppIdentity: Sendable {
    static let bundleIdentifier = "io.github.willaaaaaaaaa.TunnelBar"

    static var activeBundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? bundleIdentifier
    }

    static let activateExistingNotification = "\(bundleIdentifier).activateExisting"
    static let networkMonitorQueueLabel = "\(bundleIdentifier).network-monitor"
}
