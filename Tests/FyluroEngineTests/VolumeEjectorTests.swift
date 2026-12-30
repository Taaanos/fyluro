import Foundation
import FyluroCore
import XCTest
@testable import FyluroEngine
#if canImport(DiskArbitration)
import DiskArbitration
#endif

final class VolumeEjectorTests: XCTestCase {
    func testInspectRootAndRefuseEjectBeforeUnmount() throws {
        let ejector = SystemVolumeEjector()
        let rootDescriptor = try XCTUnwrap(ejector.inspectVolume(for: URL(fileURLWithPath: "/", isDirectory: true)))
        XCTAssertTrue(rootDescriptor.isRootFileSystem)
        XCTAssertTrue(rootDescriptor.isInternal)

        let outcome = ejector.ejectVolume(at: URL(fileURLWithPath: "/", isDirectory: true))
        switch outcome {
        case .ejected:
            XCTFail("Must never eject root filesystem")
        case .failed(let reason):
            XCTAssertTrue(reason.localizedCaseInsensitiveContains("root"))
        }
    }

    func testUnsafeVolumeRefusalReasonCoversEveryGuard() {
        let root = SourceVolumeDescriptor(
            volumePath: "/",
            volumeName: "Macintosh HD",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: true,
            isLocal: true
        )
        XCTAssertNotNil(SystemVolumeEjector.unsafeVolumeRefusalReason(for: root))

        let internalDisk = SourceVolumeDescriptor(
            volumePath: "/Volumes/Internal",
            volumeName: "Internal",
            isEjectable: true,
            isRemovable: true,
            isInternal: true,
            isRootFileSystem: false,
            isLocal: true
        )
        XCTAssertNotNil(SystemVolumeEjector.unsafeVolumeRefusalReason(for: internalDisk))

        let remoteDisk = SourceVolumeDescriptor(
            volumePath: "/Volumes/Share",
            volumeName: "Share",
            isEjectable: true,
            isRemovable: false,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: false
        )
        XCTAssertNotNil(SystemVolumeEjector.unsafeVolumeRefusalReason(for: remoteDisk))

        let fixedExternal = SourceVolumeDescriptor(
            volumePath: "/Volumes/Fixed",
            volumeName: "Fixed",
            isEjectable: false,
            isRemovable: false,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true
        )
        XCTAssertNotNil(SystemVolumeEjector.unsafeVolumeRefusalReason(for: fixedExternal))

        let removableCard = SourceVolumeDescriptor(
            volumePath: "/Volumes/SD_CARD",
            volumeName: "SD_CARD",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true
        )
        XCTAssertNil(SystemVolumeEjector.unsafeVolumeRefusalReason(for: removableCard))
    }

    func testFormatDissenterReasonHandlesBusyPermissionAndDetail() {
        #if canImport(DiskArbitration)
        let busy = SystemVolumeEjector.formatDissenterReason(status: Int32(kDAReturnBusy), statusString: "Finder")
        XCTAssertTrue(busy.contains("in use"))
        XCTAssertTrue(busy.contains("Finder"))

        let denied = SystemVolumeEjector.formatDissenterReason(status: Int32(kDAReturnNotPermitted), statusString: nil)
        XCTAssertTrue(denied.localizedCaseInsensitiveContains("permission"))

        let unsupported = SystemVolumeEjector.formatDissenterReason(status: Int32(kDAReturnUnsupported), statusString: nil)
        XCTAssertTrue(unsupported.localizedCaseInsensitiveContains("support"))
        #endif

        let custom = SystemVolumeEjector.formatDissenterReason(status: -1, statusString: "held by pid 1234")
        XCTAssertTrue(custom.contains("held by pid 1234"))

        let bare = SystemVolumeEjector.formatDissenterReason(status: -42, statusString: nil)
        XCTAssertTrue(bare.contains("-42"))
    }

