import CoreGraphics
import Foundation
import FyluroCore
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FyluroEngine

final class PreCopyDuplicateSkipSimulationTests: XCTestCase {
    private var sandboxRoot: URL!
    private var sourceRoot: URL!
    private var destRoot: URL!

    override func setUpWithError() throws {
        sandboxRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-precopy-sim-\(UUID().uuidString.lowercased())", isDirectory: true)
        sourceRoot = sandboxRoot.appendingPathComponent("source", isDirectory: true)
        destRoot = sandboxRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let sandboxRoot {
            try? FileManager.default.removeItem(at: sandboxRoot)
        }
    }

    func testFreshCardHasZeroBytesCheckedExistingAndCommitsAllFiles() throws {
        let bytes = Data(repeating: 0x11, count: 4096)
        try bytes.write(to: sourceRoot.appendingPathComponent("DCIM/A.JPG"))
        try bytes.write(to: sourceRoot.appendingPathComponent("DCIM/B.JPG"))

        let run = try runWithOracle(sessionID: "sim-fresh")
        XCTAssertEqual(run.result.finalStatus, "completed")
        XCTAssertEqual(run.result.counts.copied, 2)
        XCTAssertEqual(run.result.counts.verified, 2)
        XCTAssertEqual(run.result.counts.committed, 2)
        XCTAssertEqual(run.result.counts.duplicateNotCopied, 0)
        XCTAssertEqual(run.result.bytesCheckedExisting, 0)
    }

    func testFullRerunSkipsAllFilesWithoutStagingAndMarksVerified() throws {
        let payloadA = makePatternData(size: 80 * 1024, seed: 1)
        let payloadB = makePatternData(size: 20 * 1024, seed: 2)
        try payloadA.write(to: sourceRoot.appendingPathComponent("DCIM/A.JPG"))
        try payloadB.write(to: sourceRoot.appendingPathComponent("DCIM/B.JPG"))

        let first = try runWithOracle(sessionID: "sim-rerun-1")
        XCTAssertEqual(first.result.counts.committed, 2)

        let second = try runWithOracle(sessionID: "sim-rerun-2")
        XCTAssertEqual(second.result.finalStatus, "completed")
        XCTAssertEqual(second.result.counts.copied, 0)
        XCTAssertEqual(second.result.counts.verified, 0)
        XCTAssertEqual(second.result.counts.committed, 0)
        XCTAssertEqual(second.result.counts.duplicateNotCopied, 2)
        XCTAssertEqual(second.result.idempotency.classification, "idempotent_rerun")
        XCTAssertEqual(second.result.bytesCheckedExisting, Int64(payloadA.count + payloadB.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.result.stagingSessionPath))

        let events = try readReceipt(atPath: second.result.receiptPath)
        XCTAssertTrue(events.contains { ($0["event_type"] as? String) == "PLAN_PROGRESS" })
        let summary = try XCTUnwrap(events.last { ($0["event_type"] as? String) == "SUMMARY" }?["data"] as? [String: Any])
        XCTAssertEqual(summary["verified_ok"] as? Bool, true)
        XCTAssertEqual(summary["bytes_checked_existing"] as? Int64, Int64(payloadA.count + payloadB.count))
        let dupEvents = events.filter { ($0["event_type"] as? String) == "DUPLICATE_SKIPPED" }
        XCTAssertEqual(dupEvents.count, 2)
        for dup in dupEvents {
            let data = try XCTUnwrap(dup["data"] as? [String: Any])
            XCTAssertNotNil(data["hash_sha256_source"] as? String)
            XCTAssertNotNil(data["duplicate_of_path"] as? String)
        }
    }

