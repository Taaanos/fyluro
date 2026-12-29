import Foundation

/// Decodes the Panasonic/Leica `moov/udta/PANA` (and `LEIC`) atom: a fixed
/// binary block (ported facts: exiftool Panasonic.pm %PANA). Leica payloads
/// start with the make string ("LEICA...") at 0x00 with the model at 0x16;
/// Panasonic payloads carry no make string -- the atom itself is the vendor
/// evidence -- with the model at 0x04, or at 0x0C on models like the FZ1000.
struct PanasonicPANAMetadataDecoder {
    private static let leicaMakeOffset = 0
    private static let leicaMakeMaxLength = 22
    private static let leicaModelOffset = 0x16
    private static let leicaModelMaxLength = 30
    private static let panasonicModelOffsets = [0x04, 0x0C]
    private static let panasonicModelMaxLength = 16
    /// exiftool requires 6 leading non-NUL bytes before trusting a model
    /// field; mirror that so structured garbage doesn't become a label.
    private static let minimumModelLength = 6

    func decode(_ payload: Data) -> (make: String?, model: String?, serial: String?) {
        let bytes = BinaryReader.rebased(payload)

        if bytes.starts(with: Data("LEICA".utf8)) {
            let make = BinaryStringDecoder.printableASCII(in: bytes, from: Self.leicaMakeOffset, maxLength: Self.leicaMakeMaxLength)
            let model = BinaryStringDecoder.printableASCII(in: bytes, from: Self.leicaModelOffset, maxLength: Self.leicaModelMaxLength)
            return (make: make, model: model, serial: nil)
        }

        for offset in Self.panasonicModelOffsets {
            if let model = BinaryStringDecoder.printableASCII(in: bytes, from: offset, maxLength: Self.panasonicModelMaxLength),
               model.count >= Self.minimumModelLength
            {
                return (make: "Panasonic", model: model, serial: nil)
            }
        }

        return (make: nil, model: nil, serial: nil)
    }
}
