import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum SafeDestinationFileOpenerError: LocalizedError, Equatable {
    case outsideDestinationRoot(String)
    case symlinkNotAllowed(String)
    case datalessFileNotAllowed(String)
    case destinationNowExists
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .outsideDestinationRoot(let message):
            return message
        case .symlinkNotAllowed(let message):
            return message
        case .datalessFileNotAllowed(let message):
            return message
        case .destinationNowExists:
            return "Destination entry already exists"
        case .ioFailed(let message):
            return message
        }
    }
}

struct DestinationFileIdentity: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
    let sizeBytes: Int64
    let mtimeSeconds: Int64
    let mtimeNanoseconds: Int64

    init(
        device: UInt64,
        inode: UInt64,
        sizeBytes: Int64,
        mtimeSeconds: Int64,
        mtimeNanoseconds: Int64
    ) {
        self.device = device
        self.inode = inode
        self.sizeBytes = sizeBytes
        self.mtimeSeconds = mtimeSeconds
        self.mtimeNanoseconds = mtimeNanoseconds
    }

    init(stat attributes: stat) {
        self.device = UInt64(bitPattern: Int64(attributes.st_dev))
        self.inode = UInt64(attributes.st_ino)
        self.sizeBytes = Int64(attributes.st_size)
        #if canImport(Darwin)
        self.mtimeSeconds = Int64(attributes.st_mtimespec.tv_sec)
        self.mtimeNanoseconds = Int64(attributes.st_mtimespec.tv_nsec)
        #else
        self.mtimeSeconds = Int64(attributes.st_mtim.tv_sec)
        self.mtimeNanoseconds = Int64(attributes.st_mtim.tv_nsec)
        #endif
    }
}

enum ExistingEntryInspection: Equatable, Sendable {
    case missing
    case nonRegular
    case regularFile(DestinationFileIdentity)
}

struct OpenedDestinationFile {
    let fileDescriptor: Int32
    let identity: DestinationFileIdentity
}

enum ExistingFileOpenResult {
    case missing
    case nonRegular
    case regularFile(OpenedDestinationFile)
}

enum SafeDirectoryEntryKind: Equatable, Sendable {
    case missing
    case symlink
    case directory
    case other
}

enum ExclusiveRenameOutcome: Equatable, Sendable {
    case renamed
    case crossVolume
}

struct SafeDestinationFileOpener {
    struct Hooks {
        var isDataless: (stat) -> Bool
        var disableOSCache: (Int32) -> Int32

        static let system = Hooks(
            isDataless: { attributes in
                #if canImport(Darwin)
                return (attributes.st_flags & UInt32(SF_DATALESS)) != 0
                #else
                return false
                #endif
            },
            disableOSCache: { fd in
                POSIXCacheControl.disableOSCacheAllowingUnsupported(fd)
            }
        )
    }

    private let destinationRoot: URL
    private let fileManager: FileManager
    private let hooks: Hooks

    init(
        destinationRoot: URL,
        fileManager: FileManager = .default,
        hooks: Hooks = .system
    ) {
        self.destinationRoot = destinationRoot
        self.fileManager = fileManager
        self.hooks = hooks
    }

    // macOS Foundation's `standardizedFileURL` strips `/private` on existing paths
    // but keeps it on non-existent target paths, causing false outside-root errors
    // during commit (KI-16). Compare purely lexical components first, then fall back
    // to resolving only prefixes up to `destinationRoot` so symlinks inside the
    // library stay unresolved for `O_NOFOLLOW` checks (I-9).
    func relativePathComponents(for targetPath: String) throws -> (directoryComponents: [String], filename: String) {
        let lexicalRootURL = destinationRoot.standardized
        let lexicalTargetURL = URL(fileURLWithPath: targetPath, isDirectory: false).standardized
        let rootComponents = lexicalRootURL.pathComponents
        let targetComponents = lexicalTargetURL.pathComponents

        let relative: [String]
        if targetComponents.count > rootComponents.count,
           Array(targetComponents.prefix(rootComponents.count)) == rootComponents {
            relative = Array(targetComponents.dropFirst(rootComponents.count))
        } else if let canonicalRelative = canonicalRelativeComponents(
            targetComponents: targetComponents,
            canonicalRootComponents: canonicalPathComponents(for: lexicalRootURL)
        ) {
            relative = canonicalRelative
        } else {
            throw SafeDestinationFileOpenerError.outsideDestinationRoot(
                "Destination path \(targetPath) is outside library root \(lexicalRootURL.path)"
            )
        }

        guard let filename = relative.last,
              !filename.isEmpty,
              filename != ".",
              filename != ".." else {
            throw SafeDestinationFileOpenerError.outsideDestinationRoot(
                "Invalid destination filename in path \(targetPath)"
            )
        }

        let directoryComponents = Array(relative.dropLast())
        if directoryComponents.contains(".") || directoryComponents.contains("..") {
            throw SafeDestinationFileOpenerError.outsideDestinationRoot(
                "Invalid relative directory traversal in path \(targetPath)"
            )
        }

        return (directoryComponents, filename)
    }

