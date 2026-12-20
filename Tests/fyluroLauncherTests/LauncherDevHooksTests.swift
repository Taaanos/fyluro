import Foundation
import FyluroCore
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherDevHooksTests: XCTestCase {
    private func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.thanosam.fyluro.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (suiteName, defaults)
    }

    func testShowThroughputGraphUsesInjectedUserDefaultsSuite() {
        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let key = LauncherViewModel.showThroughputGraphDefaultsKey
        let standardBefore = UserDefaults.standard.object(forKey: key)

        let first = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .disabled
        )
        XCTAssertFalse(first.showThroughputGraph)

        first.showThroughputGraph = true
        XCTAssertTrue(suiteDefaults.bool(forKey: key))

        let reloaded = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .disabled
        )
        XCTAssertTrue(reloaded.showThroughputGraph)

        let standardAfter = UserDefaults.standard.object(forKey: key)
        XCTAssertEqual(standardBefore as? Bool, standardAfter as? Bool)
    }

    func testInjectedUserDefaultsIsolatesDestinationMemory() {
        let (suiteAName, suiteA) = makeIsolatedDefaults()
        let (suiteBName, suiteB) = makeIsolatedDefaults()
        defer {
            suiteA.removePersistentDomain(forName: suiteAName)
            suiteB.removePersistentDomain(forName: suiteBName)
        }

        let viewModelA = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteA,
            devHooksState: .disabled
        )
        viewModelA.destinationPath = "/tmp/fyluro-dest-a"

        XCTAssertEqual(LauncherDestinationMemory(userDefaults: suiteA).loadLastDestinationPath(), "/tmp/fyluro-dest-a")
        XCTAssertNil(LauncherDestinationMemory(userDefaults: suiteB).loadLastDestinationPath())
    }

    #if FYLURO_DEV_HOOKS
    func testParseEnvironmentReturnsDisabledWhenEmptyOrWhitespace() {
        XCTAssertEqual(LauncherDevHooks.parse(environment: [:]), .disabled)
        XCTAssertEqual(
            LauncherDevHooks.parse(environment: [
                "FYLURO_DEV_SOURCE": "   \n ",
                "FYLURO_DEV_DESTINATION": "",
                "FYLURO_DEV_DEFAULTS_SUITE": "\t",
                "FYLURO_DEV_STATE_LOG": " ",
            ]),
            .disabled
        )
    }

    func testParseEnvironmentExtractsAllFourHookKeys() {
        let parsed = LauncherDevHooks.parse(environment: [
            "FYLURO_DEV_SOURCE": "  /tmp/src  ",
            "FYLURO_DEV_DESTINATION": " /tmp/dst\n",
            "FYLURO_DEV_DEFAULTS_SUITE": " com.example.suite ",
            "FYLURO_DEV_STATE_LOG": " /tmp/state.ndjson ",
        ])

        XCTAssertEqual(
            parsed,
            .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: "/tmp/src",
                    destinationPath: "/tmp/dst",
                    defaultsSuiteName: "com.example.suite",
                    stateLogPath: "/tmp/state.ndjson"
                )
            )
        )
    }

    func testPrepareDefaultsOnLaunchAppliesDevHookPathsBeforeSuggestedDefaults() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dev-hooks-\(UUID().uuidString)", isDirectory: true)
        let hookSource = tempRoot.appendingPathComponent("hook-source", isDirectory: true)
        let hookDest = tempRoot.appendingPathComponent("hook-dest", isDirectory: true)
        let stubSource = tempRoot.appendingPathComponent("stub-source", isDirectory: true)
        let stubDest = tempRoot.appendingPathComponent("stub-dest", isDirectory: true)
        for dir in [hookSource, hookDest, stubSource, stubDest] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: stubSource.path),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: stubDest.path),
            userDefaults: suiteDefaults,
            devHooksState: .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: hookSource.path,
                    destinationPath: hookDest.path,
                    defaultsSuiteName: suiteName,
                    stateLogPath: nil
                )
            )
        )

        viewModel.prepareDefaultsOnLaunch()

        XCTAssertEqual(viewModel.sourcePath, hookSource.path)
        XCTAssertEqual(viewModel.destinationPath, hookDest.path)
        XCTAssertEqual(viewModel.uiState, .ready)
    }

    func testStateLogAppendsValidNDJSONEvents() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dev-log-\(UUID().uuidString)", isDirectory: true)
        let logURL = tempRoot.appendingPathComponent("logs/state.ndjson")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let (suiteName, suiteDefaults) = makeIsolatedDefaults()
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            userDefaults: suiteDefaults,
            devHooksState: .enabled(
                LauncherDevHooks.Configuration(
                    sourcePath: nil,
                    destinationPath: nil,
                    defaultsSuiteName: suiteName,
                    stateLogPath: logURL.path
                )
            )
        )

        viewModel.prepareDefaultsOnLaunch()
        viewModel.applyFilmMode(
            FilmModeOverride(
                year: 2026,
                month: 12,
                camera: "Leica M6",
                filmStock: "Portra 400",
                iso: 400,
                creator: nil,
                copyright: nil
            )
        )

        let contents = try String(contentsOf: logURL, encoding: .utf8)
        let lines = contents.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)

        let events = try lines.map { line -> [String: Any] in
            let data = Data(line.utf8)
            let object = try JSONSerialization.jsonObject(with: data)
            return try XCTUnwrap(object as? [String: Any])
        }

        XCTAssertEqual(events[0]["event"] as? String, "launch_prepared")
        XCTAssertEqual(events[0]["ui_state"] as? String, "idle")
        XCTAssertNotNil(events[0]["timestamp"] as? String)

        XCTAssertEqual(events[1]["event"] as? String, "film_mode")
        XCTAssertEqual(events[1]["state"] as? String, "enabled")
        XCTAssertNotNil(events[1]["timestamp"] as? String)
    }
    #else
    func testDevHooksRemainDisabledWithoutCompileFlag() {
        let state = LauncherDevHooks.current(environment: [
            "FYLURO_DEV_SOURCE": "/tmp/src",
            "FYLURO_DEV_DESTINATION": "/tmp/dst",
            "FYLURO_DEV_DEFAULTS_SUITE": "com.example.suite",
            "FYLURO_DEV_STATE_LOG": "/tmp/state.ndjson",
        ])

        XCTAssertEqual(state, .disabled)
        XCTAssertTrue(LauncherDevHooks.resolveUserDefaults(for: state) === UserDefaults.standard)
    }
    #endif
}
