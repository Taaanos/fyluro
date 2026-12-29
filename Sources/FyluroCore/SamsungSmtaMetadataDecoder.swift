import Foundation

/// Decodes Samsung's `smta` atom (found at `moov/udta/smta`): a small
/// FullBox (4-byte version+flags prefix, value 0) followed by standard
/// nested `[4-byte size][4-byte FourCC][size-8 bytes value]` sub-entries
/// (`saut`, `mdln`, ...). The `mdln` entry holds the model string, e.g.
/// "SM-A546B". Confirmed byte-for-byte against a real fixture; this reads
/// like the same box-header shape `ISOBMFFBoxWalker` understands, but the
/// payload is already fully in memory here (a few dozen bytes) so it's
/// walked directly rather than round-tripping through a `FileHandle`.
struct SamsungSmtaMetadataDecoder {
    private static let fullBoxHeaderLength = 4
    private static let modelKey = "mdln"

    func decode(_ payload: Data) -> (make: String?, model: String?, serial: String?) {
        guard payload.count > Self.fullBoxHeaderLength else {
            return (make: nil, model: nil, serial: nil)
        }

        let body = payload[(payload.startIndex + Self.fullBoxHeaderLength)..<payload.endIndex]
        for child in ISOBMFFBoxWalker.childBoxes(in: body) where child.type == Self.modelKey {
            if let model = BinaryStringDecoder.nulTerminatedUTF8(child.payload) {
                return (make: "Samsung", model: model, serial: nil)
            }
        }

        return (make: nil, model: nil, serial: nil)
    }
}
