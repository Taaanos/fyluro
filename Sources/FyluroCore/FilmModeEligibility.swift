import Foundation

/// Shared Film Mode duplicate-skip eligibility rule (Option A, I-4, ADR-012).
///
/// Only writable photo formats rewritten by `ImageIOPhotoMetadataWriter`
/// (JPEG, TIFF, HEIC, PNG) bypass duplicate matching when Film Mode is active.
/// RAW photos and photo sidecars keep their original bytes and deduplicate normally.
public enum FilmModeEligibility: Sendable {
    public static let writablePhotoExtensions: Set<String> = [
        "jpg",
        "jpeg",
        "tif",
        "tiff",
        "heic",
        "png",
    ]

    public static func isWritablePhoto(mediaType: MediaType, relativePath: String) -> Bool {
        guard mediaType == .photo else {
            return false
        }
        let ext = (relativePath as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, !MediaSidecarSupport.transferExtensions.contains(ext) else {
            return false
        }
        return writablePhotoExtensions.contains(ext)
    }

    public static func shouldBypassDuplicateCheck(
        filmModeActive: Bool,
        mediaType: MediaType,
        relativePath: String
    ) -> Bool {
        filmModeActive && isWritablePhoto(mediaType: mediaType, relativePath: relativePath)
    }

    public static func shouldBypassDuplicateCheck(
        filmModeActive: Bool,
        candidate: MediaCandidate
    ) -> Bool {
        shouldBypassDuplicateCheck(
            filmModeActive: filmModeActive,
            mediaType: candidate.mediaType,
            relativePath: candidate.relativePath
        )
    }
}
