import DiskArbitration
import Foundation
import XCTest
@testable import FyluroEngine

final class MountedVolumeInspectorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-mounted-volume-inspector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testLikelyCardVolumesRanksDCIMThenRemovableAndExcludesDiskImages() throws {
        let fm = FileManager.default
        let archive = tempRoot.appendingPathComponent("ARCHIVE", isDirectory: true)
        let cardRemovable = tempRoot.appendingPathComponent("Z_CARD", isDirectory: true)
        let cardNonRemovable = tempRoot.appendingPathComponent("B_CARD", isDirectory: true)
        let removableOnly = tempRoot.appendingPathComponent("A_USB", isDirectory: true)
        let diskImage = tempRoot.appendingPathComponent("APP_DMG", isDirectory: true)

        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        try fm.createDirectory(at: cardRemovable.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: cardNonRemovable.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: removableOnly, withIntermediateDirectories: true)
        try fm.createDirectory(at: diskImage.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)

        let removablePaths: Set<String> = [cardRemovable.path, removableOnly.path, diskImage.path]
        let diskImagePaths: Set<String> = [diskImage.path]

        let inspector = MountedVolumeInspector(
            volumesRoot: tempRoot,
            fileManager: fm,
            removableHintProvider: { removablePaths.contains($0.standardizedFileURL.path) },
            diskImageHintProvider: { diskImagePaths.contains($0.standardizedFileURL.path) }
        )

        XCTAssertEqual(inspector.mountedVolumes().map(\.path), [
            archive.path,
            removableOnly.path,
            cardNonRemovable.path,
            cardRemovable.path,
        ])
        XCTAssertEqual(inspector.likelyCardVolumes().map(\.path), [
            cardRemovable.path,
            cardNonRemovable.path,
            removableOnly.path,
        ])
    }

    func testIsDiskImageDescriptionIdentifiesDiskImagesAndAllowsPhysicalMedia() {
        XCTAssertTrue(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDeviceModelKey as String: "Apple disk image Media",
        ]))
        XCTAssertTrue(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDeviceProtocolKey as String: "Disk Image",
        ]))
        XCTAssertTrue(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionMediaPathKey as String: "IOService:/IOResources/IOHDIXController/IOHDIXHDDriveOutKernel@0",
        ]))
        XCTAssertTrue(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDevicePathKey as String: "IOService:/AppleDiskImageDevice@0",
        ]))

        XCTAssertFalse(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDeviceModelKey as String: "SDXC Card Reader",
            kDADiskDescriptionDeviceProtocolKey as String: "USB",
            kDADiskDescriptionMediaPathKey as String: "IOService:/AppleACPIPlatformExpert/IOUSBMassStorageDriver",
            kDADiskDescriptionDevicePathKey as String: "IOService:/AppleACPIPlatformExpert/AppleUSBHostPort",
        ]))
        XCTAssertFalse(MountedVolumeInspector.isDiskImageDescription([:]))
    }

    func testReceiptBasedDestinationLocatorSelectsMostRecentlyModifiedReceiptsDirectory() throws {
        let fm = FileManager.default
        let noReceipts = tempRoot.appendingPathComponent("NO_RECEIPTS", isDirectory: true)
        let older = tempRoot.appendingPathComponent("OLDER", isDirectory: true)
        let newer = tempRoot.appendingPathComponent("NEWER", isDirectory: true)
        let tieLater = tempRoot.appendingPathComponent("TIE_LATER", isDirectory: true)

        try fm.createDirectory(at: noReceipts, withIntermediateDirectories: true)
        try fm.createDirectory(at: older.appendingPathComponent("_ingest_receipts", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: newer.appendingPathComponent("_ingest_receipts", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: tieLater.appendingPathComponent("_ingest_receipts", isDirectory: true), withIntermediateDirectories: true)

        let earlierDate = Date(timeIntervalSince1970: 1_700_000_000)
        let laterDate = Date(timeIntervalSince1970: 1_700_100_000)
        try fm.setAttributes(
            [.modificationDate: earlierDate],
            ofItemAtPath: older.appendingPathComponent("_ingest_receipts", isDirectory: true).path
        )
        try fm.setAttributes(
            [.modificationDate: laterDate],
            ofItemAtPath: newer.appendingPathComponent("_ingest_receipts", isDirectory: true).path
        )
        try fm.setAttributes(
            [.modificationDate: laterDate],
            ofItemAtPath: tieLater.appendingPathComponent("_ingest_receipts", isDirectory: true).path
        )

        let locator = ReceiptBasedDestinationLocator(fileManager: fm)
        let volumes = [
            MountedVolume(path: noReceipts.path, hasDCIM: false, isRemovable: false),
            MountedVolume(path: older.path, hasDCIM: false, isRemovable: false),
            MountedVolume(path: newer.path, hasDCIM: false, isRemovable: false),
            MountedVolume(path: tieLater.path, hasDCIM: false, isRemovable: false),
        ]

        // Strict greater-than keeps the first volume seen at the max modification timestamp.
        XCTAssertEqual(locator.mostRecentDestinationPath(in: volumes), newer.path)
        XCTAssertNil(locator.mostRecentDestinationPath(in: [volumes[0]]))
    }
}
