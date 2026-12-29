import Foundation
import XCTest
@testable import FyluroCore
@testable import fyluroLauncher

private final class InMemoryCameraLabelsPreference: LauncherCameraLabelsPreferring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(isEnabled: Bool = false) {
        value = isEnabled
    }

    var isEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); defer { lock.unlock() }; value = newValue }
    }
}

private final class InMemoryCatalogRemembering: LauncherCameraCatalogRemembering {
    var result: CameraUserCatalogLoadResult
    var saved: [[String: String]] = []
    var movedAside: URL?
    var saveError: Error?

    init(_ result: CameraUserCatalogLoadResult = .missing) {
        self.result = result
    }

    func load() -> CameraUserCatalogLoadResult { result }

    func save(_ entries: [String: String]) throws -> URL? {
        if let saveError { throw saveError }
        saved.append(entries)
        result = .loaded(entries)
        return movedAside
    }
}

@MainActor
final class LauncherCameraCatalogStoreTests: XCTestCase {
    func testMalformedFileWarnsStartsEmptyAndClearsWarningAfterSaveWithRecoveryNotice() {
        let memory = InMemoryCatalogRemembering(.malformed("bad json"))
        memory.movedAside = URL(fileURLWithPath: "/tmp/CameraCatalog.corrupt-20260929-101500.json")
        let store = LauncherCameraCatalogStore(remembering: memory, preference: InMemoryCameraLabelsPreference(isEnabled: true))

        XCTAssertNotNil(store.loadWarning)
        XCTAssertTrue(store.entries.isEmpty)

        store.save(code: "AC003", name: "OsmoAction4")

        XCTAssertNil(store.loadWarning)
        XCTAssertEqual(
            store.recoveryNotice,
            "The unreadable catalog file was kept as CameraCatalog.corrupt-20260929-101500.json."
        )
    }

    func testSaveFailureSurfacesErrorAndKeepsEntriesUnchanged() {
        struct Boom: LocalizedError { var errorDescription: String? { "disk full" } }
        let memory = InMemoryCatalogRemembering()
        memory.saveError = Boom()
        let store = LauncherCameraCatalogStore(remembering: memory, preference: InMemoryCameraLabelsPreference(isEnabled: true))

        XCTAssertFalse(store.save(code: "AC003", name: "OsmoAction4"))

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(store.revision, 0)
        XCTAssertTrue(store.saveError?.contains("disk full") == true)
    }

