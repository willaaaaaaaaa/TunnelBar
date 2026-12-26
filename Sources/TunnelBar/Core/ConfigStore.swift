import Darwin
import Foundation
import Observation

enum ConfigLoadState: Equatable, Sendable {
    case writable
    case partialRecovery(droppedCount: Int, backupURL: URL?)
    case readOnlyNewerSchema(version: Int)
    case readOnlyCorrupt(message: String, backupURL: URL?)

    var isReadOnly: Bool {
        if case .writable = self { return false }
        return true
    }
}

struct ConfigLoadOutcome: Sendable {
    var config: AppConfig = AppConfig(version: AppConfig.currentSchemaVersion)
    var loadState: ConfigLoadState
    var loadedVersion: Int? = nil
    var needsV1Backup = false
    var needsV2Backup = false
    var rawOriginalData: Data? = nil
    var v1MigrationSnapshot: V1MigrationSnapshot? = nil
}

struct ConfigFileIO: Sendable {
    let fileURL: URL

    static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tunnelbar", isDirectory: true)
    }

    static var defaultFileURL: URL {
        defaultDirectoryURL.appendingPathComponent("config.json", isDirectory: false)
    }

    init(fileURL: URL = ConfigFileIO.defaultFileURL) {
        self.fileURL = fileURL
    }

    var v1BackupURL: URL {
        let resolved = resolvedTargetURL()
        return resolved.deletingLastPathComponent()
            .appendingPathComponent("\(resolved.lastPathComponent).v1.bak", isDirectory: false)
    }

    var v2BackupURL: URL {
        let resolved = resolvedTargetURL()
        return resolved.deletingLastPathComponent()
            .appendingPathComponent("\(resolved.lastPathComponent).v2.bak", isDirectory: false)
    }

    func load() -> ConfigLoadOutcome {
        let resolvedURL = resolvedTargetURL()
        let rawData: Data
        do {
            rawData = try Data(contentsOf: resolvedURL)
        } catch {
            let nsErr = error as NSError
            if (nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileReadNoSuchFileError)
                || (error as? POSIXError)?.code == .ENOENT
            {
                return ConfigLoadOutcome(loadState: .writable)
            }
            return ConfigLoadOutcome(loadState: .readOnlyCorrupt(message: error.localizedDescription, backupURL: nil))
        }

        do {
            let schemaVersion = try AppConfig.probeSchemaVersion(from: rawData)
            if schemaVersion > AppConfig.currentSchemaVersion {
                let decoded = (try? AppConfig.decodeLossy(from: rawData))?.config
                let readOnlyConfig = AppConfig(
                    version: schemaVersion,
                    tunnels: decoded?.tunnels ?? [],
                    global: decoded?.global ?? GlobalConfig()
                )
                return ConfigLoadOutcome(
                    config: readOnlyConfig,
                    loadState: .readOnlyNewerSchema(version: schemaVersion),
                    loadedVersion: schemaVersion,
                    rawOriginalData: rawData
                )
            }

            let (decoded, lossy) = try AppConfig.decodeLossy(from: rawData)
            let needsV1Backup = decoded.version == 1 && !FileManager.default.fileExists(atPath: v1BackupURL.path)
            let needsV2Backup = decoded.version == 2 && !FileManager.default.fileExists(atPath: v2BackupURL.path)
            let v1Snapshot: V1MigrationSnapshot? = needsV1Backup ? {
                let rawKeepAlive = AppConfig.extractRawV1KeepAlive(from: rawData)
                return V1MigrationSnapshot(
                    tunnels: decoded.tunnels,
                    rawServerAliveInterval: rawKeepAlive.interval,
                    rawServerAliveCountMax: rawKeepAlive.countMax
                )
            }() : nil

            let normalized = AppConfig(version: AppConfig.currentSchemaVersion, tunnels: decoded.tunnels, global: decoded.global)
            let state: ConfigLoadState = lossy.droppedCount > 0
                ? .partialRecovery(droppedCount: lossy.droppedCount, backupURL: try? writeTimestampedBackup(rawData, kind: "partial"))
                : .writable
            return ConfigLoadOutcome(
                config: normalized,
                loadState: state,
                loadedVersion: decoded.version,
                needsV1Backup: needsV1Backup,
                needsV2Backup: needsV2Backup,
                rawOriginalData: rawData,
                v1MigrationSnapshot: v1Snapshot
            )
        } catch {
            let backupURL = try? writeTimestampedBackup(rawData, kind: "corrupt")
            return ConfigLoadOutcome(
                loadState: .readOnlyCorrupt(message: error.localizedDescription, backupURL: backupURL),
                rawOriginalData: rawData
            )
        }
    }

    func save(_ config: AppConfig) throws {
        var configToSave = config
        configToSave.version = AppConfig.currentSchemaVersion
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.writeAtomic0600(data: try encoder.encode(configToSave), to: resolvedTargetURL())
    }

    @discardableResult
    func writeV1BackupIfMissing(_ rawData: Data) throws -> URL {
        let backup = v1BackupURL
        if !FileManager.default.fileExists(atPath: backup.path) {
            try Self.writeAtomic0600(data: rawData, to: backup)
        }
        return backup
    }

    @discardableResult
    func writeV2BackupIfMissing(_ rawData: Data) throws -> URL {
        let backup = v2BackupURL
        if !FileManager.default.fileExists(atPath: backup.path) {
            try Self.writeAtomic0600(data: rawData, to: backup)
        }
        return backup
    }

    func writeTimestampedBackup(_ rawData: Data, kind: String) throws -> URL {
        let resolved = resolvedTargetURL()
        let backupURL = resolved.deletingLastPathComponent()
            .appendingPathComponent("\(resolved.lastPathComponent).\(kind)-\(Self.iso8601FilenameTimestamp())", isDirectory: false)
        try Self.writeAtomic0600(data: rawData, to: backupURL)
        return backupURL
    }

    func resolvedTargetURL() -> URL {
        var current = fileURL
        let fm = FileManager.default
        for _ in 0..<16 {
            var st = stat()
            guard Darwin.lstat(current.path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFLNK,
                  let dest = try? fm.destinationOfSymbolicLink(atPath: current.path)
            else {
                break
            }
            current = dest.hasPrefix("/")
                ? URL(fileURLWithPath: dest)
                : current.deletingLastPathComponent().appendingPathComponent(dest)
        }
        return current.resolvingSymlinksInPath()
    }

    static func ensureDirectory0700(_ directory: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: directory.path, isDirectory: &isDir) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = Darwin.chmod(directory.path, 0o700)
            return
        }
        let resolvedDir = directory.resolvingSymlinksInPath().path
        var st = stat()
        if Darwin.lstat(resolvedDir, &st) == 0, st.st_uid == Darwin.getuid() {
            _ = Darwin.chmod(resolvedDir, 0o700)
        }
    }

    private static func posixError(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw posixError()
                }
                totalWritten += written
            }
        }
    }

    static func writeAtomic0600(data: Data, to resolvedTargetURL: URL) throws {
        let parentDir = resolvedTargetURL.deletingLastPathComponent()
        try ensureDirectory0700(parentDir)

        let tmpPath = parentDir.appendingPathComponent(".\(resolvedTargetURL.lastPathComponent).tmp.\(UUID().uuidString)", isDirectory: false).path
        let fd = Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixError() }

        var fdClosed = false
        var renamed = false
        defer {
            if !fdClosed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tmpPath) }
        }

        try writeAll(data, to: fd)
        guard Darwin.fchmod(fd, 0o600) == 0, Darwin.fsync(fd) == 0 else { throw posixError() }
        fdClosed = true
        guard Darwin.close(fd) == 0, Darwin.rename(tmpPath, resolvedTargetURL.path) == 0 else { throw posixError() }
        renamed = true

        let dirFD = Darwin.open(parentDir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if dirFD >= 0 {
            _ = Darwin.fsync(dirFD)
            _ = Darwin.close(dirFD)
        }
    }

    private static func iso8601FilenameTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        return formatter.string(from: Date())
    }
}

