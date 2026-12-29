import CommonCrypto
import Foundation

struct StreamingSHA256Hasher {
    private var context = CC_SHA256_CTX()

    init() {
        CC_SHA256_Init(&context)
    }

    mutating func update(bytes: [UInt8], count: Int) {
        guard count > 0 else {
            return
        }
        bytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return
            }
            update(pointer: UnsafeRawPointer(baseAddress), count: count)
        }
    }

    mutating func update(data: Data) {
        guard !data.isEmpty else {
            return
        }
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }
            update(pointer: baseAddress, count: rawBuffer.count)
        }
    }

    mutating func update(pointer: UnsafeRawPointer, count: Int) {
        guard count > 0 else {
            return
        }
        let maxChunkSize = Int(UInt32.max)
        var offset = 0
        while offset < count {
            let chunkCount = min(maxChunkSize, count - offset)
            CC_SHA256_Update(&context, pointer.advanced(by: offset), CC_LONG(chunkCount))
            offset += chunkCount
        }
    }

    mutating func finalizeHex() -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func hashHex(_ data: Data) -> String {
        var hasher = StreamingSHA256Hasher()
        hasher.update(data: data)
        return hasher.finalizeHex()
    }

    static func hashFileDescriptor(
        _ fd: Int32,
        chunkSize: Int,
        initialBytes: Data? = nil,
        shouldCancel: (() -> Bool)? = nil,
        onCancelled: (() -> Error)? = nil,
        onChunkRead: ((_ chunkBytes: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) throws -> (hash: String, bytesRead: Int64) {
        var buffer = [UInt8](repeating: 0, count: max(1, chunkSize))
        return try hashFileDescriptor(
            fd,
            buffer: &buffer,
            initialBytes: initialBytes,
            shouldCancel: shouldCancel,
            onCancelled: onCancelled,
            onChunkRead: onChunkRead
        )
    }

    static func hashFileDescriptor(
        _ fd: Int32,
        buffer: inout [UInt8],
        initialBytes: Data? = nil,
        shouldCancel: (() -> Bool)? = nil,
        onCancelled: (() -> Error)? = nil,
        onChunkRead: ((_ chunkBytes: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) throws -> (hash: String, bytesRead: Int64) {
        if buffer.isEmpty {
            buffer = [0]
        }

        var hasher = StreamingSHA256Hasher()
        var totalBytes: Int64 = 0

        if let initialBytes, !initialBytes.isEmpty {
            hasher.update(data: initialBytes)
            totalBytes += Int64(initialBytes.count)
        }

        while true {
            if shouldCancel?() == true {
                throw onCancelled?() ?? CancellationError()
            }

            let bytesRead = try POSIXFileIO.readChunk(from: fd, into: &buffer)
            if bytesRead == 0 {
                break
            }

            hasher.update(bytes: buffer, count: bytesRead)
            let chunkBytes = Int64(bytesRead)
            totalBytes += chunkBytes
            onChunkRead?(chunkBytes, totalBytes)
        }

        return (hash: hasher.finalizeHex(), bytesRead: totalBytes)
    }
}
