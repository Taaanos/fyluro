import AppKit
import Foundation
import FyluroCore
import FyluroEngine
import XCTest
@testable import fyluroLauncher
#if canImport(DiskArbitration)
import DiskArbitration
#endif

@MainActor
final class LauncherEjectTests: XCTestCase {
    private final class StubAutoEjectPreference: LauncherAutoEjectPreferring, @unchecked Sendable {
        private let lock = NSLock()
        private var storedMode: LauncherAutoEjectMode

        init(mode: LauncherAutoEjectMode = .disabled) {
            self.storedMode = mode
        }

        var mode: LauncherAutoEjectMode {
            get {
                lock.lock()
                defer { lock.unlock() }
                return storedMode
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                storedMode = newValue
            }
        }
    }

    private final class StubVolumeEjector: VolumeEjecting, @unchecked Sendable {
        private let lock = NSLock()
        var sourceVolume: SourceVolumeDescriptor?
        var destinationVolume: SourceVolumeDescriptor?
        var sourcePrefix: String
        var destinationPrefix: String
        private var outcomes: [VolumeEjectOutcome]
        private(set) var ejectedPaths: [String] = []

        init(
            sourcePrefix: String,
            destinationPrefix: String,
            sourceVolume: SourceVolumeDescriptor?,
            destinationVolume: SourceVolumeDescriptor?,
            outcomes: [VolumeEjectOutcome] = [.ejected]
        ) {
            self.sourcePrefix = sourcePrefix
            self.destinationPrefix = destinationPrefix
            self.sourceVolume = sourceVolume
            self.destinationVolume = destinationVolume
            self.outcomes = outcomes
        }

        func inspectVolume(for url: URL) -> SourceVolumeDescriptor? {
            let path = url.standardizedFileURL.path
            if path.hasPrefix(sourcePrefix) {
                return sourceVolume
            }
            if path.hasPrefix(destinationPrefix) {
                return destinationVolume
            }
            return nil
        }

        func ejectVolume(at volumeURL: URL) -> VolumeEjectOutcome {
            lock.lock()
            defer { lock.unlock() }
            ejectedPaths.append(volumeURL.path)
            if outcomes.isEmpty {
                return .ejected
            }
            return outcomes.removeFirst()
        }
    }

    private final class SpyBookmarkStore: LauncherSecurityScopedBookmarking {
        private(set) var stoppedSlots: [LauncherSecurityScopedSlot] = []

        func activateAccess(for url: URL, slot: LauncherSecurityScopedSlot) {}
        func stopAccess(for slot: LauncherSecurityScopedSlot) {
            stoppedSlots.append(slot)
        }
        func stopAllAccess() {}
        func saveDestinationBookmark(for url: URL) {}
        func clearDestinationBookmark() {}
        func restoreDestinationBookmark() -> URL? { nil }
    }

    private let externalCard = SourceVolumeDescriptor(
        volumePath: "/Volumes/SD_CARD",
        volumeName: "SD_CARD",
        isEjectable: true,
        isRemovable: true,
        isInternal: false,
        isRootFileSystem: false,
        isLocal: true,
        wholeDiskIdentifier: "disk4"
    )

    private let externalArchive = SourceVolumeDescriptor(
        volumePath: "/Volumes/ARCHIVE",
        volumeName: "ARCHIVE",
        isEjectable: false,
        isRemovable: false,
        isInternal: false,
        isRootFileSystem: false,
        isLocal: true,
        wholeDiskIdentifier: "disk6"
    )

    private let internalVolume = SourceVolumeDescriptor(
        volumePath: "/",
        volumeName: "Macintosh HD",
        isEjectable: false,
        isRemovable: false,
        isInternal: true,
        isRootFileSystem: true,
        isLocal: true,
        wholeDiskIdentifier: "disk3"
    )

