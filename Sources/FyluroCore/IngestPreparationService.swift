import Foundation

public struct IngestPreparation: Sendable {
    public let scanSummary: ScanSummary
    public let cameraInferenceByPath: [String: CameraInference]
    public let plan: DestinationPathPlanner.Plan?
    let cameraEvidenceByPath: [String: CameraIdentityEvidence]

    public init(
        scanSummary: ScanSummary,
        cameraInferenceByPath: [String: CameraInference],
        plan: DestinationPathPlanner.Plan?
    ) {
        self.init(
            scanSummary: scanSummary,
            cameraInferenceByPath: cameraInferenceByPath,
            plan: plan,
            cameraEvidenceByPath: [:]
        )
    }

    init(
        scanSummary: ScanSummary,
        cameraInferenceByPath: [String: CameraInference],
        plan: DestinationPathPlanner.Plan?,
        cameraEvidenceByPath: [String: CameraIdentityEvidence]
    ) {
        self.scanSummary = scanSummary
        self.cameraInferenceByPath = cameraInferenceByPath
        self.plan = plan
        self.cameraEvidenceByPath = cameraEvidenceByPath
    }

    public func cameraInference(for candidate: MediaCandidate) -> CameraInference {
        cameraInferenceByPath[candidate.absolutePath] ?? CameraInference(
            cameraLabel: CameraLabeler.unknownLabel,
            make: nil,
            model: nil,
            serial: nil
        )
    }

    public func cameraEvidencePayload(for candidate: MediaCandidate) -> [String: Any] {
        if let evidence = cameraEvidenceByPath[candidate.absolutePath] {
            return evidence.receiptPayload()
        }

        let fallbackInference = cameraInference(for: candidate)
        return CameraIdentityResolver().resolveResolvedIdentity(
            make: fallbackInference.make,
            makeSource: fallbackInference.make == nil ? nil : .unresolved,
            makeSelectionRule: "inference_fallback",
            model: fallbackInference.model,
            modelSource: fallbackInference.model == nil ? nil : .unresolved,
            modelSelectionRule: "inference_fallback",
            serial: fallbackInference.serial,
            serialSource: fallbackInference.serial == nil ? nil : .unresolved,
            serialSelectionRule: "inference_fallback"
        ).evidence.receiptPayload()
    }

    public var cameraAssessment: CameraCardAssessment {
        CameraLabeler.assessment(from: scanSummary.candidates.map(cameraInference(for:)))
    }
}

public struct IngestPreparationService {
    private let sourceScanner: SourceScanner
    private let cameraLabeler: CameraLabeler
    private let destinationPathPlanner: DestinationPathPlanner

    public init(
        sourceScanner: SourceScanner = SourceScanner(),
        cameraLabeler: CameraLabeler = CameraLabeler(),
        destinationPathPlanner: DestinationPathPlanner = DestinationPathPlanner()
    ) {
        self.sourceScanner = sourceScanner
        self.cameraLabeler = cameraLabeler
        self.destinationPathPlanner = destinationPathPlanner
    }

    public func scan(
        sourceRoot: URL,
        mode: SourceScanMode = .deep,
        metadataCache: (any SourceScanMetadataCaching)? = nil,
        shouldCancel: () -> Bool = { false },
        progress: (@Sendable (ScanProgressSnapshot) -> Void)? = nil
    ) throws -> IngestPreparation {
        let summary = try sourceScanner.scan(
            sourceRoot: sourceRoot,
            mode: mode,
            metadataCache: metadataCache,
            shouldCancel: shouldCancel,
            progress: progress
        )
        var cameraInferenceByPath: [String: CameraInference] = [:]
        var cameraEvidenceByPath: [String: CameraIdentityEvidence] = [:]
        for candidate in summary.candidates {
            if shouldCancel() {
                throw SourceScannerError.cancelled
            }
            let inference = cameraLabeler.infer(for: candidate)
            cameraInferenceByPath[candidate.absolutePath] = inference

            if let evidence = cameraEvidence(for: candidate) {
                cameraEvidenceByPath[candidate.absolutePath] = evidence
                continue
            }

            let fallbackEvidence = CameraIdentityResolver().resolveResolvedIdentity(
                make: inference.make,
                makeSource: inference.make == nil ? nil : .unresolved,
                makeSelectionRule: "inference_fallback",
                model: inference.model,
                modelSource: inference.model == nil ? nil : .unresolved,
                modelSelectionRule: "inference_fallback",
                serial: inference.serial,
                serialSource: inference.serial == nil ? nil : .unresolved,
                serialSelectionRule: "inference_fallback"
            ).evidence
            cameraEvidenceByPath[candidate.absolutePath] = fallbackEvidence
        }

        return IngestPreparation(
            scanSummary: summary,
            cameraInferenceByPath: cameraInferenceByPath,
            plan: nil,
            cameraEvidenceByPath: cameraEvidenceByPath
        )
    }