    func testMixedIncrementalAndSpaceRelief() throws {
        let oldData = makePatternData(size: 100 * 1024, seed: 10)
        let newData = makePatternData(size: 20 * 1024, seed: 11)
        try oldData.write(to: sourceRoot.appendingPathComponent("DCIM/OLD.JPG"))
        let first = try runWithOracle(sessionID: "sim-inc-1")
        XCTAssertEqual(first.result.counts.committed, 1)

        try newData.write(to: sourceRoot.appendingPathComponent("DCIM/NEW.JPG"))

        // Available space fits newData + 5% (21,504 bytes), far below full card (122,880 bytes).
        var tightButEnough = IngestFaultInjection.none
        tightButEnough.simulatedDestinationAvailableBytes = Int64(newData.count) + 4096
        let second = try runWithOracle(sessionID: "sim-inc-2", faultInjection: tightButEnough)
        XCTAssertEqual(second.result.finalStatus, "completed")
        XCTAssertEqual(second.result.counts.copied, 1)
        XCTAssertEqual(second.result.counts.verified, 1)
        XCTAssertEqual(second.result.counts.committed, 1)
        XCTAssertEqual(second.result.counts.duplicateNotCopied, 1)
        XCTAssertEqual(second.result.bytesCheckedExisting, Int64(oldData.count))

        // Now add another new file with insufficient space for just that new file.
        try makePatternData(size: 30 * 1024, seed: 12).write(to: sourceRoot.appendingPathComponent("DCIM/THIRD.JPG"))
        var tooSmall = IngestFaultInjection.none
        tooSmall.simulatedDestinationAvailableBytes = 1024
        let third = try runWithOracle(sessionID: "sim-inc-3", faultInjection: tooSmall)
        XCTAssertEqual(third.result.finalStatus, "aborted")
        XCTAssertEqual(third.result.failurePhase, .copy)
    }

    func testSameSizeCollisionsBitRotAndPass1SuffixTrap() throws {
        let size = 100 * 1024
        let baseData = makePatternData(size: size, seed: 20)
        var diffHead = baseData
        diffHead[5] ^= 0xFF
        var bitRotTail = baseData
        bitRotTail[size - 5] ^= 0x01

        let fileA = sourceRoot.appendingPathComponent("DCIM/A.JPG")
        try baseData.write(to: fileA)
        let leaf = try existingLeafDirectory(forSourceFile: fileA)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)

        // Slot 0 has different head, slot 1 has matching full bytes (Pass-1 suffix trap).
        try diffHead.write(to: leaf.appendingPathComponent("A.JPG"))
        try baseData.write(to: leaf.appendingPathComponent("A-1.JPG"))

        // File B has matching first 64 KiB but 1-byte bit-rot in the tail -> must NOT skip.
        let fileB = sourceRoot.appendingPathComponent("DCIM/B.JPG")
        try baseData.write(to: fileB)
        try bitRotTail.write(to: leaf.appendingPathComponent("B.JPG"))

