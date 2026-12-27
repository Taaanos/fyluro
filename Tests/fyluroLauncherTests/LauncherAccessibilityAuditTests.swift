import AppKit
import Foundation
import FyluroCore
import FyluroEngine
import SwiftUI
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherAccessibilityAuditTests: XCTestCase {
    private static let auditedRoles: Set<NSAccessibility.Role> = [
        .button,
        .checkBox,
        .popUpButton,
        .textField,
        .radioButton,
        .menuButton,
    ]

    // AppKit scrollbar chrome sub-buttons inside grouped Form/ScrollView containers
    // never carry AXTitle or AXDescription; exclude them so the audit targets app-owned controls.
    private static let systemScrollChromeSubroles: Set<String> = [
        NSAccessibility.Subrole.incrementArrow.rawValue,
        NSAccessibility.Subrole.decrementArrow.rawValue,
        NSAccessibility.Subrole.incrementPage.rawValue,
        NSAccessibility.Subrole.decrementPage.rawValue,
    ]

    private struct MissingLabelControl: CustomStringConvertible {
        let role: String
        let subrole: String
        let identifier: String
        let title: String
        let label: String
        let valuePreview: String

        var description: String {
            "role=\(role) subrole=\(subrole) id=\(identifier) title=\(title) desc=\(label) value=\(valuePreview)"
        }
    }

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
        let suiteName = "fyluro-a11y-audit-tests-\(UUID().uuidString)"
        isolatedSuiteNames.append(suiteName)
        let defaults = UserDefaults(suiteName: suiteName)!
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            finderOpening: StubLauncherFinderOpening(),
            userDefaults: defaults,
            devHooksState: .disabled,
            workspaceNotificationCenter: NotificationCenter()
        )
        viewModel.hasPreparedLaunchDefaults = true
        return (viewModel, defaults)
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

    private func stringAttribute(_ object: AnyObject, selector: Selector) -> String {
        guard object.responds(to: selector),
              let raw = object.perform(selector)?.takeUnretainedValue() as? String else {
            return ""
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func valuePreview(_ object: AnyObject) -> String {
        let selector = #selector(NSAccessibilityProtocol.accessibilityValue)
        guard object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() else {
            return ""
        }
        return String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func auditInteractiveControls(
        in rootView: NSView,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let roleSelector = #selector(NSAccessibilityProtocol.accessibilityRole)
        let subroleSelector = #selector(NSAccessibilityProtocol.accessibilitySubrole)
        let titleSelector = #selector(NSAccessibilityProtocol.accessibilityTitle)
        let labelSelector = #selector(NSAccessibilityProtocol.accessibilityLabel)
        let identifierSelector = #selector(NSAccessibilityProtocol.accessibilityIdentifier)
        let childrenSelector = #selector(NSAccessibilityProtocol.accessibilityChildren)

        var visited = Set<ObjectIdentifier>()
        var auditedCount = 0
        var missing: [MissingLabelControl] = []

        func visit(_ object: AnyObject) {
            let key = ObjectIdentifier(object)
            guard visited.insert(key).inserted else {
                return
            }

            let rawRole = stringAttribute(object, selector: roleSelector)
            let role = NSAccessibility.Role(rawValue: rawRole)
            let subrole = stringAttribute(object, selector: subroleSelector)
            if Self.auditedRoles.contains(role),
               !(role == .button && Self.systemScrollChromeSubroles.contains(subrole)) {
                auditedCount += 1
                let title = stringAttribute(object, selector: titleSelector)
                let label = stringAttribute(object, selector: labelSelector)
                if title.isEmpty && label.isEmpty {
                    missing.append(
                        MissingLabelControl(
                            role: rawRole,
                            subrole: subrole,
                            identifier: stringAttribute(object, selector: identifierSelector),
                            title: title,
                            label: label,
                            valuePreview: valuePreview(object)
                        )
                    )
                }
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

        if ProcessInfo.processInfo.environment["FYLURO_VERBOSE_TESTS"] == "1" {
            print("[AX-AUDIT] \(context): audited=\(auditedCount) missing=\(missing.count)")
            for item in missing {
                print("  - \(item)")
            }
        }

        XCTAssertGreaterThan(auditedCount, 0, "Expected interactive controls on \(context)", file: file, line: line)
        XCTAssertTrue(
            missing.isEmpty,
            "Found \(missing.count) interactive control(s) with empty AXTitle and AXDescription on \(context):\n"
                + missing.map { "  - \($0)" }.joined(separator: "\n"),
            file: file,
            line: line
        )
    }

    func testSetupScreenInteractiveControlsHaveLabels() {
        let (emptyVM, _) = makeIsolatedViewModel()
        emptyVM.sourcePath = ""
        emptyVM.destinationPath = ""
        LauncherHIGTestHarness.cancelBackgroundTasks(on: emptyVM)
        emptyVM.runState = .idle
        let emptyHost = host { makeMainContentView(emptyVM) }
        auditInteractiveControls(in: emptyHost.hostingView, context: "setup (empty source)")

        let (readyVM, _) = makeIsolatedViewModel()
        readyVM.sourcePath = fixtures.sourceURL.path
        readyVM.destinationPath = fixtures.destinationURL.path
        LauncherHIGTestHarness.cancelBackgroundTasks(on: readyVM)
        readyVM.runState = .idle
        readyVM.sourceScanState = .ready(LauncherHIGTestHarness.makeSampleSummary(cameraCount: 2))
        readyVM.destinationSpaceState = .insufficient(
            DestinationSpaceChecker.InsufficientSpace(availableBytes: 1_900_000, requiredBytes: 5_500_000),
            overrideAccepted: false
        )

        let readyHost = host { makeMainContentView(readyVM) }
        auditInteractiveControls(in: readyHost.hostingView, context: "setup (ready, Film Mode off)")

        readyVM.pathSchemeSettingsStore.applyTemplate(
            try! FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        )
        readyVM.filmModeState = .enabled(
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
        readyVM.plannedFolderTreeState = .ready(LauncherPlannedFolderTree(
            totalFileCount: 1,
            totalBytes: 1_024,
            stageAndCommitCount: 1,
            renamedCount: 0,
            existingMatchCount: 0,
            rows: [
                LauncherPlannedFolderTreeRow(
                    id: "dir:2026",
                    name: "2026",
                    depth: 0,
                    kind: .folder(fileCount: 1, totalBytes: 1_024, renamedCount: 0, existingMatchCount: 0)
                ),
            ]
        ))
        readyVM.plannedFolderTreeDisclosure = .expanded
        readyHost.relayout()
        auditInteractiveControls(in: readyHost.hostingView, context: "setup (ready, Film Mode on, planned tree expanded)")
    }

    func testFilmModeSheetInteractiveControlsHaveLabels() {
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
        auditInteractiveControls(in: hosted.hostingView, context: "Film Mode sheet")
    }

    func testImportingScreenInteractiveControlsHaveLabels() {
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
        auditInteractiveControls(in: hosted.hostingView, context: "importing")
    }

    func testCompleteScreenInteractiveControlsHaveLabels() {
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
        auditInteractiveControls(in: hosted.hostingView, context: "complete")
    }

    func testFailureScreenInteractiveControlsHaveLabels() {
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
        auditInteractiveControls(in: hosted.hostingView, context: "failure")
    }

    func testSettingsInteractiveControlsHaveLabels() {
        let customTemplate = try! FolderTemplate(canonicalString: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}")
        let pathSchemeStore = LauncherPathSchemeSettingsStore(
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
        pathSchemeStore.appendToken(.rawSplit)
        pathsHost.relayout()
        auditInteractiveControls(in: pathsHost.hostingView, context: "Settings Paths")

        let cameraCatalogStore = LauncherCameraCatalogStore(
            remembering: StubCameraCatalogRemembering(.loaded(["ILCE-7M4": "Sony A7 IV"])),
            preference: StubCameraLabelsPreference(isEnabled: true)
        )
        cameraCatalogStore.updateDetectedCameras(from: [
            LauncherSourceCameraSummary(label: "ilce-7m4", fileCount: 12, rawModelCode: "ILCE-7M4"),
            LauncherSourceCameraSummary(label: "ac006", fileCount: 5, rawModelCode: "AC006"),
        ])
        let cameraHost = host(width: LauncherSettingsWindowMetrics.width, title: "Camera Labels") {
            LauncherCameraLabelsSettingsView(store: cameraCatalogStore)
        }
        auditInteractiveControls(in: cameraHost.hostingView, context: "Settings Camera Labels")
    }
}
