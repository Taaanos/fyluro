import FyluroCore
import SwiftUI

struct LauncherSettingsRootView: View {
    @ObservedObject var pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    @ObservedObject var pathTemplatesStore: LauncherPathTemplatesStore
    @ObservedObject var cameraCatalogStore: LauncherCameraCatalogStore

    var body: some View {
        TabView {
            LauncherPathsSettingsView(
                pathSchemeSettingsStore: pathSchemeSettingsStore,
                pathTemplatesStore: pathTemplatesStore
            )
            .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsPane)
            .tabItem {
                Label("Paths", systemImage: "folder")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsTabPaths)
            }

            LauncherCameraLabelsSettingsView(store: cameraCatalogStore)
                .accessibilityIdentifier(LauncherAccessibilityID.settingsCameraLabelsPane)
                .tabItem {
                    Label("Camera Labels", systemImage: "camera")
                        .accessibilityIdentifier(LauncherAccessibilityID.settingsTabCameraLabels)
                }
        }
    }
}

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
