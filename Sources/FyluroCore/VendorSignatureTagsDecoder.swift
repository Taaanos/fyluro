import Foundation

/// Decodes the `moov/udta/TAGS` atom: a fixed binary block whose leading
/// bytes are a vendor signature string that doubles as the Make, with the
/// model at a vendor-specific offset (ported facts: exiftool QuickTime.pm
/// %UserData TAGS dispatch + the per-vendor MOV tables in FujiFilm.pm,
/// Nikon.pm, Olympus.pm, Pentax.pm, Samsung.pm, Kodak.pm, Minolta.pm,
/// Sanyo.pm -- Make is string[21..32] at 0x00; Model, where present, is a
/// string at 0x18 (0x16 for Kodak); Pentax/Minolta/Sanyo carry no usable
/// model in this atom).
struct VendorSignatureTagsDecoder {
    private struct Layout {
        let signature: String
        let modelOffset: Int?
        let modelMaxLength: Int
    }

    /// Longer signatures first so "KONICA MINOLTA ..." wins over "MINOLTA ...".
    private static let layouts: [Layout] = [
        Layout(signature: "KONICA MINOLTA DIGITAL CAMERA", modelOffset: nil, modelMaxLength: 0),
        Layout(signature: "FUJIFILM DIGITAL CAMERA", modelOffset: 0x18, modelMaxLength: 16),
        Layout(signature: "NIKON DIGITAL CAMERA", modelOffset: 0x18, modelMaxLength: 24),
        Layout(signature: "OLYMPUS DIGITAL CAMERA", modelOffset: 0x18, modelMaxLength: 24),
        Layout(signature: "SAMSUNG DIGITAL CAMERA", modelOffset: 0x18, modelMaxLength: 16),
        Layout(signature: "EASTMAN KODAK COMPANY", modelOffset: 0x16, modelMaxLength: 42),
        Layout(signature: "PENTAX DIGITAL CAMERA", modelOffset: nil, modelMaxLength: 0),
        Layout(signature: "MINOLTA DIGITAL CAMERA", modelOffset: nil, modelMaxLength: 0),
        Layout(signature: "SANYO DIGITAL CAMERA", modelOffset: nil, modelMaxLength: 0),
    ]

    private static let makeMaxLength = 32

    func decode(_ payload: Data) -> (make: String?, model: String?, serial: String?) {
        let bytes = BinaryReader.rebased(payload)

        guard let layout = Self.layouts.first(where: { bytes.starts(with: Data($0.signature.utf8)) }) else {
            return (make: nil, model: nil, serial: nil)
        }

        // The make field is the signature string itself (matches what
        // exiftool reports, e.g. "PENTAX DIGITAL CAMERA").
        let make = BinaryStringDecoder.printableASCII(in: bytes, from: 0, maxLength: Self.makeMaxLength)
        var model: String?
        if let modelOffset = layout.modelOffset {
            model = BinaryStringDecoder.printableASCII(in: bytes, from: modelOffset, maxLength: layout.modelMaxLength)
        }
        return (make: make, model: model, serial: nil)
    }
}
