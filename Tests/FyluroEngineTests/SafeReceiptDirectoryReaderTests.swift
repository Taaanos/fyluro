import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroCore
@testable import FyluroEngine

final class SafeReceiptDirectoryReaderTests: XCTestCase {
    private var baseRoot: URL!
    private var destRoot: URL!
    private var outsideRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-receipt-reader-\(UUID().uuidString.lowercased())"
        baseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        destRoot = baseRoot.appendingPathComponent("dest", isDirectory: true)
        outsideRoot = baseRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let baseRoot {
            try? FileManager.default.removeItem(at: baseRoot)
        }
    }

    func testMissingReceiptsDirectoryReturnsNil() throws {
        let reader = SafeReceiptDirectoryReader(destinationRoot: destRoot)
        let wasPresent = try reader.withReceiptsDirectory { openedDir in
            openedDir != nil
        }
        XCTAssertFalse(wasPresent)
    }

    func testListsValidReceiptsSkipsHiddenAndNonNDJSONAndRespectsExclusion() throws {
        let receiptsDir = destRoot.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)

        try Data("a\n".utf8).write(to: receiptsDir.appendingPathComponent("keep.ndjson"))
        try Data("b\n".utf8).write(to: receiptsDir.appendingPathComponent("skip.ndjson"))
        try Data("c\n".utf8).write(to: receiptsDir.appendingPathComponent("._keep.ndjson"))
        try Data("d\n".utf8).write(to: receiptsDir.appendingPathComponent("notes.txt"))

        let reader = SafeReceiptDirectoryReader(destinationRoot: destRoot)
        try reader.withReceiptsDirectory { openedDir in
            let dir = try XCTUnwrap(openedDir)
            XCTAssertNotNil(dir.directoryModificationTimeInterval)

            let entries = try dir.listReceiptEntries(excludedFileName: "skip.ndjson")
            XCTAssertEqual(entries.count, 1)
            guard case .regular(let fileName, let identity) = entries[0] else {
                return XCTFail("Expected regular receipt entry, got \(entries[0])")
            }
            XCTAssertEqual(fileName, "keep.ndjson")
            XCTAssertEqual(identity.sizeBytes, 2)

            let openResult = try dir.openReceiptForRead(named: fileName)
            guard case .regularFile(let opened) = openResult else {
                return XCTFail("Expected regularFile open result")
            }
            defer { close(opened.fileDescriptor) }
            var buffer = [UInt8](repeating: 0, count: 8)
            let count = try POSIXFileIO.readChunk(from: opened.fileDescriptor, into: &buffer)
            XCTAssertEqual(Data(buffer[0..<count]), Data("a\n".utf8))
        }
    }

    func testSymlinkedReceiptsDirectoryIsRejectedAndInspectorFailsClosed() throws {
        let outsideReceipts = outsideRoot.appendingPathComponent("real-receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideReceipts, withIntermediateDirectories: true)
        try writeValidReceipt(
            to: outsideReceipts.appendingPathComponent("outside.ndjson"),
            sessionID: "outside",
            finalPath: destRoot.appendingPathComponent("2026/202603/cam/Photos/IMG_0001.JPG").path,
            hash: String(repeating: "a", count: 64)
        )

        try FileManager.default.createSymbolicLink(
            atPath: destRoot.appendingPathComponent("_ingest_receipts").path,
            withDestinationPath: outsideReceipts.path
        )

        let reader = SafeReceiptDirectoryReader(destinationRoot: destRoot)
        XCTAssertThrowsError(try reader.withReceiptsDirectory { _ in () }) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }

        let inspection = ArchivePathSchemeInspector().inspect(destinationURL: destRoot)
        XCTAssertEqual(inspection.resolution, .unreadableReceipts(unreadableFiles: ["_ingest_receipts"]))
        XCTAssertTrue(inspection.fingerprint.receiptsDirectoryExists)
        XCTAssertEqual(inspection.fingerprint.ndjsonFileCount, 0)

        let lookup = ArchiveReceiptHashLookup(destinationRoot: destRoot)
        let hash = try lookup.expectedHash(
            directoryComponents: ["2026", "202603", "cam", "Photos"],
            filename: "IMG_0001.JPG"
        )
        XCTAssertNil(hash)
    }

    func testSymlinkedAndDatalessReceiptFilesFailClosedInInspectorAndAreIgnoredInLookup() throws {
        let receiptsDir = destRoot.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)

        let outsideReceipt = outsideRoot.appendingPathComponent("ext.ndjson")
        try writeValidReceipt(
            to: outsideReceipt,
            sessionID: "ext",
            finalPath: destRoot.appendingPathComponent("2026/202603/cam/Photos/IMG_0002.JPG").path,
            hash: String(repeating: "b", count: 64)
        )

        let symlinkReceipt = receiptsDir.appendingPathComponent("sym.ndjson")
        try FileManager.default.createSymbolicLink(atPath: symlinkReceipt.path, withDestinationPath: outsideReceipt.path)

        let reader = SafeReceiptDirectoryReader(destinationRoot: destRoot)
        try reader.withReceiptsDirectory { openedDir in
            let dir = try XCTUnwrap(openedDir)
            let entries = try dir.listReceiptEntries()
            XCTAssertEqual(entries.count, 1)
            guard case .unreadable(let fileName, let error) = entries[0],
                  case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected unreadable symlinkNotAllowed, got \(entries)")
            }
            XCTAssertEqual(fileName, "sym.ndjson")
        }

        let symInspection = ArchivePathSchemeInspector().inspect(destinationURL: destRoot)
        XCTAssertEqual(symInspection.resolution, .unreadableReceipts(unreadableFiles: ["sym.ndjson"]))

        let symLookup = ArchiveReceiptHashLookup(destinationRoot: destRoot)
        XCTAssertNil(try symLookup.expectedHash(
            directoryComponents: ["2026", "202603", "cam", "Photos"],
            filename: "IMG_0002.JPG"
        ))

        try FileManager.default.removeItem(at: symlinkReceipt)
        let datalessReceipt = receiptsDir.appendingPathComponent("cloud.ndjson")
        try writeValidReceipt(
            to: datalessReceipt,
            sessionID: "cloud",
            finalPath: destRoot.appendingPathComponent("2026/202603/cam/Photos/IMG_0003.JPG").path,
            hash: String(repeating: "c", count: 64)
        )

        var datalessHooks = SafeDestinationFileOpener.Hooks.system
        datalessHooks.isDataless = { _ in true }

        let datalessReader = SafeReceiptDirectoryReader(destinationRoot: destRoot, fileOpenerHooks: datalessHooks)
        try datalessReader.withReceiptsDirectory { openedDir in
            let dir = try XCTUnwrap(openedDir)
            let entries = try dir.listReceiptEntries()
            XCTAssertEqual(entries.count, 1)
            guard case .unreadable(let fileName, let error) = entries[0],
                  case SafeDestinationFileOpenerError.datalessFileNotAllowed = error else {
                return XCTFail("Expected unreadable datalessFileNotAllowed, got \(entries)")
            }
            XCTAssertEqual(fileName, "cloud.ndjson")
        }

        let datalessInspection = ArchivePathSchemeInspector().inspect(
            destinationURL: destRoot,
            fileOpenerHooks: datalessHooks
        )
        XCTAssertEqual(datalessInspection.resolution, .unreadableReceipts(unreadableFiles: ["cloud.ndjson"]))

        let datalessLookup = ArchiveReceiptHashLookup(destinationRoot: destRoot, fileOpenerHooks: datalessHooks)
        XCTAssertNil(try datalessLookup.expectedHash(
            directoryComponents: ["2026", "202603", "cam", "Photos"],
            filename: "IMG_0003.JPG"
        ))
    }

    private func writeValidReceipt(
        to url: URL,
        sessionID: String,
        finalPath: String,
        hash: String
    ) throws {
        let lines: [[String: Any]] = [
            [
                "session_id": sessionID,
                "event_index": 1,
                "timestamp": "2026-12-28T10:00:00Z",
                "event_type": "SESSION_STARTED",
                "phase": "scan",
                "data": [
                    "path_scheme": ImportPathScheme.default.receiptPathSchemeString,
                    "dry_run": false,
                ],
            ],
            [
                "session_id": sessionID,
                "event_index": 2,
                "timestamp": "2026-12-28T10:00:01Z",
                "event_type": "FILE_COMMITTED",
                "phase": "commit",
                "data": [
                    "executed": true,
                    "final_path": finalPath,
                    "hash_sha256_source": hash,
                ],
            ],
            [
                "session_id": sessionID,
                "event_index": 3,
                "timestamp": "2026-12-28T10:00:02Z",
                "event_type": "SUMMARY",
                "phase": "finalize",
                "data": [
                    "status": "completed",
                    "totals_by_outcome": ["committed": 1, "duplicate_not_copied": 0],
                ],
            ],
            [
                "session_id": sessionID,
                "event_index": 4,
                "timestamp": "2026-12-28T10:00:03Z",
                "event_type": "SESSION_FINISHED",
                "phase": "finalize",
                "data": ["status": "completed"],
            ],
        ]
        var data = Data()
        for line in lines {
            data.append(try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]))
            data.append(0x0A)
        }
        try data.write(to: url)
    }
}
