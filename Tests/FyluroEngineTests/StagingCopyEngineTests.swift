import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroEngine

final class StagingCopyEngineTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-copy-engine-tests-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(unique, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // KI-1: the hidden temporary name must not depend on the filename length.
    // 254 bytes is a legal name on APFS, HFS+ and exFAT (limit 255 per component).
    func testCopyToStagingAcceptsFilenameNearComponentLimit() throws {
        let longName = String(repeating: "L", count: 250) + ".jpg"
        XCTAssertEqual(longName.utf8.count, 254)
        let sourceBytes = Data((0..<1024).map { UInt8($0 % 241) })
        let sourcePath = try writeSourceFile(named: longName, bytes: sourceBytes)
        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-1", isDirectory: true)
            .appendingPathComponent(longName, isDirectory: false)
            .path

        let result = try XCTUnwrap(runCopy(
            jobs: [
                .init(
                    relativePath: "DCIM/100/\(longName)",
                    sourcePath: sourcePath,
                    stagingPath: stagingPath,
                    finalPath: "/unused/final/\(longName)",
                    expectedBytes: Int64(sourceBytes.count)
                ),
            ],
            configuration: .init(verifyAfterCopy: true, maxParallelCopies: 1, chunkSize: 256)
        ).first)

        XCTAssertEqual(result.bytesCopied, Int64(sourceBytes.count))
        XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        let stagingData = try Data(contentsOf: URL(fileURLWithPath: stagingPath, isDirectory: false))
        XCTAssertEqual(stagingData, sourceBytes)

        let stagingDir = URL(fileURLWithPath: stagingPath, isDirectory: false).deletingLastPathComponent()
        let entries = try FileManager.default.contentsOfDirectory(atPath: stagingDir.path)
        XCTAssertEqual(entries, [longName], "no temporary file may remain next to the staged file")
    }

    func testCopyToStagingFailsWhenSourcePathIsSymlink() throws {
        let sourceBytes = Data((0..<1024).map { UInt8($0 % 191) })
        let realSourcePath = try writeSourceFile(named: "IMG_REAL.JPG", bytes: sourceBytes)
        let symlinkPath = tempRoot.appendingPathComponent("source/IMG_LINK.JPG", isDirectory: false).path
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: realSourcePath)

        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-symlink", isDirectory: true)
            .appendingPathComponent("IMG_LINK.JPG", isDirectory: false)
            .path

        do {
            _ = try runCopy(
                jobs: [
                    .init(
                        relativePath: "DCIM/100/IMG_LINK.JPG",
                        sourcePath: symlinkPath,
                        stagingPath: stagingPath,
                        finalPath: "/unused/final/IMG_LINK.JPG",
                        expectedBytes: Int64(sourceBytes.count)
                    ),
                ],
                configuration: .init(verifyAfterCopy: true, maxParallelCopies: 1, chunkSize: 512)
            )
            XCTFail("Expected copy failure for symlink source")
        } catch let error as StagingCopyEngine.EngineError {
            switch error {
            case .runFailed(let partialResults, let failure, _):
                XCTAssertTrue(partialResults.isEmpty)
                XCTAssertEqual(failure.phase, .copy)
                XCTAssertEqual(failure.relativePath, "DCIM/100/IMG_LINK.JPG")
                XCTAssertEqual(failure.message, "symlink_not_allowed: source path is a symbolic link")
                XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
            case .invalidConfiguration:
                XCTFail("Unexpected invalid configuration failure")
            }
        }
    }

    func testCopyToStagingFailsImmediatelyWhenSourcePathIsFIFO() throws {
        let sourceDir = tempRoot.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let fifoPath = sourceDir.appendingPathComponent("IMG_PIPE.JPG", isDirectory: false).path
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0, "mkfifo failed: \(errno)")

        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-fifo", isDirectory: true)
            .appendingPathComponent("IMG_PIPE.JPG", isDirectory: false)
            .path

        do {
            _ = try runCopy(
                jobs: [
                    .init(
                        relativePath: "DCIM/100/IMG_PIPE.JPG",
                        sourcePath: fifoPath,
                        stagingPath: stagingPath,
                        finalPath: "/unused/final/IMG_PIPE.JPG",
                        expectedBytes: 0
                    ),
                ],
                configuration: .init(verifyAfterCopy: true, maxParallelCopies: 1, chunkSize: 512)
            )
            XCTFail("Expected copy failure for FIFO source")
        } catch let error as StagingCopyEngine.EngineError {
            switch error {
            case .runFailed(let partialResults, let failure, _):
                XCTAssertTrue(partialResults.isEmpty)
                XCTAssertEqual(failure.phase, .copy)
                XCTAssertEqual(failure.message, "non_regular_source: source path is not a regular file")
                XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
            case .invalidConfiguration:
                XCTFail("Unexpected invalid configuration failure")
            }
        }
    }

    func testTwoPassHardwareVerificationCopiesAllFlushesOnceThenVerifiesAll() throws {
        let stagingDir = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-hw-on", isDirectory: true)
        var jobs: [StagingCopyEngine.FileJob] = []
        for index in 0..<3 {
            let name = "IMG_HW_\(index).JPG"
            let bytes = Data((0..<4096).map { UInt8(($0 + index) % 239) })
            let sourcePath = try writeSourceFile(named: name, bytes: bytes)
            jobs.append(.init(
                relativePath: "DCIM/100/\(name)",
                sourcePath: sourcePath,
                stagingPath: stagingDir.appendingPathComponent(name, isDirectory: false).path,
                finalPath: "/unused/final/\(name)",
                expectedBytes: Int64(bytes.count)
            ))
        }

        var timeline: [String] = []
        var writeNoCacheCalls = 0
        var syncVolumeCalls = 0
        var syncFileCalls = 0
        var readNoCacheCalls = 0
        let systemHooks = StagingCopyEngine.FileDescriptorHooks.system
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { fd in
                writeNoCacheCalls += 1
                timeline.append("write_nocache")
                return systemHooks.disableStagingWriteCache(fd)
            },
            syncStagingVolume: { fd in
                syncVolumeCalls += 1
                timeline.append("sync_volume")
                return systemHooks.syncStagingVolume(fd)
            },
            syncStagedFile: { fd in
                syncFileCalls += 1
                timeline.append("sync_file")
                return systemHooks.syncStagedFile(fd)
            },
            disableReadBackCache: { fd in
                readNoCacheCalls += 1
                timeline.append("read_nocache")
                return systemHooks.disableReadBackCache(fd)
            }
        )

        let defaultConfig = StagingCopyEngine.Configuration()
        XCTAssertTrue(defaultConfig.hardwareVerification)

        var verifyPhaseStartedCalls = 0
        var verifiedPaths: [String] = []
        var verifyProgressByPath: [String: Int64] = [:]

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: defaultConfig,
            fileDescriptorHooks: hooks,
            onVerifyPhaseStarted: {
                verifyPhaseStartedCalls += 1
                timeline.append("verify_phase_started")
            },
            onVerifyProgress: { job, bytes in
                verifyProgressByPath[job.relativePath] = bytes
            },
            onFileVerified: { job in
                verifiedPaths.append(job.relativePath)
                timeline.append("verified:\(job.relativePath)")
            }
        )
        let output = try engine.copyToStaging(files: jobs)
        let results = output.results

        XCTAssertEqual(output.hardwareVerificationStatus, .full)
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(writeNoCacheCalls, 3)
        XCTAssertEqual(syncVolumeCalls, 1)
        XCTAssertEqual(syncFileCalls, 0)
        XCTAssertEqual(readNoCacheCalls, 3)
        XCTAssertEqual(verifyPhaseStartedCalls, 1)
        XCTAssertEqual(verifiedPaths, jobs.map(\.relativePath))
        for job in jobs {
            XCTAssertEqual(verifyProgressByPath[job.relativePath], job.expectedBytes)
        }
        for result in results {
            XCTAssertFalse(result.verificationSkipped)
            XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        }
        XCTAssertEqual(Array(timeline.prefix(5)), [
            "write_nocache", "write_nocache", "write_nocache", "sync_volume", "verify_phase_started",
        ])
    }

    func testHardwareVerificationGateSkipsNoCacheAndSyncWhenDisabled() throws {
        let sourceBytes = Data((0..<2048).map { UInt8($0 % 229) })
        let sourcePath = try writeSourceFile(named: "IMG_HW_OFF.JPG", bytes: sourceBytes)
        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-hw-off", isDirectory: true)
            .appendingPathComponent("IMG_HW_OFF.JPG", isDirectory: false)
            .path

        var writeNoCacheCalls = 0
        var syncVolumeCalls = 0
        var syncFileCalls = 0
        var readNoCacheCalls = 0
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in
                writeNoCacheCalls += 1
                return .applied
            },
            syncStagingVolume: { _ in
                syncVolumeCalls += 1
                return .fullSyncApplied
            },
            syncStagedFile: { _ in
                syncFileCalls += 1
                return .applied
            },
            disableReadBackCache: { _ in
                readNoCacheCalls += 1
                return .applied
            }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(
                verifyAfterCopy: true,
                hardwareVerification: false,
                maxParallelCopies: 1,
                chunkSize: 512
            ),
            fileDescriptorHooks: hooks
        )
        let output = try engine.copyToStaging(files: [
            .init(
                relativePath: "DCIM/100/IMG_HW_OFF.JPG",
                sourcePath: sourcePath,
                stagingPath: stagingPath,
                finalPath: "/unused/final/IMG_HW_OFF.JPG",
                expectedBytes: Int64(sourceBytes.count)
            ),
        ])
        let result = try XCTUnwrap(output.results.first)

        XCTAssertEqual(output.hardwareVerificationStatus, .disabled)
        XCTAssertEqual(writeNoCacheCalls, 0)
        XCTAssertEqual(syncVolumeCalls, 0)
        XCTAssertEqual(syncFileCalls, 0)
        XCTAssertEqual(readNoCacheCalls, 0)
        XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
    }

    func testHardwareVerificationFlushFailureFailsInCopyPhaseAndRetainsStagedFiles() throws {
        let stagingDir = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-flush-fail", isDirectory: true)
        var jobs: [StagingCopyEngine.FileJob] = []
        for index in 0..<2 {
            let name = "IMG_FLUSH_\(index).JPG"
            let bytes = Data((0..<1024).map { UInt8(($0 + index) % 227) })
            let sourcePath = try writeSourceFile(named: name, bytes: bytes)
            jobs.append(.init(
                relativePath: "DCIM/100/\(name)",
                sourcePath: sourcePath,
                stagingPath: stagingDir.appendingPathComponent(name, isDirectory: false).path,
                finalPath: "/unused/final/\(name)",
                expectedBytes: Int64(bytes.count)
            ))
        }

        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .applied },
            syncStagingVolume: { _ in .failed(errno: EIO) },
            syncStagedFile: { _ in .applied },
            disableReadBackCache: { _ in .applied }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks
        )

        do {
            _ = try engine.copyToStaging(files: jobs)
            XCTFail("Expected copy failure when staging volume flush fails")
        } catch let error as StagingCopyEngine.EngineError {
            switch error {
            case .runFailed(let partialResults, let failure, let status):
                XCTAssertEqual(status, .full)
                XCTAssertEqual(partialResults.count, 1)
                XCTAssertTrue(partialResults[0].verificationSkipped)
                XCTAssertNil(partialResults[0].verifiedHashSHA256)
                XCTAssertEqual(failure.phase, .copy)
                XCTAssertEqual(failure.relativePath, "DCIM/100/IMG_FLUSH_1.JPG")
                XCTAssertTrue(failure.message.contains("Failed to flush staging volume to disk"))
                // Both staged files remain on disk as evidence (I-7).
                XCTAssertTrue(FileManager.default.fileExists(atPath: jobs[0].stagingPath))
                XCTAssertTrue(FileManager.default.fileExists(atPath: jobs[1].stagingPath))
            case .invalidConfiguration:
                XCTFail("Unexpected invalid configuration failure")
            }
        }
    }

    func testHardwareVerificationNoCacheFailureFailsInVerifyPhaseAndRetainsStagedFile() throws {
        let sourceBytes = Data((0..<1024).map { UInt8($0 % 223) })
        let sourcePath = try writeSourceFile(named: "IMG_NOCACHE_FAIL.JPG", bytes: sourceBytes)
        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-nocache-fail", isDirectory: true)
            .appendingPathComponent("IMG_NOCACHE_FAIL.JPG", isDirectory: false)
            .path

        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .applied },
            syncStagingVolume: { _ in .fullSyncApplied },
            syncStagedFile: { _ in .applied },
            disableReadBackCache: { _ in .failed(errno: EIO) }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks
        )

        do {
            _ = try engine.copyToStaging(files: [
                .init(
                    relativePath: "DCIM/100/IMG_NOCACHE_FAIL.JPG",
                    sourcePath: sourcePath,
                    stagingPath: stagingPath,
                    finalPath: "/unused/final/IMG_NOCACHE_FAIL.JPG",
                    expectedBytes: Int64(sourceBytes.count)
                ),
            ])
            XCTFail("Expected verify failure when F_NOCACHE fails")
        } catch let error as StagingCopyEngine.EngineError {
            switch error {
            case .runFailed(let partialResults, let failure, _):
                XCTAssertTrue(partialResults.isEmpty)
                XCTAssertEqual(failure.phase, .verify)
                XCTAssertTrue(failure.message.contains("Failed to disable read-back cache"))
                XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
            case .invalidConfiguration:
                XCTFail("Unexpected invalid configuration failure")
            }
        }
    }

    func testVerifyPassCancellationStopsMidFileAndRetainsStagedFiles() throws {
        let sourceBytes = Data((0..<4096).map { UInt8($0 % 211) })
        let sourcePath = try writeSourceFile(named: "IMG_CANCEL_VERIFY.JPG", bytes: sourceBytes)
        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-cancel-verify", isDirectory: true)
            .appendingPathComponent("IMG_CANCEL_VERIFY.JPG", isDirectory: false)
            .path

        var cancelled = false
        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 512),
            onVerifyProgress: { _, bytesVerified in
                if bytesVerified >= 512 {
                    cancelled = true
                }
            },
            shouldCancel: { cancelled }
        )

        do {
            _ = try engine.copyToStaging(files: [
                .init(
                    relativePath: "DCIM/100/IMG_CANCEL_VERIFY.JPG",
                    sourcePath: sourcePath,
                    stagingPath: stagingPath,
                    finalPath: "/unused/final/IMG_CANCEL_VERIFY.JPG",
                    expectedBytes: Int64(sourceBytes.count)
                ),
            ])
            XCTFail("Expected verify cancellation failure")
        } catch let error as StagingCopyEngine.EngineError {
            switch error {
            case .runFailed(let partialResults, let failure, _):
                XCTAssertTrue(partialResults.isEmpty)
                XCTAssertEqual(failure.phase, .verify)
                XCTAssertEqual(failure.message, "Ingest cancelled during verify")
                XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
            case .invalidConfiguration:
                XCTFail("Unexpected invalid configuration failure")
            }
        }
    }

    func testVerifyFailureMidBatchSeparatesVerifiedAndUnverifiedPartialResults() throws {
        let stagingDir = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-mid-verify-fail", isDirectory: true)
        var jobs: [StagingCopyEngine.FileJob] = []
        for index in 0..<3 {
            let name = "IMG_BATCH_\(index).JPG"
            let bytes = Data((0..<1024).map { UInt8(($0 + index) % 199) })
            let sourcePath = try writeSourceFile(named: name, bytes: bytes)
            jobs.append(.init(
                relativePath: "DCIM/100/\(name)",
                sourcePath: sourcePath,
                stagingPath: stagingDir.appendingPathComponent(name, isDirectory: false).path,
                finalPath: "/unused/final/\(name)",
                expectedBytes: Int64(bytes.count)
            ))
        }

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            onPreVerify: { job in
                guard job.relativePath == "DCIM/100/IMG_BATCH_1.JPG" else {
                    return
                }
                let corrupted = Data(repeating: 0xAA, count: Int(job.expectedBytes))
                try? corrupted.write(to: URL(fileURLWithPath: job.stagingPath, isDirectory: false))
            }
        )

        do {
            _ = try engine.copyToStaging(files: jobs)
            XCTFail("Expected verify failure on second file")
        } catch let error as StagingCopyEngine.EngineError {
            switch error {
            case .runFailed(let partialResults, let failure, _):
                XCTAssertEqual(failure.phase, .verify)
                XCTAssertEqual(failure.relativePath, "DCIM/100/IMG_BATCH_1.JPG")
                // File 0 was verified; File 2 was copied in Pass 1 but never verified.
                XCTAssertEqual(partialResults.count, 2)
                XCTAssertEqual(partialResults[0].relativePath, "DCIM/100/IMG_BATCH_0.JPG")
                XCTAssertFalse(partialResults[0].verificationSkipped)
                XCTAssertNotNil(partialResults[0].verifiedHashSHA256)
                XCTAssertEqual(partialResults[1].relativePath, "DCIM/100/IMG_BATCH_2.JPG")
                XCTAssertTrue(partialResults[1].verificationSkipped)
                XCTAssertNil(partialResults[1].verifiedHashSHA256)
            case .invalidConfiguration:
                XCTFail("Unexpected invalid configuration failure")
            }
        }
    }

    func testCopyToStagingRejectsStagingDirectorySymlink() throws {
        let outsideRoot = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        let destRoot = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: destRoot.appendingPathComponent("_ingest_staging").path,
            withDestinationPath: outsideRoot.path
        )

        let bytes = Data("photo".utf8)
        let sourcePath = try writeSourceFile(named: "IMG_SYM_DIR.JPG", bytes: bytes)
        let stagingPath = destRoot.appendingPathComponent("_ingest_staging/s1/IMG_SYM_DIR.JPG").path
        let engine = StagingCopyEngine(destinationRoot: destRoot)

        do {
            _ = try engine.copyToStaging(files: [.init(
                relativePath: "DCIM/IMG_SYM_DIR.JPG",
                sourcePath: sourcePath,
                stagingPath: stagingPath,
                finalPath: "/unused/final/IMG_SYM_DIR.JPG",
                expectedBytes: Int64(bytes.count)
            )])
            XCTFail("Expected copy failure when _ingest_staging is a symlink")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(_, let failure, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .copy)
            XCTAssertTrue(failure.message.contains("symbolic link"))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outsideRoot.path), [])
        }
    }

    func testCopyToStagingRejectsLeafSymlinkExistingFileAndEscape() throws {
        let outsideRoot = tempRoot.appendingPathComponent("outside-leaf", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        let outsideFile = outsideRoot.appendingPathComponent("target.jpg")
        try Data("keep".utf8).write(to: outsideFile)

        let destRoot = tempRoot.appendingPathComponent("dest-leaf", isDirectory: true)
        let sessionDir = destRoot.appendingPathComponent("_ingest_staging/s2", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        let bytes = Data("incoming".utf8)
        let sourcePath = try writeSourceFile(named: "IMG_LEAF.JPG", bytes: bytes)
        let engine = StagingCopyEngine(destinationRoot: destRoot)

        // Leaf symlink at staging destination.
        let leafSymlink = sessionDir.appendingPathComponent("IMG_LEAF.JPG").path
        try FileManager.default.createSymbolicLink(atPath: leafSymlink, withDestinationPath: outsideFile.path)
        do {
            _ = try engine.copyToStaging(files: [.init(
                relativePath: "DCIM/IMG_LEAF.JPG",
                sourcePath: sourcePath,
                stagingPath: leafSymlink,
                finalPath: "/unused/final/IMG_LEAF.JPG",
                expectedBytes: Int64(bytes.count)
            )])
            XCTFail("Expected copy failure for leaf staging symlink")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(_, let failure, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .copy)
            XCTAssertTrue(failure.message.contains("symbolic link"))
            XCTAssertEqual(try Data(contentsOf: outsideFile), Data("keep".utf8))
        }

        // Pre-existing regular file at staging destination.
        let existingPath = sessionDir.appendingPathComponent("EXISTS.JPG").path
        try Data("already".utf8).write(to: URL(fileURLWithPath: existingPath))
        do {
            _ = try engine.copyToStaging(files: [.init(
                relativePath: "DCIM/EXISTS.JPG",
                sourcePath: sourcePath,
                stagingPath: existingPath,
                finalPath: "/unused/final/EXISTS.JPG",
                expectedBytes: Int64(bytes.count)
            )])
            XCTFail("Expected copy failure for existing staging file")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(_, let failure, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .copy)
            XCTAssertEqual(failure.message, "Staging destination already exists")
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: existingPath)), Data("already".utf8))
        }

        // Staging path outside destinationRoot.
        let escapedPath = outsideRoot.appendingPathComponent("escaped.jpg").path
        do {
            _ = try engine.copyToStaging(files: [.init(
                relativePath: "DCIM/ESC.JPG",
                sourcePath: sourcePath,
                stagingPath: escapedPath,
                finalPath: "/unused/final/ESC.JPG",
                expectedBytes: Int64(bytes.count)
            )])
            XCTFail("Expected copy failure for escaped staging path")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(_, let failure, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .copy)
            XCTAssertTrue(failure.message.contains("outside library root"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: escapedPath))
        }
    }

    func testVerifyRejectsSymlinkSwappedInBeforeReadBack() throws {
        let outsideRoot = tempRoot.appendingPathComponent("outside-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        let bytes = Data((0..<512).map { UInt8($0 % 200) })
        let outsideTarget = outsideRoot.appendingPathComponent("swap.jpg")
        try bytes.write(to: outsideTarget)

        let sourcePath = try writeSourceFile(named: "IMG_SWAP.JPG", bytes: bytes)
        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging/session-swap/IMG_SWAP.JPG", isDirectory: false)
            .path

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            onPreVerify: { job in
                try? FileManager.default.removeItem(atPath: job.stagingPath)
                try? FileManager.default.createSymbolicLink(
                    atPath: job.stagingPath,
                    withDestinationPath: outsideTarget.path
                )
            }
        )

        do {
            _ = try engine.copyToStaging(files: [.init(
                relativePath: "DCIM/IMG_SWAP.JPG",
                sourcePath: sourcePath,
                stagingPath: stagingPath,
                finalPath: "/unused/final/IMG_SWAP.JPG",
                expectedBytes: Int64(bytes.count)
            )])
            XCTFail("Expected verify failure when staged file is swapped with symlink")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(_, let failure, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .verify)
            XCTAssertTrue(failure.message.contains("symbolic link"))
        }
    }

    func testFullFsyncFallbackSyncsAllEarlierStagedFilesAndReportsDegraded() throws {
        let jobs = try makeJobs(prefix: "IMG_FALLBACK", count: 3, sessionName: "session-fullfsync-fallback")
        var syncVolumeCalls = 0
        var syncFileCalls = 0
        var timeline: [String] = []
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .applied },
            syncStagingVolume: { _ in
                syncVolumeCalls += 1
                timeline.append("sync_volume")
                return .fallbackFsyncApplied
            },
            syncStagedFile: { _ in
                syncFileCalls += 1
                timeline.append("sync_file")
                return .applied
            },
            disableReadBackCache: { _ in .applied }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks,
            onVerifyPhaseStarted: { timeline.append("verify_phase_started") }
        )

        let output = try engine.copyToStaging(files: jobs)

        XCTAssertEqual(output.results.count, 3)
        XCTAssertEqual(syncVolumeCalls, 1)
        XCTAssertEqual(syncFileCalls, 2)
        XCTAssertEqual(timeline, ["sync_volume", "sync_file", "sync_file", "verify_phase_started"])
        XCTAssertEqual(output.hardwareVerificationStatus, .degraded(fallbacks: [.fullFsyncUnsupported]))
    }

    func testWriteNoCacheUnsupportedSyncsEarlierFilesBeforeFullFsyncBarrier() throws {
        let jobs = try makeJobs(prefix: "IMG_WNOCACHE", count: 3, sessionName: "session-write-nocache-unsupported")
        var syncVolumeCalls = 0
        var syncFileCalls = 0
        var timeline: [String] = []
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .unsupported },
            syncStagingVolume: { _ in
                syncVolumeCalls += 1
                timeline.append("sync_volume")
                return .fullSyncApplied
            },
            syncStagedFile: { _ in
                syncFileCalls += 1
                timeline.append("sync_file")
                return .applied
            },
            disableReadBackCache: { _ in .applied }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks,
            onVerifyPhaseStarted: { timeline.append("verify_phase_started") }
        )

        let output = try engine.copyToStaging(files: jobs)

        XCTAssertEqual(output.results.count, 3)
        XCTAssertEqual(syncFileCalls, 2)
        XCTAssertEqual(syncVolumeCalls, 1)
        XCTAssertEqual(timeline, ["sync_file", "sync_file", "sync_volume", "verify_phase_started"])
        XCTAssertEqual(output.hardwareVerificationStatus, .degraded(fallbacks: [.writeNoCacheUnsupported]))
    }

    func testWriteNoCacheUnsupportedAndFullFsyncFallbackSyncsEachFileOnce() throws {
        let jobs = try makeJobs(prefix: "IMG_BOTH", count: 3, sessionName: "session-both-unsupported")
        var syncVolumeCalls = 0
        var syncFileCalls = 0
        var timeline: [String] = []
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .unsupported },
            syncStagingVolume: { _ in
                syncVolumeCalls += 1
                timeline.append("sync_volume")
                return .fallbackFsyncApplied
            },
            syncStagedFile: { _ in
                syncFileCalls += 1
                timeline.append("sync_file")
                return .applied
            },
            disableReadBackCache: { _ in .applied }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks,
            onVerifyPhaseStarted: { timeline.append("verify_phase_started") }
        )

        let output = try engine.copyToStaging(files: jobs)

        XCTAssertEqual(output.results.count, 3)
        XCTAssertEqual(syncFileCalls, 2)
        XCTAssertEqual(syncVolumeCalls, 1)
        XCTAssertEqual(timeline, ["sync_file", "sync_file", "sync_volume", "verify_phase_started"])
        XCTAssertEqual(
            output.hardwareVerificationStatus,
            .degraded(fallbacks: [.writeNoCacheUnsupported, .fullFsyncUnsupported])
        )
    }

    func testReadBackNoCacheUnsupportedReportsDegradedWithoutExtraPass1Fsyncs() throws {
        let jobs = try makeJobs(prefix: "IMG_RNOCACHE", count: 3, sessionName: "session-read-nocache-unsupported")
        var syncVolumeCalls = 0
        var syncFileCalls = 0
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .applied },
            syncStagingVolume: { _ in
                syncVolumeCalls += 1
                return .fullSyncApplied
            },
            syncStagedFile: { _ in
                syncFileCalls += 1
                return .applied
            },
            disableReadBackCache: { _ in .unsupported }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks
        )

        let output = try engine.copyToStaging(files: jobs)

        XCTAssertEqual(output.results.count, 3)
        XCTAssertEqual(syncVolumeCalls, 1)
        XCTAssertEqual(syncFileCalls, 0)
        XCTAssertEqual(output.hardwareVerificationStatus, .degraded(fallbacks: [.readNoCacheUnsupported]))
    }

    func testPerFileFallbackFsyncErrorFailsCopyPhaseAndRetainsEvidence() throws {
        let jobs = try makeJobs(prefix: "IMG_PERFILE_ERR", count: 3, sessionName: "session-perfile-fsync-error")
        var syncFileCalls = 0
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .applied },
            syncStagingVolume: { _ in .fallbackFsyncApplied },
            syncStagedFile: { _ in
                syncFileCalls += 1
                return syncFileCalls == 2 ? .failed(errno: EIO) : .applied
            },
            disableReadBackCache: { _ in .applied }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 256),
            fileDescriptorHooks: hooks
        )

        do {
            _ = try engine.copyToStaging(files: jobs)
            XCTFail("Expected copy failure when per-file fallback fsync fails")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(let partialResults, let failure, let status) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .copy)
            XCTAssertEqual(failure.relativePath, "DCIM/100/IMG_PERFILE_ERR_1.JPG")
            XCTAssertTrue(failure.message.contains("Failed to flush staged file to disk"))
            XCTAssertEqual(partialResults.map(\.relativePath), [
                "DCIM/100/IMG_PERFILE_ERR_0.JPG",
                "DCIM/100/IMG_PERFILE_ERR_2.JPG",
            ])
            XCTAssertEqual(status, .degraded(fallbacks: [.fullFsyncUnsupported]))
            for job in jobs {
                XCTAssertTrue(FileManager.default.fileExists(atPath: job.stagingPath))
            }
        }
    }

    func testPreallocationRespectsThresholdAndIgnoresUnsupportedOrFailedOutcomes() throws {
        let stagingDir = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-prealloc-threshold", isDirectory: true)
        let smallBytes = Data((0..<1_024).map { UInt8($0 % 211) })
        let exactBytes = Data((0..<4_096).map { UInt8($0 % 223) })
        let largeBytes = Data((0..<6_144).map { UInt8($0 % 229) })
        let jobs: [StagingCopyEngine.FileJob] = [
            .init(
                relativePath: "DCIM/SMALL.JPG",
                sourcePath: try writeSourceFile(named: "SMALL.JPG", bytes: smallBytes),
                stagingPath: stagingDir.appendingPathComponent("SMALL.JPG").path,
                finalPath: "/unused/final/SMALL.JPG",
                expectedBytes: Int64(smallBytes.count)
            ),
            .init(
                relativePath: "DCIM/EXACT.JPG",
                sourcePath: try writeSourceFile(named: "EXACT.JPG", bytes: exactBytes),
                stagingPath: stagingDir.appendingPathComponent("EXACT.JPG").path,
                finalPath: "/unused/final/EXACT.JPG",
                expectedBytes: Int64(exactBytes.count)
            ),
            .init(
                relativePath: "DCIM/LARGE.JPG",
                sourcePath: try writeSourceFile(named: "LARGE.JPG", bytes: largeBytes),
                stagingPath: stagingDir.appendingPathComponent("LARGE.JPG").path,
                finalPath: "/unused/final/LARGE.JPG",
                expectedBytes: Int64(largeBytes.count)
            ),
        ]

        var preallocateLengths: [Int64] = []
        let hooks = StagingCopyEngine.FileDescriptorHooks(
            disableStagingWriteCache: { _ in .applied },
            syncStagingVolume: { _ in .fullSyncApplied },
            syncStagedFile: { _ in .applied },
            disableReadBackCache: { _ in .applied },
            preallocateStagingFile: { _, length in
                preallocateLengths.append(length)
                return preallocateLengths.count == 1 ? .unsupported : .failed(errno: ENOSPC)
            }
        )

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(
                verifyAfterCopy: true,
                hardwareVerification: true,
                maxParallelCopies: 1,
                chunkSize: 512,
                preallocateThresholdBytes: 4_096
            ),
            fileDescriptorHooks: hooks
        )
        let output = try engine.copyToStaging(files: jobs)

        XCTAssertEqual(preallocateLengths, [4_096, 6_144])
        XCTAssertEqual(output.hardwareVerificationStatus, .full)
        XCTAssertEqual(output.results.count, 3)
        for result in output.results {
            XCTAssertFalse(result.verificationSkipped)
            XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        }
    }

    func testRealAPFSPreallocationAtThresholdCopiesAndVerifiesCleanly() throws {
        let count = 128 * 1_024
        let byteArray: [UInt8] = (0..<count).map { index in
            UInt8((index * 29 + 11) % 251)
        }
        let bytes = Data(byteArray)
        let sourcePath = try writeSourceFile(named: "RAW_LARGE.DNG", bytes: bytes)
        let stagingPath = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent("session-real-prealloc", isDirectory: true)
            .appendingPathComponent("RAW_LARGE.DNG", isDirectory: false)
            .path

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(
                verifyAfterCopy: true,
                hardwareVerification: true,
                maxParallelCopies: 1,
                chunkSize: 32 * 1_024,
                preallocateThresholdBytes: 65_536
            )
        )
        let output = try engine.copyToStaging(files: [
            .init(
                relativePath: "DCIM/RAW_LARGE.DNG",
                sourcePath: sourcePath,
                stagingPath: stagingPath,
                finalPath: "/unused/final/RAW_LARGE.DNG",
                expectedBytes: Int64(bytes.count)
            ),
        ])
        let result = try XCTUnwrap(output.results.first)
        XCTAssertEqual(result.bytesCopied, Int64(bytes.count))
        XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: stagingPath)), bytes)
    }

    func testCopyAndVerifyPassesReuseSingleBufferSequentialAndBoundedBuffersParallel() throws {
        let sequentialJobs = try makeJobs(prefix: "IMG_SEQ_POOL", count: 6, sessionName: "session-seq-pool")
        let sequentialPool = ReusableIOBufferPool(bufferSize: 512)
        let sequentialEngine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 1, chunkSize: 512),
            bufferPool: sequentialPool
        )
        let sequentialOutput = try sequentialEngine.copyToStaging(files: sequentialJobs)
        XCTAssertEqual(sequentialOutput.results.count, 6)
        XCTAssertEqual(sequentialPool.allocatedBufferCount, 1)
        for result in sequentialOutput.results {
            XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        }

        let parallelJobs = try makeJobs(prefix: "IMG_PAR_POOL", count: 8, sessionName: "session-par-pool")
        let parallelPool = ReusableIOBufferPool(bufferSize: 512)
        let parallelEngine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(verifyAfterCopy: true, hardwareVerification: true, maxParallelCopies: 3, chunkSize: 512),
            bufferPool: parallelPool
        )
        let parallelOutput = try parallelEngine.copyToStaging(files: parallelJobs)
        XCTAssertEqual(parallelOutput.results.count, 8)
        XCTAssertGreaterThanOrEqual(parallelPool.allocatedBufferCount, 1)
        XCTAssertLessThanOrEqual(parallelPool.allocatedBufferCount, 3)
        for result in parallelOutput.results {
            XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        }
    }

    func testStagingDirectoryFDLeaseCacheBoundsParallelWorkersAndCleansUp() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: tempRoot)
        let cache = StagingDirectoryFDLeaseCache(capacity: 2)
        defer { cache.closeAll() }

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "test.staging.fd.cache", attributes: .concurrent)
        let errorLock = NSLock()
        var errors: [Error] = []

        for worker in 0..<12 {
            group.enter()
            queue.async {
                defer { group.leave() }
                let components = ["_ingest_staging", "session-lease", "dir-\(worker % 5)"]
                do {
                    try cache.withOrCreateDirectoryFD(at: components, using: opener) { fd in
                        var st = stat()
                        XCTAssertEqual(fstat(fd, &st), 0, "Leased directory FD must remain open")
                        Thread.sleep(forTimeInterval: 0.005)
                        XCTAssertEqual(fstat(fd, &st), 0, "Leased directory FD must not be closed mid-lease")
                    }
                    XCTAssertLessThanOrEqual(cache.openDescriptorCount, 2)
                } catch {
                    errorLock.lock()
                    errors.append(error)
                    errorLock.unlock()
                }
            }
        }
        group.wait()

        XCTAssertTrue(errors.isEmpty, "Unexpected cache errors: \(errors)")
        XCTAssertLessThanOrEqual(cache.openDescriptorCount, 2)
        cache.closeAll()
        XCTAssertEqual(cache.openDescriptorCount, 0)
    }

    func testCopyAndVerifyWithDirectoryCachePreservesIntegrityAcrossSubdirsAndRejectsSwappedSymlink() throws {
        let stagingSession = tempRoot
            .appendingPathComponent("_ingest_staging/session-dircache-multi", isDirectory: true)
        var jobs: [StagingCopyEngine.FileJob] = []
        for index in 0..<12 {
            let subdir = "bucket-\(index % 4)"
            let name = "IMG_DC_\(index).JPG"
            let bytes = Data((0..<512).map { UInt8(($0 + index) % 211) })
            let sourcePath = try writeSourceFile(named: name, bytes: bytes)
            let stagingPath = stagingSession
                .appendingPathComponent(subdir, isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
                .path
            jobs.append(.init(
                relativePath: "DCIM/\(subdir)/\(name)",
                sourcePath: sourcePath,
                stagingPath: stagingPath,
                finalPath: "/unused/final/\(name)",
                expectedBytes: Int64(bytes.count)
            ))
        }

        let engine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(
                verifyAfterCopy: true,
                hardwareVerification: true,
                maxParallelCopies: 4,
                chunkSize: 256,
                directoryCacheCapacity: 2
            )
        )
        let output = try engine.copyToStaging(files: jobs)
        XCTAssertEqual(output.results.count, 12)
        for result in output.results {
            XCTAssertEqual(result.sourceHashSHA256, result.verifiedHashSHA256)
        }

        // Verify Pass 2 still rejects a staging directory replaced with a symlink after Pass 1 (I-9).
        let outsideDir = tempRoot.appendingPathComponent("outside-dircache", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let swapBytes = Data(repeating: 0x5A, count: 256)
        let swapSource = try writeSourceFile(named: "IMG_SWAP_DIR.JPG", bytes: swapBytes)
        let swapBucket = tempRoot.appendingPathComponent("_ingest_staging/session-swap-dir/sub", isDirectory: true)
        let swapStaging = swapBucket.appendingPathComponent("IMG_SWAP_DIR.JPG", isDirectory: false).path
        let outsideTarget = outsideDir.appendingPathComponent("IMG_SWAP_DIR.JPG", isDirectory: false)
        try swapBytes.write(to: outsideTarget)

        let swapEngine = StagingCopyEngine(
            destinationRoot: tempRoot,
            configuration: .init(
                verifyAfterCopy: true,
                hardwareVerification: true,
                maxParallelCopies: 1,
                chunkSize: 128,
                directoryCacheCapacity: 4
            ),
            onPreVerify: { _ in
                try? FileManager.default.removeItem(at: swapBucket)
                try? FileManager.default.createSymbolicLink(at: swapBucket, withDestinationURL: outsideDir)
            }
        )

        do {
            _ = try swapEngine.copyToStaging(files: [StagingCopyEngine.FileJob(
                relativePath: "DCIM/IMG_SWAP_DIR.JPG",
                sourcePath: swapSource,
                stagingPath: swapStaging,
                finalPath: "/unused/final/IMG_SWAP_DIR.JPG",
                expectedBytes: Int64(swapBytes.count)
            )])
            XCTFail("Expected verify failure when staging directory is swapped with symlink")
        } catch let error as StagingCopyEngine.EngineError {
            guard case .runFailed(_, let failure, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(failure.phase, .verify)
            XCTAssertTrue(failure.message.contains("symbolic link"))
        }
    }

    private func makeJobs(prefix: String, count: Int, sessionName: String) throws -> [StagingCopyEngine.FileJob] {
        let stagingDir = tempRoot
            .appendingPathComponent("_ingest_staging", isDirectory: true)
            .appendingPathComponent(sessionName, isDirectory: true)
        var jobs: [StagingCopyEngine.FileJob] = []
        for index in 0..<count {
            let name = "\(prefix)_\(index).JPG"
            let bytes = Data((0..<1024).map { UInt8(($0 + index) % 233) })
            let sourcePath = try writeSourceFile(named: name, bytes: bytes)
            jobs.append(.init(
                relativePath: "DCIM/100/\(name)",
                sourcePath: sourcePath,
                stagingPath: stagingDir.appendingPathComponent(name, isDirectory: false).path,
                finalPath: "/unused/final/\(name)",
                expectedBytes: Int64(bytes.count)
            ))
        }
        return jobs
    }

    private func runCopy(
        jobs: [StagingCopyEngine.FileJob],
        configuration: StagingCopyEngine.Configuration
    ) throws -> [StagingCopyEngine.FileResult] {
        try StagingCopyEngine(destinationRoot: tempRoot, configuration: configuration).copyToStaging(files: jobs).results
    }

    private func writeSourceFile(named name: String, bytes: Data) throws -> String {
        let sourceDir = tempRoot.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let fileURL = sourceDir.appendingPathComponent(name, isDirectory: false)
        try bytes.write(to: fileURL)
        return fileURL.path
    }
}
