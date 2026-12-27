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

    private static func makeTree(
        from plan: DestinationPathPlanner.Plan,
        destRoot: URL,
        sameSizeExistingPathsBySourcePath: [String: String]
    ) -> LauncherPlannedFolderTree {
        let rootPath = destRoot.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let rootNode = TreeNode(name: "", path: "")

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

            let normalized = URL(fileURLWithPath: effectivePath, isDirectory: false)
                .standardizedFileURL.path
            let relative = normalized.hasPrefix(prefix)
                ? String(normalized.dropFirst(prefix.count))
                : normalized
            let components = relative.split(separator: "/").map(String.init)
            guard !components.isEmpty else {
                continue
            }

            rootNode.insert(
                components: components,
                symbolName: symbolName(for: planned.candidate.mediaType),
                sizeBytes: sizeBytes,
                outcome: outcome
            )
        }

        var rows: [LauncherPlannedFolderTreeRow] = []
        var remainingFileBudget = maxTotalFileRows
        rootNode.flattenChildren(depth: 0, remainingFileBudget: &remainingFileBudget, into: &rows)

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

    private final class TreeNode {
        let name: String
        let path: String
        var folders: [String: TreeNode] = [:]
        var files: [FileEntry] = []
        var fileCount = 0
        var totalBytes: Int64 = 0
        var renamedCount = 0
        var existingMatchCount = 0

        struct FileEntry {
            let name: String
            let path: String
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

        init(name: String, path: String) {
            self.name = name
            self.path = path
        }

        func insert(
            components: [String],
            symbolName: String,
            sizeBytes: Int64,
            outcome: LauncherPlannedFolderTreeRow.FileOutcome
        ) {
            guard let head = components.first else {
                return
            }

            fileCount += 1
            totalBytes += sizeBytes
            switch outcome {
            case .renamed:
                renamedCount += 1
            case .existingFile:
                existingMatchCount += 1
            case .new:
                break
            }

            let nextPath = path.isEmpty ? head : "\(path)/\(head)"
            if components.count == 1 {
                files.append(FileEntry(
                    name: head,
                    path: nextPath,
                    symbolName: symbolName,
                    sizeBytes: sizeBytes,
                    outcome: outcome
                ))
                return
            }

            let child = folders[head] ?? TreeNode(name: head, path: nextPath)
            folders[head] = child
            child.insert(
                components: Array(components.dropFirst()),
                symbolName: symbolName,
                sizeBytes: sizeBytes,
                outcome: outcome
            )
        }

        func flattenChildren(
            depth: Int,
            remainingFileBudget: inout Int,
            into rows: inout [LauncherPlannedFolderTreeRow]
        ) {
            let sortedFolderKeys = folders.keys.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            for key in sortedFolderKeys {
                guard let child = folders[key] else { continue }
                rows.append(LauncherPlannedFolderTreeRow(
                    id: "dir:\(child.path)",
                    name: child.name,
                    depth: depth,
                    kind: .folder(
                        fileCount: child.fileCount,
                        totalBytes: child.totalBytes,
                        renamedCount: child.renamedCount,
                        existingMatchCount: child.existingMatchCount
                    )
                ))
                child.flattenChildren(
                    depth: depth + 1,
                    remainingFileBudget: &remainingFileBudget,
                    into: &rows
                )
            }

            guard !files.isEmpty else {
                return
            }

            let orderedFiles = files.sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority < rhs.priority
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            let allowedHere = max(0, min(maxFilesPerFolder, remainingFileBudget))
            let visibleFiles = orderedFiles.prefix(allowedHere)
            remainingFileBudget -= visibleFiles.count

            for file in visibleFiles {
                rows.append(LauncherPlannedFolderTreeRow(
                    id: "file:\(file.path)",
                    name: file.name,
                    depth: depth,
                    kind: .file(
                        symbolName: file.symbolName,
                        sizeBytes: file.sizeBytes,
                        outcome: file.outcome
                    )
                ))
            }

            let remaining = orderedFiles.count - visibleFiles.count
            if remaining > 0 {
                rows.append(LauncherPlannedFolderTreeRow(
                    id: "overflow:\(path)",
                    name: "",
                    depth: depth,
                    kind: .overflow(remainingCount: remaining)
                ))
            }
        }
    }
}
