import Foundation
import XCTest
@testable import FyluroCore

final class EmbeddedPhotoMetadataTextParserTests: XCTestCase {
    private let parser = EmbeddedPhotoMetadataTextParser()

    func testAcceptsValuesAt128UTF8ByteBoundary() {
        let model = String(repeating: "A", count: 128)
        let serial = String(repeating: "B", count: 128)
        let rawText = """
        <rdf:Description xmp:ProductName="\(model)" aux:CameraSerialNumber="\(serial)"/>
        """

        let snapshot = parser.parse(rawText: rawText)
        XCTAssertEqual(snapshot.productName, model)
        XCTAssertEqual(snapshot.cameraSerial, serial)
    }

    func testRejectsASCIIAndMultiByteValuesOver128UTF8Bytes() {
        let asciiTooLong = String(repeating: "A", count: 129)
        let asciiSnapshot = parser.parse(rawText: """
        <xmp:ProductName>\(asciiTooLong)</xmp:ProductName>
        <aux:CameraSerialNumber>\(asciiTooLong)</aux:CameraSerialNumber>
        """)
        XCTAssertNil(asciiSnapshot.productName)
        XCTAssertNil(asciiSnapshot.cameraSerial)

        // 65 copies of "é" has 65 Characters but 130 UTF-8 bytes.
        let multiByteTooLong = String(repeating: "é", count: 65)
        XCTAssertEqual(multiByteTooLong.count, 65)
        XCTAssertEqual(multiByteTooLong.utf8.count, 130)
        let multiByteSnapshot = parser.parse(rawText: """
        <rdf:Description xmp:ProductName="\(multiByteTooLong)" aux:CameraSerialNumber="\(multiByteTooLong)"/>
        """)
        XCTAssertNil(multiByteSnapshot.productName)
        XCTAssertNil(multiByteSnapshot.cameraSerial)
    }

    func testRejectsPlaceholderSerialNumbersInAttributeAndElementForms() {
        let placeholders = ["0", "4294967295", "00000000", "99999999"]

        for serial in placeholders {
            let attrSnapshot = parser.parse(rawText: #"<rdf:Description aux:CameraSerialNumber="\#(serial)"/>"#)
            XCTAssertNil(attrSnapshot.cameraSerial, "Expected attribute placeholder \(serial) to be rejected")

            let elementSnapshot = parser.parse(rawText: "<aux:CameraSerialNumber>\(serial)</aux:CameraSerialNumber>")
            XCTAssertNil(elementSnapshot.cameraSerial, "Expected element placeholder \(serial) to be rejected")
        }
    }

    func testAcceptsValidNonPlaceholderSerialNumbers() {
        let validSerials = ["SN0099", "12345678"]

        for serial in validSerials {
            let attrSnapshot = parser.parse(rawText: #"<rdf:Description aux:CameraSerialNumber="\#(serial)"/>"#)
            XCTAssertEqual(attrSnapshot.cameraSerial, serial)

            let elementSnapshot = parser.parse(rawText: "<aux:CameraSerialNumber>\(serial)</aux:CameraSerialNumber>")
            XCTAssertEqual(elementSnapshot.cameraSerial, serial)
        }
    }
}