    func openDestinationRootDirectory(createIfMissing: Bool) throws -> Int32? {
        let fd = open(destinationRoot.path, O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            return fd
        }

        if errno == ENOENT {
            if !createIfMissing {
                return nil
            }
            try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
            let retryFD = open(destinationRoot.path, O_RDONLY | O_DIRECTORY)
            if retryFD >= 0 {
                return retryFD
            }
        }

        throw SafeDestinationFileOpenerError.ioFailed(
            "Failed to open destination root directory: \(Self.lastErrnoMessage())"
        )
    }

    func openDirectoryComponentNoFollow(_ component: String, in parentFD: Int32) throws -> Int32? {
        let nextFD = openat(parentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if nextFD >= 0 {
            return nextFD
        }

        let openErr = errno
        if isSymbolicLink(component, in: parentFD) || openErr == ELOOP {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path contains symbolic link: \(component)"
            )
        }
        if openErr == ENOENT {
            return nil
        }

        throw SafeDestinationFileOpenerError.ioFailed(
            "Destination directory check failed for \(component): \(String(cString: strerror(openErr)))"
        )
    }

    func openExistingDirectory(atRelativeComponents directoryComponents: [String]) throws -> Int32? {
        guard var currentFD = try openDestinationRootDirectory(createIfMissing: false) else {
            return nil
        }

        for component in directoryComponents {
            let nextFD: Int32?
            do {
                nextFD = try openDirectoryComponentNoFollow(component, in: currentFD)
            } catch {
                close(currentFD)
                throw error
            }
            close(currentFD)
            guard let openedFD = nextFD else {
                return nil
            }
            currentFD = openedFD
        }

        return currentFD
    }

    func openExistingParentDirectory(for targetPath: String) throws -> (directoryFD: Int32, filename: String)? {
        let (directoryComponents, filename) = try relativePathComponents(for: targetPath)
        guard let directoryFD = try openExistingDirectory(atRelativeComponents: directoryComponents) else {
            return nil
        }
        return (directoryFD, filename)
    }

    func openOrCreateDirectory(atRelativeComponents directoryComponents: [String]) throws -> Int32 {
        guard var currentFD = try openDestinationRootDirectory(createIfMissing: true) else {
            throw SafeDestinationFileOpenerError.ioFailed("Failed to open destination root directory")
        }

        do {
            for component in directoryComponents {
                if let existingFD = try openDirectoryComponentNoFollow(component, in: currentFD) {
                    close(currentFD)
                    currentFD = existingFD
                    continue
                }

                if mkdirat(currentFD, component, 0o755) != 0 && errno != EEXIST {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to create final directory \(component): \(Self.lastErrnoMessage())"
                    )
                }

                guard let createdFD = try openDirectoryComponentNoFollow(component, in: currentFD) else {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to open created final directory \(component)"
                    )
                }
                close(currentFD)
                currentFD = createdFD
            }

