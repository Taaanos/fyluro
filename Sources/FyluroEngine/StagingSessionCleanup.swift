import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct StagingSessionCleanup {
    private static let stagingRootDirectoryName = "_ingest_staging"

    private let fileOpener: SafeDestinationFileOpener

    init(
        destinationRoot: URL,
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system
    ) {
        self.fileOpener = SafeDestinationFileOpener(
            destinationRoot: destinationRoot,
            fileManager: fileManager,
            hooks: fileOpenerHooks
        )
    }

    @discardableResult
    func removeIfPresent(path: String) throws -> Bool {
        let (directoryComponents, sessionName) = try fileOpener.relativePathComponents(for: path)
        guard directoryComponents == [Self.stagingRootDirectoryName] else {
            throw SafeDestinationFileOpenerError.outsideDestinationRoot(
                "Staging cleanup path must be a direct child of _ingest_staging: \(path)"
            )
        }

        guard let rootFD = try fileOpener.openDestinationRootDirectory(createIfMissing: false) else {
            return false
        }
        defer { close(rootFD) }

        guard var stagingRootFD = try fileOpener.openDirectoryComponentNoFollow(
            Self.stagingRootDirectoryName,
            in: rootFD
        ) else {
            return false
        }
        defer {
            if stagingRootFD >= 0 {
                close(stagingRootFD)
            }
        }

        var sessionStat = stat()
        guard fstatat(stagingRootFD, sessionName, &sessionStat, AT_SYMLINK_NOFOLLOW) == 0 else {
            let statErr = errno
            if statErr == ENOENT {
                return false
            }
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to inspect staging session directory \(sessionName): \(String(cString: strerror(statErr)))"
            )
        }

        let sessionType = sessionStat.st_mode & S_IFMT
        if sessionType == S_IFLNK {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Staging session path is a symbolic link: \(sessionName)"
            )
        }
        guard sessionType == S_IFDIR else {
            throw SafeDestinationFileOpenerError.ioFailed(
                "Staging session path is not a directory: \(sessionName)"
            )
        }

        let sessionDirFD = openat(stagingRootFD, sessionName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard sessionDirFD >= 0 else {
            let openErr = errno
            if fileOpener.isSymbolicLink(sessionName, in: stagingRootFD) || openErr == ELOOP {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Staging session path is a symbolic link: \(sessionName)"
                )
            }
            if openErr == ENOENT {
                return false
            }
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to open staging session directory \(sessionName): \(String(cString: strerror(openErr)))"
            )
        }

        // `removeDirectoryContentsNoFollow` transfers ownership of `sessionDirFD` to `fdopendir`.
        try removeDirectoryContentsNoFollow(directoryFD: sessionDirFD)

        if unlinkat(stagingRootFD, sessionName, AT_REMOVEDIR) != 0 && errno != ENOENT {
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to remove staging session directory \(sessionName): \(String(cString: strerror(errno)))"
            )
        }

        close(stagingRootFD)
        stagingRootFD = -1

        try removeStagingRootIfEmpty(rootFD: rootFD)
        return true
    }

    private func removeDirectoryContentsNoFollow(directoryFD: Int32) throws {
        guard let dirStream = fdopendir(directoryFD) else {
            let openErr = errno
            close(directoryFD)
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to open staging directory stream: \(String(cString: strerror(openErr)))"
            )
        }
        defer { closedir(dirStream) }

        var childNames: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dirStream) else {
                let readErr = errno
                if readErr != 0 {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to read staging directory entries: \(String(cString: strerror(readErr)))"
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
            childNames.append(name)
        }

        for name in childNames {
            var childStat = stat()
            guard fstatat(directoryFD, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 else {
                let statErr = errno
                if statErr == ENOENT {
                    continue
                }
                throw SafeDestinationFileOpenerError.ioFailed(
                    "Failed to inspect staging entry \(name): \(String(cString: strerror(statErr)))"
                )
            }

            let childType = childStat.st_mode & S_IFMT
            if childType == S_IFLNK {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Staging path contains symbolic link: \(name)"
                )
            }

            if childType == S_IFDIR {
                let childDirFD = openat(directoryFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard childDirFD >= 0 else {
                    let openErr = errno
                    if fileOpener.isSymbolicLink(name, in: directoryFD) || openErr == ELOOP {
                        throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                            "Staging path contains symbolic link: \(name)"
                        )
                    }
                    if openErr == ENOENT {
                        continue
                    }
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to open staging subdirectory \(name): \(String(cString: strerror(openErr)))"
                    )
                }

                try removeDirectoryContentsNoFollow(directoryFD: childDirFD)

                if unlinkat(directoryFD, name, AT_REMOVEDIR) != 0 && errno != ENOENT {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to remove staging subdirectory \(name): \(String(cString: strerror(errno)))"
                    )
                }
            } else {
                if unlinkat(directoryFD, name, 0) != 0 && errno != ENOENT {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to remove staging file \(name): \(String(cString: strerror(errno)))"
                    )
                }
            }
        }
    }

    private func removeStagingRootIfEmpty(rootFD: Int32) throws {
        if fileOpener.isSymbolicLink(Self.stagingRootDirectoryName, in: rootFD) {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path contains symbolic link: \(Self.stagingRootDirectoryName)"
            )
        }

        if unlinkat(rootFD, Self.stagingRootDirectoryName, AT_REMOVEDIR) == 0 {
            return
        }

        let unlinkErr = errno
        if unlinkErr == ENOTEMPTY || unlinkErr == EEXIST || unlinkErr == ENOENT {
            return
        }
        throw SafeDestinationFileOpenerError.ioFailed(
            "Failed to remove empty staging root directory: \(String(cString: strerror(unlinkErr)))"
        )
    }
}
