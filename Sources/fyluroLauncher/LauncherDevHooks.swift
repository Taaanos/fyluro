import Foundation

enum LauncherDevHooks {
    enum ScreenshotPreset: String, Equatable, Sendable {
        case all
        case site
    }

    enum ScreenshotAppearance: String, Equatable, Sendable {
        case dark
        case light
        case both
    }

    struct ScreenshotConfiguration: Equatable, Sendable {
        let outputDirectory: String
        let preset: ScreenshotPreset
        let appearance: ScreenshotAppearance
        let filterNames: [String]
    }

    struct Configuration: Equatable, Sendable {
        let sourcePath: String?
        let destinationPath: String?
        let defaultsSuiteName: String?
        let stateLogPath: String?
        let screenshots: ScreenshotConfiguration?

        init(
            sourcePath: String?,
            destinationPath: String?,
            defaultsSuiteName: String?,
            stateLogPath: String?,
            screenshots: ScreenshotConfiguration? = nil
        ) {
            self.sourcePath = sourcePath
            self.destinationPath = destinationPath
            self.defaultsSuiteName = defaultsSuiteName
            self.stateLogPath = stateLogPath
            self.screenshots = screenshots
        }
    }

    enum State: Equatable, Sendable {
        case disabled
        case enabled(Configuration)

        var configuration: Configuration? {
            switch self {
            case .disabled:
                return nil
            case .enabled(let configuration):
                return configuration
            }
        }
    }

    #if FYLURO_DEV_HOOKS
    private static let sourceKey = "FYLURO_DEV_SOURCE"
    private static let destinationKey = "FYLURO_DEV_DESTINATION"
    private static let defaultsSuiteKey = "FYLURO_DEV_DEFAULTS_SUITE"
    private static let stateLogKey = "FYLURO_DEV_STATE_LOG"
    private static let screenshotsDirKey = "FYLURO_DEV_SCREENSHOTS_DIR"
    private static let screenshotsPresetKey = "FYLURO_DEV_SCREENSHOTS_PRESET"
    private static let screenshotsAppearanceKey = "FYLURO_DEV_SCREENSHOTS_APPEARANCE"
    private static let screenshotsShotsKey = "FYLURO_DEV_SCREENSHOTS_SHOTS"

    static func parse(environment: [String: String]) -> State {
        let sourcePath = normalizedValue(for: sourceKey, in: environment)
        let destinationPath = normalizedValue(for: destinationKey, in: environment)
        let defaultsSuiteName = normalizedValue(for: defaultsSuiteKey, in: environment)
        let stateLogPath = normalizedValue(for: stateLogKey, in: environment)
        let screenshots = parseScreenshotConfiguration(in: environment)

        if sourcePath == nil,
           destinationPath == nil,
           defaultsSuiteName == nil,
           stateLogPath == nil,
           screenshots == nil {
            return .disabled
        }

        return .enabled(
            Configuration(
                sourcePath: sourcePath,
                destinationPath: destinationPath,
                defaultsSuiteName: defaultsSuiteName,
                stateLogPath: stateLogPath,
                screenshots: screenshots
            )
        )
    }

    private static func parseScreenshotConfiguration(in environment: [String: String]) -> ScreenshotConfiguration? {
        guard let outputDirectory = normalizedValue(for: screenshotsDirKey, in: environment) else {
            return nil
        }

        let rawPreset = normalizedValue(for: screenshotsPresetKey, in: environment)?.lowercased()
        let preset = rawPreset.flatMap(ScreenshotPreset.init(rawValue:)) ?? .all

        let rawAppearance = normalizedValue(for: screenshotsAppearanceKey, in: environment)?.lowercased()
        let appearance = rawAppearance.flatMap(ScreenshotAppearance.init(rawValue:)) ?? .dark

        let filterNames: [String]
        if let rawShots = normalizedValue(for: screenshotsShotsKey, in: environment) {
            filterNames = rawShots
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        } else {
            filterNames = []
        }

        return ScreenshotConfiguration(
            outputDirectory: outputDirectory,
            preset: preset,
            appearance: appearance,
            filterNames: filterNames
        )
    }

    static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> State {
        parse(environment: environment)
    }

    static func resolveUserDefaults(for state: State) -> UserDefaults {
        switch state {
        case .disabled:
            return .standard
        case .enabled(let configuration):
            guard let suiteName = configuration.defaultsSuiteName,
                  let suiteDefaults = UserDefaults(suiteName: suiteName) else {
                return .standard
            }
            return suiteDefaults
        }
    }

    static func appendStateLog(event: String, fields: [String: String] = [:], state: State) {
        let logPath: String
        switch state {
        case .disabled:
            return
        case .enabled(let configuration):
            guard let configuredPath = configuration.stateLogPath else {
                return
            }
            logPath = configuredPath
        }

        var payload = fields
        payload["event"] = event
        payload["timestamp"] = ISO8601DateFormatter().string(from: Date())

        guard var data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return
        }
        data.append(0x0A)

        let logURL = URL(fileURLWithPath: logPath)
        let fileManager = FileManager.default
        let parentDirectory = logURL.deletingLastPathComponent()

        do {
            try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: logURL.path) {
                fileManager.createFile(atPath: logURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logURL)
            defer {
                try? handle.close()
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Dev state logging is best-effort and must never block or fail app behavior.
            return
        }
    }

    private static func normalizedValue(for key: String, in environment: [String: String]) -> String? {
        guard let rawValue = environment[key] else {
            return nil
        }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    #else
    static func current(environment _: [String: String] = [:]) -> State {
        .disabled
    }

    static func resolveUserDefaults(for _: State) -> UserDefaults {
        .standard
    }

    static func appendStateLog(event _: String, fields _: [String: String] = [:], state _: State) {}
    #endif
}
