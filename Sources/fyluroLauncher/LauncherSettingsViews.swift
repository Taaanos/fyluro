import FyluroCore
import SwiftUI

enum LauncherSettingsTab: Hashable, Sendable {
    case paths
    case cameraLabels
}

@MainActor
final class LauncherSettingsNavigationState: ObservableObject {
    @Published var selectedTab: LauncherSettingsTab = .paths
}

struct LauncherSettingsRootView: View {
    @ObservedObject var pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    @ObservedObject var pathTemplatesStore: LauncherPathTemplatesStore
    @ObservedObject var cameraCatalogStore: LauncherCameraCatalogStore
    @ObservedObject var navigationState: LauncherSettingsNavigationState
    #if FYLURO_DEV_HOOKS
    let screenshotDriver: LauncherScreenshotDriver?
    #endif

    #if FYLURO_DEV_HOOKS
    init(
        pathSchemeSettingsStore: LauncherPathSchemeSettingsStore,
        pathTemplatesStore: LauncherPathTemplatesStore,
        cameraCatalogStore: LauncherCameraCatalogStore,
        navigationState: LauncherSettingsNavigationState,
        screenshotDriver: LauncherScreenshotDriver? = nil
    ) {
        self.pathSchemeSettingsStore = pathSchemeSettingsStore
        self.pathTemplatesStore = pathTemplatesStore
        self.cameraCatalogStore = cameraCatalogStore
        self.navigationState = navigationState
        self.screenshotDriver = screenshotDriver
    }
    #else
    init(
        pathSchemeSettingsStore: LauncherPathSchemeSettingsStore,
        pathTemplatesStore: LauncherPathTemplatesStore,
        cameraCatalogStore: LauncherCameraCatalogStore,
        navigationState: LauncherSettingsNavigationState
    ) {
        self.pathSchemeSettingsStore = pathSchemeSettingsStore
        self.pathTemplatesStore = pathTemplatesStore
        self.cameraCatalogStore = cameraCatalogStore
        self.navigationState = navigationState
    }
    #endif

    var body: some View {
        TabView(selection: $navigationState.selectedTab) {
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

/// The note under a settings group. The style is set here, not left to the Form footer,
/// because the footer rendered with trailing line alignment and body-size primary text.
struct SettingsFootnote: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
