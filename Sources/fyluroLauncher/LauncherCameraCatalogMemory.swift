import Foundation
import FyluroCore

enum LauncherCameraCatalogFileLocation {
    static func fileURL(
        environment: [String: String]? = nil,
        devHooksState: LauncherDevHooks.State = .disabled,
        fileManager: FileManager = .default
    ) -> URL {
        return LauncherAppSupportFileLocation.fileURL(
            environmentOverrideKey: CameraUserCatalogFileLocation.environmentOverrideKey,
            devTempFilePrefix: "fyluro-dev-camera-catalog",
            testTempFilePrefix: "fyluro-test-camera-catalog",
            fileName: "CameraCatalog",
            fileExtension: "json",
            environment: environment,
            devHooksState: devHooksState,
            fileManager: fileManager
        )
    }
}

protocol LauncherCameraCatalogRemembering {
    func load() -> CameraUserCatalogLoadResult

    /// Returns the URL an unreadable existing file was moved to before the
    /// write, if there was one. Never overwrites an unreadable file in place.
    func save(_ entries: [String: String]) throws -> URL?
}

struct LauncherCameraCatalogFileStore: LauncherCameraCatalogRemembering {
    let fileURL: URL
    private let now: () -> Date

    init(
        fileURL: URL = LauncherCameraCatalogFileLocation.fileURL(),
        now: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.now = now
    }

    func load() -> CameraUserCatalogLoadResult {
        CameraUserCatalogReader(fileURL: fileURL).load()
    }

    func save(_ entries: [String: String]) throws -> URL? {
        let isUnreadable: Bool
        if case .malformed = load() {
            isUnreadable = true
        } else {
            isUnreadable = false
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        return try CorruptFileBackup.writeAtomically(
            data,
            to: fileURL,
            backingUpIfUnreadable: isUnreadable,
            now: now
        )
    }
}
