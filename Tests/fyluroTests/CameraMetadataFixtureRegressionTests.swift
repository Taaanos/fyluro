import Foundation
import XCTest
@testable import FyluroCore

/// Verifies camera make/model extraction using the production
/// `AVFoundationVideoMetadataExtractor` across video fixtures under
/// `Tests/TestingDirs` (or `FYLURO_TESTING_FIXTURES`).
///
/// This is the project's standing regression tool for this area: rerun it
/// whenever adding a new vendor decoder to confirm zero regressions before
/// considering the change done.
final class CameraMetadataFixtureRegressionTests: XCTestCase {
    private struct ExpectedIdentity {
        let make: String?
        let model: String
    }

    private static let expectedIdentities: [String: ExpectedIdentity] = [
        "A001_06041206_C097.mov": ExpectedIdentity(make: nil, model: "Apple iPhone 15 Pro 13mm"),
        "IMG_0168.MOV": ExpectedIdentity(make: "Apple", model: "iPhone 12 mini"),
        "IMG_0245.MOV": ExpectedIdentity(make: "Apple", model: "iPhone 16"),
        "IMG_8249.MOV": ExpectedIdentity(make: "Apple", model: "iPhone 13 Pro"),
        "GX010645.MP4": ExpectedIdentity(make: "GoPro", model: "HERO10 Black"),
        "GX020024.MP4": ExpectedIdentity(make: "GoPro", model: "HERO10 Black"),
        "DJI_20240204134712_0013_D.MP4": ExpectedIdentity(make: "DJI", model: "DJI OsmoAction4"),
        "DJI_20260613062714_0010_D.MP4": ExpectedIdentity(make: "DJI", model: "DJI OsmoAction6"),
        "20240809_164400.mp4": ExpectedIdentity(make: "Samsung", model: "SM-A546B"),
        "VID_20231023_055225_00_645.insv": ExpectedIdentity(make: nil, model: "Insta360 ONE X2"),
        "DJI_20240126093104_0012_D.MP4": ExpectedIdentity(make: "DJI", model: "DJI OsmoPocket3"),
        "DJI_20260523115257_0565_D.MP4": ExpectedIdentity(make: "DJI", model: "DJI Mini4 Pro"),
        "20250824_C2864.MP4": ExpectedIdentity(make: "Sony", model: "ILCE-7CM2"),
        "20260618_C5262.MP4": ExpectedIdentity(make: "Sony", model: "ILCE-7CM2"),
    ]

    private static var fixturesRoot: URL {
        if let override = ProcessInfo.processInfo.environment["FYLURO_TESTING_FIXTURES"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: #filePath, isDirectory: false)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TestingDirs", isDirectory: true)
    }
    private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "insv"]

    func testNoRegressionsAcrossRealVideoFixtures() throws {
        let fixturesRoot = Self.fixturesRoot
        guard FileManager.default.fileExists(atPath: fixturesRoot.path) else {
            throw XCTSkip("Fixtures directory not present: \(fixturesRoot.path)")
        }

        let videoFiles = try Self.discoverVideoFiles(under: fixturesRoot)
        guard !videoFiles.isEmpty else {
            throw XCTSkip("No video fixtures found under \(fixturesRoot.path)")
        }

        let extractor = AVFoundationVideoMetadataExtractor()
        var failures: [String] = []
        var report: [String] = []
        var verifiedExpectedCount = 0

        for fileURL in videoFiles {
            let relativePath = fileURL.path.replacingOccurrences(of: fixturesRoot.path + "/", with: "")
            let metadata = extractor.extract(from: fileURL, fallbackMtime: Date())

            if let expected = Self.expectedIdentities[fileURL.lastPathComponent] {
                verifiedExpectedCount += 1
                if metadata.cameraMake != expected.make || metadata.cameraModel != expected.model {
                    failures.append(
                        "\(relativePath): expected (make=\(expected.make ?? "nil"), model='\(expected.model)'), "
                            + "got (make=\(metadata.cameraMake ?? "nil"), model='\(metadata.cameraModel ?? "nil")')"
                    )
                }
            }

            report.append(
                "\(relativePath): make=\(metadata.cameraMake ?? "nil"), model=\(metadata.cameraModel ?? "nil"), serial=\(metadata.cameraSerial ?? "nil")"
            )
        }

        if ProcessInfo.processInfo.environment["FYLURO_VERBOSE_TESTS"] == "1" {
            print(report.joined(separator: "\n"))
        }

        XCTAssertGreaterThan(verifiedExpectedCount, 0, "Expected at least one known video fixture under \(fixturesRoot.path)")
        let hasStandardCards = FileManager.default.fileExists(atPath: fixturesRoot.appendingPathComponent("SD_CARD1").path)
            && FileManager.default.fileExists(atPath: fixturesRoot.appendingPathComponent("SD_CARD2").path)
        if hasStandardCards {
            XCTAssertGreaterThanOrEqual(verifiedExpectedCount, Self.expectedIdentities.count)
        }
        XCTAssertTrue(failures.isEmpty, "Unexpected camera metadata:\n" + failures.joined(separator: "\n"))
    }

    private static func discoverVideoFiles(under fixturesRoot: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: fixturesRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            guard !url.path.contains("/E2E_EXISTING_HDD_"),
                  !url.path.contains("/FAIL_PATHS/")
            else { continue }
            if videoExtensions.contains(url.pathExtension.lowercased()) {
                results.append(url)
            }
        }
        return results.sorted { $0.path < $1.path }
    }
}
