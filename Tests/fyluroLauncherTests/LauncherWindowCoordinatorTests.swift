import AppKit
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherWindowCoordinatorTests: XCTestCase {
    private final class StubManagedWindow: LauncherManagedWindow {
        var isAlive = true
        var isMiniaturized = false
        private(set) var deminiaturizeCallCount = 0
        private(set) var bringToFrontCallCount = 0
        private(set) var closeWindowCallCount = 0

        func deminiaturize() {
            deminiaturizeCallCount += 1
            isMiniaturized = false
        }

        func bringToFront() {
            bringToFrontCallCount += 1
        }

        func closeWindow() {
            closeWindowCallCount += 1
        }
    }

    private final class StubActiveImportController: LauncherActiveImportControlling {
        var hasActiveImport: Bool
        private(set) var stopRequestCount = 0

        init(hasActiveImport: Bool) {
            self.hasActiveImport = hasActiveImport
        }

        func requestStopActiveImport() {
            stopRequestCount += 1
        }
    }

    private final class RecordingWindowDelegate: NSObject, NSWindowDelegate {
        var shouldCloseResult = true
        private(set) var shouldCloseCallCount = 0
        private(set) var didBecomeKeyCallCount = 0

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            shouldCloseCallCount += 1
            return shouldCloseResult
        }

        func windowDidBecomeKey(_ notification: Notification) {
            didBecomeKeyCallCount += 1
        }
    }

    func testReopenOpensCleanMainWindowWhenNoMainWindowExists() {
        var openWindowCount = 0
        var activateCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {
            activateCount += 1
        })
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        XCTAssertFalse(coordinator.hasMainWindow)
        let shouldLetAppKitHandle = coordinator.handleReopen()

        XCTAssertFalse(shouldLetAppKitHandle)
        XCTAssertEqual(openWindowCount, 1)
        XCTAssertEqual(activateCount, 1)
    }

    func testReopenBringsExistingMainWindowToFrontWithoutOpeningSecondWindow() {
        var openWindowCount = 0
        var activateCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {
            activateCount += 1
        })
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        let window = StubManagedWindow()
        coordinator.register(window: window, id: ObjectIdentifier(window))
        XCTAssertTrue(coordinator.hasMainWindow)

        let shouldLetAppKitHandle = coordinator.handleReopen()

        XCTAssertFalse(shouldLetAppKitHandle)
        XCTAssertEqual(openWindowCount, 0)
        XCTAssertEqual(window.deminiaturizeCallCount, 0)
        XCTAssertEqual(window.bringToFrontCallCount, 1)
        XCTAssertEqual(activateCount, 1)
    }

    func testReopenDeminiaturizesMinimizedMainWindowWithoutOpeningSecondWindow() {
        var openWindowCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {})
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        let window = StubManagedWindow()
        window.isMiniaturized = true
        coordinator.register(window: window, id: ObjectIdentifier(window))

        _ = coordinator.handleReopen()

        XCTAssertEqual(openWindowCount, 0)
        XCTAssertEqual(window.deminiaturizeCallCount, 1)
        XCTAssertEqual(window.bringToFrontCallCount, 1)
    }

    func testReopenOpensCleanWindowAfterExistingWindowCloses() {
        var openWindowCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {})
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        let window = StubManagedWindow()
        let windowID = ObjectIdentifier(window)
        coordinator.register(window: window, id: windowID)
        XCTAssertTrue(coordinator.hasMainWindow)

        coordinator.unregister(id: windowID)
        XCTAssertFalse(coordinator.hasMainWindow)

        _ = coordinator.handleReopen()
        XCTAssertEqual(openWindowCount, 1)
    }

    func testOpenNewWindowIfNeededPreventsSecondWindowWhileOneIsOpen() {
        var openWindowCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {})
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        let window = StubManagedWindow()
        coordinator.register(window: window, id: ObjectIdentifier(window))

        coordinator.openNewWindowIfNeeded()

        XCTAssertEqual(openWindowCount, 0)
        XCTAssertEqual(window.bringToFrontCallCount, 1)
    }

    func testRepeatedOpenBeforeRegistrationOnlyTriggersOneWindowOpen() {
        var openWindowCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {})
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        coordinator.openNewWindowIfNeeded()
        coordinator.openNewWindowIfNeeded()

        XCTAssertEqual(openWindowCount, 1)
    }

    func testNSWindowRegistrationConfiguresIdentifierTabbingAndCloseObserver() {
        let notificationCenter = NotificationCenter()
        let coordinator = LauncherMainWindowCoordinator(
            notificationCenter: notificationCenter,
            activateAppHandler: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 612),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        coordinator.register(nsWindow: window)
        XCTAssertTrue(coordinator.hasMainWindow)
        XCTAssertEqual(window.identifier, LauncherWindowIdentifier.main)
        XCTAssertEqual(window.tabbingMode, .disallowed)
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenNone))
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenPrimary))

        notificationCenter.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertFalse(coordinator.hasMainWindow)
    }

    func testAppDelegateReopenOpensMainWindowEvenWhenOtherWindowsAreVisible() {
        var openWindowCount = 0
        let coordinator = LauncherMainWindowCoordinator(activateAppHandler: {})
        coordinator.openWindowHandler = {
            openWindowCount += 1
        }

        let delegate = FyluroAppDelegate()
        delegate.windowCoordinator = coordinator

        let result = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true)
        XCTAssertFalse(result)
        XCTAssertEqual(openWindowCount, 1)
    }

    func testWindowObserverViewAppliesAndClearsNSWindowSubtitle() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 612),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let observerView = LauncherMainWindowAccessor.WindowObserverView()
        observerView.updateWindowSubtitle("Importing 12 items…")

        window.contentView?.addSubview(observerView)
        XCTAssertEqual(window.subtitle, "Importing 12 items…")

        observerView.updateWindowSubtitle("Import Complete")
        XCTAssertEqual(window.subtitle, "Import Complete")

        observerView.updateWindowSubtitle("")
        XCTAssertEqual(window.subtitle, "")
    }

    func testNSWindowRegistrationDisablesResizingAndZoomButton() {
        let coordinator = LauncherMainWindowCoordinator(
            notificationCenter: NotificationCenter(),
            activateAppHandler: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 612),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        coordinator.register(nsWindow: window)

        XCTAssertFalse(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, false)
    }

    func testWindowObserverViewGrowsAndShrinksContentHeightWhileAnchoringTopEdge() async {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: 560, height: 420),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        let initialTopEdge = window.frame.maxY
        let observerView = LauncherMainWindowAccessor.WindowObserverView()
        window.contentView?.addSubview(observerView)

        observerView.updateContentHeight(580)
        await flushMainQueue()

        let grownContentSize = window.contentRect(forFrameRect: window.frame).size
        XCTAssertEqual(grownContentSize.width, LauncherWindowMetrics.idealWidth, accuracy: 0.5)
        XCTAssertEqual(grownContentSize.height, 580, accuracy: 0.5)
        XCTAssertEqual(window.contentMinSize, NSSize(width: LauncherWindowMetrics.idealWidth, height: 580))
        XCTAssertEqual(window.contentMaxSize, NSSize(width: LauncherWindowMetrics.idealWidth, height: 580))
        XCTAssertEqual(window.frame.maxY, initialTopEdge, accuracy: 1.0)

        observerView.updateContentHeight(380)
        await flushMainQueue()

        let shrunkContentSize = window.contentRect(forFrameRect: window.frame).size
        XCTAssertEqual(shrunkContentSize.width, LauncherWindowMetrics.idealWidth, accuracy: 0.5)
        XCTAssertEqual(shrunkContentSize.height, 380, accuracy: 0.5)
        XCTAssertEqual(window.contentMinSize, NSSize(width: LauncherWindowMetrics.idealWidth, height: 380))
        XCTAssertEqual(window.contentMaxSize, NSSize(width: LauncherWindowMetrics.idealWidth, height: 380))
        XCTAssertEqual(window.frame.maxY, initialTopEdge, accuracy: 1.0)
    }

    func testTerminationPromptCopyMatchesHIGWording() {
        let quit = LauncherTerminationPromptContent.make(for: .quit)
        XCTAssertEqual(quit.title, "Stop import and quit Fyluro?")
        XCTAssertEqual(quit.continueButtonTitle, "Continue Import")
        XCTAssertEqual(quit.destructiveButtonTitle, "Stop and Quit")
        XCTAssertTrue(quit.informativeText.contains("receipt and staging folder are kept"))

        let close = LauncherTerminationPromptContent.make(for: .closeWindow)
        XCTAssertEqual(close.title, "Stop import and close window?")
        XCTAssertEqual(close.continueButtonTitle, "Continue Import")
        XCTAssertEqual(close.destructiveButtonTitle, "Stop and Close")
        XCTAssertTrue(close.informativeText.contains("receipt and staging folder are kept"))
    }

    func testIdleQuitAndCloseAllowImmediateActionWithoutPrompt() {
        var promptCount = 0
        let controller = StubActiveImportController(hasActiveImport: false)
        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            presentTerminationPrompt: { _, _, _ in
                promptCount += 1
                return {}
            }
        )
        coordinator.importController = controller

        let window = StubManagedWindow()
        let windowID = ObjectIdentifier(window)
        coordinator.register(window: window, id: windowID)

        let delegate = FyluroAppDelegate()
        delegate.windowCoordinator = coordinator
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow)
        XCTAssertTrue(coordinator.handleWindowShouldClose(windowID: windowID))
        XCTAssertEqual(promptCount, 0)
    }

    func testActiveImportQuitContinueRepliesFalseWithoutStopping() {
        var replies: [Bool] = []
        var capturedChoiceHandler: (@MainActor (LauncherTerminationPromptChoice) -> Void)?
        var capturedKind: LauncherTerminationPromptKind?
        let controller = StubActiveImportController(hasActiveImport: true)
        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            replyToApplicationShouldTerminate: { replies.append($0) },
            presentTerminationPrompt: { kind, _, handler in
                capturedKind = kind
                capturedChoiceHandler = handler
                return {}
            }
        )
        coordinator.importController = controller
        let window = StubManagedWindow()
        coordinator.register(window: window, id: ObjectIdentifier(window))

        XCTAssertEqual(coordinator.handleApplicationShouldTerminate(), .terminateLater)
        XCTAssertEqual(capturedKind, .quit)
        XCTAssertEqual(replies, [])

        capturedChoiceHandler?(.continueImport)
        XCTAssertEqual(replies, [false])
        XCTAssertEqual(controller.stopRequestCount, 0)
    }

    func testActiveImportQuitStopWaitsForFinishBeforeReplyingTrue() {
        var replies: [Bool] = []
        var capturedChoiceHandler: (@MainActor (LauncherTerminationPromptChoice) -> Void)?
        let controller = StubActiveImportController(hasActiveImport: true)
        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            replyToApplicationShouldTerminate: { replies.append($0) },
            presentTerminationPrompt: { _, _, handler in
                capturedChoiceHandler = handler
                return {}
            }
        )
        coordinator.importController = controller
        let window = StubManagedWindow()
        coordinator.register(window: window, id: ObjectIdentifier(window))

        XCTAssertEqual(coordinator.handleApplicationShouldTerminate(), .terminateLater)
        capturedChoiceHandler?(.stopAndProceed)
        XCTAssertEqual(controller.stopRequestCount, 1)
        XCTAssertEqual(replies, [])

        controller.hasActiveImport = false
        coordinator.handleActiveImportDidFinish()
        XCTAssertEqual(replies, [true])
    }

    func testActiveImportCloseContinueAndStopBehaviors() {
        var capturedChoiceHandler: (@MainActor (LauncherTerminationPromptChoice) -> Void)?
        var capturedKind: LauncherTerminationPromptKind?
        let controller = StubActiveImportController(hasActiveImport: true)
        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            presentTerminationPrompt: { kind, _, handler in
                capturedKind = kind
                capturedChoiceHandler = handler
                return {}
            }
        )
        coordinator.importController = controller
        let window = StubManagedWindow()
        let windowID = ObjectIdentifier(window)
        coordinator.register(window: window, id: windowID)

        XCTAssertFalse(coordinator.handleWindowShouldClose(windowID: windowID))
        XCTAssertEqual(capturedKind, .closeWindow)
        capturedChoiceHandler?(.continueImport)
        XCTAssertEqual(window.closeWindowCallCount, 0)
        XCTAssertEqual(controller.stopRequestCount, 0)

        XCTAssertFalse(coordinator.handleWindowShouldClose(windowID: windowID))
        capturedChoiceHandler?(.stopAndProceed)
        XCTAssertEqual(controller.stopRequestCount, 1)
        XCTAssertEqual(window.closeWindowCallCount, 0)

        controller.hasActiveImport = false
        coordinator.handleActiveImportDidFinish()
        XCTAssertEqual(window.closeWindowCallCount, 1)
    }

    func testImportFinishingDuringPromptDismissesAndProceeds() {
        var replies: [Bool] = []
        var dismissCount = 0
        let controller = StubActiveImportController(hasActiveImport: true)
        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            replyToApplicationShouldTerminate: { replies.append($0) },
            presentTerminationPrompt: { _, _, _ in
                return { dismissCount += 1 }
            }
        )
        coordinator.importController = controller
        let window = StubManagedWindow()
        let windowID = ObjectIdentifier(window)
        coordinator.register(window: window, id: windowID)

        XCTAssertEqual(coordinator.handleApplicationShouldTerminate(), .terminateLater)
        controller.hasActiveImport = false
        coordinator.handleActiveImportDidFinish()
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(replies, [true])

        controller.hasActiveImport = true
        XCTAssertFalse(coordinator.handleWindowShouldClose(windowID: windowID))
        controller.hasActiveImport = false
        coordinator.handleActiveImportDidFinish()
        XCTAssertEqual(dismissCount, 2)
        XCTAssertEqual(window.closeWindowCallCount, 1)
    }

    func testQuitDuringClosePromptAndDuringStoppingForClose() {
        var replies: [Bool] = []
        var kinds: [LauncherTerminationPromptKind] = []
        var handlers: [@MainActor (LauncherTerminationPromptChoice) -> Void] = []
        var dismissCount = 0
        let controller = StubActiveImportController(hasActiveImport: true)
        let coordinator = LauncherMainWindowCoordinator(
            activateAppHandler: {},
            replyToApplicationShouldTerminate: { replies.append($0) },
            presentTerminationPrompt: { kind, _, handler in
                kinds.append(kind)
                handlers.append(handler)
                return { dismissCount += 1 }
            }
        )
        coordinator.importController = controller
        let window = StubManagedWindow()
        let windowID = ObjectIdentifier(window)
        coordinator.register(window: window, id: windowID)

        XCTAssertFalse(coordinator.handleWindowShouldClose(windowID: windowID))
        XCTAssertEqual(kinds, [.closeWindow])

        XCTAssertEqual(coordinator.handleApplicationShouldTerminate(), .terminateLater)
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(kinds, [.closeWindow, .quit])

        handlers[1](.continueImport)
        XCTAssertEqual(replies, [false])

        XCTAssertFalse(coordinator.handleWindowShouldClose(windowID: windowID))
        handlers[2](.stopAndProceed)
        XCTAssertEqual(controller.stopRequestCount, 1)
        XCTAssertEqual(coordinator.handleApplicationShouldTerminate(), .terminateLater)

        controller.hasActiveImport = false
        coordinator.handleActiveImportDidFinish()
        XCTAssertEqual(replies, [false, true])
        XCTAssertEqual(window.closeWindowCallCount, 0)
    }

    func testCloseGuardDelegateForwardsOtherCallbacksAndRestoresOriginalDelegate() {
        let notificationCenter = NotificationCenter()
        let originalDelegate = RecordingWindowDelegate()
        let controller = StubActiveImportController(hasActiveImport: false)
        let coordinator = LauncherMainWindowCoordinator(
            notificationCenter: notificationCenter,
            activateAppHandler: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 612),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.delegate = originalDelegate

        coordinator.register(nsWindow: window, importController: controller)
        XCTAssertTrue(window.delegate is LauncherWindowCloseGuardDelegate)
        XCTAssertTrue(window.delegate?.responds(to: #selector(NSWindowDelegate.windowDidBecomeKey(_:))) == true)

        window.delegate?.windowDidBecomeKey?(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        XCTAssertEqual(originalDelegate.didBecomeKeyCallCount, 1)

        originalDelegate.shouldCloseResult = false
        XCTAssertFalse(window.delegate?.windowShouldClose?(window) ?? true)
        XCTAssertEqual(originalDelegate.shouldCloseCallCount, 1)

        originalDelegate.shouldCloseResult = true
        controller.hasActiveImport = true
        var promptCount = 0
        coordinator.presentTerminationPrompt = { _, _, _ in
            promptCount += 1
            return {}
        }
        XCTAssertFalse(window.delegate?.windowShouldClose?(window) ?? true)
        XCTAssertEqual(promptCount, 1)
        XCTAssertEqual(originalDelegate.shouldCloseCallCount, 1)

        notificationCenter.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertTrue(window.delegate === originalDelegate)
    }

    private func flushMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
}
