import AppKit
import SwiftUI

enum LauncherSceneID {
    static let main = "main"
}

enum LauncherWindowIdentifier {
    static let main = NSUserInterfaceItemIdentifier("com.thanosam.fyluro.mainWindow")
}

@MainActor
protocol LauncherManagedWindow: AnyObject {
    var isAlive: Bool { get }
    var isMiniaturized: Bool { get }
    func deminiaturize()
    func bringToFront()
    func closeWindow()
}

@MainActor
final class LauncherAppKitManagedWindow: LauncherManagedWindow {
    private weak var window: NSWindow?

    init(window: NSWindow) {
        self.window = window
    }

    var isAlive: Bool { window != nil }
    var isMiniaturized: Bool { window?.isMiniaturized ?? false }

    func deminiaturize() {
        window?.deminiaturize(nil)
    }

    func bringToFront() {
        window?.makeKeyAndOrderFront(nil)
    }

    func closeWindow() {
        window?.close()
    }
}

@MainActor
protocol LauncherActiveImportControlling: AnyObject {
    var hasActiveImport: Bool { get }
    func requestStopActiveImport()
}

enum LauncherTerminationPromptKind: Equatable {
    case quit
    case closeWindow
}

enum LauncherTerminationPromptChoice: Equatable {
    case continueImport
    case stopAndProceed
}

struct LauncherTerminationPromptContent: Equatable {
    let title: String
    let informativeText: String
    let continueButtonTitle: String
    let destructiveButtonTitle: String

    static func make(for kind: LauncherTerminationPromptKind) -> LauncherTerminationPromptContent {
        switch kind {
        case .quit:
            return LauncherTerminationPromptContent(
                title: "Stop import and quit Fyluro?",
                informativeText: "Fyluro is importing files. Quitting stops the import at the next safe point. Files already imported stay in your library, and the receipt and staging folder are kept.",
                continueButtonTitle: "Continue Import",
                destructiveButtonTitle: "Stop and Quit"
            )
        case .closeWindow:
            return LauncherTerminationPromptContent(
                title: "Stop import and close window?",
                informativeText: "Fyluro is importing files. Closing this window stops the import at the next safe point. Files already imported stay in your library, and the receipt and staging folder are kept.",
                continueButtonTitle: "Continue Import",
                destructiveButtonTitle: "Stop and Close"
            )
        }
    }
}

final class LauncherWindowCloseGuardDelegate: NSObject, NSWindowDelegate {
    weak var originalDelegate: (any NSWindowDelegate)?
    private let shouldCloseHandler: @MainActor (NSWindow) -> Bool

    init(
        originalDelegate: (any NSWindowDelegate)?,
        shouldCloseHandler: @escaping @MainActor (NSWindow) -> Bool
    ) {
        self.originalDelegate = originalDelegate
        self.shouldCloseHandler = shouldCloseHandler
        super.init()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let allowClose = MainActor.assumeIsolated {
            shouldCloseHandler(sender)
        }
        guard allowClose else {
            return false
        }
        return originalDelegate?.windowShouldClose?(sender) ?? true
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) {
            return true
        }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let originalDelegate, originalDelegate.responds(to: aSelector) {
            return originalDelegate
        }
        return super.forwardingTarget(for: aSelector)
    }
}

@MainActor
final class LauncherMainWindowCoordinator: ObservableObject {
    private enum WindowState {
        case closed
        case opening
        case open(primary: RegisteredWindow, extras: [RegisteredWindow])

        var windows: [RegisteredWindow] {
            switch self {
            case .closed, .opening:
                return []
            case let .open(primary, extras):
                return [primary] + extras
            }
        }
    }

    private enum LauncherTerminationGuardState {
        case idle
        case confirmingQuit(promptID: UUID, dismiss: @MainActor () -> Void)
        case confirmingClose(windowID: ObjectIdentifier, promptID: UUID, dismiss: @MainActor () -> Void)
        case stoppingForQuit
        case stoppingForClose(windowID: ObjectIdentifier)
    }

    typealias TerminationPromptPresenter = @MainActor (
        LauncherTerminationPromptKind,
        NSWindow?,
        @escaping @MainActor (LauncherTerminationPromptChoice) -> Void
    ) -> (@MainActor () -> Void)

