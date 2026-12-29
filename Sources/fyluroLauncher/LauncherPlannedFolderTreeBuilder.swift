import Foundation
import FyluroCore
import FyluroEngine

struct LauncherPlannedFolderTreeRow: Equatable, Identifiable, Sendable {
    enum FileOutcome: Equatable, Sendable {
        case new
        case renamed(suffix: Int)
        case existingFile

        var badgeText: String? {
            switch self {
            case .new:
                return nil
            case .renamed(let suffix):
                return "-\(suffix) rename"
            case .existingFile:
                return "Existing"
            }
        }
    }

    enum Kind: Equatable, Sendable {
        case folder(fileCount: Int, totalBytes: Int64, renamedCount: Int, existingMatchCount: Int)
        case file(symbolName: String, sizeBytes: Int64, outcome: FileOutcome)
        case overflow(remainingCount: Int)
    }

    let id: String
    let name: String
    let depth: Int
    let kind: Kind
}

struct LauncherPlannedFolderTree: Equatable, Sendable {
    let totalFileCount: Int
    let totalBytes: Int64
    let stageAndCommitCount: Int
    let renamedCount: Int
    let existingMatchCount: Int
    let rows: [LauncherPlannedFolderTreeRow]
}

enum LauncherPlannedFolderTreeBuilder {
    static let maxFilesPerFolder = 8
    static let maxTotalFileRows = 60

    static func build(
        preparation: IngestPreparation,
        destinationPath: String,
        pathScheme: ImportPathScheme,
        useCameraCatalog: Bool,
        filmModeOverride: FilmModeOverride?
    ) -> LauncherPlannedFolderTree {
        let trimmedDestination = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let inspectDestination = LauncherPathValidation.isValidDestinationPath(trimmedDestination)
        let destRoot = inspectDestination
            ? URL(fileURLWithPath: trimmedDestination, isDirectory: true)
            : LauncherPathPreviewTreeBuilder.previewRoot

        let cameraLabeler = CameraLabeler.forRun(usingUserCatalog: useCameraCatalog)
        let plannerService = IngestPreparationService(
            cameraLabeler: cameraLabeler,
            destinationPathPlanner: DestinationPathPlanner(pathScheme: pathScheme)
        )

        let existingFinalFiles: [String: String?]
        let sameSizeExistingPathsBySourcePath: [String: String]
        if inspectDestination && !Task.isCancelled {
            // Setup preview uses stat-only inspection (no hashing) and never feeds into IngestSession (I-5, I-10).
            let inspection = DestinationPreviewInspector.inspect(
                preparation: preparation,
                destinationURL: destRoot,
                pathScheme: pathScheme,
                useCameraCatalog: useCameraCatalog,
                filmModeOverride: filmModeOverride
            )
            var occupied: [String: String?] = [:]
            occupied.reserveCapacity(inspection.nonMatchingOccupiedPaths.count)
            for path in inspection.nonMatchingOccupiedPaths {
                occupied.updateValue(nil, forKey: path)
            }
            existingFinalFiles = occupied
            sameSizeExistingPathsBySourcePath = inspection.sameSizeExistingPathsBySourcePath
        } else {
            existingFinalFiles = [:]
            sameSizeExistingPathsBySourcePath = [:]
        }

        let resolvedPreparation = plannerService.plan(
            preparation: preparation,
            destRoot: destRoot,
            sessionID: "preview",
            existingFinalFiles: existingFinalFiles,
            sourceHashesByPath: [:],
            filmModeOverride: filmModeOverride
        )

        guard let resolvedPlan = resolvedPreparation.plan else {
            return LauncherPlannedFolderTree(
                totalFileCount: 0,
                totalBytes: 0,
                stageAndCommitCount: 0,
                renamedCount: 0,
                existingMatchCount: 0,
                rows: []
            )
        }

        return makeTree(
            from: resolvedPlan,
            destRoot: destRoot,
            sameSizeExistingPathsBySourcePath: sameSizeExistingPathsBySourcePath
        )
    }

    private struct FolderSummary {
        var fileCount = 0
        var totalBytes: Int64 = 0
        var renamedCount = 0
        var existingMatchCount = 0
    }

