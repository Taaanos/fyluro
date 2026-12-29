import Foundation
import FyluroCore
import XCTest
@testable import fyluroLauncher

final class LauncherPathTemplatesStoreTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-path-templates-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testFileLocationHonorsEnvironmentOverrideAndDevHooksAndXCTest() {
        let envOverride = LauncherPathTemplatesFileLocation.fileURL(
            environment: [LauncherPathTemplatesFileLocation.environmentOverrideKey: "/tmp/custom-templates.json"],
            devHooksState: .disabled
        )
        XCTAssertEqual(envOverride.path, "/tmp/custom-templates.json")

        let devURL = LauncherPathTemplatesFileLocation.fileURL(
            environment: [:],
            devHooksState: .enabled(LauncherDevHooks.Configuration(
                sourcePath: nil,
                destinationPath: nil,
                defaultsSuiteName: "ui-walk-suite",
                stateLogPath: nil
            ))
        )
        XCTAssertTrue(devURL.lastPathComponent.contains("fyluro-dev-path-templates-ui-walk-suite.json"))

        let testURL = LauncherPathTemplatesFileLocation.fileURL(
            environment: ["XCTestConfigurationFilePath": "/tmp/fake.xctestconfiguration"],
            devHooksState: .disabled
        )
        XCTAssertTrue(testURL.lastPathComponent.hasPrefix("fyluro-test-path-templates-"))
    }

    func testFileStoreSaveAndLoadRoundTripSchemaVersion1() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("PathTemplates.json", isDirectory: false)
        let store = LauncherPathTemplatesFileStore(fileURL: fileURL)

        XCTAssertEqual(store.load(), .missing)

        let entry = SavedPathTemplate(
            name: "Day + Camera",
            template: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}",
            pinned: true
        )
        let movedAside = try store.save([entry])
        XCTAssertNil(movedAside)

        let rawJSON = try Data(contentsOf: fileURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: rawJSON) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)

        XCTAssertEqual(store.load(), .loaded([entry]))
    }

    @MainActor
    func testCorruptFileReportsWarningAndBacksUpBeforeFirstWrite() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("PathTemplates.json", isDirectory: false)
        let corruptContents = Data("{not valid json".utf8)
        try corruptContents.write(to: fileURL)

        let fixedDate = Date(timeIntervalSince1970: 1_766_700_000)
        let fileStore = LauncherPathTemplatesFileStore(fileURL: fileURL, now: { fixedDate })

        let store = LauncherPathTemplatesStore(remembering: fileStore)
        XCTAssertNotNil(store.loadWarning)
        XCTAssertTrue(store.customTemplates.isEmpty)

        let validTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{media_type}")
        let added = store.addCustomTemplate(name: "Recovered Day", template: validTemplate, pinned: false)
        XCTAssertNotNil(added)

        XCTAssertNil(store.loadWarning)
        XCTAssertNotNil(store.recoveryNotice)

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let backupName = try XCTUnwrap(files.first(where: { $0.hasPrefix("PathTemplates.corrupt-") }))
        let backupData = try Data(contentsOf: dir.appendingPathComponent(backupName))
        XCTAssertEqual(backupData, corruptContents)
    }

    func testTransferRejectsInvalidSchemaVersionAndInvalidTokens() throws {
        let validEntry = SavedPathTemplate(
            name: "Valid",
            template: "{YYYY}/{YYYY}-{MM}-{DD}/{media_type}",
            pinned: false
        )
        let exported = try LauncherPathTemplatesTransfer.exportData(templates: [validEntry])
        let decoded = try LauncherPathTemplatesTransfer.decodeImportData(exported)
        XCTAssertEqual(decoded, [validEntry])

        let badVersion = Data(#"{"schemaVersion":2,"templates":[]}"#.utf8)
        XCTAssertThrowsError(try LauncherPathTemplatesTransfer.decodeImportData(badVersion)) { error in
            XCTAssertEqual(error as? LauncherPathTemplatesTransferError, .unsupportedSchemaVersion(2))
        }

        let badToken = Data(#"{"schemaVersion":1,"templates":[{"id":"00000000-0000-0000-0000-000000000001","name":"Bad","template":"{YYYY}/{unknown_token}","pinned":false}]}"#.utf8)
        XCTAssertThrowsError(try LauncherPathTemplatesTransfer.decodeImportData(badToken)) { error in
            guard case .invalidTemplate(let index, _)? = error as? LauncherPathTemplatesTransferError else {
                XCTFail("Expected invalidTemplate, got \(error)")
                return
            }
            XCTAssertEqual(index, 0)
        }
    }

    func testBuiltInPresetsIncludeAll12V1SchemesAndDayPresets() {
        XCTAssertEqual(BuiltInPathPreset.all.map(\.template), FolderTemplate.builtInPresets)
        XCTAssertEqual(BuiltInPathPreset.standardV1Presets.count, 12)
        XCTAssertEqual(Set(BuiltInPathPreset.standardV1Presets.map(\.template)), Set(FolderTemplate.allV1Templates))
        XCTAssertEqual(BuiltInPathPreset.dayAndFlatPresets.count, 3)

        let expectedDayPresets: [(id: String, name: String, template: FolderTemplate)] = [
            (id: "builtin.day.camera", name: "Day + Camera", template: .dayWithCameraPreset),
            (id: "builtin.day.only", name: "Day Only", template: .dayOnlyPreset),
            (id: "builtin.camera.day", name: "Camera First (Day)", template: .cameraFirstDayPreset),
        ]
        for (actual, expected) in zip(BuiltInPathPreset.dayAndFlatPresets, expectedDayPresets) {
            XCTAssertEqual(actual.id, expected.id)
            XCTAssertEqual(actual.name, expected.name)
            XCTAssertEqual(actual.template, expected.template)
        }

        for preset in BuiltInPathPreset.standardV1Presets {
            XCTAssertEqual(preset.name, preset.template.displayLabel)
        }

        for preset in BuiltInPathPreset.all {
            XCTAssertEqual(try? FolderTemplate(canonicalString: preset.template.canonicalString), preset.template)
        }
    }

    func testLegacyV1UserDefaultsMigrationPreservesTemplateAndWritesTemplateKey() throws {
        let suiteName = "LauncherPathSchemeMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("YYYY/MM", forKey: "fyluro.launcher.pathScheme.chronologicalLayout")
        defaults.set(false, forKey: "fyluro.launcher.pathScheme.includeCameraFolder")
        defaults.set(true, forKey: "fyluro.launcher.pathScheme.splitPhotoCompression")

        let memory = LauncherPathSchemeMemory(userDefaults: defaults)
        let loaded = memory.loadAppliedPathScheme()

        let expected = FolderTemplate.fromV1(
            chronologicalLayout: .yearMonthNested,
            includeCameraFolder: false,
            splitPhotoCompression: true
        )
        XCTAssertEqual(loaded.template, expected)
        XCTAssertEqual(
            defaults.string(forKey: "fyluro.launcher.pathScheme.template"),
            expected.canonicalString
        )
    }

    @MainActor
    func testSettingsStoreStructuredEditorActionsAndValidation() throws {
        let stub = StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        let store = LauncherPathSchemeSettingsStore(pathSchemeRemembering: stub)

        XCTAssertFalse(store.hasPendingChanges)
        XCTAssertFalse(store.canApplyDraft)
        XCTAssertNil(store.draftValidationErrorMessage)

        store.draftSegments = [EditablePathSegment(tokens: [EditableSegmentToken(token: .cameraModel)])]
        XCTAssertNil(store.validatedDraftTemplate)
        XCTAssertNotNil(store.draftValidationErrorMessage)
        XCTAssertFalse(store.canApplyDraft)

        store.draftSegments = [EditablePathSegment()]
        store.selectedSegmentIndex = 0
        store.appendQuickYearMonthDay()
        store.addSegment()
        store.appendToken(.mediaType)
        store.defaultSeparator = .underscore
        store.appendToken(.rawSplit)

        let expected = try FolderTemplate(canonicalString: "{YYYY}-{MM}-{DD}/{media_type}_{raw_split}")
        XCTAssertEqual(store.validatedDraftTemplate, expected)
        XCTAssertTrue(store.canApplyDraft)

        store.toggleSeparator(forTokenAt: 1, inSegmentAt: 1)
        let toggled = try FolderTemplate(canonicalString: "{YYYY}-{MM}-{DD}/{media_type}-{raw_split}")
        XCTAssertEqual(store.validatedDraftTemplate, toggled)

        store.applyDraft()
        XCTAssertEqual(store.appliedConfiguration.template, toggled)
        XCTAssertEqual(stub.savedConfigurations.last?.template, toggled)
        XCTAssertFalse(store.canApplyDraft)

        store.resetDraftToDefault()
        XCTAssertEqual(store.validatedDraftTemplate, LauncherPathSchemeConfiguration.default.template)
        XCTAssertTrue(store.canApplyDraft)
    }

    func testPreviewTreeBuilderRendersAll5SampleItemsViaPlanner() throws {
        let template = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}/{raw_split}")
        let paths = LauncherPathPreviewTreeBuilder.buildSampleRelativePaths(for: template)

        XCTAssertTrue(paths.contains("2026/2026-03-14/sony-a7iv/Photos/RAW/DSC01234.ARW"))
        XCTAssertTrue(paths.contains("2026/2026-03-14/sony-a7iv/Photos/Non-RAW/DSC01235.JPG"))
        XCTAssertTrue(paths.contains("2026/2026-03-14/sony-a7iv/Videos/C0001.MP4"))
        XCTAssertTrue(paths.contains("2026/2026-03-14/sony-a7iv/Videos/C0001M01.XML"))
        XCTAssertTrue(paths.contains("2026/2026-03-14/audio/REC001.WAV"))
        XCTAssertTrue(paths.contains("_unsorted/sony-a7iv/Photos/Non-RAW/SCAN0001.JPG"))

        let rows = LauncherPathPreviewTreeBuilder.buildTreeRows(for: template)
        XCTAssertTrue(rows.contains(where: { $0.name == "DSC01234.ARW" }))
        XCTAssertTrue(rows.contains(where: { $0.name == "C0001M01.XML" }))
        XCTAssertTrue(rows.contains(where: { $0.name == "_unsorted" && $0.depth == 0 }))
    }

    @MainActor
    func testStoreDuplicateRenamePinDeleteWorkflow() throws {
        let store = LauncherPathTemplatesStore(remembering: StubLauncherPathTemplatesRemembering())
        let dayTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")

        let first = try XCTUnwrap(store.duplicate(name: "Day + Camera", template: dayTemplate))
        XCTAssertEqual(first.name, "Day + Camera Copy")
        XCTAssertFalse(first.pinned)

        store.togglePinned(id: first.id)
        XCTAssertEqual(store.pinnedCustomTemplates.map(\.id), [first.id])

        store.renameTemplate(id: first.id, name: "My Day Layout")
        XCTAssertEqual(store.customTemplates.first?.name, "My Day Layout")

        let updatedTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}/{raw_split}")
        XCTAssertTrue(store.updateTemplate(id: first.id, template: updatedTemplate))
        XCTAssertEqual(store.customTemplates.first?.template, updatedTemplate.canonicalString)
        XCTAssertFalse(store.updateTemplate(id: UUID(), template: updatedTemplate))

        store.deleteTemplate(id: first.id)
        XCTAssertTrue(store.customTemplates.isEmpty)
    }

    @MainActor
    func testFileHealthTransitionsMalformedRecoveredHealthy() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("PathTemplates.json", isDirectory: false)
        try Data("{broken".utf8).write(to: fileURL)

        let fixedDate = Date(timeIntervalSince1970: 1_766_700_000)
        let fileStore = LauncherPathTemplatesFileStore(fileURL: fileURL, now: { fixedDate })
        let store = LauncherPathTemplatesStore(remembering: fileStore)

        if case .malformed = store.fileHealth {
            XCTAssertNotNil(store.loadWarning)
            XCTAssertNil(store.recoveryNotice)
        } else {
            XCTFail("Expected .malformed fileHealth, got \(store.fileHealth)")
        }

        let validTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{media_type}")
        XCTAssertNotNil(store.addCustomTemplate(name: "Recovered", template: validTemplate))

        if case .recovered = store.fileHealth {
            XCTAssertNil(store.loadWarning)
            XCTAssertNotNil(store.recoveryNotice)
        } else {
            XCTFail("Expected .recovered fileHealth, got \(store.fileHealth)")
        }

        let cleanDir = try makeTempDir()
        let cleanURL = cleanDir.appendingPathComponent("PathTemplates.json", isDirectory: false)
        try Data("{broken".utf8).write(to: cleanURL)
        let cleanStore = LauncherPathTemplatesStore(remembering: LauncherPathTemplatesFileStore(fileURL: cleanURL))
        if case .malformed = cleanStore.fileHealth {} else {
            XCTFail("Expected .malformed before file removal")
        }
        try FileManager.default.removeItem(at: cleanURL)
        cleanStore.reload()
        XCTAssertEqual(cleanStore.fileHealth, .healthy)
    }
}
