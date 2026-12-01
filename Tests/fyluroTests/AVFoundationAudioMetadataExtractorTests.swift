import Foundation
import XCTest
@testable import FyluroCore

final class AVFoundationAudioMetadataExtractorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AVFoundationAudioMetadataExtractorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testExtractFallsBackToMtimeWhenNoEmbeddedCreationDateIsReadable() throws {
        let tempURL = tempRoot.appendingPathComponent("corrupt.wav", isDirectory: false)
        try Data("not a real audio container".utf8).write(to: tempURL)

        let fallbackMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let metadata = AVFoundationAudioMetadataExtractor().extract(from: tempURL, fallbackMtime: fallbackMtime)

        XCTAssertEqual(metadata.captureDateTime, fallbackMtime)
        XCTAssertEqual(metadata.captureDateSource, .mtimeFallback)
        XCTAssertTrue(metadata.usedFallback)
    }

    func testExtractReadsEmbeddedCreationTimeFromSyntheticM4A() throws {
        let expectedDate = try makeUTCDate(year: 2026, month: 7, day: 16, hour: 5, minute: 48, second: 57)
        let m4aURL = tempRoot.appendingPathComponent("iphone recording.m4a", isDirectory: false)
        try makeSyntheticM4A(creationDate: expectedDate, mvhdVersion: 0).write(to: m4aURL)

        let fallbackMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let metadata = AVFoundationAudioMetadataExtractor().extract(from: m4aURL, fallbackMtime: fallbackMtime)

        XCTAssertEqual(metadata.captureDateSource, .creationTime)
        XCTAssertFalse(metadata.usedFallback)
        XCTAssertEqual(metadata.captureDateTime, expectedDate)
    }

    func testExtractReadsEmbeddedCreationTimeFromSyntheticM4AVersion1() throws {
        let expectedDate = try makeUTCDate(year: 2026, month: 7, day: 16, hour: 5, minute: 48, second: 57)
        let m4aURL = tempRoot.appendingPathComponent("recording-v1.m4a", isDirectory: false)
        try makeSyntheticM4A(creationDate: expectedDate, mvhdVersion: 1).write(to: m4aURL)

        let fallbackMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let metadata = AVFoundationAudioMetadataExtractor().extract(from: m4aURL, fallbackMtime: fallbackMtime)

        XCTAssertEqual(metadata.captureDateSource, .creationTime)
        XCTAssertFalse(metadata.usedFallback)
        XCTAssertEqual(metadata.captureDateTime, expectedDate)
    }

    func testExtractFallsBackToMtimeForSyntheticWAV() throws {
        let wavURL = tempRoot.appendingPathComponent("DJI_20240126093104_0012_D.WAV", isDirectory: false)
        try makeSyntheticWAV().write(to: wavURL)

        let fallbackMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let metadata = AVFoundationAudioMetadataExtractor().extract(from: wavURL, fallbackMtime: fallbackMtime)

        XCTAssertEqual(metadata.captureDateSource, .mtimeFallback)
        XCTAssertTrue(metadata.usedFallback)
        XCTAssertEqual(metadata.captureDateTime, fallbackMtime)
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) throws -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return try XCTUnwrap(calendar.date(from: components))
    }

    private func makeSyntheticM4A(creationDate: Date, mvhdVersion: UInt8) -> Data {
        func isoBox(_ type: String, payload: Data) -> Data {
            var box = Data()
            var sizeBE = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &sizeBE) { box.append(contentsOf: $0) }
            box.append(Data(type.utf8))
            box.append(payload)
            return box
        }
        func appendU16BE(_ value: UInt16, to data: inout Data) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        func appendU32BE(_ value: UInt32, to data: inout Data) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        func appendU64BE(_ value: UInt64, to data: inout Data) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }

        let macToUnixEpochOffsetSeconds: TimeInterval = 2_082_844_800
        let macSeconds = UInt64(creationDate.timeIntervalSince1970 + macToUnixEpochOffsetSeconds)

        var mvhdPayload = Data([mvhdVersion, 0, 0, 0])
        if mvhdVersion == 1 {
            appendU64BE(macSeconds, to: &mvhdPayload)
            appendU64BE(macSeconds, to: &mvhdPayload)
            appendU32BE(1000, to: &mvhdPayload)
            appendU64BE(1000, to: &mvhdPayload)
        } else {
            appendU32BE(UInt32(macSeconds), to: &mvhdPayload)
            appendU32BE(UInt32(macSeconds), to: &mvhdPayload)
            appendU32BE(1000, to: &mvhdPayload)
            appendU32BE(1000, to: &mvhdPayload)
        }
        appendU32BE(0x0001_0000, to: &mvhdPayload)
        appendU16BE(0x0100, to: &mvhdPayload)
        mvhdPayload.append(Data(repeating: 0, count: 10))
        for value: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] {
            appendU32BE(value, to: &mvhdPayload)
        }
        mvhdPayload.append(Data(repeating: 0, count: 24))
        appendU32BE(2, to: &mvhdPayload)

        let ftyp = isoBox("ftyp", payload: Data("M4A \0\0\0\0M4A mp42isom".utf8))
        let mvhd = isoBox("mvhd", payload: mvhdPayload)
        let moov = isoBox("moov", payload: mvhd)
        return ftyp + moov
    }

    private func makeSyntheticWAV() -> Data {
        func appendU16LE(_ value: UInt16, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU32LE(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        var fmt = Data("fmt ".utf8)
        appendU32LE(16, to: &fmt)
        appendU16LE(1, to: &fmt)
        appendU16LE(1, to: &fmt)
        appendU32LE(48_000, to: &fmt)
        appendU32LE(96_000, to: &fmt)
        appendU16LE(2, to: &fmt)
        appendU16LE(16, to: &fmt)

        let samples = Data(repeating: 0, count: 4)
        var dataChunk = Data("data".utf8)
        appendU32LE(UInt32(samples.count), to: &dataChunk)
        dataChunk.append(samples)

        let riffBody = Data("WAVE".utf8) + fmt + dataChunk
        var out = Data("RIFF".utf8)
        appendU32LE(UInt32(riffBody.count), to: &out)
        out.append(riffBody)
        return out
    }
}
