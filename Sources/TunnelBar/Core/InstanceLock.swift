import AppKit
import Darwin
import Foundation
import os

@_silgen_name("flock")
private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

extension Notification.Name {
    static let tunnelBarActivateExisting = Notification.Name(AppIdentity.activateExistingNotification)
}

enum InstanceLockResult: Sendable {
    case acquired(InstanceLock)
    case alreadyRunning(holderPID: pid_t?)
    case unsupported(errno: Int32)
}

final class InstanceLock: Sendable {
    let lockURL: URL
    private let fdLock: OSAllocatedUnfairLock<Int32>

    private init(fd: Int32, lockURL: URL) {
        self.lockURL = lockURL
        self.fdLock = OSAllocatedUnfairLock(initialState: fd)
    }

    deinit { release() }

    func release() {
        let fdToClose = fdLock.withLock { fd -> Int32 in
            defer { fd = -1 }
            return fd
        }
        if fdToClose >= 0 { _ = Darwin.close(fdToClose) }
    }

    static func acquire(directory: URL = ConfigFileIO.defaultDirectoryURL) -> InstanceLockResult {
        do {
            try ConfigFileIO.ensureDirectory0700(directory)
        } catch let error as POSIXError {
            return .unsupported(errno: error.code.rawValue)
        } catch {
            return .unsupported(errno: EIO)
        }

        let lockURL = directory.appendingPathComponent("instance.lock", isDirectory: false)
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return .unsupported(errno: errno) }

        if posixFlock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = Darwin.fchmod(fd, 0o600)
            _ = Darwin.ftruncate(fd, 0)
            _ = Darwin.lseek(fd, 0, SEEK_SET)
            let payload = Data("\(Darwin.getpid())\n\(Bundle.main.bundlePath)\n".utf8)
            try? ConfigFileIO.writeAll(payload, to: fd)
            return .acquired(InstanceLock(fd: fd, lockURL: lockURL))
        }

        let flockErrno = errno
        defer { _ = Darwin.close(fd) }
        if flockErrno == EWOULDBLOCK || flockErrno == EAGAIN {
            return .alreadyRunning(holderPID: readHolderPID(from: fd))
        }
        return .unsupported(errno: flockErrno)
    }

    @MainActor
    static func handoffToExistingInstance(holderPID: pid_t?) {
        if let holderPID, let runningApp = NSRunningApplication(processIdentifier: holderPID) {
            NSApplication.shared.yieldActivation(to: runningApp)
        }
        DistributedNotificationCenter.default().postNotificationName(
            .tunnelBarActivateExisting,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private static func readHolderPID(from fd: Int32) -> pid_t? {
        _ = Darwin.lseek(fd, 0, SEEK_SET)
        var buffer = [UInt8](repeating: 0, count: 256)
        let bytesRead = Darwin.read(fd, &buffer, buffer.count)
        guard bytesRead > 0 else { return nil }
        let firstLine = String(decoding: buffer.prefix(bytesRead), as: UTF8.self)
            .split(separator: "\n", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstLine, let pid = pid_t(firstLine), pid > 0 else { return nil }
        return pid
    }
}
