import CommonCrypto
import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroEngine

final class EnginePOSIXPrimitivesTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-posix-primitives-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testPOSIXFileSyncRetriesEINTRFallsBackAndPropagatesHardError() {
        var fullSyncCalls = 0
        var fsyncCalls = 0
        let appliedOutcome = POSIXFileSync.syncVolumeWithFullSyncFallback(
            42,
            fullSyncOp: { _ in
                fullSyncCalls += 1
                if fullSyncCalls == 1 {
                    errno = EINTR
                    return -1
                }
                return 0
            },
            fsyncOp: { _ in
                fsyncCalls += 1
                return 0
            }
        )
        XCTAssertEqual(appliedOutcome, .fullSyncApplied)
        XCTAssertEqual(fullSyncCalls, 2)
        XCTAssertEqual(fsyncCalls, 0)

        for unsupportedCode in [ENOTSUP, EINVAL, ENOTTY] {
            var fallbackFsyncCalls = 0
            let fallbackOutcome = POSIXFileSync.syncVolumeWithFullSyncFallback(
                42,
                fullSyncOp: { _ in
                    errno = unsupportedCode
                    return -1
                },
                fsyncOp: { _ in
                    fallbackFsyncCalls += 1
                    if fallbackFsyncCalls == 1 {
                        errno = EINTR
                        return -1
                    }
                    return 0
                }
            )
            XCTAssertEqual(fallbackOutcome, .fallbackFsyncApplied)
            XCTAssertEqual(fallbackFsyncCalls, 2)
        }

        var hardErrorFsyncCalls = 0
        let hardErrorOutcome = POSIXFileSync.syncVolumeWithFullSyncFallback(
            42,
            fullSyncOp: { _ in
                errno = EIO
                return -1
            },
            fsyncOp: { _ in
                hardErrorFsyncCalls += 1
                return 0
            }
        )
        XCTAssertEqual(hardErrorOutcome, .failed(errno: EIO))
        XCTAssertEqual(hardErrorFsyncCalls, 0)

