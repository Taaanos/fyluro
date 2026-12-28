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
    @StateObject private var settingsNavigationState = LauncherSettingsNavigationState()
    @StateObject private var windowCoordinator = LauncherMainWindowCoordinator()
    #if FYLURO_DEV_HOOKS
    @StateObject private var screenshotDriver: LauncherScreenshotDriver
    #endif
    @Environment(\.openWindow) private var openWindow

    init() {
        let resolvedHooks = LauncherDevHooks.current()
        let resolvedDefaults = LauncherDevHooks.resolveUserDefaults(for: resolvedHooks)
        let resolvedPathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: resolvedDefaults)
        )
        let resolvedPathTemplatesStore = LauncherPathTemplatesStore(
            remembering: LauncherPathTemplatesFileStore(
                fileURL: LauncherPathTemplatesFileLocation.fileURL(devHooksState: resolvedHooks)
            )
        )
        let resolvedCameraCatalogStore = LauncherCameraCatalogStore(
            remembering: LauncherCameraCatalogFileStore(
                fileURL: LauncherCameraCatalogFileLocation.fileURL(devHooksState: resolvedHooks)
            ),
            preference: LauncherCameraLabelsPreference(userDefaults: resolvedDefaults)
        )
        let resolvedSettingsNavigationState = LauncherSettingsNavigationState()

        devHooksState = resolvedHooks
        userDefaults = resolvedDefaults
        _pathSchemeSettingsStore = StateObject(wrappedValue: resolvedPathSchemeStore)
        _pathTemplatesStore = StateObject(wrappedValue: resolvedPathTemplatesStore)
        _cameraCatalogStore = StateObject(wrappedValue: resolvedCameraCatalogStore)
        _settingsNavigationState = StateObject(wrappedValue: resolvedSettingsNavigationState)
        #if FYLURO_DEV_HOOKS
        _screenshotDriver = StateObject(
            wrappedValue: LauncherScreenshotDriver(
                configuration: resolvedHooks.configuration?.screenshots,
                pathSchemeSettingsStore: resolvedPathSchemeStore,
                pathTemplatesStore: resolvedPathTemplatesStore,
                cameraCatalogStore: resolvedCameraCatalogStore,
                settingsNavigationState: resolvedSettingsNavigationState
            )
        )
        #endif
    }

    var body: some Scene {
        let _ = configureWindowHandling()

        WindowGroup(id: LauncherSceneID.main) {
            #if FYLURO_DEV_HOOKS
            LauncherContentView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                cameraCatalogStore: cameraCatalogStore,
                windowCoordinator: windowCoordinator,
                userDefaults: userDefaults,
                devHooksState: devHooksState,
                appLogger: appLogger,
                screenshotDriver: screenshotDriver
            )
            #else
            LauncherContentView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                cameraCatalogStore: cameraCatalogStore,
                windowCoordinator: windowCoordinator,
                userDefaults: userDefaults,
                devHooksState: devHooksState,
                appLogger: appLogger
            )
            #endif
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
            #if FYLURO_DEV_HOOKS
            LauncherSettingsRootView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                pathTemplatesStore: pathTemplatesStore,
                cameraCatalogStore: cameraCatalogStore,
                navigationState: settingsNavigationState,
                screenshotDriver: screenshotDriver
            )
            #else
            LauncherSettingsRootView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                pathTemplatesStore: pathTemplatesStore,
                cameraCatalogStore: cameraCatalogStore,
                navigationState: settingsNavigationState
            )
            #endif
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
