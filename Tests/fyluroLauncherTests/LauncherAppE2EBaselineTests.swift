import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FyluroCore
@testable import fyluroLauncher

extension LauncherAppE2ETests {
    func testAppE2EBaselineRerunImmutabilityTimestampsAndWriteAudit() throws {
        let tempRoot = try makeTempDirectory(prefix: "fyluro-launcher-app-e2e-baseline-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        for fixture in FixtureSource.all {
            let source = repoRoot.appendingPathComponent(fixture.relativePath, isDirectory: true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "Missing fixture \(fixture.label)")

            let sourceBefore = try fileManifest(root: source)
            let destination = tempRoot.appendingPathComponent("\(fixture.label)-dest", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

            let firstRun = try runLauncherImport(
                source: source,
                destination: destination,
                label: "\(fixture.label)-first-pass"
            )

            XCTAssertEqual(firstRun.viewModel.uiState, .success)
            XCTAssertFalse(firstRun.viewModel.receiptPath.isEmpty)
            assertReceiptLifecycle(firstRun.receiptEvents, label: "\(fixture.label)-first-pass")
            assertDestinationConstrainedWrites(summaryData: firstRun.summaryData, destination: destination, label: "\(fixture.label)-first-pass")
            try assertCommittedFileMtimePreservation(summaryData: firstRun.summaryData, label: "\(fixture.label)-first-pass")

            let rerun = try runLauncherImport(
                source: source,
                destination: destination,
                label: "\(fixture.label)-rerun"
            )

            XCTAssertEqual(rerun.viewModel.uiState, .success)
            XCTAssertTrue(rerun.viewModel.isIdempotentRerun, "\(fixture.label)-rerun should report idempotent rerun")
            let rerunTotals = totalsByOutcome(from: rerun.summaryData)
            XCTAssertEqual(intValue(rerunTotals["committed"]), 0, "\(fixture.label)-rerun should commit 0 files")
            XCTAssertGreaterThan(intValue(rerunTotals["duplicate_not_copied"]), 0, "\(fixture.label)-rerun should report duplicates")

            let sourceAfter = try fileManifest(root: source)
            XCTAssertEqual(sourceBefore, sourceAfter, "\(fixture.label) source fixture mutated")
        }
    }
}

@MainActor
final class LauncherAppE2EBaselineTests: XCTestCase {
    nonisolated override class func setUp() {
        super.setUp()
        setenv(
            CameraUserCatalogFileLocation.environmentOverrideKey,
            NSTemporaryDirectory() + "fyluro-no-catalog-\(UUID().uuidString).json",
            1
        )
    }

    func testAppE2ERejectsOverlappingPathsBeforeStart() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-launcher-overlap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let sourceDCIM = source.appendingPathComponent("DCIM", isDirectory: true)
        let nestedDestination = source.appendingPathComponent("dest", isDirectory: true)
        let siblingDestination = tempRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDCIM, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedDestination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDestination, withIntermediateDirectories: true)
        try writeTinyJPEG(to: sourceDCIM.appendingPathComponent("IMG_8236.JPG"))

        let pathSchemeStore = LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: StubLauncherPathSchemeRemembering(initialConfiguration: .default)
        )
        let viewModel = LauncherViewModel(
            sourceDefaulting: StubLauncherSourceDefaulting(path: nil),
            destinationRemembering: StubLauncherDestinationRemembering(initialPath: nil),
            destinationDefaulting: StubLauncherDestinationDefaulting(path: nil),
            pathSchemeSettingsStore: pathSchemeStore,
            sourceScanner: LauncherSharedSourceScanner(),
            finderOpening: StubLauncherFinderOpening(),
            workspaceNotificationCenter: NotificationCenter()
        )

        viewModel.sourcePath = source.path
        viewModel.destinationPath = source.path

        let expectedMessage = "Source and destination must be different folders, and neither can be inside the other."
        XCTAssertFalse(viewModel.canStart)
        XCTAssertEqual(viewModel.statusMessage, expectedMessage)

        viewModel.destinationPath = nestedDestination.path
        XCTAssertFalse(viewModel.canStart)
        XCTAssertEqual(viewModel.statusMessage, expectedMessage)

        viewModel.destinationPath = tempRoot.path
        XCTAssertFalse(viewModel.canStart)
        XCTAssertEqual(viewModel.statusMessage, expectedMessage)

        viewModel.destinationPath = siblingDestination.path
        XCTAssertTrue(waitUntil(timeout: 60) { viewModel.isImportReady })
        XCTAssertTrue(viewModel.canStart)
    }

    private func waitUntil(timeout: TimeInterval, pollInterval: TimeInterval = 0.02, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(pollInterval))
        }
        return condition()
    }

    private func writeTinyJPEG(to fileURL: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "LauncherAppE2EBaselineTests", code: 1)
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let image = context.makeImage() else {
            throw NSError(domain: "LauncherAppE2EBaselineTests", code: 2)
        }
        let properties: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 13 Pro",
            ],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2023:08:11 08:15:52",
            ],
        ]
        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "LauncherAppE2EBaselineTests", code: 3)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "LauncherAppE2EBaselineTests", code: 4)
        }
    }
}
