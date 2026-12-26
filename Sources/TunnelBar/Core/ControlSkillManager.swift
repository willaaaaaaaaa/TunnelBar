import Darwin
import Foundation

enum ControlSkillError: Error, Equatable, Sendable, LocalizedError {
    case bundledSkillNotFound
    case invalidTargetDirectory(String)
    case selfOverwriteForbidden(String)
    case ioFailed(String)

    var message: String {
        switch self {
        case .bundledSkillNotFound:
            "Bundled '\(ControlSkillManager.skillName)' skill was not found. Reinstall TunnelBar.app or run from a repository checkout."
        case let .invalidTargetDirectory(detail):
            detail
        case let .selfOverwriteForbidden(detail):
            detail
        case let .ioFailed(detail):
            detail
        }
    }

    var errorDescription: String? {
        message
    }
}

struct ControlSkillShowResult: Codable, Equatable, Sendable {
    let ok: Bool
    let skill: String
    let version: String?
    let source: String
    let content: String

    init(
        ok: Bool = true,
        skill: String = ControlSkillManager.skillName,
        version: String?,
        source: String,
        content: String
    ) {
        self.ok = ok
        self.skill = skill
        self.version = version
        self.source = source
        self.content = content
    }
}

struct ControlSkillInstallResult: Codable, Equatable, Sendable {
    let ok: Bool
    let skill: String
    let version: String?
    let source: String
    let dryRun: Bool
    let installedPaths: [String]

    init(
        ok: Bool = true,
        skill: String = ControlSkillManager.skillName,
        version: String?,
        source: String,
        dryRun: Bool,
        installedPaths: [String]
    ) {
        self.ok = ok
        self.skill = skill
        self.version = version
        self.source = source
        self.dryRun = dryRun
        self.installedPaths = installedPaths
    }
}

enum ControlSkillManager: Sendable {
    static let skillName = "tunnelbar"

    private static let defaultRelativeSkillParents = [
        ".agents/skills",
        ".claude/skills",
        ".codex/skills",
        ".gemini/config/skills",
    ]
    private static let fallbackRelativeSkillParent = ".agents/skills"
    private static let maxStagingDepth = 16

