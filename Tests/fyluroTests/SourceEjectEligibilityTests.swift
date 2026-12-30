import Foundation
import FyluroTestSupport
import XCTest
@testable import FyluroCore

final class SourceEjectEligibilityTests: XCTestCase {
    private let externalCard = SourceVolumeDescriptor(
        volumePath: "/Volumes/SD_CARD",
        volumeName: "SD_CARD",
        isEjectable: true,
        isRemovable: true,
        isInternal: false,
        isRootFileSystem: false,
        isLocal: true,
        wholeDiskIdentifier: "disk4"
    )

    private let externalArchive = SourceVolumeDescriptor(
        volumePath: "/Volumes/ARCHIVE",
        volumeName: "ARCHIVE",
        isEjectable: false,
        isRemovable: false,
        isInternal: false,
        isRootFileSystem: false,
        isLocal: true,
        wholeDiskIdentifier: "disk6"
    )

    private func makeInput(
        finalStatus: String = "completed",
        dryRun: Bool = false,
        candidateCount: Int = 10,
        verifiedItemCount: Int = 10,
        errorCount: Int = 0,
        sourceVolume: SourceVolumeDescriptor? = nil,
        destinationVolume: SourceVolumeDescriptor? = nil
    ) -> SourceEjectEvaluationInput {
        SourceEjectEvaluationInput(
            finalStatus: finalStatus,
            dryRun: dryRun,
            candidateCount: candidateCount,
            verifiedItemCount: verifiedItemCount,
            errorCount: errorCount,
            sourceVolume: sourceVolume ?? externalCard,
            destinationVolume: destinationVolume ?? externalArchive
        )
    }

