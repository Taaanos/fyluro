import Foundation

public enum FolderTemplateToken: String, CaseIterable, Equatable, Hashable, Codable, Sendable {
    case year = "YYYY"
    case month = "MM"
    case day = "DD"
    case yearMonthCompact = "YYYYMM"
    case yearMonthDayCompact = "YYYYMMDD"
    case cameraModel = "camera_model"
    case mediaType = "media_type"
    case rawSplit = "raw_split"

    public enum Family: String, Equatable, Hashable, Sendable {
        case date
        case identity
        case media
        case compression
    }

    public var family: Family {
        switch self {
        case .year, .month, .day, .yearMonthCompact, .yearMonthDayCompact:
            return .date
        case .cameraModel:
            return .identity
        case .mediaType:
            return .media
        case .rawSplit:
            return .compression
        }
    }

    public var representsDate: Bool {
        family == .date
    }

    public var usesDayToken: Bool {
        switch self {
        case .day, .yearMonthDayCompact:
            return true
        case .year, .month, .yearMonthCompact, .cameraModel, .mediaType, .rawSplit:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .year:
            return "YYYY"
        case .month:
            return "MM"
        case .day:
            return "DD"
        case .yearMonthCompact:
            return "YYYYMM"
        case .yearMonthDayCompact:
            return "YYYYMMDD"
        case .cameraModel:
            return "Camera"
        case .mediaType:
            return "Photos/Videos"
        case .rawSplit:
            return "RAW/Non-RAW"
        }
    }
}

public enum FolderTemplateSeparator: String, CaseIterable, Equatable, Hashable, Codable, Sendable {
    case hyphen = "-"
    case underscore = "_"
}

public struct FolderTemplateSegment: Equatable, Hashable, Sendable {
    public struct Continuation: Equatable, Hashable, Sendable {
        public let separator: FolderTemplateSeparator
        public let token: FolderTemplateToken

        public init(separator: FolderTemplateSeparator, token: FolderTemplateToken) {
            self.separator = separator
            self.token = token
        }
    }

    public let firstToken: FolderTemplateToken
    public let continuations: [Continuation]

    public init(single token: FolderTemplateToken) {
        self.firstToken = token
        self.continuations = []
    }

    public init(firstToken: FolderTemplateToken, continuations: [Continuation] = []) {
        self.firstToken = firstToken
        self.continuations = continuations
    }

    public var tokens: [FolderTemplateToken] {
        [firstToken] + continuations.map(\.token)
    }

    public var representsStandaloneMediaType: Bool {
        continuations.isEmpty && firstToken == .mediaType
    }

    public var canonicalString: String {
        var result = "{\(firstToken.rawValue)}"
        for continuation in continuations {
            result += "\(continuation.separator.rawValue){\(continuation.token.rawValue)}"
        }
        return result
    }

    public var displayLabel: String {
        var result = firstToken.displayName
        for continuation in continuations {
            result += "\(continuation.separator.rawValue)\(continuation.token.displayName)"
        }
        return result
    }
}

public enum FolderTemplateValidationError: Error, Equatable, LocalizedError, Sendable {
    case invalidSegmentCount(Int)
    case invalidTokenCountInSegment(segmentIndex: Int, count: Int)
    case missingDateToken
    case duplicateNonDateToken(FolderTemplateToken)
    case duplicateTokenInSameSegment(segmentIndex: Int, token: FolderTemplateToken)
    case invalidSyntax(String)
    case unknownToken(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSegmentCount(let count):
            return "Folder template must contain between 1 and 8 segments (found \(count))."
        case .invalidTokenCountInSegment(let segmentIndex, let count):
            return "Segment \(segmentIndex + 1) must contain between 1 and 6 tokens (found \(count))."
        case .missingDateToken:
            return "Folder template must include at least one capture-date token (YYYY, MM, DD, YYYYMM, or YYYYMMDD)."
        case .duplicateNonDateToken(let token):
            return "Token {\(token.rawValue)} can appear only once in a folder template."
        case .duplicateTokenInSameSegment(let segmentIndex, let token):
            return "Token {\(token.rawValue)} cannot repeat inside segment \(segmentIndex + 1)."
        case .invalidSyntax(let detail):
            return "Invalid folder template syntax: \(detail)"
        case .unknownToken(let raw):
            return "Unknown folder template token: {\(raw)}."
        }
    }
}