    public func prepare(
        sourceRoot: URL,
        destRoot: URL,
        sessionID: String,
        metadataCache: (any SourceScanMetadataCaching)? = nil,
        shouldCancel: () -> Bool = { false },
        progress: (@Sendable (ScanProgressSnapshot) -> Void)? = nil,
        existingFinalFiles: [String: String?] = [:],
        filmModeOverride: FilmModeOverride? = nil
    ) throws -> IngestPreparation {
        let scanned = try scan(
            sourceRoot: sourceRoot,
            metadataCache: metadataCache,
            shouldCancel: shouldCancel,
            progress: progress
        )
        return plan(
            preparation: scanned,
            destRoot: destRoot,
            sessionID: sessionID,
            existingFinalFiles: existingFinalFiles,
            sourceHashesByPath: [:],
            filmModeOverride: filmModeOverride
        )
    }

    public func basePathTargets(
        preparation: IngestPreparation,
        destRoot: URL,
        filmModeOverride: FilmModeOverride? = nil
    ) -> [DestinationPathPlanner.BasePathTarget] {
        let built = buildPlannerInputs(
            preparation: preparation,
            sourceHashesByPath: [:],
            filmModeOverride: filmModeOverride
        )
        return destinationPathPlanner.resolveBasePaths(
            destRoot: destRoot,
            files: built.plannerInputs
        )
    }

    public func plan(
        preparation: IngestPreparation,
        destRoot: URL,
        sessionID: String,
        existingFinalFiles: [String: String?] = [:],
        sourceHashesByPath: [String: String] = [:],
        filmModeOverride: FilmModeOverride? = nil
    ) -> IngestPreparation {
        let built = buildPlannerInputs(
            preparation: preparation,
            sourceHashesByPath: sourceHashesByPath,
            filmModeOverride: filmModeOverride
        )

        let plan = destinationPathPlanner.plan(
            destRoot: destRoot,
            sessionID: sessionID,
            files: built.plannerInputs,
            existingFinalFiles: existingFinalFiles
        )

        return IngestPreparation(
            scanSummary: built.scanned.scanSummary,
            cameraInferenceByPath: built.cameraInferenceByPath,
            plan: plan,
            cameraEvidenceByPath: built.cameraEvidenceByPath
        )
    }

    private func buildPlannerInputs(
        preparation: IngestPreparation,
        sourceHashesByPath: [String: String],
        filmModeOverride: FilmModeOverride?
    ) -> (
        scanned: IngestPreparation,
        plannerInputs: [DestinationPathPlanner.SourceFile],
        cameraInferenceByPath: [String: CameraInference],
        cameraEvidenceByPath: [String: CameraIdentityEvidence]
    ) {
        let scanned: IngestPreparation
        if let filmModeOverride {
            scanned = applyingFilmModeOverride(filmModeOverride, to: preparation)
        } else {
            scanned = preparation
        }
        let photoCompressionClassifier = PhotoCompressionClassifier()
        var photoCompressionBucketsByMediaPath: [String: PhotoCompressionBucket] = [:]
        for candidate in scanned.scanSummary.candidates where candidate.mediaType == .photo {
            photoCompressionBucketsByMediaPath[candidate.absolutePath] = photoCompressionClassifier.bucket(for: candidate)
        }
        var cameraInferenceByPath = scanned.cameraInferenceByPath
        var cameraEvidenceByPath = scanned.cameraEvidenceByPath
        let filmModeActive = filmModeOverride != nil
        var plannerInputs = scanned.scanSummary.candidates.map { candidate in
            DestinationPathPlanner.SourceFile(
                candidate: candidate,
                cameraLabel: scanned.cameraInference(for: candidate).cameraLabel,
                sourceHash: sourceHashesByPath[candidate.absolutePath],
                photoCompressionBucketOverride: photoCompressionBucketsByMediaPath[candidate.absolutePath],
                skipDuplicateCheck: FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: filmModeActive,
                    candidate: candidate
                )
            )
        }
        var sidecarPathsSeen: Set<String> = []

