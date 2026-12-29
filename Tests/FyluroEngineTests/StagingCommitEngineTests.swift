import CommonCrypto
import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroCore
@testable import FyluroEngine

final class StagingCommitEngineTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-commit-engine-tests-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(unique, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testCommitUsesCopyFallbackOnCrossVolumeMoveError() throws {
        let bytes = Data((0..<1024).map { UInt8($0 % 199) })
        let stagingPath = try writeFile(path: "_ingest_staging/session-5/Photos/2026/202603/cam/IMG_0400.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0400.JPG", isDirectory: false).path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0400.JPG",
            sourcePath: "/source/DCIM/100/IMG_0400.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                simulateCrossVolumeRename: true
            ).commit(files: [job]).first
        )

        XCTAssertEqual(result.moveStrategy, .copyThenRemove)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalPath)), bytes)
    }

    func testCrossVolumeFallbackRetriesEINTRAndVerifiesCopy() throws {
        let bytes = Data((0..<1024).map { UInt8(($0 * 3) % 251) })
        let stagingPath = try writeFile(path: "_ingest_staging/session-eintr/Photos/2026/202603/cam/IMG_0401.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0401.JPG", isDirectory: false).path

        var readInterruptInjected = false
        var writeInterruptInjected = false
        var hooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        hooks.readBytes = { fd, buffer, count in
            if !readInterruptInjected {
                readInterruptInjected = true
                errno = EINTR
                return -1
            }
            return read(fd, buffer, count)
        }
        hooks.writeBytes = { fd, buffer, count in
            if !writeInterruptInjected {
                writeInterruptInjected = true
                errno = EINTR
                return -1
            }
            return write(fd, buffer, count)
        }

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0401.JPG",
            sourcePath: "/source/DCIM/100/IMG_0401.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                crossVolumeCopyHooks: hooks,
                simulateCrossVolumeRename: true
            ).commit(files: [job]).first
        )

        XCTAssertTrue(readInterruptInjected)
        XCTAssertTrue(writeInterruptInjected)
        XCTAssertEqual(result.moveStrategy, .copyThenRemove)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalPath)), bytes)
    }

    func testCrossVolumeFallbackCleansUpPartialFinalFileAndKeepsStagingOnWriteErrorAndZeroWrite() throws {
        let bytes = Data((0..<1024).map { UInt8($0 % 229) })
        let stagingPath = try writeFile(path: "_ingest_staging/session-write-err/Photos/2026/202603/cam/IMG_0402.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0402.JPG", isDirectory: false).path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0402.JPG",
            sourcePath: "/source/DCIM/100/IMG_0402.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        var ioErrorHooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        ioErrorHooks.writeBytes = { _, _, _ in
            errno = EIO
            return -1
        }
        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                crossVolumeCopyHooks: ioErrorHooks,
                simulateCrossVolumeRename: true
            ).commit(files: [job])
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("write failed"), "Got: \(failure.message)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))

        var zeroWriteHooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        zeroWriteHooks.writeBytes = { _, _, _ in 0 }
        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                crossVolumeCopyHooks: zeroWriteHooks,
                simulateCrossVolumeRename: true
            ).commit(files: [job])
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("zero bytes written"), "Got: \(failure.message)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
    }

    func testCrossVolumeFallbackCleansUpFinalFileAndKeepsStagingOnFlushError() throws {
        let bytes = Data((0..<1024).map { UInt8($0 % 211) })
        let stagingPath = try writeFile(path: "_ingest_staging/session-flush-err/Photos/2026/202603/cam/IMG_0403.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0403.JPG", isDirectory: false).path

        var hooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        hooks.syncFile = { _, _ in
            errno = EIO
            return -1
        }

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0403.JPG",
            sourcePath: "/source/DCIM/100/IMG_0403.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                crossVolumeCopyHooks: hooks,
                simulateCrossVolumeRename: true
            ).commit(files: [job])
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("flush failed"), "Got: \(failure.message)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
    }

    func testCrossVolumeFallbackCleansUpFinalFileAndClosesOnceOnCloseError() throws {
        let bytes = Data((0..<1024).map { UInt8($0 % 193) })
        let stagingPath = try writeFile(path: "_ingest_staging/session-close-err/Photos/2026/202603/cam/IMG_0404.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0404.JPG", isDirectory: false).path

        var closeCalls = 0
        var hooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        hooks.closeFile = { fd in
            closeCalls += 1
            _ = close(fd)
            errno = EIO
            return -1
        }

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0404.JPG",
            sourcePath: "/source/DCIM/100/IMG_0404.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                crossVolumeCopyHooks: hooks,
                simulateCrossVolumeRename: true
            ).commit(files: [job])
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("close failed"), "Got: \(failure.message)")
        }
        XCTAssertEqual(closeCalls, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
    }

    func testCrossVolumeFallbackCleansUpCorruptFinalFileAndKeepsStagingOnReadBackMismatch() throws {
        let bytes = Data((0..<1024).map { UInt8($0 % 191) })
        let stagingPath = try writeFile(path: "_ingest_staging/session-corrupt/Photos/2026/202603/cam/IMG_0405.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0405.JPG", isDirectory: false).path

        var hooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        hooks.closeFile = { fd in
            let status = close(fd)
            if status == 0 {
                var corrupted = bytes
                corrupted[0] ^= 0xFF
                try? corrupted.write(to: URL(fileURLWithPath: finalPath))
            }
            return status
        }

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0405.JPG",
            sourcePath: "/source/DCIM/100/IMG_0405.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 256),
                crossVolumeCopyHooks: hooks,
                simulateCrossVolumeRename: true
            ).commit(files: [job])
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("read-back verification failed"), "Got: \(failure.message)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
    }

    func testCrossVolumeFallbackRespectsHardwareVerificationFlag() throws {
        let bytes = Data((0..<512).map { UInt8($0 % 181) })
        let stagingTrue = try writeFile(path: "_ingest_staging/session-hw-true/Photos/2026/202603/cam/IMG_0406.JPG", bytes: bytes)
        let finalTrue = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0406.JPG", isDirectory: false).path

        var writeCacheCalls = 0
        var readCacheCalls = 0
        var syncFlags: [Bool] = []

        var copyHooks = StagingCommitEngine.CrossVolumeCopyHooks.system
        copyHooks.disableWriteCache = { _ in
            writeCacheCalls += 1
            return 0
        }
        copyHooks.syncFile = { fd, hardwareVerification in
            syncFlags.append(hardwareVerification)
            return fsync(fd)
        }

        var openerHooks = SafeDestinationFileOpener.Hooks.system
        openerHooks.disableOSCache = { _ in
            readCacheCalls += 1
            return 0
        }

        let jobTrue = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0406.JPG",
            sourcePath: "/source/DCIM/100/IMG_0406.JPG",
            stagingPath: stagingTrue,
            plannedFinalPath: finalTrue,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        _ = try StagingCommitEngine(
            destinationRoot: tempRoot,
            configuration: .init(chunkSize: 256, hardwareVerification: true),
            fileOpenerHooks: openerHooks,
            crossVolumeCopyHooks: copyHooks,
            simulateCrossVolumeRename: true
        ).commit(files: [jobTrue])

        XCTAssertEqual(writeCacheCalls, 1)
        XCTAssertEqual(readCacheCalls, 1)
        XCTAssertEqual(syncFlags, [true])

        let stagingFalse = try writeFile(path: "_ingest_staging/session-hw-false/Photos/2026/202603/cam/IMG_0407.JPG", bytes: bytes)
        let finalFalse = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0407.JPG", isDirectory: false).path
        let jobFalse = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0407.JPG",
            sourcePath: "/source/DCIM/100/IMG_0407.JPG",
            stagingPath: stagingFalse,
            plannedFinalPath: finalFalse,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        _ = try StagingCommitEngine(
            destinationRoot: tempRoot,
            configuration: .init(chunkSize: 256, hardwareVerification: false),
            fileOpenerHooks: openerHooks,
            crossVolumeCopyHooks: copyHooks,
            simulateCrossVolumeRename: true
        ).commit(files: [jobFalse])

        XCTAssertEqual(writeCacheCalls, 1)
        XCTAssertEqual(readCacheCalls, 1)
        XCTAssertEqual(syncFlags, [true, false])
    }

    func testCrossVolumeFallbackAllowsFilmModeRewrittenStagingFile() throws {
        let originalBytes = Data("original-photo-bytes".utf8)
        let rewrittenBytes = Data("film-mode-rewritten-photo-bytes-with-longer-exif".utf8)
        let stagingPath = try writeFile(path: "_ingest_staging/session-film-xdev/Photos/1998/199807/pentax/IMG_0408.JPG", bytes: originalBytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/1998/199807/pentax/IMG_0408.JPG", isDirectory: false).path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0408.JPG",
            sourcePath: "/source/DCIM/100/IMG_0408.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(originalBytes.count),
            sourceHashSHA256: sha256Hex(originalBytes),
            skipDuplicateCheck: true
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 16),
                simulateCrossVolumeRename: true,
                onBeforeMove: { fileJob, _ in
                    try rewrittenBytes.write(to: URL(fileURLWithPath: fileJob.stagingPath))
                }
            ).commit(files: [job]).first
        )

        XCTAssertEqual(result.moveStrategy, .copyThenRemove)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalPath)), rewrittenBytes)
    }

    func testCrossVolumeFallbackRetriesCollisionSuffixOnEEXIST() throws {
        let incomingBytes = Data("incoming-cross-volume-bytes".utf8)
        let racedBytes = Data("raced-existing-library-bytes".utf8)
        let stagingPath = try writeFile(path: "_ingest_staging/session-xdev-eexist/Photos/2026/202603/cam/IMG_0409.JPG", bytes: incomingBytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0409.JPG", isDirectory: false).path
        let suffixedPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0409-1.JPG", isDirectory: false).path

        var injectedRace = false
        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0409.JPG",
            sourcePath: "/source/DCIM/100/IMG_0409.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(incomingBytes.count),
            sourceHashSHA256: sha256Hex(incomingBytes)
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(chunkSize: 16),
                simulateCrossVolumeRename: true,
                onBeforeMove: { _, attemptedPath in
                    if !injectedRace, attemptedPath == finalPath {
                        injectedRace = true
                        try racedBytes.write(to: URL(fileURLWithPath: finalPath))
                    }
                }
            ).commit(files: [job]).first
        )

        XCTAssertTrue(injectedRace)
        XCTAssertEqual(result.moveStrategy, .copyThenRemove)
        XCTAssertEqual(result.finalPath, suffixedPath)
        XCTAssertTrue(result.collisionResolved)
        XCTAssertEqual(result.collisionSuffix, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalPath)), racedBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: suffixedPath)), incomingBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
    }

    func testCommitReusesExistingLowercaseMediaDirectoryConsistentlyAcrossManyFilesAndListsBucketOnce() throws {
        try FileManager.default.createDirectory(
            at: tempRoot.appendingPathComponent("photos/2026/202603/cam", isDirectory: true),
            withIntermediateDirectories: true
        )
        // The directory listed during resolution is the parent of the
        // `Photos`/`photos` media-type folder — here that is `tempRoot` — so
        // that is the path we count.
        let bucketParent = tempRoot.standardizedFileURL.path

        var jobs: [StagingCommitEngine.FileJob] = []
        for index in 0..<16 {
            let filename = String(format: "IMG_%04d.JPG", index)
            let bytes = Data((0..<1024).map { UInt8((($0 + index) * 7) % 251) })
            let stagingPath = try writeFile(
                path: "_ingest_staging/session-many/Photos/2026/202603/cam/\(filename)",
                bytes: bytes
            )
            let plannedFinalPath = tempRoot
                .appendingPathComponent("Photos/2026/202603/cam/\(filename)", isDirectory: false)
                .path
            jobs.append(StagingCommitEngine.FileJob(
                relativePath: "DCIM/100/\(filename)",
                sourcePath: "/source/DCIM/100/\(filename)",
                stagingPath: stagingPath,
                plannedFinalPath: plannedFinalPath,
                bytesCopied: Int64(bytes.count),
                sourceHashSHA256: sha256Hex(bytes)
            ))
        }

        let countingFileManager = DirectoryListingCountingFileManager()
        let results = try StagingCommitEngine(destinationRoot: tempRoot, fileManager: countingFileManager).commit(files: jobs)

        XCTAssertEqual(results.count, jobs.count)
        for result in results {
            XCTAssertEqual(result.disposition, .committed)
            let expectedPath = tempRoot
                .appendingPathComponent("photos/2026/202603/cam/\((result.relativePath as NSString).lastPathComponent)", isDirectory: false)
                .path
            XCTAssertEqual(result.finalPath, expectedPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: result.finalPath))
        }

        XCTAssertEqual(
            countingFileManager.listingCount(forPath: bucketParent),
            1,
            "Destination bucket should be listed once for the batch, not per file"
        )
    }

    func testCommitRejectsIntermediateDestinationDirectorySymlink() throws {
        let externalRoot = tempRoot.deletingLastPathComponent()
            .appendingPathComponent("fyluro-external-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let photosDir = libraryRoot.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)
        let symlinkYearPath = photosDir.appendingPathComponent("2026", isDirectory: true).path
        try FileManager.default.createSymbolicLink(atPath: symlinkYearPath, withDestinationPath: externalRoot.path)

        let bytes = Data((0..<512).map { UInt8($0 % 251) })
        let stagingPath = try writeFile(path: "library/_ingest_staging/session-sym/IMG_0700.JPG", bytes: bytes)
        let plannedFinalPath = libraryRoot
            .appendingPathComponent("Photos/2026/202603/cam/IMG_0700.JPG", isDirectory: false)
            .path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0700.JPG",
            sourcePath: "/source/DCIM/100/IMG_0700.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: plannedFinalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job])
            XCTFail("Expected commit to reject intermediate directory symlink")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(let partialResults, let remaining, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertTrue(partialResults.isEmpty)
            XCTAssertTrue(remaining.isEmpty)
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("symbolic link"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
            let externalEntries = try FileManager.default.contentsOfDirectory(atPath: externalRoot.path)
            XCTAssertTrue(externalEntries.isEmpty, "Nothing may be written outside the library root")
        }
    }

    func testCommitRejectsCaseInsensitiveMediaTypeDirectorySymlink() throws {
        let externalRoot = tempRoot.deletingLastPathComponent()
            .appendingPathComponent("fyluro-external-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let lowercaseSymlinkPath = libraryRoot.appendingPathComponent("photos", isDirectory: true).path
        try FileManager.default.createSymbolicLink(atPath: lowercaseSymlinkPath, withDestinationPath: externalRoot.path)

        let bytes = Data((0..<512).map { UInt8($0 % 241) })
        let stagingPath = try writeFile(path: "library/_ingest_staging/session-sym2/IMG_0701.JPG", bytes: bytes)
        let plannedFinalPath = libraryRoot
            .appendingPathComponent("Photos/2026/202603/cam/IMG_0701.JPG", isDirectory: false)
            .path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0701.JPG",
            sourcePath: "/source/DCIM/100/IMG_0701.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: plannedFinalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job])
            XCTFail("Expected commit to reject lowercase media-type symlink")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(_, _, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("symbolic link"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
            let externalEntries = try FileManager.default.contentsOfDirectory(atPath: externalRoot.path)
            XCTAssertTrue(externalEntries.isEmpty)
        }
    }

    func testCommitRejectsDanglingSymlinkAtFinalPath() throws {
        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let targetDir = libraryRoot.appendingPathComponent("Photos/2026/202603/cam", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let finalPath = targetDir.appendingPathComponent("IMG_0702.JPG", isDirectory: false).path
        let outsideTarget = tempRoot.appendingPathComponent("outside-nonexistent.jpg", isDirectory: false).path
        try FileManager.default.createSymbolicLink(atPath: finalPath, withDestinationPath: outsideTarget)

        let bytes = Data((0..<256).map { UInt8($0 % 199) })
        let stagingPath = try writeFile(path: "library/_ingest_staging/session-sym3/IMG_0702.JPG", bytes: bytes)

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0702.JPG",
            sourcePath: "/source/DCIM/100/IMG_0702.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job])
            XCTFail("Expected commit to reject symlink at final path")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(_, _, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("symbolic link"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: outsideTarget))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
        }
    }

    func testCommitRejectsFinalPathOutsideDestinationRoot() throws {
        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let externalRoot = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)

        let bytes = Data((0..<128).map { UInt8($0 % 199) })
        let stagingPath = try writeFile(path: "library/_ingest_staging/session-escape/IMG_0703.JPG", bytes: bytes)
        let outsideFinalPath = externalRoot.appendingPathComponent("IMG_0703.JPG", isDirectory: false).path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0703.JPG",
            sourcePath: "/source/DCIM/100/IMG_0703.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: outsideFinalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job])
            XCTFail("Expected commit to reject final path outside destination root")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(_, _, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertEqual(failure.phase, .commit)
            XCTAssertTrue(failure.message.contains("outside library root"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: outsideFinalPath))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
        }
    }

    func testCommitTruncatesStemAndUsesUntruncatedBaseFor255ByteCollisionsOnAPFS() throws {
        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)

        let ascii255Name = "\(String(repeating: "a", count: 251)).JPG"
        let utf8_255Name = "\(String(repeating: "📷", count: 62))e\u{0301}.JPG"
        XCTAssertEqual(ascii255Name.utf8.count, 255)
        XCTAssertEqual(utf8_255Name.utf8.count, 255)

        let existingBaseBytes = Data("existing-base".utf8)
        let existingCollision1Bytes = Data("existing-collision-1".utf8)
        let incomingAsciiBytes = Data("incoming-ascii-new".utf8)
        let incomingUtf8Bytes = Data("incoming-utf8-new".utf8)

        let plannedAscii1Name = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(to: ascii255Name, suffix: 1)
        let expectedAscii2Name = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(to: ascii255Name, suffix: 2)
        let plannedUtf8_1Name = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(to: utf8_255Name, suffix: 1)
        let expectedUtf8_2Name = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(to: utf8_255Name, suffix: 2)

        _ = try writeFile(path: "library/2026/\(ascii255Name)", bytes: existingBaseBytes)
        _ = try writeFile(path: "library/2026/\(plannedAscii1Name)", bytes: existingCollision1Bytes)
        _ = try writeFile(path: "library/2026/\(utf8_255Name)", bytes: existingBaseBytes)
        _ = try writeFile(path: "library/2026/\(plannedUtf8_1Name)", bytes: existingCollision1Bytes)

        let stagingAscii = try writeFile(path: "library/_ingest_staging/session-255/1.JPG", bytes: incomingAsciiBytes)
        let stagingUtf8 = try writeFile(path: "library/_ingest_staging/session-255/2.JPG", bytes: incomingUtf8Bytes)

        let asciiJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/\(ascii255Name)",
            sourcePath: "/source/DCIM/100/\(ascii255Name)",
            stagingPath: stagingAscii,
            plannedFinalPath: libraryRoot.appendingPathComponent("2026/\(plannedAscii1Name)").path,
            plannedCollisionSuffix: 1,
            bytesCopied: Int64(incomingAsciiBytes.count),
            sourceHashSHA256: sha256Hex(incomingAsciiBytes)
        )
        let utf8Job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/\(utf8_255Name)",
            sourcePath: "/source/DCIM/100/\(utf8_255Name)",
            stagingPath: stagingUtf8,
            plannedFinalPath: libraryRoot.appendingPathComponent("2026/\(plannedUtf8_1Name)").path,
            plannedCollisionSuffix: 1,
            bytesCopied: Int64(incomingUtf8Bytes.count),
            sourceHashSHA256: sha256Hex(incomingUtf8Bytes)
        )

        let results = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [asciiJob, utf8Job])
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].disposition, .committed)
        XCTAssertEqual(results[1].disposition, .committed)

        let expectedAscii2Path = libraryRoot.appendingPathComponent("2026/\(expectedAscii2Name)").path
        let expectedUtf8_2Path = libraryRoot.appendingPathComponent("2026/\(expectedUtf8_2Name)").path
        XCTAssertEqual((expectedAscii2Path as NSString).lastPathComponent.utf8.count, 255)
        XCTAssertLessThanOrEqual((expectedUtf8_2Path as NSString).lastPathComponent.utf8.count, 255)
        XCTAssertEqual(results[0].finalPath, expectedAscii2Path)
        XCTAssertTrue(results[0].collisionResolved)
        XCTAssertEqual(results[0].collisionSuffix, 2)
        XCTAssertEqual(results[1].finalPath, expectedUtf8_2Path)
        XCTAssertTrue(results[1].collisionResolved)
        XCTAssertEqual(results[1].collisionSuffix, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedAscii2Path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedUtf8_2Path))
    }

    func testCommitDetectsDuplicateAgainstUntruncatedBaseWhenPlannedWithTruncatedCollisionSuffix() throws {
        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)

        let ascii254Name = "\(String(repeating: "c", count: 250)).JPG"
        XCTAssertEqual(ascii254Name.utf8.count, 254)

        let bytes = Data("identical-254-byte-photo".utf8)
        _ = try writeFile(path: "library/2026/\(ascii254Name)", bytes: bytes)
        let stagingPath = try writeFile(path: "library/_ingest_staging/session-254-dup/1.JPG", bytes: bytes)

        let planned1Name = CollisionFilenameBuilder.filenameByAppendingCollisionSuffix(to: ascii254Name, suffix: 1)
        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/\(ascii254Name)",
            sourcePath: "/source/DCIM/100/\(ascii254Name)",
            stagingPath: stagingPath,
            plannedFinalPath: libraryRoot.appendingPathComponent("2026/\(planned1Name)").path,
            plannedCollisionSuffix: 1,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        let results = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job])
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].disposition, .duplicateNotCopied)
        XCTAssertEqual(results[0].finalPath, libraryRoot.appendingPathComponent("2026/\(ascii254Name)").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingPath))
    }

    func testCommitSucceedsWhenDestinationRootUsesPrivateTmpPrefix() throws {
        let unique = "fyluro-private-root-\(UUID().uuidString.lowercased())"
        let baseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        let libraryRoot = baseRoot.appendingPathComponent("library", isDirectory: true)
        let stagingFile = libraryRoot
            .appendingPathComponent("_ingest_staging/session-private/IMG_1765.JPG", isDirectory: false)
        try FileManager.default.createDirectory(
            at: stagingFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: baseRoot) }

        let bytes = Data((0..<512).map { UInt8($0 % 223) })
        try bytes.write(to: stagingFile)
        let plannedFinalPath = libraryRoot
            .appendingPathComponent("2026/202606/cam/Photos/IMG_1765.JPG", isDirectory: false)
            .path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1765.JPG",
            sourcePath: "/source/DCIM/100/IMG_1765.JPG",
            stagingPath: stagingFile.path,
            plannedFinalPath: plannedFinalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        let results = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job])
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].disposition, .committed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plannedFinalPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingFile.path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: plannedFinalPath)), bytes)
    }

    func testCommitHandlesMixedTmpAndPrivateTmpRootAndTargetPaths() throws {
        let unique = "fyluro-mixed-root-\(UUID().uuidString.lowercased())"
        let privateBaseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        let privateLibraryRoot = privateBaseRoot.appendingPathComponent("library", isDirectory: true)
        let tmpLibraryRoot = URL(fileURLWithPath: "/tmp/\(unique)/library", isDirectory: true)
        let stagingDir = privateLibraryRoot.appendingPathComponent("_ingest_staging/session-mixed", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: privateBaseRoot) }

        let commitBytes = Data("mixed-commit-new".utf8)
        let stagingNew = stagingDir.appendingPathComponent("IMG_1766.JPG", isDirectory: false)
        try commitBytes.write(to: stagingNew)
        let tmpTargetNew = tmpLibraryRoot
            .appendingPathComponent("2026/202606/cam/Photos/IMG_1766.JPG", isDirectory: false)
            .path

        let newJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1766.JPG",
            sourcePath: "/source/DCIM/100/IMG_1766.JPG",
            stagingPath: stagingNew.path,
            plannedFinalPath: tmpTargetNew,
            bytesCopied: Int64(commitBytes.count),
            sourceHashSHA256: sha256Hex(commitBytes)
        )

        let newResults = try StagingCommitEngine(destinationRoot: privateLibraryRoot).commit(files: [newJob])
        XCTAssertEqual(newResults.count, 1)
        XCTAssertEqual(newResults[0].disposition, .committed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpTargetNew))

        let stagingDup = stagingDir.appendingPathComponent("IMG_1766_DUP.JPG", isDirectory: false)
        try commitBytes.write(to: stagingDup)
        let dupJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1766.JPG",
            sourcePath: "/source/DCIM/100/IMG_1766.JPG",
            stagingPath: stagingDup.path,
            plannedFinalPath: tmpTargetNew,
            bytesCopied: Int64(commitBytes.count),
            sourceHashSHA256: sha256Hex(commitBytes)
        )

        let dupResults = try StagingCommitEngine(destinationRoot: privateLibraryRoot).commit(files: [dupJob])
        XCTAssertEqual(dupResults.count, 1)
        XCTAssertEqual(dupResults[0].disposition, .duplicateNotCopied)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingDup.path))

        let reverseBytes = Data("mixed-commit-reverse".utf8)
        let stagingReverse = stagingDir.appendingPathComponent("IMG_1767.JPG", isDirectory: false)
        try reverseBytes.write(to: stagingReverse)
        let privateTargetReverse = privateLibraryRoot
            .appendingPathComponent("2026/202606/cam/Photos/IMG_1767.JPG", isDirectory: false)
            .path

        let reverseJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1767.JPG",
            sourcePath: "/source/DCIM/100/IMG_1767.JPG",
            stagingPath: stagingReverse.path,
            plannedFinalPath: privateTargetReverse,
            bytesCopied: Int64(reverseBytes.count),
            sourceHashSHA256: sha256Hex(reverseBytes)
        )

        let reverseResults = try StagingCommitEngine(destinationRoot: tmpLibraryRoot).commit(files: [reverseJob])
        XCTAssertEqual(reverseResults.count, 1)
        XCTAssertEqual(reverseResults[0].disposition, .committed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: privateTargetReverse))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingReverse.path))
    }

    func testCommitStillRejectsSymlinkAndOutsidePathUnderPrivateTmpRoot() throws {
        let unique = "fyluro-private-guard-\(UUID().uuidString.lowercased())"
        let baseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        let libraryRoot = baseRoot.appendingPathComponent("library", isDirectory: true)
        let externalRoot = baseRoot.appendingPathComponent("outside", isDirectory: true)
        let photosDir = libraryRoot.appendingPathComponent("Photos", isDirectory: true)
        let stagingDir = libraryRoot.appendingPathComponent("_ingest_staging/session-guard", isDirectory: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseRoot) }

        let symlinkYearPath = photosDir.appendingPathComponent("2026", isDirectory: true).path
        try FileManager.default.createSymbolicLink(atPath: symlinkYearPath, withDestinationPath: externalRoot.path)

        let bytes = Data((0..<256).map { UInt8($0 % 197) })
        let stagingFile = stagingDir.appendingPathComponent("IMG_1768.JPG", isDirectory: false)
        try bytes.write(to: stagingFile)

        let symlinkJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1768.JPG",
            sourcePath: "/source/DCIM/100/IMG_1768.JPG",
            stagingPath: stagingFile.path,
            plannedFinalPath: libraryRoot
                .appendingPathComponent("Photos/2026/202606/cam/IMG_1768.JPG", isDirectory: false)
                .path,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [symlinkJob])
            XCTFail("Expected commit to reject intermediate symlink under /private/tmp root")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(_, _, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertTrue(failure.message.contains("symbolic link"), "Got: \(failure.message)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingFile.path))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: externalRoot.path).isEmpty)
        }

        let traversalTarget = "/private/tmp/\(unique)/library/2026/../../outside/IMG_1769.JPG"
        let traversalJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1769.JPG",
            sourcePath: "/source/DCIM/100/IMG_1769.JPG",
            stagingPath: stagingFile.path,
            plannedFinalPath: traversalTarget,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [traversalJob])
            XCTFail("Expected commit to reject traversal path under /private/tmp root")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(_, _, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertTrue(failure.message.contains("outside library root"), "Got: \(failure.message)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingFile.path))
        }

        let siblingTarget = externalRoot.appendingPathComponent("IMG_1770.JPG", isDirectory: false).path
        let siblingJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_1770.JPG",
            sourcePath: "/source/DCIM/100/IMG_1770.JPG",
            stagingPath: stagingFile.path,
            plannedFinalPath: siblingTarget,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        do {
            _ = try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [siblingJob])
            XCTFail("Expected commit to reject sibling path outside /private/tmp root")
        } catch let error as StagingCommitEngine.EngineError {
            guard case .runFailed(_, _, let failure) = error else {
                return XCTFail("Unexpected engine error: \(error)")
            }
            XCTAssertTrue(failure.message.contains("outside library root"), "Got: \(failure.message)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: siblingTarget))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagingFile.path))
        }
    }

    func testCommitPreservesPlannedCollisionSuffixWhenSuffixedPathDoesNotExistYet() throws {
        let bytes = Data("within-batch-collision-second".utf8)
        let stagingPath = try writeFile(path: "_ingest_staging/session-suffix/IMG_0001-1.JPG", bytes: bytes)
        let plannedFinalPath = tempRoot
            .appendingPathComponent("2026/202603/cam/Photos/IMG_0001-1.JPG", isDirectory: false)
            .path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/101/IMG_0001.JPG",
            sourcePath: "/source/DCIM/101/IMG_0001.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: plannedFinalPath,
            plannedCollisionSuffix: 1,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(destinationRoot: tempRoot).commit(files: [job]).first
        )
        XCTAssertEqual(result.disposition, .committed)
        XCTAssertEqual(result.finalPath, plannedFinalPath)
        XCTAssertTrue(result.collisionResolved)
        XCTAssertEqual(result.collisionSuffix, 1)
    }

    func testCommitSkipDuplicateCheckCommitsToSuffixAndStillRejectsSymlinks() throws {
        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let bytes = Data("identical-film-photo".utf8)
        let existingPath = try writeFile(path: "library/1998/199807/pentax/Photos/IMG_0001.JPG", bytes: bytes)
        let stagingPath = try writeFile(path: "library/_ingest_staging/session-film/IMG_0001.JPG", bytes: bytes)

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0001.JPG",
            sourcePath: "/source/DCIM/100/IMG_0001.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: existingPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes),
            skipDuplicateCheck: true
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [job]).first
        )
        XCTAssertEqual(result.disposition, .committed)
        XCTAssertEqual(
            result.finalPath,
            libraryRoot.appendingPathComponent("1998/199807/pentax/Photos/IMG_0001-1.JPG").path
        )
        XCTAssertTrue(result.collisionResolved)
        XCTAssertEqual(result.collisionSuffix, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: existingPath)), bytes)

        // Symlinks must still be rejected even when skipDuplicateCheck is true (I-9).
        let symlinkPath = libraryRoot.appendingPathComponent("1998/199807/pentax/Photos/SYM.JPG").path
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: existingPath)
        let symlinkStaging = try writeFile(path: "library/_ingest_staging/session-film/SYM.JPG", bytes: bytes)
        let symlinkJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/SYM.JPG",
            sourcePath: "/source/DCIM/100/SYM.JPG",
            stagingPath: symlinkStaging,
            plannedFinalPath: symlinkPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes),
            skipDuplicateCheck: true
        )
        XCTAssertThrowsError(try StagingCommitEngine(destinationRoot: libraryRoot).commit(files: [symlinkJob])) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertTrue(failure.message.contains("symbolic link"))
        }
    }

    func testCommitDuplicateMatchingPlannedSuffixIsNotMarkedCollisionResolved() throws {
        let bytes = Data("duplicate-at-suffix-1".utf8)
        _ = try writeFile(path: "2026/202603/cam/Photos/IMG_0001.JPG", bytes: Data("different-base".utf8))
        let existingOne = try writeFile(path: "2026/202603/cam/Photos/IMG_0001-1.JPG", bytes: bytes)
        let stagingPath = try writeFile(path: "_ingest_staging/session-dup-1/IMG_0001-1.JPG", bytes: bytes)

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0001.JPG",
            sourcePath: "/source/DCIM/100/IMG_0001.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: existingOne,
            plannedCollisionSuffix: 1,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        let result = try XCTUnwrap(
            try StagingCommitEngine(destinationRoot: tempRoot).commit(files: [job]).first
        )
        XCTAssertEqual(result.disposition, .duplicateNotCopied)
        XCTAssertEqual(result.finalPath, existingOne)
        XCTAssertFalse(result.collisionResolved)
        XCTAssertEqual(result.collisionSuffix, 1)
    }

    func testCommitFailsFastOnDatalessExistingFileAndRespectsHardwareVerificationFlag() throws {
        let bytes = Data("existing-library-bytes".utf8)
        let existingPath = try writeFile(path: "2026/202603/cam/Photos/IMG_0009.JPG", bytes: bytes)
        let stagingA = try writeFile(path: "_ingest_staging/session-dl/A.JPG", bytes: bytes)

        var datalessHooks = SafeDestinationFileOpener.Hooks.system
        datalessHooks.isDataless = { _ in true }
        let jobA = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0009.JPG",
            sourcePath: "/source/DCIM/100/IMG_0009.JPG",
            stagingPath: stagingA,
            plannedFinalPath: existingPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )
        XCTAssertThrowsError(
            try StagingCommitEngine(destinationRoot: tempRoot, fileOpenerHooks: datalessHooks).commit(files: [jobA])
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertTrue(failure.message.contains("SF_DATALESS"))
        }

        var cacheCalls = 0
        var cacheHooks = SafeDestinationFileOpener.Hooks.system
        cacheHooks.disableOSCache = { _ in
            cacheCalls += 1
            return 0
        }

        _ = try StagingCommitEngine(
            destinationRoot: tempRoot,
            configuration: .init(hardwareVerification: true),
            fileOpenerHooks: cacheHooks
        ).commit(files: [jobA])
        XCTAssertEqual(cacheCalls, 1)

        _ = try StagingCommitEngine(
            destinationRoot: tempRoot,
            configuration: .init(hardwareVerification: false),
            fileOpenerHooks: cacheHooks
        ).commit(files: [jobA])
        XCTAssertEqual(cacheCalls, 1)
    }

    func testCommitRejectsSymlinkedAndEscapedStagingPathsForSameAndCrossVolume() throws {
        let externalRoot = tempRoot.deletingLastPathComponent()
            .appendingPathComponent("fyluro-staging-escape-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let libraryRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let stagingDir = libraryRoot.appendingPathComponent("_ingest_staging/session-sec", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let bytes = Data("secret-staging-payload".utf8)
        let outsideFile = externalRoot.appendingPathComponent("outside.jpg")
        try bytes.write(to: outsideFile)

        let symlinkStaging = stagingDir.appendingPathComponent("sym.jpg")
        try FileManager.default.createSymbolicLink(atPath: symlinkStaging.path, withDestinationPath: outsideFile.path)

        let plannedFinal = libraryRoot.appendingPathComponent("2026/202603/cam/Photos/sym.jpg").path
        let symlinkJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/sym.jpg",
            sourcePath: "/source/DCIM/100/sym.jpg",
            stagingPath: symlinkStaging.path,
            plannedFinalPath: plannedFinal,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )
        let escapedJob = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/outside.jpg",
            sourcePath: "/source/DCIM/100/outside.jpg",
            stagingPath: outsideFile.path,
            plannedFinalPath: libraryRoot.appendingPathComponent("2026/202603/cam/Photos/outside.jpg").path,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        for simulateXDev in [false, true] {
            XCTAssertThrowsError(
                try StagingCommitEngine(
                    destinationRoot: libraryRoot,
                    simulateCrossVolumeRename: simulateXDev
                ).commit(files: [symlinkJob])
            ) { error in
                guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                    return XCTFail("Expected runFailed, got \(error)")
                }
                XCTAssertTrue(failure.message.contains("symbolic link"), "Got: \(failure.message)")
            }

            XCTAssertThrowsError(
                try StagingCommitEngine(
                    destinationRoot: libraryRoot,
                    simulateCrossVolumeRename: simulateXDev
                ).commit(files: [escapedJob])
            ) { error in
                guard case StagingCommitEngine.EngineError.runFailed(_, _, let failure) = error else {
                    return XCTFail("Expected runFailed, got \(error)")
                }
                XCTAssertTrue(failure.message.contains("outside library root"), "Got: \(failure.message)")
            }
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plannedFinal))
    }

    func testCommitDirectoryCacheBoundsOpenDescriptorsAndClosesOnSuccessAndFailure() throws {
        let baselineFDs = countOpenFileDescriptors()
        var jobs: [StagingCommitEngine.FileJob] = []
        for index in 0..<20 {
            let filename = String(format: "IMG_%04d.JPG", index)
            let bytes = Data("payload-\(index)".utf8)
            let stagingPath = try writeFile(
                path: "_ingest_staging/session-fd-cache/d\(index)/\(filename)",
                bytes: bytes
            )
            let plannedFinalPath = tempRoot
                .appendingPathComponent("Photos/2026/202603/cam-\(index)/\(filename)", isDirectory: false)
                .path
            jobs.append(StagingCommitEngine.FileJob(
                relativePath: "DCIM/100/\(filename)",
                sourcePath: "/source/DCIM/100/\(filename)",
                stagingPath: stagingPath,
                plannedFinalPath: plannedFinalPath,
                bytesCopied: Int64(bytes.count),
                sourceHashSHA256: sha256Hex(bytes)
            ))
        }

        var maxDeltaFDs = 0
        let results = try StagingCommitEngine(
            destinationRoot: tempRoot,
            configuration: .init(directoryCacheCapacity: 4),
            onCommitted: { _ in
                let delta = self.countOpenFileDescriptors() - baselineFDs
                maxDeltaFDs = max(maxDeltaFDs, delta)
                XCTAssertLessThanOrEqual(delta, 12)
            }
        ).commit(files: jobs)

        XCTAssertEqual(results.count, jobs.count)
        XCTAssertLessThanOrEqual(maxDeltaFDs, 12)
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)

        let okBytes = Data("ok-before-failure".utf8)
        let okStaging = try writeFile(path: "_ingest_staging/session-fd-fail/OK.JPG", bytes: okBytes)
        let okFinal = tempRoot.appendingPathComponent("Photos/2026/202604/cam-ok/OK.JPG", isDirectory: false).path
        let missingStaging = tempRoot.appendingPathComponent("_ingest_staging/session-fd-fail/MISSING.JPG").path
        let missingFinal = tempRoot.appendingPathComponent("Photos/2026/202604/cam-missing/MISSING.JPG", isDirectory: false).path

        let failingJobs = [
            StagingCommitEngine.FileJob(
                relativePath: "DCIM/100/OK.JPG",
                sourcePath: "/source/DCIM/100/OK.JPG",
                stagingPath: okStaging,
                plannedFinalPath: okFinal,
                bytesCopied: Int64(okBytes.count),
                sourceHashSHA256: sha256Hex(okBytes)
            ),
            StagingCommitEngine.FileJob(
                relativePath: "DCIM/100/MISSING.JPG",
                sourcePath: "/source/DCIM/100/MISSING.JPG",
                stagingPath: missingStaging,
                plannedFinalPath: missingFinal,
                bytesCopied: 10,
                sourceHashSHA256: sha256Hex(Data("0123456789".utf8))
            )
        ]

        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(directoryCacheCapacity: 4)
            ).commit(files: failingJobs)
        ) { error in
            guard case StagingCommitEngine.EngineError.runFailed(let partialResults, _, let failure) = error else {
                return XCTFail("Expected runFailed, got \(error)")
            }
            XCTAssertEqual(partialResults.count, 1)
            XCTAssertEqual(failure.phase, .commit)
        }
        XCTAssertEqual(countOpenFileDescriptors(), baselineFDs)
    }

    func testCommitNewlyCreatedDirectoryUpdatesCacheForSameBatchCollisionAndDuplicate() throws {
        let firstBytes = Data("same-batch-original".utf8)
        let differentBytes = Data("same-batch-different-content".utf8)
        let targetDir = tempRoot.appendingPathComponent("Photos/2026/202605/newcam", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetDir.path))
        let targetPath = targetDir.appendingPathComponent("IMG_0001.JPG", isDirectory: false).path
        let suffixedPath = targetDir.appendingPathComponent("IMG_0001-1.JPG", isDirectory: false).path

        let staging1 = try writeFile(path: "_ingest_staging/session-newdir/1.JPG", bytes: firstBytes)
        let staging2 = try writeFile(path: "_ingest_staging/session-newdir/2.JPG", bytes: firstBytes)
        let staging3 = try writeFile(path: "_ingest_staging/session-newdir/3.JPG", bytes: differentBytes)

        let jobs = [
            StagingCommitEngine.FileJob(
                relativePath: "DCIM/100/IMG_0001.JPG",
                sourcePath: "/source/DCIM/100/IMG_0001.JPG",
                stagingPath: staging1,
                plannedFinalPath: targetPath,
                bytesCopied: Int64(firstBytes.count),
                sourceHashSHA256: sha256Hex(firstBytes)
            ),
            StagingCommitEngine.FileJob(
                relativePath: "DCIM/101/IMG_0001.JPG",
                sourcePath: "/source/DCIM/101/IMG_0001.JPG",
                stagingPath: staging2,
                plannedFinalPath: targetPath,
                bytesCopied: Int64(firstBytes.count),
                sourceHashSHA256: sha256Hex(firstBytes)
            ),
            StagingCommitEngine.FileJob(
                relativePath: "DCIM/102/IMG_0001.JPG",
                sourcePath: "/source/DCIM/102/IMG_0001.JPG",
                stagingPath: staging3,
                plannedFinalPath: targetPath,
                bytesCopied: Int64(differentBytes.count),
                sourceHashSHA256: sha256Hex(differentBytes)
            )
        ]

        let results = try StagingCommitEngine(destinationRoot: tempRoot).commit(files: jobs)
        XCTAssertEqual(results.count, 3)

        XCTAssertEqual(results[0].disposition, .committed)
        XCTAssertEqual(results[0].finalPath, targetPath)
        XCTAssertFalse(results[0].collisionResolved)

        XCTAssertEqual(results[1].disposition, .duplicateNotCopied)
        XCTAssertEqual(results[1].finalPath, targetPath)
        XCTAssertFalse(results[1].collisionResolved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging2))

        XCTAssertEqual(results[2].disposition, .committed)
        XCTAssertEqual(results[2].finalPath, suffixedPath)
        XCTAssertTrue(results[2].collisionResolved)
        XCTAssertEqual(results[2].collisionSuffix, 1)

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: targetPath)), firstBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: suffixedPath)), differentBytes)
    }

    func testCommitRejectsNonPositiveDirectoryCacheCapacity() throws {
        let bytes = Data("payload".utf8)
        let stagingPath = try writeFile(path: "_ingest_staging/session-cap/IMG_0001.JPG", bytes: bytes)
        let finalPath = tempRoot.appendingPathComponent("Photos/2026/202603/cam/IMG_0001.JPG", isDirectory: false).path

        let job = StagingCommitEngine.FileJob(
            relativePath: "DCIM/100/IMG_0001.JPG",
            sourcePath: "/source/DCIM/100/IMG_0001.JPG",
            stagingPath: stagingPath,
            plannedFinalPath: finalPath,
            bytesCopied: Int64(bytes.count),
            sourceHashSHA256: sha256Hex(bytes)
        )

        XCTAssertThrowsError(
            try StagingCommitEngine(
                destinationRoot: tempRoot,
                configuration: .init(directoryCacheCapacity: 0)
            ).commit(files: [job])
        ) { error in
            guard case StagingCommitEngine.EngineError.invalidConfiguration(let message) = error else {
                return XCTFail("Expected invalidConfiguration, got \(error)")
            }
            XCTAssertTrue(message.contains("directoryCacheCapacity"))
        }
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

    @discardableResult
    private func writeFile(path: String, bytes: Data) throws -> String {
        let fileURL = tempRoot.appendingPathComponent(path, isDirectory: false)
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try bytes.write(to: fileURL)
        return fileURL.path
    }

    private func sha256Hex(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { rawBuffer in
            _ = CC_SHA256(rawBuffer.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private final class DirectoryListingCountingFileManager: FileManager {
    private var listingCounts: [String: Int] = [:]

    override func contentsOfDirectory(atPath path: String) throws -> [String] {
        let normalized = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        listingCounts[normalized, default: 0] += 1
        return try super.contentsOfDirectory(atPath: path)
    }

    func listingCount(forPath path: String) -> Int {
        let normalized = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        return listingCounts[normalized] ?? 0
    }
}
