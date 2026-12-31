import CommonCrypto
import Darwin
import Foundation
import FyluroCore
import XCTest
@testable import FyluroEngine

final class PreCopyDuplicateCheckerTests: XCTestCase {
    private var tempRoot: URL!
    private var sourceRoot: URL!
    private var destRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-precopy-checker-\(UUID().uuidString.lowercased())", isDirectory: true)
        sourceRoot = tempRoot.appendingPathComponent("source", isDirectory: true)
        destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testDirectoryFDLRUCacheEvictsAndClosesAllDescriptors() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: destRoot)
        let cache = DirectoryFDLRUCache(capacity: 2)
        let baselineFDs = countOpenFileDescriptors()

        for index in 0..<5 {
            let dir = destRoot.appendingPathComponent("d\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fd = try cache.openDirectory(at: ["d\(index)"], using: opener)
            XCTAssertNotNil(fd)
            XCTAssertLessThanOrEqual(cache.openDescriptorCount, 2)
        }
        XCTAssertEqual(cache.openDescriptorCount, 2)
        XCTAssertNil(try cache.openDirectory(at: ["missing"], using: opener))

        cache.closeAll()
        XCTAssertEqual(cache.openDescriptorCount, 0)
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)
    }

    func testDirectoryFDLRUCacheOpenOrCreateReplacesMissingAndRespectsCapacity() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: destRoot)
        let cache = DirectoryFDLRUCache(capacity: 2)
        let baselineFDs = countOpenFileDescriptors()

        XCTAssertNil(try cache.openDirectory(at: ["a", "b"], using: opener))
        XCTAssertNil(try cache.openDirectory(at: ["a"], using: opener))
        XCTAssertEqual(cache.openDescriptorCount, 0)

        let createdFD = try cache.openOrCreateDirectory(at: ["a", "b"], using: opener)
        XCTAssertGreaterThanOrEqual(createdFD, 0)
        XCTAssertEqual(cache.openDescriptorCount, 1)
        XCTAssertEqual(try cache.openDirectory(at: ["a", "b"], using: opener), createdFD)
        XCTAssertNotNil(try cache.openDirectory(at: ["a"], using: opener))

        for index in 0..<5 {
            let fd = try cache.openOrCreateDirectory(at: ["created", "d\(index)"], using: opener)
            XCTAssertGreaterThanOrEqual(fd, 0)
            XCTAssertLessThanOrEqual(cache.openDescriptorCount, 2)
        }
        XCTAssertEqual(cache.openDescriptorCount, 2)

        cache.closeAll()
        XCTAssertEqual(cache.openDescriptorCount, 0)
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)
    }

    func testDirectoryFDLRUCacheClampsZeroCapacityAndClosesAllDescriptors() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: destRoot)
        let cache = DirectoryFDLRUCache(capacity: 0)
        let baselineFDs = countOpenFileDescriptors()

        XCTAssertEqual(cache.capacity, 1)

        for index in 0..<3 {
            let dir = destRoot.appendingPathComponent("zero-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            XCTAssertNotNil(try cache.openDirectory(at: ["zero-\(index)"], using: opener))
            XCTAssertLessThanOrEqual(cache.openDescriptorCount, 1)
        }

        for index in 0..<3 {
            let fd = try cache.openOrCreateDirectory(at: ["zero-created", "d\(index)"], using: opener)
            XCTAssertGreaterThanOrEqual(fd, 0)
            XCTAssertLessThanOrEqual(cache.openDescriptorCount, 1)
        }

        cache.closeAll()
        XCTAssertEqual(cache.openDescriptorCount, 0)
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)
    }

    func testHeadProbeRejectsDifferentHeadWithoutReadingTail() throws {
        let size = 128 * 1024
        let sourceBytes = makePatternData(size: size, seedByte: 0x11)
        var destBytes = sourceBytes
        destBytes[0] ^= 0xFF

        let sourceURL = sourceRoot.appendingPathComponent("A.JPG")
        try sourceBytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try destBytes.write(to: leaf.appendingPathComponent("A.JPG"))

        let target = makeTarget(sourceURL: sourceURL, relativePath: "A.JPG", bytes: size)
        let checker = PreCopyDuplicateChecker(destinationRoot: destRoot)
        let result = try checker.probe(targets: [target])

        XCTAssertEqual(result.duplicatesDetected, 0)
        XCTAssertEqual(result.bytesCheckedExisting, 65_536)
        XCTAssertTrue(result.verifiedLibraryIdentitiesByPath.isEmpty)
        XCTAssertEqual(result.existingFinalFiles[target.baseFinalPath] ?? nil, nil)
    }

    func testHeadProbeNeverAcceptsDuplicateWhenTailDiffers() throws {
        let size = 128 * 1024
        let sourceBytes = makePatternData(size: size, seedByte: 0x22)
        var destBytes = sourceBytes
        destBytes[size - 17] ^= 0x01

        let sourceURL = sourceRoot.appendingPathComponent("B.JPG")
        try sourceBytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try destBytes.write(to: leaf.appendingPathComponent("B.JPG"))

        let target = makeTarget(sourceURL: sourceURL, relativePath: "B.JPG", bytes: size)
        for relation in [PhysicalDiskRelation.samePhysicalDisk, .separatePhysicalDisks] {
            let checker = PreCopyDuplicateChecker(
                destinationRoot: destRoot,
                configuration: .init(physicalDiskRelation: relation)
            )
            let result = try checker.probe(targets: [target])
            XCTAssertEqual(result.duplicatesDetected, 0, "relation=\(relation.rawValue)")
            XCTAssertEqual(result.bytesCheckedExisting, Int64(size), "relation=\(relation.rawValue)")
            XCTAssertEqual(result.sourceHashesByPath[sourceURL.path], sha256Hex(sourceBytes))
            XCTAssertEqual(result.existingFinalFiles[target.baseFinalPath] ?? nil, sha256Hex(destBytes))
        }
    }

    func testSeparateAndSameDiskStreamingMatchExactFullFileHash() throws {
        let size = 200 * 1024
        let bytes = makePatternData(size: size, seedByte: 0x33)
        let sourceURL = sourceRoot.appendingPathComponent("C.MOV")
        try bytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let destFileURL = leaf.appendingPathComponent("C.MOV")
        try bytes.write(to: destFileURL)

        let baselineFDs = countOpenFileDescriptors()
        let target = makeTarget(sourceURL: sourceURL, relativePath: "C.MOV", bytes: size)
        for relation in [PhysicalDiskRelation.samePhysicalDisk, .separatePhysicalDisks] {
            let checker = PreCopyDuplicateChecker(
                destinationRoot: destRoot,
                configuration: .init(streamBufferBytes: 16 * 1024, physicalDiskRelation: relation)
            )
            let result = try checker.probe(targets: [target])
            XCTAssertEqual(result.duplicatesDetected, 1, "relation=\(relation.rawValue)")
            XCTAssertEqual(result.bytesCheckedExisting, Int64(size), "relation=\(relation.rawValue)")
            XCTAssertEqual(result.sourceHashesByPath[sourceURL.path], sha256Hex(bytes))
        }
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)
    }

    func testDisableOSCacheHookFollowsHardwareVerificationFlag() throws {
        let bytes = Data("cache-hook-test".utf8)
        let sourceURL = sourceRoot.appendingPathComponent("D.JPG")
        try bytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try bytes.write(to: leaf.appendingPathComponent("D.JPG"))

        let target = makeTarget(sourceURL: sourceURL, relativePath: "D.JPG", bytes: bytes.count)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func inc() { lock.lock(); count += 1; lock.unlock() }
        }

        let enabledCounter = Counter()
        let enabledHooks = SafeDestinationFileOpener.Hooks(
            isDataless: { _ in false },
            disableOSCache: { _ in enabledCounter.inc(); return 0 }
        )
        _ = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            configuration: .init(hardwareVerification: true),
            fileOpenerHooks: enabledHooks
        ).probe(targets: [target])
        XCTAssertEqual(enabledCounter.count, 1)

        let disabledCounter = Counter()
        let disabledHooks = SafeDestinationFileOpener.Hooks(
            isDataless: { _ in false },
            disableOSCache: { _ in disabledCounter.inc(); return 0 }
        )
        _ = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            configuration: .init(hardwareVerification: false),
            fileOpenerHooks: disabledHooks
        ).probe(targets: [target])
        XCTAssertEqual(disabledCounter.count, 0)
    }

    func testDatalessDestinationFailsFastInPlanWithoutOpening() throws {
        let bytes = Data("cloud-placeholder".utf8)
        let sourceURL = sourceRoot.appendingPathComponent("E.JPG")
        try bytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try bytes.write(to: leaf.appendingPathComponent("E.JPG"))

        let hooks = SafeDestinationFileOpener.Hooks(
            isDataless: { _ in true },
            disableOSCache: { _ in XCTFail("disableOSCache must not run for SF_DATALESS"); return 0 }
        )
        let target = makeTarget(sourceURL: sourceURL, relativePath: "E.JPG", bytes: bytes.count)
        let checker = PreCopyDuplicateChecker(destinationRoot: destRoot, fileOpenerHooks: hooks)

        do {
            _ = try checker.probe(targets: [target])
            XCTFail("Expected SF_DATALESS error in plan")
        } catch let error as IngestRuntimeError {
            XCTAssertEqual(error.phase, .plan)
            XCTAssertTrue(error.message.contains("SF_DATALESS"))
        }
    }

    func testSourceSymlinkAndSizeChangeAndDestSymlinkFailInPlan() throws {
        let bytes = Data("payload-data".utf8)
        let realSource = tempRoot.appendingPathComponent("real.JPG")
        try bytes.write(to: realSource)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try bytes.write(to: leaf.appendingPathComponent("F.JPG"))

        let symlinkSource = sourceRoot.appendingPathComponent("F.JPG")
        try FileManager.default.createSymbolicLink(at: symlinkSource, withDestinationURL: realSource)
        let symlinkTarget = makeTarget(sourceURL: symlinkSource, relativePath: "F.JPG", bytes: bytes.count)
        do {
            _ = try PreCopyDuplicateChecker(destinationRoot: destRoot).probe(targets: [symlinkTarget])
            XCTFail("Expected source symlink error")
        } catch let error as IngestRuntimeError {
            XCTAssertEqual(error.phase, .plan)
            XCTAssertTrue(error.message.contains("symlink_not_allowed"))
        }

        try FileManager.default.removeItem(at: symlinkSource)
        try bytes.write(to: symlinkSource)
        let staleSizeTarget = makeTarget(sourceURL: symlinkSource, relativePath: "F.JPG", bytes: bytes.count + 10)
        try Data(repeating: 0xAA, count: bytes.count + 10).write(to: leaf.appendingPathComponent("F.JPG"))
        do {
            _ = try PreCopyDuplicateChecker(destinationRoot: destRoot).probe(targets: [staleSizeTarget])
            XCTFail("Expected source size change error")
        } catch let error as IngestRuntimeError {
            XCTAssertEqual(error.phase, .plan)
            XCTAssertTrue(error.message.contains("size changed"))
        }

        let destSymlink = leaf.appendingPathComponent("G.JPG")
        try FileManager.default.createSymbolicLink(at: destSymlink, withDestinationURL: realSource)
        let sourceG = sourceRoot.appendingPathComponent("G.JPG")
        try bytes.write(to: sourceG)
        let destSymlinkTarget = makeTarget(sourceURL: sourceG, relativePath: "G.JPG", bytes: bytes.count)
        do {
            _ = try PreCopyDuplicateChecker(destinationRoot: destRoot).probe(targets: [destSymlinkTarget])
            XCTFail("Expected destination symlink error")
        } catch let error as IngestRuntimeError {
            XCTAssertEqual(error.phase, .plan)
            XCTAssertTrue(error.message.contains("symbolic link"))
        }
    }

    func testCancelDuringReadBufferAbortsInPlan() throws {
        let size = 128 * 1024
        let bytes = makePatternData(size: size, seedByte: 0x44)
        let sourceURL = sourceRoot.appendingPathComponent("H.JPG")
        try bytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try bytes.write(to: leaf.appendingPathComponent("H.JPG"))

        final class CancelAfterFirstCheck: @unchecked Sendable {
            private let lock = NSLock()
            private var checks = 0
            func shouldCancel() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                checks += 1
                return checks >= 6
            }
        }
        let trigger = CancelAfterFirstCheck()
        let target = makeTarget(sourceURL: sourceURL, relativePath: "H.JPG", bytes: size)
        let checker = PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            configuration: .init(streamBufferBytes: 8 * 1024),
            shouldCancel: { trigger.shouldCancel() }
        )

        do {
            _ = try checker.probe(targets: [target])
            XCTFail("Expected cancellation error")
        } catch let error as IngestRuntimeError {
            XCTAssertEqual(error.phase, .plan)
            XCTAssertTrue(error.message.lowercased().contains("cancelled"))
        }
    }

    func testPerPlanLibraryHashCacheReusesHashForIdenticalInode() throws {
        let size = 100 * 1024
        let bytes = makePatternData(size: size, seedByte: 0x55)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let libFile = leaf.appendingPathComponent("SAME.JPG")
        try bytes.write(to: libFile)

        let source1 = sourceRoot.appendingPathComponent("dir1/SAME.JPG")
        let source2 = sourceRoot.appendingPathComponent("dir2/SAME.JPG")
        try FileManager.default.createDirectory(at: source1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: source1)
        try bytes.write(to: source2)

        let targets = [
            makeTarget(sourceURL: source1, relativePath: "dir1/SAME.JPG", bytes: size),
            makeTarget(sourceURL: source2, relativePath: "dir2/SAME.JPG", bytes: size),
        ]
        let result = try PreCopyDuplicateChecker(destinationRoot: destRoot).probe(targets: targets)
        XCTAssertEqual(result.duplicatesDetected, 2)
        // Second identical source hashes the library file from cache without re-reading it.
        XCTAssertEqual(result.bytesCheckedExisting, Int64(size))
    }

    func testVerifySkippedIdentitiesDetectsMissingOrModifiedFile() throws {
        let bytes = Data("verify-toctou".utf8)
        let sourceURL = sourceRoot.appendingPathComponent("T.JPG")
        try bytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let destFile = leaf.appendingPathComponent("T.JPG")
        try bytes.write(to: destFile)

        let target = makeTarget(sourceURL: sourceURL, relativePath: "T.JPG", bytes: bytes.count)
        let checker = PreCopyDuplicateChecker(destinationRoot: destRoot)
        let result = try checker.probe(targets: [target])
        let skipped = Array(result.verifiedLibraryIdentitiesByPath.values)
        XCTAssertEqual(skipped.count, 1)

        try checker.verifySkippedIdentities(skipped)

        try Data("verify-toctou!".utf8).write(to: destFile)
        XCTAssertThrowsError(try checker.verifySkippedIdentities(skipped))

        try FileManager.default.removeItem(at: destFile)
        XCTAssertThrowsError(try checker.verifySkippedIdentities(skipped))
    }

    func testLeafDirectoryGroupingPreservesDeterministicPlannerOrder() throws {
        let dirA = sourceRoot.appendingPathComponent("DCIM/100", isDirectory: true)
        let dirB = sourceRoot.appendingPathComponent("DCIM/101", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let bytes = Data("same".utf8)
        let src1 = dirA.appendingPathComponent("DUP.JPG")
        let src2 = dirB.appendingPathComponent("DUP.JPG")
        try bytes.write(to: src1)
        try bytes.write(to: src2)

        let target1 = makeTarget(sourceURL: src1, relativePath: "DCIM/100/DUP.JPG", bytes: bytes.count, camera: "cam-z")
        let target2 = makeTarget(sourceURL: src2, relativePath: "DCIM/101/DUP.JPG", bytes: bytes.count, camera: "cam-a")
        let inputs = [target1, target2]
        let originalOrder = inputs.map(\.sourceFile.candidate.relativePath)

        _ = try PreCopyDuplicateChecker(destinationRoot: destRoot).probe(targets: inputs)
        XCTAssertEqual(inputs.map(\.sourceFile.candidate.relativePath), originalOrder)
    }

    func testHeadMismatchWithPriorReceiptWarnsOnlyWhenReceiptDiffersFromDisk() throws {
        let size = 128 * 1024
        let sourceBytes = makePatternData(size: size, seedByte: 0x41)
        var diskBytes = sourceBytes
        diskBytes[0] ^= 0xFF

        let sourceURL = sourceRoot.appendingPathComponent("HEAD.JPG")
        try sourceBytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let destFile = leaf.appendingPathComponent("HEAD.JPG")
        try diskBytes.write(to: destFile)

        // Prior receipt recorded sourceBytes (differs from diskBytes) -> MUST warn and read full tail.
        try writePriorReceipt(
            sessionID: "prior-rot",
            entries: [(finalPath: destFile.path, hash: sha256Hex(sourceBytes), eventType: "FILE_COMMITTED")]
        )
        let baselineFDs = countOpenFileDescriptors()
        let target = makeTarget(sourceURL: sourceURL, relativePath: "HEAD.JPG", bytes: size)
        let rotatedResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [target])
        XCTAssertEqual(rotatedResult.duplicatesDetected, 0)
        XCTAssertEqual(rotatedResult.bytesCheckedExisting, Int64(size))
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.count, 1)
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.receiptHashSHA256, sha256Hex(sourceBytes))
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.diskHashSHA256, sha256Hex(diskBytes))
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.receiptSessionID, "prior-rot")
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)

        // Prior receipt recorded diskBytes (matches disk) -> intact same-size collision, NO warning.
        try writePriorReceipt(
            sessionID: "prior-intact",
            timestamp: "2026-07-02T10:00:00Z",
            entries: [(finalPath: destFile.path, hash: sha256Hex(diskBytes), eventType: "FILE_COMMITTED")]
        )
        let intactResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [target])
        XCTAssertEqual(intactResult.duplicatesDetected, 0)
        XCTAssertEqual(intactResult.bytesCheckedExisting, Int64(size))
        XCTAssertTrue(intactResult.libraryFileHashChangedWarnings.isEmpty)
    }

    func testTailMismatchWithPriorReceiptWarnsOnlyWhenReceiptDiffersFromDisk() throws {
        let size = 128 * 1024
        let sourceBytes = makePatternData(size: size, seedByte: 0x51)
        var diskBytes = sourceBytes
        diskBytes[size - 19] ^= 0x01

        let sourceURL = sourceRoot.appendingPathComponent("TAIL.JPG")
        try sourceBytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let destFile = leaf.appendingPathComponent("TAIL.JPG")
        try diskBytes.write(to: destFile)

        try writePriorReceipt(
            sessionID: "prior-tail-rot",
            entries: [(finalPath: destFile.path, hash: sha256Hex(sourceBytes), eventType: "FILE_COMMITTED")]
        )
        let target = makeTarget(sourceURL: sourceURL, relativePath: "TAIL.JPG", bytes: size)
        let rotatedResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [target])
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.count, 1)
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.receiptSessionID, "prior-tail-rot")

        try writePriorReceipt(
            sessionID: "prior-tail-intact",
            timestamp: "2026-07-02T10:00:00Z",
            entries: [(finalPath: destFile.path, hash: sha256Hex(diskBytes), eventType: "FILE_COMMITTED")]
        )
        let intactResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [target])
        XCTAssertTrue(intactResult.libraryFileHashChangedWarnings.isEmpty)
    }

    func testSuffixChainHeadMatchTailMismatchWithPriorReceiptWarnsOnlyWhenReceiptDiffersFromDisk() throws {
        let size = 128 * 1024
        let sourceBytes = makePatternData(size: size, seedByte: 0x61)
        var headCorruptedBytes = sourceBytes
        headCorruptedBytes[0] ^= 0xFF
        var tailCorruptedBytes = sourceBytes
        tailCorruptedBytes[size - 19] ^= 0x01

        let sourceURL = sourceRoot.appendingPathComponent("CHAIN.JPG")
        try sourceBytes.write(to: sourceURL)
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        // Suffix 0 fails head probe, setting sourceHeadSlice while leaving sourceHashesByPath empty.
        try headCorruptedBytes.write(to: leaf.appendingPathComponent("CHAIN.JPG"))
        // Suffix 1 matches the 64 KiB head slice and fails full-hash equality in branch 3.
        let destFileSuffix1 = leaf.appendingPathComponent("CHAIN-1.JPG")
        try tailCorruptedBytes.write(to: destFileSuffix1)

        try writePriorReceipt(
            sessionID: "prior-chain-rot",
            entries: [(finalPath: destFileSuffix1.path, hash: sha256Hex(sourceBytes), eventType: "FILE_COMMITTED")]
        )
        let baselineFDs = countOpenFileDescriptors()
        let target = makeTarget(sourceURL: sourceURL, relativePath: "CHAIN.JPG", bytes: size)
        let rotatedResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [target])

        XCTAssertEqual(rotatedResult.duplicatesDetected, 0)
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.count, 1)
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.finalPath, destFileSuffix1.path)
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.receiptHashSHA256, sha256Hex(sourceBytes))
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.diskHashSHA256, sha256Hex(tailCorruptedBytes))
        XCTAssertEqual(rotatedResult.libraryFileHashChangedWarnings.first?.receiptSessionID, "prior-chain-rot")
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)

        try writePriorReceipt(
            sessionID: "prior-chain-intact",
            timestamp: "2026-07-02T10:00:00Z",
            entries: [(finalPath: destFileSuffix1.path, hash: sha256Hex(tailCorruptedBytes), eventType: "FILE_COMMITTED")]
        )
        let intactResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [target])
        XCTAssertTrue(intactResult.libraryFileHashChangedWarnings.isEmpty)
    }

    func testPriorReceiptLookupDeduplicatesWarningsAndSkipsBadReceiptEntries() throws {
        let dirA = sourceRoot.appendingPathComponent("DCIM/100", isDirectory: true)
        let dirB = sourceRoot.appendingPathComponent("DCIM/101", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let sourceBytes = Data("original-bytes-payload".utf8)
        let diskBytes = Data("corrupted-bytes-payloa".utf8)
        XCTAssertEqual(sourceBytes.count, diskBytes.count)

        let srcA = dirA.appendingPathComponent("DUP.JPG")
        let srcB = dirB.appendingPathComponent("DUP.JPG")
        try sourceBytes.write(to: srcA)
        try sourceBytes.write(to: srcB)

        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let destFile = leaf.appendingPathComponent("DUP.JPG")
        try diskBytes.write(to: destFile)

        let receiptsDir = destRoot.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)

        // AppleDouble, truncated garbage, and symlink must be skipped cleanly without leaking FDs.
        try Data("garbage".utf8).write(to: receiptsDir.appendingPathComponent("._appledouble.ndjson"))
        try Data("{truncated".utf8).write(to: receiptsDir.appendingPathComponent("00-bad.ndjson"))
        let outsideFile = tempRoot.appendingPathComponent("outside.ndjson")
        try Data("outside".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: receiptsDir.appendingPathComponent("01-link.ndjson"),
            withDestinationURL: outsideFile
        )

        try writePriorReceipt(
            sessionID: "02-valid",
            entries: [(finalPath: destFile.path, hash: sha256Hex(sourceBytes), eventType: "FILE_COMMITTED")]
        )

        let baselineFDs = countOpenFileDescriptors()
        let t1 = makeTarget(sourceURL: srcA, relativePath: "DCIM/100/DUP.JPG", bytes: sourceBytes.count)
        let t2 = makeTarget(sourceURL: srcB, relativePath: "DCIM/101/DUP.JPG", bytes: sourceBytes.count)
        let result = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            priorReceiptHashLookup: ArchiveReceiptHashLookup(destinationRoot: destRoot, excludedSessionID: "current")
        ).probe(targets: [t1, t2])
        XCTAssertEqual(result.libraryFileHashChangedWarnings.count, 1)
        XCTAssertEqual(result.libraryFileHashChangedWarnings.first?.receiptSessionID, "02-valid")
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)
    }

    private func writePriorReceipt(
        sessionID: String,
        timestamp: String = "2026-07-01T10:00:00Z",
        filmModeUsed: Bool = false,
        entries: [(finalPath: String, hash: String, eventType: String)]
    ) throws {
        let receiptsDir = destRoot.appendingPathComponent("_ingest_receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)

        var lines: [Data] = []
        lines.append(try JSONSerialization.data(withJSONObject: [
            "session_id": sessionID,
            "event_index": 1,
            "event_type": "SESSION_STARTED",
            "phase": "scan",
            "timestamp": timestamp,
            "data": [
                "destination": destRoot.path,
                "dry_run": false,
                "film_mode": ["used": filmModeUsed],
            ],
        ], options: [.sortedKeys]))

        for (offset, entry) in entries.enumerated() {
            let phase = entry.eventType == "FILE_COMMITTED" ? "commit" : "plan"
            let relativeFinalPath = LibraryPathNormalizer.relativePath(of: entry.finalPath, under: destRoot.path) ?? entry.finalPath
            var data: [String: Any] = [
                "hash_sha256": entry.hash,
            ]
            if entry.eventType == "FILE_COMMITTED" {
                data["final_path"] = relativeFinalPath
                data["verified"] = true
            } else {
                data["duplicate_of_path"] = relativeFinalPath
            }
            lines.append(try JSONSerialization.data(withJSONObject: [
                "session_id": sessionID,
                "event_index": offset + 2,
                "event_type": entry.eventType,
                "phase": phase,
                "timestamp": timestamp,
                "data": data,
            ], options: [.sortedKeys]))
        }

        let payload = lines.map { $0 + Data([0x0A]) }.reduce(Data(), +)
        try payload.write(to: receiptsDir.appendingPathComponent("\(sessionID).ndjson"))
    }

    func testPreCopyDuplicateCheckerReusesStreamBuffersAcrossFiles() throws {
        let leaf = destRoot.appendingPathComponent("2024/202402/cam/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)

        // Files <= 64 KiB headProbeBytes never check out from the streaming buffer pool.
        var smallTargets: [DestinationPathPlanner.BasePathTarget] = []
        for index in 0..<3 {
            let name = "SMALL_\(index).JPG"
            let bytes = makePatternData(size: 16 * 1024, seedByte: UInt8(0x10 + index))
            let src = sourceRoot.appendingPathComponent(name)
            try bytes.write(to: src)
            try bytes.write(to: leaf.appendingPathComponent(name))
            smallTargets.append(makeTarget(sourceURL: src, relativePath: name, bytes: bytes.count))
        }
        let smallPool = ReusableIOBufferPool(bufferSize: 16 * 1024)
        let smallResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            configuration: .init(streamBufferBytes: 16 * 1024, physicalDiskRelation: .samePhysicalDisk),
            streamBufferPool: smallPool
        ).probe(targets: smallTargets)
        XCTAssertEqual(smallResult.duplicatesDetected, 3)
        XCTAssertEqual(smallPool.allocatedBufferCount, 0)

        // Files > 64 KiB reuse 1 stream buffer on .samePhysicalDisk and at most 2 on .separatePhysicalDisks.
        var largeTargets: [DestinationPathPlanner.BasePathTarget] = []
        for index in 0..<4 {
            let name = "LARGE_\(index).JPG"
            let bytes = makePatternData(size: 96 * 1024, seedByte: UInt8(0x60 + index))
            let src = sourceRoot.appendingPathComponent(name)
            try bytes.write(to: src)
            try bytes.write(to: leaf.appendingPathComponent(name))
            largeTargets.append(makeTarget(sourceURL: src, relativePath: name, bytes: bytes.count))
        }

        let sameDiskPool = ReusableIOBufferPool(bufferSize: 16 * 1024)
        let sameDiskResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            configuration: .init(streamBufferBytes: 16 * 1024, physicalDiskRelation: .samePhysicalDisk),
            streamBufferPool: sameDiskPool
        ).probe(targets: largeTargets)
        XCTAssertEqual(sameDiskResult.duplicatesDetected, 4)
        XCTAssertEqual(sameDiskPool.allocatedBufferCount, 1)

        let separateDiskPool = ReusableIOBufferPool(bufferSize: 16 * 1024)
        let separateDiskResult = try PreCopyDuplicateChecker(
            destinationRoot: destRoot,
            configuration: .init(streamBufferBytes: 16 * 1024, physicalDiskRelation: .separatePhysicalDisks),
            streamBufferPool: separateDiskPool
        ).probe(targets: largeTargets)
        XCTAssertEqual(separateDiskResult.duplicatesDetected, 4)
        XCTAssertGreaterThanOrEqual(separateDiskPool.allocatedBufferCount, 1)
        XCTAssertLessThanOrEqual(separateDiskPool.allocatedBufferCount, 2)
    }

    private func makeTarget(
        sourceURL: URL,
        relativePath: String,
        bytes: Int,
        camera: String = "cam"
    ) -> DestinationPathPlanner.BasePathTarget {
        let mtime = Date(timeIntervalSince1970: 1_708_516_800)
        let candidate = MediaCandidate(
            absolutePath: sourceURL.path,
            relativePath: relativePath,
            mediaType: .photo,
            sizeBytes: Int64(bytes),
            mtime: mtime,
            photoMetadata: PhotoMetadata(
                captureDateTime: mtime,
                captureDateSource: .dateTimeOriginal,
                cameraMake: nil,
                cameraModel: camera,
                cameraSerial: nil
            )
        )
        let sourceFile = DestinationPathPlanner.SourceFile(candidate: candidate, cameraLabel: camera)
        return DestinationPathPlanner().resolveBasePaths(destRoot: destRoot, files: [sourceFile])[0]
    }

    private func makePatternData(size: Int, seedByte: UInt8) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        for index in 0..<size {
            bytes[index] = seedByte &+ UInt8((index * 31 + 7) & 0xFF)
        }
        return Data(bytes)
    }

    private func sha256Hex(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { rawBuffer in
            _ = CC_SHA256(rawBuffer.baseAddress, CC_LONG(rawBuffer.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func countOpenFileDescriptors() -> Int {
        var count = 0
        for fd in Int32(0)..<Int32(1024) {
            if fcntl(fd, F_GETFD) != -1 {
                count += 1
            }
        }
        return count
    }
}
