import Foundation
import FyluroCore

public struct DestinationPreviewInspection: Equatable, Sendable {
    public let estimatedNewBytes: Int64
    public let estimatedExistingBytes: Int64
    public let estimatedExistingCount: Int
    public let nonMatchingOccupiedPaths: Set<String>
    public let sameSizeExistingPathsBySourcePath: [String: String]

    public init(
        estimatedNewBytes: Int64,
        estimatedExistingBytes: Int64,
        estimatedExistingCount: Int,
        nonMatchingOccupiedPaths: Set<String>,
        sameSizeExistingPathsBySourcePath: [String: String]
    ) {
        self.estimatedNewBytes = estimatedNewBytes
        self.estimatedExistingBytes = estimatedExistingBytes
        self.estimatedExistingCount = estimatedExistingCount
        self.nonMatchingOccupiedPaths = nonMatchingOccupiedPaths
        self.sameSizeExistingPathsBySourcePath = sameSizeExistingPathsBySourcePath
    }
}

public enum DestinationPreviewInspector {
    public static func inspect(
        preparation: IngestPreparation,
        destinationURL: URL,
        pathScheme: ImportPathScheme,
        useCameraCatalog: Bool,
        filmModeOverride: FilmModeOverride?,
        maxSuffixDepth: Int = 64
    ) -> DestinationPreviewInspection {
        inspect(
            preparation: preparation,
            destinationURL: destinationURL,
            pathScheme: pathScheme,
            useCameraCatalog: useCameraCatalog,
            filmModeOverride: filmModeOverride,
            maxSuffixDepth: maxSuffixDepth,
            fileOpenerHooks: .system
        )
    }

    static func inspect(
        preparation: IngestPreparation,
        destinationURL: URL,
        pathScheme: ImportPathScheme,
        useCameraCatalog: Bool,
        filmModeOverride: FilmModeOverride?,
        maxSuffixDepth: Int = 64,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks
    ) -> DestinationPreviewInspection {
        let cameraLabeler = CameraLabeler.forRun(usingUserCatalog: useCameraCatalog)
        let plannerService = IngestPreparationService(
            cameraLabeler: cameraLabeler,
            destinationPathPlanner: DestinationPathPlanner(pathScheme: pathScheme)
        )
        let baseTargets = plannerService.basePathTargets(
            preparation: preparation,
            destRoot: destinationURL,
            filmModeOverride: filmModeOverride
        )

        let fileOpener = SafeDestinationFileOpener(
            destinationRoot: destinationURL,
            hooks: fileOpenerHooks
        )
        let directoryCache = DirectoryFDLRUCache(capacity: 16)
        defer { directoryCache.closeAll() }

        var estimatedNewBytes: Int64 = 0
        var estimatedExistingBytes: Int64 = 0
        var estimatedExistingCount = 0
        var nonMatchingOccupiedPaths: Set<String> = []
        var sameSizeExistingPathsBySourcePath: [String: String] = [:]

        let effectiveMaxDepth = max(0, maxSuffixDepth)

        for target in baseTargets {
            if Task.isCancelled {
                break
            }

            let sizeBytes = max(0, target.sourceFile.candidate.sizeBytes)
            let directoryComponents: [String]
            let baseFilename: String
            do {
                (directoryComponents, baseFilename) = try fileOpener.relativePathComponents(for: target.baseFinalPath)
            } catch {
                estimatedNewBytes += sizeBytes
                continue
            }

            let directoryFD: Int32?
            do {
                directoryFD = try directoryCache.openDirectory(at: directoryComponents, using: fileOpener)
            } catch {
                // Missing/unreadable/symlink directory: fall back to counting as new without following links (I-9).
                estimatedNewBytes += sizeBytes
                continue
            }

            guard let directoryFD else {
                estimatedNewBytes += sizeBytes
                continue
            }

            let directoryURL = URL(fileURLWithPath: target.finalDirectoryPath, isDirectory: true)
            var resolved = false

            for suffix in 0...effectiveMaxDepth {
                if Task.isCancelled {
                    resolved = true
                    break
                }

                let candidateFilename = suffix == 0
                    ? baseFilename
                    : CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(to: baseFilename, suffix: suffix)
                let candidatePath = directoryURL
                    .appendingPathComponent(candidateFilename, isDirectory: false)
                    .path

                do {
                    // Pure fstatat(AT_SYMLINK_NOFOLLOW): never opens or reads file bytes during Setup preview (I-1, I-5).
                    switch try fileOpener.inspectEntry(named: candidateFilename, in: directoryFD) {
                    case .missing:
                        estimatedNewBytes += sizeBytes
                        resolved = true
                    case .nonRegular:
                        nonMatchingOccupiedPaths.insert(candidatePath)
                    case .regularFile(let identity):
                        if !target.sourceFile.skipDuplicateCheck && identity.sizeBytes == target.sourceFile.candidate.sizeBytes {
                            estimatedExistingBytes += sizeBytes
                            estimatedExistingCount += 1
                            sameSizeExistingPathsBySourcePath[target.sourceFile.candidate.absolutePath] = candidatePath
                            resolved = true
                        } else {
                            nonMatchingOccupiedPaths.insert(candidatePath)
                        }
                    }
                } catch {
                    // Never follow symlinks or trigger cloud-evicted (SF_DATALESS) downloads during preview.
                    nonMatchingOccupiedPaths.insert(candidatePath)
                }

                if resolved {
                    break
                }
            }

            if !resolved {
                estimatedNewBytes += sizeBytes
            }
        }

        return DestinationPreviewInspection(
            estimatedNewBytes: estimatedNewBytes,
            estimatedExistingBytes: estimatedExistingBytes,
            estimatedExistingCount: estimatedExistingCount,
            nonMatchingOccupiedPaths: nonMatchingOccupiedPaths,
            sameSizeExistingPathsBySourcePath: sameSizeExistingPathsBySourcePath
        )
    }
}