            return currentFD
        } catch {
            close(currentFD)
            throw error
        }
    }

    func openOrCreateDestinationDirectory(for finalPath: String) throws -> (directoryFD: Int32, filename: String) {
        let (directoryComponents, filename) = try relativePathComponents(for: finalPath)
        let currentFD = try openOrCreateDirectory(atRelativeComponents: directoryComponents)
        do {
            try checkDestinationEntryAbsentOrFail(in: currentFD, filename: filename)
            return (currentFD, filename)
        } catch {
            close(currentFD)
            throw error
        }
    }

    func createNewFileExclusive(
        named filename: String,
        in directoryFD: Int32,
        append: Bool = false,
        mode: mode_t = 0o644
    ) throws -> Int32 {
        var flags: Int32 = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW
        if append {
            flags |= O_APPEND
        }

        let fd = openat(directoryFD, filename, flags, mode)
        if fd >= 0 {
            return fd
        }

        let openErr = errno
        if isSymbolicLink(filename, in: directoryFD) || openErr == ELOOP {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path is a symbolic link: \(filename)"
            )
        }
        if openErr == EEXIST {
            throw SafeDestinationFileOpenerError.destinationNowExists
        }

        throw SafeDestinationFileOpenerError.ioFailed(
            "Failed to create destination file \(filename): \(String(cString: strerror(openErr)))"
        )
    }

    func renameFileExclusive(
        from sourceFilename: String,
        in sourceDirFD: Int32,
        to destinationFilename: String,
        in destinationDirFD: Int32
    ) throws {
        switch try renameFileExclusiveAllowingCrossVolume(
            from: sourceFilename,
            in: sourceDirFD,
            to: destinationFilename,
            in: destinationDirFD
        ) {
        case .renamed:
            return
        case .crossVolume:
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to rename \(sourceFilename) to \(destinationFilename): \(POSIXFileIO.errnoMessage(EXDEV))"
            )
        }
    }

    func renameFileExclusiveAllowingCrossVolume(
        from sourceFilename: String,
        in sourceDirFD: Int32,
        to destinationFilename: String,
        in destinationDirFD: Int32
    ) throws -> ExclusiveRenameOutcome {
        #if canImport(Darwin)
        if renameatx_np(sourceDirFD, sourceFilename, destinationDirFD, destinationFilename, UInt32(RENAME_EXCL)) == 0 {
            return .renamed
        }
        let renameErr = errno
        if renameErr == EXDEV {
            return .crossVolume
        }
        if renameErr == EEXIST {
            if isSymbolicLink(destinationFilename, in: destinationDirFD) {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Destination path is a symbolic link: \(destinationFilename)"
                )
            }
            throw SafeDestinationFileOpenerError.destinationNowExists
        }
        if renameErr != ENOTSUP && renameErr != EINVAL {
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to rename \(sourceFilename) to \(destinationFilename): \(POSIXFileIO.errnoMessage(renameErr))"
            )
        }
        #endif

        try checkDestinationEntryAbsentOrFail(in: destinationDirFD, filename: destinationFilename)
        if renameat(sourceDirFD, sourceFilename, destinationDirFD, destinationFilename) == 0 {
            return .renamed
        }
        let fallbackErr = errno
        if fallbackErr == EXDEV {
            return .crossVolume
        }
        if fallbackErr == EEXIST {
            if isSymbolicLink(destinationFilename, in: destinationDirFD) {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Destination path is a symbolic link: \(destinationFilename)"
                )
            }
            throw SafeDestinationFileOpenerError.destinationNowExists
        }
        throw SafeDestinationFileOpenerError.ioFailed(
            "Failed to rename \(sourceFilename) to \(destinationFilename): \(POSIXFileIO.errnoMessage(fallbackErr))"
        )
    }

    func inspectDirectoryEntryKind(named name: String, in directoryFD: Int32) throws -> SafeDirectoryEntryKind {
        var attributes = stat()
        guard fstatat(directoryFD, name, &attributes, AT_SYMLINK_NOFOLLOW) == 0 else {
            let statErr = errno
            if statErr == ENOENT {
                return .missing
            }
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to inspect destination entry \(name): \(POSIXFileIO.errnoMessage(statErr))"
            )
        }

        let entryType = attributes.st_mode & S_IFMT
        if entryType == S_IFLNK {
            return .symlink
        }
        if entryType == S_IFDIR {
            return .directory
        }
        return .other
    }

    func listDirectoryEntryNames(in directoryFD: Int32) throws -> [String] {
        // Duplicate the descriptor so closedir never closes the caller's open directory FD.
        let duplicatedFD = dup(directoryFD)
        guard duplicatedFD >= 0 else {
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to duplicate directory descriptor: \(Self.lastErrnoMessage())"
            )
        }

        guard let dirStream = fdopendir(duplicatedFD) else {
            let openErr = errno
            close(duplicatedFD)
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to open directory stream: \(POSIXFileIO.errnoMessage(openErr))"
            )
        }
        defer { closedir(dirStream) }

        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dirStream) else {
                let readErr = errno
                if readErr != 0 {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to read directory entries: \(POSIXFileIO.errnoMessage(readErr))"
                    )
                }
                break
            }

            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { cString in
                    String(cString: cString)
                }
            }
            if name == "." || name == ".." {
                continue
            }
            names.append(name)
        }

        return names
    }

    func removeDirectoryNoFollow(
        named name: String,
        in parentFD: Int32,
        ignoreNotEmpty: Bool = false
    ) throws {
        if isSymbolicLink(name, in: parentFD) {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path contains symbolic link: \(name)"
            )
        }

        if unlinkat(parentFD, name, AT_REMOVEDIR) == 0 {
            return
        }

        let unlinkErr = errno
        if unlinkErr == ENOENT {
            return
        }
        if ignoreNotEmpty && (unlinkErr == ENOTEMPTY || unlinkErr == EEXIST) {
            return
        }
        throw SafeDestinationFileOpenerError.ioFailed(
            "Failed to remove directory \(name): \(POSIXFileIO.errnoMessage(unlinkErr))"
        )
    }

    func descriptorModificationTimeInterval(for fd: Int32) -> TimeInterval? {
        var attributes = stat()
        guard fstat(fd, &attributes) == 0 else {
            return nil
        }
        #if canImport(Darwin)
        return TimeInterval(attributes.st_mtimespec.tv_sec)
            + TimeInterval(attributes.st_mtimespec.tv_nsec) / 1_000_000_000
        #else
        return TimeInterval(attributes.st_mtim.tv_sec)
            + TimeInterval(attributes.st_mtim.tv_nsec) / 1_000_000_000
        #endif
    }

    func unlinkFileNoFollow(named filename: String, in directoryFD: Int32) throws {
        if unlinkat(directoryFD, filename, 0) == 0 {
            return
        }
        let unlinkErr = errno
        if unlinkErr == ENOENT {
            return
        }
        throw SafeDestinationFileOpenerError.ioFailed(
            "Failed to remove destination file \(filename): \(String(cString: strerror(unlinkErr)))"
        )
    }

    func validateExistingDestinationPath(_ path: String) throws {
        guard let parent = try openExistingParentDirectory(for: path) else {
            return
        }
        defer { close(parent.directoryFD) }

        if isSymbolicLink(parent.filename, in: parent.directoryFD) {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path is a symbolic link: \(parent.filename)"
            )
        }
    }

    func inspectEntry(named filename: String, in directoryFD: Int32) throws -> ExistingEntryInspection {
        var attributes = stat()
        guard fstatat(directoryFD, filename, &attributes, AT_SYMLINK_NOFOLLOW) == 0 else {
            let statErr = errno
            if statErr == ENOENT {
                return .missing
            }
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to inspect destination entry \(filename): \(String(cString: strerror(statErr)))"
            )
        }

        let fileType = attributes.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path is a symbolic link: \(filename)"
            )
        }
        guard fileType == S_IFREG else {
            return .nonRegular
        }
        // Reject cloud-evicted placeholders before openat/read so we never trigger silent downloads (ADR-012).
        if hooks.isDataless(attributes) {
            throw SafeDestinationFileOpenerError.datalessFileNotAllowed(
                "Destination file is cloud-evicted (SF_DATALESS): \(filename)"
            )
        }

        return .regularFile(DestinationFileIdentity(stat: attributes))
    }

    func inspectExistingEntry(atPath path: String) throws -> ExistingEntryInspection {
        guard let parent = try openExistingParentDirectory(for: path) else {
            return .missing
        }
        defer { close(parent.directoryFD) }

        return try inspectEntry(named: parent.filename, in: parent.directoryFD)
    }

    func openFileForRead(
        named filename: String,
        in directoryFD: Int32,
        disableOSCache: Bool
    ) throws -> ExistingFileOpenResult {
        // Inspect metadata before openat so symlinks, FIFOs, and SF_DATALESS files fail fast without opening.
        switch try inspectEntry(named: filename, in: directoryFD) {
        case .missing:
            return .missing
        case .nonRegular:
            return .nonRegular
        case .regularFile:
            break
        }

        let fileFD = openat(directoryFD, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fileFD >= 0 else {
            let openErr = errno
            if isSymbolicLink(filename, in: directoryFD) || openErr == ELOOP {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Destination path is a symbolic link: \(filename)"
                )
            }
            if openErr == ENOENT {
                return .missing
            }
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to open existing destination file: \(String(cString: strerror(openErr)))"
            )
        }

        var openedStat = stat()
        guard fstat(fileFD, &openedStat) == 0 else {
            let msg = Self.lastErrnoMessage()
            close(fileFD)
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to stat existing destination file: \(msg)"
            )
        }

        guard (openedStat.st_mode & S_IFMT) == S_IFREG else {
            close(fileFD)
            return .nonRegular
        }

        if hooks.isDataless(openedStat) {
            close(fileFD)
            throw SafeDestinationFileOpenerError.datalessFileNotAllowed(
                "Destination file is cloud-evicted (SF_DATALESS): \(filename)"
            )
        }

        Self.clearNonBlockingFlag(on: fileFD)

        if disableOSCache {
            if hooks.disableOSCache(fileFD) != 0 {
                let msg = Self.lastErrnoMessage()
                close(fileFD)
                throw SafeDestinationFileOpenerError.ioFailed(
                    "Failed to disable OS cache on existing destination file: \(msg)"
                )
            }
        }

        return .regularFile(OpenedDestinationFile(
            fileDescriptor: fileFD,
            identity: DestinationFileIdentity(stat: openedStat)
        ))
    }

    func openExistingFileForRead(
        atPath path: String,
        disableOSCache: Bool
    ) throws -> ExistingFileOpenResult {
        guard let parent = try openExistingParentDirectory(for: path) else {
            return .missing
        }
        defer { close(parent.directoryFD) }

        return try openFileForRead(
            named: parent.filename,
            in: parent.directoryFD,
            disableOSCache: disableOSCache
        )
    }

    func checkDestinationEntryAbsentOrFail(in directoryFD: Int32, filename: String) throws {
        var st = stat()
        if fstatat(directoryFD, filename, &st, AT_SYMLINK_NOFOLLOW) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Destination path is a symbolic link: \(filename)"
                )
            }
            throw SafeDestinationFileOpenerError.destinationNowExists
        }

        if errno != ENOENT {
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to inspect destination entry \(filename): \(Self.lastErrnoMessage())"
            )
        }
    }

    func isSymbolicLink(_ name: String, in directoryFD: Int32) -> Bool {
        var st = stat()
        guard fstatat(directoryFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func clearNonBlockingFlag(on fd: Int32) {
        POSIXFileIO.clearNonBlockingFlag(on: fd)
    }

    private func canonicalRelativeComponents(
        targetComponents: [String],
        canonicalRootComponents: [String]
    ) -> [String]? {
        if targetComponents.count > canonicalRootComponents.count,
           Array(targetComponents.prefix(canonicalRootComponents.count)) == canonicalRootComponents {
            return Array(targetComponents.dropFirst(canonicalRootComponents.count))
        }

        // Match shortest prefix first so we stop at `destinationRoot` and never
        // resolve symlinks inside the library root (I-9).
        guard targetComponents.count > 2 else {
            return nil
        }
        for prefixCount in 1..<targetComponents.count {
            var prefixURL = URL(fileURLWithPath: "/", isDirectory: true)
            for index in 1..<prefixCount {
                prefixURL.appendPathComponent(targetComponents[index], isDirectory: true)
            }
            if canonicalPathComponents(for: prefixURL) == canonicalRootComponents {
                return Array(targetComponents.dropFirst(prefixCount))
            }
        }

        return nil
    }

    private func canonicalPathComponents(for url: URL) -> [String] {
        var pendingComponents: [String] = []
        var probeURL = url.standardized

        while probeURL.path != "/" {
            if let resolvedPointer = realpath(probeURL.path, nil) {
                free(resolvedPointer)
                break
            }
            let component = probeURL.lastPathComponent
            if !component.isEmpty, component != "/" {
                pendingComponents.append(component)
            }
            probeURL = probeURL.deletingLastPathComponent()
        }

        let baseURL: URL
        if let resolvedPointer = realpath(probeURL.path, nil) {
            defer { free(resolvedPointer) }
            baseURL = URL(fileURLWithPath: String(cString: resolvedPointer), isDirectory: true).standardized
        } else {
            baseURL = probeURL
        }

        var combinedURL = baseURL
        for component in pendingComponents.reversed() {
            combinedURL.appendPathComponent(component, isDirectory: true)
        }
        return combinedURL.standardized.pathComponents
    }

    private static func lastErrnoMessage() -> String {
        POSIXFileIO.lastErrnoMessage()
    }
}