    private struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ st: stat) {
            self.device = st.st_dev
            self.inode = st.st_ino
        }
    }

    static func locateBundledSkillDirectory(
        executableURL: URL? = Bundle.main.executableURL,
        mainResourceURL: URL? = Bundle.main.resourceURL,
        fallbackBundleURL: URL = URL(fileURLWithPath: "/Applications/TunnelBar.app", isDirectory: true),
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        fileManager: FileManager = .default
    ) -> URL? {
        let resolvedExecutable = executableURL?.resolvingSymlinksInPath().standardizedFileURL

        // 1. Enclosing .app bundle's Contents/Resources/skills/tunnelbar
        if let execURL = resolvedExecutable {
            var cursor = execURL.deletingLastPathComponent()
            for _ in 0..<4 {
                if cursor.pathExtension == "app" {
                    var isDir: ObjCBool = false
                    if fileManager.fileExists(atPath: cursor.path, isDirectory: &isDir), isDir.boolValue {
                        let candidate = cursor.appendingPathComponent(
                            "Contents/Resources/skills/\(skillName)",
                            isDirectory: true
                        )
                        if let valid = validatedSkillDirectory(candidate, fileManager: fileManager) {
                            return valid
                        }
                    }
                }
                let parent = cursor.deletingLastPathComponent()
                if parent == cursor { break }
                cursor = parent
            }
        }

        // 2. Bundle.main.resourceURL/skills/tunnelbar
        if let resourceURL = mainResourceURL {
            let candidate = resourceURL
                .resolvingSymlinksInPath()
                .appendingPathComponent("skills/\(skillName)", isDirectory: true)
            if let valid = validatedSkillDirectory(candidate, fileManager: fileManager) {
                return valid
            }
        }

        // 3. Fallback /Applications/TunnelBar.app/Contents/Resources/skills/tunnelbar
        let fallbackCandidate = fallbackBundleURL
            .resolvingSymlinksInPath()
            .appendingPathComponent("Contents/Resources/skills/\(skillName)", isDirectory: true)
        if let valid = validatedSkillDirectory(fallbackCandidate, fileManager: fileManager) {
            return valid
        }

        // 4a. Ancestor checkout fallback from currentDirectoryURL (up to 4 levels)
        if let foundFromCWD = searchAncestorCheckout(
            startingAt: currentDirectoryURL.resolvingSymlinksInPath().standardizedFileURL,
            maxParentHops: 4,
            fileManager: fileManager
        ) {
            return foundFromCWD
        }

        // 4b. Ancestor checkout fallback from executableURL (up to 6 levels for swift build / swift test)
        if let execDir = resolvedExecutable?.deletingLastPathComponent(),
           let foundFromExec = searchAncestorCheckout(
               startingAt: execDir,
               maxParentHops: 6,
               fileManager: fileManager
           )
        {
            return foundFromExec
        }

        return nil
    }

    static func parseVersion(fromSkillMarkdown content: String) -> String? {
        var normalized = content
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        normalized = normalized
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard let firstLine = lines.first,
              isFrontmatterDelimiter(firstLine, allowDots: false)
        else {
            return nil
        }

        var closingIndex: Int?
        for idx in 1..<lines.count {
            if isFrontmatterDelimiter(lines[idx], allowDots: true) {
                closingIndex = idx
                break
            }
        }
        guard let closingIndex else {
            return nil
        }

        for idx in 1..<closingIndex {
            let line = lines[idx]
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                continue
            }
            guard let colonIndex = line.firstIndex(of: ":") else {
                continue
            }
            let key = line[..<colonIndex].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard key == "version" else {
                continue
            }

            var value = line[line.index(after: colonIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 2 {
                if (value.hasPrefix("\"") && value.hasSuffix("\""))
                    || (value.hasPrefix("'") && value.hasSuffix("'"))
                {
                    value = String(value.dropFirst().dropLast())
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return value.isEmpty ? nil : value
        }

        return nil
    }

    static func loadSkill(from skillDirectory: URL) throws -> ControlSkillShowResult {
        let resolvedDir = try resolveExistingSkillDirectory(skillDirectory)
        let skillFileURL = resolvedDir.appendingPathComponent("SKILL.md", isDirectory: false)
        let data = try readRegularNonSymlinkFileData(at: skillFileURL)
        guard let content = String(data: data, encoding: .utf8) else {
            throw ControlSkillError.ioFailed("Skill file is not valid UTF-8: \(skillFileURL.path)")
        }
        let version = parseVersion(fromSkillMarkdown: content)
        return ControlSkillShowResult(
            ok: true,
            skill: skillName,
            version: version,
            source: resolvedDir.path,
            content: content
        )
    }

    static func defaultSkillParentDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [URL] {
        var existing: [URL] = []
        for relative in defaultRelativeSkillParents {
            let candidate = homeDirectory.appendingPathComponent(relative, isDirectory: true)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                existing.append(candidate)
            }
        }
        if existing.isEmpty {
            return [homeDirectory.appendingPathComponent(fallbackRelativeSkillParent, isDirectory: true)]
        }
        return existing
    }

    static func installSkill(
        from sourceDirectory: URL,
        into parentDirectories: [URL],
        dryRun: Bool,
        fileManager: FileManager = .default,
        renameStagedIntoDestination: (_ staged: URL, _ destination: URL) -> Int32 = { staged, destination in
            Darwin.rename(staged.path, destination.path) == 0 ? 0 : errno
        }
    ) throws -> ControlSkillInstallResult {
        let loaded = try loadSkill(from: sourceDirectory)
        let resolvedSourceDir = URL(fileURLWithPath: loaded.source, isDirectory: true)

        var sourceStat = stat()
        guard Darwin.fstatat(AT_FDCWD, resolvedSourceDir.path, &sourceStat, 0) == 0,
              (sourceStat.st_mode & S_IFMT) == S_IFDIR
        else {
            throw ControlSkillError.bundledSkillNotFound
        }
        let sourceIdentity = FileIdentity(sourceStat)

        guard !parentDirectories.isEmpty else {
            throw ControlSkillError.invalidTargetDirectory("At least one target skill directory is required.")
        }

        // Validate and deduplicate all parent directories before writing anything.
        var dedupedParents: [URL] = []
        var seenCanonicalPaths: Set<String> = []

        for rawParent in parentDirectories {
            let canonicalParent = try validateAndCanonicalizeParentDirectory(
                rawParent,
                sourceDirectory: resolvedSourceDir,
                sourceIdentity: sourceIdentity
            )
            if seenCanonicalPaths.insert(canonicalParent.path).inserted {
                dedupedParents.append(canonicalParent)
            }
        }

        let plannedPaths = dedupedParents.map {
            $0.appendingPathComponent(skillName, isDirectory: false).path
        }

        if dryRun {
            return ControlSkillInstallResult(
                ok: true,
                skill: skillName,
                version: loaded.version,
                source: resolvedSourceDir.path,
                dryRun: true,
                installedPaths: plannedPaths
            )
        }

        var installedPaths: [String] = []
        installedPaths.reserveCapacity(dedupedParents.count)

        for parentDir in dedupedParents {
            do {
                try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            } catch {
                throw ControlSkillError.ioFailed(
                    "Failed to create target directory \(parentDir.path): \(error.localizedDescription)"
                )
            }

            let stageRoot = parentDir.appendingPathComponent(
                ".tunnelbar-skill-stage-\(UUID().uuidString)",
                isDirectory: true
            )
            guard Darwin.mkdir(stageRoot.path, 0o700) == 0 else {
                let err = errno
                throw ControlSkillError.ioFailed(
                    "Failed to create staging directory in \(parentDir.path): \(String(cString: strerror(err)))."
                )
            }
            defer { try? fileManager.removeItem(at: stageRoot) }

            let stagedPkg = stageRoot.appendingPathComponent(skillName, isDirectory: true)
            do {
                try fileManager.createDirectory(at: stagedPkg, withIntermediateDirectories: true)
            } catch {
                throw ControlSkillError.ioFailed(
                    "Failed to create staged skill directory: \(error.localizedDescription)"
                )
            }

            try stageRegularFiles(
                from: resolvedSourceDir,
                into: stagedPkg,
                depth: 0,
                fileManager: fileManager
            )

            let stagedSkillFile = stagedPkg.appendingPathComponent("SKILL.md", isDirectory: false)
            guard isReadableRegularNonSymlinkFile(at: stagedSkillFile) else {
                throw ControlSkillError.ioFailed("Staged skill copy is missing a regular SKILL.md.")
            }

            let destSkill = parentDir.appendingPathComponent(skillName, isDirectory: true)
            let backupPath = stageRoot.appendingPathComponent("backup-\(skillName)", isDirectory: true)

            var existingStat = stat()
            let hadExisting = Darwin.lstat(destSkill.path, &existingStat) == 0
            if hadExisting {
                guard Darwin.rename(destSkill.path, backupPath.path) == 0 else {
                    let err = errno
                    throw ControlSkillError.ioFailed(
                        "Failed to move existing skill at \(destSkill.path) aside: \(String(cString: strerror(err)))."
                    )
                }
            }

            let swapErr = renameStagedIntoDestination(stagedPkg, destSkill)
            if swapErr != 0 {
                if hadExisting {
                    _ = Darwin.rename(backupPath.path, destSkill.path)
                }
                throw ControlSkillError.ioFailed(
                    "Failed to install skill into \(destSkill.path): \(String(cString: strerror(swapErr)))."
                )
            }

            try? fileManager.removeItem(at: stageRoot)
            installedPaths.append(destSkill.path)
        }

        return ControlSkillInstallResult(
            ok: true,
            skill: skillName,
            version: loaded.version,
            source: resolvedSourceDir.path,
            dryRun: false,
            installedPaths: installedPaths
        )
    }

    // MARK: - Private Helpers

    private static func isFrontmatterDelimiter(_ line: Substring, allowDots: Bool) -> Bool {
        if line.hasPrefix(" ") || line.hasPrefix("\t") {
            return false
        }
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        return trimmed == "---" || (allowDots && trimmed == "...")
    }

    private static func isReadableRegularNonSymlinkFile(at url: URL) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return Darwin.access(url.path, R_OK) == 0
    }

    private static func validatedSkillDirectory(_ candidate: URL, fileManager: FileManager) -> URL? {
        let resolvedDir = candidate.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedDir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let skillFile = resolvedDir.appendingPathComponent("SKILL.md", isDirectory: false)
        guard isReadableRegularNonSymlinkFile(at: skillFile) else {
            return nil
        }
        return resolvedDir
    }

    private static func searchAncestorCheckout(
        startingAt directory: URL,
        maxParentHops: Int,
        fileManager: FileManager
    ) -> URL? {
        var cursor = directory
        for _ in 0...maxParentHops {
            let candidate = cursor.appendingPathComponent("skills/\(skillName)", isDirectory: true)
            if let valid = validatedSkillDirectory(candidate, fileManager: fileManager) {
                return valid
            }
            let parent = cursor.deletingLastPathComponent()
            if parent == cursor { break }
            cursor = parent
        }
        return nil
    }

    private static func resolveExistingSkillDirectory(_ skillDirectory: URL) throws -> URL {
        guard let resolvedPath = realPath(of: skillDirectory.path) else {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                throw ControlSkillError.bundledSkillNotFound
            }
            throw ControlSkillError.ioFailed(
                "Failed to resolve skill directory \(skillDirectory.path): \(String(cString: strerror(err)))."
            )
        }
        var st = stat()
        guard Darwin.fstatat(AT_FDCWD, resolvedPath, &st, 0) == 0 else {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                throw ControlSkillError.bundledSkillNotFound
            }
            throw ControlSkillError.ioFailed(
                "Failed to inspect skill directory \(resolvedPath): \(String(cString: strerror(err)))."
            )
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw ControlSkillError.bundledSkillNotFound
        }
        return URL(fileURLWithPath: resolvedPath, isDirectory: true).resolvingSymlinksInPath().standardized
    }

    private static func realPath(of path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else {
            return nil
        }
        defer { Darwin.free(resolved) }
        return String(cString: resolved)
    }

    private static func validateAndCanonicalizeParentDirectory(
        _ rawParent: URL,
        sourceDirectory: URL,
        sourceIdentity: FileIdentity
    ) throws -> URL {
        let rawPath = rawParent.path
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ControlSkillError.invalidTargetDirectory("Target skill directory cannot be empty.")
        }

        var st = stat()
        if Darwin.fstatat(AT_FDCWD, rawPath, &st, 0) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw ControlSkillError.invalidTargetDirectory(
                    "Target skill directory exists and is not a directory: \(rawPath)"
                )
            }
        } else {
            let statErr = errno
            if statErr == ENOTDIR {
                throw ControlSkillError.invalidTargetDirectory(
                    "Target skill directory has a non-directory ancestor: \(rawPath)"
                )
            }
            var lst = stat()
            if Darwin.lstat(rawPath, &lst) == 0 {
                throw ControlSkillError.invalidTargetDirectory(
                    "Target skill directory exists and is not a valid directory: \(rawPath)"
                )
            }
        }

        let canonicalParent = try canonicalizeDirectoryPath(rawParent)

        // Ensure canonicalParent itself is not equal to or inside sourceDirectory via (st_dev, st_ino).
        var cursor = canonicalParent
        for _ in 0..<128 {
            var curStat = stat()
            if Darwin.fstatat(AT_FDCWD, cursor.path, &curStat, 0) == 0, FileIdentity(curStat) == sourceIdentity {
                throw ControlSkillError.selfOverwriteForbidden(
                    "Refusing to write inside source skill directory: \(sourceDirectory.path)"
                )
            }
            let parent = cursor.deletingLastPathComponent()
            if parent == cursor { break }
            cursor = parent
        }

        // Ensure <parent>/tunnelbar does not resolve to sourceDirectory (or contain sourceDirectory).
        let destSkill = canonicalParent.appendingPathComponent(skillName, isDirectory: true)
        if destSkill.standardizedFileURL.path == sourceDirectory.standardizedFileURL.path {
            throw ControlSkillError.selfOverwriteForbidden(
                "Refusing to overwrite source skill directory: \(sourceDirectory.path)"
            )
        }
        var destStat = stat()
        if Darwin.fstatat(AT_FDCWD, destSkill.path, &destStat, 0) == 0 {
            let destIdentity = FileIdentity(destStat)
            if destIdentity == sourceIdentity {
                throw ControlSkillError.selfOverwriteForbidden(
                    "Refusing to overwrite source skill directory: \(sourceDirectory.path)"
                )
            }
            var srcCursor = sourceDirectory
            for _ in 0..<128 {
                var srcAncStat = stat()
                if Darwin.fstatat(AT_FDCWD, srcCursor.path, &srcAncStat, 0) == 0, FileIdentity(srcAncStat) == destIdentity {
                    throw ControlSkillError.selfOverwriteForbidden(
                        "Refusing to replace ancestor of source skill directory: \(sourceDirectory.path)"
                    )
                }
                let parent = srcCursor.deletingLastPathComponent()
                if parent == srcCursor { break }
                srcCursor = parent
            }
        }

        return canonicalParent
    }

    private static func canonicalizeDirectoryPath(_ url: URL) throws -> URL {
        let path = url.path
        if let resolved = realPath(of: path) {
            return URL(fileURLWithPath: resolved, isDirectory: true).resolvingSymlinksInPath().standardized
        }

        var cursor = URL(fileURLWithPath: path, isDirectory: true)
        var tail: [String] = []

        while true {
            if let resolved = realPath(of: cursor.path) {
                var result = URL(fileURLWithPath: resolved, isDirectory: true).resolvingSymlinksInPath()
                for component in tail.reversed() {
                    result.appendPathComponent(component, isDirectory: true)
                }
                return result.standardized
            }

            var lst = stat()
            if Darwin.lstat(cursor.path, &lst) == 0 {
                let kind = lst.st_mode & S_IFMT
                if kind == S_IFLNK {
                    throw ControlSkillError.invalidTargetDirectory(
                        "Target skill directory traverses a broken symlink: \(path)"
                    )
                }
                if kind != S_IFDIR {
                    throw ControlSkillError.invalidTargetDirectory(
                        "Target skill directory has a non-directory ancestor: \(path)"
                    )
                }
            }

            let component = cursor.lastPathComponent
            let parent = cursor.deletingLastPathComponent()
            if parent == cursor || component.isEmpty {
                return url.standardized
            }
            tail.append(component)
            cursor = parent
        }
    }

    private static func readRegularNonSymlinkFileData(at url: URL) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                throw ControlSkillError.bundledSkillNotFound
            }
            if err == ELOOP {
                throw ControlSkillError.ioFailed("Refusing to read symlinked skill file: \(url.path)")
            }
            throw ControlSkillError.ioFailed(
                "Failed to open \(url.path): \(String(cString: strerror(err)))."
            )
        }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let err = errno
            throw ControlSkillError.ioFailed(
                "Failed to inspect \(url.path): \(String(cString: strerror(err)))."
            )
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw ControlSkillError.ioFailed("Skill file is not a regular file: \(url.path)")
        }

        var data = Data()
        if st.st_size > 0 && st.st_size <= 16 * 1024 * 1024 {
            data.reserveCapacity(Int(st.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if bytesRead > 0 {
                data.append(contentsOf: buffer.prefix(bytesRead))
            } else if bytesRead == 0 {
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                throw ControlSkillError.ioFailed(
                    "Failed to read \(url.path): \(String(cString: strerror(err)))."
                )
            }
        }
        return data
    }

    private static func stageRegularFiles(
        from sourceDir: URL,
        into destDir: URL,
        depth: Int,
        fileManager: FileManager
    ) throws {
        guard depth <= maxStagingDepth else {
            throw ControlSkillError.ioFailed("Skill directory nesting exceeds limit of \(maxStagingDepth) levels.")
        }

        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: sourceDir.path).sorted()
        } catch {
            throw ControlSkillError.ioFailed(
                "Failed to list skill directory \(sourceDir.path): \(error.localizedDescription)"
            )
        }

        for name in entries {
            if name == ".DS_Store" || name == "__pycache__" || name.hasSuffix(".pyc") {
                continue
            }

            let srcURL = sourceDir.appendingPathComponent(name)
            var st = stat()
            guard Darwin.lstat(srcURL.path, &st) == 0 else {
                let err = errno
                throw ControlSkillError.ioFailed(
                    "Failed to inspect \(srcURL.path): \(String(cString: strerror(err)))."
                )
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                continue
            } else if fileType == S_IFDIR {
                let childDest = destDir.appendingPathComponent(name, isDirectory: true)
                try stageRegularFiles(from: srcURL, into: childDest, depth: depth + 1, fileManager: fileManager)
            } else if fileType == S_IFREG {
                do {
                    try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
                } catch {
                    throw ControlSkillError.ioFailed(
                        "Failed to create staged subdirectory \(destDir.path): \(error.localizedDescription)"
                    )
                }
                let dstURL = destDir.appendingPathComponent(name, isDirectory: false)
                try copyRegularFile(from: srcURL, to: dstURL)
            }
        }
    }

    private static func copyRegularFile(from srcURL: URL, to dstURL: URL) throws {
        let srcFD = Darwin.open(srcURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else {
            let err = errno
            throw ControlSkillError.ioFailed(
                "Failed to open source file \(srcURL.path): \(String(cString: strerror(err)))."
            )
        }
        defer { _ = Darwin.close(srcFD) }

        var st = stat()
        guard Darwin.fstat(srcFD, &st) == 0 else {
            let err = errno
            throw ControlSkillError.ioFailed(
                "Failed to inspect source file \(srcURL.path): \(String(cString: strerror(err)))."
            )
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return
        }

        let mode: mode_t = (st.st_mode & 0o777) | 0o600
        let dstFD = Darwin.open(dstURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard dstFD >= 0 else {
            let err = errno
            throw ControlSkillError.ioFailed(
                "Failed to create staged file \(dstURL.path): \(String(cString: strerror(err)))."
            )
        }
        defer { _ = Darwin.close(dstFD) }

        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(srcFD, raw.baseAddress, raw.count)
            }
            if bytesRead == 0 {
                break
            }
            if bytesRead < 0 {
                let err = errno
                if err == EINTR { continue }
                throw ControlSkillError.ioFailed(
                    "Failed to read \(srcURL.path): \(String(cString: strerror(err)))."
                )
            }

            var written = 0
            while written < bytesRead {
                let n = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.write(dstFD, base.advanced(by: written), bytesRead - written)
                }
                if n > 0 {
                    written += n
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    throw ControlSkillError.ioFailed(
                        "Failed to write \(dstURL.path): \(String(cString: strerror(err)))."
                    )
                }
            }
        }
    }
}
