import Foundation
import FyluroTestSupport
import XCTest
@testable import FyluroCore

final class CorePrimitivesTests: XCTestCase {
    // MARK: - LibraryPathNormalizer

    func testStandardizedPathAndLookupKey() {
        XCTAssertEqual(
            LibraryPathNormalizer.standardizedPath("/Volumes/Lib/2025/../2025/01/IMG.JPG"),
            "/Volumes/Lib/2025/01/IMG.JPG"
        )

        let nfc = "/Volumes/Lib/Café/IMG_0001.JPG".precomposedStringWithCanonicalMapping
        let nfd = "/Volumes/Lib/Cafe\u{0301}/img_0001.jpg"
        XCTAssertEqual(
            LibraryPathNormalizer.caseInsensitiveLookupKey(nfc),
            LibraryPathNormalizer.caseInsensitiveLookupKey(nfd)
        )
    }

    func testStrippingPrivatePrefixAndRelativePath() {
        XCTAssertEqual(
            LibraryPathNormalizer.strippingPrivatePrefix(["/", "private", "var", "folders", "x"]),
            ["/", "var", "folders", "x"]
        )
        XCTAssertEqual(
            LibraryPathNormalizer.strippingPrivatePrefix(["/", "Volumes", "Archive"]),
            ["/", "Volumes", "Archive"]
        )

        XCTAssertEqual(
            LibraryPathNormalizer.relativePath(
                of: "/private/var/tmp/Dest/2025/Photos/IMG_1.JPG",
                under: "/var/tmp/dest"
            ),
            "2025/Photos/IMG_1.JPG"
        )
        XCTAssertNil(LibraryPathNormalizer.relativePath(of: "/Volumes/Other/IMG.JPG", under: "/Volumes/Lib"))
        XCTAssertNil(LibraryPathNormalizer.relativePath(of: "/Volumes/Lib", under: "/Volumes/Lib"))
        XCTAssertNil(LibraryPathNormalizer.relativePath(of: "/Volumes/Lib/../Other/IMG.JPG", under: "/Volumes/Lib"))
        XCTAssertNil(LibraryPathNormalizer.relativePath(of: "", under: "/Volumes/Lib"))
        XCTAssertNil(LibraryPathNormalizer.relativePath(of: "/Volumes/Lib/IMG.JPG", under: ""))
    }

    func testLookupKeyIdempotenceAndCaseNFCInvarianceProperty() {
        var rng = SplitMix64RNG(seed: 0xF110_2026_0003)
        let segments = ["Alpha", "beta", "Caf\u{00E9}", "Cafe\u{0301}", "2025", "IMG_0001.DNG", "Photos", "raw"]

        for _ in 0..<200 {
            let count = Int(rng.next() % 5) + 1
            var components: [String] = []
            for _ in 0..<count {
                let raw = segments[Int(rng.next() % UInt64(segments.count))]
                components.append(rng.next().isMultiple(of: 2) ? raw.uppercased() : raw.lowercased())
            }
            let path = "/" + components.joined(separator: "/")
            let nfdPath = path.decomposedStringWithCanonicalMapping
            let key1 = LibraryPathNormalizer.caseInsensitiveLookupKey(path)
            let key2 = LibraryPathNormalizer.caseInsensitiveLookupKey(nfdPath)
            let key3 = LibraryPathNormalizer.caseInsensitiveLookupKey(key1)

            XCTAssertEqual(key1, key2, "Lookup key must be NFC/NFD invariant for \(path)")
            XCTAssertEqual(key1, key3, "Lookup key must be idempotent for \(path)")
        }
    }

    // MARK: - ISO8601TimestampParser

    func testISO8601TimestampParser() throws {
        let fractional = try XCTUnwrap(ISO8601TimestampParser.parse("2025-05-10T14:22:33.456Z"))
        let whole = try XCTUnwrap(ISO8601TimestampParser.parse("2025-05-10T14:22:33Z"))
        let offset = try XCTUnwrap(ISO8601TimestampParser.parse("2025-05-10T16:22:33+02:00"))

        XCTAssertEqual(fractional.timeIntervalSince(whole), 0.456, accuracy: 0.001)
        XCTAssertEqual(offset.timeIntervalSince(whole), 0, accuracy: 0.001)
        XCTAssertNil(ISO8601TimestampParser.parse("not-a-timestamp"))
        XCTAssertNil(ISO8601TimestampParser.parse(""))
    }

