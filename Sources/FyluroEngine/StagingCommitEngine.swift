import CommonCrypto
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
        let resolveStandaloneMediaTypeDirectory: Bool
        let hardwareVerification: Bool

        init(
            chunkSize: Int = 1_048_576,
            maxCollisionSuffix: Int = 100_000,
            resolveStandaloneMediaTypeDirectory: Bool = true,
            hardwareVerification: Bool = true
        ) {
            self.chunkSize = chunkSize
            self.maxCollisionSuffix = maxCollisionSuffix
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

    private let destinationRoot: URL
    private let configuration: Configuration
    private let fileManager: FileManager
    private let mediaTypeDirectoryResolver: MediaTypeDirectoryResolver
    private let fileOpener: SafeDestinationFileOpener
    private let simulateCrossVolumeRename: Bool
    private let onBeforeMove: ((FileJob, String) throws -> Void)?
    private let onCommitted: ((FileResult) -> Void)?

    init(
        destinationRoot: URL,
        configuration: Configuration = Configuration(),
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system,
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
        guard !files.isEmpty else {
            return []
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
                let result = try commitSingle(file, resolvedParentDirectoryCache: &resolvedParentDirectoryCache)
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
        case commit(finalPath: String, collisionSuffix: Int?)
        case duplicate(finalPath: String, collisionSuffix: Int?)
    }

    private func commitSingle(
        _ job: FileJob,
        resolvedParentDirectoryCache: inout [String: String]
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

        guard fileManager.fileExists(atPath: job.stagingPath) else {
            throw SingleFileError(failure: makeFailure(message: "Staging file does not exist"))
        }

        var collisionAttempts = 0
        while true {
            let resolution: CommitResolution
            do {
                resolution = try resolveCommitPath(
                    for: job,
                    resolvedParentDirectoryCache: &resolvedParentDirectoryCache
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
            case .commit(let finalPath, let collisionSuffix):
                do {
                    let parentDir = try fileOpener.openOrCreateDestinationDirectory(for: finalPath)
                    defer { close(parentDir.directoryFD) }

                    try onBeforeMove?(job, finalPath)
                    let moveStrategy = try moveStagingToFinal(
                        stagingPath: job.stagingPath,
                        finalPath: finalPath,
                        destinationDirFD: parentDir.directoryFD,
                        destinationFilename: parentDir.filename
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
        resolvedParentDirectoryCache: inout [String: String]
    ) throws -> CommitResolution {
        try fileOpener.validateExistingDestinationPath(job.plannedFinalPath)

        let untruncatedBasePath = resolveUntruncatedBasePath(
            for: job,
            resolvedParentDirectoryCache: &resolvedParentDirectoryCache
        )

        if job.plannedCollisionSuffix != nil {
            try fileOpener.validateExistingDestinationPath(untruncatedBasePath)
            if !job.skipDuplicateCheck,
               fileManager.fileExists(atPath: untruncatedBasePath),
               try isDuplicate(existingPath: untruncatedBasePath, expectedBytes: job.bytesCopied, sourceHash: job.sourceHashSHA256) {
                return .duplicate(finalPath: untruncatedBasePath, collisionSuffix: nil)
            }
        }

        let basePath = resolveMediaTypeBasePath(
            for: job.plannedFinalPath,
            cache: &resolvedParentDirectoryCache
        )
        try fileOpener.validateExistingDestinationPath(basePath)
        if !fileManager.fileExists(atPath: basePath) {
            return .commit(finalPath: basePath, collisionSuffix: job.plannedCollisionSuffix)
        }

        if !job.skipDuplicateCheck,
           try isDuplicate(existingPath: basePath, expectedBytes: job.bytesCopied, sourceHash: job.sourceHashSHA256) {
            return .duplicate(finalPath: basePath, collisionSuffix: job.plannedCollisionSuffix)
        }

        let suffixBasePath = job.plannedCollisionSuffix != nil ? untruncatedBasePath : basePath
        var suffix = (job.plannedCollisionSuffix ?? 0) + 1
        while suffix <= configuration.maxCollisionSuffix {
            let candidate = normalizePath(pathByAppendingCollisionSuffix(basePath: suffixBasePath, suffix: suffix))
            try fileOpener.validateExistingDestinationPath(candidate)
            if !fileManager.fileExists(atPath: candidate) {
                return .commit(finalPath: candidate, collisionSuffix: suffix)
            }

            if !job.skipDuplicateCheck,
               try isDuplicate(existingPath: candidate, expectedBytes: job.bytesCopied, sourceHash: job.sourceHashSHA256) {
                return .duplicate(finalPath: candidate, collisionSuffix: suffix)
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
        let normalizedPlannedPath = normalizePath(plannedFinalPath)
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
        stagingPath: String,
        finalPath: String,
        destinationDirFD: Int32,
        destinationFilename: String
    ) throws -> MoveStrategy {
        if type(of: fileManager) != FileManager.self {
            do {
                try fileManager.moveItem(atPath: stagingPath, toPath: finalPath)
                return .rename
            } catch {
                if isDestinationExistsError(error) {
                    throw SafeDestinationFileOpenerError.destinationNowExists
                }
                if isCrossVolumeMoveError(error) {
                    do {
                        try fileManager.copyItem(atPath: stagingPath, toPath: finalPath)
                        try fileManager.removeItem(atPath: stagingPath)
                        return .copyThenRemove
                    } catch {
                        throw CommitEngineError.crossVolumeFallbackFailed(
                            "Cross-volume copy/remove fallback failed: \(error.localizedDescription)"
                        )
                    }
                }

                throw CommitEngineError.moveFailed("Failed to move staged file to final path: \(error.localizedDescription)")
            }
        }

        #if canImport(Darwin)
        if !simulateCrossVolumeRename,
           renameatx_np(AT_FDCWD, stagingPath, destinationDirFD, destinationFilename, UInt32(RENAME_EXCL)) == 0 {
            return .rename
        }
        let renameErr = simulateCrossVolumeRename ? EXDEV : errno
        if renameErr == EEXIST {
            throw SafeDestinationFileOpenerError.destinationNowExists
        }
        if renameErr == EXDEV {
            try copyAcrossVolumesNoFollow(
                stagingPath: stagingPath,
                destinationDirFD: destinationDirFD,
                destinationFilename: destinationFilename
            )
            return .copyThenRemove
        }
        if renameErr == ENOTSUP || renameErr == EINVAL {
            try fileOpener.checkDestinationEntryAbsentOrFail(in: destinationDirFD, filename: destinationFilename)
            if renameat(AT_FDCWD, stagingPath, destinationDirFD, destinationFilename) == 0 {
                return .rename
            }
            let fallbackErr = errno
            if fallbackErr == EEXIST {
                throw SafeDestinationFileOpenerError.destinationNowExists
            }
            if fallbackErr == EXDEV {
                try copyAcrossVolumesNoFollow(
                    stagingPath: stagingPath,
                    destinationDirFD: destinationDirFD,
                    destinationFilename: destinationFilename
                )
                return .copyThenRemove
            }
            throw CommitEngineError.moveFailed(
                "Failed to move staged file to final path: \(String(cString: strerror(fallbackErr)))"
            )
        }
        throw CommitEngineError.moveFailed(
            "Failed to move staged file to final path: \(String(cString: strerror(renameErr)))"
        )
        #else
        try fileOpener.checkDestinationEntryAbsentOrFail(in: destinationDirFD, filename: destinationFilename)
        if !simulateCrossVolumeRename,
           renameat(AT_FDCWD, stagingPath, destinationDirFD, destinationFilename) == 0 {
            return .rename
        }
        let renameErr = simulateCrossVolumeRename ? EXDEV : errno
        if renameErr == EEXIST {
            throw SafeDestinationFileOpenerError.destinationNowExists
        }
        if renameErr == EXDEV {
            try copyAcrossVolumesNoFollow(
                stagingPath: stagingPath,
                destinationDirFD: destinationDirFD,
                destinationFilename: destinationFilename
            )
            return .copyThenRemove
        }
        throw CommitEngineError.moveFailed(
            "Failed to move staged file to final path: \(String(cString: strerror(renameErr)))"
        )
        #endif
    }

    private func copyAcrossVolumesNoFollow(
        stagingPath: String,
        destinationDirFD: Int32,
        destinationFilename: String
    ) throws {
        let sourceFD = open(stagingPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard sourceFD >= 0 else {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed opening staging file: \(lastErrnoMessage())"
            )
        }
        defer { close(sourceFD) }

        var sourceStat = stat()
        guard fstat(sourceFD, &sourceStat) == 0, (sourceStat.st_mode & S_IFMT) == S_IFREG else {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed: staging path is not a regular file"
            )
        }
        SafeDestinationFileOpener.clearNonBlockingFlag(on: sourceFD)

        let destFD = openat(
            destinationDirFD,
            destinationFilename,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            0o644
        )
        guard destFD >= 0 else {
            let openErr = errno
            if fileOpener.isSymbolicLink(destinationFilename, in: destinationDirFD) || openErr == ELOOP {
                throw SafeDestinationFileOpenerError.symlinkNotAllowed(
                    "Destination path is a symbolic link: \(destinationFilename)"
                )
            }
            if openErr == EEXIST {
                throw SafeDestinationFileOpenerError.destinationNowExists
            }
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed creating destination file: \(String(cString: strerror(openErr)))"
            )
        }

        var copySucceeded = false
        defer {
            close(destFD)
            if !copySucceeded {
                _ = unlinkat(destinationDirFD, destinationFilename, 0)
            }
        }

        var buffer = [UInt8](repeating: 0, count: configuration.chunkSize)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                return read(sourceFD, baseAddress, rawBuffer.count)
            }
            if bytesRead < 0 {
                throw CommitEngineError.crossVolumeFallbackFailed(
                    "Cross-volume copy/remove fallback read failed: \(lastErrnoMessage())"
                )
            }
            if bytesRead == 0 {
                break
            }

            var written = 0
            while written < bytesRead {
                let writeCount = buffer.withUnsafeBufferPointer { pointer -> Int in
                    guard let baseAddress = pointer.baseAddress else { return -1 }
                    return write(destFD, baseAddress.advanced(by: written), bytesRead - written)
                }
                if writeCount <= 0 {
                    throw CommitEngineError.crossVolumeFallbackFailed(
                        "Cross-volume copy/remove fallback write failed: \(lastErrnoMessage())"
                    )
                }
                written += writeCount
            }
        }

        copySucceeded = true
        guard unlink(stagingPath) == 0 else {
            throw CommitEngineError.crossVolumeFallbackFailed(
                "Cross-volume copy/remove fallback failed removing staging file: \(lastErrnoMessage())"
            )
        }
    }

    private func isDuplicate(existingPath: String, expectedBytes: Int64, sourceHash: String) throws -> Bool {
        let openResult = try fileOpener.openExistingFileForRead(
            atPath: existingPath,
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
        var hasher = CommitSHA256Hasher()
        var buffer = [UInt8](repeating: 0, count: configuration.chunkSize)
        var totalBytesRead: Int64 = 0

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                return read(fd, baseAddress, rawBuffer.count)
            }
            if bytesRead < 0 {
                if errno == EINTR {
                    continue
                }
                throw CommitEngineError.hashFailed("Read failed while hashing: \(lastErrnoMessage())")
            }
            if bytesRead == 0 {
                break
            }

            hasher.update(bytes: buffer, count: bytesRead)
            totalBytesRead += Int64(bytesRead)
        }

        return (hasher.finalizeHex(), totalBytesRead)
    }

    private func lastErrnoMessage() -> String {
        String(cString: strerror(errno))
    }

    private func pathByAppendingCollisionSuffix(basePath: String, suffix: Int) -> String {
        CollisionFilenameBuilder.pathByAppendingCollisionSuffix(basePath: basePath, suffix: suffix)
    }

    private func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
    }

    private func isCrossVolumeMoveError(_ error: Error) -> Bool {
        containsErrorCode(error, domain: NSPOSIXErrorDomain, code: Int(EXDEV))
    }

    private func isDestinationExistsError(_ error: Error) -> Bool {
        containsErrorCode(error, domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError)
            || containsErrorCode(error, domain: NSPOSIXErrorDomain, code: Int(EEXIST))
    }

    private func containsErrorCode(_ error: Error, domain: String, code: Int) -> Bool {
        let nsError = error as NSError
        if nsError.domain == domain, nsError.code == code {
            return true
        }

        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return containsErrorCode(underlying, domain: domain, code: code)
        }

        return false
    }
}

private struct SingleFileError: Error {
    let failure: StagingCommitEngine.FileFailure
}

private struct CommitSHA256Hasher {
    private var context = CC_SHA256_CTX()

    init() {
        CC_SHA256_Init(&context)
    }

    mutating func update(bytes: [UInt8], count: Int) {
        bytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return
            }
            CC_SHA256_Update(&context, baseAddress, CC_LONG(count))
        }
    }

    mutating func finalizeHex() -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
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
