import XCTest
@testable import fyluroLauncher
@testable import FyluroCore

struct StubLauncherSourceDefaulting: LauncherSourceDefaulting {
    let path: String?

    func suggestedSourcePath() -> String? {
        path
    }
}

struct StubLauncherDestinationDefaulting: LauncherDestinationDefaulting {
    let path: String?

    func suggestedDestinationPath() -> String? {
        path
    }
}

final class StubLauncherDestinationRemembering: LauncherDestinationRemembering {
    private let initialPath: String?
    private(set) var savedPaths: [String] = []

    init(initialPath: String?) {
        self.initialPath = initialPath
    }

    func loadLastDestinationPath() -> String? {
        initialPath
    }

    func saveLastDestinationPath(_ path: String) {
        savedPaths.append(path)
    }
}

final class StubLauncherPathSchemeRemembering: LauncherPathSchemeRemembering {
    private let initialConfiguration: LauncherPathSchemeConfiguration
    private(set) var savedConfigurations: [LauncherPathSchemeConfiguration] = []

    init(initialConfiguration: LauncherPathSchemeConfiguration) {
        self.initialConfiguration = initialConfiguration
    }

    func loadAppliedPathScheme() -> LauncherPathSchemeConfiguration {
        savedConfigurations.last ?? initialConfiguration
    }

    func saveAppliedPathScheme(_ configuration: LauncherPathSchemeConfiguration) {
        savedConfigurations.append(configuration)
    }
}

final class StubLauncherPathTemplatesRemembering: LauncherPathTemplatesRemembering {
    private let initialResult: LauncherPathTemplatesLoadResult
    private(set) var savedTemplates: [[SavedPathTemplate]] = []

    init(initialResult: LauncherPathTemplatesLoadResult = .missing) {
        self.initialResult = initialResult
    }

    func load() -> LauncherPathTemplatesLoadResult {
        if let latest = savedTemplates.last {
            return .loaded(latest)
        }
        return initialResult
    }

    func save(_ templates: [SavedPathTemplate]) throws -> URL? {
        savedTemplates.append(templates)
        return nil
    }
}

final class StubLauncherFinderOpening: LauncherFinderOpening {
    private(set) var revealedURLs: [[URL]] = []
    private(set) var openedDirectories: [String] = []

    func reveal(_ urls: [URL]) {
        revealedURLs.append(urls)
    }

    @discardableResult
    func openDirectory(_ url: URL) -> Bool {
        openedDirectories.append(url.path)
        return true
    }
}

final class StubCameraLabelsPreference: LauncherCameraLabelsPreferring, @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Bool

    init(isEnabled: Bool = false) {
        self.storedValue = isEnabled
    }

    var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedValue
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storedValue = newValue
        }
    }
}

final class StubCameraCatalogRemembering: LauncherCameraCatalogRemembering {
    var result: CameraUserCatalogLoadResult
    var movedAsideURL: URL?

    init(_ result: CameraUserCatalogLoadResult = .missing) {
        self.result = result
    }

    func load() -> CameraUserCatalogLoadResult {
        result
    }

    func save(_ entries: [String: String]) throws -> URL? {
        result = .loaded(entries)
        return movedAsideURL
    }
}

struct IsolatedLauncherViewModel {
    let viewModel: LauncherViewModel
    let defaults: UserDefaults
    let suiteName: String

    func cleanupDefaults() {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
func makeIsolatedLauncherViewModel(
    suitePrefix: String = "fyluro-launcher-tests",
    pathSchemeStore: LauncherPathSchemeSettingsStore? = nil,
    hasPreparedLaunchDefaults: Bool = true
) -> IsolatedLauncherViewModel {
    let suiteName = "\(suitePrefix)-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    let resolvedPathSchemeStore = pathSchemeStore ?? LauncherPathSchemeSettingsStore(
        pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
    )
    let viewModel = LauncherViewModel(
        sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
        destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
        destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
        pathSchemeSettingsStore: resolvedPathSchemeStore,
        filmModeRemembering: LauncherFilmModeMemory(userDefaults: defaults),
        cameraLabelsPreference: StubCameraLabelsPreference(isEnabled: false),
        finderOpening: StubLauncherFinderOpening(),
        userDefaults: defaults,
        devHooksState: .disabled,
        workspaceNotificationCenter: NotificationCenter()
    )
    viewModel.hasPreparedLaunchDefaults = hasPreparedLaunchDefaults
    return IsolatedLauncherViewModel(viewModel: viewModel, defaults: defaults, suiteName: suiteName)
}

func waitUntil(
    timeout: TimeInterval,
    pollInterval: TimeInterval = 0.02,
    _ condition: () -> Bool,
    _ message: String? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(pollInterval))
    }
    if let message {
        XCTFail(message, file: file, line: line)
    }
    return condition()
}

@MainActor
func waitUntilMain(
    timeout: TimeInterval = 5.0,
    pollIntervalNanoseconds: UInt64 = 25_000_000,
    _ predicate: @escaping () -> Bool,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !predicate() && Date() < deadline {
        try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
    }
    XCTAssertTrue(predicate(), "Timed out waiting for condition after \(timeout)s", file: file, line: line)
}

func waitUntilAsync(
    timeout: TimeInterval,
    pollIntervalNanoseconds: UInt64 = 10_000_000,
    _ predicate: @Sendable () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if predicate() {
            return true
        }
        try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
    }
    return predicate()
}
