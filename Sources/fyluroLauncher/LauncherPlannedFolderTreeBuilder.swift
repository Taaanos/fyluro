import CryptoKit
import Foundation
import FyluroCore

struct LauncherPlannedFolderTreeRow: Equatable, Identifiable, Sendable {
    enum FileOutcome: Equatable, Sendable {
        case new
        case renamed(suffix: Int)
        case duplicate

        var badgeText: String? {
            switch self {
            case .new:
                return nil
            case .renamed(let suffix):
                return "-\(suffix) rename"
            case .duplicate:
                return "Duplicate"
            }
        }
    }

    enum Kind: Equatable, Sendable {
        case folder(fileCount: Int, totalBytes: Int64, renamedCount: Int, duplicateCount: Int)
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
    let duplicateCount: Int
    let rows: [LauncherPlannedFolderTreeRow]
}

enum LauncherPlannedFolderTreeBuilder {
    static let maxFilesPerFolder = 8
    static let maxTotalFileRows = 60
    private static let hashChunkSize = 1_048_576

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

        // Pass 1 computes target leaf directories with no filesystem hashing.
        let initialPreparation = plannerService.plan(
            preparation: preparation,
            destRoot: destRoot,
            sessionID: "preview",
            existingFinalFiles: [:],
            sourceHashesByPath: [:],
            filmModeOverride: filmModeOverride
        )

        guard let initialPlan = initialPreparation.plan else {
            return LauncherPlannedFolderTree(
                totalFileCount: 0,
                totalBytes: 0,
                stageAndCommitCount: 0,
                renamedCount: 0,
                duplicateCount: 0,
                rows: []
            )
        }

        let resolvedPlan: DestinationPathPlanner.Plan
        if inspectDestination, !initialPlan.files.isEmpty, !Task.isCancelled {
            let collisions = inspectTargetLeafDirectories(
                for: initialPlan.files,
                filmModeActive: filmModeOverride != nil
            )
            if !collisions.existingFinalFiles.isEmpty && !Task.isCancelled {
                resolvedPlan = plannerService.plan(
                    preparation: preparation,
                    destRoot: destRoot,
                    sessionID: "preview",
                    existingFinalFiles: collisions.existingFinalFiles,
                    sourceHashesByPath: collisions.sourceHashesByPath,
                    filmModeOverride: filmModeOverride
                ).plan ?? initialPlan
            } else {
                resolvedPlan = initialPlan
            }
        } else {
            resolvedPlan = initialPlan
        }

        return makeTree(from: resolvedPlan, destRoot: destRoot)
    }

    private struct CollisionInspection {
        let existingFinalFiles: [String: String?]
        let sourceHashesByPath: [String: String]
    }

    private struct ExistingDirectoryEntry {
        let path: String
        let nameLowercased: String
        let sizeBytes: Int64
    }

    private static func inspectTargetLeafDirectories(
        for plannedFiles: [DestinationPathPlanner.PlannedFile],
        filmModeActive: Bool
    ) -> CollisionInspection {
        let fileManager = FileManager.default
        var directoryEntriesCache: [String: [ExistingDirectoryEntry]] = [:]
        var existingFinalFiles: [String: String?] = [:]
        var sourceHashesByPath: [String: String] = [:]
        var existingHashCache: [String: String?] = [:]

        for planned in plannedFiles {
            if Task.isCancelled {
                break
            }

            let leafURL = URL(fileURLWithPath: planned.finalPath, isDirectory: false)
                .deletingLastPathComponent()
                .standardizedFileURL
            let leafPath = leafURL.path

            let entries: [ExistingDirectoryEntry]
            if let cached = directoryEntriesCache[leafPath] {
                entries = cached
            } else {
                let loaded = listExistingRegularFiles(in: leafURL, fileManager: fileManager)
                directoryEntriesCache[leafPath] = loaded
                entries = loaded
            }

            guard !entries.isEmpty else {
                continue
            }

            let baseFilename = (planned.candidate.relativePath as NSString).lastPathComponent
            let matchingEntries = entries.filter { entry in
                matchesBaseOrSuffixedName(candidateLowercased: entry.nameLowercased, baseFilename: baseFilename)
            }
            guard !matchingEntries.isEmpty else {
                continue
            }

            // Film Mode photos rewrite embedded metadata after verification, so they never
            // classify as duplicates against existing library files (I-4).
            let skipDuplicateHash = filmModeActive && planned.candidate.mediaType == .photo

            for entry in matchingEntries {
                if Task.isCancelled {
                    break
                }
                if skipDuplicateHash || entry.sizeBytes != planned.candidate.sizeBytes {
                    if !existingFinalFiles.keys.contains(entry.path) {
                        existingFinalFiles.updateValue(nil, forKey: entry.path)
                    }
                    continue
                }

                let existingHash: String?
                if let cachedHash = existingHashCache[entry.path] {
                    existingHash = cachedHash
                } else {
                    let computed = sha256HexReadOnly(atPath: entry.path)
                    existingHashCache[entry.path] = computed
                    existingHash = computed
                }
                existingFinalFiles[entry.path] = existingHash

                if sourceHashesByPath[planned.candidate.absolutePath] == nil,
                   let sourceHash = sha256HexReadOnly(atPath: planned.candidate.absolutePath) {
                    sourceHashesByPath[planned.candidate.absolutePath] = sourceHash
                }
            }
        }

        return CollisionInspection(
            existingFinalFiles: existingFinalFiles,
            sourceHashesByPath: sourceHashesByPath
        )
    }

