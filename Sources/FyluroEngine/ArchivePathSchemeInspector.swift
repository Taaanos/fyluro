import Foundation
import FyluroCore

public struct DestinationReceiptsFingerprint: Codable, Equatable, Sendable {
    public let receiptsDirectoryExists: Bool
    public let directoryModificationTimeInterval: TimeInterval?
    public let ndjsonFileCount: Int
    public let newestFileName: String?

    public init(
        receiptsDirectoryExists: Bool,
        directoryModificationTimeInterval: TimeInterval?,
        ndjsonFileCount: Int,
        newestFileName: String?
    ) {
        self.receiptsDirectoryExists = receiptsDirectoryExists
        self.directoryModificationTimeInterval = directoryModificationTimeInterval
        self.ndjsonFileCount = ndjsonFileCount
        self.newestFileName = newestFileName
    }
}

public struct ArchivePathSchemeInspection: Equatable, Sendable {
    public let resolution: ArchivePathSchemeResolution
    public let fingerprint: DestinationReceiptsFingerprint

    public init(
        resolution: ArchivePathSchemeResolution,
        fingerprint: DestinationReceiptsFingerprint
    ) {
        self.resolution = resolution
        self.fingerprint = fingerprint
    }
}

public protocol ArchivePathSchemeInspecting: Sendable {
    func fingerprint(destinationURL: URL) -> DestinationReceiptsFingerprint
    func inspect(destinationURL: URL) -> ArchivePathSchemeInspection
}

public struct ArchivePathSchemeInspector: ArchivePathSchemeInspecting {
    private static let receiptsDirectoryName = "_ingest_receipts"
    private static let headerReadChunkSize = 4_096
    private static let headerMaxBytes = 65_536

    public init() {}

    public func fingerprint(destinationURL: URL) -> DestinationReceiptsFingerprint {
        let listing = listReceiptFiles(destinationURL: destinationURL)
        return listing.fingerprint
    }

    public func inspect(destinationURL: URL) -> ArchivePathSchemeInspection {
        let listing = listReceiptFiles(destinationURL: destinationURL)

        guard listing.fingerprint.receiptsDirectoryExists, !listing.files.isEmpty else {
            return ArchivePathSchemeInspection(
                resolution: .noEvidence,
                fingerprint: listing.fingerprint
            )
        }

        var parsedCandidates: [HeaderCandidate] = []
        var unreadableFiles: [String] = []

        for file in listing.files {
            guard let headerLine = readFirstLine(at: file.url) else {
                unreadableFiles.append(file.fileName)
                continue
            }

            switch ReceiptPathSchemeParser.parseHeaderLine(headerLine) {
            case .parsed(let header):
                parsedCandidates.append(HeaderCandidate(
                    fileName: file.fileName,
                    url: file.url,
                    modificationDate: file.modificationDate,
                    header: header
                ))
            case .unreadable:
                unreadableFiles.append(file.fileName)
            }
        }

        if !unreadableFiles.isEmpty {
            return ArchivePathSchemeInspection(
                resolution: .unreadableReceipts(unreadableFiles: unreadableFiles.sorted()),
                fingerprint: listing.fingerprint
            )
        }

        let sortedCandidates = parsedCandidates
            .filter { !$0.header.dryRun }
            .sorted(by: Self.isNewer(_:_:))

        var latestQualifying: HeaderCandidate?
        var latestQualifyingIndex: Int?

        searchLatest: for (index, candidate) in sortedCandidates.enumerated() {
            guard let bodyData = try? Data(contentsOf: candidate.url) else {
                return ArchivePathSchemeInspection(
                    resolution: .unreadableReceipts(unreadableFiles: [candidate.fileName]),
                    fingerprint: listing.fingerprint
                )
            }

            switch ReceiptPathSchemeParser.parseReceiptBody(bodyData) {
            case .parsed(let impact):
                if impact.qualifiesAsLibraryEvidence {
                    latestQualifying = candidate
                    latestQualifyingIndex = index
                    break searchLatest
                }
            case .unreadable:
                return ArchivePathSchemeInspection(
                    resolution: .unreadableReceipts(unreadableFiles: [candidate.fileName]),
                    fingerprint: listing.fingerprint
                )
            }
        }

        guard let latest = latestQualifying, let latestIndex = latestQualifyingIndex else {
            return ArchivePathSchemeInspection(
                resolution: .noEvidence,
                fingerprint: listing.fingerprint
            )
        }

        let olderDifferentSchemeCandidates = sortedCandidates
            .dropFirst(latestIndex + 1)
            .filter { !ImportPathScheme.schemesMatch($0.header.pathSchemeString, latest.header.pathSchemeString) }

        var historyContainsMultipleSchemes = false
        searchHistory: for candidate in olderDifferentSchemeCandidates {
            guard let bodyData = try? Data(contentsOf: candidate.url) else {
                return ArchivePathSchemeInspection(
                    resolution: .unreadableReceipts(unreadableFiles: [candidate.fileName]),
                    fingerprint: listing.fingerprint
                )
            }

            switch ReceiptPathSchemeParser.parseReceiptBody(bodyData) {
            case .parsed(let impact):
                if impact.qualifiesAsLibraryEvidence {
                    historyContainsMultipleSchemes = true
                    break searchHistory
                }
            case .unreadable:
                return ArchivePathSchemeInspection(
                    resolution: .unreadableReceipts(unreadableFiles: [candidate.fileName]),
                    fingerprint: listing.fingerprint
                )
            }
        }

        let latestScheme = latest.header.pathSchemeString
        return ArchivePathSchemeInspection(
            resolution: .detected(
                schemeString: latestScheme,
                parsedScheme: ImportPathScheme.parseReceiptPathSchemeString(latestScheme),
                sessionID: latest.header.sessionID,
                recordedAt: latest.header.startedAt,
                historyContainsMultipleSchemes: historyContainsMultipleSchemes
            ),
            fingerprint: listing.fingerprint
        )
    }

