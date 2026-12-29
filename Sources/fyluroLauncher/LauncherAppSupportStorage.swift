import Foundation

enum LauncherAppSupportFileLocation {
    private static var runningInTestProcess: Bool {
        NSClassFromString("XCTestCase") != nil
    }

    static func fileURL(
        environmentOverrideKey: String,
        devTempFilePrefix: String,
        testTempFilePrefix: String,
        fileName: String,
        fileExtension: String,
        environment: [String: String]? = nil,
        devHooksState: LauncherDevHooks.State = .disabled,
        fileManager: FileManager = .default
    ) -> URL {
        let resolvedEnvironment = environment ?? ProcessInfo.processInfo.environment

        if let override = resolvedEnvironment[environmentOverrideKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }

        if case let .enabled(configuration) = devHooksState,
           let suiteName = configuration.defaultsSuiteName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suiteName.isEmpty {
            return fileManager.temporaryDirectory
                .appendingPathComponent("\(devTempFilePrefix)-\(suiteName).\(fileExtension)", isDirectory: false)
        }

        // Keep unit and UI tests isolated from the developer's Application Support directory.
        // SwiftPM `swift test` does not always set XCTestConfigurationFilePath, so also detect
        // XCTestCase when reading the ambient process environment.
        let isolateForTests = resolvedEnvironment["XCTestConfigurationFilePath"] != nil
            || (environment == nil && runningInTestProcess)
        if isolateForTests {
            return fileManager.temporaryDirectory
                .appendingPathComponent("\(testTempFilePrefix)-\(ProcessInfo.processInfo.processIdentifier).\(fileExtension)", isDirectory: false)
        }

        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Fyluro", isDirectory: true)
            .appendingPathComponent("\(fileName).\(fileExtension)", isDirectory: false)
    }
}

enum CorruptFileBackup {
    static func moveAside(
        at fileURL: URL,
        now: () -> Date = Date.init,
        fileManager: FileManager = .default
    ) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now())

        let directory = fileURL.deletingLastPathComponent()
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let fileExtension = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"

        var destination = directory.appendingPathComponent("\(baseName).corrupt-\(stamp)\(fileExtension)")
        var counter = 1
        while fileManager.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(baseName).corrupt-\(stamp)-\(counter)\(fileExtension)")
            counter += 1
        }

        try fileManager.moveItem(at: fileURL, to: destination)
        return destination
    }

    static func writeAtomically(
        _ data: Data,
        to fileURL: URL,
        backingUpIfUnreadable isUnreadable: Bool,
        now: () -> Date = Date.init,
        fileManager: FileManager = .default
    ) throws -> URL? {
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var movedAsideURL: URL?
        if isUnreadable {
            movedAsideURL = try moveAside(at: fileURL, now: now, fileManager: fileManager)
        }

        try data.write(to: fileURL, options: .atomic)
        return movedAsideURL
    }
}

enum LauncherStoreFileHealth: Equatable, Sendable {
    case healthy
    case malformed(warning: String)
    case recovered(notice: String)

    var loadWarning: String? {
        if case let .malformed(warning) = self {
            return warning
        }
        return nil
    }

    var recoveryNotice: String? {
        if case let .recovered(notice) = self {
            return notice
        }
        return nil
    }
}