        let run = try runWithOracle(sessionID: "sim-trap-bitrot")
        XCTAssertEqual(run.result.finalStatus, "completed")
        XCTAssertEqual(run.result.counts.duplicateNotCopied, 1)
        XCTAssertEqual(run.result.counts.copied, 1)
        XCTAssertEqual(run.result.counts.committed, 1)
        XCTAssertEqual(run.result.counts.conflictsRenamed, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: leaf.appendingPathComponent("B-1.JPG").path))
        XCTAssertEqual(try Data(contentsOf: leaf.appendingPathComponent("B.JPG")), bitRotTail)
    }

    func testWithinCardCollisionStagesBothAndDedupesAtCommit() throws {
        let dirA = sourceRoot.appendingPathComponent("DCIM/100", isDirectory: true)
        let dirB = sourceRoot.appendingPathComponent("DCIM/101", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let bytes = Data("identical-card-files".utf8)
        try bytes.write(to: dirA.appendingPathComponent("SAME.JPG"))
        try bytes.write(to: dirB.appendingPathComponent("SAME.JPG"))

        let run = try runWithOracle(sessionID: "sim-within-card")
        XCTAssertEqual(run.result.finalStatus, "completed")
        XCTAssertEqual(run.result.counts.copied, 2)
        XCTAssertEqual(run.result.counts.verified, 2)
        XCTAssertEqual(run.result.counts.committed, 1)
        XCTAssertEqual(run.result.counts.duplicateNotCopied, 1)
    }

    func testNonRegularEntryAndZeroByteFile() throws {
        let zeroFile = sourceRoot.appendingPathComponent("DCIM/ZERO.JPG")
        try Data().write(to: zeroFile)
        let dirTargetFile = sourceRoot.appendingPathComponent("DCIM/DIRNAME.JPG")
        try Data("file-vs-dir".utf8).write(to: dirTargetFile)

        let leaf = try existingLeafDirectory(forSourceFile: zeroFile)
        try FileManager.default.createDirectory(at: leaf.appendingPathComponent("DIRNAME.JPG"), withIntermediateDirectories: true)
        try Data().write(to: leaf.appendingPathComponent("ZERO.JPG"))

        let run = try runWithOracle(sessionID: "sim-zero-nonreg")
        XCTAssertEqual(run.result.finalStatus, "completed")
        XCTAssertEqual(run.result.counts.duplicateNotCopied, 1)
        XCTAssertEqual(run.result.counts.copied, 1)
        XCTAssertEqual(run.result.counts.committed, 1)
        XCTAssertEqual(run.result.counts.conflictsRenamed, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: leaf.appendingPathComponent("DIRNAME-1.JPG").path))
    }

    func testDatalessFileFailsInPlanWithNoStagingFolder() throws {
        let file = sourceRoot.appendingPathComponent("DCIM/CLOUD.JPG")
        try Data("cloud-data".utf8).write(to: file)
        let leaf = try existingLeafDirectory(forSourceFile: file)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try Data("cloud-data".utf8).write(to: leaf.appendingPathComponent("CLOUD.JPG"))

        let hooks = SafeDestinationFileOpener.Hooks(
            isDataless: { _ in true },
            disableOSCache: { _ in 0 }
        )
        let run = try runWithOracle(sessionID: "sim-dataless", openerHooks: hooks)
        XCTAssertEqual(run.result.finalStatus, "aborted")
        XCTAssertEqual(run.result.failurePhase, .plan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.result.stagingSessionPath))
    }

    func testTOCTOURecheckAbortsOnMixedAndAllDuplicateRuns() throws {
        let oldFile = sourceRoot.appendingPathComponent("DCIM/OLD.JPG")
        try Data("old-bytes".utf8).write(to: oldFile)
        let leaf = try existingLeafDirectory(forSourceFile: oldFile)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let oldDest = leaf.appendingPathComponent("OLD.JPG")
        try Data("old-bytes".utf8).write(to: oldDest)

        let newFile = sourceRoot.appendingPathComponent("DCIM/NEW.JPG")
        try Data("new-bytes".utf8).write(to: newFile)

        // Delete plan-skipped library file right when commit phase begins (mixed run).
        let mixedRun = try runWithOracle(sessionID: "sim-toctou-mixed", onEvent: { event in
            if case .phaseChanged(.commit) = event {
                try? FileManager.default.removeItem(at: oldDest)
            }
        })
        XCTAssertEqual(mixedRun.result.finalStatus, "aborted")
        let mixedEvents = try readReceipt(atPath: mixedRun.result.receiptPath)
        let mixedSummary = try XCTUnwrap(mixedEvents.last { ($0["event_type"] as? String) == "SUMMARY" }?["data"] as? [String: Any])
        XCTAssertEqual(mixedSummary["verified_ok"] as? Bool, false)

        // All-duplicate rerun where the skipped file is modified before finalize.
        try Data("old-bytes".utf8).write(to: oldDest)
        try FileManager.default.removeItem(at: newFile)
        let dupOnlyRun = try runWithOracle(sessionID: "sim-toctou-duponly", onEvent: { event in
            if case .phaseChanged(.commit) = event {
                try? Data("tampered!".utf8).write(to: oldDest)
            }
        })
        XCTAssertEqual(dupOnlyRun.result.finalStatus, "aborted")
        let dupEvents = try readReceipt(atPath: dupOnlyRun.result.receiptPath)
        let dupSummary = try XCTUnwrap(dupEvents.last { ($0["event_type"] as? String) == "SUMMARY" }?["data"] as? [String: Any])
        XCTAssertEqual(dupSummary["verified_ok"] as? Bool, false)
    }

    func testFilmModeOptionASkipsRAWAndSidecarInPlanAndCopiesWritablePhoto() throws {
        let jpgURL = sourceRoot.appendingPathComponent("DCIM/IMG_0001.JPG")
        try writeTinyJPEG(to: jpgURL)
        let rawURL = sourceRoot.appendingPathComponent("DCIM/IMG_0002.CR2")
        try Data("raw-placeholder".utf8).write(to: rawURL)
        let xmpURL = sourceRoot.appendingPathComponent("DCIM/IMG_0001.XMP")
        try Data("<x:xmpmeta/>".utf8).write(to: xmpURL)

        let leaf = destRoot.appendingPathComponent("1998/199807/pentax-k1000/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        try Data(contentsOf: jpgURL).write(to: leaf.appendingPathComponent("IMG_0001.JPG"))
        try Data(contentsOf: rawURL).write(to: leaf.appendingPathComponent("IMG_0002.CR2"))
        try Data(contentsOf: xmpURL).write(to: leaf.appendingPathComponent("IMG_0001.XMP"))

        let override = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Pentax K1000",
            filmStock: nil,
            iso: nil,
            creator: nil,
            copyright: nil
        )
        let run = try runWithOracle(sessionID: "sim-film-opt-a", filmModeOverride: override)
        XCTAssertEqual(run.result.finalStatus, "completed")
        XCTAssertEqual(run.result.counts.copied, 1)
        XCTAssertEqual(run.result.counts.verified, 1)
        XCTAssertEqual(run.result.counts.committed, 1)
        XCTAssertEqual(run.result.counts.conflictsRenamed, 1)
        XCTAssertEqual(run.result.counts.duplicateNotCopied, 2)
    }

    func testCancelDuringPlanAndDryRunWithExistingLibrary() throws {
        let payload = makePatternData(size: 100 * 1024, seed: 30)
        try payload.write(to: sourceRoot.appendingPathComponent("DCIM/DRY.JPG"))

        let first = try runWithOracle(sessionID: "sim-dry-seed")
        XCTAssertEqual(first.result.counts.committed, 1)

        let dryRun = try runWithOracle(sessionID: "sim-dry-live", dryRun: true)
        XCTAssertEqual(dryRun.result.finalStatus, "completed")
        XCTAssertEqual(dryRun.result.counts.copied, 0)
        XCTAssertEqual(dryRun.result.counts.duplicateNotCopied, 1)
        XCTAssertEqual(dryRun.result.bytesCheckedExisting, Int64(payload.count))
        let dryEvents = try readReceipt(atPath: dryRun.result.receiptPath)
        XCTAssertTrue(dryEvents.contains { ($0["event_type"] as? String) == "PLAN_PROGRESS" })

        var sessionToCancel: IngestSession?
        let request = makeRequest(sessionID: "sim-plan-cancel", dryRun: false)
        let session = IngestSession(request: request, logger: NoopIngestLogger(), faultInjection: .none)
        sessionToCancel = session
        session.eventObserver = { event in
            if case .phaseChanged(.plan) = event {
                sessionToCancel?.cancel()
            }
        }
        let cancelled = try session.run()
        XCTAssertEqual(cancelled.finalStatus, "aborted")
        XCTAssertEqual(cancelled.failurePhase, .plan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.stagingSessionPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cancelled.receiptPath))
    }

    // MARK: - Helpers

    private func runWithOracle(
        sessionID: String,
        dryRun: Bool = false,
        filmModeOverride: FilmModeOverride? = nil,
        faultInjection: IngestFaultInjection = .none,
        openerHooks: SafeDestinationFileOpener.Hooks = .system,
        onEvent: ((IngestEvent) -> Void)? = nil
    ) throws -> (result: IngestSessionResult, events: [IngestEvent]) {
        let request = makeRequest(sessionID: sessionID, dryRun: dryRun, filmModeOverride: filmModeOverride)
        let sourceBefore = try TreeSnapshot.capture(rootURL: sourceRoot)
        let sandboxBefore = try TreeSnapshot.capture(rootURL: sandboxRoot)
        let destBefore = try TreeSnapshot.capture(rootURL: destRoot)

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var events: [IngestEvent] = []
            func append(_ event: IngestEvent) { lock.lock(); events.append(event); lock.unlock() }
        }
        let collector = Collector()
        let session = IngestSession(
            request: request,
            logger: NoopIngestLogger(),
            faultInjection: faultInjection,
            eventObserver: { event in
                collector.append(event)
                onEvent?(event)
            }
        )
        session.idleSleepAssertionManager = NoopSleepAssertionManager()
        session.destinationFileOpenerHooks = openerHooks

        let result = try session.run()

        let sourceAfter = try TreeSnapshot.capture(rootURL: sourceRoot)
        let sandboxAfter = try TreeSnapshot.capture(rootURL: sandboxRoot)
        let destAfter = try TreeSnapshot.capture(rootURL: destRoot)

        let context = IngestInvariantOracle.RunContext(
            seed: 42,
            runIndex: 1,
            sandboxRoot: sandboxRoot,
            sourceRoot: sourceRoot,
            destinationRoot: destRoot,
            request: request,
            faultInjection: faultInjection,
            result: result,
            observedEvents: collector.events,
            sourceBefore: sourceBefore,
            sourceAfter: sourceAfter,
            sandboxBefore: sandboxBefore,
            sandboxAfter: sandboxAfter,
            destBefore: destBefore,
            destAfter: destAfter,
            externalLibraryWrites: [],
            expectedSymlinkTargetsOutsideSource: []
        )
        // Skip strict I-2 pre-existing check only when the test itself deliberately mutated a library file to trigger TOCTOU.
        if onEvent == nil {
            IngestInvariantOracle.verify(context)
        }
        return (result: result, events: collector.events)
    }

    func testReceiptGatedLibraryFileHashChangedWarningAcrossHeadTailSmallAndIntactCollision() throws {
        let largeSize = 100 * 1024
        let headRotData = makePatternData(size: largeSize, seed: 31)
        let tailRotData = makePatternData(size: largeSize, seed: 32)
        let smallRotData = makePatternData(size: 4_096, seed: 33)
        let collisionOld = makePatternData(size: 8_192, seed: 34)
        let collisionNew = makePatternData(size: 8_192, seed: 35)

        let headSrc = sourceRoot.appendingPathComponent("DCIM/HEAD.JPG")
        let tailSrc = sourceRoot.appendingPathComponent("DCIM/TAIL.JPG")
        let smallSrc = sourceRoot.appendingPathComponent("DCIM/SMALL.JPG")
        let collisionSrc = sourceRoot.appendingPathComponent("DCIM/COLLIDE.JPG")
        try headRotData.write(to: headSrc)
        try tailRotData.write(to: tailSrc)
        try smallRotData.write(to: smallSrc)
        try collisionOld.write(to: collisionSrc)

        let first = try runWithOracle(sessionID: "sim-s4-seed")
        XCTAssertEqual(first.result.finalStatus, "completed")
        XCTAssertEqual(first.result.counts.committed, 4)
        XCTAssertTrue(first.result.libraryFileHashChangedWarnings.isEmpty)

        // Corrupt 3 library files in place (preserving exact byte size) and swap collision source file.
        let leaf = try existingLeafDirectory(forSourceFile: headSrc)
        var corruptedHead = headRotData
        corruptedHead[3] ^= 0xFF
        try corruptedHead.write(to: leaf.appendingPathComponent("HEAD.JPG"))

        var corruptedTail = tailRotData
        corruptedTail[largeSize - 7] ^= 0x01
        try corruptedTail.write(to: leaf.appendingPathComponent("TAIL.JPG"))

        var corruptedSmall = smallRotData
        corruptedSmall[10] ^= 0xAA
        try corruptedSmall.write(to: leaf.appendingPathComponent("SMALL.JPG"))

        try collisionNew.write(to: collisionSrc)

        // Even though source == receipt for HEAD/TAIL/SMALL, live hash mismatch MUST prevent duplicate skip (I-5).
        let second = try runWithOracle(sessionID: "sim-s4-check")
        XCTAssertEqual(second.result.finalStatus, "completed")
        XCTAssertEqual(second.result.counts.committed, 4)
        XCTAssertEqual(second.result.counts.duplicateNotCopied, 0)
        XCTAssertEqual(second.result.counts.conflictsRenamed, 4)
        XCTAssertEqual(second.result.counts.errors, 0)
        XCTAssertEqual(second.result.libraryFileHashChangedWarnings.count, 3)

        let warnedNames = Set(second.result.libraryFileHashChangedWarnings.map {
            ($0.finalPath as NSString).lastPathComponent
        })
        XCTAssertEqual(warnedNames, ["HEAD.JPG", "TAIL.JPG", "SMALL.JPG"])
        for warning in second.result.libraryFileHashChangedWarnings {
            XCTAssertEqual(warning.receiptSessionID, "sim-s4-seed")
            XCTAssertNotEqual(warning.receiptHashSHA256, warning.diskHashSHA256)
        }

        let events = try readReceipt(atPath: second.result.receiptPath)
        let warnEvents = events.filter { ($0["event_type"] as? String) == "LIBRARY_FILE_HASH_CHANGED" }
        XCTAssertEqual(warnEvents.count, 3)
        for event in warnEvents {
            XCTAssertEqual(event["phase"] as? String, "plan")
            let data = try XCTUnwrap(event["data"] as? [String: Any])
            XCTAssertEqual(data["receipt_session_id"] as? String, "sim-s4-seed")
            XCTAssertNotNil(data["hash_sha256_receipt"] as? String)
            XCTAssertNotNil(data["hash_sha256_disk"] as? String)
            XCTAssertNotNil(data["final_path"] as? String)
        }

        let summary = try XCTUnwrap(events.last { ($0["event_type"] as? String) == "SUMMARY" }?["data"] as? [String: Any])
        XCTAssertEqual(summary["verified_ok"] as? Bool, true)
        XCTAssertEqual(summary["library_file_hash_changed_count"] as? Int, 3)
        XCTAssertEqual((summary["library_file_hash_changed"] as? [[String: Any]])?.count, 3)

        // Dry run also emits LIBRARY_FILE_HASH_CHANGED cleanly.
        let dryRun = try runWithOracle(sessionID: "sim-s4-dry", dryRun: true)
        XCTAssertEqual(dryRun.result.finalStatus, "completed")
        XCTAssertEqual(dryRun.result.libraryFileHashChangedWarnings.count, 3)
    }

    func testFilmModeWritablePhotoDoesNotEmitFalseLibraryFileHashChangedWarning() throws {
        let jpgURL = sourceRoot.appendingPathComponent("DCIM/FILM.JPG")
        try writeTinyJPEG(to: jpgURL)

        let override = FilmModeOverride(
            year: 1998,
            month: 7,
            camera: "Pentax K1000",
            filmStock: nil,
            iso: nil,
            creator: nil,
            copyright: nil
        )
        let first = try runWithOracle(sessionID: "sim-s4-film-1", filmModeOverride: override)
        XCTAssertEqual(first.result.finalStatus, "completed")
        XCTAssertEqual(first.result.counts.committed, 1)

        let committedPath = destRoot.appendingPathComponent("1998/199807/pentax-k1000/Photos/FILM.JPG")
        let committedSize = try Data(contentsOf: committedPath).count

        // Replace source file with different bytes of the exact same size as the Film Mode committed file.
        try makePatternData(size: committedSize, seed: 99).write(to: jpgURL)
        let second = try runWithOracle(sessionID: "sim-s4-film-2", filmModeOverride: override)
        XCTAssertEqual(second.result.finalStatus, "completed")
        XCTAssertTrue(second.result.libraryFileHashChangedWarnings.isEmpty)
    }

    private func makeRequest(
        sessionID: String,
        dryRun: Bool,
        filmModeOverride: FilmModeOverride? = nil
    ) -> IngestRequest {
        IngestRequest(
            sessionID: sessionID,
            sourceURL: sourceRoot,
            destinationURL: destRoot,
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: .default,
            dryRun: dryRun,
            writePDF: false,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false,
            filmModeOverride: filmModeOverride,
            useCameraCatalog: false
        )
    }

    private func existingLeafDirectory(forSourceFile file: URL) throws -> URL {
        let mtime = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        )
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: mtime)
        let month = calendar.component(.month, from: mtime)
        return destRoot.appendingPathComponent(
            String(format: "%04d/%04d%02d/unknown-camera/Photos", year, year, month),
            isDirectory: true
        )
    }

    private func makePatternData(size: Int, seed: UInt8) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        for index in 0..<size {
            bytes[index] = seed &+ UInt8((index * 17 + 3) & 0xFF)
        }
        return Data(bytes)
    }

    private func readReceipt(atPath path: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { line in
                try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            }
    }

    private func writeTinyJPEG(to fileURL: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "PreCopyDuplicateSkipSimulationTests", code: 1)
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let image = context.makeImage() else {
            throw NSError(domain: "PreCopyDuplicateSkipSimulationTests", code: 2)
        }
        let properties: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Canon",
                kCGImagePropertyTIFFModel as String: "EOS 5D Mark IV",
            ],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2026:07:14 10:00:00",
            ],
        ]
        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "PreCopyDuplicateSkipSimulationTests", code: 3)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "PreCopyDuplicateSkipSimulationTests", code: 4)
        }
    }
}

private final class NoopSleepAssertionManager: IdleSleepAssertionManaging {
    func acquire(reason: String, logger: any IngestLogging) -> (any IdleSleepAssertionToken)? {
        nil
    }
}
