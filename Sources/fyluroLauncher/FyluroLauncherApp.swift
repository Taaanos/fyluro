import SwiftUI

@main
struct FyluroLauncherApp: App {
    @NSApplicationDelegateAdaptor(FyluroAppDelegate.self) private var appDelegate
    private let devHooksState: LauncherDevHooks.State
    private let userDefaults: UserDefaults
    private let appLogger = LauncherAppLogger()
    @StateObject private var pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    @StateObject private var pathTemplatesStore: LauncherPathTemplatesStore
    @StateObject private var cameraCatalogStore: LauncherCameraCatalogStore
    @StateObject private var windowCoordinator = LauncherMainWindowCoordinator()
    @Environment(\.openWindow) private var openWindow

    init() {
        let resolvedHooks = LauncherDevHooks.current()
        let resolvedDefaults = LauncherDevHooks.resolveUserDefaults(for: resolvedHooks)
        devHooksState = resolvedHooks
        userDefaults = resolvedDefaults
        _pathSchemeSettingsStore = StateObject(
            wrappedValue: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: resolvedDefaults)
            )
        )
        _pathTemplatesStore = StateObject(
            wrappedValue: LauncherPathTemplatesStore(
                remembering: LauncherPathTemplatesFileStore(
                    fileURL: LauncherPathTemplatesFileLocation.fileURL(devHooksState: resolvedHooks)
                )
            )
        )
        _cameraCatalogStore = StateObject(
            wrappedValue: LauncherCameraCatalogStore(
                preference: LauncherCameraLabelsPreference(userDefaults: resolvedDefaults)
            )
        )
    }

    var body: some Scene {
        let _ = configureWindowHandling()

        WindowGroup(id: LauncherSceneID.main) {
            LauncherContentView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                cameraCatalogStore: cameraCatalogStore,
                windowCoordinator: windowCoordinator,
                userDefaults: userDefaults,
                devHooksState: devHooksState,
                appLogger: appLogger
            )
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Window") {
                    windowCoordinator.openNewWindowIfNeeded()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(windowCoordinator.hasMainWindow)
            }
            CommandGroup(after: .help) {
                Button("Export Logs…") {
                    LauncherLogExporter.exportWithSavePanel(from: appLogger)
                }
            }
        }

        Settings {
            LauncherSettingsRootView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                pathTemplatesStore: pathTemplatesStore,
                cameraCatalogStore: cameraCatalogStore
            )
        }
        .windowResizability(.contentSize)
    }

    private func configureWindowHandling() {
        appDelegate.windowCoordinator = windowCoordinator
        windowCoordinator.openWindowHandler = {
            openWindow(id: LauncherSceneID.main)
        }
    }
}

enum LauncherWindowMetrics {
    static let minWidth: CGFloat = 520
    static let idealWidth: CGFloat = 560
    static let cameraInventoryMaxHeight: CGFloat = 184
    static let maxVisibleCameraRows = 6
    static let plannedFolderTreeMaxHeight: CGFloat = 200
    static let maxVisiblePlannedTreeRows = 7
    static let completionWarningListMaxHeight: CGFloat = 140
    static let maxVisibleCompletionWarningRows = 4
    static let filmModeSheetWidth: CGFloat = 480
    static let filmModeSheetHeight: CGFloat = 640
}

enum LauncherSettingsWindowMetrics {
    static let width: CGFloat = 560
    static let maxPaneHeight: CGFloat = 720
}
