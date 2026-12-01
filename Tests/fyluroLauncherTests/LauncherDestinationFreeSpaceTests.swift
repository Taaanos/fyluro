import Foundation
import XCTest
@testable import fyluroLauncher

@MainActor
final class LauncherDestinationFreeSpaceTests: XCTestCase {
    func testValidDestinationShowsFreeSpaceWhenSourceIsEmptyAndClearsWhenDestinationCleared() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fyluro-dest-space-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "LauncherDestinationFreeSpaceTests.\(UUID().uuidString)"
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: LauncherDestinationMemory(userDefaults: isolatedDefaults),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: LauncherPathSchemeSettingsStore(
                pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: isolatedDefaults)
            ),
            filmModeRemembering: LauncherFilmModeMemory(userDefaults: isolatedDefaults),
            cameraLabelsPreference: LauncherCameraLabelsPreference(userDefaults: isolatedDefaults),
            bookmarkStore: LauncherSecurityScopedBookmarkStore(userDefaults: isolatedDefaults),
            workspaceNotificationCenter: NotificationCenter()
        )
        XCTAssertTrue(viewModel.sourcePath.isEmpty)
        XCTAssertNil(viewModel.destinationFreeSpaceRowText)

        viewModel.destinationPath = tempDir.path

        let deadline = Date().addingTimeInterval(2.0)
        while viewModel.destinationFreeSpaceRowText == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let freeSpaceText = try XCTUnwrap(viewModel.destinationFreeSpaceRowText)
        XCTAssertTrue(freeSpaceText.hasSuffix(" free"), "Expected free space suffix, got: \(freeSpaceText)")
        XCTAssertNotEqual(freeSpaceText, "Zero KB free")
        if case .sufficient(let availableBytes) = viewModel.destinationSpaceCheck {
            XCTAssertGreaterThan(availableBytes, 0)
        } else {
            XCTFail("Expected .sufficient destinationSpaceCheck, got: \(String(describing: viewModel.destinationSpaceCheck))")
        }
        XCTAssertFalse(viewModel.isDestinationSpaceBlocking)
        XCTAssertNil(viewModel.destinationSpaceWarningText)

        viewModel.destinationPath = ""
        XCTAssertNil(viewModel.destinationFreeSpaceRowText)
    }
}
