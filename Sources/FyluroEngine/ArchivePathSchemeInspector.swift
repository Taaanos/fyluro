import Foundation
import FyluroCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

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
    private static let receiptsDirectoryName = SafeReceiptDirectoryReader.receiptsDirectoryName
    private static let headerReadChunkSize = 4_096
    private static let headerMaxBytes = 65_536
    private static let bodyReadBufferBytes = 65_536

    public init() {}

    public func fingerprint(destinationURL: URL) -> DestinationReceiptsFingerprint {
        fingerprint(destinationURL: destinationURL, fileOpenerHooks: .system)
    }

    func fingerprint(
        destinationURL: URL,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks
    ) -> DestinationReceiptsFingerprint {
        let reader = SafeReceiptDirectoryReader(
            destinationRoot: destinationURL,
            fileOpenerHooks: fileOpenerHooks
        )
        do {
            return try reader.withReceiptsDirectory { openedDir in
                guard let openedDir else {
                    return Self.missingDirectoryFingerprint
                }
                let listing = try Self.listReceipts(in: openedDir)
                return listing.fingerprint
            }
        } catch {
            return Self.unreadableDirectoryFingerprint
        }
    }

    public func inspect(destinationURL: URL) -> ArchivePathSchemeInspection {
        inspect(destinationURL: destinationURL, fileOpenerHooks: .system)
    }

    func inspect(
        destinationURL: URL,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks
    ) -> ArchivePathSchemeInspection {
        let reader = SafeReceiptDirectoryReader(
            destinationRoot: destinationURL,
            fileOpenerHooks: fileOpenerHooks
        )
        do {
            return try reader.withReceiptsDirectory { openedDir in
                guard let openedDir else {
                    return ArchivePathSchemeInspection(
                        resolution: .noEvidence,
                        fingerprint: Self.missingDirectoryFingerprint
                    )
                }

                let listing = try Self.listReceipts(in: openedDir)
                var unreadableFiles = listing.unreadableFileNames

                guard !listing.files.isEmpty || !unreadableFiles.isEmpty else {
                    return ArchivePathSchemeInspection(
                        resolution: .noEvidence,
                        fingerprint: listing.fingerprint
                    )
                }

                var parsedCandidates: [HeaderCandidate] = []
                for file in listing.files {
                    guard let headerLine = readFirstLine(named: file.fileName, in: openedDir) else {
                        unreadableFiles.append(file.fileName)
                        continue
                    }

                    switch ReceiptPathSchemeParser.parseHeaderLine(headerLine) {
                    case .parsed(let header):
                        parsedCandidates.append(HeaderCandidate(
                            fileName: file.fileName,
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
                var readBuffer = sortedCandidates.isEmpty
                    ? []
                    : [UInt8](repeating: 0, count: Self.bodyReadBufferBytes)

                searchLatest: for (index, candidate) in sortedCandidates.enumerated() {
                    switch parseReceiptBody(named: candidate.fileName, in: openedDir, readBuffer: &readBuffer) {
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
                    switch parseReceiptBody(named: candidate.fileName, in: openedDir, readBuffer: &readBuffer) {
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
        } catch {
            return ArchivePathSchemeInspection(
                resolution: .unreadableReceipts(unreadableFiles: [Self.receiptsDirectoryName]),
                fingerprint: Self.unreadableDirectoryFingerprint
            )
        }
    }

    private struct ReceiptFileEntry {
        let fileName: String
        let modificationDate: Date
    }

    private struct ReceiptListing {
        let fingerprint: DestinationReceiptsFingerprint
        let files: [ReceiptFileEntry]
        let unreadableFileNames: [String]
    }

    private struct HeaderCandidate {
        let fileName: String
        let modificationDate: Date
        let header: ReceiptHeaderEvidence
    }

    private static let missingDirectoryFingerprint = DestinationReceiptsFingerprint(
        receiptsDirectoryExists: false,
        directoryModificationTimeInterval: nil,
        ndjsonFileCount: 0,
        newestFileName: nil
    )

    private static let unreadableDirectoryFingerprint = DestinationReceiptsFingerprint(
        receiptsDirectoryExists: true,
        directoryModificationTimeInterval: nil,
        ndjsonFileCount: 0,
        newestFileName: nil
    )

    private static func listReceipts(in openedDir: SafeReceiptDirectoryReader.OpenedDirectory) throws -> ReceiptListing {
        let rawEntries = try openedDir.listReceiptEntries()
        var regularFiles: [ReceiptFileEntry] = []
        var unreadableFileNames: [String] = []

        for entry in rawEntries {
            switch entry {
            case .regular(let fileName, let identity):
                let mtime = TimeInterval(identity.mtimeSeconds) + TimeInterval(identity.mtimeNanoseconds) / 1_000_000_000
                regularFiles.append(ReceiptFileEntry(
                    fileName: fileName,
                    modificationDate: Date(timeIntervalSince1970: mtime)
                ))
            case .unreadable(let fileName, _):
                unreadableFileNames.append(fileName)
            }
        }

        let newestEntry = regularFiles.max { lhs, rhs in
            if lhs.modificationDate != rhs.modificationDate {
                return lhs.modificationDate < rhs.modificationDate
            }
            return lhs.fileName < rhs.fileName
        }

        return ReceiptListing(
            fingerprint: DestinationReceiptsFingerprint(
                receiptsDirectoryExists: true,
                directoryModificationTimeInterval: openedDir.directoryModificationTimeInterval,
                ndjsonFileCount: regularFiles.count,
                newestFileName: newestEntry?.fileName
            ),
            files: regularFiles,
            unreadableFileNames: unreadableFileNames
        )
    }

    private func parseReceiptBody(
        named fileName: String,
        in openedDir: SafeReceiptDirectoryReader.OpenedDirectory,
        readBuffer: inout [UInt8]
    ) -> ReceiptBodyParseResult {
        let openResult: ExistingFileOpenResult
        do {
            openResult = try openedDir.openReceiptForRead(named: fileName, disableOSCache: false)
        } catch {
            return .unreadable(reason: "failed to open receipt")
        }

        let opened: OpenedDestinationFile
        switch openResult {
        case .missing, .nonRegular:
            return .unreadable(reason: "failed to open receipt")
        case .regularFile(let file):
            opened = file
        }
        defer { close(opened.fileDescriptor) }

        var parser = ReceiptBodyStreamParser()

        while true {
            let bytesRead: Int
            do {
                bytesRead = try POSIXFileIO.readChunk(from: opened.fileDescriptor, into: &readBuffer)
            } catch {
                return .unreadable(reason: "failed to read receipt")
            }

            if bytesRead == 0 {
                break
            }

            let shouldContinue = readBuffer.withUnsafeBufferPointer { buffer -> Bool in
                guard let baseAddress = buffer.baseAddress else { return true }
                return parser.feed(UnsafeBufferPointer(start: baseAddress, count: bytesRead))
            }
            if !shouldContinue {
                break
            }
        }

        return parser.finish()
    }

    private func readFirstLine(
        named fileName: String,
        in openedDir: SafeReceiptDirectoryReader.OpenedDirectory
    ) -> Data? {
        let openResult: ExistingFileOpenResult
        do {
            openResult = try openedDir.openReceiptForRead(named: fileName, disableOSCache: false)
        } catch {
            return nil
        }

        let opened: OpenedDestinationFile
        switch openResult {
        case .missing, .nonRegular:
            return nil
        case .regularFile(let file):
            opened = file
        }
        defer { close(opened.fileDescriptor) }

        var result = Data()
        result.reserveCapacity(Self.headerReadChunkSize)
        var chunkBuffer = [UInt8](repeating: 0, count: Self.headerReadChunkSize)

        while result.count < Self.headerMaxBytes {
            let remaining = Self.headerMaxBytes - result.count
            let toRead = min(Self.headerReadChunkSize, remaining)
            let bytesRead: Int
            do {
                bytesRead = try POSIXFileIO.readChunk(
                    from: opened.fileDescriptor,
                    into: &chunkBuffer,
                    maxBytes: toRead
                )
            } catch {
                return nil
            }
            if bytesRead == 0 {
                break
            }
            if let newlineIndex = chunkBuffer[0..<bytesRead].firstIndex(of: 0x0A) {
                result.append(contentsOf: chunkBuffer[0..<newlineIndex])
                return result
            }
            result.append(contentsOf: chunkBuffer[0..<bytesRead])
        }

        return result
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
