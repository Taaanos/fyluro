import Foundation
#if canImport(AVFoundation)
import AVFoundation
import os
#endif

/// Extracts audio capture-date metadata. Tries AVFoundation's metadata-item
/// APIs first (the `com.apple.quicktime.creationdate`-style tag real Camera/
/// Voice-Memos recordings duplicate into `udta`), then falls back to reading
/// the mandatory ISO-BMFF `moov/mvhd` box's `creation_time` field directly --
/// AVFoundation's metadata-item surface only exposes *extra* tags, not this
/// structural header field every valid MP4/M4A carries, so a file with no
/// redundant `udta` tag (confirmed on a real fixture) would otherwise report
/// no embedded date at all despite `exiftool`/`ffprobe` reading one reliably.
/// Deliberately narrow in scope compared to `AVFoundationVideoMetadataExtractor`:
/// no vendor-atom decoding, no camera make/model resolution -- standalone
/// audio is not subject to camera/device inference in v1 (ROL-6 Section 6).
public struct AVFoundationAudioMetadataExtractor: AudioMetadataExtracting {
    public init() {}

    public func extract(from fileURL: URL, fallbackMtime: Date) -> AudioMetadata {
        if let captureDateTime = embeddedCreationDate(from: fileURL) {
            return AudioMetadata(
                captureDateTime: captureDateTime,
                captureDateSource: .creationTime,
                usedFallback: false
            )
        }

        return AudioMetadata(
            captureDateTime: fallbackMtime,
            captureDateSource: .mtimeFallback,
            usedFallback: true
        )
    }

    private func embeddedCreationDate(from fileURL: URL) -> Date? {
        if let date = avMetadataCreationDate(from: fileURL) {
            return date
        }
        return ISOBMFFMovieHeaderCreationTimeReader().creationDate(fileURL: fileURL)
    }

    private func avMetadataCreationDate(from fileURL: URL) -> Date? {
        #if canImport(AVFoundation)
        // Bridge AVFoundation's macOS 13+ async metadata APIs into the synchronous
        // extractor protocol. Production callers run scanning on dedicated threads
        // (CLI, IngestSession.begin, and launcher DispatchQueue) so waiting here
        // does not starve the Swift-concurrency cooperative pool.
        let resultLock = OSAllocatedUnfairLock<Date?>(initialState: nil)
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            let date = await Self.loadAVMetadataCreationDate(from: fileURL)
            resultLock.withLock { $0 = date }
            semaphore.signal()
        }
        semaphore.wait()
        return resultLock.withLock { $0 }
        #else
        return nil
        #endif
    }

    #if canImport(AVFoundation)
    private static func loadAVMetadataCreationDate(from fileURL: URL) async -> Date? {
        let asset = AVURLAsset(url: fileURL)

        if let commonMetadata = try? await asset.load(.commonMetadata),
           let date = await creationDate(in: commonMetadata)
        {
            return date
        }

        let formats = (try? await asset.load(.availableMetadataFormats)) ?? []
        for format in formats {
            if let items = try? await asset.loadMetadata(for: format),
               let date = await creationDate(in: items)
            {
                return date
            }
        }
        return nil
    }

    private static func creationDate(in items: [AVMetadataItem]) async -> Date? {
        for item in items where isCreationDateItem(item) {
            if let date = (try? await item.load(.dateValue)) ?? nil {
                return date
            }
            if let raw = (try? await item.load(.stringValue)) ?? nil,
               let parsed = VideoCreationDateParser().parse(raw)
            {
                return parsed
            }
        }
        return nil
    }

    private static func isCreationDateItem(_ item: AVMetadataItem) -> Bool {
        if item.commonKey?.rawValue.lowercased() == "creationdate" {
            return true
        }
        if let identifier = item.identifier?.rawValue.lowercased(),
           identifier.contains("creationdate") || identifier.contains("creation_time")
        {
            return true
        }
        if let key = item.key as? String {
            let normalized = key.lowercased()
            return normalized.contains("creationdate") || normalized.contains("creation_time")
        }
        return false
    }
    #endif
}
