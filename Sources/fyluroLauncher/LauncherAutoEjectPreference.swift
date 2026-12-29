import Foundation

enum LauncherAutoEjectMode: String, Equatable, Sendable {
    case disabled
    case afterVerifiedImport
}

protocol LauncherAutoEjectPreferring: Sendable {
    var mode: LauncherAutoEjectMode { get nonmutating set }
}

// UserDefaults is documented as thread-safe for concurrent reads and writes.
struct LauncherAutoEjectPreference: LauncherAutoEjectPreferring, @unchecked Sendable {
    static let defaultsKey = "fyluro.launcher.autoEject.afterVerifiedImport"

    private let userDefaults: UserDefaults
    private let key: String

    init(
        userDefaults: UserDefaults = .standard,
        key: String = LauncherAutoEjectPreference.defaultsKey
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    var mode: LauncherAutoEjectMode {
        get {
            userDefaults.bool(forKey: key) ? .afterVerifiedImport : .disabled
        }
        nonmutating set {
            switch newValue {
            case .disabled:
                userDefaults.set(false, forKey: key)
            case .afterVerifiedImport:
                userDefaults.set(true, forKey: key)
            }
        }
    }
}

@MainActor
final class LauncherAutoEjectStore: ObservableObject {
    @Published private(set) var mode: LauncherAutoEjectMode
    private let preference: any LauncherAutoEjectPreferring

    init(preference: any LauncherAutoEjectPreferring = LauncherAutoEjectPreference()) {
        self.preference = preference
        self.mode = preference.mode
    }

    var autoEjectEnabled: Bool {
        mode == .afterVerifiedImport
    }

    func setMode(_ newMode: LauncherAutoEjectMode) {
        preference.mode = newMode
        mode = newMode
    }

    func setAutoEjectAfterVerifiedImport(_ enabled: Bool) {
        setMode(enabled ? .afterVerifiedImport : .disabled)
    }

    func reload() {
        mode = preference.mode
    }
}
