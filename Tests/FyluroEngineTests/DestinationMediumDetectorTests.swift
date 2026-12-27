import Foundation
import FyluroCore
import XCTest
@testable import FyluroEngine

final class DestinationMediumDetectorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        let unique = "fyluro-medium-detector-\(UUID().uuidString.lowercased())"
        tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(unique, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testClassifyDeviceCharacteristicsHandlesMediumTypeAndRotationRate() {
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyDeviceCharacteristics(["Medium Type": "Rotational"]),
            .rotationalHDD
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyDeviceCharacteristics(["Medium Type": "Solid State"]),
            .solidState
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyDeviceCharacteristics(["Rotation Rate": 7200]),
            .rotationalHDD
        )
        XCTAssertNil(
            IOKitDestinationMediumDetector.classifyDeviceCharacteristics(["Rotation Rate": 0])
        )
        XCTAssertNil(
            IOKitDestinationMediumDetector.classifyDeviceCharacteristics(["Medium Type": "Virtual"])
        )
        XCTAssertNil(
            IOKitDestinationMediumDetector.classifyDeviceCharacteristics([:])
        )
    }

    func testIOKitDetectorHandlesNonExistentChildDirectorySafely() {
        let missingChild = tempRoot
            .appendingPathComponent("missing-a", isDirectory: true)
            .appendingPathComponent("missing-b", isDirectory: true)

        let detector = IOKitDestinationMediumDetector()
        let detected = detector.detectMediumType(at: missingChild)
        XCTAssertEqual(detected, detector.detectMediumType(at: tempRoot))
    }

    func testWholeDiskBSDNameParsesPartitionsAndSlices() {
        XCTAssertEqual(IOKitDestinationMediumDetector.wholeDiskBSDName(from: "/dev/disk3s1s1"), "disk3")
        XCTAssertEqual(IOKitDestinationMediumDetector.wholeDiskBSDName(from: "/dev/disk12s4"), "disk12")
        XCTAssertEqual(IOKitDestinationMediumDetector.wholeDiskBSDName(from: "/dev/rdisk2s1"), "disk2")
        XCTAssertEqual(IOKitDestinationMediumDetector.wholeDiskBSDName(from: "disk0"), "disk0")
        XCTAssertNil(IOKitDestinationMediumDetector.wholeDiskBSDName(from: "//server/share"))
        XCTAssertNil(IOKitDestinationMediumDetector.wholeDiskBSDName(from: ""))
    }

    func testClassifyPhysicalDiskRelationCoversDevicesWholeDiskAndMounts() {
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: "/dev/disk2s1",
                destMountFrom: "/dev/disk3s1",
                sourceDeviceIDs: [10],
                destDeviceIDs: [20]
            ),
            .separatePhysicalDisks
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: "/dev/disk2s1",
                destMountFrom: "/dev/disk3s1",
                sourceDeviceIDs: [10, 42],
                destDeviceIDs: [42, 99]
            ),
            .samePhysicalDisk
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: "/dev/disk3s1",
                destMountFrom: "/dev/disk3s5",
                sourceDeviceIDs: [],
                destDeviceIDs: []
            ),
            .samePhysicalDisk
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: "/dev/disk2s1",
                destMountFrom: "/dev/disk3s1",
                sourceDeviceIDs: [],
                destDeviceIDs: []
            ),
            .separatePhysicalDisks
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: "/dev/disk2s1",
                destMountFrom: "//nas.local/photos",
                sourceDeviceIDs: [10],
                destDeviceIDs: []
            ),
            .separatePhysicalDisks
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: "//nas.local/photos",
                destMountFrom: "//nas.local/photos",
                sourceDeviceIDs: [],
                destDeviceIDs: []
            ),
            .samePhysicalDisk
        )
        XCTAssertEqual(
            IOKitDestinationMediumDetector.classifyPhysicalDiskRelation(
                sourceMountFrom: nil,
                destMountFrom: nil,
                sourceDeviceIDs: [],
                destDeviceIDs: []
            ),
            .samePhysicalDisk
        )
    }

    func testPhysicalDiskRelationSameVolumeIsSamePhysicalDisk() throws {
        let dirA = tempRoot.appendingPathComponent("a", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let detector = IOKitDestinationMediumDetector()
        XCTAssertEqual(
            detector.physicalDiskRelation(sourceURL: dirA, destinationURL: dirB),
            .samePhysicalDisk
        )
    }
}
