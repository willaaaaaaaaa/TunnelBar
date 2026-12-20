import Darwin
import Foundation
import os

enum SSHAgentHelper: Sendable {
    private static let cachedLaunchdSocket = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static let extraPathEntries = ["/opt/homebrew/bin", "/usr/local/bin"]

    static func resolveAuthSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        queryLaunchctl: (@Sendable () async -> String?)? = nil
    ) async -> String? {
        if let envSock = environment["SSH_AUTH_SOCK"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envSock.isEmpty {
            return envSock
        }
        if let cached = cachedLaunchdSocket.withLock({ $0 }), Darwin.access(cached, R_OK) == 0 {
            return cached
        }

        let queried: String?
        if let queryLaunchctl {
            queried = await queryLaunchctl()
        } else if let res = await SubprocessRunner.run(
            executable: "/bin/launchctl",
            arguments: ["getenv", "SSH_AUTH_SOCK"],
            timeout: .seconds(1)
        ), res.status == 0 {
            let trimmed = String(decoding: res.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            queried = trimmed.isEmpty ? nil : trimmed
        } else {
            queried = nil
        }

        cachedLaunchdSocket.withLock { $0 = queried }
        return queried
    }

    static func resetCacheForTesting() {
        cachedLaunchdSocket.withLock { $0 = nil }
    }

    static func buildEnvironmentAsync(
        base: [String: String] = ProcessInfo.processInfo.environment,
        authMethod: SSHAuthMethod = .key,
        tunnelID: UUID? = nil,
        credentialStoreURL: URL? = nil,
        askPassExecutablePath: String? = nil
    ) async -> [String: String] {
        buildEnvironment(
            base: base,
            authMethod: authMethod,
            tunnelID: tunnelID,
            credentialStoreURL: credentialStoreURL,
            askPassExecutablePath: askPassExecutablePath,
            resolvedAuthSocket: await resolveAuthSocketPath(environment: base)
        )
    }

    static func buildEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        authMethod: SSHAuthMethod = .key,
        tunnelID: UUID? = nil,
        credentialStoreURL: URL? = nil,
        askPassExecutablePath: String? = nil,
        resolvedAuthSocket: String? = nil
    ) -> [String: String] {
        var env = base
        let envSock = base["SSH_AUTH_SOCK"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let envSock, !envSock.isEmpty {
            env["SSH_AUTH_SOCK"] = envSock
        } else if let resolvedAuthSocket, !resolvedAuthSocket.isEmpty {
            env["SSH_AUTH_SOCK"] = resolvedAuthSocket
        } else if let cached = cachedLaunchdSocket.withLock({ $0 }), Darwin.access(cached, R_OK) == 0 {
            env["SSH_AUTH_SOCK"] = cached
        }

        var components = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for entry in extraPathEntries where !components.contains(entry) { components.append(entry) }
        env["PATH"] = components.joined(separator: ":")

        switch authMethod {
        case .key:
            env.removeValue(forKey: SSHAskPassHelper.internalModeEnvKey)
            env.removeValue(forKey: SSHAskPassHelper.storePathEnvKey)
            env.removeValue(forKey: SSHAskPassHelper.tunnelIDEnvKey)
        case .password:
            env["SSH_ASKPASS"] = askPassExecutablePath ?? SSHAskPassHelper.resolveAskPassExecutablePath()
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = "tunnelbar:0"
            env[SSHAskPassHelper.internalModeEnvKey] = "1"
            if let credentialStoreURL { env[SSHAskPassHelper.storePathEnvKey] = credentialStoreURL.path }
            if let tunnelID { env[SSHAskPassHelper.tunnelIDEnvKey] = tunnelID.uuidString }
        }
        return env
    }
}
