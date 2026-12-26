import Foundation

public enum PathChronologicalLayout: String, CaseIterable, Sendable {
    case yearYearMonthCompact = "YYYY/YYYYMM"
    case yearMonthNested = "YYYY/MM"
    case yearOnly = "YYYY"

    public static func parseCLIValue(_ value: String) -> PathChronologicalLayout? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        return Self.allCases.first { candidate in
            candidate.rawValue.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }
}

public enum PhotoCompressionBucket: String, CaseIterable, Sendable {
    case raw = "RAW"
    case nonRaw = "Non-RAW"
}

public struct PhotoCompressionClassifier: Sendable {
    public init() {}

    // Must stay in sync with SourceScannerTraversal.photoExtensions'
    // RAW subset (see that file's comment) -- this list only classifies an
    // already-ingested photo's destination bucket, it doesn't gate ingestion.
    public static let rawExtensions: Set<String> = [
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "sr2", "srf", "orf", "ori", "raf", "rw2",
        "srw", "pef", "x3f", "iiq", "gpr", "mrw", "3fr", "fff", "mos", "mef", "dcr", "kdc",
        "k25", "erf", "rwl",
    ]

    public func bucket(for candidate: MediaCandidate) -> PhotoCompressionBucket {
        bucket(forRelativePath: candidate.relativePath)
    }

    public func bucket(forRelativePath relativePath: String) -> PhotoCompressionBucket {
        let ext = (relativePath as NSString).pathExtension.lowercased()
        return Self.rawExtensions.contains(ext) ? .raw : .nonRaw
    }
}

public struct ImportPathScheme: Equatable, Sendable {
    public let template: FolderTemplate

    public var v1Components: FolderTemplate.V1Components? {
        template.v1Components
    }

    public var usesCustomTemplate: Bool {
        template.usesCustomTemplate
    }

    public var chronologicalLayout: PathChronologicalLayout? {
        template.v1Components?.chronologicalLayout
    }

    public var includeCameraFolder: Bool {
        template.usesCameraModel
    }

    public var splitPhotoCompression: Bool {
        template.usesRawSplit
    }

    public var usesDayToken: Bool {
        template.usesDayToken
    }

    public var hasStandaloneMediaTypeSegment: Bool {
        template.hasStandaloneMediaTypeSegment
    }

    public static let `default` = ImportPathScheme(
        chronologicalLayout: .yearYearMonthCompact,
        includeCameraFolder: true,
        splitPhotoCompression: false
    )

    public static let allV1Schemes: [ImportPathScheme] = FolderTemplate.allV1Templates.map(ImportPathScheme.init(template:))

    public static func parseReceiptPathSchemeString(_ raw: String) -> ImportPathScheme? {
        FolderTemplate.parseReceiptPathSchemeString(raw).map(ImportPathScheme.init(template:))
    }

    public static func schemesMatch(_ lhsRaw: String, _ rhsRaw: String) -> Bool {
        if let lhs = FolderTemplate.parseReceiptPathSchemeString(lhsRaw),
           let rhs = FolderTemplate.parseReceiptPathSchemeString(rhsRaw) {
            return lhs == rhs
        }
        return lhsRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            == rhsRaw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(template: FolderTemplate) {
        self.template = template
    }

    public init(
        chronologicalLayout: PathChronologicalLayout,
        includeCameraFolder: Bool,
        splitPhotoCompression: Bool
    ) {
        self.template = FolderTemplate.fromV1(
            chronologicalLayout: chronologicalLayout,
            includeCameraFolder: includeCameraFolder,
            splitPhotoCompression: splitPhotoCompression
        )
    }

    public var receiptPathSchemeString: String {
        template.receiptPathSchemeString
    }

    public var displayLabel: String {
        template.displayLabel
    }

    /// Returns CLI flags that reconstruct this scheme for v1 schemes, or `nil` for app-only custom templates.
    public var cliMatchingArguments: [String]? {
        guard let v1 = template.v1Components else {
            return nil
        }

        var arguments: [String] = []
        if v1.chronologicalLayout != .yearYearMonthCompact {
            arguments.append("--path-chronological")
            arguments.append(v1.chronologicalLayout.rawValue)
        }
        if !v1.includeCameraFolder {
            arguments.append("--path-no-camera")
        }
        if v1.splitPhotoCompression {
            arguments.append("--path-split-raw")
        }
        return arguments
    }

    public func pathPrefixComponents(captureDate: Date?, cameraLabel: String) -> [String] {
        var components = chronologicalComponents(for: captureDate)
        if includeCameraFolder {
            components.append(cameraLabel)
        }
        return components
    }

    /// Audio's v1 flat-bucket path: `<chronological>/audio/<filename>`,
    /// unconditionally -- unlike Photos/Videos, this ignores
    /// `includeCameraFolder` and never appends a media-type subfolder (see
    /// ROL-6 Section 4 "Audio (v1 exception)").
    public func audioPathPrefixComponents(captureDate: Date?) -> [String] {
        if let components = try? template.renderDirectoryComponents(
            context: FolderTemplateRenderContext(
                captureDate: captureDate,
                cameraLabel: CameraLabeler.audioLabel,
                mediaType: .audio,
                photoCompressionBucket: nil
            )
        ) {
            return components
        }
        return ["_unsorted", CameraLabeler.audioLabel]
    }

    public func compressionDirectoryName(
        mediaType: MediaType,
        photoCompressionBucket: PhotoCompressionBucket?
    ) -> String? {
        guard splitPhotoCompression, mediaType == .photo else {
            return nil
        }

        return (photoCompressionBucket ?? .nonRaw).rawValue
    }

    private func chronologicalComponents(for captureDate: Date?) -> [String] {
        guard let captureDate else {
            return ["_unsorted"]
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let components = calendar.dateComponents([.year, .month], from: captureDate)

        guard let year = components.year, let month = components.month else {
            return ["_unsorted"]
        }

        switch chronologicalLayout ?? .yearYearMonthCompact {
        case .yearYearMonthCompact:
            return [
                String(year),
                String(format: "%04d%02d", year, month),
            ]
        case .yearMonthNested:
            return [
                String(year),
                String(format: "%02d", month),
            ]
        case .yearOnly:
            return [
                String(year),
            ]
        }
    }
}