    private struct FilePayload {
        let symbolName: String
        let sizeBytes: Int64
        let outcome: LauncherPlannedFolderTreeRow.FileOutcome

        var priority: Int {
            switch outcome {
            case .renamed:
                return 0
            case .existingFile:
                return 1
            case .new:
                return 2
            }
        }
    }

    private static func makeTree(
        from plan: DestinationPathPlanner.Plan,
        destRoot: URL,
        sameSizeExistingPathsBySourcePath: [String: String]
    ) -> LauncherPlannedFolderTree {
        let tree = PathTreeBuilder<FolderSummary, FilePayload>(
            initialSummary: { FolderSummary() },
            accumulate: { summary, payload in
                summary.fileCount += 1
                summary.totalBytes += payload.sizeBytes
                switch payload.outcome {
                case .renamed:
                    summary.renamedCount += 1
                case .existingFile:
                    summary.existingMatchCount += 1
                case .new:
                    break
                }
            }
        )

        var totalBytes: Int64 = 0
        var stageAndCommitCount = 0
        var renamedCount = 0
        var existingMatchCount = 0

        for planned in plan.files {
            let sizeBytes = max(0, planned.candidate.sizeBytes)
            totalBytes += sizeBytes

            let effectivePath: String
            let outcome: LauncherPlannedFolderTreeRow.FileOutcome
            if let matchedPath = sameSizeExistingPathsBySourcePath[planned.candidate.absolutePath] {
                effectivePath = matchedPath
                existingMatchCount += 1
                outcome = .existingFile
            } else if let suffix = planned.collisionSuffix {
                effectivePath = planned.finalPath
                stageAndCommitCount += 1
                renamedCount += 1
                outcome = .renamed(suffix: suffix)
            } else {
                effectivePath = planned.finalPath
                stageAndCommitCount += 1
                outcome = .new
            }

            let components = PathTreeBuilder<FolderSummary, FilePayload>
                .relativePathComponents(for: effectivePath, under: destRoot)
            guard !components.isEmpty else {
                continue
            }

            tree.insert(
                components: components,
                payload: FilePayload(
                    symbolName: symbolName(for: planned.candidate.mediaType),
                    sizeBytes: sizeBytes,
                    outcome: outcome
                )
            )
        }

        let rows = tree.flatten(
            fileOrder: { lhs, rhs in
                if lhs.payload.priority != rhs.payload.priority {
                    return lhs.payload.priority < rhs.payload.priority
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            },
            maxFilesPerFolder: maxFilesPerFolder,
            maxTotalFiles: maxTotalFileRows,
            makeFolderRow: { folder, depth in
                LauncherPlannedFolderTreeRow(
                    id: "dir:\(folder.path)",
                    name: folder.name,
                    depth: depth,
                    kind: .folder(
                        fileCount: folder.summary.fileCount,
                        totalBytes: folder.summary.totalBytes,
                        renamedCount: folder.summary.renamedCount,
                        existingMatchCount: folder.summary.existingMatchCount
                    )
                )
            },
            makeFileRow: { leaf, depth in
                LauncherPlannedFolderTreeRow(
                    id: "file:\(leaf.path)",
                    name: leaf.name,
                    depth: depth,
                    kind: .file(
                        symbolName: leaf.payload.symbolName,
                        sizeBytes: leaf.payload.sizeBytes,
                        outcome: leaf.payload.outcome
                    )
                )
            },
            makeOverflowRow: { folderPath, depth, remainingCount in
                LauncherPlannedFolderTreeRow(
                    id: "overflow:\(folderPath)",
                    name: "",
                    depth: depth,
                    kind: .overflow(remainingCount: remainingCount)
                )
            }
        )

        return LauncherPlannedFolderTree(
            totalFileCount: plan.files.count,
            totalBytes: totalBytes,
            stageAndCommitCount: stageAndCommitCount,
            renamedCount: renamedCount,
            existingMatchCount: existingMatchCount,
            rows: rows
        )
    }

    private static func symbolName(for mediaType: MediaType) -> String {
        switch mediaType {
        case .photo:
            return "photo"
        case .video:
            return "video"
        case .audio:
            return "waveform"
        }
    }
}