    func testUpdateDetectedCamerasIncludesEveryDistinctCodeInMultiCodeRow() {
        let memory = InMemoryCatalogRemembering(.missing)
        let store = LauncherCameraCatalogStore(remembering: memory, preference: InMemoryCameraLabelsPreference(isEnabled: true))

        store.updateDetectedCameras(from: [
            LauncherSourceCameraSummary(
                label: "iphone-15-pro",
                fileCount: 6,
                rawModelCodes: ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"]
            ),
        ])

        XCTAssertEqual(store.detectedCameras.map(\.rawModelCode), ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"])
        XCTAssertEqual(store.unmappedDetectedCameras.map(\.rawModelCode), ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"])

        XCTAssertTrue(store.save(code: "iPhone 15 Pro", name: "My iPhone"))
        XCTAssertEqual(store.unmappedDetectedCameras.map(\.rawModelCode), ["Apple iPhone 15 Pro 13mm"])
        XCTAssertEqual(
            store.codesSharingFolder(code: "Apple iPhone 15 Pro 13mm", name: "My iPhone"),
            ["IPHONE 15 PRO"]
        )
    }
}

final class LauncherCameraCatalogFileStoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: FileManager.default.temporaryDirectory,
            create: true
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testSaveCreatesDirectoryAndRoundTripsThroughReader() throws {
        let fileURL = tempRoot.appendingPathComponent("Fyluro/CameraCatalog.json")
        let store = LauncherCameraCatalogFileStore(fileURL: fileURL)

        XCTAssertEqual(store.load(), .missing)
        XCTAssertNil(try store.save(["SM-A546B": "Galaxy A54 5G"]))

        XCTAssertEqual(store.load(), .loaded(["SM-A546B": "Galaxy A54 5G"]))
        XCTAssertEqual(CameraUserCatalogReader(fileURL: fileURL).loadEntries(), ["SM-A546B": "Galaxy A54 5G"])
    }

    func testSaveMovesUnreadableFileAsideInsteadOfOverwritingIt() throws {
        let fileURL = tempRoot.appendingPathComponent("CameraCatalog.json")
        try "{ hand edited, broken".write(to: fileURL, atomically: true, encoding: .utf8)
        let fixedNow = Date(timeIntervalSince1970: 1_790_000_000)
        let store = LauncherCameraCatalogFileStore(fileURL: fileURL, now: { fixedNow })

        let movedAside = try XCTUnwrap(try store.save(["AC003": "OsmoAction4"]))

        XCTAssertTrue(movedAside.lastPathComponent.hasPrefix("CameraCatalog.corrupt-"))
        XCTAssertTrue(movedAside.lastPathComponent.hasSuffix(".json"))
        XCTAssertEqual(try String(contentsOf: movedAside, encoding: .utf8), "{ hand edited, broken")
        XCTAssertEqual(store.load(), .loaded(["AC003": "OsmoAction4"]))
    }

    func testSaveDoesNotMoveAValidFileAside() throws {
        let fileURL = tempRoot.appendingPathComponent("CameraCatalog.json")
        let store = LauncherCameraCatalogFileStore(fileURL: fileURL)
        _ = try store.save(["AC003": "OsmoAction4"])

        XCTAssertNil(try store.save(["AC003": "OsmoAction4", "FC8482": "Mini4 Pro"]))

        let siblings = try FileManager.default.contentsOfDirectory(atPath: tempRoot.path)
        XCTAssertEqual(siblings, ["CameraCatalog.json"])
    }

    func testCameraCatalogFileLocationIsolatesUnderXCTest() {
        let testURL = LauncherCameraCatalogFileLocation.fileURL(
            environment: ["XCTestConfigurationFilePath": "/tmp/fake.xctestconfiguration"],
            devHooksState: .disabled
        )
        XCTAssertTrue(testURL.lastPathComponent.hasPrefix("fyluro-test-camera-catalog-"))
        XCTAssertTrue(testURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))

        // Earlier E2E suites in the same process may set FYLURO_CAMERA_CATALOG_PATH globally.
        let overrideKey = CameraUserCatalogFileLocation.environmentOverrideKey
        let previousOverride = getenv(overrideKey).map { String(cString: $0) }
        unsetenv(overrideKey)
        defer {
            if let previousOverride {
                setenv(overrideKey, previousOverride, 1)
            }
        }

        let defaultStoreURL = LauncherCameraCatalogFileStore().fileURL
        XCTAssertTrue(defaultStoreURL.lastPathComponent.hasPrefix("fyluro-test-camera-catalog-"))
        XCTAssertFalse(defaultStoreURL.path.contains("Application Support/Fyluro/CameraCatalog.json"))
    }

    func testCorruptFileBackupAppendsCollisionSuffixes() throws {
        let fileURL = tempRoot.appendingPathComponent("CameraCatalog.json")
        let fixedNow = Date(timeIntervalSince1970: 1_790_000_000)

        try "first".write(to: fileURL, atomically: true, encoding: .utf8)
        let firstBackup = try CorruptFileBackup.moveAside(at: fileURL, now: { fixedNow })

        try "second".write(to: fileURL, atomically: true, encoding: .utf8)
        let secondBackup = try CorruptFileBackup.moveAside(at: fileURL, now: { fixedNow })

        try "third".write(to: fileURL, atomically: true, encoding: .utf8)
        let thirdBackup = try CorruptFileBackup.moveAside(at: fileURL, now: { fixedNow })

        XCTAssertFalse(firstBackup.lastPathComponent.hasSuffix("-1.json"))
        XCTAssertTrue(secondBackup.lastPathComponent.hasSuffix("-1.json"))
        XCTAssertTrue(thirdBackup.lastPathComponent.hasSuffix("-2.json"))
        XCTAssertEqual(try String(contentsOf: firstBackup, encoding: .utf8), "first")
        XCTAssertEqual(try String(contentsOf: secondBackup, encoding: .utf8), "second")
        XCTAssertEqual(try String(contentsOf: thirdBackup, encoding: .utf8), "third")
    }
}

