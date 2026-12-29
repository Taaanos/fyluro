import Foundation
import XCTest
@testable import FyluroCore

final class VideoEmbeddedBoxMetadataResolverVendorTierTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-resolver-vendor-tier-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    func testResolvesMoovLevelUUIDEvenWithoutUdta() throws {
        let usertype = Data(repeating: 0xAA, count: 16)
        let uuidBox = box("uuid", payload: usertype + Data("content".utf8))
        let moov = box("moov", payload: uuidBox) // no udta child at all
        let fileURL = try writeFile(moov)

        let resolver = VideoEmbeddedBoxMetadataResolver(
            moovUUIDDecoders: [
                VideoUUIDVendorDecoder(usertype: usertype, label: "acme") { data in
                    (make: "Acme", model: String(decoding: data, as: UTF8.self), serial: nil)
                },
            ]
        )

        let snapshot = resolver.extract(from: fileURL, parser: VideoCreationDateParser(), textScanByteCount: 2048)

        XCTAssertEqual(snapshot.cameraMake, "Acme")
        XCTAssertEqual(snapshot.cameraModel, "content")
        XCTAssertEqual(snapshot.cameraModelSelectionRule, "embedded_box_metadata(moov_uuid_acme)")
    }

    func testDirectTagTierOnlyFillsFieldsStructuredTierLeftEmpty() throws {
        // Payload must be non-empty: ISOBMFFBoxWalker.readPayload returns nil
        // for a zero-length payload (nothing to decode), which would make
        // the structured decoder silently unreachable in this test.
        let structuredAtom = box("FAKE", payload: Data([0x01]))
        let directTagAtom = box("\u{A9}mak", payload: Data("WrongMake".utf8))
            + box("\u{A9}mod", payload: Data("RightModel".utf8))
        let udta = box("udta", payload: structuredAtom + directTagAtom)
        let moov = box("moov", payload: udta)
        let fileURL = try writeFile(moov)

        let resolver = VideoEmbeddedBoxMetadataResolver(
            vendorAtomDecoders: [
                "FAKE": { _ in (make: "StructuredMake", model: nil, serial: nil) },
            ],
            directTagDecoders: [
                "\u{A9}mak": { data in (make: String(decoding: data, as: UTF8.self), model: nil, serial: nil) },
                "\u{A9}mod": { data in (make: nil, model: String(decoding: data, as: UTF8.self), serial: nil) },
            ]
        )

        let snapshot = resolver.extract(from: fileURL, parser: VideoCreationDateParser(), textScanByteCount: 2048)

        XCTAssertEqual(snapshot.cameraMake, "StructuredMake")
        XCTAssertEqual(snapshot.cameraModel, "RightModel")
    }

    func testDirectTagTierAloneAccumulatesAcrossMultipleAtoms() throws {
        let atoms = box("\u{A9}mak", payload: Data("Acme".utf8))
            + box("slno", payload: Data("SN1".utf8))
        let udta = box("udta", payload: atoms)
        let moov = box("moov", payload: udta)
        let fileURL = try writeFile(moov)

        let resolver = VideoEmbeddedBoxMetadataResolver(
            directTagDecoders: [
                "\u{A9}mak": { data in (make: String(decoding: data, as: UTF8.self), model: nil, serial: nil) },
                "slno": { data in (make: nil, model: nil, serial: String(decoding: data, as: UTF8.self)) },
            ]
        )

        let snapshot = resolver.extract(from: fileURL, parser: VideoCreationDateParser(), textScanByteCount: 2048)

        XCTAssertEqual(snapshot.cameraMake, "Acme")
        XCTAssertEqual(snapshot.cameraSerial, "SN1")
    }

    private func box(_ type: String, payload: Data = Data()) -> Data {
        BinaryFixtureBuilders.box(type, payload: payload)
    }

    private func writeFile(_ data: Data, name: String = UUID().uuidString) throws -> URL {
        let url = tempDirectory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
}