        for candidate in scanned.scanSummary.candidates {
            let inference = scanned.cameraInference(for: candidate)
            for sidecar in candidate.sidecars {
                guard sidecarPathsSeen.insert(sidecar.absolutePath).inserted else {
                    continue
                }

                let sidecarCandidate = MediaCandidate(
                    absolutePath: sidecar.absolutePath,
                    relativePath: sidecar.relativePath,
                    mediaType: candidate.mediaType,
                    sizeBytes: sidecar.sizeBytes,
                    mtime: sidecar.mtime,
                    creationDate: sidecar.creationDate,
                    photoMetadata: candidate.mediaType == .photo ? candidate.photoMetadata : nil,
                    videoMetadata: candidate.mediaType == .video ? candidate.videoMetadata : nil,
                    audioMetadata: candidate.mediaType == .audio ? candidate.audioMetadata : nil,
                    sidecars: []
                )

                plannerInputs.append(DestinationPathPlanner.SourceFile(
                    candidate: sidecarCandidate,
                    cameraLabel: inference.cameraLabel,
                    sourceHash: sourceHashesByPath[sidecar.absolutePath],
                    photoCompressionBucketOverride: photoCompressionBucketsByMediaPath[candidate.absolutePath],
                    skipDuplicateCheck: FilmModeEligibility.shouldBypassDuplicateCheck(
                        filmModeActive: filmModeActive,
                        candidate: sidecarCandidate
                    )
                ))
                cameraInferenceByPath[sidecar.absolutePath] = inference
                if let evidence = scanned.cameraEvidenceByPath[candidate.absolutePath] {
                    cameraEvidenceByPath[sidecar.absolutePath] = evidence
                }
            }
        }

        plannerInputs.sort { lhs, rhs in
            let leftKey = lhs.candidate.relativePath.lowercased()
            let rightKey = rhs.candidate.relativePath.lowercased()
            if leftKey != rightKey {
                return leftKey < rightKey
            }
            if lhs.candidate.relativePath != rhs.candidate.relativePath {
                return lhs.candidate.relativePath < rhs.candidate.relativePath
            }
            return lhs.candidate.absolutePath < rhs.candidate.absolutePath
        }

        return (
            scanned: scanned,
            plannerInputs: plannerInputs,
            cameraInferenceByPath: cameraInferenceByPath,
            cameraEvidenceByPath: cameraEvidenceByPath
        )
    }

    private func cameraEvidence(for candidate: MediaCandidate) -> CameraIdentityEvidence? {
        if let photoEvidence = candidate.photoMetadata?.cameraEvidence {
            return photoEvidence
        }
        if let videoEvidence = candidate.videoMetadata?.cameraEvidence {
            return videoEvidence
        }
        return nil
    }

    private func applyingFilmModeOverride(
        _ override: FilmModeOverride,
        to preparation: IngestPreparation
    ) -> IngestPreparation {
        let overriddenPhotoMetadata = PhotoMetadata(
            captureDateTime: override.captureDate,
            captureDateSource: .filmModeOverride,
            cameraMake: nil,
            cameraModel: override.camera,
            cameraSerial: nil
        )

        let overriddenCandidates = preparation.scanSummary.candidates.map { candidate -> MediaCandidate in
            guard candidate.mediaType == .photo else {
                return candidate
            }
            return MediaCandidate(
                absolutePath: candidate.absolutePath,
                relativePath: candidate.relativePath,
                mediaType: candidate.mediaType,
                sizeBytes: candidate.sizeBytes,
                mtime: candidate.mtime,
                creationDate: candidate.creationDate,
                photoMetadata: overriddenPhotoMetadata,
                videoMetadata: candidate.videoMetadata,
                sidecars: candidate.sidecars
            )
        }

        let overriddenSummary = ScanSummary(
            candidates: overriddenCandidates,
            photoCount: preparation.scanSummary.photoCount,
            videoCount: preparation.scanSummary.videoCount,
            audioCount: preparation.scanSummary.audioCount,
            photoBytes: preparation.scanSummary.photoBytes,
            videoBytes: preparation.scanSummary.videoBytes,
            audioBytes: preparation.scanSummary.audioBytes,
            filesInTypicalLocations: preparation.scanSummary.filesInTypicalLocations,
            filesOutsideTypicalLocations: preparation.scanSummary.filesOutsideTypicalLocations,
            errors: preparation.scanSummary.errors,
            warnings: preparation.scanSummary.warnings
        )

        var overriddenInferenceByPath = preparation.cameraInferenceByPath
        var overriddenEvidenceByPath = preparation.cameraEvidenceByPath
        for candidate in overriddenCandidates where candidate.mediaType == .photo {
            overriddenInferenceByPath[candidate.absolutePath] = cameraLabeler.infer(for: candidate)
            overriddenEvidenceByPath.removeValue(forKey: candidate.absolutePath)
        }

        return IngestPreparation(
            scanSummary: overriddenSummary,
            cameraInferenceByPath: overriddenInferenceByPath,
            plan: nil,
            cameraEvidenceByPath: overriddenEvidenceByPath
        )
    }
}
