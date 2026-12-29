import AppKit
import Foundation
import FyluroCore
import FyluroEngine
import SwiftUI
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherAccessibilityIdentifierTests: XCTestCase {
    private var fixtures: HIGTempFixtures!
    private var hostedViews: [HostedHIGView] = []
    private var isolatedSuiteNames: [String] = []
    private var priorEnhancedUserInterface: Bool?

    override func setUpWithError() throws {
        try super.setUpWithError()
        // SwiftUI skips materializing AccessibilityNode children in headless test processes unless
        // AXEnhancedUserInterface is enabled on NSApplication.
        priorEnhancedUserInterface = NSApplication.shared.value(forKey: "accessibilityEnhancedUserInterface") as? Bool
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        fixtures = try HIGTempFixtures()
    }

    override func tearDownWithError() throws {
        for hosted in hostedViews {
            hosted.close()
        }
        hostedViews.removeAll()

        for suiteName in isolatedSuiteNames {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        isolatedSuiteNames.removeAll()

        NSApplication.shared.setValue(priorEnhancedUserInterface ?? false, forKey: "accessibilityEnhancedUserInterface")
        priorEnhancedUserInterface = nil

        fixtures?.cleanup()
        fixtures = nil
        try super.tearDownWithError()
    }

    private func makeIsolatedViewModel() -> (viewModel: LauncherViewModel, defaults: UserDefaults) {
        let isolated = makeIsolatedLauncherViewModel(suitePrefix: "fyluro-a11y-id-tests")
        isolatedSuiteNames.append(isolated.suiteName)
        return (isolated.viewModel, isolated.defaults)
    }

    private func host<Content: View>(
        width: CGFloat = LauncherWindowMetrics.idealWidth,
        fixedHeight: CGFloat? = nil,
        title: String = AppBrand.name,
        @ViewBuilder content: () -> Content
    ) -> HostedHIGView {
        let hosted = HostedHIGView(width: width, fixedHeight: fixedHeight, title: title, content: content)
        hostedViews.append(hosted)
        return hosted
    }

    private func makeMainContentView(_ viewModel: LauncherViewModel) -> LauncherContentView {
        let store = LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.missing),
            preference: StubCameraLabelsPreference(isEnabled: false)
        )
        return LauncherContentView(viewModel: viewModel, cameraCatalogStore: store)
    }

    private func collectAccessibilityIdentifiers(in rootView: NSView) -> Set<String> {
        var identifiers = Set<String>()
        var visited = Set<ObjectIdentifier>()
        let identifierSelector = #selector(NSAccessibilityProtocol.accessibilityIdentifier)
        let childrenSelector = #selector(NSAccessibilityProtocol.accessibilityChildren)

        func visit(_ object: AnyObject) {
            let key = ObjectIdentifier(object)
            guard visited.insert(key).inserted else {
                return
            }

            if object.responds(to: identifierSelector),
               let identifier = object.perform(identifierSelector)?.takeUnretainedValue() as? String,
               !identifier.isEmpty {
                identifiers.insert(identifier)
            }

            if object.responds(to: childrenSelector),
               let children = object.perform(childrenSelector)?.takeUnretainedValue() as? [Any] {
                for child in children {
                    visit(child as AnyObject)
                }
            }

            if let view = object as? NSView {
                for subview in view.subviews {
                    visit(subview)
                }
            }
        }

        visit(rootView)
        return identifiers
    }

    private func assertContains(
        _ expected: [String],
        in actual: Set<String>,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let missing = expected.filter { !actual.contains($0) }
        XCTAssertTrue(
            missing.isEmpty,
            "Missing accessibility identifiers for \(context): \(missing). Found: \(actual.sorted())",
            file: file,
            line: line
        )
    }

    func testSetupScreenIdentifiersWithFilmModeOffAndOn() {
        let (viewModel, _) = makeIsolatedViewModel()
        viewModel.sourcePath = fixtures.sourceURL.path
        viewModel.destinationPath = fixtures.destinationURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.runState = .idle
        viewModel.sourceScanState = .ready(LauncherHIGTestHarness.makeSampleSummary(cameraCount: 2))
        viewModel.destinationSpaceState = .insufficient(
            DestinationSpaceChecker.InsufficientSpace(availableBytes: 1_900_000, requiredBytes: 5_500_000),
            overrideAccepted: false
        )

        let hosted = host { makeMainContentView(viewModel) }
        let filmModeOffIDs = collectAccessibilityIdentifiers(in: hosted.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.setupChooseSource,
                LauncherAccessibilityID.setupChooseDestination,
                LauncherAccessibilityID.setupPlannedFolderTreeToggle,
                LauncherAccessibilityID.setupImportAnyway,
                LauncherAccessibilityID.setupFilmModeOpen,
                LauncherAccessibilityID.setupImport,
            ],
            in: filmModeOffIDs,
            context: "setup (Film Mode off)"
        )

        viewModel.pathSchemeSettingsStore.applyTemplate(
            try! FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        )
        viewModel.filmModeState = .enabled(
            FilmModeOverride(
                year: 2026,
                month: 10,
                camera: "Pentax K1000",
                filmStock: "Kodak Portra 400",
                iso: 400,
                creator: nil,
                copyright: nil
            )
        )
        hosted.relayout()

        let filmModeOnIDs = collectAccessibilityIdentifiers(in: hosted.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.setupFilmModeEdit,
                LauncherAccessibilityID.setupFilmModeTurnOff,
                LauncherAccessibilityID.setupFilmModeDayNotice,
            ],
            in: filmModeOnIDs,
            context: "setup (Film Mode on)"
        )
    }

    func testImportingScreenIdentifiers() {
        let (viewModel, _) = makeIsolatedViewModel()
        viewModel.sourcePath = fixtures.sourceURL.path
        viewModel.destinationPath = fixtures.destinationURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.runState = .running(stopRequested: false)
        viewModel.latestCorePhase = .copy
        viewModel.currentPhase = .copy
        viewModel.scannedCandidateCount = 48
        viewModel.copiedCount = 18
        viewModel.bytesToCopy = 1_200_000_000
        viewModel.runStartedAt = Date().addingTimeInterval(-8)
        LauncherHIGTestHarness.seedThroughputTelemetry(on: viewModel, finalized: false)

        let hosted = host { makeMainContentView(viewModel) }
        let identifiers = collectAccessibilityIdentifiers(in: hosted.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.importingProgress,
                LauncherAccessibilityID.importingStop,
                LauncherAccessibilityID.activityToggle,
            ],
            in: identifiers,
            context: "importing"
        )
    }

    func testCompleteScreenIdentifiers() {
        let (viewModel, _) = makeIsolatedViewModel()
        viewModel.sourcePath = fixtures.sourceURL.path
        viewModel.destinationPath = fixtures.destinationURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.runState = .succeeded(idempotentRerun: false)
        viewModel.createdDirectories = [fixtures.finalMediaURL.path]
        viewModel.receiptPath = fixtures.receiptURL.path
        viewModel.finalizedCommittedCount = 24
        viewModel.finalizedPhotoCount = 24
        viewModel.scannedTotalBytes = 1_420_000_000
        viewModel.finalizedTotalDurationMs = 12_200
        LauncherHIGTestHarness.seedThroughputTelemetry(on: viewModel, finalized: true)

        let hosted = host { makeMainContentView(viewModel) }
        let identifiers = collectAccessibilityIdentifiers(in: hosted.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.routeOpenSource,
                LauncherAccessibilityID.completeShowReceipt,
                LauncherAccessibilityID.completeShowInFinder,
                LauncherAccessibilityID.completeImportAnotherCard,
                LauncherAccessibilityID.activityToggle,
            ],
            in: identifiers,
            context: "complete"
        )

        viewModel.ejectState = .ready(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD")
        hosted.relayout()
        assertContains(
            [LauncherAccessibilityID.completeEjectCard],
            in: collectAccessibilityIdentifiers(in: hosted.hostingView),
            context: "complete (eject ready)"
        )

        viewModel.ejectState = .failed(
            volumePath: "/Volumes/SD_CARD",
            volumeName: "SD_CARD",
            reason: "Busy"
        )
        hosted.relayout()
        assertContains(
            [
                LauncherAccessibilityID.completeEjectFailureNotice,
                LauncherAccessibilityID.completeRetryEject,
            ],
            in: collectAccessibilityIdentifiers(in: hosted.hostingView),
            context: "complete (eject failed)"
        )

        viewModel.ejectState = .ejected(volumeName: "SD_CARD")
        hosted.relayout()
        assertContains(
            [LauncherAccessibilityID.completeEjectedNotice],
            in: collectAccessibilityIdentifiers(in: hosted.hostingView),
            context: "complete (ejected)"
        )
    }

    func testFailureScreenIdentifiers() {
        let (viewModel, _) = makeIsolatedViewModel()
        viewModel.sourcePath = fixtures.sourceURL.path
        viewModel.destinationPath = fixtures.destinationURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.runState = .failed(stoppedByUser: false)
        viewModel.failureReason = "Disk full"
        viewModel.receiptPath = fixtures.receiptURL.path
        viewModel.stagingPath = fixtures.stagingURL.path
        LauncherHIGTestHarness.seedThroughputTelemetry(on: viewModel, finalized: true)

        let hosted = host { makeMainContentView(viewModel) }
        let identifiers = collectAccessibilityIdentifiers(in: hosted.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.routeOpenSource,
                LauncherAccessibilityID.failureShowStaging,
                LauncherAccessibilityID.failureShowReceipt,
                LauncherAccessibilityID.failureShowDestination,
                LauncherAccessibilityID.failureImportAnotherCard,
                LauncherAccessibilityID.failureBackToSetup,
                LauncherAccessibilityID.activityToggle,
            ],
            in: identifiers,
            context: "failure"
        )
    }

    func testFilmModeSheetIdentifiers() {
        let (viewModel, _) = makeIsolatedViewModel()
        viewModel.filmModeRemembering.recordApplied(
            camera: "Nikon FM2",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: "Jane Doe",
            copyright: nil,
            lens: "50mm f/1.4",
            scannerSetup: "Epson V600"
        )
        let editingBlankCamera = FilmModeOverride(
            year: 1998,
            month: 6,
            camera: "",
            filmStock: "Kodak Gold 200",
            iso: 200,
            creator: "Jane Doe",
            copyright: nil
        )

        let hosted = host(
            width: LauncherWindowMetrics.filmModeSheetWidth,
            fixedHeight: LauncherWindowMetrics.filmModeSheetHeight,
            title: "Film Mode"
        ) {
            LauncherFilmModeSheet(viewModel: viewModel, editing: editingBlankCamera)
        }
        let identifiers = collectAccessibilityIdentifiers(in: hosted.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.filmModeMonth,
                LauncherAccessibilityID.filmModeYear,
                LauncherAccessibilityID.filmModeCamera,
                LauncherAccessibilityID.filmModeRecentCameras,
                LauncherAccessibilityID.filmModeLens,
                LauncherAccessibilityID.filmModeFilmStock,
                LauncherAccessibilityID.filmModeISO,
                LauncherAccessibilityID.filmModeShotAtISO,
                LauncherAccessibilityID.filmModeDevelopmentNotes,
                LauncherAccessibilityID.filmModeScannerSetup,
                LauncherAccessibilityID.filmModeCreator,
                LauncherAccessibilityID.filmModeCopyright,
                LauncherAccessibilityID.filmModeCancel,
                LauncherAccessibilityID.filmModeApply,
            ],
            in: identifiers,
            context: "Film Mode sheet"
        )
    }

    func testSettingsViewsIdentifiers() {
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let customTemplate = try! FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let editingSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(
                initialConfiguration: LauncherPathSchemeConfiguration(template: customTemplate)
            )
        )
        let pathTemplatesStore = LauncherPathTemplatesStore(
            remembering: StubLauncherPathTemplatesRemembering(
                initialResult: .loaded([
                    SavedPathTemplate(
                        name: "Day + Camera",
                        template: customTemplate.canonicalString,
                        pinned: true
                    ),
                ])
            )
        )
        let pathsHost = host(width: LauncherSettingsWindowMetrics.width, title: "Paths") {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: pathSchemeStore,
                pathTemplatesStore: pathTemplatesStore
            )
        }
        let pathsIDs = collectAccessibilityIdentifiers(in: pathsHost.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.settingsPathsPresetPicker,
                LauncherAccessibilityID.settingsPathsDuplicate,
                LauncherAccessibilityID.settingsPathsImport,
                LauncherAccessibilityID.settingsPathsExport,
                LauncherAccessibilityID.settingsPathsCustomName,
                LauncherAccessibilityID.settingsPathsSaveCustom,
                LauncherAccessibilityID.settingsPathsSeparatorPicker,
                LauncherAccessibilityID.settingsPathsQuickYearMonth,
                LauncherAccessibilityID.settingsPathsQuickYearMonthDay,
                LauncherAccessibilityID.settingsPathsAddSegment,
                LauncherAccessibilityID.settingsPathsReset,
                LauncherAccessibilityID.settingsPathsApply,
            ] + FolderTemplateToken.allCases.map(LauncherAccessibilityID.settingsPathsToken),
            in: pathsIDs,
            context: "Settings Paths"
        )

        let editingPathsHost = host(width: LauncherSettingsWindowMetrics.width, title: "Paths") {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: editingSchemeStore,
                pathTemplatesStore: pathTemplatesStore
            )
        }
        editingSchemeStore.appendToken(.rawSplit)
        editingPathsHost.relayout()
        let editingPathsIDs = collectAccessibilityIdentifiers(in: editingPathsHost.hostingView)
        assertContains(
            [LauncherAccessibilityID.settingsPathsUpdateCustom],
            in: editingPathsIDs,
            context: "Settings Paths (editing custom template)"
        )

        let cameraCatalogStore = LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.missing),
            preference: StubCameraLabelsPreference(isEnabled: true)
        )
        let cameraHost = host(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: cameraCatalogStore)
        }
        let cameraIDs = collectAccessibilityIdentifiers(in: cameraHost.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.settingsCameraLabelsEnabled,
                LauncherAccessibilityID.settingsCameraLabelsNewCode,
                LauncherAccessibilityID.settingsCameraLabelsNewName,
                LauncherAccessibilityID.settingsCameraLabelsAdd,
            ],
            in: cameraIDs,
            context: "Settings Camera Labels"
        )

        let generalSuite = "fyluro-a11y-general-\(UUID().uuidString)"
        let generalDefaults = UserDefaults(suiteName: generalSuite)!
        isolatedSuiteNames.append(generalSuite)
        let generalStore = LauncherAutoEjectStore(preference: LauncherAutoEjectPreference(userDefaults: generalDefaults))
        let generalHost = host(width: LauncherSettingsWindowMetrics.width, title: "General") {
            LauncherGeneralSettingsView(store: generalStore)
        }
        assertContains(
            [LauncherAccessibilityID.settingsGeneralAutoEject],
            in: collectAccessibilityIdentifiers(in: generalHost.hostingView),
            context: "Settings General"
        )
    }

    func testPathSchemeMismatchAndUnreadableReceiptIdentifiers() {
        let (viewModel, _) = makeIsolatedViewModel()
        viewModel.sourcePath = fixtures.sourceURL.path
        viewModel.destinationPath = fixtures.destinationURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: viewModel)
        viewModel.destinationPathSchemeState = .mismatch(
            archiveScheme: ImportPathScheme.default.receiptPathSchemeString,
            parsedArchiveScheme: .default,
            chosenScheme: ImportPathScheme(
                chronologicalLayout: .yearMonthNested,
                includeCameraFolder: false,
                splitPhotoCompression: false
            ).receiptPathSchemeString,
            historyContainsMultipleSchemes: false,
            resolution: .pending
        )

        let pendingHost = host { makeMainContentView(viewModel) }
        let pendingIDs = collectAccessibilityIdentifiers(in: pendingHost.hostingView)
        assertContains(
            [
                LauncherAccessibilityID.setupUseArchivePathScheme,
                LauncherAccessibilityID.setupKeepSettingsPathScheme,
            ],
            in: pendingIDs,
            context: "Setup Path Scheme Mismatch Pending"
        )

        viewModel.acceptArchivePathSchemeForCurrentRun()
        let chosenHost = host { makeMainContentView(viewModel) }
        let chosenIDs = collectAccessibilityIdentifiers(in: chosenHost.hostingView)
        assertContains(
            [LauncherAccessibilityID.setupResetPathSchemeChoice],
            in: chosenIDs,
            context: "Setup Path Scheme Choice Reset"
        )

        viewModel.destinationPathSchemeState = .unreadableReceipts(
            unreadableFiles: ["corrupt.ndjson"],
            overrideAccepted: false
        )
        let unreadableHost = host { makeMainContentView(viewModel) }
        let unreadableIDs = collectAccessibilityIdentifiers(in: unreadableHost.hostingView)
        assertContains(
            [LauncherAccessibilityID.setupContinueUnreadableReceipts],
            in: unreadableIDs,
            context: "Setup Unreadable Receipts"
        )
    }
}