    private func makeViewModel(
        autoEject: LauncherAutoEjectMode = .disabled,
        ejector: StubVolumeEjector,
        bookmarkStore: SpyBookmarkStore = SpyBookmarkStore(),
        notificationCenter: NotificationCenter = NotificationCenter()
    ) -> (LauncherViewModel, String) {
        let suiteName = "fyluro-eject-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vm = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
            ),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            autoEjectPreference: StubAutoEjectPreference(mode: autoEject),
            volumeEjector: ejector,
            finderOpening: StubLauncherFinderOpening(),
            bookmarkStore: bookmarkStore,
            userDefaults: defaults,
            devHooksState: .disabled,
            workspaceNotificationCenter: notificationCenter
        )
        vm.hasPreparedLaunchDefaults = true
        return (vm, suiteName)
    }

    func testStateReducerTransitions() {
        var state: LauncherEjectState = .unavailable
        state = LauncherEjectStateReducer.reduce(state, event: .markEligible(volumePath: "/Volumes/SD", volumeName: "SD"))
        XCTAssertEqual(state, .ready(volumePath: "/Volumes/SD", volumeName: "SD"))

        state = LauncherEjectStateReducer.reduce(state, event: .startEject)
        XCTAssertEqual(state, .ejecting(volumePath: "/Volumes/SD", volumeName: "SD"))

        state = LauncherEjectStateReducer.reduce(state, event: .ejectFailed(reason: "Volume is busy"))
        XCTAssertEqual(state, .failed(volumePath: "/Volumes/SD", volumeName: "SD", reason: "Volume is busy"))

        state = LauncherEjectStateReducer.reduce(state, event: .startEject)
        XCTAssertEqual(state, .ejecting(volumePath: "/Volumes/SD", volumeName: "SD"))

        state = LauncherEjectStateReducer.reduce(state, event: .ejectSucceeded)
        XCTAssertEqual(state, .ejected(volumeName: "SD"))

        // Unrelated external unmount does not disturb other states.
        let ready = LauncherEjectState.ready(volumePath: "/Volumes/SD", volumeName: "SD")
        XCTAssertEqual(
            LauncherEjectStateReducer.reduce(ready, event: .externalUnmount(unmountedVolumePath: "/Volumes/OTHER")),
            ready
        )
        XCTAssertEqual(
            LauncherEjectStateReducer.reduce(ready, event: .externalUnmount(unmountedVolumePath: "/Volumes/sd")),
            .ejected(volumeName: "SD")
        )
        XCTAssertEqual(LauncherEjectStateReducer.reduce(state, event: .reset), .unavailable)
    }

    func testPreferenceDefaultsOffAndPersistsToggle() {
        let suiteName = "fyluro-auto-eject-pref-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pref = LauncherAutoEjectPreference(userDefaults: defaults)
        XCTAssertEqual(pref.mode, .disabled)

        let store = LauncherAutoEjectStore(preference: pref)
        XCTAssertFalse(store.autoEjectEnabled)

        store.setAutoEjectAfterVerifiedImport(true)
        XCTAssertTrue(store.autoEjectEnabled)
        XCTAssertEqual(LauncherAutoEjectPreference(userDefaults: defaults).mode, .afterVerifiedImport)

        store.setAutoEjectAfterVerifiedImport(false)
        XCTAssertFalse(store.autoEjectEnabled)
        XCTAssertEqual(LauncherAutoEjectPreference(userDefaults: defaults).mode, .disabled)
    }

    func testManualEjectSuccessStopsSourceAccessAndDisablesOpenSource() async throws {
        let spyBookmarks = SpyBookmarkStore()
        let ejector = StubVolumeEjector(
            sourcePrefix: "/Volumes/SD_CARD",
            destinationPrefix: "/Volumes/ARCHIVE",
            sourceVolume: externalCard,
            destinationVolume: externalArchive,
            outcomes: [.ejected]
        )
        let (vm, suiteName) = makeViewModel(autoEject: .disabled, ejector: ejector, bookmarkStore: spyBookmarks)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        vm.sourcePath = "/Volumes/SD_CARD/DCIM"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .succeeded(idempotentRerun: false)
        vm.finalizedStatus = "completed"
        vm.finalizedDryRun = false
        vm.finalizedCandidateCount = 4
        vm.finalizedCommittedCount = 4
        vm.finalizedErrorCount = 0

        vm.evaluateSourceEjectEligibilityAfterSuccess()
        XCTAssertEqual(vm.ejectState, .ready(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))
        XCTAssertTrue(ejector.ejectedPaths.isEmpty)

        vm.ejectSourceVolume()
        try await waitUntilMain { vm.ejectState == .ejected(volumeName: "SD_CARD") }

        XCTAssertEqual(ejector.ejectedPaths, ["/Volumes/SD_CARD"])
        XCTAssertEqual(spyBookmarks.stoppedSlots, [.source])
        XCTAssertFalse(vm.canOpenSource)
    }

    func testAutoEjectRunsAutomaticallyWhenEnabled() async throws {
        let ejector = StubVolumeEjector(
            sourcePrefix: "/Volumes/SD_CARD",
            destinationPrefix: "/Volumes/ARCHIVE",
            sourceVolume: externalCard,
            destinationVolume: externalArchive,
            outcomes: [.ejected]
        )
        let (vm, suiteName) = makeViewModel(autoEject: .afterVerifiedImport, ejector: ejector)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        vm.sourcePath = "/Volumes/SD_CARD"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .succeeded(idempotentRerun: false)
        vm.finalizedStatus = "completed"
        vm.finalizedDryRun = false
        vm.finalizedCandidateCount = 3
        vm.finalizedDuplicateNotCopiedCount = 3
        vm.finalizedErrorCount = 0

        vm.evaluateSourceEjectEligibilityAfterSuccess()
        try await waitUntilMain { vm.ejectState == .ejected(volumeName: "SD_CARD") }
        XCTAssertEqual(ejector.ejectedPaths, ["/Volumes/SD_CARD"])
    }

    func testEjectFailureKeepsMountedAndRetrySucceeds() async throws {
        let spyBookmarks = SpyBookmarkStore()
        let ejector = StubVolumeEjector(
            sourcePrefix: "/Volumes/SD_CARD",
            destinationPrefix: "/Volumes/ARCHIVE",
            sourceVolume: externalCard,
            destinationVolume: externalArchive,
            outcomes: [.failed(reason: "The volume is in use by another app or Finder."), .ejected]
        )
        let (vm, suiteName) = makeViewModel(autoEject: .disabled, ejector: ejector, bookmarkStore: spyBookmarks)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        vm.sourcePath = "/Volumes/SD_CARD"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .succeeded(idempotentRerun: false)
        vm.finalizedStatus = "completed"
        vm.finalizedCandidateCount = 2
        vm.finalizedCommittedCount = 2

        vm.evaluateSourceEjectEligibilityAfterSuccess()
        vm.ejectSourceVolume()
        try await waitUntilMain {
            if case .failed = vm.ejectState { return true }
            return false
        }

        XCTAssertEqual(
            vm.ejectState,
            .failed(
                volumePath: "/Volumes/SD_CARD",
                volumeName: "SD_CARD",
                reason: "The volume is in use by another app or Finder."
            )
        )
        XCTAssertTrue(spyBookmarks.stoppedSlots.isEmpty)

        vm.ejectSourceVolume()
        try await waitUntilMain { vm.ejectState == .ejected(volumeName: "SD_CARD") }
        XCTAssertEqual(ejector.ejectedPaths, ["/Volumes/SD_CARD", "/Volumes/SD_CARD"])
        XCTAssertEqual(spyBookmarks.stoppedSlots, [.source])
    }

    func testEjectUnavailableForInternalFolderErrorsAndZeroCandidates() {
        let ejector = StubVolumeEjector(
            sourcePrefix: "/Users",
            destinationPrefix: "/Volumes/ARCHIVE",
            sourceVolume: internalVolume,
            destinationVolume: externalArchive
        )
        let (vm, suiteName) = makeViewModel(autoEject: .afterVerifiedImport, ejector: ejector)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        vm.sourcePath = "/Users/photographer/DCIM"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .succeeded(idempotentRerun: false)
        vm.finalizedStatus = "completed"
        vm.finalizedCandidateCount = 5
        vm.finalizedCommittedCount = 5
        vm.evaluateSourceEjectEligibilityAfterSuccess()
        XCTAssertEqual(vm.ejectState, .unavailable)
        XCTAssertTrue(ejector.ejectedPaths.isEmpty)

        ejector.sourcePrefix = "/Volumes/SD_CARD"
        ejector.sourceVolume = externalCard
        vm.sourcePath = "/Volumes/SD_CARD"
        vm.finalizedErrorCount = 1
        vm.evaluateSourceEjectEligibilityAfterSuccess()
        XCTAssertEqual(vm.ejectState, .unavailable)

        vm.finalizedErrorCount = 0
        vm.finalizedCandidateCount = 0
        vm.finalizedCommittedCount = 0
        vm.evaluateSourceEjectEligibilityAfterSuccess()
        XCTAssertEqual(vm.ejectState, .unavailable)
        XCTAssertTrue(ejector.ejectedPaths.isEmpty)
    }

    func testExternalUnmountTransitionsCompleteScreenToEjected() {
        let notificationCenter = NotificationCenter()
        let spyBookmarks = SpyBookmarkStore()
        let ejector = StubVolumeEjector(
            sourcePrefix: "/Volumes/SD_CARD",
            destinationPrefix: "/Volumes/ARCHIVE",
            sourceVolume: externalCard,
            destinationVolume: externalArchive
        )
        let (vm, suiteName) = makeViewModel(
            autoEject: .disabled,
            ejector: ejector,
            bookmarkStore: spyBookmarks,
            notificationCenter: notificationCenter
        )
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        vm.sourcePath = "/Volumes/SD_CARD"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .succeeded(idempotentRerun: false)
        vm.ejectState = .ready(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD")

        notificationCenter.post(
            name: NSWorkspace.didUnmountNotification,
            object: nil,
            userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: "/Volumes/SD_CARD", isDirectory: true)]
        )

        XCTAssertEqual(vm.ejectState, .ejected(volumeName: "SD_CARD"))
        XCTAssertEqual(spyBookmarks.stoppedSlots, [.source])
    }

    func testFormatWorkspaceErrorMapsBusyAndPermissionErrors() {
        let osBusy = NSError(domain: NSOSStatusErrorDomain, code: -47, userInfo: nil)
        XCTAssertEqual(
            LauncherWorkspaceVolumeEjector.formatWorkspaceError(osBusy),
            "The volume is in use by another app or Finder."
        )

        let osPerm = NSError(domain: NSOSStatusErrorDomain, code: -54, userInfo: [
            NSLocalizedFailureReasonErrorKey: "Finder",
        ])
        XCTAssertEqual(
            LauncherWorkspaceVolumeEjector.formatWorkspaceError(osPerm),
            "macOS denied permission to eject this volume (Finder)."
        )

        let posixBusy = NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY), userInfo: nil)
        XCTAssertEqual(
            LauncherWorkspaceVolumeEjector.formatWorkspaceError(posixBusy),
            "The volume is in use by another app or Finder (Resource busy)."
        )

        // KI-18: Read-only Cocoa error must not be reported as "in use".
        let readOnly = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteVolumeReadOnlyError, userInfo: nil)
        let readOnlyMessage = LauncherWorkspaceVolumeEjector.formatWorkspaceError(readOnly)
        XCTAssertTrue(readOnlyMessage.localizedCaseInsensitiveContains("read-only"))
        XCTAssertFalse(readOnlyMessage.localizedCaseInsensitiveContains("in use"))

        // Unrelated domains with the same numeric code must not match read-only.
        let wrongDomainReadOnly = NSError(
            domain: "com.example.unrelated",
            code: NSFileWriteVolumeReadOnlyError,
            userInfo: [NSLocalizedDescriptionKey: "Unrelated failure"]
        )
        XCTAssertEqual(
            LauncherWorkspaceVolumeEjector.formatWorkspaceError(wrongDomainReadOnly),
            "Unrelated failure"
        )

        #if canImport(DiskArbitration)
        let daBusy = NSError(domain: NSMachErrorDomain, code: Int(kDAReturnBusy), userInfo: nil)
        XCTAssertEqual(
            LauncherWorkspaceVolumeEjector.formatWorkspaceError(daBusy),
            "The volume is in use by another app or Finder."
        )

        let wrongDomainBusy = NSError(
            domain: "com.example.unrelated",
            code: Int(kDAReturnBusy),
            userInfo: [NSLocalizedDescriptionKey: "Other error"]
        )
        XCTAssertEqual(
            LauncherWorkspaceVolumeEjector.formatWorkspaceError(wrongDomainBusy),
            "Other error"
        )
        #endif
    }

    func testAutoEjectSkippedWhenQuitOrCloseIsPending() {
        final class ActiveImportStub: LauncherActiveImportControlling {
            var hasActiveImport = true
            func requestStopActiveImport() {}
        }

        let ejector = StubVolumeEjector(
            sourcePrefix: "/Volumes/SD_CARD",
            destinationPrefix: "/Volumes/ARCHIVE",
            sourceVolume: externalCard,
            destinationVolume: externalArchive,
            outcomes: [.ejected]
        )
        let (vm, suiteName) = makeViewModel(autoEject: .afterVerifiedImport, ejector: ejector)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            replyToApplicationShouldTerminate: { _ in },
            presentTerminationPrompt: { _, _, _ in return {} }
        )
        let activeImport = ActiveImportStub()
        coordinator.importController = activeImport
        vm.windowCoordinator = coordinator

        XCTAssertEqual(coordinator.handleApplicationShouldTerminate(), .terminateLater)
        XCTAssertTrue(coordinator.hasPendingTerminationOrClose)

        vm.sourcePath = "/Volumes/SD_CARD"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .running(stopRequested: false)
        vm.parsedResult = .success(idempotentRerun: false)
        vm.finalizedStatus = "completed"
        vm.finalizedDryRun = false
        vm.finalizedCandidateCount = 3
        vm.finalizedCommittedCount = 3
        vm.finalizedErrorCount = 0

        vm.finishRunIfNeeded()

        XCTAssertEqual(vm.ejectState, .ready(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))
        XCTAssertTrue(ejector.ejectedPaths.isEmpty)
        XCTAssertFalse(coordinator.hasPendingTerminationOrClose)
    }

    func testImportAnotherCardIgnoredWhileEjectInProgressOnBackgroundQueue() async throws {
        final class BlockingVolumeEjector: VolumeEjecting, @unchecked Sendable {
            let sourceVolume: SourceVolumeDescriptor
            let destinationVolume: SourceVolumeDescriptor
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)

            init(sourceVolume: SourceVolumeDescriptor, destinationVolume: SourceVolumeDescriptor) {
                self.sourceVolume = sourceVolume
                self.destinationVolume = destinationVolume
            }

            func inspectVolume(for url: URL) -> SourceVolumeDescriptor? {
                let path = url.standardizedFileURL.path
                if path.hasPrefix("/Volumes/SD_CARD") { return sourceVolume }
                if path.hasPrefix("/Volumes/ARCHIVE") { return destinationVolume }
                return nil
            }

            func ejectVolume(at volumeURL: URL) -> VolumeEjectOutcome {
                entered.signal()
                release.wait()
                return .ejected
            }
        }

        let blockingEjector = BlockingVolumeEjector(
            sourceVolume: externalCard,
            destinationVolume: externalArchive
        )
        let suiteName = "fyluro-eject-blocking-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
            ),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
            cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
            autoEjectPreference: StubAutoEjectPreference(mode: .disabled),
            volumeEjector: blockingEjector,
            finderOpening: StubLauncherFinderOpening(),
            bookmarkStore: SpyBookmarkStore(),
            userDefaults: defaults,
            devHooksState: .disabled,
            workspaceNotificationCenter: NotificationCenter()
        )
        vm.hasPreparedLaunchDefaults = true
        vm.sourcePath = "/Volumes/SD_CARD"
        vm.destinationPath = "/Volumes/ARCHIVE"
        vm.runState = .succeeded(idempotentRerun: false)
        vm.finalizedStatus = "completed"
        vm.finalizedDryRun = false
        vm.finalizedCandidateCount = 2
        vm.finalizedCommittedCount = 2
        vm.finalizedErrorCount = 0

        vm.evaluateSourceEjectEligibilityAfterSuccess()
        vm.ejectSourceVolume()
        XCTAssertEqual(vm.ejectState, .ejecting(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))
        // Yield so the MainActor Task starts and dispatches ejectVolume(at:) to DispatchQueue.global.
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: blockingEjector.entered.wait(timeout: .now() + 2))
            }
        }
        XCTAssertEqual(entered, .success)

        // Calling importAnotherCard while ejecting must be a no-op.
        vm.importAnotherCard()
        XCTAssertEqual(vm.uiState, .success)
        XCTAssertEqual(vm.sourcePath, "/Volumes/SD_CARD")
        XCTAssertEqual(vm.ejectState, .ejecting(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))

        blockingEjector.release.signal()
        try await waitUntilMain { vm.ejectState == .ejected(volumeName: "SD_CARD") }
    }
}