    func testResolveIsInternalCoversAllSafetyBranches() {
        // Explicit internal flags always return true.
        XCTAssertTrue(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: true,
            daReportedInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: true,
            isRemovable: true,
            wholeDiskIdentifier: "disk4",
            rootWholeDiskIdentifier: "disk3"
        ))
        XCTAssertTrue(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: false,
            daReportedInternal: true,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: true,
            isRemovable: true,
            wholeDiskIdentifier: "disk4",
            rootWholeDiskIdentifier: "disk3"
        ))

        // Same whole disk as boot volume always returns true.
        XCTAssertTrue(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: false,
            daReportedInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: true,
            isRemovable: true,
            wholeDiskIdentifier: "DISK3",
            rootWholeDiskIdentifier: "disk3"
        ))

        // Explicit non-internal returns false when not root or boot disk.
        XCTAssertFalse(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: false,
            daReportedInternal: nil,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: true,
            isRemovable: false,
            wholeDiskIdentifier: "disk4",
            rootWholeDiskIdentifier: "disk3"
        ))

        // Both omitted: allowed only when local, ejectable, and removable are all true.
        XCTAssertFalse(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: nil,
            daReportedInternal: nil,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: true,
            isRemovable: true,
            wholeDiskIdentifier: "disk4",
            rootWholeDiskIdentifier: "disk3"
        ))
        XCTAssertTrue(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: nil,
            daReportedInternal: nil,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: false,
            isRemovable: true,
            wholeDiskIdentifier: "disk4",
            rootWholeDiskIdentifier: "disk3"
        ))
        XCTAssertTrue(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: nil,
            daReportedInternal: nil,
            isRootFileSystem: false,
            isLocal: false,
            isEjectable: true,
            isRemovable: true,
            wholeDiskIdentifier: "disk4",
            rootWholeDiskIdentifier: "disk3"
        ))

        // KI-17: Different synthesized APFS container wholeDiskIdentifier sharing boot physical device ID is internal.
        XCTAssertTrue(SystemVolumeEjector.resolveIsInternal(
            resourceIsInternal: false,
            daReportedInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            isEjectable: true,
            isRemovable: true,
            wholeDiskIdentifier: "disk5",
            rootWholeDiskIdentifier: "disk3",
            physicalDeviceIdentifiers: [77],
            rootPhysicalDeviceIdentifiers: [77]
        ))
    }

    func testCanEjectWholeDiskChecksPhysicalDeviceIdentifiersAndWholeDiskFallback() {
        // KI-17: Sibling APFS container with a different wholeDiskID on the same physical device blocks whole-disk eject.
        XCTAssertFalse(SystemVolumeEjector.canEjectWholeDisk(
            isMediaEjectable: true,
            isDeviceInternal: false,
            targetWholeDiskID: "disk5",
            targetPhysicalDeviceIDs: [42],
            otherMountedVolumes: [(wholeDiskID: "disk6", physicalDeviceIDs: [42])]
        ))

        // Disjoint physical device IDs and different wholeDiskID allow whole-disk eject.
        XCTAssertTrue(SystemVolumeEjector.canEjectWholeDisk(
            isMediaEjectable: true,
            isDeviceInternal: false,
            targetWholeDiskID: "disk5",
            targetPhysicalDeviceIDs: [42],
            otherMountedVolumes: [(wholeDiskID: "disk7", physicalDeviceIDs: [99])]
        ))

        // Empty physical IDs fall back to wholeDiskID comparison.
        XCTAssertFalse(SystemVolumeEjector.canEjectWholeDisk(
            isMediaEjectable: true,
            isDeviceInternal: false,
            targetWholeDiskID: "disk5",
            targetPhysicalDeviceIDs: [],
            otherMountedVolumes: [(wholeDiskID: "DISK5", physicalDeviceIDs: [])]
        ))

        // Non-ejectable or internal whole disks are never ejected.
        XCTAssertFalse(SystemVolumeEjector.canEjectWholeDisk(
            isMediaEjectable: false,
            isDeviceInternal: false,
            targetWholeDiskID: "disk5",
            targetPhysicalDeviceIDs: [42],
            otherMountedVolumes: []
        ))
        XCTAssertFalse(SystemVolumeEjector.canEjectWholeDisk(
            isMediaEjectable: true,
            isDeviceInternal: true,
            targetWholeDiskID: "disk5",
            targetPhysicalDeviceIDs: [42],
            otherMountedVolumes: []
        ))
    }
}
