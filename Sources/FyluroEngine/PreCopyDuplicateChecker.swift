import Foundation
import FyluroCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct PlanProgressSnapshot: Sendable {
    let filesChecked: Int
    let totalFiles: Int
    let duplicatesFound: Int
    let bytesCheckedExisting: Int64
    let currentRelativePath: String?
}

struct VerifiedSkippedDuplicate: Equatable, Sendable {
    let directoryComponents: [String]
    let filename: String
    let finalPath: String
    let identity: DestinationFileIdentity
}

final class DirectoryFDLRUCache {
    enum Entry {
        case open(Int32)
        case missing
    }

    let capacity: Int
    private var entries: [[String]: Entry] = [:]
    private var recencyOrder: [[String]] = []

    init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    deinit {
        closeAll()
    }

    var openDescriptorCount: Int {
        entries.values.reduce(0) { count, entry in
            switch entry {
            case .open:
                return count + 1
            case .missing:
                return count
            }
        }
    }

    func openDirectory(
        at components: [String],
        using fileOpener: SafeDestinationFileOpener
    ) throws -> Int32? {
        if let cached = entries[components] {
            markMostRecentlyUsed(components)
            switch cached {
            case .open(let fd):
                return fd
            case .missing:
                return nil
            }
        }

        let openedFD = try fileOpener.openExistingDirectory(atRelativeComponents: components)
        if capacity == 0 {
            return openedFD
        }

        if let fd = openedFD {
            store(.open(fd), for: components)
        } else {
            store(.missing, for: components)
        }
        return openedFD
    }

    func openOrCreateDirectory(
        at components: [String],
        using fileOpener: SafeDestinationFileOpener
    ) throws -> Int32 {
        if case let .open(fd) = entries[components] {
            markMostRecentlyUsed(components)
            return fd
        }

        let openedFD = try fileOpener.openOrCreateDirectory(atRelativeComponents: components)
        // Drop all cached misses so newly created paths, ancestors, and case/Unicode aliases are rechecked.
        clearMissingEntries()

        if capacity == 0 {
            return openedFD
        }

        store(.open(openedFD), for: components)
        return openedFD
    }

    func closeAll() {
        for entry in entries.values {
            switch entry {
            case .open(let fd):
                close(fd)
            case .missing:
                break
            }
        }
        entries.removeAll()
        recencyOrder.removeAll()
    }

    private func store(_ entry: Entry, for components: [String]) {
        while recencyOrder.count >= capacity {
            let evictedKey = recencyOrder.removeFirst()
            if case let .open(evictedFD) = entries.removeValue(forKey: evictedKey) {
                close(evictedFD)
            }
        }

        entries[components] = entry
        recencyOrder.append(components)
    }

    private func clearMissingEntries() {
        recencyOrder.removeAll { key in
            guard let entry = entries[key] else {
                return true
            }
            switch entry {
            case .open:
                return false
            case .missing:
                entries.removeValue(forKey: key)
                return true
            }
        }
    }

    private func markMostRecentlyUsed(_ components: [String]) {
        if let index = recencyOrder.firstIndex(of: components) {
            recencyOrder.remove(at: index)
        }
        recencyOrder.append(components)
    }
}

struct PreCopyDuplicateChecker {
    struct Configuration: Sendable {
        let hardwareVerification: Bool
        let headProbeBytes: Int
        let streamBufferBytes: Int
        let directoryCacheCapacity: Int
        let maxCollisionSuffix: Int
        let physicalDiskRelation: PhysicalDiskRelation

        init(
            hardwareVerification: Bool = true,
            headProbeBytes: Int = 65_536,
            streamBufferBytes: Int = 2 * 1_048_576,
            directoryCacheCapacity: Int = 24,
            maxCollisionSuffix: Int = 100_000,
            physicalDiskRelation: PhysicalDiskRelation = .samePhysicalDisk
        ) {
            self.hardwareVerification = hardwareVerification
            self.headProbeBytes = max(1, headProbeBytes)
            self.streamBufferBytes = max(1, streamBufferBytes)
            self.directoryCacheCapacity = max(0, directoryCacheCapacity)
            self.maxCollisionSuffix = max(0, maxCollisionSuffix)
            self.physicalDiskRelation = physicalDiskRelation
        }
    }

    struct Result: Sendable {
        let existingFinalFiles: [String: String?]
        let sourceHashesByPath: [String: String]
        let verifiedLibraryIdentitiesByPath: [String: VerifiedSkippedDuplicate]
        let bytesCheckedExisting: Int64
        let duplicatesDetected: Int
        let libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning]

