import DiskArbitration
import FyluroEngine
import XCTest
@testable import fyluroLauncher
@testable import FyluroCore

final class LauncherCoreVolumeLocatorTests: XCTestCase {
    func testVolumeInspectorRanksLikelyCardsByDCIMThenRemovableHint() throws {
        let fileManager = FileManager.default
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-launcher-volumes-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempRoot) }

        let archive = tempRoot.appendingPathComponent("ARCHIVE", isDirectory: true)
        let camera = tempRoot.appendingPathComponent("Z_CAMERA_CARD", isDirectory: true)
        let removable = tempRoot.appendingPathComponent("A_USB_MEDIA", isDirectory: true)

        try fileManager.createDirectory(at: archive, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: camera.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: removable, withIntermediateDirectories: true)

        let removablePaths = Set([removable.path])
        let inspector = MountedVolumeInspector(
            volumesRoot: tempRoot,
            fileManager: fileManager,
            removableHintProvider: { removablePaths.contains($0.standardizedFileURL.path) }
        )

        XCTAssertEqual(inspector.likelyCardVolumes().map(\.path), [
            camera.path,
            removable.path,
        ])
    }

    func testDestinationAutoPickerUsesMostRecentReceiptsDirectory() throws {
        let fileManager = FileManager.default
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-launcher-destination-autopick-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempRoot) }

        let older = tempRoot.appendingPathComponent("ARCHIVE_B", isDirectory: true)
        let newer = tempRoot.appendingPathComponent("ARCHIVE_A", isDirectory: true)
        try fileManager.createDirectory(at: older.appendingPathComponent("_ingest_receipts", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: newer.appendingPathComponent("_ingest_receipts", isDirectory: true), withIntermediateDirectories: true)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_100_000)
        try fileManager.setAttributes(
            [.modificationDate: olderDate],
            ofItemAtPath: older.appendingPathComponent("_ingest_receipts", isDirectory: true).path
        )
        try fileManager.setAttributes(
            [.modificationDate: newerDate],
            ofItemAtPath: newer.appendingPathComponent("_ingest_receipts", isDirectory: true).path
        )

        let picker = LauncherReceiptBasedDestinationDefault(
            inspector: MountedVolumeInspector(
                volumesRoot: tempRoot,
                fileManager: fileManager,
                removableHintProvider: { _ in false }
            ),
            fileManager: fileManager
        )

        XCTAssertEqual(picker.suggestedDestinationPath(), newer.path)
    }

    func testVolumeInspectorExcludesDiskImageVolumes() throws {
        let fileManager = FileManager.default
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro-launcher-dmg-filter-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempRoot) }

        let dmgInstaller = tempRoot.appendingPathComponent("APP_INSTALLER", isDirectory: true)
        let realCard = tempRoot.appendingPathComponent("CAMERA_CARD", isDirectory: true)

        try fileManager.createDirectory(at: dmgInstaller.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: realCard.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)

        let dmgPaths = Set([dmgInstaller.path])
        let inspector = MountedVolumeInspector(
            volumesRoot: tempRoot,
            fileManager: fileManager,
            removableHintProvider: { _ in true },
            diskImageHintProvider: { dmgPaths.contains($0.standardizedFileURL.path) }
        )

        XCTAssertEqual(inspector.mountedVolumes().map(\.path), [realCard.path])
        XCTAssertEqual(inspector.likelyCardVolumes().map(\.path), [realCard.path])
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
            kDADiskDescriptionMediaPathKey as String: "IOService:/AppleDiskImageDevice@0",
        ]))
        XCTAssertTrue(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDevicePathKey as String: "IOService:/IOResources/IOHDIXController",
        ]))
        XCTAssertTrue(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDevicePathKey as String: "IOService:/AppleDiskImage",
        ]))

        XCTAssertFalse(MountedVolumeInspector.isDiskImageDescription([
            kDADiskDescriptionDeviceModelKey as String: "SDXC Card Reader",
            kDADiskDescriptionDeviceProtocolKey as String: "USB",
            kDADiskDescriptionMediaPathKey as String: "IOService:/AppleACPIPlatformExpert/IOUSBMassStorageDriver",
            kDADiskDescriptionDevicePathKey as String: "IOService:/AppleACPIPlatformExpert/AppleUSBHostPort",
        ]))
        XCTAssertFalse(MountedVolumeInspector.isDiskImageDescription([:]))
    }
}
