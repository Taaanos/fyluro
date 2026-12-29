import AppKit
import Foundation
import FyluroCore
import FyluroEngine
import SwiftUI
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherHIGSecondaryWindowsTests: XCTestCase {
    private var hostedViews: [HostedHIGView] = []

    override func tearDownWithError() throws {
        for hosted in hostedViews {
            hosted.close()
        }
        hostedViews.removeAll()
        try super.tearDownWithError()
    }

    private func hostPane<Content: View>(
        width: CGFloat,
        fixedHeight: CGFloat? = nil,
        title: String = AppBrand.name,
        @ViewBuilder content: () -> Content
    ) -> HostedHIGView {
        let hosted = HostedHIGView(width: width, fixedHeight: fixedHeight, title: title, content: content)
        hostedViews.append(hosted)
        return hosted
    }

    func testFilmModeDraftValidationForNewAndEditedOverrides() {
        var newDraft = FilmModeDraft(remembering: nil)
        newDraft.currentYear = 2026
        XCTAssertFalse(newDraft.canApply)
        XCTAssertNotNil(newDraft.missingRequirementsMessage)
        XCTAssertNil(newDraft.makeOverride())

        let historyEntry = LauncherFilmModeHistoryEntry(
            camera: "Pentax K1000",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: "Jane Doe",
            copyright: nil,
            lens: "50mm f/1.8",
            scannerSetup: "Epson V600"
        )
        let rememberedDraft = FilmModeDraft(remembering: historyEntry)
        XCTAssertEqual(rememberedDraft.camera, "Pentax K1000")
        XCTAssertEqual(rememberedDraft.filmStock, "Kodak Gold 200")
        XCTAssertEqual(rememberedDraft.isoText, "200")
        XCTAssertEqual(rememberedDraft.creator, "Jane Doe")
        XCTAssertEqual(rememberedDraft.yearText, "")
        XCTAssertNil(rememberedDraft.month)
        XCTAssertFalse(rememberedDraft.canApply)
        XCTAssertNil(rememberedDraft.makeOverride())

        let existingOverride = FilmModeOverride(
            year: 1998,
            month: 6,
            camera: "Pentax K1000",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: "Jane Doe",
            copyright: nil
        )
        var editDraft = FilmModeDraft(editing: existingOverride)
        editDraft.currentYear = 2026
        XCTAssertTrue(editDraft.canApply)
        XCTAssertNil(editDraft.missingRequirementsMessage)
        XCTAssertEqual(editDraft.makeOverride(), existingOverride)

        editDraft.yearText = "1800"
        XCTAssertNotNil(editDraft.yearError)
        XCTAssertFalse(editDraft.canApply)
        XCTAssertNil(editDraft.makeOverride())

        editDraft.yearText = "1998"
        editDraft.isoText = "abc"
        XCTAssertNotNil(editDraft.isoError)
        XCTAssertFalse(editDraft.canApply)
        XCTAssertNil(editDraft.makeOverride())
    }

    func testSettingsPathsPaneResizesForPendingWarningsAndReset() {
        let store = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let generalStore = LauncherAutoEjectStore(preference: LauncherAutoEjectPreference(userDefaults: UserDefaults(suiteName: "fyluro-hig-general-\(UUID().uuidString)")!))
        let generalHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "General") {
            LauncherGeneralSettingsView(store: generalStore)
        }
        XCTAssertLessThanOrEqual(generalHost.measuredFittingSize.width, LauncherSettingsWindowMetrics.width + 1.0)
        XCTAssertLessThanOrEqual(generalHost.measuredFittingSize.height, 200.0)

        let templatesStore = LauncherPathTemplatesStore(
            remembering: StubLauncherPathTemplatesRemembering()
        )
        let host = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Paths") {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: store,
                pathTemplatesStore: templatesStore
            )
        }

        XCTAssertFalse(store.hasPendingChanges)
        XCTAssertTrue(store.pendingWarningMessages.isEmpty)
        let cleanHeight = host.measuredFittingSize.height

        store.draftConfiguration = LauncherPathSchemeConfiguration(
            chronologicalLayout: .yearOnly,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )
        host.relayout()

        XCTAssertTrue(store.hasPendingChanges)
        XCTAssertFalse(store.pendingWarningMessages.isEmpty)
        XCTAssertGreaterThan(host.measuredFittingSize.height, cleanHeight + 30.0)

        store.resetDraftToDefault()
        host.relayout()

        XCTAssertFalse(store.hasPendingChanges)
        XCTAssertTrue(store.pendingWarningMessages.isEmpty)
        XCTAssertEqual(host.measuredFittingSize.height, cleanHeight, accuracy: 1.0)
    }

    func testSettingsPathsTokenBarWrapsWithoutHorizontalOverflow() throws {
        let longTemplate = try FolderTemplate(canonicalString: "{YYYY}/{YYYYMM}/{camera_model}/{media_type}-{YYYYMM}")
        let store = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(
                initialConfiguration: LauncherPathSchemeConfiguration(template: longTemplate)
            )
        )
        let templatesStore = LauncherPathTemplatesStore(
            remembering: StubLauncherPathTemplatesRemembering()
        )
        let hosted = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Paths") {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: store,
                pathTemplatesStore: templatesStore
            )
        }

        XCTAssertLessThanOrEqual(hosted.measuredFittingSize.width, LauncherSettingsWindowMetrics.width + 1.0)
    }

    func testSettingsCameraLabelsPaneResizesAcrossStatesAndCapsAtMaxPaneHeight() throws {
        let disabledStore = makeDisabledCameraCatalogStore()
        let disabledHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: disabledStore)
        }
        XCTAssertLessThanOrEqual(disabledHost.measuredFittingSize.height, 235.0)

        let malformedStore = LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.malformed("bad json")),
            preference: StubCameraLabelsPreference(isEnabled: true)
        )
        malformedStore.updateDetectedCameras(from: [
            LauncherSourceCameraSummary(label: "ilce-7m4", fileCount: 12, rawModelCode: "ILCE-7M4"),
            LauncherSourceCameraSummary(label: "ac006", fileCount: 5, rawModelCode: "AC006"),
        ])
        let malformedHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: malformedStore)
        }
        XCTAssertNotNil(malformedStore.loadWarning)
        XCTAssertGreaterThan(malformedHost.measuredFittingSize.height, disabledHost.measuredFittingSize.height)

        let enabledStore = makeEnabledCameraCatalogStoreWithDetectedAndSaved()
        let enabledHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: enabledStore)
        }
        XCTAssertGreaterThan(enabledHost.measuredFittingSize.height, disabledHost.measuredFittingSize.height)

        let manyEntries = Dictionary(uniqueKeysWithValues: (1...20).map { index in
            (String(format: "CAM-%02d", index), String(format: "Camera %02d", index))
        })
        let cappedStore = LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.loaded(manyEntries)),
            preference: StubCameraLabelsPreference(isEnabled: true)
        )
        let cappedHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: cappedStore)
        }
        XCTAssertEqual(cappedHost.measuredFittingSize.height, LauncherSettingsWindowMetrics.maxPaneHeight, accuracy: 1.0)

        let scrollView = try XCTUnwrap(cappedHost.descendants(ofType: NSScrollView.self).first)
        let documentView = try XCTUnwrap(scrollView.documentView)
        XCTAssertGreaterThan(documentView.bounds.height, scrollView.contentView.bounds.height)
    }

    func testRenderSecondaryWindowHIGSnapshotsIfRequested() throws {
        try XCTSkipUnless(
            LauncherHIGTestHarness.shouldRenderSnapshots,
            "Set FYLURO_RENDER_HIG_SCREENSHOTS=1 to render Dark Mode HIG snapshots."
        )

        let vm = LauncherHIGTestHarness.makeIsolatedViewModel()
        let filmOverride = FilmModeOverride(
            year: 1998,
            month: 6,
            camera: "Pentax K1000",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: "Jane Doe",
            copyright: nil
        )
        let filmHost = hostPane(
            width: LauncherWindowMetrics.filmModeSheetWidth,
            fixedHeight: LauncherWindowMetrics.filmModeSheetHeight,
            title: "Film Mode"
        ) {
            LauncherFilmModeSheet(viewModel: vm, editing: filmOverride)
        }
        try LauncherHIGTestHarness.writeDarkModeSnapshot(named: "sheet-01-film-mode", hosted: filmHost)

        let cleanLibraryStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let cleanTemplatesStore = LauncherPathTemplatesStore(
            remembering: StubLauncherPathTemplatesRemembering()
        )
        let libraryHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Paths") {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: cleanLibraryStore,
                pathTemplatesStore: cleanTemplatesStore
            )
        }
        try LauncherHIGTestHarness.writeDarkModeSnapshot(named: "settings-01-paths", hosted: libraryHost)

        let warningLibraryStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        warningLibraryStore.draftConfiguration = LauncherPathSchemeConfiguration(
            chronologicalLayout: .yearOnly,
            includeCameraFolder: false,
            splitPhotoCompression: false
        )
        let warningLibraryHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Paths") {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: warningLibraryStore,
                pathTemplatesStore: cleanTemplatesStore
            )
        }
        try LauncherHIGTestHarness.writeDarkModeSnapshot(named: "settings-02-paths-warning", hosted: warningLibraryHost)

        let disabledLabelsHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: makeDisabledCameraCatalogStore())
        }
        try LauncherHIGTestHarness.writeDarkModeSnapshot(named: "settings-03-camera-labels-disabled", hosted: disabledLabelsHost)

        let enabledLabelsHost = hostPane(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: makeEnabledCameraCatalogStoreWithDetectedAndSaved())
        }
        try LauncherHIGTestHarness.writeDarkModeSnapshot(named: "settings-04-camera-labels-enabled", hosted: enabledLabelsHost)
    }

    // MARK: - Store Builders

    private func makeDisabledCameraCatalogStore() -> LauncherCameraCatalogStore {
        LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.missing),
            preference: StubCameraLabelsPreference(isEnabled: false)
        )
    }

    private func makeEnabledCameraCatalogStoreWithDetectedAndSaved() -> LauncherCameraCatalogStore {
        let store = LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.loaded([
                "AC006": "OsmoAction6",
                "ILCE-7M4": "Sony A7 IV",
            ])),
            preference: StubCameraLabelsPreference(isEnabled: true)
        )
        store.updateDetectedCameras(from: [
            LauncherSourceCameraSummary(label: "ilce-7m4", fileCount: 14, rawModelCode: "ILCE-7M4"),
            LauncherSourceCameraSummary(label: "dc-g9", fileCount: 6, rawModelCode: "DC-G9"),
            LauncherSourceCameraSummary(label: "x100vi", fileCount: 9, rawModelCode: "X100VI"),
        ])
        return store
    }
}
