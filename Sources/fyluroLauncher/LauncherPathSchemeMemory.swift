import Foundation
import FyluroCore

struct LauncherPathSchemeConfiguration: Equatable, Sendable {
    var template: FolderTemplate

    static let `default` = LauncherPathSchemeConfiguration(
        template: ImportPathScheme.default.template
    )

    init(template: FolderTemplate) {
        self.template = template
    }

    init(
        chronologicalLayout: PathChronologicalLayout,
        includeCameraFolder: Bool,
        splitPhotoCompression: Bool
    ) {
        self.template = FolderTemplate.fromV1(
            chronologicalLayout: chronologicalLayout,
            includeCameraFolder: includeCameraFolder,
            splitPhotoCompression: splitPhotoCompression
        )
    }

    var chronologicalLayout: PathChronologicalLayout {
        template.v1Components?.chronologicalLayout ?? .yearYearMonthCompact
    }

    var includeCameraFolder: Bool {
        template.usesCameraModel
    }

    var splitPhotoCompression: Bool {
        template.usesRawSplit
    }

    var corePathScheme: ImportPathScheme {
        ImportPathScheme(template: template)
    }
}

protocol LauncherPathSchemeRemembering {
    func loadAppliedPathScheme() -> LauncherPathSchemeConfiguration
    func saveAppliedPathScheme(_ configuration: LauncherPathSchemeConfiguration)
}

struct LauncherPathSchemeMemory: LauncherPathSchemeRemembering {
    let userDefaults: UserDefaults
    let templateKey: String
    let chronologicalKey: String
    let includeCameraKey: String
    let splitPhotoCompressionKey: String

    init(
        userDefaults: UserDefaults = .standard,
        templateKey: String = "fyluro.launcher.pathScheme.template",
        chronologicalKey: String = "fyluro.launcher.pathScheme.chronologicalLayout",
        includeCameraKey: String = "fyluro.launcher.pathScheme.includeCameraFolder",
        splitPhotoCompressionKey: String = "fyluro.launcher.pathScheme.splitPhotoCompression"
    ) {
        self.userDefaults = userDefaults
        self.templateKey = templateKey
        self.chronologicalKey = chronologicalKey
        self.includeCameraKey = includeCameraKey
        self.splitPhotoCompressionKey = splitPhotoCompressionKey
    }

    func loadAppliedPathScheme() -> LauncherPathSchemeConfiguration {
        if let rawTemplate = userDefaults.string(forKey: templateKey),
           let parsed = try? FolderTemplate(canonicalString: rawTemplate) {
            return LauncherPathSchemeConfiguration(template: parsed)
        }

        let hasLegacyValue =
            userDefaults.object(forKey: chronologicalKey) != nil
            || userDefaults.object(forKey: includeCameraKey) != nil
            || userDefaults.object(forKey: splitPhotoCompressionKey) != nil

        let chronologicalLayout: PathChronologicalLayout
        if let rawValue = userDefaults.string(forKey: chronologicalKey),
           let parsed = PathChronologicalLayout.parseCLIValue(rawValue) {
            chronologicalLayout = parsed
        } else {
            chronologicalLayout = .yearYearMonthCompact
        }

        let includeCameraFolder = userDefaults.object(forKey: includeCameraKey) == nil
            ? true
            : userDefaults.bool(forKey: includeCameraKey)
        let splitPhotoCompression = userDefaults.object(forKey: splitPhotoCompressionKey) == nil
            ? false
            : userDefaults.bool(forKey: splitPhotoCompressionKey)

        let migrated = FolderTemplate.fromV1(
            chronologicalLayout: chronologicalLayout,
            includeCameraFolder: includeCameraFolder,
            splitPhotoCompression: splitPhotoCompression
        )

        if hasLegacyValue {
            userDefaults.set(migrated.canonicalString, forKey: templateKey)
        }

        return LauncherPathSchemeConfiguration(template: migrated)
    }

    func saveAppliedPathScheme(_ configuration: LauncherPathSchemeConfiguration) {
        userDefaults.set(configuration.template.canonicalString, forKey: templateKey)
        if let v1 = configuration.template.v1Components {
            userDefaults.set(v1.chronologicalLayout.rawValue, forKey: chronologicalKey)
            userDefaults.set(v1.includeCameraFolder, forKey: includeCameraKey)
            userDefaults.set(v1.splitPhotoCompression, forKey: splitPhotoCompressionKey)
        }
    }
}