public enum FolderTemplateRenderError: Error, Equatable, LocalizedError, Sendable {
    case reservedTopLevelComponent(String)
    case emptyRenderedDirectoryPath
    case invalidComponent(String)

    public var errorDescription: String? {
        switch self {
        case .reservedTopLevelComponent(let name):
            return "Rendered top-level folder name is reserved: \(name)."
        case .emptyRenderedDirectoryPath:
            return "Folder template produced an empty directory path."
        case .invalidComponent(let detail):
            return "Rendered folder component is invalid: \(detail)"
        }
    }
}

public struct FolderTemplateRenderContext: Equatable, Sendable {
    public let captureDate: Date?
    public let captureDateTimeZone: TimeZone
    public let cameraLabel: String
    public let mediaType: MediaType
    public let photoCompressionBucket: PhotoCompressionBucket?

    public init(
        captureDate: Date?,
        captureDateTimeZone: TimeZone = .autoupdatingCurrent,
        cameraLabel: String,
        mediaType: MediaType,
        photoCompressionBucket: PhotoCompressionBucket?
    ) {
        self.captureDate = captureDate
        self.captureDateTimeZone = captureDateTimeZone
        self.cameraLabel = cameraLabel
        self.mediaType = mediaType
        self.photoCompressionBucket = photoCompressionBucket
    }
}

public struct FolderTemplate: Equatable, Hashable, Sendable {
    public struct V1Components: Equatable, Hashable, Sendable {
        public let chronologicalLayout: PathChronologicalLayout
        public let includeCameraFolder: Bool
        public let splitPhotoCompression: Bool

        public init(
            chronologicalLayout: PathChronologicalLayout,
            includeCameraFolder: Bool,
            splitPhotoCompression: Bool
        ) {
            self.chronologicalLayout = chronologicalLayout
            self.includeCameraFolder = includeCameraFolder
            self.splitPhotoCompression = splitPhotoCompression
        }
    }

    public static let minSegments = 1
    public static let maxSegments = 8
    public static let minTokensPerSegment = 1
    public static let maxTokensPerSegment = 6

    private static let reservedTopLevelNamesLowercased: Set<String> = [
        ".",
        "..",
        "_ingest_staging",
        "_ingest_receipts",
        "_unsorted",
    ]

    public let segments: [FolderTemplateSegment]

    public init(segments: [FolderTemplateSegment]) throws {
        guard (Self.minSegments...Self.maxSegments).contains(segments.count) else {
            throw FolderTemplateValidationError.invalidSegmentCount(segments.count)
        }

        var hasDateToken = false
        var seenNonDateTokens: Set<FolderTemplateToken> = []

        for (segmentIndex, segment) in segments.enumerated() {
            let segmentTokens = segment.tokens
            guard (Self.minTokensPerSegment...Self.maxTokensPerSegment).contains(segmentTokens.count) else {
                throw FolderTemplateValidationError.invalidTokenCountInSegment(
                    segmentIndex: segmentIndex,
                    count: segmentTokens.count
                )
            }

            var seenInSegment: Set<FolderTemplateToken> = []
            for token in segmentTokens {
                if !seenInSegment.insert(token).inserted {
                    throw FolderTemplateValidationError.duplicateTokenInSameSegment(
                        segmentIndex: segmentIndex,
                        token: token
                    )
                }

                if token.representsDate {
                    hasDateToken = true
                } else if !seenNonDateTokens.insert(token).inserted {
                    throw FolderTemplateValidationError.duplicateNonDateToken(token)
                }
            }
        }

        guard hasDateToken else {
            throw FolderTemplateValidationError.missingDateToken
        }

        self.segments = segments
    }

