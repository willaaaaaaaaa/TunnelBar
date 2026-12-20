import Darwin
import Foundation
import os

enum CredentialStoreError: Error, Equatable, Sendable, LocalizedError {
    case symlinkRejected
    case insecurePermissions(mode: mode_t)
    case unexpectedOwner(uid: uid_t)
    case notRegularFile
    case payloadTooLarge
    case corruptPayload
    case posix(Int32)

    var errorDescription: String? {
        switch self {
        case .symlinkRejected:
            "Could not access credentials.json because symbolic links are not allowed."
        case let .insecurePermissions(mode):
            "Could not access credentials.json because its permissions (\(String(format: "%04o", mode))) allow group or world access."
        case let .unexpectedOwner(uid):
            "Could not access credentials.json because it is owned by another user (UID \(uid))."
        case .notRegularFile:
            "Could not access credentials.json because the path is not a regular file."
        case .payloadTooLarge:
            "Could not access credentials.json because the file exceeds the maximum allowed size."
        case .corruptPayload:
            "Could not read credentials.json because the file format is invalid."
        case let .posix(code):
            "Could not access credentials.json: \(String(cString: strerror(code))) (errno \(code))."
        }
    }
}

struct CredentialStore: Sendable {
    private static let currentPayloadVersion = 1
    private static let maxPayloadBytes = 4 * 1024 * 1024

    private struct Payload: Codable {
        var version: Int
        var passwords: [String: String]
    }

    private struct FileStamp: Equatable {
        let dev: dev_t
        let ino: ino_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t

        init(_ st: stat) {
            dev = st.st_dev
            ino = st.st_ino
            mtimeSec = st.st_mtimespec.tv_sec
            mtimeNsec = st.st_mtimespec.tv_nsec
            size = st.st_size
        }
    }

    private struct CacheState {
        var stamp: FileStamp?
        var passwords: [String: String] = [:]

        mutating func invalidate() {
            stamp = nil
            passwords = [:]
        }
    }

    let fileURL: URL
    private let cache = OSAllocatedUnfairLock(initialState: CacheState())

    static func defaultFileURL(forConfigURL configURL: URL = ConfigFileIO.defaultFileURL) -> URL {
        configURL.deletingLastPathComponent().appendingPathComponent("credentials.json", isDirectory: false)
    }

    init(fileURL: URL = CredentialStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    func password(for id: UUID) -> String? { try? loadPasswordStrict(for: id) }
    func hasPassword(for id: UUID) -> Bool { password(for: id) != nil }

    func loadPasswordStrict(for id: UUID) throws -> String? {
        let passwords = try cache.withLock { try loadPasswordsLocked(&$0) }
        guard let secret = passwords[id.uuidString], !secret.isEmpty else { return nil }
        return secret
    }

    func setPassword(_ password: String, for id: UUID) throws {
        if password.isEmpty {
            try deletePassword(for: id)
            return
        }
        try cache.withLock { state in
            var passwords = (try statTargetStrict(state: &state)) != nil ? try loadPasswordsLocked(&state) : [:]
            passwords[id.uuidString] = password
            try savePasswordsLocked(passwords, state: &state)
        }
    }

    func deletePassword(for id: UUID) throws {
        try cache.withLock { state in
            guard (try statTargetStrict(state: &state)) != nil else {
                state.invalidate()
                return
            }
            var passwords = try loadPasswordsLocked(&state)
            guard passwords.removeValue(forKey: id.uuidString) != nil else { return }
            try savePasswordsLocked(passwords, state: &state)
        }
    }

    private func loadPasswordsLocked(_ state: inout CacheState) throws -> [String: String] {
        do {
            guard let st = try statTargetStrict(state: &state) else {
                state.invalidate()
                return [:]
            }
            let stamp = FileStamp(st)
            if state.stamp == stamp {
                return state.passwords
            }

            let fd = Darwin.open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                let code = errno
                if code == ENOENT {
                    state.invalidate()
                    return [:]
                }
                throw code == ELOOP ? CredentialStoreError.symlinkRejected : CredentialStoreError.posix(code)
            }
            defer { _ = Darwin.close(fd) }

            var fst = stat()
            guard Darwin.fstat(fd, &fst) == 0 else { throw CredentialStoreError.posix(errno) }
            try Self.validateRegularOwner0600(fst)
            guard fst.st_size <= Self.maxPayloadBytes else { throw CredentialStoreError.payloadTooLarge }

            let initialSize = max(0, Int(fst.st_size))
            var data = Data()
            data.reserveCapacity(initialSize)
            var buffer = [UInt8](repeating: 0, count: max(min(initialSize, 65_536), 4_096))
            while true {
                let readCount = Darwin.read(fd, &buffer, buffer.count)
                if readCount < 0 {
                    if errno == EINTR { continue }
                    throw CredentialStoreError.posix(errno)
                }
                if readCount == 0 { break }
                if data.count + readCount > Self.maxPayloadBytes { throw CredentialStoreError.payloadTooLarge }
                data.append(buffer, count: readCount)
            }

            let passwords: [String: String]
            if data.isEmpty {
                passwords = [:]
            } else {
                do {
                    passwords = try JSONDecoder().decode(Payload.self, from: data).passwords
                } catch {
                    throw CredentialStoreError.corruptPayload
                }
            }
            state.stamp = FileStamp(fst)
            state.passwords = passwords
            return passwords
        } catch {
            state.invalidate()
            throw error
        }
    }

    private func statTargetStrict(state: inout CacheState) throws -> stat? {
        var st = stat()
        if Darwin.lstat(fileURL.path, &st) != 0 {
            let code = errno
            if code == ENOENT { return nil }
            state.invalidate()
            throw CredentialStoreError.posix(code)
        }
        do {
            try Self.validateRegularOwner0600(st)
            return st
        } catch {
            state.invalidate()
            throw error
        }
    }

    private func savePasswordsLocked(_ passwords: [String: String], state: inout CacheState) throws {
        _ = try statTargetStrict(state: &state)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Payload(version: Self.currentPayloadVersion, passwords: passwords))
        try ConfigFileIO.writeAtomic0600(data: data, to: fileURL)

        var newSt = stat()
        if Darwin.lstat(fileURL.path, &newSt) == 0 {
            state.stamp = FileStamp(newSt)
            state.passwords = passwords
        } else {
            state.invalidate()
        }
    }

    private static func validateRegularOwner0600(_ st: stat) throws {
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK { throw CredentialStoreError.symlinkRejected }
        if fileType != S_IFREG { throw CredentialStoreError.notRegularFile }
        if st.st_uid != Darwin.geteuid() { throw CredentialStoreError.unexpectedOwner(uid: st.st_uid) }
        if (st.st_mode & 0o077) != 0 { throw CredentialStoreError.insecurePermissions(mode: st.st_mode & 0o777) }
    }
}