    private struct ReceiptFileEntry {
        let fileName: String
        let url: URL
        let modificationDate: Date
    }

    private struct ReceiptListing {
        let fingerprint: DestinationReceiptsFingerprint
        let files: [ReceiptFileEntry]
    }

    private struct HeaderCandidate {
        let fileName: String
        let url: URL
        let modificationDate: Date
        let header: ReceiptHeaderEvidence
    }

    private func listReceiptFiles(destinationURL: URL) -> ReceiptListing {
        let fileManager = FileManager.default
        let receiptsURL = destinationURL.appendingPathComponent(Self.receiptsDirectoryName, isDirectory: true)

        var directoryFlag: ObjCBool = false
        guard fileManager.fileExists(atPath: receiptsURL.path, isDirectory: &directoryFlag),
              directoryFlag.boolValue else {
            return ReceiptListing(
                fingerprint: DestinationReceiptsFingerprint(
                    receiptsDirectoryExists: false,
                    directoryModificationTimeInterval: nil,
                    ndjsonFileCount: 0,
                    newestFileName: nil
                ),
                files: []
            )
        }

        let dirValues = try? receiptsURL.resourceValues(forKeys: [.contentModificationDateKey])
        let dirMtime = dirValues?.contentModificationDate?.timeIntervalSince1970

        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: receiptsURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return ReceiptListing(
                fingerprint: DestinationReceiptsFingerprint(
                    receiptsDirectoryExists: true,
                    directoryModificationTimeInterval: dirMtime,
                    ndjsonFileCount: 0,
                    newestFileName: nil
                ),
                files: []
            )
        }

        var entries: [ReceiptFileEntry] = []
        for url in urls {
            let fileName = url.lastPathComponent
            // Skip hidden files including macOS AppleDouble metadata (._*.ndjson).
            guard !fileName.hasPrefix("."),
                  url.pathExtension.lowercased() == "ndjson",
                  let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true else {
                continue
            }

            entries.append(ReceiptFileEntry(
                fileName: fileName,
                url: url,
                modificationDate: values.contentModificationDate ?? .distantPast
            ))
        }

        let newestEntry = entries.max { lhs, rhs in
            if lhs.modificationDate != rhs.modificationDate {
                return lhs.modificationDate < rhs.modificationDate
            }
            return lhs.fileName < rhs.fileName
        }

        return ReceiptListing(
            fingerprint: DestinationReceiptsFingerprint(
                receiptsDirectoryExists: true,
                directoryModificationTimeInterval: dirMtime,
                ndjsonFileCount: entries.count,
                newestFileName: newestEntry?.fileName
            ),
            files: entries
        )
    }

    private func readFirstLine(at url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(Self.headerReadChunkSize)

        while buffer.count < Self.headerMaxBytes {
            let remaining = Self.headerMaxBytes - buffer.count
            let toRead = min(Self.headerReadChunkSize, remaining)
            guard let chunk = try? handle.read(upToCount: toRead) else {
                return nil
            }
            if chunk.isEmpty {
                break
            }
            if let newlineIndex = chunk.firstIndex(of: 0x0A) {
                buffer.append(chunk[chunk.startIndex..<newlineIndex])
                return buffer
            }
            buffer.append(chunk)
        }

        return buffer
    }

    private static func isNewer(_ lhs: HeaderCandidate, _ rhs: HeaderCandidate) -> Bool {
        if lhs.header.startedAt != rhs.header.startedAt {
            return lhs.header.startedAt > rhs.header.startedAt
        }
        if lhs.modificationDate != rhs.modificationDate {
            return lhs.modificationDate > rhs.modificationDate
        }
        return lhs.fileName > rhs.fileName
    }
}