    public init(canonicalString: String) throws {
        guard !canonicalString.isEmpty else {
            throw FolderTemplateValidationError.invalidSyntax("template is empty")
        }
        guard !canonicalString.hasPrefix("/"), !canonicalString.hasSuffix("/") else {
            throw FolderTemplateValidationError.invalidSyntax("template must not start or end with '/'")
        }

        let rawSegments = canonicalString.split(separator: "/", omittingEmptySubsequences: false)
        var parsedSegments: [FolderTemplateSegment] = []
        parsedSegments.reserveCapacity(rawSegments.count)

        for rawSegment in rawSegments {
            guard !rawSegment.isEmpty else {
                throw FolderTemplateValidationError.invalidSyntax("empty segment in '\(canonicalString)'")
            }
            parsedSegments.append(try Self.parseSegment(String(rawSegment)))
        }

        try self.init(segments: parsedSegments)
    }

    // Only for compile-time-known static presets; unit tests assert every static preset passes init(segments:).
    private init(validatedSegments: [FolderTemplateSegment]) {
        self.segments = validatedSegments
    }

    public var canonicalString: String {
        segments.map(\.canonicalString).joined(separator: "/")
    }

    public var unsortedCanonicalString: String {
        var components: [String] = ["_unsorted"]
        for segment in segments {
            if let collapsed = Self.collapseSegment(segment, valueFor: { token in
                token.representsDate ? nil : "{\(token.rawValue)}"
            }) {
                components.append(collapsed)
            }
        }
        return components.joined(separator: "/")
    }

    public var v1Components: V1Components? {
        for layout in PathChronologicalLayout.allCases {
            for includeCamera in [true, false] {
                for splitRaw in [true, false] {
                    if Self.fromV1(
                        chronologicalLayout: layout,
                        includeCameraFolder: includeCamera,
                        splitPhotoCompression: splitRaw
                    ) == self {
                        return V1Components(
                            chronologicalLayout: layout,
                            includeCameraFolder: includeCamera,
                            splitPhotoCompression: splitRaw
                        )
                    }
                }
            }
        }
        return nil
    }

    public var usesCustomTemplate: Bool {
        v1Components == nil
    }

    public var usesDayToken: Bool {
        segments.contains { segment in
            segment.tokens.contains(where: \.usesDayToken)
        }
    }

    public var usesCameraModel: Bool {
        segments.contains { segment in
            segment.tokens.contains(.cameraModel)
        }
    }

    public var usesMediaType: Bool {
        segments.contains { segment in
            segment.tokens.contains(.mediaType)
        }
    }

    public var usesRawSplit: Bool {
        segments.contains { segment in
            segment.tokens.contains(.rawSplit)
        }
    }

    public var hasStandaloneMediaTypeSegment: Bool {
        segments.contains(where: \.representsStandaloneMediaType)
    }

    public var receiptPathSchemeString: String {
        if let v1 = v1Components {
            let dated = Self.legacyV1PathTemplate(
                chronologicalComponent: v1.chronologicalLayout.rawValue,
                includeCameraFolder: v1.includeCameraFolder,
                splitPhotoCompression: v1.splitPhotoCompression
            )
            let unsorted = Self.legacyV1PathTemplate(
                chronologicalComponent: "_unsorted",
                includeCameraFolder: v1.includeCameraFolder,
                splitPhotoCompression: v1.splitPhotoCompression
            )
            return "\(dated) ; \(unsorted)"
        }

        return "\(canonicalString)/<filename> ; \(unsortedCanonicalString)/<filename>"
    }

    public var displayLabel: String {
        if let v1 = v1Components {
            var parts: [String] = [v1.chronologicalLayout.rawValue]
            if v1.includeCameraFolder {
                parts.append("Camera")
            }
            parts.append("Photos/Videos")
            if v1.splitPhotoCompression {
                parts.append("RAW/Non-RAW")
            }
            return parts.joined(separator: " › ")
        }

        return segments.map(\.displayLabel).joined(separator: " › ")
    }

    public var unsortedDisplayLabel: String {
        var components: [String] = ["_unsorted"]
        for segment in segments {
            if let collapsed = Self.collapseSegment(segment, valueFor: { token in
                token.representsDate ? nil : token.displayName
            }) {
                components.append(collapsed)
            }
        }
        return components.joined(separator: " › ")
    }

