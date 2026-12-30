import Foundation

public struct SourceScanner {
    private let fileManager: FileManager
    private let traversal: SourceScannerTraversal
    private let metadataResolver: SourceScannerMetadataResolver
    private let cameraLabeler: CameraLabeler
    private let progressSnapshotCalculator = SourceScannerProgressSnapshotCalculator()
    private let forcedMissingCaptureDateRelativePaths: Set<String>

    public init(
        fileManager: FileManager = .default,
        photoMetadataExtractor: any PhotoMetadataExtracting = ImageIOPhotoMetadataExtractor(),
        videoMetadataExtractor: any VideoMetadataExtracting = AVFoundationVideoMetadataExtractor(),
        previewVideoMetadataExtractor: any VideoMetadataExtracting = AVFoundationVideoMetadataExtractor(embeddedFallbackMode: .structuredOnly),
        audioMetadataExtractor: any AudioMetadataExtracting = AVFoundationAudioMetadataExtractor(),
        unknownLargeFileWarningThresholdBytes: Int64 = 64 * 1024 * 1024,
        forcedMissingCaptureDateRelativePaths: Set<String> = [],
        cameraLabeler: CameraLabeler = CameraLabeler()
    ) {
        self.cameraLabeler = cameraLabeler
        self.fileManager = fileManager
        self.traversal = SourceScannerTraversal(
            unknownLargeFileWarningThresholdBytes: unknownLargeFileWarningThresholdBytes
        )
        self.metadataResolver = SourceScannerMetadataResolver(
            photoMetadataExtractor: photoMetadataExtractor,
            videoMetadataExtractor: videoMetadataExtractor,
            previewVideoMetadataExtractor: previewVideoMetadataExtractor,
            audioMetadataExtractor: audioMetadataExtractor,
            forcedMissingCaptureDateRelativePaths: forcedMissingCaptureDateRelativePaths
        )
        self.forcedMissingCaptureDateRelativePaths = forcedMissingCaptureDateRelativePaths
    }

