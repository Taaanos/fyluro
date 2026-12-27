import Foundation

public struct DestinationPathPlanner: Sendable {
    private let mediaTypeDirectoryResolver: MediaTypeDirectoryResolver
    private let pathScheme: ImportPathScheme
    private let photoCompressionClassifier: PhotoCompressionClassifier

    public init(
        fileManager: FileManager = .default,
        pathScheme: ImportPathScheme = .default,
        photoCompressionClassifier: PhotoCompressionClassifier = PhotoCompressionClassifier()
    ) {
        mediaTypeDirectoryResolver = MediaTypeDirectoryResolver(fileManager: fileManager)
        self.pathScheme = pathScheme
        self.photoCompressionClassifier = photoCompressionClassifier
    }

    public struct SourceFile: Sendable {
        public let candidate: MediaCandidate
        public let cameraLabel: String
        public let sourceHash: String?
        public let photoCompressionBucketOverride: PhotoCompressionBucket?
        public let skipDuplicateCheck: Bool

        public init(
            candidate: MediaCandidate,
            cameraLabel: String,
            sourceHash: String? = nil,
            photoCompressionBucketOverride: PhotoCompressionBucket? = nil,
            skipDuplicateCheck: Bool = false
        ) {
            self.candidate = candidate
            self.cameraLabel = cameraLabel
            self.sourceHash = sourceHash
            self.photoCompressionBucketOverride = photoCompressionBucketOverride
            self.skipDuplicateCheck = skipDuplicateCheck
        }
    }

    public enum Disposition: String, Sendable {
        case stageAndCommit = "stage_and_commit"
        case duplicateNotCopied = "duplicate_not_copied"
    }

    public struct PlannedFile: Sendable {
        public let candidate: MediaCandidate
        public let cameraLabel: String
        public let sourceHash: String?
        public let finalPath: String
        public let stagingPath: String?
        public let disposition: Disposition
        public let collisionResolved: Bool
        public let collisionSuffix: Int?
        public let duplicateOfPath: String?
        public let photoCompressionBucket: PhotoCompressionBucket?
    }

    public struct Plan: Sendable {
        public let files: [PlannedFile]
        public let directoriesToCreate: [String]

        public var duplicatesSkipped: Int {
            files.filter { $0.disposition == .duplicateNotCopied }.count
        }

        public var conflictsRenamed: Int {
            files.filter(\.collisionResolved).count
        }
    }

    public struct BasePathTarget: Sendable {
        public let sourceFile: SourceFile
        public let cameraLabel: String
        public let directoryComponents: [String]
        public let finalDirectoryPath: String
        public let baseFinalPath: String
        public let photoCompressionBucket: PhotoCompressionBucket?
    }

    public func resolveBasePaths(
        destRoot: URL,
        files: [SourceFile],
        knownExistingLibraryPaths: [String] = []
    ) -> [BasePathTarget] {
        var mediaTypeFolderCache: [String: String] = [:]
        return files.map { file in
            resolveBasePathTarget(
                destRoot: destRoot,
                file: file,
                knownExistingLibraryPaths: knownExistingLibraryPaths,
                mediaTypeFolderCache: &mediaTypeFolderCache
            )
        }
    }

