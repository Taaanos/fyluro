import Foundation
import FyluroCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct StagingCommitEngine {
    struct Configuration {
        let chunkSize: Int
        let maxCollisionSuffix: Int
        let directoryCacheCapacity: Int
        let resolveStandaloneMediaTypeDirectory: Bool
        let hardwareVerification: Bool

        init(
            chunkSize: Int = 1_048_576,
            maxCollisionSuffix: Int = 100_000,
            directoryCacheCapacity: Int = 24,
            resolveStandaloneMediaTypeDirectory: Bool = true,
            hardwareVerification: Bool = true
        ) {
            self.chunkSize = chunkSize
            self.maxCollisionSuffix = maxCollisionSuffix
            self.directoryCacheCapacity = directoryCacheCapacity
            self.resolveStandaloneMediaTypeDirectory = resolveStandaloneMediaTypeDirectory
            self.hardwareVerification = hardwareVerification
        }
    }

    struct FileJob {
        let relativePath: String
        let sourcePath: String
        let stagingPath: String
        let plannedFinalPath: String
        let plannedCollisionSuffix: Int?
        let bytesCopied: Int64
        let sourceHashSHA256: String
        let sourceModificationDate: Date
        let sourceCreationDate: Date?
        let skipDuplicateCheck: Bool

        init(
            relativePath: String,
            sourcePath: String,
            stagingPath: String,
            plannedFinalPath: String,
            plannedCollisionSuffix: Int? = nil,
            bytesCopied: Int64,
            sourceHashSHA256: String,
            sourceModificationDate: Date = Date(timeIntervalSince1970: 0),
            sourceCreationDate: Date? = nil,
            skipDuplicateCheck: Bool = false
        ) {
            self.relativePath = relativePath
            self.sourcePath = sourcePath
            self.stagingPath = stagingPath
            self.plannedFinalPath = plannedFinalPath
            self.plannedCollisionSuffix = plannedCollisionSuffix
            self.bytesCopied = bytesCopied
            self.sourceHashSHA256 = sourceHashSHA256
            self.sourceModificationDate = sourceModificationDate
            self.sourceCreationDate = sourceCreationDate
            self.skipDuplicateCheck = skipDuplicateCheck
        }
    }

    enum Disposition: String {
        case committed = "committed"
        case duplicateNotCopied = "duplicate_not_copied"
    }

    enum MoveStrategy: String {
        case rename = "rename"
        case copyThenRemove = "copy_then_remove"
        case none = "none"
    }

    struct FileResult {
        let relativePath: String
        let sourcePath: String
        let stagingPath: String
        let plannedFinalPath: String
        let finalPath: String
        let bytesCopied: Int64
        let sourceHashSHA256: String
        let disposition: Disposition
        let collisionResolved: Bool
        let collisionSuffix: Int?
        let moveStrategy: MoveStrategy
    }

    struct FileFailure {
        let relativePath: String
        let sourcePath: String
        let stagingPath: String
        let plannedFinalPath: String
        let attemptedFinalPath: String?
        let phase: IngestPhase
        let message: String
    }

    enum EngineError: Error {
        case invalidConfiguration(String)
        case runFailed(partialResults: [FileResult], remaining: [FileJob], failure: FileFailure)
    }

    struct CrossVolumeCopyHooks {
        var disableWriteCache: (Int32) -> Int32
        var readBytes: (Int32, UnsafeMutableRawPointer, Int) -> Int
        var writeBytes: (Int32, UnsafeRawPointer, Int) -> Int
        var syncFile: (Int32, Bool) -> Int32
        var closeFile: (Int32) -> Int32

        static let system = CrossVolumeCopyHooks(
            disableWriteCache: { fd in
                POSIXCacheControl.disableOSCacheAllowingUnsupported(fd)
            },
            readBytes: { fd, buffer, count in
                POSIXFileIO.systemRead(fd, buffer, count)
            },
            writeBytes: { fd, buffer, count in
                POSIXFileIO.systemWrite(fd, buffer, count)
            },
            syncFile: { fd, hardwareVerification in
                POSIXFileSync.syncAllowingFullSyncFallback(fd, fullSync: hardwareVerification)
            },
            closeFile: { fd in
                close(fd)
            }
        )
    }

    private let destinationRoot: URL
    private let configuration: Configuration
    private let fileManager: FileManager
    private let mediaTypeDirectoryResolver: MediaTypeDirectoryResolver
    private let fileOpener: SafeDestinationFileOpener
    private let crossVolumeCopyHooks: CrossVolumeCopyHooks
    private let simulateCrossVolumeRename: Bool
    private let onBeforeMove: ((FileJob, String) throws -> Void)?
    private let onCommitted: ((FileResult) -> Void)?

    init(
        destinationRoot: URL,
        configuration: Configuration = Configuration(),
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system,
        crossVolumeCopyHooks: CrossVolumeCopyHooks = .system,
        simulateCrossVolumeRename: Bool = false,
        onBeforeMove: ((FileJob, String) throws -> Void)? = nil,
        onCommitted: ((FileResult) -> Void)? = nil
    ) {
        self.destinationRoot = destinationRoot
        self.configuration = configuration
        self.fileManager = fileManager
        self.mediaTypeDirectoryResolver = MediaTypeDirectoryResolver(fileManager: fileManager)
        self.fileOpener = SafeDestinationFileOpener(
            destinationRoot: destinationRoot,
            fileManager: fileManager,
            hooks: fileOpenerHooks
        )
        self.crossVolumeCopyHooks = crossVolumeCopyHooks
        self.simulateCrossVolumeRename = simulateCrossVolumeRename
        self.onBeforeMove = onBeforeMove
        self.onCommitted = onCommitted
    }

    func commit(files: [FileJob]) throws -> [FileResult] {
        guard configuration.chunkSize > 0 else {
            throw EngineError.invalidConfiguration("chunkSize must be greater than 0")
        }
        guard configuration.maxCollisionSuffix > 0 else {
            throw EngineError.invalidConfiguration("maxCollisionSuffix must be greater than 0")
        }
        guard configuration.directoryCacheCapacity > 0 else {
            throw EngineError.invalidConfiguration("directoryCacheCapacity must be greater than 0")
        }
        guard !files.isEmpty else {
            return []
        }

        // Keep staging and destination directory caches separate so staging lookups
        // can never evict an active destination directory descriptor.
        let destinationDirCache = DirectoryFDLRUCache(capacity: configuration.directoryCacheCapacity)
        let stagingDirCache = DirectoryFDLRUCache(capacity: min(configuration.directoryCacheCapacity, 8))
        defer {
            destinationDirCache.closeAll()
            stagingDirCache.closeAll()
        }

        var results: [FileResult] = []
        results.reserveCapacity(files.count)
        // The resolved media-type directory for a given planned parent is
        // invariant across one commit run: resolution only rewrites the
        // <Photos|Videos> component, and the loop then creates exactly the name
        // it resolved, so a later listing would report that same name back.
        // Memoize it to avoid re-listing the destination directory per file.
        var resolvedParentDirectoryCache: [String: String] = [:]

        for (index, file) in files.enumerated() {
            do {
                let result = try commitSingle(
                    file,
                    resolvedParentDirectoryCache: &resolvedParentDirectoryCache,
                    destinationDirCache: destinationDirCache,
                    stagingDirCache: stagingDirCache
                )
                results.append(result)
                onCommitted?(result)
            } catch let singleError as SingleFileError {
                let remaining = Array(files.dropFirst(index + 1))
                throw EngineError.runFailed(
                    partialResults: results,
                    remaining: remaining,
                    failure: singleError.failure
                )
            }
        }

        return results
    }

    private enum CommitResolution {
        case commit(finalPath: String, directoryComponents: [String], filename: String, collisionSuffix: Int?)
        case duplicate(finalPath: String, collisionSuffix: Int?)
    }

    private func commitSingle(
        _ job: FileJob,
        resolvedParentDirectoryCache: inout [String: String],
        destinationDirCache: DirectoryFDLRUCache,
        stagingDirCache: DirectoryFDLRUCache
    ) throws -> FileResult {
        func makeFailure(message: String, attemptedFinalPath: String? = nil) -> FileFailure {
            FileFailure(
                relativePath: job.relativePath,
                sourcePath: job.sourcePath,
                stagingPath: job.stagingPath,
                plannedFinalPath: job.plannedFinalPath,
                attemptedFinalPath: attemptedFinalPath,
                phase: .commit,
                message: message
            )
        }

        let stagingDirectoryComponents: [String]
        let stagingFilename: String
        do {
            (stagingDirectoryComponents, stagingFilename) = try fileOpener.relativePathComponents(for: job.stagingPath)
            guard let stagingDirFD = try stagingDirCache.openDirectory(at: stagingDirectoryComponents, using: fileOpener) else {
                throw SingleFileError(failure: makeFailure(message: "Staging file does not exist"))
            }
            switch try fileOpener.inspectEntry(named: stagingFilename, in: stagingDirFD) {
            case .missing:
                throw SingleFileError(failure: makeFailure(message: "Staging file does not exist"))
            case .nonRegular:
                throw SingleFileError(failure: makeFailure(message: "Staging path is not a regular file"))
            case .regularFile:
                break
            }
        } catch let singleError as SingleFileError {
            throw singleError
        } catch {
            throw SingleFileError(failure: makeFailure(message: error.localizedDescription))
        }

        var collisionAttempts = 0
        while true {
            let resolution: CommitResolution
            do {
                resolution = try resolveCommitPath(
                    for: job,
                    resolvedParentDirectoryCache: &resolvedParentDirectoryCache,
                    destinationDirCache: destinationDirCache
                )
            } catch {
                throw SingleFileError(failure: makeFailure(
                    message: "Failed to resolve final path: \(error.localizedDescription)"
                ))
            }

            switch resolution {
            case .duplicate(let finalPath, let collisionSuffix):
                return FileResult(
                    relativePath: job.relativePath,
                    sourcePath: job.sourcePath,
                    stagingPath: job.stagingPath,
                    plannedFinalPath: job.plannedFinalPath,
                    finalPath: finalPath,
                    bytesCopied: job.bytesCopied,
                    sourceHashSHA256: job.sourceHashSHA256,
                    disposition: .duplicateNotCopied,
                    collisionResolved: false,
                    collisionSuffix: collisionSuffix,
                    moveStrategy: .none
                )
            case .commit(let finalPath, let directoryComponents, let filename, let collisionSuffix):
                do {
                    let destDirFD = try destinationDirCache.openOrCreateDirectory(
                        at: directoryComponents,
                        using: fileOpener
                    )
                    try fileOpener.checkDestinationEntryAbsentOrFail(in: destDirFD, filename: filename)

                    try onBeforeMove?(job, finalPath)
                    let moveStrategy = try moveStagingToFinal(
                        job: job,
                        stagingDirectoryComponents: stagingDirectoryComponents,
                        stagingFilename: stagingFilename,
                        destinationDirFD: destDirFD,
                        destinationFilename: filename,
                        stagingDirCache: stagingDirCache
                    )
                    try applySourceDates(
                        finalPath: finalPath,
                        sourceModificationDate: job.sourceModificationDate,
                        sourceCreationDate: job.sourceCreationDate
                    )
                    return FileResult(
                        relativePath: job.relativePath,
                        sourcePath: job.sourcePath,
                        stagingPath: job.stagingPath,
                        plannedFinalPath: job.plannedFinalPath,
                        finalPath: finalPath,
                        bytesCopied: job.bytesCopied,
                        sourceHashSHA256: job.sourceHashSHA256,
                        disposition: .committed,
                        collisionResolved: collisionSuffix != nil,
                        collisionSuffix: collisionSuffix,
                        moveStrategy: moveStrategy
                    )
                } catch SafeDestinationFileOpenerError.destinationNowExists {
                    collisionAttempts += 1
                    if collisionAttempts > configuration.maxCollisionSuffix {
                        throw SingleFileError(failure: makeFailure(
                            message: "Unable to resolve deterministic collision suffix within limit",
                            attemptedFinalPath: finalPath
                        ))
                    }
                    continue
                } catch {
                    throw SingleFileError(failure: makeFailure(
                        message: error.localizedDescription,
                        attemptedFinalPath: finalPath
                    ))
                }
            }
        }
    }

    private func applySourceDates(
        finalPath: String,
        sourceModificationDate: Date,
        sourceCreationDate: Date?
    ) throws {
        do {
            try fileManager.setAttributes([.modificationDate: sourceModificationDate], ofItemAtPath: finalPath)
        } catch {
            throw CommitEngineError.moveFailed("Failed to preserve source modification date: \(error.localizedDescription)")
        }

        let creationDateToApply = sourceCreationDate ?? sourceModificationDate
        // Not all destination filesystems allow setting creation date; keep ingest successful when unsupported.
        try? fileManager.setAttributes([.creationDate: creationDateToApply], ofItemAtPath: finalPath)
    }

    private func resolveCommitPath(
        for job: FileJob,
        resolvedParentDirectoryCache: inout [String: String],
        destinationDirCache: DirectoryFDLRUCache
    ) throws -> CommitResolution {
        let (plannedDirectoryComponents, plannedFilename) = try fileOpener.relativePathComponents(for: job.plannedFinalPath)
        if let plannedDirFD = try destinationDirCache.openDirectory(at: plannedDirectoryComponents, using: fileOpener),
           fileOpener.isSymbolicLink(plannedFilename, in: plannedDirFD) {
            throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                "Destination path is a symbolic link: \(plannedFilename)"
            )
        }

        let untruncatedBasePath = resolveUntruncatedBasePath(
            for: job,
            resolvedParentDirectoryCache: &resolvedParentDirectoryCache
        )

        let untruncatedComponents: (directoryComponents: [String], filename: String)?
        if job.plannedCollisionSuffix != nil {
            let parsed = try fileOpener.relativePathComponents(for: untruncatedBasePath)
            untruncatedComponents = parsed
            if let untruncatedDirFD = try destinationDirCache.openDirectory(at: parsed.directoryComponents, using: fileOpener) {
                switch try fileOpener.inspectEntry(named: parsed.filename, in: untruncatedDirFD) {
                case .missing, .nonRegular:
                    break
                case .regularFile(let identity):
                    if !job.skipDuplicateCheck,
                       identity.sizeBytes == job.bytesCopied,
                       try isDuplicate(
                           named: parsed.filename,
                           in: untruncatedDirFD,
                           expectedBytes: job.bytesCopied,
                           sourceHash: job.sourceHashSHA256
                       ) {
                        return .duplicate(finalPath: untruncatedBasePath, collisionSuffix: nil)
                    }
                }
            }
        } else {
            untruncatedComponents = nil
        }

        let basePath = resolveMediaTypeBasePath(
            for: job.plannedFinalPath,
            cache: &resolvedParentDirectoryCache
        )
        let (baseDirectoryComponents, baseFilename) = try fileOpener.relativePathComponents(for: basePath)
        guard let baseDirFD = try destinationDirCache.openDirectory(at: baseDirectoryComponents, using: fileOpener) else {
            return .commit(
                finalPath: basePath,
                directoryComponents: baseDirectoryComponents,
                filename: baseFilename,
                collisionSuffix: job.plannedCollisionSuffix
            )
        }

        switch try fileOpener.inspectEntry(named: baseFilename, in: baseDirFD) {
        case .missing:
            return .commit(
                finalPath: basePath,
                directoryComponents: baseDirectoryComponents,
                filename: baseFilename,
                collisionSuffix: job.plannedCollisionSuffix
            )
        case .nonRegular:
            break
        case .regularFile(let identity):
            if !job.skipDuplicateCheck,
               identity.sizeBytes == job.bytesCopied,
               try isDuplicate(
                   named: baseFilename,
                   in: baseDirFD,
                   expectedBytes: job.bytesCopied,
                   sourceHash: job.sourceHashSHA256
               ) {
                return .duplicate(finalPath: basePath, collisionSuffix: job.plannedCollisionSuffix)
            }
        }

        let suffixBasePath: String
        let suffixDirectoryComponents: [String]
        let suffixBaseFilename: String
        let suffixDirFD: Int32?
        if let untruncatedComponents {
            suffixBasePath = untruncatedBasePath
            suffixDirectoryComponents = untruncatedComponents.directoryComponents
            suffixBaseFilename = untruncatedComponents.filename
            if suffixDirectoryComponents == baseDirectoryComponents {
                suffixDirFD = baseDirFD
            } else {
                suffixDirFD = try destinationDirCache.openDirectory(at: suffixDirectoryComponents, using: fileOpener)
            }
        } else {
            suffixBasePath = basePath
            suffixDirectoryComponents = baseDirectoryComponents
            suffixBaseFilename = baseFilename
            suffixDirFD = baseDirFD
        }

        var suffix = (job.plannedCollisionSuffix ?? 0) + 1
        guard let resolvedSuffixDirFD = suffixDirFD else {
            let candidateFilename = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(
                to: suffixBaseFilename,
                suffix: suffix
            )
            let candidate = LibraryPathNormalizer.standardizedPath(
                pathByAppendingCollisionSuffix(basePath: suffixBasePath, suffix: suffix)
            )
            return .commit(
                finalPath: candidate,
                directoryComponents: suffixDirectoryComponents,
                filename: candidateFilename,
                collisionSuffix: suffix
            )
        }

        while suffix <= configuration.maxCollisionSuffix {
            let candidateFilename = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(
                to: suffixBaseFilename,
                suffix: suffix
            )
            switch try fileOpener.inspectEntry(named: candidateFilename, in: resolvedSuffixDirFD) {
            case .missing:
                let candidate = LibraryPathNormalizer.standardizedPath(
                    pathByAppendingCollisionSuffix(basePath: suffixBasePath, suffix: suffix)
                )
                return .commit(
                    finalPath: candidate,
                    directoryComponents: suffixDirectoryComponents,
                    filename: candidateFilename,
                    collisionSuffix: suffix
                )
            case .nonRegular:
                break
            case .regularFile(let identity):
                if !job.skipDuplicateCheck,
                   identity.sizeBytes == job.bytesCopied,
                   try isDuplicate(
                       named: candidateFilename,
                       in: resolvedSuffixDirFD,
                       expectedBytes: job.bytesCopied,
                       sourceHash: job.sourceHashSHA256
                   ) {
                    let candidate = LibraryPathNormalizer.standardizedPath(
                        pathByAppendingCollisionSuffix(basePath: suffixBasePath, suffix: suffix)
                    )
                    return .duplicate(finalPath: candidate, collisionSuffix: suffix)
                }
            }

            suffix += 1
        }

        throw CommitEngineError.collisionLimitExceeded
    }

    private func resolveUntruncatedBasePath(
        for job: FileJob,
        resolvedParentDirectoryCache: inout [String: String]
    ) -> String {
        let sourceFilename = (job.relativePath as NSString).lastPathComponent
        let rawBasePath: String
        if job.plannedCollisionSuffix != nil, !sourceFilename.isEmpty {
            rawBasePath = URL(fileURLWithPath: job.plannedFinalPath, isDirectory: false)
                .deletingLastPathComponent()
                .appendingPathComponent(sourceFilename, isDirectory: false)
                .path
        } else {
            rawBasePath = job.plannedFinalPath
        }
        return resolveMediaTypeBasePath(for: rawBasePath, cache: &resolvedParentDirectoryCache)
    }

    private func resolveMediaTypeBasePath(
        for plannedFinalPath: String,
        cache: inout [String: String]
    ) -> String {
        let normalizedPlannedPath = LibraryPathNormalizer.standardizedPath(plannedFinalPath)
        guard configuration.resolveStandaloneMediaTypeDirectory else {
            return normalizedPlannedPath
        }
        // Non-absolute paths are returned unchanged by `resolvePath`; skip the
        // cache and let it handle them so behavior stays identical.
        guard normalizedPlannedPath.hasPrefix("/") else {
            return mediaTypeDirectoryResolver.resolvePath(plannedFinalPath)
        }

        let plannedURL = URL(fileURLWithPath: normalizedPlannedPath, isDirectory: false)
        let filename = plannedURL.lastPathComponent
        let parentDirectoryKey = plannedURL.deletingLastPathComponent().path

        let resolvedParentDirectory: String
        if let cached = cache[parentDirectoryKey] {
            resolvedParentDirectory = cached
        } else {
            let resolvedPath = mediaTypeDirectoryResolver.resolvePath(plannedFinalPath)
            resolvedParentDirectory = URL(fileURLWithPath: resolvedPath, isDirectory: false)
                .deletingLastPathComponent()
                .path
            cache[parentDirectoryKey] = resolvedParentDirectory
        }

        return URL(fileURLWithPath: resolvedParentDirectory, isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
            .path
    }

    private func moveStagingToFinal(
        job: FileJob,
        stagingDirectoryComponents: [String],
        stagingFilename: String,
        destinationDirFD: Int32,
        destinationFilename: String,
        stagingDirCache: DirectoryFDLRUCache
    ) throws -> MoveStrategy {
        guard let stagingDirFD = try stagingDirCache.openDirectory(at: stagingDirectoryComponents, using: fileOpener) else {
            throw CommitEngineError.moveFailed("Staging file does not exist")
        }

        switch try fileOpener.inspectEntry(named: stagingFilename, in: stagingDirFD) {
        case .missing:
            throw CommitEngineError.moveFailed("Staging file does not exist")
        case .nonRegular:
            throw CommitEngineError.moveFailed("Staging path is not a regular file")
        case .regularFile:
            break
        }

        if simulateCrossVolumeRename {
            try copyAcrossVolumesNoFollow(
                job: job,
                stagingDirFD: stagingDirFD,
                stagingFilename: stagingFilename,
                destinationDirFD: destinationDirFD,
                destinationFilename: destinationFilename
            )
            return .copyThenRemove
        }

        switch try fileOpener.renameFileExclusiveAllowingCrossVolume(
            from: stagingFilename,
            in: stagingDirFD,
            to: destinationFilename,
            in: destinationDirFD
        ) {
        case .renamed:
            return .rename
        case .crossVolume:
            try copyAcrossVolumesNoFollow(
                job: job,
                stagingDirFD: stagingDirFD,
                stagingFilename: stagingFilename,
                destinationDirFD: destinationDirFD,
                destinationFilename: destinationFilename
            )
            return .copyThenRemove
        }
    }

    private func copyAcrossVolumesNoFollow(
        job: FileJob,
        stagingDirFD: Int32,
        stagingFilename: String,
        destinationDirFD: Int32,
        destinationFilename: String
    ) throws {
        let stagingOpenResult = try fileOpener.openFileForRead(
            named: stagingFilename,
            in: stagingDirFD,
            disableOSCache: false
        )
        let openedStaging: OpenedDestinationFile
        switch stagingOpenResult {
        case .missing:
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed opening staging file: missing file"
            )
        case .nonRegular:
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed: staging path is not a regular file"
            )
        case .regularFile(let openedFile):
            openedStaging = openedFile
        }
        let sourceFD = openedStaging.fileDescriptor
        defer { close(sourceFD) }

        let expectedStagingBytes = openedStaging.identity.sizeBytes

        var destFD: Int32
        do {
            destFD = try fileOpener.createNewFileExclusive(
                named: destinationFilename,
                in: destinationDirFD
            )
        } catch let openerError as SafeDestinationFileOpenerError {
            switch openerError {
            case .destinationNowExists, .symlinkNotAllowed:
                throw openerError
            case .outsideDestinationRoot(let message), .datalessFileNotAllowed(let message), .ioFailed(let message):
                throw CommitEngineError.crossVolumeFallbackFailed(
                    "Cross-volume copy/remove fallback failed creating destination file: \(message)"
                )
            }
        }

        // Remove the final file on any error before flush, close, and read-back verification pass (I-5, I-7).
        var verifiedFinalFile = false
        defer {
            if destFD >= 0 {
                _ = crossVolumeCopyHooks.closeFile(destFD)
            }
            if !verifiedFinalFile {
                try? fileOpener.unlinkFileNoFollow(named: destinationFilename, in: destinationDirFD)
            }
        }

        if configuration.hardwareVerification {
            if crossVolumeCopyHooks.disableWriteCache(destFD) != 0 {
                throw CommitEngineError.crossVolumeFallbackFailed(
                    "Cross-volume copy/remove fallback failed disabling write cache: \(POSIXFileIO.lastErrnoMessage())"
                )
            }
        }

        var hasher = StreamingSHA256Hasher()
        var bytesCopied: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: configuration.chunkSize)
        while true {
            let bytesRead: Int
            do {
                bytesRead = try POSIXFileIO.readChunk(
                    from: sourceFD,
                    into: &buffer,
                    readFn: crossVolumeCopyHooks.readBytes
                )
            } catch let ioError as POSIXFileIOError {
                switch ioError {
                case .readFailed(let code), .writeFailed(let code):
                    throw CommitEngineError.crossVolumeFallbackFailed(
                        "Cross-volume copy/remove fallback read failed: \(POSIXFileIO.errnoMessage(code))"
                    )
                case .zeroBytesWritten:
                    throw CommitEngineError.crossVolumeFallbackFailed(
                        "Cross-volume copy/remove fallback read failed: zero bytes written"
                    )
                }
            }
            if bytesRead == 0 {
                break
            }

            do {
                try POSIXFileIO.writeAll(
                    to: destFD,
                    from: buffer,
                    count: bytesRead,
                    writeFn: crossVolumeCopyHooks.writeBytes
                )
            } catch let ioError as POSIXFileIOError {
                switch ioError {
                case .writeFailed(let code), .readFailed(let code):
                    throw CommitEngineError.crossVolumeFallbackFailed(
                        "Cross-volume copy/remove fallback write failed: \(POSIXFileIO.errnoMessage(code))"
                    )
                case .zeroBytesWritten:
                    throw CommitEngineError.crossVolumeFallbackFailed(
                        "Cross-volume copy/remove fallback write failed: zero bytes written"
                    )
                }
            }

            hasher.update(bytes: buffer, count: bytesRead)
            bytesCopied += Int64(bytesRead)
        }

        guard bytesCopied == expectedStagingBytes else {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback size mismatch: copied \(bytesCopied) of \(expectedStagingBytes) bytes"
            )
        }

        let streamedHash = hasher.finalizeHex()
        // Film Mode rewrites writable photos in staging during onBeforeMove (I-4), so compare
        // against the original source hash/size only when duplicate checking is active.
        if !job.skipDuplicateCheck {
            guard bytesCopied == job.bytesCopied && streamedHash == job.sourceHashSHA256 else {
                throw CommitEngineError.crossVolumeFallbackFailed(
                    "Cross-volume copy/remove fallback staging integrity mismatch"
                )
            }
        }

        if crossVolumeCopyHooks.syncFile(destFD, configuration.hardwareVerification) != 0 {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback flush failed: \(POSIXFileIO.lastErrnoMessage())"
            )
        }

        // Clear destFD before closing so defer never double-closes the descriptor.
        let fdToClose = destFD
        destFD = -1
        if crossVolumeCopyHooks.closeFile(fdToClose) != 0 {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback close failed: \(POSIXFileIO.lastErrnoMessage())"
            )
        }

        let readBackOpenResult = try fileOpener.openFileForRead(
            named: destinationFilename,
            in: destinationDirFD,
            disableOSCache: configuration.hardwareVerification
        )
        let openedFinal: OpenedDestinationFile
        switch readBackOpenResult {
        case .missing:
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback verification failed: destination file missing"
            )
        case .nonRegular:
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback verification failed: destination path is not a regular file"
            )
        case .regularFile(let openedFile):
            openedFinal = openedFile
        }
        defer { close(openedFinal.fileDescriptor) }

        let readBack = try hashFileSHA256(fd: openedFinal.fileDescriptor)
        guard readBack.bytesRead == bytesCopied && readBack.hash == streamedHash else {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback read-back verification failed: hash or size mismatch"
            )
        }

        verifiedFinalFile = true
        do {
            try fileOpener.unlinkFileNoFollow(named: stagingFilename, in: stagingDirFD)
        } catch {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed removing staging file: \(error.localizedDescription)"
            )
        }
    }

    private func isDuplicate(
        named filename: String,
        in directoryFD: Int32,
        expectedBytes: Int64,
        sourceHash: String
    ) throws -> Bool {
        let openResult = try fileOpener.openFileForRead(
            named: filename,
            in: directoryFD,
            disableOSCache: configuration.hardwareVerification
        )
        let opened: OpenedDestinationFile
        switch openResult {
        case .missing, .nonRegular:
            return false
        case .regularFile(let openedFile):
            opened = openedFile
        }
        defer { close(opened.fileDescriptor) }

        guard opened.identity.sizeBytes == expectedBytes else {
            return false
        }

        let hashed = try hashFileSHA256(fd: opened.fileDescriptor)
        return hashed.bytesRead == expectedBytes && hashed.hash == sourceHash
    }

    private func hashFileSHA256(fd: Int32) throws -> (hash: String, bytesRead: Int64) {
        do {
            return try StreamingSHA256Hasher.hashFileDescriptor(fd, chunkSize: configuration.chunkSize)
        } catch let ioError as POSIXFileIOError {
            switch ioError {
            case .readFailed(let code), .writeFailed(let code):
                throw CommitEngineError.hashFailed("Read failed while hashing: \(POSIXFileIO.errnoMessage(code))")
            case .zeroBytesWritten:
                throw CommitEngineError.hashFailed("Read failed while hashing: zero bytes written")
            }
        }
    }

    private func pathByAppendingCollisionSuffix(basePath: String, suffix: Int) -> String {
        CollisionFilenameBuilder.pathByAppendingCollisionSuffix(basePath: basePath, suffix: suffix)
    }
}

private struct SingleFileError: Error {
    let failure: StagingCommitEngine.FileFailure
}

private enum CommitEngineError: LocalizedError {
    case moveFailed(String)
    case crossVolumeFallbackFailed(String)
    case hashFailed(String)
    case collisionLimitExceeded

    var errorDescription: String? {
        switch self {
        case .moveFailed(let message):
            return message
        case .crossVolumeFallbackFailed(let message):
            return message
        case .hashFailed(let message):
            return message
        case .collisionLimitExceeded:
            return "Collision suffix limit exceeded"
        }
    }
}