    public func scan(
        sourceRoot: URL,
        mode: SourceScanMode = .deep,
        metadataCache: (any SourceScanMetadataCaching)? = nil,
        shouldCancel: () -> Bool = { false },
        progress: (@Sendable (ScanProgressSnapshot) -> Void)? = nil
    ) throws -> ScanSummary {
        if shouldCancel() {
            throw SourceScannerError.cancelled
        }
        let rootContext = try traversal.makeRootContext(sourceRoot: sourceRoot, fileManager: fileManager)

        var candidates: [MediaCandidate] = []
        var errors: [ScanErrorRecord] = []
        var warnings: [ScanWarningRecord] = []
        var photoCount = 0
        var videoCount = 0
        var audioCount = 0
        var photoBytes: Int64 = 0
        var videoBytes: Int64 = 0
        var audioBytes: Int64 = 0
        var filesInTypicalLocations = 0
        var cameraLabelCounts: [String: Int] = [:]
        var cameraInferencesByPath: [String: CameraInference] = [:]
        var siblingURLCache: [String: [URL]] = [:]
        var filesChecked = 0
        var bytesChecked: Int64 = 0
        var currentRelativePath: String?
        var progressState = SourceScannerProgressState()

        func siblingURLs(forDirectory directoryURL: URL) -> [URL] {
            let directoryPath = directoryURL.standardizedFileURL.path
            if let cached = siblingURLCache[directoryPath] {
                return cached
            }
            let listed = (try? fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            siblingURLCache[directoryPath] = listed
            return listed
        }

        func emitProgressIfNeeded(force: Bool = false) {
            guard progressState.shouldEmit(filesChecked: filesChecked, force: force) else {
                return
            }

            progress?(progressSnapshotCalculator.makeProgressSnapshot(
                itemCount: photoCount + videoCount + audioCount,
                filesChecked: filesChecked,
                photoCount: photoCount,
                videoCount: videoCount,
                audioCount: audioCount,
                photoBytes: photoBytes,
                videoBytes: videoBytes,
                audioBytes: audioBytes,
                bytesChecked: bytesChecked,
                totalBytes: photoBytes + videoBytes + audioBytes,
                currentRelativePath: currentRelativePath,
                cameraLabelCounts: cameraLabelCounts
            ))
        }

        guard let enumerator = fileManager.enumerator(
            at: rootContext.canonicalSourceRootURL,
            includingPropertiesForKeys: Array(SourceScannerTraversal.resourceKeys),
            options: [],
            errorHandler: { url, error in
                errors.append(ScanErrorRecord(path: url.path, message: error.localizedDescription))
                return true
            }
        ) else {
            throw SourceScannerError.unreadableSourceRoot(sourceRoot.path)
        }

        let sidecarDiscovery = SourceScannerSidecarDiscovery(
            fileManager: fileManager,
            rootContext: rootContext,
            traversal: traversal
        )

        while true {
            let shouldContinue = try autoreleasepool { () throws -> Bool in
                guard let url = enumerator.nextObject() as? URL else {
                    return false
                }
                if shouldCancel() {
                    throw SourceScannerError.cancelled
                }
                do {
                    let resourceValues = try url.resourceValues(forKeys: SourceScannerTraversal.resourceKeys)
                    let traversalDecision = try traversal.evaluate(
                        url: url,
                        resourceValues: resourceValues,
                        rootContext: rootContext
                    )

                    switch traversalDecision {
                    case .skip:
                        return true
                    case .skipDirectory:
                        enumerator.skipDescendants()
                        return true
                    case let .skipSymbolicLink(relativePath):
                        // The enumerator does not follow symlinks, so the link target
                        // is never traversed. (We must not call skipDescendants() here:
                        // the enumerator does not treat the symlink as the current
                        // subdirectory, so it would skip the symlink's *parent*
                        // directory's remaining children.) Just record the skip.
                        traversal.recordSymbolicLinkSkippedWarning(
                            relativePath: relativePath,
                            warnings: &warnings
                        )
                        return true
                    case let .include(resolvedURL, relativePath):
                        guard resourceValues.isReadable != false else {
                            errors.append(ScanErrorRecord(path: url.path, message: "File is not readable"))
                            return true
                        }

                        filesChecked += 1
                        currentRelativePath = relativePath

                        let fileSize = resourceValues.fileSize.map(Int64.init)
                        if let fileSize {
                            bytesChecked += fileSize
                        }

                        guard let mediaType = traversal.detectMediaType(for: resolvedURL) else {
                            if let fileSize {
                                traversal.maybeRecordUnknownLargeSkippedFileWarning(
                                    relativePath: relativePath,
                                    fileSize: fileSize,
                                    warnings: &warnings
                                )
                            }
                            emitProgressIfNeeded()
                            return true
                        }

                        if mediaType == .audio {
                            let siblings = siblingURLs(forDirectory: resolvedURL.deletingLastPathComponent())
                            if traversal.hasVideoSiblingPairing(for: resolvedURL, siblingURLs: siblings) {
                                // Video-companion audio (e.g. a DJI Pocket 3 WAV):
                                // not a standalone candidate -- it will be picked
                                // up as a sidecar when its paired video is scanned.
                                emitProgressIfNeeded()
                                return true
                            }
                        }

                        guard let fileSize else {
                            errors.append(ScanErrorRecord(path: url.path, message: "Unable to read file size"))
                            emitProgressIfNeeded()
                            return true
                        }

                        let mtime = resourceValues.contentModificationDate ?? Date(timeIntervalSince1970: 0)
                        let creationDate = resourceValues.creationDate

                        // The forced-missing-capture-date test hook must never be
                        // shadowed by a cache entry resolved without it (preview
                        // scans never set it), so bypass the cache entirely for
                        // those paths -- both read and write.
                        let bypassMetadataCache = forcedMissingCaptureDateRelativePaths.contains(relativePath)
                        let fingerprint = CachedFileFingerprint(sizeBytes: fileSize, mtime: mtime)
                        let cachedSnapshot: CachedFileMetadataSnapshot? = bypassMetadataCache
                            ? nil
                            : metadataCache?.priorSnapshot(forPath: resolvedURL.path, fingerprint: fingerprint)
                                .flatMap { $0.isReusable(for: mediaType) ? $0 : nil }

                        let metadata: (photoMetadata: PhotoMetadata?, videoMetadata: VideoMetadata?, audioMetadata: AudioMetadata?)
                        if let cachedSnapshot {
                            metadata = (cachedSnapshot.photoMetadata, cachedSnapshot.videoMetadata, cachedSnapshot.audioMetadata)
                        } else {
                            let videoSiblings: [URL]? = mediaType == .video
                                ? siblingURLs(forDirectory: resolvedURL.deletingLastPathComponent())
                                : nil
                            metadata = metadataResolver.resolve(
                                mediaType: mediaType,
                                fileURL: resolvedURL,
                                relativePath: relativePath,
                                fallbackMtime: mtime,
                                mode: mode,
                                siblingURLs: videoSiblings
                            )
                        }
                        let sidecars = try sidecarDiscovery.discover(
                            for: resolvedURL,
                            siblingURLCache: &siblingURLCache
                        )

                        let candidate = MediaCandidate(
                            absolutePath: resolvedURL.path,
                            relativePath: relativePath,
                            mediaType: mediaType,
                            sizeBytes: fileSize,
                            mtime: mtime,
                            creationDate: creationDate,
                            photoMetadata: metadata.photoMetadata,
                            videoMetadata: metadata.videoMetadata,
                            audioMetadata: metadata.audioMetadata,
                            sidecars: sidecars
                        )
                        candidates.append(candidate)
                        if !bypassMetadataCache {
                            metadataCache?.record(
                                CachedFileMetadataSnapshot(
                                    fingerprint: fingerprint,
                                    photoMetadata: candidate.photoMetadata,
                                    videoMetadata: candidate.videoMetadata,
                                    audioMetadata: candidate.audioMetadata
                                ),
                                forPath: candidate.absolutePath
                            )
                        }
                        let cameraInference = cameraLabeler.infer(for: candidate)
                        cameraInferencesByPath[candidate.absolutePath] = cameraInference
                        cameraLabelCounts[cameraInference.cameraLabel, default: 0] += 1

                        switch mediaType {
                        case .photo:
                            photoCount += 1
                            photoBytes += fileSize
                        case .video:
                            videoCount += 1
                            videoBytes += fileSize
                        case .audio:
                            audioCount += 1
                            audioBytes += fileSize
                        }

                        if traversal.isInTypicalMediaLocation(relativePath: relativePath) {
                            filesInTypicalLocations += 1
                        }

                        let detectedMediaCount = photoCount + videoCount + audioCount
                        let reachedCandidateMilestone = detectedMediaCount == 1 || detectedMediaCount % 10 == 0
                        emitProgressIfNeeded(force: reachedCandidateMilestone)
                    }
                } catch let sourceError as SourceScannerError {
                    throw sourceError
                } catch {
                    errors.append(ScanErrorRecord(path: url.path, message: error.localizedDescription))
                }
                return true
            }
            if !shouldContinue {
                break
            }
        }

        if shouldCancel() {
            throw SourceScannerError.cancelled
        }

        candidates.sort { lhs, rhs in
            let leftKey = lhs.relativePath.lowercased()
            let rightKey = rhs.relativePath.lowercased()
            if leftKey != rightKey {
                return leftKey < rightKey
            }
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath < rhs.relativePath
            }
            return lhs.absolutePath < rhs.absolutePath
        }
        warnings.sort { lhs, rhs in
            let leftKey = lhs.path.lowercased()
            let rightKey = rhs.path.lowercased()
            if leftKey != rightKey {
                return leftKey < rightKey
            }
            return lhs.path < rhs.path
        }

        let orderedInferences = candidates.map { candidate in
            cameraInferencesByPath[candidate.absolutePath] ?? cameraLabeler.infer(for: candidate)
        }
        let cameraAssessment = CameraLabeler.assessment(from: orderedInferences)

        let summary = ScanSummary(
            candidates: candidates,
            photoCount: photoCount,
            videoCount: videoCount,
            audioCount: audioCount,
            photoBytes: photoBytes,
            videoBytes: videoBytes,
            audioBytes: audioBytes,
            filesInTypicalLocations: filesInTypicalLocations,
            filesOutsideTypicalLocations: candidates.count - filesInTypicalLocations,
            errors: errors,
            warnings: warnings,
            cameraAssessment: cameraAssessment
        )

        if !progressState.alreadyEmitted(forFilesChecked: filesChecked) {
            progress?(progressSnapshotCalculator.makeProgressSnapshot(
                itemCount: summary.candidates.count,
                filesChecked: filesChecked,
                photoCount: summary.photoCount,
                videoCount: summary.videoCount,
                audioCount: summary.audioCount,
                photoBytes: summary.photoBytes,
                videoBytes: summary.videoBytes,
                audioBytes: summary.audioBytes,
                bytesChecked: bytesChecked,
                totalBytes: summary.photoBytes + summary.videoBytes + summary.audioBytes,
                currentRelativePath: currentRelativePath,
                cameraLabelCounts: cameraLabelCounts,
                cameraAssessmentOverride: summary.cameraAssessment
            ))
        }

        return summary
    }
}
