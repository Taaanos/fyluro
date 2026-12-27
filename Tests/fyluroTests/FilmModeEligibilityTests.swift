import XCTest
@testable import FyluroCore

final class FilmModeEligibilityTests: XCTestCase {
    func testWritablePhotoFormatsBypassDuplicateCheckOnlyWhenFilmModeActive() {
        let writablePaths = [
            "DCIM/100/IMG_0001.jpg",
            "DCIM/100/IMG_0002.JPG",
            "DCIM/100/IMG_0003.jpeg",
            "DCIM/100/IMG_0004.JPEG",
            "DCIM/100/IMG_0005.tif",
            "DCIM/100/IMG_0006.tiff",
            "DCIM/100/IMG_0007.TIFF",
            "DCIM/100/IMG_0008.heic",
            "DCIM/100/IMG_0009.HEIC",
            "DCIM/100/IMG_0010.png",
            "DCIM/100/IMG_0011.PnG",
        ]

        for path in writablePaths {
            XCTAssertTrue(
                FilmModeEligibility.isWritablePhoto(mediaType: .photo, relativePath: path),
                "Expected writable photo: \(path)"
            )
            XCTAssertTrue(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .photo,
                    relativePath: path
                ),
                "Expected bypass when Film Mode active: \(path)"
            )
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: false,
                    mediaType: .photo,
                    relativePath: path
                ),
                "Expected no bypass when Film Mode inactive: \(path)"
            )
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .video,
                    relativePath: path
                )
            )
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .audio,
                    relativePath: path
                )
            )
        }
    }

    func testRAWNonWritableSidecarsAndEdgeCasesDeduplicateNormally() {
        for rawExt in PhotoCompressionClassifier.rawExtensions.sorted() {
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .photo,
                    relativePath: "DCIM/100/IMG_0001.\(rawExt)"
                ),
                "RAW extension must not bypass duplicate check: .\(rawExt)"
            )
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .photo,
                    relativePath: "DCIM/100/IMG_0001.\(rawExt.uppercased())"
                )
            )
        }

        for sidecarExt in MediaSidecarSupport.transferExtensions.sorted() {
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .photo,
                    relativePath: "DCIM/100/IMG_0001.\(sidecarExt)"
                ),
                "Sidecar extension must not bypass duplicate check: .\(sidecarExt)"
            )
        }

        let excludedPaths = [
            "DCIM/100/IMG_0001.heif",
            "DCIM/100/IMG_0002.gif",
            "DCIM/100/IMG_0003.bmp",
            "DCIM/100/IMG_0004.jxl",
            "DCIM/100/IMG_0005",
            "DCIM/100/IMG_0006.jpg.xmp",
            "DCIM/100/IMG_0007.jpg.cr2",
            "DCIM/100/IMG_0008.mp4",
        ]
        for path in excludedPaths {
            XCTAssertFalse(
                FilmModeEligibility.shouldBypassDuplicateCheck(
                    filmModeActive: true,
                    mediaType: .photo,
                    relativePath: path
                ),
                "Excluded path must not bypass duplicate check: \(path)"
            )
        }
    }
}