    public static func fromV1(
        chronologicalLayout: PathChronologicalLayout,
        includeCameraFolder: Bool,
        splitPhotoCompression: Bool
    ) -> FolderTemplate {
        var builtSegments: [FolderTemplateSegment] = []
        switch chronologicalLayout {
        case .yearYearMonthCompact:
            builtSegments.append(FolderTemplateSegment(single: .year))
            builtSegments.append(FolderTemplateSegment(single: .yearMonthCompact))
        case .yearMonthNested:
            builtSegments.append(FolderTemplateSegment(single: .year))
            builtSegments.append(FolderTemplateSegment(single: .month))
        case .yearOnly:
            builtSegments.append(FolderTemplateSegment(single: .year))
        }
        if includeCameraFolder {
            builtSegments.append(FolderTemplateSegment(single: .cameraModel))
        }
        builtSegments.append(FolderTemplateSegment(single: .mediaType))
        if splitPhotoCompression {
            builtSegments.append(FolderTemplateSegment(single: .rawSplit))
        }
        return FolderTemplate(validatedSegments: builtSegments)
    }

    public static let allV1Templates: [FolderTemplate] = {
        var templates: [FolderTemplate] = []
        for layout in PathChronologicalLayout.allCases {
            for includeCamera in [true, false] {
                for splitRaw in [true, false] {
                    templates.append(fromV1(
                        chronologicalLayout: layout,
                        includeCameraFolder: includeCamera,
                        splitPhotoCompression: splitRaw
                    ))
                }
            }
        }
        return templates
    }()

    public static let builtInPresets: [FolderTemplate] = {
        let yearDayCameraMedia = FolderTemplate(validatedSegments: [
            FolderTemplateSegment(single: .year),
            FolderTemplateSegment(firstToken: .year, continuations: [
                .init(separator: .hyphen, token: .month),
                .init(separator: .hyphen, token: .day),
            ]),
            FolderTemplateSegment(single: .cameraModel),
            FolderTemplateSegment(single: .mediaType),
        ])
        let yearDayMedia = FolderTemplate(validatedSegments: [
            FolderTemplateSegment(single: .year),
            FolderTemplateSegment(firstToken: .year, continuations: [
                .init(separator: .hyphen, token: .month),
                .init(separator: .hyphen, token: .day),
            ]),
            FolderTemplateSegment(single: .mediaType),
        ])
        return allV1Templates + [yearDayCameraMedia, yearDayMedia]
    }()

    public static func parseReceiptPathSchemeString(_ raw: String) -> FolderTemplate? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        if let v1Match = allV1Templates.first(where: { $0.receiptPathSchemeString == trimmed }) {
            return v1Match
        }

        let halves = trimmed.components(separatedBy: " ; ")
        guard halves.count == 2 else {
            return nil
        }

        let filenameSuffix = "/<filename>"
        let datedWithFilename = halves[0]
        let unsortedWithFilename = halves[1]
        guard datedWithFilename.hasSuffix(filenameSuffix),
              unsortedWithFilename.hasSuffix(filenameSuffix) else {
            return nil
        }

        let datedPart = String(datedWithFilename.dropLast(filenameSuffix.count))
        let unsortedPart = String(unsortedWithFilename.dropLast(filenameSuffix.count))

        guard let parsed = try? FolderTemplate(canonicalString: datedPart),
              parsed.unsortedCanonicalString == unsortedPart else {
            return nil
        }

