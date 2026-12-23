import Compression
import Foundation
import SwiftProtobuf

/// Binary codec for `.tachibk` backups.
///
/// A `.tachibk` file is a gzip stream (magic `0x1f 0x8b`) wrapping the Protobuf message
/// `TachibkBackup` (reference schema `Backup`). The codec also accepts raw (non-compressed)
/// Protobuf payloads produced by other tools and legacy backups (`LegacyBackup` root fields).
///
/// Gzip framing is produced with the system Compression framework (raw DEFLATE through
/// `COMPRESSION_ZLIB`) plus a manual RFC 1952 header/trailer (CRC32 + ISIZE), so no extra
/// linker flag is required.
enum BackupCodec {
    static let gzipMagic: [UInt8] = [0x1f, 0x8b]
    /// Upper bound of the decompressed payload, so a hostile gzip header (ISIZE) cannot
    /// request a multi-gigabyte allocation.
    static let maxDecompressedBytes = 128 * 1024 * 1024

    // MARK: - Detection

    static func isGzipped(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == gzipMagic[0] && data[data.startIndex + 1] == gzipMagic[1]
    }

    /// Returns true when the payload looks like a readable JSON document.
    static func isJSON(_ data: Data) -> Bool {
        for byte in data.prefix(64) {
            switch byte {
            case 0x20, 0x09, 0x0a, 0x0d:
                continue
            case 0x7b: // {
                return true
            default:
                return false
            }
        }
        return false
    }

    // MARK: - Protobuf

    /// Serialises a backup to Protobuf and wraps it in a gzip container.
    static func encode(_ backup: TachibkBackup) throws -> Data {
        let protobuf: Data = try backup.serializedBytes()
        return gzipCompress(protobuf)
    }

    /// Parses a gzip or raw Protobuf payload. Legacy root fields are normalised into `TachibkBackup`.
    static func decode(_ data: Data) throws -> TachibkBackup {
        guard !data.isEmpty else { throw BackupError.unreadableFile }
        let raw: Data
        if isGzipped(data) {
            raw = try gunzip(data)
        } else {
            raw = data
        }
        guard !raw.isEmpty else { throw BackupError.invalidArchive }
        if isJSON(raw) {
            throw BackupError.unreadableFile
        }

        if let modern = try? TachibkBackup(serializedBytes: raw) {
            if modern.hasKnownContent {
                return modern
            }
            // Legacy backups only contain fields unknown to the modern root message.
            if let legacy = try? TachibkLegacyBackup(serializedBytes: raw), legacy.hasKnownContent {
                return normalise(legacy)
            }
            // A real empty backup only carries the known `isLegacy` field. Any leftover
            // unknown field means the payload is not a backup of this schema.
            if !modern.unknownFields.data.isEmpty {
                throw BackupError.invalidArchive
            }
            return modern
        }
        if let legacy = try? TachibkLegacyBackup(serializedBytes: raw), legacy.hasKnownContent {
            return normalise(legacy)
        }
        throw BackupError.invalidArchive
    }

    private static func normalise(_ legacy: TachibkLegacyBackup) -> TachibkBackup {
        TachibkBackup(
            backupPreferences: legacy.backupPreferences,
            backupSourcePreferences: legacy.backupSourcePreferences,
            isLegacy: true,
            backupManga: legacy.backupManga,
            backupCategories: legacy.backupCategories,
            backupSources: legacy.backupSources,
            backupExtensions: legacy.backupExtensions,
            backupExtensionRepo: legacy.backupExtensionRepo,
            backupCustomButton: legacy.backupCustomButton,
            backupSavedSearches: legacy.backupSavedSearches,
            backupFeeds: legacy.backupFeeds
        )
    }

    // MARK: - Gzip

    static func gzipCompress(_ input: Data) -> Data {
        var output = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        let deflated = rawDeflate(input)
        output.append(deflated)
        appendLittleEndian(crc32(input), to: &output)
        appendLittleEndian(UInt32(truncatingIfNeeded: input.count), to: &output)
        return output
    }

    static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 0x08 else {
            throw BackupError.invalidArchive
        }
        let flags = bytes[3]
        var headerEnd = 10
        if flags & 0x04 != 0 {
            guard headerEnd + 2 <= bytes.count - 8 else { throw BackupError.invalidArchive }
            let extraLength = Int(bytes[headerEnd]) | (Int(bytes[headerEnd + 1]) << 8)
            headerEnd += 2 + extraLength
        }
        if flags & 0x08 != 0 {
            while headerEnd < bytes.count - 8, bytes[headerEnd] != 0 { headerEnd += 1 }
            headerEnd += 1
        }
        if flags & 0x10 != 0 {
            while headerEnd < bytes.count - 8, bytes[headerEnd] != 0 { headerEnd += 1 }
            headerEnd += 1
        }
        if flags & 0x02 != 0 {
            headerEnd += 2
        }
        guard headerEnd <= bytes.count - 8 else { throw BackupError.invalidArchive }

        let trailerStart = bytes.count - 8
        let expectedCRC = readLittleEndian(bytes, at: trailerStart)
        let expectedSize = readLittleEndian(bytes, at: trailerStart + 4)
        let compressed = [UInt8](bytes[headerEnd..<trailerStart])

        if expectedSize == 0 {
            guard expectedCRC == 0 else { throw BackupError.invalidArchive }
            return Data()
        }

        let capacity = Int(expectedSize)
        guard capacity <= maxDecompressedBytes else {
            throw BackupError.invalidArchive
        }
        var destination = Data(count: capacity)
        let decoded: Int = compressed.withUnsafeBufferPointer { source in
            destination.withUnsafeMutableBytes { target -> Int in
                guard let src = source.baseAddress, let dst = target.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(dst, capacity, src, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == capacity else {
            throw BackupError.invalidArchive
        }
        guard crc32(destination) == expectedCRC else {
            throw BackupError.invalidArchive
        }
        return destination
    }

    private static func rawDeflate(_ input: Data) -> Data {
        if input.isEmpty {
            // Valid raw DEFLATE stream for an empty payload (final stored block, length 0).
            return Data([0x03, 0x00])
        }
        var capacity = max(128, input.count + input.count / 8 + 128)
        for _ in 0..<6 {
            var output = Data(count: capacity)
            let written: Int = input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { target -> Int in
                    guard let src = source.bindMemory(to: UInt8.self).baseAddress,
                          let dst = target.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return compression_encode_buffer(dst, capacity, src, input.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                return Data(output.prefix(written))
            }
            capacity *= 2
        }
        return Data([0x03, 0x00])
    }

    // MARK: - Checksums and little-endian helpers

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                if value & 1 == 1 {
                    value = 0xEDB88320 ^ (value >> 1)
                } else {
                    value >>= 1
                }
            }
            table[index] = value
        }
        return table
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xFF)]
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func readLittleEndian(_ bytes: [UInt8], at start: Int) -> UInt32 {
        UInt32(bytes[start])
            | (UInt32(bytes[start + 1]) << 8)
            | (UInt32(bytes[start + 2]) << 16)
            | (UInt32(bytes[start + 3]) << 24)
    }
}