    private static func listExistingRegularFiles(
        in directoryURL: URL,
        fileManager: FileManager
    ) -> [ExistingDirectoryEntry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var entries: [ExistingDirectoryEntry] = []
        entries.reserveCapacity(urls.count)
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }
            let standardized = url.standardizedFileURL
            entries.append(ExistingDirectoryEntry(
                path: standardized.path,
                nameLowercased: standardized.lastPathComponent.folding(
                    options: [.caseInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")
                ),
                sizeBytes: Int64(values.fileSize ?? 0)
            ))
        }
        return entries
    }

    private static func matchesBaseOrSuffixedName(
        candidateLowercased: String,
        baseFilename: String
    ) -> Bool {
        let baseLowercased = baseFilename.folding(
            options: [.caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        if candidateLowercased == baseLowercased {
            return true
        }

        let baseNSString = baseLowercased as NSString
        let ext = baseNSString.pathExtension
        let stem = baseNSString.deletingPathExtension
        let candidateNSString = candidateLowercased as NSString
        let candidateExt = candidateNSString.pathExtension
        guard candidateExt == ext else {
            return false
        }
        let candidateStem = candidateNSString.deletingPathExtension
        guard candidateStem.hasPrefix(stem + "-") else {
            return false
        }
        let suffixPart = candidateStem.dropFirst(stem.count + 1)
        guard !suffixPart.isEmpty, suffixPart.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return false
        }
        return true
    }

    private static func sha256HexReadOnly(atPath path: String) -> String? {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        // Open strictly read-only so preview inspection never alters source or destination files (I-1, I-9).
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            if Task.isCancelled {
                return nil
            }
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: hashChunkSize)
            } catch {
                return nil
            }
            guard let chunk, !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func makeTree(
        from plan: DestinationPathPlanner.Plan,
        destRoot: URL
    ) -> LauncherPlannedFolderTree {
        let rootPath = destRoot.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let rootNode = TreeNode(name: "", path: "")

        var totalBytes: Int64 = 0
        var stageAndCommitCount = 0
        var renamedCount = 0
        var duplicateCount = 0

        for planned in plan.files {
            let normalized = URL(fileURLWithPath: planned.finalPath, isDirectory: false)
                .standardizedFileURL.path
            let relative = normalized.hasPrefix(prefix)
                ? String(normalized.dropFirst(prefix.count))
                : normalized
            let components = relative.split(separator: "/").map(String.init)
            guard !components.isEmpty else {
                continue
            }

            let sizeBytes = max(0, planned.candidate.sizeBytes)
            totalBytes += sizeBytes

            let outcome: LauncherPlannedFolderTreeRow.FileOutcome
            switch planned.disposition {
            case .duplicateNotCopied:
                duplicateCount += 1
                outcome = .duplicate
            case .stageAndCommit:
                stageAndCommitCount += 1
                if let suffix = planned.collisionSuffix {
                    renamedCount += 1
                    outcome = .renamed(suffix: suffix)
                } else {
                    outcome = .new
                }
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
            duplicateCount: duplicateCount,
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
        var duplicateCount = 0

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
                case .duplicate:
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
            case .duplicate:
                duplicateCount += 1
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
                        duplicateCount: child.duplicateCount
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