    public func plan(
        destRoot: URL,
        sessionID: String,
        files: [SourceFile],
        existingFinalFiles: [String: String?] = [:]
    ) -> Plan {
        // Keep already-existing library occupancy separate from same-batch occupancy
        // so uncommitted files from the current batch never mark each other as duplicates (I-2, ADR-012).
        var existingLibraryHashByPath: [String: String?] = [:]
        var existingLibraryPathByLookupKey: [String: String] = [:]
        for path in existingFinalFiles.keys.sorted() {
            let hash = existingFinalFiles[path] ?? nil
            let normalizedPath = normalizePath(path)
            let lookupKey = pathLookupKey(normalizedPath)
            if let existingPath = existingLibraryPathByLookupKey[lookupKey] {
                if existingLibraryHashByPath[existingPath] == nil || (existingLibraryHashByPath[existingPath] ?? nil) == nil,
                   let hash {
                    existingLibraryHashByPath[existingPath] = hash
                }
            } else {
                existingLibraryHashByPath[normalizedPath] = hash
                existingLibraryPathByLookupKey[lookupKey] = normalizedPath
            }
        }
        let knownExistingLibraryPaths = Array(existingLibraryHashByPath.keys)
        var inBatchPathByLookupKey: [String: String] = [:]
        var planned: [PlannedFile] = []
        var directories: Set<String> = []
        var mediaTypeFolderCache: [String: String] = [:]

        for file in files {
            let target = resolveBasePathTarget(
                destRoot: destRoot,
                file: file,
                knownExistingLibraryPaths: knownExistingLibraryPaths,
                mediaTypeFolderCache: &mediaTypeFolderCache
            )
            let resolved = resolveFinalPath(
                basePath: target.baseFinalPath,
                sourceHash: file.sourceHash,
                skipDuplicateCheck: file.skipDuplicateCheck,
                existingLibraryHashByPath: existingLibraryHashByPath,
                existingLibraryPathByLookupKey: existingLibraryPathByLookupKey,
                inBatchPathByLookupKey: inBatchPathByLookupKey
            )

            switch resolved.kind {
            case .duplicate:
                planned.append(PlannedFile(
                    candidate: file.candidate,
                    cameraLabel: target.cameraLabel,
                    sourceHash: file.sourceHash,
                    finalPath: resolved.path,
                    stagingPath: nil,
                    disposition: .duplicateNotCopied,
                    collisionResolved: false,
                    collisionSuffix: nil,
                    duplicateOfPath: resolved.path,
                    photoCompressionBucket: target.photoCompressionBucket
                ))
            case .commit:
                let stagingRoot = destRoot
                    .appendingPathComponent("_ingest_staging", isDirectory: true)
                    .appendingPathComponent(sessionID, isDirectory: true)
                let stagingDirURL = target.directoryComponents.reduce(stagingRoot) { partialURL, component in
                    partialURL.appendingPathComponent(component, isDirectory: true)
                }
                let stagingPath = stagingDirURL.appendingPathComponent(lastPathComponent(of: resolved.path), isDirectory: false).path

                inBatchPathByLookupKey[pathLookupKey(resolved.path)] = normalizePath(resolved.path)
                directories.insert(normalizePath(target.finalDirectoryPath))
                directories.insert(normalizePath(stagingDirURL.path))

                planned.append(PlannedFile(
                    candidate: file.candidate,
                    cameraLabel: target.cameraLabel,
                    sourceHash: file.sourceHash,
                    finalPath: resolved.path,
                    stagingPath: stagingPath,
                    disposition: .stageAndCommit,
                    collisionResolved: resolved.collisionSuffix != nil,
                    collisionSuffix: resolved.collisionSuffix,
                    duplicateOfPath: nil,
                    photoCompressionBucket: target.photoCompressionBucket
                ))
            }
        }

        return Plan(
            files: planned,
            directoriesToCreate: directories.sorted()
        )
    }

    private func resolveBasePathTarget(
        destRoot: URL,
        file: SourceFile,
        knownExistingLibraryPaths: [String],
        mediaTypeFolderCache: inout [String: String]
    ) -> BasePathTarget {
        let captureDate = captureDate(for: file.candidate)
        let captureDateTimeZone = captureDateTimeZone(for: file.candidate)
        let cameraLabel = sanitizeCameraLabel(file.cameraLabel)
        let filename = sourceFilename(for: file.candidate)
        let photoCompressionBucket = resolvedPhotoCompressionBucket(for: file)

        let renderContext = FolderTemplateRenderContext(
            captureDate: captureDate,
            captureDateTimeZone: captureDateTimeZone,
            cameraLabel: cameraLabel,
            mediaType: file.candidate.mediaType,
            photoCompressionBucket: photoCompressionBucket
        )
        let directoryComponents: [String]
        var localMediaTypeFolderCache = mediaTypeFolderCache
        if let rendered = try? pathScheme.template.renderDirectoryComponents(
            context: renderContext,
            resolveStandaloneMediaType: { parentComponents, mediaType in
                let parentURL = parentComponents.reduce(destRoot) { partialURL, component in
                    partialURL.appendingPathComponent(component, isDirectory: true)
                }
                // The resolved media-type folder for a given (parent, mediaType)
                // is invariant across files within one plan() call: the
                // filesystem isn't mutated here, and once a bucket's folder name
                // is established (canonical, or an existing on-disk casing) every
                // later file resolves to the same name. Memoize it to avoid a
                // per-file directory listing plus an O(N) knownFilePaths scan
                // (O(N^2) over a large card import).
                let mediaTypeFolderKey = "\(mediaType.rawValue)\u{0}\(parentURL.path)"
                if let cachedFolder = localMediaTypeFolderCache[mediaTypeFolderKey] {
                    return cachedFolder
                }
                let resolvedFolder = mediaTypeDirectoryResolver.directoryName(
                    for: mediaType,
                    parentDirectory: parentURL,
                    knownFilePaths: knownExistingLibraryPaths
                )
                localMediaTypeFolderCache[mediaTypeFolderKey] = resolvedFolder
                return resolvedFolder
            }
        ) {
            directoryComponents = rendered
        } else {
            // Defense-in-depth fallback (I-9): never place a file directly at <DEST>/<filename>.
            directoryComponents = [
                "_unsorted",
                fallbackLeafDirectoryName(for: file.candidate.mediaType),
            ]
        }
        mediaTypeFolderCache = localMediaTypeFolderCache

        let finalDirURL = directoryComponents.reduce(destRoot) { partialURL, component in
            partialURL.appendingPathComponent(component, isDirectory: true)
        }
        let baseFinalPath = finalDirURL.appendingPathComponent(filename, isDirectory: false).path
        return BasePathTarget(
            sourceFile: file,
            cameraLabel: cameraLabel,
            directoryComponents: directoryComponents,
            finalDirectoryPath: normalizePath(finalDirURL.path),
            baseFinalPath: normalizePath(baseFinalPath),
            photoCompressionBucket: photoCompressionBucket
        )
    }

