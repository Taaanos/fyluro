import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import FyluroEngine

final class SafeDestinationFileOpenerTests: XCTestCase {
    private var baseRoot: URL!
    private var libraryRoot: URL!
    private var outsideRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-safe-opener-\(UUID().uuidString.lowercased())"
        baseRoot = URL(fileURLWithPath: "/private/tmp/\(unique)", isDirectory: true)
        libraryRoot = baseRoot.appendingPathComponent("library", isDirectory: true)
        outsideRoot = baseRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let baseRoot {
            try? FileManager.default.removeItem(at: baseRoot)
        }
    }

    func testContainmentHandlesPrivateTmpPrefixAndRejectsEscape() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let unique = baseRoot.lastPathComponent
        let tmpTarget = "/tmp/\(unique)/library/2026/202606/cam/Photos/IMG_0001.JPG"

        let components = try opener.relativePathComponents(for: tmpTarget)
        XCTAssertEqual(components.directoryComponents, ["2026", "202606", "cam", "Photos"])
        XCTAssertEqual(components.filename, "IMG_0001.JPG")

        let outsidePath = outsideRoot.appendingPathComponent("escape.jpg").path
        XCTAssertThrowsError(try opener.relativePathComponents(for: outsidePath)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot(let message) = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
            XCTAssertTrue(message.contains("outside library root"))
        }

        let traversalPath = "\(libraryRoot.path)/2026/../../outside/escape.jpg"
        XCTAssertThrowsError(try opener.relativePathComponents(for: traversalPath)) { error in
            guard case SafeDestinationFileOpenerError.outsideDestinationRoot = error else {
                return XCTFail("Expected outsideDestinationRoot, got \(error)")
            }
        }
    }

    func testRejectsIntermediateAndLeafSymlinks() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)

        let dirLink = libraryRoot.appendingPathComponent("symlink-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(atPath: dirLink.path, withDestinationPath: outsideRoot.path)
        let pathThroughDirLink = dirLink.appendingPathComponent("IMG_0001.JPG").path

        XCTAssertThrowsError(try opener.inspectExistingEntry(atPath: pathThroughDirLink)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed(let message) = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
            XCTAssertTrue(message.contains("symbolic link"))
        }

        let realFile = outsideRoot.appendingPathComponent("target.jpg")
        try Data("target".utf8).write(to: realFile)
        let leafLink = libraryRoot.appendingPathComponent("leaf.jpg")
        try FileManager.default.createSymbolicLink(atPath: leafLink.path, withDestinationPath: realFile.path)

        XCTAssertThrowsError(try opener.openExistingFileForRead(atPath: leafLink.path, disableOSCache: false)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }

        let danglingLink = libraryRoot.appendingPathComponent("dangling.jpg")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLink.path,
            withDestinationPath: outsideRoot.appendingPathComponent("missing.jpg").path
        )
        XCTAssertThrowsError(try opener.inspectExistingEntry(atPath: danglingLink.path)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
    }

    func testDirectoryAndNamedPipeReturnNonRegularWithoutBlocking() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let dirURL = libraryRoot.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        XCTAssertEqual(try opener.inspectExistingEntry(atPath: dirURL.path), .nonRegular)
        if case .nonRegular = try opener.openExistingFileForRead(atPath: dirURL.path, disableOSCache: false) {
            // expected
        } else {
            XCTFail("Expected .nonRegular for directory")
        }

        let fifoPath = libraryRoot.appendingPathComponent("pipe.jpg").path
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
        XCTAssertEqual(try opener.inspectExistingEntry(atPath: fifoPath), .nonRegular)
        if case .nonRegular = try opener.openExistingFileForRead(atPath: fifoPath, disableOSCache: false) {
            // expected
        } else {
            XCTFail("Expected .nonRegular for FIFO without blocking")
        }
    }

    func testDatalessFileFailsFastInInspectAndOpen() throws {
        let fileURL = libraryRoot.appendingPathComponent("cloud.jpg")
        try Data("placeholder".utf8).write(to: fileURL)

        var hooks = SafeDestinationFileOpener.Hooks.system
        hooks.isDataless = { _ in true }
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot, hooks: hooks)

        XCTAssertThrowsError(try opener.inspectExistingEntry(atPath: fileURL.path)) { error in
            guard case SafeDestinationFileOpenerError.datalessFileNotAllowed(let message) = error else {
                return XCTFail("Expected datalessFileNotAllowed, got \(error)")
            }
            XCTAssertTrue(message.contains("SF_DATALESS"))
        }

        XCTAssertThrowsError(try opener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: true)) { error in
            guard case SafeDestinationFileOpenerError.datalessFileNotAllowed = error else {
                return XCTFail("Expected datalessFileNotAllowed, got \(error)")
            }
        }
    }

    func testDisableOSCacheHookCalledConditionallyAndErrorPropagates() throws {
        let fileURL = libraryRoot.appendingPathComponent("photo.jpg")
        try Data("bytes".utf8).write(to: fileURL)

        var cacheDisableCalls = 0
        var hooks = SafeDestinationFileOpener.Hooks.system
        hooks.disableOSCache = { _ in
            cacheDisableCalls += 1
            return 0
        }
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot, hooks: hooks)

        let skippedResult = try opener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: false)
        if case .regularFile(let opened) = skippedResult {
            close(opened.fileDescriptor)
        } else {
            XCTFail("Expected .regularFile")
        }
        XCTAssertEqual(cacheDisableCalls, 0)

        let enabledResult = try opener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: true)
        if case .regularFile(let opened) = enabledResult {
            close(opened.fileDescriptor)
            XCTAssertEqual(opened.identity.sizeBytes, 5)
        } else {
            XCTFail("Expected .regularFile")
        }
        XCTAssertEqual(cacheDisableCalls, 1)

        var failingHooks = SafeDestinationFileOpener.Hooks.system
        failingHooks.disableOSCache = { _ in
            errno = EIO
            return -1
        }
        let failingOpener = SafeDestinationFileOpener(destinationRoot: libraryRoot, hooks: failingHooks)
        XCTAssertThrowsError(try failingOpener.openExistingFileForRead(atPath: fileURL.path, disableOSCache: true)) { error in
            guard case SafeDestinationFileOpenerError.ioFailed(let message) = error else {
                return XCTFail("Expected ioFailed, got \(error)")
            }
            XCTAssertTrue(message.contains("disable OS cache"))
        }
    }

    func testOpenOrCreateDirectoryCreatesNestedDirsAndRejectsSymlink() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let dirFD = try opener.openOrCreateDirectory(atRelativeComponents: ["_ingest_staging", "session-1", "nested"])
        close(dirFD)

        let expectedDir = libraryRoot.appendingPathComponent("_ingest_staging/session-1/nested", isDirectory: true)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedDir.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        let linkDir = libraryRoot.appendingPathComponent("linked-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(atPath: linkDir.path, withDestinationPath: outsideRoot.path)
        XCTAssertThrowsError(try opener.openOrCreateDirectory(atRelativeComponents: ["linked-dir", "sub"])) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideRoot.appendingPathComponent("sub").path))
    }

    func testCreateNewFileExclusiveRejectsExistingFileAndSymlink() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let dirFD = try opener.openOrCreateDirectory(atRelativeComponents: ["out"])
        defer { close(dirFD) }

        let createdFD = try opener.createNewFileExclusive(named: "new.txt", in: dirFD)
        XCTAssertEqual(write(createdFD, "hello", 5), 5)
        XCTAssertEqual(close(createdFD), 0)

        XCTAssertThrowsError(try opener.createNewFileExclusive(named: "new.txt", in: dirFD)) { error in
            XCTAssertEqual(error as? SafeDestinationFileOpenerError, .destinationNowExists)
        }
        let existingData = try Data(contentsOf: libraryRoot.appendingPathComponent("out/new.txt"))
        XCTAssertEqual(existingData, Data("hello".utf8))

        let outsideTarget = outsideRoot.appendingPathComponent("target.txt")
        try Data("original".utf8).write(to: outsideTarget)
        let linkURL = libraryRoot.appendingPathComponent("out/link.txt")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: outsideTarget.path)

        XCTAssertThrowsError(try opener.createNewFileExclusive(named: "link.txt", in: dirFD)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideTarget), Data("original".utf8))
    }

    func testRenameFileExclusiveRejectsExistingFileAndSymlink() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let dirFD = try opener.openOrCreateDirectory(atRelativeComponents: ["ren"])
        defer { close(dirFD) }

        let srcFD = try opener.createNewFileExclusive(named: "src.tmp", in: dirFD)
        XCTAssertEqual(write(srcFD, "payload", 7), 7)
        XCTAssertEqual(close(srcFD), 0)

        try opener.renameFileExclusive(from: "src.tmp", in: dirFD, to: "dst.txt", in: dirFD)
        XCTAssertEqual(try Data(contentsOf: libraryRoot.appendingPathComponent("ren/dst.txt")), Data("payload".utf8))

        let src2FD = try opener.createNewFileExclusive(named: "src2.tmp", in: dirFD)
        XCTAssertEqual(write(src2FD, "other", 5), 5)
        XCTAssertEqual(close(src2FD), 0)

        XCTAssertThrowsError(try opener.renameFileExclusive(from: "src2.tmp", in: dirFD, to: "dst.txt", in: dirFD)) { error in
            XCTAssertEqual(error as? SafeDestinationFileOpenerError, .destinationNowExists)
        }
        XCTAssertEqual(try Data(contentsOf: libraryRoot.appendingPathComponent("ren/dst.txt")), Data("payload".utf8))

        let outsideTarget = outsideRoot.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: outsideTarget)
        try FileManager.default.createSymbolicLink(
            atPath: libraryRoot.appendingPathComponent("ren/sym.txt").path,
            withDestinationPath: outsideTarget.path
        )

        XCTAssertThrowsError(try opener.renameFileExclusive(from: "src2.tmp", in: dirFD, to: "sym.txt", in: dirFD)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: outsideTarget), Data("keep".utf8))
        try opener.unlinkFileNoFollow(named: "src2.tmp", in: dirFD)
        XCTAssertFalse(FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent("ren/src2.tmp").path))
        // Missing file unlink succeeds idempotently.
        XCTAssertNoThrow(try opener.unlinkFileNoFollow(named: "does-not-exist.tmp", in: dirFD))
    }

    func testListDirectoryEntryNamesInspectKindAndRemoveDirectoryNoFollow() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let dirFD = try opener.openOrCreateDirectory(atRelativeComponents: ["listing"])
        defer { close(dirFD) }

        let fileFD = try opener.createNewFileExclusive(named: "file.txt", in: dirFD)
        close(fileFD)
        let subFD = try opener.openOrCreateDirectory(atRelativeComponents: ["listing", "sub"])
        close(subFD)
        try FileManager.default.createSymbolicLink(
            atPath: libraryRoot.appendingPathComponent("listing/link").path,
            withDestinationPath: outsideRoot.path
        )

        let names = try opener.listDirectoryEntryNames(in: dirFD)
        XCTAssertEqual(Set(names), Set(["file.txt", "sub", "link"]))
        // Caller's directory descriptor must remain open after listing.
        XCTAssertEqual(try opener.inspectDirectoryEntryKind(named: "file.txt", in: dirFD), .other)
        XCTAssertEqual(try opener.inspectDirectoryEntryKind(named: "sub", in: dirFD), .directory)
        XCTAssertEqual(try opener.inspectDirectoryEntryKind(named: "link", in: dirFD), .symlink)
        XCTAssertEqual(try opener.inspectDirectoryEntryKind(named: "missing", in: dirFD), .missing)
        XCTAssertNotNil(opener.descriptorModificationTimeInterval(for: dirFD))

        // ignoreNotEmpty leaves non-empty directory in place; symlink directory is rejected.
        let rootFD = try XCTUnwrap(opener.openDestinationRootDirectory(createIfMissing: false))
        defer { close(rootFD) }
        XCTAssertNoThrow(try opener.removeDirectoryNoFollow(named: "listing", in: rootFD, ignoreNotEmpty: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent("listing").path))

        XCTAssertThrowsError(try opener.removeDirectoryNoFollow(named: "link", in: dirFD)) { error in
            guard case SafeDestinationFileOpenerError.symlinkNotAllowed = error else {
                return XCTFail("Expected symlinkNotAllowed, got \(error)")
            }
        }
        XCTAssertNoThrow(try opener.removeDirectoryNoFollow(named: "sub", in: dirFD))
        XCTAssertFalse(FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent("listing/sub").path))
        XCTAssertNoThrow(try opener.removeDirectoryNoFollow(named: "sub", in: dirFD))
    }

    func testRenameFileExclusiveAllowingCrossVolumeRenamesAtomically() throws {
        let opener = SafeDestinationFileOpener(destinationRoot: libraryRoot)
        let srcDirFD = try opener.openOrCreateDirectory(atRelativeComponents: ["src"])
        let dstDirFD = try opener.openOrCreateDirectory(atRelativeComponents: ["dst"])
        defer {
            close(srcDirFD)
            close(dstDirFD)
        }

        let createdFD = try opener.createNewFileExclusive(named: "item.tmp", in: srcDirFD)
        XCTAssertEqual(write(createdFD, "abc", 3), 3)
        XCTAssertEqual(close(createdFD), 0)

        let outcome = try opener.renameFileExclusiveAllowingCrossVolume(
            from: "item.tmp",
            in: srcDirFD,
            to: "item.jpg",
            in: dstDirFD
        )
        XCTAssertEqual(outcome, .renamed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent("src/item.tmp").path))
        XCTAssertEqual(try Data(contentsOf: libraryRoot.appendingPathComponent("dst/item.jpg")), Data("abc".utf8))
    }
}
