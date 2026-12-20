import AppKit
import Foundation
import ServiceManagement

enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    case notFound
}

enum LaunchAtLoginResult: Equatable, Sendable {
    case updated(LaunchAtLoginStatus)
    case failed(status: LaunchAtLoginStatus, errorDescription: String)
}

@MainActor
enum LaunchAtLoginManager {
    static var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    static var isEnabled: Bool { status == .enabled }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> LaunchAtLoginResult {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return .updated(status)
        } catch {
            return .failed(status: status, errorDescription: error.localizedDescription)
        }
    }

    static func openSystemSettingsLoginItems() {
        if let url = URL(string: "x-apple.systemsettings:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