@MainActor
@Observable
final class ConfigStore {
    private(set) var config: AppConfig
    private(set) var loadState: ConfigLoadState
    private(set) var configRevision: Int = 0
    private(set) var lastSaveError: String?

    @ObservationIgnored private let io: ConfigFileIO
    @ObservationIgnored private var needsV1Backup: Bool
    @ObservationIgnored private var rawV1Data: Data?
    @ObservationIgnored private var needsV2Backup: Bool
    @ObservationIgnored private var rawV2Data: Data?
    @ObservationIgnored private var pendingV1MigrationSnapshot: V1MigrationSnapshot?

    var isReadOnly: Bool { loadState.isReadOnly }
    var configURL: URL { io.fileURL }
    var needsV1LeftoverMigration: Bool { pendingV1MigrationSnapshot != nil }
    var v1MigrationSnapshot: V1MigrationSnapshot? { pendingV1MigrationSnapshot }

    init(io: ConfigFileIO = ConfigFileIO()) {
        self.io = io
        let outcome = io.load()
        self.config = outcome.config
        self.loadState = outcome.loadState
        self.needsV1Backup = outcome.needsV1Backup
        self.rawV1Data = outcome.needsV1Backup ? outcome.rawOriginalData : nil
        self.needsV2Backup = outcome.needsV2Backup
        self.rawV2Data = outcome.needsV2Backup ? outcome.rawOriginalData : nil
        self.pendingV1MigrationSnapshot = outcome.v1MigrationSnapshot
    }