@MainActor
final class LauncherCameraInventoryRowPresentationTests: XCTestCase {
    func testUnmappedCameraUsesOriginalModelCasingWithoutFolderSuffix() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.missing),
            preference: InMemoryCameraLabelsPreference(isEnabled: false)
        )
        let entry = LauncherSourceCameraSummary(label: "ilce-7cm2", fileCount: 100, rawModelCode: "ILCE-7CM2")

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "ILCE-7CM2", folderSuffix: nil))
    }

    func testCatalogMappedCameraShowsRawCodeAndFolderSuffix() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.loaded(["ILCE-7CM2": "Sony A7C II"])),
            preference: InMemoryCameraLabelsPreference(isEnabled: true)
        )
        let entry = LauncherSourceCameraSummary(label: "sony-a7c-ii", fileCount: 100, rawModelCode: "ILCE-7CM2")

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "ILCE-7CM2", folderSuffix: "sony-a7c-ii"))
    }

    func testStaleCatalogScanKeepsScannedFolderLabel() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.missing),
            preference: InMemoryCameraLabelsPreference(isEnabled: true)
        )
        let entry = LauncherSourceCameraSummary(label: "sony-a7c-ii", fileCount: 100, rawModelCode: "ILCE-7CM2")

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "sony-a7c-ii", folderSuffix: nil))
    }

    func testUnknownCameraUsesDisplayLabel() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.missing),
            preference: InMemoryCameraLabelsPreference(isEnabled: false)
        )
        let entry = LauncherSourceCameraSummary(label: CameraLabeler.unknownLabel, fileCount: 4, rawModelCode: nil)

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "Unknown camera", folderSuffix: nil))
    }

    func testMultiCodeUnmappedRowShowsMostCommonRawCode() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.missing),
            preference: InMemoryCameraLabelsPreference(isEnabled: false)
        )
        let entry = LauncherSourceCameraSummary(
            label: "iphone-15-pro",
            fileCount: 5,
            rawModelCodes: ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"]
        )

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "iPhone 15 Pro", folderSuffix: nil))
    }

    func testMultiCodeRowMatchesCatalogLabelOnSecondaryCode() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.loaded([
                "APPLE IPHONE 15 PRO 13MM": "iPhone 15 Pro",
            ])),
            preference: InMemoryCameraLabelsPreference(isEnabled: true)
        )
        let entry = LauncherSourceCameraSummary(
            label: "iphone-15-pro",
            fileCount: 5,
            rawModelCodes: ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"]
        )

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "Apple iPhone 15 Pro 13mm", folderSuffix: "iphone-15-pro"))
    }

    func testMultiCodeRowWithSharedCatalogLabelShowsMostCommonCodeAndFolder() {
        let store = LauncherCameraCatalogStore(
            remembering: InMemoryCatalogRemembering(.loaded([
                "IPHONE 15 PRO": "My iPhone",
                "APPLE IPHONE 15 PRO 13MM": "My iPhone",
            ])),
            preference: InMemoryCameraLabelsPreference(isEnabled: true)
        )
        let entry = LauncherSourceCameraSummary(
            label: "my-iphone",
            fileCount: 5,
            rawModelCodes: ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"]
        )

        let row = LauncherCameraInventoryRowPresentation.make(for: entry, catalogStore: store)

        XCTAssertEqual(row, LauncherCameraInventoryRowPresentation(primary: "iPhone 15 Pro", folderSuffix: "my-iphone"))
    }
}
