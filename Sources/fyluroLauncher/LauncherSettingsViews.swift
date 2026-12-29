import FyluroCore
import SwiftUI

enum LauncherSettingsTab: Hashable, Sendable {
    case general
    case paths
    case cameraLabels
}

@MainActor
final class LauncherSettingsNavigationState: ObservableObject {
    @Published var selectedTab: LauncherSettingsTab = .general
}

struct LauncherSettingsRootView: View {
    @ObservedObject var autoEjectStore: LauncherAutoEjectStore
    @ObservedObject var pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    @ObservedObject var pathTemplatesStore: LauncherPathTemplatesStore
    @ObservedObject var cameraCatalogStore: LauncherCameraCatalogStore
    @ObservedObject var navigationState: LauncherSettingsNavigationState
    #if FYLURO_DEV_HOOKS
    @Environment(\.screenshotDriver) private var screenshotDriver
    #endif

    var body: some View {
        TabView(selection: $navigationState.selectedTab) {
            LauncherGeneralSettingsView(store: autoEjectStore)
                .accessibilityIdentifier(LauncherAccessibilityID.settingsGeneralPane)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                        .accessibilityIdentifier(LauncherAccessibilityID.settingsTabGeneral)
                }
                .tag(LauncherSettingsTab.general)

            LauncherPathsSettingsView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                pathTemplatesStore: pathTemplatesStore
            )
            .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsPane)
            .tabItem {
                Label("Paths", systemImage: "folder")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsTabPaths)
            }
            .tag(LauncherSettingsTab.paths)

            LauncherCameraLabelsSettingsView(store: cameraCatalogStore)
                .accessibilityIdentifier(LauncherAccessibilityID.settingsCameraLabelsPane)
                .tabItem {
                    Label("Camera Labels", systemImage: "camera")
                        .accessibilityIdentifier(LauncherAccessibilityID.settingsTabCameraLabels)
                }
                .tag(LauncherSettingsTab.cameraLabels)
        }
        #if FYLURO_DEV_HOOKS
        .background(
            LauncherScreenshotSettingsWindowAccessor { window in
                screenshotDriver?.registerSettingsWindow(window)
            }
        )
        #endif
    }
}

#if FYLURO_DEV_HOOKS
private struct LauncherScreenshotSettingsWindowAccessor: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onWindowAttached = onWindowAttached
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
        if let window = nsView.window {
            onWindowAttached(window)
        }
    }

    final class ObserverView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                return
            }
            onWindowAttached?(window)
        }
    }
}
#endif