        init(
            existingFinalFiles: [String: String?],
            sourceHashesByPath: [String: String],
            verifiedLibraryIdentitiesByPath: [String: VerifiedSkippedDuplicate],
            bytesCheckedExisting: Int64,
            duplicatesDetected: Int,
            libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning] = []
        ) {
            self.existingFinalFiles = existingFinalFiles
            self.sourceHashesByPath = sourceHashesByPath
            self.verifiedLibraryIdentitiesByPath = verifiedLibraryIdentitiesByPath
            self.bytesCheckedExisting = bytesCheckedExisting
            self.duplicatesDetected = duplicatesDetected
            self.libraryFileHashChangedWarnings = libraryFileHashChangedWarnings
        }
    }

    private struct LibraryCacheKey: Hashable {
        let device: UInt64
        let inode: UInt64

        init(identity: DestinationFileIdentity) {
            self.device = identity.device
            self.inode = identity.inode
        }
    }

    private struct CachedLibraryHash {
        let identity: DestinationFileIdentity
        let hash: String
    }

    private let destinationRoot: URL
    private let configuration: Configuration
    private let fileOpener: SafeDestinationFileOpener
    private let priorReceiptHashLookup: ArchiveReceiptHashLookup?
    private let streamBufferPool: ReusableIOBufferPool?
    private let shouldCancel: () -> Bool
    private let onProgress: ((PlanProgressSnapshot) -> Void)?

    init(
        destinationRoot: URL,
        configuration: Configuration = Configuration(),
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system,
        priorReceiptHashLookup: ArchiveReceiptHashLookup? = nil,
        streamBufferPool: ReusableIOBufferPool? = nil,
        shouldCancel: @escaping () -> Bool = { false },
        onProgress: ((PlanProgressSnapshot) -> Void)? = nil
    ) {
        self.destinationRoot = destinationRoot
        self.configuration = configuration
        self.fileOpener = SafeDestinationFileOpener(
            destinationRoot: destinationRoot,
            fileManager: fileManager,
            hooks: fileOpenerHooks
        )
        self.priorReceiptHashLookup = priorReceiptHashLookup
        self.streamBufferPool = streamBufferPool
        self.shouldCancel = shouldCancel
        self.onProgress = onProgress
    }

    static func pathLookupKey(_ path: String) -> String {
        LibraryPathNormalizer.caseInsensitiveLookupKey(path)
    }

    func probe(targets: [DestinationPathPlanner.BasePathTarget]) throws -> Result {
        let dirCache = DirectoryFDLRUCache(capacity: configuration.directoryCacheCapacity)
        defer { dirCache.closeAll() }

        guard !targets.isEmpty else {
            return Result(
                existingFinalFiles: [:],
                sourceHashesByPath: [:],
                verifiedLibraryIdentitiesByPath: [:],
                bytesCheckedExisting: 0,
                duplicatesDetected: 0
            )
        }

        let activeStreamBufferPool = streamBufferPool ?? ReusableIOBufferPool(bufferSize: configuration.streamBufferBytes)
        var headProbeBuffer: [UInt8] = []

        // Group targets by leaf directory for HDD locality while leaving caller order untouched.
        var targetsByDirectoryKey: [String: [DestinationPathPlanner.BasePathTarget]] = [:]
        for target in targets {
            let key = target.directoryComponents.joined(separator: "\u{0}")
            targetsByDirectoryKey[key, default: []].append(target)
        }
        let orderedKeys = targetsByDirectoryKey.keys.sorted()

        var existingFinalFiles: [String: String?] = [:]
        var sourceHashesByPath: [String: String] = [:]
        var verifiedLibraryIdentitiesByPath: [String: VerifiedSkippedDuplicate] = [:]
        var libraryHashCache: [LibraryCacheKey: CachedLibraryHash] = [:]
        var libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning] = []
        var seenChangedLibraryPaths: Set<String> = []

        var filesChecked = 0
        var duplicatesFound = 0
        let totalFiles = targets.count
        let progressLock = NSLock()
        var bytesCheckedExisting: Int64 = 0

        func addBytesChecked(_ delta: Int64) {
            guard delta > 0 else { return }
            progressLock.lock()
            bytesCheckedExisting += delta
            progressLock.unlock()
        }

        func currentBytesChecked() -> Int64 {
            progressLock.lock()
            defer { progressLock.unlock() }
            return bytesCheckedExisting
        }

        func emitProgress(currentRelativePath: String?) {
            onProgress?(PlanProgressSnapshot(
                filesChecked: filesChecked,
                totalFiles: totalFiles,
                duplicatesFound: duplicatesFound,
                bytesCheckedExisting: currentBytesChecked(),
                currentRelativePath: currentRelativePath
            ))
        }

        func recordOccupied(path: String, hash: String?) {
            if let existing = existingFinalFiles[path], existing != nil, hash == nil {
                return
            }
            existingFinalFiles[path] = hash
        }

        func recordVerifiedDuplicate(
            directoryComponents: [String],
            filename: String,
            finalPath: String,
            identity: DestinationFileIdentity
        ) {
            let key = Self.pathLookupKey(finalPath)
            verifiedLibraryIdentitiesByPath[key] = VerifiedSkippedDuplicate(
                directoryComponents: directoryComponents,
                filename: filename,
                finalPath: finalPath,
                identity: identity
            )
            duplicatesFound += 1
        }

        func recordLibraryHashChangeIfNeeded(
            target: DestinationPathPlanner.BasePathTarget,
            filename: String,
            finalPath: String,
            expectedBytes: Int64,
            diskHash: String
        ) throws {
            guard let priorReceiptHashLookup else {
                return
            }
            let pathKey = Self.pathLookupKey(finalPath)
            guard !seenChangedLibraryPaths.contains(pathKey) else {
                return
            }
            guard let expected = try priorReceiptHashLookup.expectedHash(
                directoryComponents: target.directoryComponents,
                filename: filename
            ) else {
                return
            }
            guard expected.hashSHA256 != diskHash else {
                return
            }
            seenChangedLibraryPaths.insert(pathKey)
            libraryFileHashChangedWarnings.append(LibraryFileHashChangedWarning(
                relativeSourcePath: target.sourceFile.candidate.relativePath,
                sourcePath: target.sourceFile.candidate.absolutePath,
                finalPath: finalPath,
                bytes: expectedBytes,
                receiptHashSHA256: expected.hashSHA256,
                diskHashSHA256: diskHash,
                receiptSessionID: expected.sessionID
            ))
        }

        func checkHeadMismatchAgainstPriorReceipt(
            target: DestinationPathPlanner.BasePathTarget,
            filename: String,
            finalPath: String,
            expectedBytes: Int64,
            destFD: Int32,
            destIdentity: DestinationFileIdentity,
            destHead: Data,
            streamBufferPool: ReusableIOBufferPool
        ) throws {
            guard let priorReceiptHashLookup else {
                return
            }
            let pathKey = Self.pathLookupKey(finalPath)
            guard !seenChangedLibraryPaths.contains(pathKey) else {
                return
            }
            // Query prior receipts before reading the library tail so unmatched paths do no extra I/O.
            guard let expected = try priorReceiptHashLookup.expectedHash(
                directoryComponents: target.directoryComponents,
                filename: filename
            ) else {
                return
            }

            let candidate = target.sourceFile.candidate
            let destResult: (hash: String, bytesRead: Int64)
            if destHead.count < configuration.headProbeBytes {
                destResult = (hash: StreamingSHA256Hasher.hashHex(destHead), bytesRead: Int64(destHead.count))
            } else {
                destResult = try streamFileSHA256(
                    fd: destFD,
                    initialBytes: destHead,
                    streamBufferPool: streamBufferPool,
                    shouldCancel: shouldCancel,
                    onBytesRead: { count in
                        addBytesChecked(count)
                        emitProgress(currentRelativePath: candidate.relativePath)
                    }
                )
            }

            guard destResult.bytesRead == expectedBytes else {
                return
            }
            libraryHashCache[LibraryCacheKey(identity: destIdentity)] = CachedLibraryHash(
                identity: destIdentity,
                hash: destResult.hash
            )
            recordOccupied(path: finalPath, hash: destResult.hash)

            guard expected.hashSHA256 != destResult.hash else {
                return
            }
            seenChangedLibraryPaths.insert(pathKey)
            libraryFileHashChangedWarnings.append(LibraryFileHashChangedWarning(
                relativeSourcePath: candidate.relativePath,
                sourcePath: candidate.absolutePath,
                finalPath: finalPath,
                bytes: expectedBytes,
                receiptHashSHA256: expected.hashSHA256,
                diskHashSHA256: destResult.hash,
                receiptSessionID: expected.sessionID
            ))
        }

        for directoryKey in orderedKeys {
            guard let group = targetsByDirectoryKey[directoryKey] else {
                continue
            }

            for target in group {
                try throwIfCancelled()

                let candidate = target.sourceFile.candidate
                let sourcePath = candidate.absolutePath
                let expectedBytes = candidate.sizeBytes
                let baseFilename = (target.baseFinalPath as NSString).lastPathComponent
                let dirFD: Int32?
                do {
                    dirFD = try dirCache.openDirectory(at: target.directoryComponents, using: fileOpener)
                } catch let openerError as SafeDestinationFileOpenerError {
                    throw IngestRuntimeError(phase: .plan, message: openerError.localizedDescription)
                }

                guard let dirFD else {
                    filesChecked += 1
                    emitProgress(currentRelativePath: candidate.relativePath)
                    continue
                }

                // Keep at most one 64 KiB head slice in memory per target file's suffix chain.
                var sourceHeadSlice: Data?
                defer { sourceHeadSlice = nil }

                var suffix = 0
                while suffix <= configuration.maxCollisionSuffix {
                    try throwIfCancelled()

                    let candidateFilename: String
                    if suffix == 0 {
                        candidateFilename = baseFilename
                    } else {
                        candidateFilename = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(
                            to: baseFilename,
                            suffix: suffix
                        )
                    }
                    let candidatePath = URL(fileURLWithPath: target.finalDirectoryPath, isDirectory: true)
                        .appendingPathComponent(candidateFilename, isDirectory: false)
                        .path

                    let inspection: ExistingEntryInspection
                    do {
                        inspection = try fileOpener.inspectEntry(named: candidateFilename, in: dirFD)
                    } catch let openerError as SafeDestinationFileOpenerError {
                        throw IngestRuntimeError(phase: .plan, message: openerError.localizedDescription)
                    }

                    switch inspection {
                    case .missing:
                        suffix = configuration.maxCollisionSuffix + 1
                        continue
                    case .nonRegular:
                        recordOccupied(path: candidatePath, hash: nil)
                        suffix += 1
                        continue
                    case .regularFile(let inspectedIdentity):
                        recordOccupied(path: candidatePath, hash: nil)

                        if target.sourceFile.skipDuplicateCheck {
                            suffix += 1
                            continue
                        }
                        guard inspectedIdentity.sizeBytes == expectedBytes else {
                            suffix += 1
                            continue
                        }

                        let inspectedKey = LibraryCacheKey(identity: inspectedIdentity)
                        if let cachedSource = sourceHashesByPath[sourcePath],
                           let cachedLib = libraryHashCache[inspectedKey],
                           cachedLib.identity == inspectedIdentity
                        {
                            recordOccupied(path: candidatePath, hash: cachedLib.hash)
                            if cachedSource == cachedLib.hash {
                                recordVerifiedDuplicate(
                                    directoryComponents: target.directoryComponents,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    identity: inspectedIdentity
                                )
                                suffix = configuration.maxCollisionSuffix + 1
                                continue
                            }
                            try recordLibraryHashChangeIfNeeded(
                                target: target,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                expectedBytes: expectedBytes,
                                diskHash: cachedLib.hash
                            )
                            suffix += 1
                            continue
                        }

                        let openResult: ExistingFileOpenResult
                        do {
                            openResult = try fileOpener.openFileForRead(
                                named: candidateFilename,
                                in: dirFD,
                                disableOSCache: configuration.hardwareVerification
                            )
                        } catch let openerError as SafeDestinationFileOpenerError {
                            throw IngestRuntimeError(phase: .plan, message: openerError.localizedDescription)
                        }

                        let openedDest: OpenedDestinationFile
                        switch openResult {
                        case .missing:
                            suffix = configuration.maxCollisionSuffix + 1
                            continue
                        case .nonRegular:
                            suffix += 1
                            continue
                        case .regularFile(let opened):
                            openedDest = opened
                        }
                        defer { close(openedDest.fileDescriptor) }

                        let destIdentity = openedDest.identity
                        guard destIdentity.sizeBytes == expectedBytes else {
                            suffix += 1
                            continue
                        }

                        let destKey = LibraryCacheKey(identity: destIdentity)
                        if let cachedLib = libraryHashCache[destKey], cachedLib.identity == destIdentity {
                            recordOccupied(path: candidatePath, hash: cachedLib.hash)
                            let sourceHash: String
                            if let cachedSource = sourceHashesByPath[sourcePath] {
                                sourceHash = cachedSource
                            } else {
                                let sourceFD = try openValidatedSourceFD(path: sourcePath, expectedBytes: expectedBytes)
                                defer { close(sourceFD) }
                                let hashedSource = try streamFileSHA256(
                                    fd: sourceFD,
                                    initialBytes: nil,
                                    streamBufferPool: activeStreamBufferPool,
                                    shouldCancel: shouldCancel,
                                    onBytesRead: nil
                                )
                                try verifySourceByteCount(
                                    actual: hashedSource.bytesRead,
                                    expected: expectedBytes,
                                    path: candidate.relativePath
                                )
                                sourceHashesByPath[sourcePath] = hashedSource.hash
                                sourceHash = hashedSource.hash
                            }

                            if sourceHash == cachedLib.hash {
                                recordVerifiedDuplicate(
                                    directoryComponents: target.directoryComponents,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    identity: destIdentity
                                )
                                suffix = configuration.maxCollisionSuffix + 1
                                continue
                            }
                            try recordLibraryHashChangeIfNeeded(
                                target: target,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                expectedBytes: expectedBytes,
                                diskHash: cachedLib.hash
                            )
                            suffix += 1
                            continue
                        }

                        if let cachedSource = sourceHashesByPath[sourcePath] {
                            let destHead = try readPrefix(
                                fd: openedDest.fileDescriptor,
                                maxBytes: configuration.headProbeBytes,
                                label: candidatePath,
                                buffer: &headProbeBuffer,
                                onBytesRead: { count in
                                    addBytesChecked(count)
                                    emitProgress(currentRelativePath: candidate.relativePath)
                                }
                            )
                            if let cachedHead = sourceHeadSlice,
                               destHead.count != cachedHead.count || destHead != cachedHead
                            {
                                try checkHeadMismatchAgainstPriorReceipt(
                                    target: target,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    expectedBytes: expectedBytes,
                                    destFD: openedDest.fileDescriptor,
                                    destIdentity: destIdentity,
                                    destHead: destHead,
                                    streamBufferPool: activeStreamBufferPool
                                )
                                suffix += 1
                                continue
                            }

                            let destResult: (hash: String, bytesRead: Int64)
                            if destHead.count < configuration.headProbeBytes {
                                destResult = (hash: StreamingSHA256Hasher.hashHex(destHead), bytesRead: Int64(destHead.count))
                            } else {
                                destResult = try streamFileSHA256(
                                    fd: openedDest.fileDescriptor,
                                    initialBytes: destHead,
                                    streamBufferPool: activeStreamBufferPool,
                                    shouldCancel: shouldCancel,
                                    onBytesRead: { count in
                                        addBytesChecked(count)
                                        emitProgress(currentRelativePath: candidate.relativePath)
                                    }
                                )
                            }

                            guard destResult.bytesRead == expectedBytes else {
                                suffix += 1
                                continue
                            }
                            libraryHashCache[destKey] = CachedLibraryHash(identity: destIdentity, hash: destResult.hash)
                            recordOccupied(path: candidatePath, hash: destResult.hash)

                            if cachedSource == destResult.hash {
                                recordVerifiedDuplicate(
                                    directoryComponents: target.directoryComponents,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    identity: destIdentity
                                )
                                suffix = configuration.maxCollisionSuffix + 1
                                continue
                            }
                            try recordLibraryHashChangeIfNeeded(
                                target: target,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                expectedBytes: expectedBytes,
                                diskHash: destResult.hash
                            )
                            suffix += 1
                            continue
                        }

                        if let cachedHead = sourceHeadSlice {
                            let destHead = try readPrefix(
                                fd: openedDest.fileDescriptor,
                                maxBytes: configuration.headProbeBytes,
                                label: candidatePath,
                                buffer: &headProbeBuffer,
                                onBytesRead: { count in
                                    addBytesChecked(count)
                                    emitProgress(currentRelativePath: candidate.relativePath)
                                }
                            )
                            if destHead.count != cachedHead.count || destHead != cachedHead {
                                try checkHeadMismatchAgainstPriorReceipt(
                                    target: target,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    expectedBytes: expectedBytes,
                                    destFD: openedDest.fileDescriptor,
                                    destIdentity: destIdentity,
                                    destHead: destHead,
                                    streamBufferPool: activeStreamBufferPool
                                )
                                suffix += 1
                                continue
                            }

                            let sourceFD = try openValidatedSourceFD(path: sourcePath, expectedBytes: expectedBytes)
                            defer { close(sourceFD) }

                            let streamed = try streamSourceAndDestToEOF(
                                sourceFD: sourceFD,
                                sourceInitialBytes: nil,
                                destFD: openedDest.fileDescriptor,
                                destInitialBytes: destHead,
                                streamBufferPool: activeStreamBufferPool,
                                onDestBytesRead: { count in
                                    addBytesChecked(count)
                                    emitProgress(currentRelativePath: candidate.relativePath)
                                }
                            )
                            try verifySourceByteCount(
                                actual: streamed.source.bytesRead,
                                expected: expectedBytes,
                                path: candidate.relativePath
                            )
                            sourceHashesByPath[sourcePath] = streamed.source.hash

                            guard streamed.dest.bytesRead == expectedBytes else {
                                suffix += 1
                                continue
                            }
                            libraryHashCache[destKey] = CachedLibraryHash(identity: destIdentity, hash: streamed.dest.hash)
                            recordOccupied(path: candidatePath, hash: streamed.dest.hash)

                            if streamed.source.hash == streamed.dest.hash {
                                recordVerifiedDuplicate(
                                    directoryComponents: target.directoryComponents,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    identity: destIdentity
                                )
                                suffix = configuration.maxCollisionSuffix + 1
                                continue
                            }
                            try recordLibraryHashChangeIfNeeded(
                                target: target,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                expectedBytes: expectedBytes,
                                diskHash: streamed.dest.hash
                            )
                            suffix += 1
                            continue
                        }

                        // First same-size comparison for this target file: open source and run 64 KiB head-probe.
                        let sourceFD = try openValidatedSourceFD(path: sourcePath, expectedBytes: expectedBytes)
                        defer { close(sourceFD) }

                        let sourceHead = try readPrefix(
                            fd: sourceFD,
                            maxBytes: configuration.headProbeBytes,
                            label: candidate.relativePath,
                            buffer: &headProbeBuffer,
                            onBytesRead: nil
                        )
                        sourceHeadSlice = sourceHead

                        let destHead = try readPrefix(
                            fd: openedDest.fileDescriptor,
                            maxBytes: configuration.headProbeBytes,
                            label: candidatePath,
                            buffer: &headProbeBuffer,
                            onBytesRead: { count in
                                addBytesChecked(count)
                                emitProgress(currentRelativePath: candidate.relativePath)
                            }
                        )

                        if sourceHead.count < configuration.headProbeBytes {
                            try verifySourceByteCount(
                                actual: Int64(sourceHead.count),
                                expected: expectedBytes,
                                path: candidate.relativePath
                            )
                            let sourceHash = StreamingSHA256Hasher.hashHex(sourceHead)
                            sourceHashesByPath[sourcePath] = sourceHash

                            guard Int64(destHead.count) == expectedBytes else {
                                suffix += 1
                                continue
                            }
                            let destHash = StreamingSHA256Hasher.hashHex(destHead)
                            libraryHashCache[destKey] = CachedLibraryHash(identity: destIdentity, hash: destHash)
                            recordOccupied(path: candidatePath, hash: destHash)

                            if sourceHash == destHash {
                                recordVerifiedDuplicate(
                                    directoryComponents: target.directoryComponents,
                                    filename: candidateFilename,
                                    finalPath: candidatePath,
                                    identity: destIdentity
                                )
                                suffix = configuration.maxCollisionSuffix + 1
                                continue
                            }
                            try recordLibraryHashChangeIfNeeded(
                                target: target,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                expectedBytes: expectedBytes,
                                diskHash: destHash
                            )
                            suffix += 1
                            continue
                        }

                        // Never accept a duplicate from head-probe alone (I-5); reject mismatches early.
                        if destHead.count != sourceHead.count || destHead != sourceHead {
                            try checkHeadMismatchAgainstPriorReceipt(
                                target: target,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                expectedBytes: expectedBytes,
                                destFD: openedDest.fileDescriptor,
                                destIdentity: destIdentity,
                                destHead: destHead,
                                streamBufferPool: activeStreamBufferPool
                            )
                            suffix += 1
                            continue
                        }

                        let streamed = try streamSourceAndDestToEOF(
                            sourceFD: sourceFD,
                            sourceInitialBytes: sourceHead,
                            destFD: openedDest.fileDescriptor,
                            destInitialBytes: destHead,
                            streamBufferPool: activeStreamBufferPool,
                            onDestBytesRead: { count in
                                addBytesChecked(count)
                                emitProgress(currentRelativePath: candidate.relativePath)
                            }
                        )
                        try verifySourceByteCount(
                            actual: streamed.source.bytesRead,
                            expected: expectedBytes,
                            path: candidate.relativePath
                        )
                        sourceHashesByPath[sourcePath] = streamed.source.hash

                        guard streamed.dest.bytesRead == expectedBytes else {
                            suffix += 1
                            continue
                        }
                        libraryHashCache[destKey] = CachedLibraryHash(identity: destIdentity, hash: streamed.dest.hash)
                        recordOccupied(path: candidatePath, hash: streamed.dest.hash)

                        if streamed.source.hash == streamed.dest.hash {
                            recordVerifiedDuplicate(
                                directoryComponents: target.directoryComponents,
                                filename: candidateFilename,
                                finalPath: candidatePath,
                                identity: destIdentity
                            )
                            suffix = configuration.maxCollisionSuffix + 1
                            continue
                        }
                        try recordLibraryHashChangeIfNeeded(
                            target: target,
                            filename: candidateFilename,
                            finalPath: candidatePath,
                            expectedBytes: expectedBytes,
                            diskHash: streamed.dest.hash
                        )
                        suffix += 1
                    }
                }

                filesChecked += 1
                emitProgress(currentRelativePath: candidate.relativePath)
            }
        }

        return Result(
            existingFinalFiles: existingFinalFiles,
            sourceHashesByPath: sourceHashesByPath,
            verifiedLibraryIdentitiesByPath: verifiedLibraryIdentitiesByPath,
            bytesCheckedExisting: currentBytesChecked(),
            duplicatesDetected: duplicatesFound,
            libraryFileHashChangedWarnings: libraryFileHashChangedWarnings
        )
    }

    func verifySkippedIdentities(_ skipped: [VerifiedSkippedDuplicate]) throws {
        guard !skipped.isEmpty else {
            return
        }

        let dirCache = DirectoryFDLRUCache(capacity: configuration.directoryCacheCapacity)
        defer { dirCache.closeAll() }

        var byDirectoryKey: [String: [VerifiedSkippedDuplicate]] = [:]
        for item in skipped {
            let key = item.directoryComponents.joined(separator: "\u{0}")
            byDirectoryKey[key, default: []].append(item)
        }

        for directoryKey in byDirectoryKey.keys.sorted() {
            guard let items = byDirectoryKey[directoryKey] else {
                continue
            }

            for item in items {
                let dirFD: Int32?
                do {
                    dirFD = try dirCache.openDirectory(at: item.directoryComponents, using: fileOpener)
                } catch let openerError as SafeDestinationFileOpenerError {
                    throw IngestRuntimeError(
                        phase: .commit,
                        message: "Plan-skipped library file check failed for \(item.finalPath): \(openerError.localizedDescription)"
                    )
                }

                guard let dirFD else {
                    throw IngestRuntimeError(
                        phase: .commit,
                        message: "Plan-skipped library file directory disappeared before finalize: \(item.finalPath)"
                    )
                }

                let inspection: ExistingEntryInspection
                do {
                    inspection = try fileOpener.inspectEntry(named: item.filename, in: dirFD)
                } catch let openerError as SafeDestinationFileOpenerError {
                    throw IngestRuntimeError(
                        phase: .commit,
                        message: "Plan-skipped library file changed or became unreadable before finalize: \(item.finalPath) (\(openerError.localizedDescription))"
                    )
                }

                switch inspection {
                case .regularFile(let currentIdentity) where currentIdentity == item.identity:
                    continue
                case .missing:
                    throw IngestRuntimeError(
                        phase: .commit,
                        message: "Plan-skipped library file disappeared before finalize: \(item.finalPath)"
                    )
                case .nonRegular, .regularFile:
                    throw IngestRuntimeError(
                        phase: .commit,
                        message: "Plan-skipped library file changed before finalize: \(item.finalPath)"
                    )
                }
            }
        }
    }

    private func openValidatedSourceFD(path: String, expectedBytes: Int64) throws -> Int32 {
        do {
            let opened = try SafeSourceFileOpener().openRegularFileForRead(
                atPath: path,
                expectedBytes: expectedBytes
            )
            return opened.fileDescriptor
        } catch let openerError as SafeSourceFileOpenerError {
            switch openerError {
            case .symlinkNotAllowed:
                throw IngestRuntimeError(phase: .plan, message: "symlink_not_allowed: source path is a symbolic link: \(path)")
            case .openFailed(_, let code):
                throw IngestRuntimeError(
                    phase: .plan,
                    message: "Failed to open source file during plan: \(path) (\(POSIXFileIO.errnoMessage(code)))"
                )
            case .statFailed(_, let code):
                throw IngestRuntimeError(
                    phase: .plan,
                    message: "Failed to stat source file during plan: \(path) (\(POSIXFileIO.errnoMessage(code)))"
                )
            case .nonRegularFile:
                throw IngestRuntimeError(phase: .plan, message: "Source path is not a regular file during plan: \(path)")
            case .sizeMismatch(_, let expected, let actual):
                throw IngestRuntimeError(
                    phase: .plan,
                    message: "Source file size changed since scan for \(path): expected \(expected), found \(actual)"
                )
            }
        }
    }

    private func readPrefix(
        fd: Int32,
        maxBytes: Int,
        label: String,
        buffer: inout [UInt8],
        onBytesRead: ((Int64) -> Void)?
    ) throws -> Data {
        var result = Data()
        result.reserveCapacity(maxBytes)
        let targetBufferSize = max(1, min(maxBytes, configuration.streamBufferBytes))
        if buffer.count < targetBufferSize {
            buffer = [UInt8](repeating: 0, count: targetBufferSize)
        }

        while result.count < maxBytes {
            try throwIfCancelled()
            let remaining = maxBytes - result.count
            let bytesToRead = min(remaining, buffer.count)
            let bytesRead: Int
            do {
                bytesRead = try POSIXFileIO.readChunk(from: fd, into: &buffer, maxBytes: bytesToRead)
            } catch let ioError as POSIXFileIOError {
                switch ioError {
                case .readFailed(let code), .writeFailed(let code):
                    throw IngestRuntimeError(
                        phase: .plan,
                        message: "Read error during plan for \(label): \(POSIXFileIO.errnoMessage(code))"
                    )
                case .zeroBytesWritten:
                    throw IngestRuntimeError(
                        phase: .plan,
                        message: "Read error during plan for \(label): zero bytes written"
                    )
                }
            }
            if bytesRead == 0 {
                break
            }
            result.append(contentsOf: buffer[0..<bytesRead])
            onBytesRead?(Int64(bytesRead))
        }

        return result
    }

    private func streamSourceAndDestToEOF(
        sourceFD: Int32,
        sourceInitialBytes: Data?,
        destFD: Int32,
        destInitialBytes: Data?,
        streamBufferPool: ReusableIOBufferPool,
        onDestBytesRead: ((Int64) -> Void)?
    ) throws -> (source: (hash: String, bytesRead: Int64), dest: (hash: String, bytesRead: Int64)) {
        switch configuration.physicalDiskRelation {
        case .samePhysicalDisk:
            let sourceResult = try streamFileSHA256(
                fd: sourceFD,
                initialBytes: sourceInitialBytes,
                streamBufferPool: streamBufferPool,
                shouldCancel: shouldCancel,
                onBytesRead: nil
            )
            let destResult = try streamFileSHA256(
                fd: destFD,
                initialBytes: destInitialBytes,
                streamBufferPool: streamBufferPool,
                shouldCancel: shouldCancel,
                onBytesRead: onDestBytesRead
            )
            return (source: sourceResult, dest: destResult)

        case .separatePhysicalDisks:
            let stateLock = NSLock()
            var sharedAbort = false
            var sourceOutcome: Swift.Result<(hash: String, bytesRead: Int64), Error>?
            var destOutcome: Swift.Result<(hash: String, bytesRead: Int64), Error>?

            let shouldAbort: () -> Bool = {
                if shouldCancel() {
                    return true
                }
                stateLock.lock()
                defer { stateLock.unlock() }
                return sharedAbort
            }

            let queue = DispatchQueue.global(qos: .utility)
            let group = DispatchGroup()

            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    let result = try streamFileSHA256(
                        fd: sourceFD,
                        initialBytes: sourceInitialBytes,
                        streamBufferPool: streamBufferPool,
                        shouldCancel: shouldAbort,
                        onBytesRead: nil
                    )
                    stateLock.lock()
                    sourceOutcome = .success(result)
                    stateLock.unlock()
                } catch {
                    stateLock.lock()
                    sharedAbort = true
                    sourceOutcome = .failure(error)
                    stateLock.unlock()
                }
            }

            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    let result = try streamFileSHA256(
                        fd: destFD,
                        initialBytes: destInitialBytes,
                        streamBufferPool: streamBufferPool,
                        shouldCancel: shouldAbort,
                        onBytesRead: onDestBytesRead
                    )
                    stateLock.lock()
                    destOutcome = .success(result)
                    stateLock.unlock()
                } catch {
                    stateLock.lock()
                    sharedAbort = true
                    destOutcome = .failure(error)
                    stateLock.unlock()
                }
            }

            // Never return while a sibling reader thread still holds either FD.
            group.wait()

            let sourceResult: (hash: String, bytesRead: Int64)
            switch sourceOutcome {
            case .success(let value):
                sourceResult = value
            case .failure(let error):
                throw error
            case .none:
                throw IngestRuntimeError(phase: .plan, message: "Source reader ended without a result")
            }

            let destResult: (hash: String, bytesRead: Int64)
            switch destOutcome {
            case .success(let value):
                destResult = value
            case .failure(let error):
                throw error
            case .none:
                throw IngestRuntimeError(phase: .plan, message: "Destination reader ended without a result")
            }

            return (source: sourceResult, dest: destResult)
        }
    }

    private func streamFileSHA256(
        fd: Int32,
        initialBytes: Data?,
        streamBufferPool: ReusableIOBufferPool,
        shouldCancel: () -> Bool,
        onBytesRead: ((Int64) -> Void)?
    ) throws -> (hash: String, bytesRead: Int64) {
        do {
            return try withoutActuallyEscaping(shouldCancel) { escapableShouldCancel in
                try streamBufferPool.withBuffer { buffer in
                    try StreamingSHA256Hasher.hashFileDescriptor(
                        fd,
                        buffer: &buffer,
                        initialBytes: initialBytes,
                        shouldCancel: escapableShouldCancel,
                        onCancelled: {
                            IngestRuntimeError(phase: .plan, message: "Ingest cancelled by user")
                        },
                        onChunkRead: { chunkBytes, _ in
                            onBytesRead?(chunkBytes)
                        }
                    )
                }
            }
        } catch let ioError as POSIXFileIOError {
            switch ioError {
            case .readFailed(let code), .writeFailed(let code):
                throw IngestRuntimeError(
                    phase: .plan,
                    message: "Read error during plan hashing: \(POSIXFileIO.errnoMessage(code))"
                )
            case .zeroBytesWritten:
                throw IngestRuntimeError(
                    phase: .plan,
                    message: "Read error during plan hashing: zero bytes written"
                )
            }
        }
    }

    private func verifySourceByteCount(actual: Int64, expected: Int64, path: String) throws {
        guard actual == expected else {
            throw IngestRuntimeError(
                phase: .plan,
                message: "Source file size changed during plan read for \(path): expected \(expected), read \(actual)"
            )
        }
    }

    private func throwIfCancelled() throws {
        if shouldCancel() {
            throw IngestRuntimeError(phase: .plan, message: "Ingest cancelled by user")
        }
    }
}