    @Published private var state: WindowState = .closed
    private var terminationGuardState: LauncherTerminationGuardState = .idle
    weak var importController: (any LauncherActiveImportControlling)?

    var hasMainWindow: Bool {
        if case .open = state {
            return true
        }
        return false
    }

    var hasPendingTerminationOrClose: Bool {
        switch terminationGuardState {
        case .idle:
            return false
        case .confirmingQuit, .confirmingClose, .stoppingForQuit, .stoppingForClose:
            return true
        }
    }

    private final class CloseObserverToken {
        private let center: NotificationCenter
        private let observer: NSObjectProtocol

        init(center: NotificationCenter, observer: NSObjectProtocol) {
            self.center = center
            self.observer = observer
        }

        deinit {
            center.removeObserver(observer)
        }
    }

    private struct RegisteredWindow {
        let id: ObjectIdentifier
        let window: any LauncherManagedWindow
        weak var nsWindow: NSWindow?
        let closeGuardDelegate: LauncherWindowCloseGuardDelegate?
        let closeObserverToken: CloseObserverToken?
    }

    private let notificationCenter: NotificationCenter
    var openWindowHandler: (@MainActor () -> Void)?
    var activateAppHandler: @MainActor () -> Void
    var replyToApplicationShouldTerminate: @MainActor (Bool) -> Void
    var presentTerminationPrompt: TerminationPromptPresenter

    init(
        notificationCenter: NotificationCenter = .default,
        activateAppHandler: (@MainActor () -> Void)? = nil,
        replyToApplicationShouldTerminate: (@MainActor (Bool) -> Void)? = nil,
        presentTerminationPrompt: TerminationPromptPresenter? = nil
    ) {
        self.notificationCenter = notificationCenter
        self.activateAppHandler = activateAppHandler ?? { NSApp.activate(ignoringOtherApps: true) }
        self.replyToApplicationShouldTerminate = replyToApplicationShouldTerminate ?? {
            NSApp.reply(toApplicationShouldTerminate: $0)
        }
        self.presentTerminationPrompt = presentTerminationPrompt ?? Self.defaultPresentTerminationPrompt
    }

    func register(nsWindow: NSWindow) {
        register(nsWindow: nsWindow, importController: nil)
    }

