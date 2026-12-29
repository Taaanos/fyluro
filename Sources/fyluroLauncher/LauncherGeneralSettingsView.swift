import SwiftUI

struct LauncherGeneralSettingsView: View {
    @ObservedObject var store: LauncherAutoEjectStore

    private static let paneHeight: CGFloat = 170

    private var autoEjectBinding: Binding<Bool> {
        Binding(
            get: { store.autoEjectEnabled },
            set: { store.setAutoEjectAfterVerifiedImport($0) }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("Eject card automatically after verified import", isOn: autoEjectBinding)
                    .accessibilityLabel("Eject card automatically after verified import")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsGeneralAutoEject)
            } header: {
                Text("After Import")
            } footer: {
                FormFootnote("Unmounts removable external volumes only after a verified import with no errors. Never forces an unmount.")
            }
        }
        .formStyle(.grouped)
        .frame(width: LauncherSettingsWindowMetrics.width, height: Self.paneHeight)
        .onAppear { store.reload() }
    }
}