        return parsed
    }

    public func renderDirectoryComponents(
        context: FolderTemplateRenderContext,
        resolveStandaloneMediaType: ((_ parentComponents: [String], _ mediaType: MediaType) -> String)? = nil
    ) throws -> [String] {
        let dateParts = Self.extractDateParts(
            from: context.captureDate,
            timeZone: context.captureDateTimeZone
        )

        if context.mediaType == .audio {
            guard let dateParts else {
                return ["_unsorted", CameraLabeler.audioLabel]
            }

            var components: [String] = []
            for segment in segments {
                let rawValue = Self.collapseSegment(segment) { token in
                    guard token.representsDate else { return nil }
                    return Self.dateTokenValue(token, dateParts: dateParts)
                }
                guard let rawValue else { continue }
                let sanitized = try Self.sanitizeRenderedComponent(
                    rawValue,
                    isTopLevel: components.isEmpty
                )
                components.append(sanitized)
            }

            guard !components.isEmpty else {
                throw FolderTemplateRenderError.emptyRenderedDirectoryPath
            }
            components.append(CameraLabeler.audioLabel)
            return components
        }

        let isUndated = dateParts == nil
        var components: [String] = isUndated ? ["_unsorted"] : []

        for segment in segments {
            let currentParentComponents = components
            let rawValue = Self.collapseSegment(segment) { token in
                switch token {
                case .year, .month, .day, .yearMonthCompact, .yearMonthDayCompact:
                    guard let dateParts else { return nil }
                    return Self.dateTokenValue(token, dateParts: dateParts)
                case .cameraModel:
                    return Self.sanitizeCameraLabel(context.cameraLabel)
                case .mediaType:
                    if segment.representsStandaloneMediaType,
                       let resolveStandaloneMediaType {
                        return resolveStandaloneMediaType(currentParentComponents, context.mediaType)
                    }
                    return Self.canonicalMediaTypeName(for: context.mediaType)
                case .rawSplit:
                    guard context.mediaType == .photo else { return nil }
                    return (context.photoCompressionBucket ?? .nonRaw).rawValue
                }
            }

            guard let rawValue else { continue }
            let sanitized = try Self.sanitizeRenderedComponent(
                rawValue,
                isTopLevel: !isUndated && components.isEmpty
            )
            components.append(sanitized)
        }

        guard !components.isEmpty else {
            throw FolderTemplateRenderError.emptyRenderedDirectoryPath
        }
        return components
    }

    public static func sanitizeRenderedComponent(
        _ raw: String,
        isTopLevel: Bool
    ) throws -> String {
        var filtered = String()
        filtered.reserveCapacity(raw.count)

        for scalar in raw.unicodeScalars {
            if isDisallowedComponentScalar(scalar) {
                continue
            }
            filtered.unicodeScalars.append(scalar)
        }

        var trimmed = trimComponentBoundaries(filtered)
        trimmed = CollisionFilenameBuilder.trimToUTF8ByteLimit(
            trimmed,
            maxBytes: CollisionFilenameBuilder.maxFilenameUTF8Bytes
        )
        trimmed = trimTrailingDotsAndSpaces(trimmed)

        guard !trimmed.isEmpty else {
            throw FolderTemplateRenderError.invalidComponent("component became empty after sanitization")
        }

        if trimmed == "." || trimmed == ".." {
            throw FolderTemplateRenderError.reservedTopLevelComponent(trimmed)
        }

        if isTopLevel && reservedTopLevelNamesLowercased.contains(trimmed.lowercased()) {
            throw FolderTemplateRenderError.reservedTopLevelComponent(trimmed)
        }

        return trimmed
    }

    private struct DateParts {
        let year: Int
        let month: Int
        let day: Int
    }

    private static func extractDateParts(from date: Date?, timeZone: TimeZone) -> DateParts? {
        guard let date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year,
              let month = components.month,
              let day = components.day else {
            return nil
        }
        return DateParts(year: year, month: month, day: day)
    }

    private static func dateTokenValue(_ token: FolderTemplateToken, dateParts: DateParts) -> String? {
        switch token {
        case .year:
            return String(format: "%04d", dateParts.year)
        case .month:
            return String(format: "%02d", dateParts.month)
        case .day:
            return String(format: "%02d", dateParts.day)
        case .yearMonthCompact:
            return String(format: "%04d%02d", dateParts.year, dateParts.month)
        case .yearMonthDayCompact:
            return String(format: "%04d%02d%02d", dateParts.year, dateParts.month, dateParts.day)
        case .cameraModel, .mediaType, .rawSplit:
            return nil
        }
    }

    private static func collapseSegment(
        _ segment: FolderTemplateSegment,
        valueFor: (FolderTemplateToken) -> String?
    ) -> String? {
        var result = ""
        var hasEmitted = false

        if let value = valueFor(segment.firstToken), !value.isEmpty {
            result += value
            hasEmitted = true
        }

        for continuation in segment.continuations {
            guard let value = valueFor(continuation.token), !value.isEmpty else {
                continue
            }
            if hasEmitted {
                result += continuation.separator.rawValue
            }
            result += value
            hasEmitted = true
        }

        return hasEmitted ? result : nil
    }

    private static func canonicalMediaTypeName(for mediaType: MediaType) -> String {
        switch mediaType {
        case .photo:
            return "Photos"
        case .video:
            return "Videos"
        case .audio:
            return CameraLabeler.audioLabel
        }
    }

    private static func sanitizeCameraLabel(_ label: String) -> String {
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

            if !previousWasSeparator, !result.isEmpty {
                result.append("-")
                previousWasSeparator = true
            }
        }

        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? CameraLabeler.unknownLabel : trimmed
    }

    private static func parseSegment(_ rawSegment: String) throws -> FolderTemplateSegment {
        var index = rawSegment.startIndex
        let firstToken = try parseToken(in: rawSegment, at: &index)
        var continuations: [FolderTemplateSegment.Continuation] = []

        while index < rawSegment.endIndex {
            let separatorChar = rawSegment[index]
            guard let separator = FolderTemplateSeparator(rawValue: String(separatorChar)) else {
                throw FolderTemplateValidationError.invalidSyntax(
                    "expected '-' or '_' separator in segment '\(rawSegment)'"
                )
            }
            index = rawSegment.index(after: index)
            let nextToken = try parseToken(in: rawSegment, at: &index)
            continuations.append(.init(separator: separator, token: nextToken))
        }

        return FolderTemplateSegment(firstToken: firstToken, continuations: continuations)
    }

    private static func parseToken(
        in string: String,
        at index: inout String.Index
    ) throws -> FolderTemplateToken {
        guard index < string.endIndex, string[index] == "{" else {
            throw FolderTemplateValidationError.invalidSyntax(
                "expected '{token}' in segment '\(string)'"
            )
        }
        let nameStart = string.index(after: index)
        guard let closeIndex = string[nameStart...].firstIndex(of: "}") else {
            throw FolderTemplateValidationError.invalidSyntax(
                "unclosed '{' in segment '\(string)'"
            )
        }
        let rawName = String(string[nameStart..<closeIndex])
        guard !rawName.isEmpty else {
            throw FolderTemplateValidationError.invalidSyntax("empty '{}' token in segment '\(string)'")
        }
        guard let token = FolderTemplateToken(rawValue: rawName) else {
            throw FolderTemplateValidationError.unknownToken(rawName)
        }
        index = string.index(after: closeIndex)
        return token
    }

    private static func legacyV1PathTemplate(
        chronologicalComponent: String,
        includeCameraFolder: Bool,
        splitPhotoCompression: Bool
    ) -> String {
        var components: [String] = [chronologicalComponent]
        if includeCameraFolder {
            components.append("<Camera>")
        }
        components.append("<Photos|Videos>")
        if splitPhotoCompression {
            components.append("<RAW|Non-RAW (Photos)>")
        }
        components.append("<filename>")
        return components.joined(separator: "/")
    }

    private static func isDisallowedComponentScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "/", "\\", ":", "?", "*", "<", ">", "|", "\"":
            return true
        default:
            break
        }

        let value = scalar.value
        // C0 controls, DEL, C1 controls, line/paragraph separators, and Unicode bidi controls.
        if value <= 0x1F || value == 0x7F || (0x80...0x9F).contains(value) {
            return true
        }
        if value == 0x2028 || value == 0x2029 {
            return true
        }
        if value == 0x061C || value == 0x200E || value == 0x200F
            || (0x202A...0x202E).contains(value)
            || (0x2066...0x2069).contains(value) {
            return true
        }
        return false
    }

    private static func trimComponentBoundaries(_ value: String) -> String {
        var start = value.startIndex
        while start < value.endIndex, value[start] == "." {
            start = value.index(after: start)
        }
        return trimTrailingDotsAndSpaces(String(value[start...]))
    }

    private static func trimTrailingDotsAndSpaces(_ value: String) -> String {
        var end = value.endIndex
        while end > value.startIndex {
            let prev = value.index(before: end)
            if value[prev] == "." || value[prev] == " " {
                end = prev
            } else {
                break
            }
        }
        return String(value[..<end])
    }
}
