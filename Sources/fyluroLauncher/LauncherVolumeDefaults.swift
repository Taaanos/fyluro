import Foundation
import FyluroEngine

protocol LauncherSourceDefaulting {
    func suggestedSourcePath() -> String?
}

struct LauncherSourceAutoPicker: LauncherSourceDefaulting {
    let inspector: MountedVolumeInspecting
    let isSandboxed: Bool

    init(
        inspector: MountedVolumeInspecting = MountedVolumeInspector(),
        isSandboxed: Bool = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    ) {
        self.inspector = inspector
        self.isSandboxed = isSandboxed
    }

    func suggestedSourcePath() -> String? {
        guard !isSandboxed else {
            return nil
        }

        return inspector.likelyCardVolumes().first?.path
    }
}

protocol LauncherDestinationDefaulting {
    func suggestedDestinationPath() -> String?
}

protocol LauncherDestinationRemembering {
    func loadLastDestinationPath() -> String?
    func saveLastDestinationPath(_ path: String)
}

struct LauncherDestinationMemory: LauncherDestinationRemembering {
    let userDefaults: UserDefaults
    let key: String

    init(
        userDefaults: UserDefaults = .standard,
        key: String = "fyluro.launcher.lastDestinationPath"
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    func loadLastDestinationPath() -> String? {
        guard let path = userDefaults.string(forKey: key)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else {
            return nil
        }

        return path
    }

    func saveLastDestinationPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            userDefaults.removeObject(forKey: key)
            return
        }

        userDefaults.set(trimmed, forKey: key)
    }
}


struct LauncherDestinationAutoPicker: LauncherDestinationDefaulting {
    let memory: LauncherDestinationRemembering
    let fallback: LauncherDestinationDefaulting?

    init(
        memory: LauncherDestinationRemembering = LauncherDestinationMemory(),
        fallback: LauncherDestinationDefaulting? = LauncherReceiptBasedDestinationDefault()
    ) {
        self.memory = memory
        self.fallback = fallback
    }

    func suggestedDestinationPath() -> String? {
        if let remembered = memory.loadLastDestinationPath() {
            return remembered
        }

        return fallback?.suggestedDestinationPath()
    }
}

struct LauncherReceiptBasedDestinationDefault: LauncherDestinationDefaulting {
    let inspector: MountedVolumeInspecting
    let fileManager: FileManager
    let isSandboxed: Bool

    init(
        inspector: MountedVolumeInspecting = MountedVolumeInspector(),
        fileManager: FileManager = .default,
        isSandboxed: Bool = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    ) {
        self.inspector = inspector
        self.fileManager = fileManager
        self.isSandboxed = isSandboxed
    }

    func suggestedDestinationPath() -> String? {
        guard !isSandboxed else {
            return nil
        }

        return ReceiptBasedDestinationLocator(fileManager: fileManager)
            .mostRecentDestinationPath(in: inspector.mountedVolumes())
    }
}

