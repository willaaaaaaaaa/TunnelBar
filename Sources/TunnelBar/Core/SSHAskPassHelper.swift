import Darwin
import Foundation

enum SSHAskPassError: Error, Equatable, Sendable {
    case notAskPassMode
    case nonPasswordPromptRejected
    case missingEnvironmentConfiguration
    case invalidTunnelID
    case insecureCredentialStore
    case missingCredential
}

enum SSHAskPassHelper: Sendable {
    static let internalModeEnvKey = "TUNNELBAR_INTERNAL_ASKPASS"
    static let storePathEnvKey = "TUNNELBAR_ASKPASS_STORE_PATH"
    static let tunnelIDEnvKey = "TUNNELBAR_ASKPASS_TUNNEL_ID"

    private static let nonPasswordPromptMarkers = [
        "yes/no",
        "authenticity of host",
        "fingerprint",
        "continue connecting",
    ]

    static func isNonPasswordPrompt(_ prompt: String) -> Bool {
        let lowered = prompt.lowercased()
        return nonPasswordPromptMarkers.contains { lowered.contains($0) }
    }

    static func resolveAskPassExecutablePath() -> String {
        Bundle.main.executablePath ?? CommandLine.arguments[0]
    }

    static func evaluateAskPassRequest(
        arguments: [String],
        environment: [String: String]
    ) -> Result<String, SSHAskPassError> {
        guard environment[internalModeEnvKey] == "1" else {
            return .failure(.notAskPassMode)
        }
        if isNonPasswordPrompt(arguments.dropFirst().first ?? "") {
            return .failure(.nonPasswordPromptRejected)
        }
        guard let storePath = environment[storePathEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !storePath.isEmpty,
              let tunnelIDString = environment[tunnelIDEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tunnelIDString.isEmpty
        else {
            return .failure(.missingEnvironmentConfiguration)
        }
        guard let tunnelID = UUID(uuidString: tunnelIDString) else {
            return .failure(.invalidTunnelID)
        }

        let store = CredentialStore(fileURL: URL(fileURLWithPath: storePath, isDirectory: false))
        do {
            guard let password = try store.loadPasswordStrict(for: tunnelID), !password.isEmpty else {
                return .failure(.missingCredential)
            }
            return .success(password)
        } catch let error as CredentialStoreError {
            switch error {
            case .symlinkRejected, .insecurePermissions, .unexpectedOwner, .notRegularFile, .posix:
                return .failure(.insecureCredentialStore)
            case .payloadTooLarge, .corruptPayload:
                return .failure(.missingCredential)
            }
        } catch {
            return .failure(.missingCredential)
        }
    }

    static func runIfAskPassMode() -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard environment[internalModeEnvKey] == "1" else { return false }

        switch evaluateAskPassRequest(arguments: CommandLine.arguments, environment: environment) {
        case let .success(password):
            let ok = (try? ConfigFileIO.writeAll(Data((password + "\n").utf8), to: STDOUT_FILENO)) != nil
            Darwin.exit(ok ? 0 : 1)
        case .failure:
            Darwin.exit(1)
        }
    }
}