    func markV1LeftoverMigrationCompleted() {
        pendingV1MigrationSnapshot = nil
        if needsV1Backup, let rawV1Data, (try? io.writeV1BackupIfMissing(rawV1Data)) != nil {
            needsV1Backup = false
            self.rawV1Data = nil
        }
    }

    func reportSaveError(_ message: String) { lastSaveError = message }
    func clearSaveError() { lastSaveError = nil }

    func addTunnel(_ tunnel: TunnelConfig) { mutateIfWritable { config.tunnels.append(tunnel) } }

    func updateTunnel(_ tunnel: TunnelConfig) {
        guard !isReadOnly, let index = config.tunnels.firstIndex(where: { $0.id == tunnel.id }) else { return }
        config.tunnels[index] = tunnel
        persist()
    }

    func reorderTunnels(_ orderedTunnels: [TunnelConfig]) {
        guard !isReadOnly,
              orderedTunnels.count == config.tunnels.count,
              Set(orderedTunnels.map(\.id)) == Set(config.tunnels.map(\.id)),
              orderedTunnels != config.tunnels
        else { return }
        config.tunnels = orderedTunnels
        persist()
    }

    func deleteTunnel(id: UUID) { mutateIfWritable { config.tunnels.removeAll { $0.id == id } } }
    func updateGlobal(_ global: GlobalConfig) { mutateIfWritable { config.global = global } }

    func dismissPartialRecoveryBanner() {
        guard case .partialRecovery = loadState else { return }
        loadState = .writable
        persist()
    }

    func resetCorruptConfigToDefault() {
        guard case .readOnlyCorrupt = loadState else { return }
        config = AppConfig(version: AppConfig.currentSchemaVersion)
        loadState = .writable
        needsV1Backup = false
        rawV1Data = nil
        needsV2Backup = false
        rawV2Data = nil
        pendingV1MigrationSnapshot = nil
        persist()
    }

    private func mutateIfWritable(_ body: () -> Void) {
        guard !isReadOnly else { return }
        body()
        persist()
    }

    private func persist() {
        do {
            if needsV1Backup, let rawV1Data {
                try io.writeV1BackupIfMissing(rawV1Data)
                needsV1Backup = false
                self.rawV1Data = nil
            }
            if needsV2Backup, let rawV2Data {
                try io.writeV2BackupIfMissing(rawV2Data)
                needsV2Backup = false
                self.rawV2Data = nil
            }
            config.version = AppConfig.currentSchemaVersion
            try io.save(config)
            lastSaveError = nil
            configRevision += 1
        } catch {
            lastSaveError = error.localizedDescription
        }
    }
}
