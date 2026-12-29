import Foundation
import XCTest
@testable import FyluroCore

final class CameraLabelerTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        CameraCatalogTestIsolation.useEmptyCatalog()
    }

    func testInferBuildsFolderSafeStableLabelFromModelWithoutSerialSuffix() {
        let candidate = MediaCandidate(
            absolutePath: "/source/DCIM/100/IMG_0001.JPG",
            relativePath: "DCIM/100/IMG_0001.JPG",
            mediaType: .photo,
            sizeBytes: 42,
            mtime: Date(timeIntervalSince1970: 1_700_000_000),
            photoMetadata: PhotoMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_100),
                captureDateSource: .dateTimeOriginal,
                cameraMake: "Sony",
                cameraModel: "A7 IV / a7 IV",
                cameraSerial: "12345678"
            )
        )

        let inferred = CameraLabeler().infer(for: candidate)
        XCTAssertEqual(inferred.cameraLabel, "a7-iv-a7-iv")
    }

    func testAssessCardFlagsMixedCameraAndUsesSafeMixedLabel() {
        let firstCameraFiles = (0..<6).map { index in
            MediaCandidate(
                absolutePath: "/source/DCIM/A/IMG_A_\(index).JPG",
                relativePath: "DCIM/A/IMG_A_\(index).JPG",
                mediaType: .photo,
                sizeBytes: 10,
                mtime: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                photoMetadata: PhotoMetadata(
                    captureDateTime: Date(timeIntervalSince1970: 1_700_000_010 + Double(index)),
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Canon",
                    cameraModel: "EOS R5",
                    cameraSerial: "11110000"
                )
            )
        }

        let secondCameraFiles = (0..<4).map { index in
            MediaCandidate(
                absolutePath: "/source/DCIM/B/IMG_B_\(index).JPG",
                relativePath: "DCIM/B/IMG_B_\(index).JPG",
                mediaType: .photo,
                sizeBytes: 10,
                mtime: Date(timeIntervalSince1970: 1_700_000_100 + Double(index)),
                photoMetadata: PhotoMetadata(
                    captureDateTime: Date(timeIntervalSince1970: 1_700_000_110 + Double(index)),
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: "Fujifilm",
                    cameraModel: "X100V",
                    cameraSerial: "22220000"
                )
            )
        }

        let assessment = CameraLabeler().assessCard(candidates: firstCameraFiles + secondCameraFiles)

        XCTAssertEqual(assessment.totalCandidates, 10)
        XCTAssertEqual(assessment.knownCameraFileCount, 10)
        XCTAssertEqual(assessment.unknownCameraFileCount, 0)
        XCTAssertEqual(assessment.distribution.map(\.cameraLabel), ["eos-r5", "x100v"])
        XCTAssertEqual(assessment.distribution.map(\.fileCount), [6, 4])
    }

    func testInferNormalizesDJIModelPrefixesAndKeepsPhotoVideoLabelConsistent() {
        let photoCandidate = MediaCandidate(
            absolutePath: "/source/DCIM/100/DJI_0001.DNG",
            relativePath: "DCIM/100/DJI_0001.DNG",
            mediaType: .photo,
            sizeBytes: 42,
            mtime: Date(timeIntervalSince1970: 1_700_000_000),
            photoMetadata: PhotoMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_100),
                captureDateSource: .dateTimeOriginal,
                cameraMake: "DJI",
                cameraModel: "Mini4 Pro",
                cameraSerial: "TESTSERIAL0001"
            )
        )
        let videoCandidate = MediaCandidate(
            absolutePath: "/source/DCIM/100/DJI_0001.MP4",
            relativePath: "DCIM/100/DJI_0001.MP4",
            mediaType: .video,
            sizeBytes: 42,
            mtime: Date(timeIntervalSince1970: 1_700_000_000),
            photoMetadata: nil,
            videoMetadata: VideoMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_100),
                captureDateSource: .creationTime,
                usedFallback: false,
                cameraMake: nil,
                cameraModel: "DJI Mini4 Pro",
                cameraSerial: nil
            )
        )

        let labeler = CameraLabeler()
        XCTAssertEqual(labeler.infer(for: photoCandidate).cameraLabel, "mini4-pro")
        XCTAssertEqual(labeler.infer(for: videoCandidate).cameraLabel, "mini4-pro")
    }

    func testInferReturnsFixedAudioLabelRegardlessOfMetadata() {
        let candidate = MediaCandidate(
            absolutePath: "/source/DCIM/iphone recording.m4a",
            relativePath: "DCIM/iphone recording.m4a",
            mediaType: .audio,
            sizeBytes: 35_455,
            mtime: Date(timeIntervalSince1970: 1_700_000_000),
            audioMetadata: AudioMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_100),
                captureDateSource: .creationTime,
                usedFallback: false
            )
        )

        let inferred = CameraLabeler().infer(for: candidate)
        XCTAssertEqual(inferred.cameraLabel, "audio")
        XCTAssertNil(inferred.make)
        XCTAssertNil(inferred.model)
        XCTAssertNil(inferred.serial)
    }

    func testAssessCardCarriesFirstRawModelCodePerLabelAndNoneForUnknownOrAudio() throws {
        func photo(_ name: String, model: String?) -> MediaCandidate {
            MediaCandidate(
                absolutePath: "/source/DCIM/\(name)",
                relativePath: "DCIM/\(name)",
                mediaType: .photo,
                sizeBytes: 10,
                mtime: Date(timeIntervalSince1970: 1_700_000_000),
                photoMetadata: PhotoMetadata(
                    captureDateTime: Date(timeIntervalSince1970: 1_700_000_010),
                    captureDateSource: .dateTimeOriginal,
                    cameraMake: model == nil ? nil : "samsung",
                    cameraModel: model,
                    cameraSerial: nil
                )
            )
        }
        let audio = MediaCandidate(
            absolutePath: "/source/DCIM/rec.m4a",
            relativePath: "DCIM/rec.m4a",
            mediaType: .audio,
            sizeBytes: 10,
            mtime: Date(timeIntervalSince1970: 1_700_000_000),
            audioMetadata: AudioMetadata(
                captureDateTime: Date(timeIntervalSince1970: 1_700_000_100),
                captureDateSource: .creationTime,
                usedFallback: false
            )
        )

        let assessment = CameraLabeler().assessCard(candidates: [
            photo("A.JPG", model: " SM-A546B "),
            photo("B.JPG", model: "SM A546B"),
            photo("C.JPG", model: nil),
            audio,
        ])

        let entriesByLabel = Dictionary(uniqueKeysWithValues: assessment.distribution.map { ($0.cameraLabel, $0) })
        let samsung = try XCTUnwrap(entriesByLabel["sm-a546b"])
        XCTAssertEqual(samsung.fileCount, 2)
        XCTAssertEqual(samsung.rawModelCode, "SM-A546B")

        let unknown = try XCTUnwrap(entriesByLabel["unknown-camera"])
        XCTAssertEqual(unknown.fileCount, 1)
        XCTAssertNil(unknown.rawModelCode)

        let audioEntry = try XCTUnwrap(entriesByLabel["audio"])
        XCTAssertEqual(audioEntry.fileCount, 1)
        XCTAssertNil(audioEntry.rawModelCode)

        XCTAssertEqual(assessment.totalCandidates, 4)
    }

    func testNormalizerRulesHandleIPhoneDJIAndEdgeCasesConsistently() {
        let iphoneRule = StripIPhoneLensVariantSuffixRule()
        XCTAssertEqual(iphoneRule.apply(to: "Apple iPhone 15 Pro 24mm"), "iPhone 15 Pro")
        XCTAssertEqual(iphoneRule.apply(to: "  apple iphone 16 pro max 120mm"), "iphone 16 pro max")
        XCTAssertEqual(iphoneRule.apply(to: "iPhone 15 Pro"), "iPhone 15 Pro")
        XCTAssertEqual(iphoneRule.apply(to: "iPhone 14 13MM"), "iPhone 14")
        XCTAssertEqual(iphoneRule.apply(to: "Apple MacBook Pro 16mm"), "Apple MacBook Pro 16mm")
        XCTAssertEqual(iphoneRule.apply(to: "Sony ILCE-7M4 24mm"), "Sony ILCE-7M4 24mm")
        XCTAssertEqual(iphoneRule.apply(to: "   "), "   ")

        let djiRule = StripDJIManufacturerPrefixRule()
        XCTAssertEqual(djiRule.apply(to: "DJI Osmo Pocket 3"), "Osmo Pocket 3")
        XCTAssertEqual(djiRule.apply(to: "  dji_mini_4_pro  "), "mini_4_pro")
        XCTAssertEqual(djiRule.apply(to: "DJI-Mavic 3 Pro"), "Mavic 3 Pro")
        XCTAssertEqual(djiRule.apply(to: "DJI "), "DJI")
        XCTAssertEqual(djiRule.apply(to: "Sony FX3"), "Sony FX3")
        XCTAssertEqual(djiRule.apply(to: "   "), "   ")

        // Verify repeated calls remain identical (hoisted regexes carry no mutable state).
        for _ in 0..<10 {
            XCTAssertEqual(iphoneRule.apply(to: "Apple iPhone 15 Pro 24mm"), "iPhone 15 Pro")
            XCTAssertEqual(djiRule.apply(to: "DJI Osmo Action 4"), "Osmo Action 4")
        }
    }

    func testDistributionEntryDefaultsToEmptyRawModelCodes() {
        let entry = CameraDistributionEntry(cameraLabel: "eos-r5", fileCount: 3)
        XCTAssertNil(entry.rawModelCode)
        XCTAssertEqual(entry.rawModelCodes, [])
    }

    func testAssessCardListsEveryDistinctRawModelCodeOrderedByCountThenFirstSeen() {
        func candidate(_ name: String, model: String?, mediaType: MediaType = .photo) -> MediaCandidate {
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            switch mediaType {
            case .photo:
                return MediaCandidate(
                    absolutePath: "/source/DCIM/\(name)",
                    relativePath: "DCIM/\(name)",
                    mediaType: .photo,
                    sizeBytes: 10,
                    mtime: base,
                    photoMetadata: PhotoMetadata(
                        captureDateTime: base,
                        captureDateSource: .dateTimeOriginal,
                        cameraMake: "Apple",
                        cameraModel: model,
                        cameraSerial: nil
                    )
                )
            case .video:
                return MediaCandidate(
                    absolutePath: "/source/DCIM/\(name)",
                    relativePath: "DCIM/\(name)",
                    mediaType: .video,
                    sizeBytes: 10,
                    mtime: base,
                    videoMetadata: VideoMetadata(
                        captureDateTime: base,
                        captureDateSource: .creationTime,
                        usedFallback: false,
                        cameraMake: "Apple",
                        cameraModel: model,
                        cameraSerial: nil
                    )
                )
            case .audio:
                return MediaCandidate(
                    absolutePath: "/source/DCIM/\(name)",
                    relativePath: "DCIM/\(name)",
                    mediaType: .audio,
                    sizeBytes: 10,
                    mtime: base,
                    audioMetadata: AudioMetadata(
                        captureDateTime: base,
                        captureDateSource: .creationTime,
                        usedFallback: false
                    )
                )
            }
        }

        // Put the unusual video model before the common photo model so count ordering is proven.
        let assessment = CameraLabeler().assessCard(candidates: [
            candidate("V1.MOV", model: "Apple iPhone 15 Pro 13mm", mediaType: .video),
            candidate("P1.HEIC", model: "iPhone 15 Pro"),
            candidate("P2.HEIC", model: "iPhone 15 Pro"),
            candidate("P3.HEIC", model: "iPhone 15 Pro"),
            candidate("P4.HEIC", model: " iphone 15 pro "),
        ])

        XCTAssertEqual(assessment.distribution.count, 1)
        let entry = assessment.distribution[0]
        XCTAssertEqual(entry.cameraLabel, "iphone-15-pro")
        XCTAssertEqual(entry.fileCount, 5)
        XCTAssertEqual(entry.rawModelCodes, ["iPhone 15 Pro", "Apple iPhone 15 Pro 13mm"])
        XCTAssertEqual(entry.rawModelCode, "iPhone 15 Pro")
    }

    func testAssessCardRawModelCodesPropertyInvariantsWithFixedSeed() {
        struct SeededLCG {
            var state: UInt64
            mutating func next() -> Int {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) & 0x7FFF_FFFF)
            }
        }

        let models: [String?] = [
            "iPhone 15 Pro",
            "Apple iPhone 15 Pro 13mm",
            " iphone 15 pro ",
            "APPLE IPHONE 15 PRO 24MM",
            "DJI Mini4 Pro",
            "Mini4 Pro",
            "ILCE-7M4",
            "ILCE 7M4",
            "",
            "   ",
            nil,
        ]
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var rng = SeededLCG(state: 0x5EED_CAFE_0006)
        let labeler = CameraLabeler()

        for trial in 0..<25 {
            let count = 1 + (rng.next() % 30)
            var candidates: [MediaCandidate] = []
            candidates.reserveCapacity(count)

            for index in 0..<count {
                let kindRoll = rng.next() % 10
                let model = models[rng.next() % models.count]
                if kindRoll == 0 {
                    candidates.append(MediaCandidate(
                        absolutePath: "/source/T\(trial)/A\(index).M4A",
                        relativePath: "T\(trial)/A\(index).M4A",
                        mediaType: .audio,
                        sizeBytes: 10,
                        mtime: base,
                        audioMetadata: AudioMetadata(captureDateTime: base, captureDateSource: .creationTime, usedFallback: false)
                    ))
                } else if kindRoll < 5 {
                    candidates.append(MediaCandidate(
                        absolutePath: "/source/T\(trial)/V\(index).MOV",
                        relativePath: "T\(trial)/V\(index).MOV",
                        mediaType: .video,
                        sizeBytes: 10,
                        mtime: base,
                        videoMetadata: VideoMetadata(captureDateTime: base, captureDateSource: .creationTime, usedFallback: false, cameraMake: nil, cameraModel: model, cameraSerial: nil)
                    ))
                } else {
                    candidates.append(MediaCandidate(
                        absolutePath: "/source/T\(trial)/P\(index).JPG",
                        relativePath: "T\(trial)/P\(index).JPG",
                        mediaType: .photo,
                        sizeBytes: 10,
                        mtime: base,
                        photoMetadata: PhotoMetadata(captureDateTime: base, captureDateSource: .dateTimeOriginal, cameraMake: nil, cameraModel: model, cameraSerial: nil)
                    ))
                }
            }

            let inferences = candidates.map(labeler.infer(for:))
            let assessment = CameraLabeler.assessment(from: inferences)
            let byLabel = Dictionary(uniqueKeysWithValues: assessment.distribution.map { ($0.cameraLabel, $0) })

            XCTAssertEqual(assessment.distribution.map(\.fileCount).reduce(0, +), count)

            for entry in assessment.distribution {
                XCTAssertEqual(entry.rawModelCode, entry.rawModelCodes.first)
                if entry.cameraLabel == CameraLabeler.unknownLabel || entry.cameraLabel == CameraLabeler.audioLabel {
                    XCTAssertEqual(entry.rawModelCodes, [])
                    continue
                }
                let normalizedKeys = entry.rawModelCodes.map(CameraCatalogCodeNormalization.normalize)
                XCTAssertEqual(Set(normalizedKeys).count, normalizedKeys.count)
            }

            for inference in inferences {
                guard inference.cameraLabel != CameraLabeler.unknownLabel,
                      inference.cameraLabel != CameraLabeler.audioLabel,
                      let rawModel = inference.model?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawModel.isEmpty
                else {
                    continue
                }
                let expectedKey = CameraCatalogCodeNormalization.normalize(rawModel)
                let entryKeys = (byLabel[inference.cameraLabel]?.rawModelCodes ?? []).map(CameraCatalogCodeNormalization.normalize)
                XCTAssertTrue(entryKeys.contains(expectedKey), "Missing \(expectedKey) in \(inference.cameraLabel)")
            }
        }
    }

    func testISO8601FormattedOutputMatchesISO8601DateFormatter() {
        let sample = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        XCTAssertEqual(sample.formatted(.iso8601), formatter.string(from: sample))
    }
}
