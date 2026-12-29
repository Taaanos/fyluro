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

        switch try fileOpener.inspectDirectoryEntryKind(named: sessionName, in: stagingRootFD) {
        case .missing:
            return false
        case .symlink:
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Staging session path is a symbolic link: \(sessionName)"
            )
        case .other:
            throw SafeDestinationFileOpenerError.ioFailed(
                "Staging session path is not a directory: \(sessionName)"
            )
        case .directory:
            break
        }

        guard let sessionDirFD = try fileOpener.openDirectoryComponentNoFollow(
            sessionName,
            in: stagingRootFD
        ) else {
            return false
        }

        do {
            try removeDirectoryContentsNoFollow(directoryFD: sessionDirFD)
            close(sessionDirFD)
        } catch {
            close(sessionDirFD)
            throw error
        }

        try fileOpener.removeDirectoryNoFollow(named: sessionName, in: stagingRootFD)

        close(stagingRootFD)
        stagingRootFD = -1

        try fileOpener.removeDirectoryNoFollow(
            named: Self.stagingRootDirectoryName,
            in: rootFD,
            ignoreNotEmpty: true
        )
        return true
    }

    private func removeDirectoryContentsNoFollow(directoryFD: Int32) throws {
        let childNames = try fileOpener.listDirectoryEntryNames(in: directoryFD)

        for name in childNames {
            switch try fileOpener.inspectDirectoryEntryKind(named: name, in: directoryFD) {
            case .missing:
                continue
            case .symlink:
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Staging path contains symbolic link: \(name)"
                )
            case .directory:
                guard let childDirFD = try fileOpener.openDirectoryComponentNoFollow(
                    name,
                    in: directoryFD
                ) else {
                    continue
                }
                do {
                    try removeDirectoryContentsNoFollow(directoryFD: childDirFD)
                    close(childDirFD)
                } catch {
                    close(childDirFD)
                    throw error
                }
                try fileOpener.removeDirectoryNoFollow(named: name, in: directoryFD)
            case .other:
                try fileOpener.unlinkFileNoFollow(named: name, in: directoryFD)
            }
        }
    }
}
