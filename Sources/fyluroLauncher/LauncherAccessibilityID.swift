import Foundation
import FyluroCore

enum LauncherAccessibilityID {
    // Setup
    static let setupChooseSource = "fyluro.setup.chooseSource"
    static let setupChooseDestination = "fyluro.setup.chooseDestination"
    static let setupImportAnyway = "fyluro.setup.importAnyway"
    static let setupUseArchivePathScheme = "fyluro.setup.useArchivePathScheme"
    static let setupKeepSettingsPathScheme = "fyluro.setup.keepSettingsPathScheme"
    static let setupResetPathSchemeChoice = "fyluro.setup.resetPathSchemeChoice"
    static let setupContinueUnreadableReceipts = "fyluro.setup.continueUnreadableReceipts"
    static let setupFilmModeDayNotice = "fyluro.setup.filmModeDayNotice"
    static let setupPlannedFolderTreeToggle = "fyluro.setup.plannedFolderTreeToggle"
    static let setupFilmModeOpen = "fyluro.setup.filmModeOpen"
    static let setupFilmModeEdit = "fyluro.setup.filmModeEdit"
    static let setupFilmModeTurnOff = "fyluro.setup.filmModeTurnOff"
    static let setupImport = "fyluro.setup.import"

    // Film Mode sheet
    static let filmModeMonth = "fyluro.filmMode.month"
    static let filmModeYear = "fyluro.filmMode.year"
    static let filmModeCamera = "fyluro.filmMode.camera"
    static let filmModeRecentCameras = "fyluro.filmMode.recentCameras"
    static let filmModeLens = "fyluro.filmMode.lens"
    static let filmModeFilmStock = "fyluro.filmMode.filmStock"
    static let filmModeISO = "fyluro.filmMode.iso"
    static let filmModeShotAtISO = "fyluro.filmMode.shotAtISO"
    static let filmModeDevelopmentNotes = "fyluro.filmMode.developmentNotes"
    static let filmModeScannerSetup = "fyluro.filmMode.scannerSetup"
    static let filmModeCreator = "fyluro.filmMode.creator"
    static let filmModeCopyright = "fyluro.filmMode.copyright"
    static let filmModeCancel = "fyluro.filmMode.cancel"
    static let filmModeApply = "fyluro.filmMode.apply"

    // Importing and shared route/activity
    static let importingProgress = "fyluro.importing.progress"
    static let importingStop = "fyluro.importing.stop"
    static let activityToggle = "fyluro.activity.toggle"
    static let routeOpenSource = "fyluro.route.openSource"

    // Complete
    static let completeShowReceipt = "fyluro.complete.showReceipt"
    static let completeShowInFinder = "fyluro.complete.showInFinder"
    static let completeImportAnotherCard = "fyluro.complete.importAnotherCard"
    static let completeEjectCard = "fyluro.complete.ejectCard"
    static let completeRetryEject = "fyluro.complete.retryEject"
    static let completeEjectedNotice = "fyluro.complete.ejectedNotice"
    static let completeEjectFailureNotice = "fyluro.complete.ejectFailureNotice"

    // Failure
    static let failureShowStaging = "fyluro.failure.showStaging"
    static let failureShowReceipt = "fyluro.failure.showReceipt"
    static let failureShowDestination = "fyluro.failure.showDestination"
    static let failureImportAnotherCard = "fyluro.failure.importAnotherCard"
    static let failureBackToSetup = "fyluro.failure.backToSetup"

    // Settings
    static let settingsTabGeneral = "fyluro.settings.tab.general"
    static let settingsTabPaths = "fyluro.settings.tab.paths"
    static let settingsTabCameraLabels = "fyluro.settings.tab.cameraLabels"
    static let settingsGeneralPane = "fyluro.settings.general.pane"
    static let settingsGeneralAutoEject = "fyluro.settings.general.autoEject"
    static let settingsPathsPane = "fyluro.settings.paths.pane"
    static let settingsPathsPresetPicker = "fyluro.settings.paths.presetPicker"
    static let settingsPathsAddSegment = "fyluro.settings.paths.addSegment"
    static let settingsPathsSeparatorPicker = "fyluro.settings.paths.separatorPicker"
    static let settingsPathsQuickYearMonth = "fyluro.settings.paths.quickYearMonth"
    static let settingsPathsQuickYearMonthDay = "fyluro.settings.paths.quickYearMonthDay"
    static let settingsPathsTokenPrefix = "fyluro.settings.paths.token."
    static let settingsPathsCustomName = "fyluro.settings.paths.customName"
    static let settingsPathsSaveCustom = "fyluro.settings.paths.saveCustom"
    static let settingsPathsUpdateCustom = "fyluro.settings.paths.updateCustom"
    static let settingsPathsDuplicate = "fyluro.settings.paths.duplicate"
    static let settingsPathsImport = "fyluro.settings.paths.import"
    static let settingsPathsExport = "fyluro.settings.paths.export"
    static let settingsPathsReset = "fyluro.settings.paths.reset"
    static let settingsPathsApply = "fyluro.settings.paths.apply"

    static func settingsPathsToken(_ token: FolderTemplateToken) -> String {
        "\(settingsPathsTokenPrefix)\(token.rawValue)"
    }

    static let settingsCameraLabelsPane = "fyluro.settings.cameraLabels.pane"
    static let settingsCameraLabelsEnabled = "fyluro.settings.cameraLabels.enabled"
    static let settingsCameraLabelsNewCode = "fyluro.settings.cameraLabels.newCode"
    static let settingsCameraLabelsNewName = "fyluro.settings.cameraLabels.newName"
    static let settingsCameraLabelsAdd = "fyluro.settings.cameraLabels.add"
}