    func register(nsWindow: NSWindow, importController: (any LauncherActiveImportControlling)?) {
        if let importController {
            self.importController = importController
        }

        nsWindow.identifier = LauncherWindowIdentifier.main
        nsWindow.tabbingMode = .disallowed
        nsWindow.styleMask.remove(.resizable)
        nsWindow.standardWindowButton(.zoomButton)?.isEnabled = false
        nsWindow.collectionBehavior.remove([.fullScreenPrimary, .fullScreenAuxiliary])
        nsWindow.collectionBehavior.insert(.fullScreenNone)

        let id = ObjectIdentifier(nsWindow)
        if state.windows.contains(where: { $0.id == id }) {
            return
        }

        let closeGuardDelegate: LauncherWindowCloseGuardDelegate?
        if let existingGuard = nsWindow.delegate as? LauncherWindowCloseGuardDelegate {
            closeGuardDelegate = existingGuard
        } else {
            let guardDelegate = LauncherWindowCloseGuardDelegate(
                originalDelegate: nsWindow.delegate
            ) { [weak self] _ in
                self?.handleWindowShouldClose(windowID: id) ?? true
            }
            nsWindow.delegate = guardDelegate
            closeGuardDelegate = guardDelegate
        }

        let observer = notificationCenter.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nsWindow,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.unregister(id: id)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.unregister(id: id)
                }
            }
        }

        register(
            window: LauncherAppKitManagedWindow(window: nsWindow),
            id: id,
            nsWindow: nsWindow,
            closeGuardDelegate: closeGuardDelegate,
            closeObserver: observer
        )
    }

    func register(
        window: any LauncherManagedWindow,
        id: ObjectIdentifier,
        nsWindow: NSWindow? = nil,
        closeGuardDelegate: LauncherWindowCloseGuardDelegate? = nil,
        closeObserver: NSObjectProtocol? = nil
    ) {
        pruneDeadWindows()

        if state.windows.contains(where: { $0.id == id }) {
            if let closeObserver {
                notificationCenter.removeObserver(closeObserver)
            }
            return
        }

        let entry = RegisteredWindow(
            id: id,
            window: window,
            nsWindow: nsWindow,
            closeGuardDelegate: closeGuardDelegate,
            closeObserverToken: closeObserver.map { CloseObserverToken(center: notificationCenter, observer: $0) }
        )
        switch state {
        case .closed, .opening:
            state = .open(primary: entry, extras: [])
        case let .open(primary, extras):
            state = .open(primary: primary, extras: extras + [entry])
        }
    }

    func unregister(id: ObjectIdentifier) {
        for entry in state.windows where entry.id == id {
            if let nsWindow = entry.nsWindow,
               let guardDelegate = entry.closeGuardDelegate,
               nsWindow.delegate === guardDelegate {
                nsWindow.delegate = guardDelegate.originalDelegate
            }
        }
        let remaining = state.windows.filter { $0.id != id }
        setWindows(remaining, preservingOpeningIfEmpty: false)
        pruneDeadWindows()
    }

    func handleApplicationShouldTerminate() -> NSApplication.TerminateReply {
        pruneDeadWindows()
        switch terminationGuardState {
        case .idle:
            guard importController?.hasActiveImport == true else {
                return .terminateNow
            }
            let primaryEntry: RegisteredWindow?
            if case let .open(primary, _) = state {
                if primary.window.isMiniaturized {
                    primary.window.deminiaturize()
                }
                primary.window.bringToFront()
                primaryEntry = primary
            } else {
                primaryEntry = nil
            }
            let promptID = UUID()
            let dismiss = presentTerminationPrompt(.quit, primaryEntry?.nsWindow) { [weak self] choice in
                self?.handlePromptChoice(choice, promptID: promptID)
            }
            terminationGuardState = .confirmingQuit(promptID: promptID, dismiss: dismiss)
            return .terminateLater

        case .confirmingQuit:
            return .terminateLater

        case let .confirmingClose(_, _, dismiss):
            terminationGuardState = .idle
            dismiss()
            let primaryEntry: RegisteredWindow?
            if case let .open(primary, _) = state {
                if primary.window.isMiniaturized {
                    primary.window.deminiaturize()
                }
                primary.window.bringToFront()
                primaryEntry = primary
            } else {
                primaryEntry = nil
            }
            let promptID = UUID()
            let quitDismiss = presentTerminationPrompt(.quit, primaryEntry?.nsWindow) { [weak self] choice in
                self?.handlePromptChoice(choice, promptID: promptID)
            }
            terminationGuardState = .confirmingQuit(promptID: promptID, dismiss: quitDismiss)
            return .terminateLater

        case .stoppingForQuit:
            return .terminateLater

        case .stoppingForClose:
            terminationGuardState = .stoppingForQuit
            return .terminateLater
        }
    }

    func handleWindowShouldClose(windowID: ObjectIdentifier) -> Bool {
        pruneDeadWindows()
        switch terminationGuardState {
        case .idle:
            guard importController?.hasActiveImport == true else {
                return true
            }
            let targetWindow = state.windows.first(where: { $0.id == windowID })?.nsWindow
            let promptID = UUID()
            let dismiss = presentTerminationPrompt(.closeWindow, targetWindow) { [weak self] choice in
                self?.handlePromptChoice(choice, promptID: promptID)
            }
            terminationGuardState = .confirmingClose(windowID: windowID, promptID: promptID, dismiss: dismiss)
            return false

        case .confirmingQuit, .confirmingClose, .stoppingForQuit, .stoppingForClose:
            return false
        }
    }

    func handleActiveImportDidFinish() {
        switch terminationGuardState {
        case .idle:
            return
        case let .confirmingQuit(_, dismiss):
            terminationGuardState = .idle
            dismiss()
            replyToApplicationShouldTerminate(true)
        case let .confirmingClose(windowID, _, dismiss):
            terminationGuardState = .idle
            dismiss()
            closeRegisteredWindow(id: windowID)
        case .stoppingForQuit:
            terminationGuardState = .idle
            replyToApplicationShouldTerminate(true)
        case let .stoppingForClose(windowID):
            terminationGuardState = .idle
            closeRegisteredWindow(id: windowID)
        }
    }

    private func handlePromptChoice(_ choice: LauncherTerminationPromptChoice, promptID: UUID) {
        switch terminationGuardState {
        case let .confirmingQuit(activePromptID, _):
            guard activePromptID == promptID else {
                return
            }
            switch choice {
            case .continueImport:
                terminationGuardState = .idle
                replyToApplicationShouldTerminate(false)
            case .stopAndProceed:
                if importController?.hasActiveImport == true {
                    terminationGuardState = .stoppingForQuit
                    importController?.requestStopActiveImport()
                } else {
                    terminationGuardState = .idle
                    replyToApplicationShouldTerminate(true)
                }
            }

        case let .confirmingClose(windowID, activePromptID, _):
            guard activePromptID == promptID else {
                return
            }
            switch choice {
            case .continueImport:
                terminationGuardState = .idle
            case .stopAndProceed:
                if importController?.hasActiveImport == true {
                    terminationGuardState = .stoppingForClose(windowID: windowID)
                    importController?.requestStopActiveImport()
                } else {
                    terminationGuardState = .idle
                    closeRegisteredWindow(id: windowID)
                }
            }

        case .idle, .stoppingForQuit, .stoppingForClose:
            return
        }
    }

    private func closeRegisteredWindow(id: ObjectIdentifier) {
        state.windows.first(where: { $0.id == id })?.window.closeWindow()
    }

    @MainActor
    private static func defaultPresentTerminationPrompt(
        kind: LauncherTerminationPromptKind,
        window: NSWindow?,
        completion: @escaping @MainActor (LauncherTerminationPromptChoice) -> Void
    ) -> (@MainActor () -> Void) {
        @MainActor
        final class PromptCompletionBox {
            var completed = false
            let handler: @MainActor (LauncherTerminationPromptChoice) -> Void

            init(handler: @escaping @MainActor (LauncherTerminationPromptChoice) -> Void) {
                self.handler = handler
            }

            func fire(_ choice: LauncherTerminationPromptChoice) {
                guard !completed else {
                    return
                }
                completed = true
                handler(choice)
            }

            func cancel() {
                completed = true
            }
        }

        let content = LauncherTerminationPromptContent.make(for: kind)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = content.title
        alert.informativeText = content.informativeText

        // HIG: keep the safe action as the default Return button so Return never stops an import.
        let continueButton = alert.addButton(withTitle: content.continueButtonTitle)
        continueButton.keyEquivalent = "\r"

        let destructiveButton = alert.addButton(withTitle: content.destructiveButtonTitle)
        destructiveButton.hasDestructiveAction = true
        destructiveButton.keyEquivalent = ""

        let box = PromptCompletionBox(handler: completion)

        if let window {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    switch response {
                    case .alertSecondButtonReturn:
                        box.fire(.stopAndProceed)
                    default:
                        box.fire(.continueImport)
                    }
                }
            }
            return { [weak window] in
                box.cancel()
                window?.endSheet(alert.window, returnCode: .abort)
            }
        }

        DispatchQueue.main.async {
            let response = alert.runModal()
            switch response {
            case .alertSecondButtonReturn:
                box.fire(.stopAndProceed)
            default:
                box.fire(.continueImport)
            }
        }
        return {
            box.cancel()
        }
    }

    func handleReopen() -> Bool {
        pruneDeadWindows()

        if case let .open(primary, _) = state {
            if primary.window.isMiniaturized {
                primary.window.deminiaturize()
            }
            primary.window.bringToFront()
            activateAppHandler()
            return false
        }

        openNewWindowIfNeeded()
        activateAppHandler()
        return false
    }

    func openNewWindowIfNeeded() {
        pruneDeadWindows()

        switch state {
        case let .open(primary, _):
            if primary.window.isMiniaturized {
                primary.window.deminiaturize()
            }
            primary.window.bringToFront()
        case .opening:
            return
        case .closed:
            guard let openWindowHandler else {
                return
            }
            state = .opening
            openWindowHandler()
            Task { @MainActor [weak self] in
                guard let self, case .opening = self.state else {
                    return
                }
                self.state = .closed
            }
        }
    }

    private func pruneDeadWindows() {
        let alive = state.windows.filter { $0.window.isAlive }
        setWindows(alive, preservingOpeningIfEmpty: true)
    }

    private func setWindows(_ windows: [RegisteredWindow], preservingOpeningIfEmpty: Bool) {
        if let first = windows.first {
            state = .open(primary: first, extras: Array(windows.dropFirst()))
        } else if preservingOpeningIfEmpty, case .opening = state {
            state = .opening
        } else {
            state = .closed
        }
    }
}

