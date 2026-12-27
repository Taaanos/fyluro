import Foundation
import FyluroCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Lazy, read-only lookup of expected library file hashes from prior `_ingest_receipts/*.ndjson` files.
///
/// Only queried after live comparison detects a same-size mismatch so receipts never let Fyluro
/// skip verification (`I-5`, `ADR-012`).
final class ArchiveReceiptHashLookup {
    private enum LoadState {
        case unloaded
        case loaded([String: LibraryReceiptFileHash])
    }

    private static let receiptsDirectoryName = "_ingest_receipts"
    private static let readBufferBytes = 65_536
    private static let maxLineBytes = 128 * 1_024

    private let destinationRoot: URL
    private let excludedSessionID: String?
    private let fileManager: FileManager
    private let fileOpener: SafeDestinationFileOpener
    private let shouldCancel: () -> Bool
    private var loadState: LoadState = .unloaded

    init(
        destinationRoot: URL,
        excludedSessionID: String? = nil,
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system,
        shouldCancel: @escaping () -> Bool = { false }
    ) {
        self.destinationRoot = destinationRoot
        self.excludedSessionID = excludedSessionID
        self.fileManager = fileManager
        self.fileOpener = SafeDestinationFileOpener(
            destinationRoot: destinationRoot,
            fileManager: fileManager,
            hooks: fileOpenerHooks
        )
        self.shouldCancel = shouldCancel
    }

    func expectedHash(directoryComponents: [String], filename: String) throws -> LibraryReceiptFileHash? {
        if shouldCancel() {
            throw IngestRuntimeError(phase: .plan, message: "Ingest cancelled by user")
        }

        let index = try loadIndexIfNeeded()
        let key = LibraryReceiptHashParser.normalizedRelativeLibraryPath(
            directoryComponents: directoryComponents,
            filename: filename
        )
        return index[key]
    }

    private func loadIndexIfNeeded() throws -> [String: LibraryReceiptFileHash] {
        switch loadState {
        case .loaded(let index):
            return index
        case .unloaded:
            let index = try buildIndex()
            loadState = .loaded(index)
            return index
        }
    }

    private func buildIndex() throws -> [String: LibraryReceiptFileHash] {
        let receiptsDirFD: Int32?
        do {
            receiptsDirFD = try fileOpener.openExistingDirectory(
                atRelativeComponents: [Self.receiptsDirectoryName]
            )
        } catch {
            // Advisory warning lookup must never abort an ingest over unreadable receipt folders.
            return [:]
        }

        guard let receiptsDirFD else {
            return [:]
        }
        defer { close(receiptsDirFD) }

        let receiptsURL = destinationRoot.appendingPathComponent(Self.receiptsDirectoryName, isDirectory: true)
        guard let rawEntries = try? fileManager.contentsOfDirectory(atPath: receiptsURL.path) else {
            return [:]
        }

        let excludedFileName = excludedSessionID.map { "\($0).ndjson" }
        let fileNames = rawEntries
            .filter { name in
                // Skip hidden files including macOS AppleDouble metadata (._*.ndjson).
                guard !name.hasPrefix("."),
                      (name as NSString).pathExtension.lowercased() == "ndjson" else {
                    return false
                }
                if let excludedFileName, name == excludedFileName {
                    return false
                }
                return true
            }
            .sorted()

        var index: [String: LibraryReceiptFileHash] = [:]
        for fileName in fileNames {
            if shouldCancel() {
                throw IngestRuntimeError(phase: .plan, message: "Ingest cancelled by user")
            }

            let openResult: ExistingFileOpenResult
            do {
                openResult = try fileOpener.openFileForRead(
                    named: fileName,
                    in: receiptsDirFD,
                    disableOSCache: false
                )
            } catch {
                continue
            }

            let opened: OpenedDestinationFile
            switch openResult {
            case .missing, .nonRegular:
                continue
            case .regularFile(let file):
                opened = file
            }
            defer { close(opened.fileDescriptor) }

            try scanReceiptFile(fd: opened.fileDescriptor, into: &index)
        }

        return index
    }

    private func scanReceiptFile(
        fd: Int32,
        into index: inout [String: LibraryReceiptFileHash]
    ) throws {
        var buffer = [UInt8](repeating: 0, count: Self.readBufferBytes)
        var currentLine = Data()
        currentLine.reserveCapacity(4_096)
        var skippingOversizedLine = false
        var parsedHeader = false
        var sessionContext: LibraryReceiptHashParser.ReceiptSessionContext?

        func handleCompletedLine(_ line: Data) -> Bool {
            if !parsedHeader {
                parsedHeader = true
                guard let session = LibraryReceiptHashParser.parseSessionHeaderLine(line),
                      !session.dryRun,
                      session.sessionID != excludedSessionID else {
                    return false
                }
                sessionContext = session
                return true
            }

            guard let session = sessionContext else {
                return false
            }

            if let entry = LibraryReceiptHashParser.parseFileHashEventLine(line, session: session) {
                index[entry.relativeLibraryPath] = LibraryReceiptHashParser.merge(
                    existing: index[entry.relativeLibraryPath],
                    candidate: entry
                )
            }
            return true
        }

        while true {
            if shouldCancel() {
                throw IngestRuntimeError(phase: .plan, message: "Ingest cancelled by user")
            }

            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                return read(fd, baseAddress, rawBuffer.count)
            }
            if bytesRead < 0 {
                if errno == EINTR {
                    continue
                }
                return
            }
            if bytesRead == 0 {
                break
            }

            var sliceStart = 0
            while sliceStart < bytesRead {
                var newlineIndex: Int?
                for i in sliceStart..<bytesRead where buffer[i] == 0x0A {
                    newlineIndex = i
                    break
                }

                if let newlineIndex {
                    if !skippingOversizedLine {
                        let segmentLength = newlineIndex - sliceStart
                        if currentLine.count + segmentLength <= Self.maxLineBytes {
                            if segmentLength > 0 {
                                currentLine.append(contentsOf: buffer[sliceStart..<newlineIndex])
                            }
                            let shouldContinue = handleCompletedLine(currentLine)
                            currentLine.removeAll(keepingCapacity: true)
                            if !shouldContinue {
                                return
                            }
                        } else {
                            currentLine.removeAll(keepingCapacity: true)
                            if !parsedHeader {
                                return
                            }
                        }
                    } else {
                        skippingOversizedLine = false
                        if !parsedHeader {
                            return
                        }
                    }
                    sliceStart = newlineIndex + 1
                } else {
                    if !skippingOversizedLine {
                        let segmentLength = bytesRead - sliceStart
                        if currentLine.count + segmentLength <= Self.maxLineBytes {
                            currentLine.append(contentsOf: buffer[sliceStart..<bytesRead])
                        } else {
                            // Drop multi-MB lines such as SCAN_FILE_LIST/PLAN_COMPUTED/SUMMARY chunk-by-chunk.
                            currentLine.removeAll(keepingCapacity: true)
                            skippingOversizedLine = true
                        }
                    }
                    break
                }
            }
        }

        if !skippingOversizedLine, !currentLine.isEmpty, parsedHeader {
            _ = handleCompletedLine(currentLine)
        }
    }
}