        var directFullSyncCalls = 0
        var directFsyncCalls = 0
        let directOutcome = POSIXFileSync.sync(
            42,
            fullSync: false,
            fullSyncOp: { _ in
                directFullSyncCalls += 1
                return 0
            },
            fsyncOp: { _ in
                directFsyncCalls += 1
                return 0
            }
        )
        XCTAssertEqual(directOutcome, .applied)
        XCTAssertEqual(directFullSyncCalls, 0)
        XCTAssertEqual(directFsyncCalls, 1)
    }

    func testPOSIXCacheControlClassifiesOutcomesAndPreservesErrno() {
        XCTAssertEqual(
            POSIXCacheControl.disableOSCache(42, disableOp: { _ in 0 }),
            .applied
        )

        for unsupportedCode in [ENOTSUP, EINVAL, ENOTTY] {
            XCTAssertEqual(
                POSIXCacheControl.disableOSCache(42, disableOp: { _ in
                    errno = unsupportedCode
                    return -1
                }),
                .unsupported
            )
            XCTAssertEqual(
                POSIXCacheControl.disableOSCacheAllowingUnsupported(42, disableOp: { _ in
                    errno = unsupportedCode
                    return -1
                }),
                0
            )
        }

        XCTAssertEqual(
            POSIXCacheControl.disableOSCache(42, disableOp: { _ in
                errno = EIO
                return -1
            }),
            .failed(errno: EIO)
        )

        errno = 0
        XCTAssertEqual(
            POSIXCacheControl.disableOSCacheAllowingUnsupported(42, disableOp: { _ in
                errno = EIO
                return -1
            }),
            -1
        )
        XCTAssertEqual(errno, EIO)
    }

    func testPOSIXFileIORetriesEINTRHandlesShortWritesAndClearsNonBlocking() throws {
        var readAttempts = 0
        var readBuffer = [UInt8](repeating: 0, count: 4)
        let bytesRead = try POSIXFileIO.readChunk(from: 7, into: &readBuffer) { _, pointer, _ in
            readAttempts += 1
            if readAttempts == 1 {
                errno = EINTR
                return -1
            }
            let bytes: [UInt8] = [1, 2, 3]
            pointer.copyMemory(from: bytes, byteCount: bytes.count)
            return bytes.count
        }
        XCTAssertEqual(readAttempts, 2)
        XCTAssertEqual(bytesRead, 3)
        XCTAssertEqual(Array(readBuffer[0..<3]), [1, 2, 3])

        XCTAssertThrowsError(
            try POSIXFileIO.readChunk(from: 7, into: &readBuffer) { _, _, _ in
                errno = EACCES
                return -1
            }
        ) { error in
            XCTAssertEqual(error as? POSIXFileIOError, .readFailed(errno: EACCES))
        }

        let payload = Data("hello world".utf8)
        var collected = Data()
        var writeAttempts = 0
        try POSIXFileIO.writeAll(to: 7, data: payload) { _, pointer, remaining in
            writeAttempts += 1
            if writeAttempts == 2 {
                errno = EINTR
                return -1
            }
            let chunkCount = min(3, remaining)
            collected.append(pointer.assumingMemoryBound(to: UInt8.self), count: chunkCount)
            return chunkCount
        }
        XCTAssertEqual(collected, payload)

        XCTAssertThrowsError(
            try POSIXFileIO.writeAll(to: 7, data: payload) { _, _, _ in 0 }
        ) { error in
            XCTAssertEqual(error as? POSIXFileIOError, .zeroBytesWritten)
        }

        XCTAssertThrowsError(
            try POSIXFileIO.writeAll(to: 7, data: payload) { _, _, _ in
                errno = ENOSPC
                return -1
            }
        ) { error in
            XCTAssertEqual(error as? POSIXFileIOError, .writeFailed(errno: ENOSPC))
        }

        let fileURL = tempRoot.appendingPathComponent("nonblock.bin")
        try Data("x".utf8).write(to: fileURL)
        let fd = open(fileURL.path, O_RDONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertNotEqual(fcntl(fd, F_GETFL) & O_NONBLOCK, 0)
        POSIXFileIO.clearNonBlockingFlag(on: fd)
        XCTAssertEqual(fcntl(fd, F_GETFL) & O_NONBLOCK, 0)
    }

    func testStreamingSHA256HasherMatchesReferenceAndSupportsProgressAndCancellation() throws {
        let emptyExpected = sha256Hex(Data())
        XCTAssertEqual(StreamingSHA256Hasher.hashHex(Data()), emptyExpected)

        let payload = Data((0..<4_096).map { UInt8(($0 * 13 + 7) % 251) })
        let expected = sha256Hex(payload)
        var incremental = StreamingSHA256Hasher()
        let firstPart = payload.subdata(in: 0..<1_000)
        let secondPart = Array(payload.subdata(in: 1_000..<payload.count))
        incremental.update(data: firstPart)
        incremental.update(bytes: secondPart, count: secondPart.count)
        XCTAssertEqual(incremental.finalizeHex(), expected)

        let fileURL = tempRoot.appendingPathComponent("hash.bin")
        try payload.write(to: fileURL)
        let fd = open(fileURL.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        var initial = Data()
        var initialBuf = [UInt8](repeating: 0, count: 500)
        let initialRead = try POSIXFileIO.readChunk(from: fd, into: &initialBuf)
        initial.append(contentsOf: initialBuf[0..<initialRead])

        var deltas: [Int64] = []
        var totals: [Int64] = []
        let streamed = try StreamingSHA256Hasher.hashFileDescriptor(
            fd,
            chunkSize: 1_024,
            initialBytes: initial,
            onChunkRead: { chunkBytes, totalBytes in
                deltas.append(chunkBytes)
                totals.append(totalBytes)
            }
        )
        XCTAssertEqual(streamed.hash, expected)
        XCTAssertEqual(streamed.bytesRead, Int64(payload.count))
        XCTAssertEqual(deltas.reduce(0, +), Int64(payload.count - initialRead))
        XCTAssertEqual(totals.last, Int64(payload.count))

        let cancelFD = open(fileURL.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(cancelFD, 0)
        defer { close(cancelFD) }
        struct CancelledSentinel: Error {}
        XCTAssertThrowsError(
            try StreamingSHA256Hasher.hashFileDescriptor(
                cancelFD,
                chunkSize: 1_024,
                shouldCancel: { true },
                onCancelled: { CancelledSentinel() }
            )
        ) { error in
            XCTAssertTrue(error is CancelledSentinel)
        }
    }

    func testSafeSourceFileOpenerValidatesRegularSymlinkNonRegularSizeAndMissing() throws {
        let opener = SafeSourceFileOpener()
        let regularURL = tempRoot.appendingPathComponent("sample.jpg")
        let bytes = Data("source-payload".utf8)
        try bytes.write(to: regularURL)

        let opened = try opener.openRegularFileForRead(
            atPath: regularURL.path,
            expectedBytes: Int64(bytes.count)
        )
        defer { close(opened.fileDescriptor) }
        XCTAssertEqual(opened.sizeBytes, Int64(bytes.count))
        XCTAssertEqual(fcntl(opened.fileDescriptor, F_GETFL) & O_NONBLOCK, 0)

        XCTAssertThrowsError(
            try opener.openRegularFileForRead(atPath: regularURL.path, expectedBytes: Int64(bytes.count + 1))
        ) { error in
            XCTAssertEqual(
                error as? SafeSourceFileOpenerError,
                .sizeMismatch(path: regularURL.path, expectedBytes: Int64(bytes.count + 1), actualBytes: Int64(bytes.count))
            )
        }

        let symlinkURL = tempRoot.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: regularURL.path)
        XCTAssertThrowsError(try opener.openRegularFileForRead(atPath: symlinkURL.path)) { error in
            XCTAssertEqual(error as? SafeSourceFileOpenerError, .symlinkNotAllowed(path: symlinkURL.path))
        }

        let dirURL = tempRoot.appendingPathComponent("dir", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try opener.openRegularFileForRead(atPath: dirURL.path)) { error in
            XCTAssertEqual(error as? SafeSourceFileOpenerError, .nonRegularFile(path: dirURL.path))
        }

        let fifoPath = tempRoot.appendingPathComponent("pipe.jpg").path
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
        XCTAssertThrowsError(try opener.openRegularFileForRead(atPath: fifoPath)) { error in
            XCTAssertEqual(error as? SafeSourceFileOpenerError, .nonRegularFile(path: fifoPath))
        }

        let missingPath = tempRoot.appendingPathComponent("missing.jpg").path
        XCTAssertThrowsError(try opener.openRegularFileForRead(atPath: missingPath)) { error in
            guard case SafeSourceFileOpenerError.openFailed(let path, let code) = error else {
                return XCTFail("Expected openFailed, got \(error)")
            }
            XCTAssertEqual(path, missingPath)
            XCTAssertEqual(code, ENOENT)
        }
    }

    private func sha256Hex(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { rawBuffer in
            _ = CC_SHA256(rawBuffer.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