    // MARK: - ReceiptJSONParsing

    func testReceiptJSONParsingHelpers() {
        XCTAssertEqual(
            ReceiptJSONParsing.trimTrailingLineEndings(Data("hello\r\n".utf8)),
            Data("hello".utf8)
        )
        XCTAssertEqual(
            ReceiptJSONParsing.trimTrailingLineEndings(Data("hello\n\n".utf8)),
            Data("hello".utf8)
        )

        XCTAssertEqual(ReceiptJSONParsing.strictBool(true), true)
        XCTAssertEqual(ReceiptJSONParsing.strictBool(false), false)
        XCTAssertEqual(ReceiptJSONParsing.strictBool(NSNumber(value: true)), true)
        XCTAssertNil(ReceiptJSONParsing.strictBool(NSNumber(value: 1)))
        XCTAssertNil(ReceiptJSONParsing.strictBool(NSNumber(value: 0)))
        XCTAssertNil(ReceiptJSONParsing.strictBool("true"))
        XCTAssertNil(ReceiptJSONParsing.strictBool(nil))
    }

    func testParseSessionStartedEnvelopeValidAndErrors() {
        let valid = Data(#"{"event_type":"SESSION_STARTED","session_id":"s1","timestamp":"2025-05-10T14:22:33.123Z","data":{"path_scheme":"YYYY/YYYYMM"}}"#.utf8)
        guard case .parsed(let envelope) = ReceiptJSONParsing.parseSessionStartedEnvelope(valid) else {
            return XCTFail("Expected valid SESSION_STARTED envelope")
        }
        XCTAssertEqual(envelope.sessionID, "s1")
        XCTAssertEqual(envelope.data["path_scheme"] as? String, "YYYY/YYYYMM")

        let cases: [(Data, String)] = [
            (Data("\r\n".utf8), "empty receipt header"),
            (Data("{bad".utf8), "invalid JSON in receipt header"),
            (Data(#"{"event_type":"OTHER"}"#.utf8), "first receipt event is not SESSION_STARTED"),
            (Data(#"{"event_type":"SESSION_STARTED","session_id":"  "}"#.utf8), "missing session_id in SESSION_STARTED"),
            (Data(#"{"event_type":"SESSION_STARTED","session_id":"s1","timestamp":"bad"}"#.utf8), "missing or invalid timestamp in SESSION_STARTED"),
            (Data(#"{"event_type":"SESSION_STARTED","session_id":"s1","timestamp":"2025-05-10T14:22:33Z"}"#.utf8), "missing data object in SESSION_STARTED"),
        ]
        for (input, expectedReason) in cases {
            switch ReceiptJSONParsing.parseSessionStartedEnvelope(input) {
            case .parsed:
                XCTFail("Expected unreadable reason '\(expectedReason)'")
            case .unreadable(let reason):
                XCTAssertEqual(reason, expectedReason)
            }
        }
    }

    // MARK: - BinaryReader & BinaryStringDecoder

    func testBinaryReaderHandlesNonZeroStartIndexAndBounds() {
        let raw = Data([0xAA, 0xBB, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        let slice = raw[2..<raw.endIndex]
        XCTAssertNotEqual(slice.startIndex, 0)

        XCTAssertEqual(BinaryReader.readUInt16BE(slice, at: 0), 0x0102)
        XCTAssertEqual(BinaryReader.readUInt16LE(slice, at: 0), 0x0201)
        XCTAssertEqual(BinaryReader.readUInt32BE(slice, at: 0), 0x01020304)
        XCTAssertEqual(BinaryReader.readUInt32(slice, at: 0, order: .littleEndian), 0x04030201)
        XCTAssertEqual(BinaryReader.readUInt64BE(slice, at: 0), 0x0102030405060708)

        XCTAssertNil(BinaryReader.readUInt16BE(slice, at: -1))
        XCTAssertNil(BinaryReader.readUInt32BE(slice, at: 5))
        XCTAssertNil(BinaryReader.readUInt64BE(slice, at: 1))
        XCTAssertNil(BinaryReader.readUInt32BE(slice, at: Int.max))
    }

    func testBinaryStringDecoderTruncatesAtNulAndControlBytes() {
        let nulData = Data("  SM-A546B\0GARBAGE".utf8)
        XCTAssertEqual(BinaryStringDecoder.nulTerminatedUTF8(nulData), "SM-A546B")

        let slice = Data([0xFF, 0xFF]) + nulData
        XCTAssertEqual(
            BinaryStringDecoder.nulTerminatedUTF8(slice[2..<slice.endIndex], at: 0, length: nulData.count),
            "SM-A546B"
        )
        XCTAssertNil(BinaryStringDecoder.nulTerminatedUTF8(slice, at: 0, length: 0))
        XCTAssertNil(BinaryStringDecoder.nulTerminatedUTF8(slice, at: 100, length: 4))

        let asciiBytes = Data([0x41, 0x42, 0x43, 0x01, 0x44, 0x45])
        XCTAssertEqual(BinaryStringDecoder.printableASCII(in: asciiBytes, from: 0, maxLength: 6), "ABC")
        XCTAssertNil(BinaryStringDecoder.printableASCII(in: asciiBytes, from: 3, maxLength: 3))
    }

    func testSamsungSmtaAndGarminDecodersHandleNulAndZeroSize() {
        let smtaDecoder = SamsungSmtaMetadataDecoder()
        // FullBox header (4 bytes) + mdln entry with trailing NUL bytes.
        let modelBytes = Data("SM-S928B\0\0\0".utf8)
        let entrySize = UInt32(8 + modelBytes.count).bigEndian
        var smtaPayload = Data([0, 0, 0, 0])
        withUnsafeBytes(of: entrySize) { smtaPayload.append(contentsOf: $0) }
        smtaPayload.append(Data("mdln".utf8))
        smtaPayload.append(modelBytes)
        let smtaResult = smtaDecoder.decode(smtaPayload)
        XCTAssertEqual(smtaResult.make, "Samsung")
        XCTAssertEqual(smtaResult.model, "SM-S928B")

        // declaredSize == 0 extends to end of payload (via ISOBMFFBoxWalker.childBoxes).
        var zeroSizePayload = Data([0, 0, 0, 0, 0, 0, 0, 0])
        zeroSizePayload.append(Data("mdln".utf8))
        zeroSizePayload.append(modelBytes)
        let zeroSizeResult = smtaDecoder.decode(zeroSizePayload)
        XCTAssertEqual(zeroSizeResult.make, "Samsung")
        XCTAssertEqual(zeroSizeResult.model, "SM-S928B")

        let garminDecoder = GarminUdtaUuidDecoder()
        let garminModel = Data("VIRB Ultra\0EXTRA".utf8)
        var garminPayload = Data(repeating: 0, count: 8)
        garminPayload.append(UInt8(garminModel.count))
        garminPayload.append(garminModel)
        let garminResult = garminDecoder.decode(garminPayload)
        XCTAssertEqual(garminResult.make, "Garmin")
        XCTAssertEqual(garminResult.model, "VIRB Ultra")
    }

    // MARK: - CameraLabeler, isOpaqueModelCode, UnicodeScalarSafety

    func testCameraLabelerSanitizedFolderLabelAndOpaqueModelCode() {
        XCTAssertEqual(CameraLabeler.sanitizedFolderLabel("  Sony A7 IV  "), "sony-a7-iv")
        XCTAssertEqual(CameraLabeler.sanitizedFolderLabel("___"), CameraLabeler.unknownLabel)
        XCTAssertEqual(CameraLabeler.sanitizedFolderLabel("日本語"), CameraLabeler.unknownLabel)

        XCTAssertTrue(CameraIdentityResolver.isOpaqueModelCode("FC8482"))
        XCTAssertTrue(CameraIdentityResolver.isOpaqueModelCode("AC006"))
        XCTAssertTrue(CameraIdentityResolver.isOpaqueModelCode("PP-101"))
        XCTAssertFalse(CameraIdentityResolver.isOpaqueModelCode("ILCE-7M4"))
        XCTAssertFalse(CameraIdentityResolver.isOpaqueModelCode("A123"))
        XCTAssertFalse(CameraIdentityResolver.isOpaqueModelCode("AB12"))
        XCTAssertFalse(CameraIdentityResolver.isOpaqueModelCode("Canon EOS R5"))
        XCTAssertFalse(CameraIdentityResolver.isOpaqueModelCode("α7III"))
    }

    func testUnicodeScalarSafety() {
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{0000}"))
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{001B}"))
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{007F}"))
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{009B}"))
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{202E}"))
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{2066}"))
        XCTAssertTrue(UnicodeScalarSafety.isControlOrBidiScalar("\u{2028}"))

        XCTAssertFalse(UnicodeScalarSafety.isControlOrBidiScalar("A"))
        XCTAssertFalse(UnicodeScalarSafety.isControlOrBidiScalar(" "))
        XCTAssertFalse(UnicodeScalarSafety.isControlOrBidiScalar("é"))
    }

    // MARK: - MediaCandidate summary date range

    func testMediaCandidateCaptureDateTimeAndSummaryDateRange() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_100_000)
        let t3 = Date(timeIntervalSince1970: 1_700_200_000)
        let t4 = Date(timeIntervalSince1970: 1_700_300_000)

        let datedPhoto = MediaCandidate(
            absolutePath: "/card/DCIM/100/DATED.JPG",
            relativePath: "DCIM/100/DATED.JPG",
            mediaType: .photo,
            sizeBytes: 10,
            mtime: t4,
            photoMetadata: PhotoMetadata(
                captureDateTime: t2,
                captureDateSource: .dateTimeOriginal,
                cameraMake: nil,
                cameraModel: nil,
                cameraSerial: nil
            )
        )
        let undatedPhoto = MediaCandidate(
            absolutePath: "/card/DCIM/100/UNDATED.JPG",
            relativePath: "DCIM/100/UNDATED.JPG",
            mediaType: .photo,
            sizeBytes: 10,
            mtime: t1,
            photoMetadata: PhotoMetadata(
                captureDateTime: nil,
                captureDateSource: .missing,
                cameraMake: nil,
                cameraModel: nil,
                cameraSerial: nil
            )
        )
        let video = MediaCandidate(
            absolutePath: "/card/DCIM/100/CLIP.MP4",
            relativePath: "DCIM/100/CLIP.MP4",
            mediaType: .video,
            sizeBytes: 20,
            mtime: t1,
            videoMetadata: VideoMetadata(
                captureDateTime: t3,
                captureDateSource: .creationTime,
                usedFallback: false
            )
        )
        let audio = MediaCandidate(
            absolutePath: "/card/REC/TAKE.WAV",
            relativePath: "REC/TAKE.WAV",
            mediaType: .audio,
            sizeBytes: 30,
            mtime: t4,
            audioMetadata: AudioMetadata(
                captureDateTime: t4,
                captureDateSource: .mtimeFallback,
                usedFallback: true
            )
        )

        XCTAssertEqual(datedPhoto.captureDateTime, t2)
        XCTAssertNil(undatedPhoto.captureDateTime)
        XCTAssertEqual(undatedPhoto.summaryDate, t1)
        XCTAssertEqual(video.captureDateTime, t3)
        XCTAssertEqual(audio.captureDateTime, t4)

        XCTAssertNil(MediaCandidate.summaryDateRange(for: []))

        let undatedRange = MediaCandidate.summaryDateRange(for: [undatedPhoto])
        XCTAssertEqual(undatedRange?.start, t1)
        XCTAssertEqual(undatedRange?.end, t1)

        // Undated photo mtime (t1) extends the lower bound below datedPhoto (t2).
        let mixedRange = MediaCandidate.summaryDateRange(for: [datedPhoto, undatedPhoto, video])
        XCTAssertEqual(mixedRange?.start, t1)
        XCTAssertEqual(mixedRange?.end, t3)
    }
}