    private enum ResolveKind {
        case commit
        case duplicate
    }

    private struct ResolvedFinalPath {
        let kind: ResolveKind
        let path: String
        let collisionSuffix: Int?
    }

    private func resolveFinalPath(
        basePath: String,
        sourceHash: String?,
        skipDuplicateCheck: Bool,
        existingLibraryHashByPath: [String: String?],
        existingLibraryPathByLookupKey: [String: String],
        inBatchPathByLookupKey: [String: String]
    ) -> ResolvedFinalPath {
        let normalizedBasePath = normalizePath(basePath)
        var currentSuffix: Int?

        while true {
            let candidatePath: String
            if let suffix = currentSuffix {
                candidatePath = normalizePath(pathByAppendingCollisionSuffix(basePath: normalizedBasePath, suffix: suffix))
            } else {
                candidatePath = normalizedBasePath
            }
            let lookupKey = pathLookupKey(candidatePath)

            if let existingPath = existingLibraryPathByLookupKey[lookupKey] {
                if !skipDuplicateCheck {
                    let existingHash = existingLibraryHashByPath[existingPath] ?? nil
                    if isDuplicate(sourceHash: sourceHash, existingHash: existingHash) {
                        return ResolvedFinalPath(kind: .duplicate, path: existingPath, collisionSuffix: nil)
                    }
                }
                currentSuffix = (currentSuffix ?? 0) + 1
                continue
            }

            if inBatchPathByLookupKey[lookupKey] != nil {
                // Never deduplicate against uncommitted files from the same batch (I-2).
                currentSuffix = (currentSuffix ?? 0) + 1
                continue
            }

            return ResolvedFinalPath(kind: .commit, path: candidatePath, collisionSuffix: currentSuffix)
        }
    }

    private func captureDate(for candidate: MediaCandidate) -> Date? {
        switch candidate.mediaType {
        case .photo:
            return candidate.photoMetadata?.captureDateTime
        case .video:
            return candidate.videoMetadata?.captureDateTime
        case .audio:
            return candidate.audioMetadata?.captureDateTime
        }
    }

    private func captureDateTimeZone(for candidate: MediaCandidate) -> TimeZone {
        // FilmModeOverride.captureDate is constructed at YYYY-MM-01 00:00:00 UTC.
        // Extract date tokens in UTC so negative-UTC timezones never shift day 01 to the prior month.
        if candidate.mediaType == .photo,
           candidate.photoMetadata?.captureDateSource == .filmModeOverride,
           let utc = TimeZone(secondsFromGMT: 0) {
            return utc
        }
        return .autoupdatingCurrent
    }

    private func fallbackLeafDirectoryName(for mediaType: MediaType) -> String {
        switch mediaType {
        case .photo:
            return "Photos"
        case .video:
            return "Videos"
        case .audio:
            return CameraLabeler.audioLabel
        }
    }

    private func sourceFilename(for candidate: MediaCandidate) -> String {
        let filename = lastPathComponent(of: candidate.relativePath)
        return filename.isEmpty ? "unknown-file" : filename
    }

    private func resolvedPhotoCompressionBucket(for file: SourceFile) -> PhotoCompressionBucket? {
        guard pathScheme.template.usesRawSplit, file.candidate.mediaType == .photo else {
            return nil
        }

        if let override = file.photoCompressionBucketOverride {
            return override
        }

        return photoCompressionClassifier.bucket(forRelativePath: file.candidate.relativePath)
    }

    private func pathByAppendingCollisionSuffix(basePath: String, suffix: Int) -> String {
        CollisionFilenameBuilder.pathByAppendingCollisionSuffix(basePath: basePath, suffix: suffix)
    }

    private func isDuplicate(sourceHash: String?, existingHash: String?) -> Bool {
        guard let sourceHash, let existingHash else {
            return false
        }
        return sourceHash == existingHash
    }

    private func sanitizeCameraLabel(_ label: String) -> String {
        var result = ""
        var previousWasSeparator = false

        for scalar in label.lowercased().unicodeScalars {
            guard scalar.isASCII else {
                continue
            }

            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                previousWasSeparator = false
                continue
            }

            if scalar == "-" {
                if !previousWasSeparator, !result.isEmpty {
                    result.append("-")
                    previousWasSeparator = true
                }
                continue
            }

            if !previousWasSeparator, !result.isEmpty {
                result.append("-")
                previousWasSeparator = true
            }
        }

        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "unknown-camera" : trimmed
    }

    private func lastPathComponent(of path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
    }

    private func pathLookupKey(_ path: String) -> String {
        normalizePath(path)
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