@MainActor
final class FyluroAppDelegate: NSObject, NSApplicationDelegate {
    weak var windowCoordinator: LauncherMainWindowCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowCoordinator?.handleReopen() ?? true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windowCoordinator?.handleApplicationShouldTerminate() ?? .terminateNow
    }
}

struct LauncherMainWindowAccessor: NSViewRepresentable {
    let targetContentHeight: CGFloat
    let windowSubtitle: String
    let onWindowAttached: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.onWindowAttached = onWindowAttached
        view.updateWindowSubtitle(windowSubtitle)
        view.updateContentHeight(targetContentHeight)
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
        nsView.updateWindowSubtitle(windowSubtitle)
        nsView.updateContentHeight(targetContentHeight)
    }

    final class WindowObserverView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?
        private var targetContentHeight: CGFloat = 0
        private var targetWindowSubtitle = ""
        private var hasAppliedInitialHeight = false
        private var pendingResizeWorkItem: DispatchWorkItem?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                return
            }
            onWindowAttached?(window)
            applyWindowSubtitleIfNeeded()
            scheduleResize(animate: false)
        }

        func updateWindowSubtitle(_ subtitle: String) {
            guard targetWindowSubtitle != subtitle else {
                return
            }
            targetWindowSubtitle = subtitle
            applyWindowSubtitleIfNeeded()
        }

        func updateContentHeight(_ height: CGFloat) {
            guard height > 0 else {
                return
            }
            let rounded = ceil(height)
            if abs(targetContentHeight - rounded) > 0.5 {
                targetContentHeight = rounded
                scheduleResize(animate: hasAppliedInitialHeight)
            } else if let window {
                let currentContentSize = window.contentRect(forFrameRect: window.frame).size
                if abs(currentContentSize.height - rounded) > 0.5
                    || abs(currentContentSize.width - LauncherWindowMetrics.idealWidth) > 0.5 {
                    scheduleResize(animate: false)
                }
            }
        }

        private func applyWindowSubtitleIfNeeded() {
            guard let window, window.subtitle != targetWindowSubtitle else {
                return
            }
            window.subtitle = targetWindowSubtitle
        }

        private func scheduleResize(animate: Bool) {
            pendingResizeWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.applyContentHeightIfNeeded(animate: animate)
            }
            pendingResizeWorkItem = workItem
            DispatchQueue.main.async(execute: workItem)
        }

        private func applyContentHeightIfNeeded(animate: Bool) {
            guard let window, targetContentHeight > 0 else {
                return
            }
            let targetContentSize = NSSize(
                width: LauncherWindowMetrics.idealWidth,
                height: ceil(targetContentHeight)
            )
            let currentContentSize = window.contentRect(forFrameRect: window.frame).size
            window.contentMinSize = targetContentSize
            window.contentMaxSize = targetContentSize
            hasAppliedInitialHeight = true
            guard abs(currentContentSize.height - targetContentSize.height) > 0.5
                || abs(currentContentSize.width - targetContentSize.width) > 0.5 else {
                return
            }
            let targetFrameSize = window.frameRect(
                forContentRect: NSRect(origin: .zero, size: targetContentSize)
            ).size
            var newFrame = window.frame
            // Keep the top edge anchored so expanding or collapsing content does not shift the title bar.
            newFrame.origin.y += newFrame.height - targetFrameSize.height
            newFrame.size = targetFrameSize
            if let visibleFrame = window.screen?.visibleFrame, newFrame.minY < visibleFrame.minY {
                newFrame.origin.y = visibleFrame.minY
            }
            window.setFrame(newFrame, display: true, animate: animate)
        }
    }
}