    func testEligibleForVerifiedFreshAndIdempotentRuns() {
        let fresh = SourceEjectEligibilityEvaluator.evaluate(makeInput(candidateCount: 5, verifiedItemCount: 5))
        XCTAssertEqual(fresh, .eligible(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))

        // Idempotent rerun with 0 committed and 5 hash-verified duplicates remains eligible.
        let rerun = SourceEjectEligibilityEvaluator.evaluate(makeInput(candidateCount: 5, verifiedItemCount: 5))
        XCTAssertEqual(rerun, .eligible(volumePath: "/Volumes/SD_CARD", volumeName: "SD_CARD"))

        // Empty volume name falls back to the mount point last path component.
        let unnamed = SourceVolumeDescriptor(
            volumePath: "/Volumes/CAMERA_CARD",
            volumeName: "  ",
            isEjectable: false,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk5"
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(sourceVolume: unnamed)),
            .eligible(volumePath: "/Volumes/CAMERA_CARD", volumeName: "CAMERA_CARD")
        )
    }

    func testRejectsAllUnsafeAndIncompleteConditions() {
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(dryRun: true)),
            .ineligible(.dryRun)
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(finalStatus: "aborted")),
            .ineligible(.runNotCompleted)
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(errorCount: 1)),
            .ineligible(.runHadErrors)
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(candidateCount: 0, verifiedItemCount: 0)),
            .ineligible(.noVerifiedMedia)
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(candidateCount: 3, verifiedItemCount: 0)),
            .ineligible(.noVerifiedMedia)
        )

        let missingSource = SourceEjectEvaluationInput(
            finalStatus: "completed",
            dryRun: false,
            candidateCount: 4,
            verifiedItemCount: 4,
            errorCount: 0,
            sourceVolume: nil,
            destinationVolume: externalArchive
        )
        XCTAssertEqual(SourceEjectEligibilityEvaluator.evaluate(missingSource), .ineligible(.sourceVolumeUnavailable))

        let rootVolume = SourceVolumeDescriptor(
            volumePath: "/",
            volumeName: "Macintosh HD",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk3"
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(sourceVolume: rootVolume)),
            .ineligible(.rootFileSystem)
        )

        let internalVolume = SourceVolumeDescriptor(
            volumePath: "/Volumes/Data",
            volumeName: "Data",
            isEjectable: true,
            isRemovable: true,
            isInternal: true,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk3"
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(sourceVolume: internalVolume)),
            .ineligible(.internalVolume)
        )

        let networkVolume = SourceVolumeDescriptor(
            volumePath: "/Volumes/NAS",
            volumeName: "NAS",
            isEjectable: true,
            isRemovable: false,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: false,
            wholeDiskIdentifier: nil
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(sourceVolume: networkVolume)),
            .ineligible(.nonLocalVolume)
        )

        let nonEjectable = SourceVolumeDescriptor(
            volumePath: "/Volumes/FIXED",
            volumeName: "FIXED",
            isEjectable: false,
            isRemovable: false,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk7"
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(sourceVolume: nonEjectable)),
            .ineligible(.notEjectable)
        )

        let missingDestination = SourceEjectEvaluationInput(
            finalStatus: "completed",
            dryRun: false,
            candidateCount: 4,
            verifiedItemCount: 4,
            errorCount: 0,
            sourceVolume: externalCard,
            destinationVolume: nil
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(missingDestination),
            .ineligible(.destinationVolumeUnknown)
        )

        let sameVolume = SourceVolumeDescriptor(
            volumePath: "/Volumes/sd_card",
            volumeName: "SD_CARD",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk4"
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(destinationVolume: sameVolume)),
            .ineligible(.sameVolumeAsDestination)
        )

        let sameWholeDisk = SourceVolumeDescriptor(
            volumePath: "/Volumes/PART2",
            volumeName: "PART2",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "DISK4"
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(makeInput(destinationVolume: sameWholeDisk)),
            .ineligible(.samePhysicalDeviceAsDestination)
        )

        // KI-17: Separate synthesized APFS containers have different wholeDiskIdentifiers
        // but share an underlying physical device registry ID.
        let containerA = SourceVolumeDescriptor(
            volumePath: "/Volumes/APFS_A",
            volumeName: "APFS_A",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk4",
            physicalDeviceIdentifiers: [100]
        )
        let containerBOnSameDrive = SourceVolumeDescriptor(
            volumePath: "/Volumes/APFS_B",
            volumeName: "APFS_B",
            isEjectable: true,
            isRemovable: true,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk5",
            physicalDeviceIdentifiers: [100, 200]
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(
                makeInput(sourceVolume: containerA, destinationVolume: containerBOnSameDrive)
            ),
            .ineligible(.samePhysicalDeviceAsDestination)
        )

        let containerOnOtherDrive = SourceVolumeDescriptor(
            volumePath: "/Volumes/APFS_OTHER",
            volumeName: "APFS_OTHER",
            isEjectable: false,
            isRemovable: false,
            isInternal: false,
            isRootFileSystem: false,
            isLocal: true,
            wholeDiskIdentifier: "disk5",
            physicalDeviceIdentifiers: [200]
        )
        XCTAssertEqual(
            SourceEjectEligibilityEvaluator.evaluate(
                makeInput(sourceVolume: containerA, destinationVolume: containerOnOtherDrive)
            ),
            .eligible(volumePath: "/Volumes/APFS_A", volumeName: "APFS_A")
        )
    }

    func testFailClosedSafetyPropertyAcrossRandomInputs() {
        var rng = SplitMix64RNG(seed: 0xE1EC_2026_0002)
        let statuses = ["completed", "aborted", "running", ""]
        let wholeDisks: [String?] = [nil, "disk3", "disk4", "disk6"]
        let physicalIDOptions: [Set<UInt64>] = [[], [100], [200], [100, 200]]

        for _ in 0..<500 {
            let status = statuses[Int(rng.next() % UInt64(statuses.count))]
            let dryRun = rng.next().isMultiple(of: 2)
            let candidates = Int(rng.next() % 5)
            let verified = Int(rng.next() % 5)
            let errors = Int(rng.next() % 3)

            let srcPath = rng.next().isMultiple(of: 5) ? "/" : "/Volumes/SRC_\(rng.next() % 3)"
            let dstPath = "/Volumes/DST_\(rng.next() % 3)"
            let srcWhole = wholeDisks[Int(rng.next() % UInt64(wholeDisks.count))]
            let dstWhole = wholeDisks[Int(rng.next() % UInt64(wholeDisks.count))]
            let srcPhys = physicalIDOptions[Int(rng.next() % UInt64(physicalIDOptions.count))]
            let dstPhys = physicalIDOptions[Int(rng.next() % UInt64(physicalIDOptions.count))]

            let src = rng.next().isMultiple(of: 6) ? nil : SourceVolumeDescriptor(
                volumePath: srcPath,
                volumeName: "SRC",
                isEjectable: rng.next().isMultiple(of: 2),
                isRemovable: rng.next().isMultiple(of: 2),
                isInternal: rng.next().isMultiple(of: 2),
                isRootFileSystem: rng.next().isMultiple(of: 3),
                isLocal: rng.next().isMultiple(of: 2),
                wholeDiskIdentifier: srcWhole,
                physicalDeviceIdentifiers: srcPhys
            )
            let dst = rng.next().isMultiple(of: 6) ? nil : SourceVolumeDescriptor(
                volumePath: dstPath,
                volumeName: "DST",
                isEjectable: rng.next().isMultiple(of: 2),
                isRemovable: rng.next().isMultiple(of: 2),
                isInternal: rng.next().isMultiple(of: 2),
                isRootFileSystem: rng.next().isMultiple(of: 3),
                isLocal: rng.next().isMultiple(of: 2),
                wholeDiskIdentifier: dstWhole,
                physicalDeviceIdentifiers: dstPhys
            )

            let result = SourceEjectEligibilityEvaluator.evaluate(
                SourceEjectEvaluationInput(
                    finalStatus: status,
                    dryRun: dryRun,
                    candidateCount: candidates,
                    verifiedItemCount: verified,
                    errorCount: errors,
                    sourceVolume: src,
                    destinationVolume: dst
                )
            )

            if case .eligible = result {
                XCTAssertFalse(dryRun)
                XCTAssertEqual(status, "completed")
                XCTAssertEqual(errors, 0)
                XCTAssertGreaterThan(candidates, 0)
                XCTAssertGreaterThan(verified, 0)
                let unwrappedSrc = try! XCTUnwrap(src)
                let unwrappedDst = try! XCTUnwrap(dst)
                XCTAssertNotEqual(unwrappedSrc.volumePath, "/")
                XCTAssertFalse(unwrappedSrc.isRootFileSystem)
                XCTAssertFalse(unwrappedSrc.isInternal)
                XCTAssertTrue(unwrappedSrc.isLocal)
                XCTAssertTrue(unwrappedSrc.isEjectable || unwrappedSrc.isRemovable)
                XCTAssertNotEqual(
                    LibraryPathNormalizer.caseInsensitiveLookupKey(unwrappedSrc.volumePath),
                    LibraryPathNormalizer.caseInsensitiveLookupKey(unwrappedDst.volumePath)
                )
                if !unwrappedSrc.physicalDeviceIdentifiers.isEmpty,
                   !unwrappedDst.physicalDeviceIdentifiers.isEmpty {
                    XCTAssertTrue(unwrappedSrc.physicalDeviceIdentifiers.isDisjoint(with: unwrappedDst.physicalDeviceIdentifiers))
                }
                if let sw = unwrappedSrc.wholeDiskIdentifier, let dw = unwrappedDst.wholeDiskIdentifier {
                    XCTAssertNotEqual(sw.lowercased(), dw.lowercased())
                }
            }
        }
    }
}
