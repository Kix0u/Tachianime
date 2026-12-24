import Foundation
import ZIPFoundation

struct ExtractedDEX: Sendable {
    var name: String
    var data: Data
}

/// Everything extracted from an extension APK archive.
struct ExtractedAPK: Sendable {
    var dexFiles: [ExtractedDEX]
    /// locale ("en", "pt_BR", "default", ...) -> key -> value
    var i18n: [String: [String: String]]
    var iconData: Data?
    var packageName: String?
    var versionName: String?
    var versionCode: Int?
    var label: String?

    /// Entry names of every extracted DEX image, in load order (`classes.dex`, `classes2.dex`, ...).
    var dexNames: [String] { dexFiles.map { $0.name } }
}

/// Extracts the Dalvik bytecode (`classes.dex`, `classes2.dex`, ...), the bundled
/// `assets/i18n/*.properties` translations, the icon and the manifest metadata from an APK archive.
enum ApkExtractor {
    static let maximumDEXSize = 64 * 1024 * 1024
    static let maximumTotalSize = 192 * 1024 * 1024
    static let maximumIconSize = 4 * 1024 * 1024
    static let maximumManifestSize = 8 * 1024 * 1024
    static let maximumPropertiesSize = 2 * 1024 * 1024
    static let maximumTotalPropertiesSize = 8 * 1024 * 1024

    // MARK: - DEX extraction

    static func extractDEX(from apkData: Data) throws -> [ExtractedDEX] {
        guard !apkData.isEmpty else {
            throw DalvikError.invalidAPK("fichier vide.")
        }
        let archive: Archive
        do {
            archive = try Archive(data: apkData, accessMode: .read)
        } catch {
            throw DalvikError.invalidAPK("archive ZIP illisible (\(error.localizedDescription)).")
        }

        // Every root `classes.dex` / `classesN.dex` entry is collected: recent extensions split
        // their classes across several DEX images (multi-DEX), and the generated entry point
        // (`ExtensionGenerated`) may live in any of them.
        var found: [(number: Int, name: String, entry: Entry)] = []
        var seenNumbers: [Int: String] = [:]
        for entry in archive where entry.type == .file {
            let name = normalizedEntryPath(entry.path)
            guard let number = dexNumber(name) else { continue }
            if let previous = seenNumbers[number] {
                throw DalvikError.invalidAPK("entrée DEX dupliquée pour le numéro \(number) : \(previous) et \(name).")
            }
            seenNumbers[number] = name
            found.append((number, name, entry))
        }
        guard !found.isEmpty else {
            throw DalvikError.missingDEX("classes.dex est absent de l'archive.")
        }
        found.sort { lhs, rhs in
            lhs.number != rhs.number ? lhs.number < rhs.number : lhs.name < rhs.name
        }

        var results: [ExtractedDEX] = []
        var total = 0
        for item in found {
            let declaredSize = item.entry.uncompressedSize
            guard declaredSize <= UInt64(maximumDEXSize) else {
                throw DalvikError.invalidAPK("\(item.name) dépasse la taille maximale autorisée.")
            }
            let size = Int(declaredSize)
            guard total + size <= maximumTotalSize else {
                throw DalvikError.invalidAPK("le bytecode de l'extension dépasse la taille maximale autorisée.")
            }
            var data = Data()
            data.reserveCapacity(size)
            do {
                _ = try archive.extract(item.entry, skipCRC32: true) { chunk in
                    data.append(chunk)
                }
            } catch {
                throw DalvikError.invalidAPK("lecture de \(item.name) impossible (\(error.localizedDescription)).")
            }
            guard !data.isEmpty else { continue }
            guard data.count <= maximumDEXSize else {
                throw DalvikError.invalidAPK("\(item.name) dépasse la taille maximale autorisée.")
            }
            guard hasValidDEXMagic(data) else {
                throw DalvikError.invalidDEX("\(item.name) n'est pas une image DEX valide (en-tête dex\\n035 à dex\\n041 attendu).")
            }
            total += data.count
            results.append(ExtractedDEX(name: item.name, data: data))
        }
        guard !results.isEmpty else {
            throw DalvikError.missingDEX("les fichiers DEX de l'archive sont vides.")
        }
        return results
    }

    /// Validates the 8-byte DEX header: `dex\n` followed by a 3-digit version in 035...041 and a NUL byte.
    static func hasValidDEXMagic(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let header = [UInt8](data.prefix(8))
        guard header[0] == 0x64, header[1] == 0x65, header[2] == 0x78, header[3] == 0x0A, header[7] == 0 else {
            return false
        }
        guard header[4] >= 0x30, header[4] <= 0x39,
              header[5] >= 0x30, header[5] <= 0x39,
              header[6] >= 0x30, header[6] <= 0x39 else {
            return false
        }
        let version = Int(header[4] - 0x30) * 100 + Int(header[5] - 0x30) * 10 + Int(header[6] - 0x30)
        return version >= 35 && version <= 41
    }

    // MARK: - Full APK extraction

    /// Extracts the DEX files (required) plus translations, icon and manifest metadata (best effort).
    static func extract(from apkData: Data) throws -> ExtractedAPK {
        let dexFiles = try extractDEX(from: apkData)
        var result = ExtractedAPK(
            dexFiles: dexFiles,
            i18n: [:],
            iconData: nil,
            packageName: nil,
            versionName: nil,
            versionCode: nil,
            label: nil
        )
        let archive: Archive
        do {
            archive = try Archive(data: apkData, accessMode: .read)
        } catch {
            return result
        }

        var manifestEntry: Entry?
        var iconCandidates: [IconCandidate] = []
        var propertiesCandidates: [PropertiesCandidate] = []
        for entry in archive where entry.type == .file {
            let path = normalizedEntryPath(entry.path)
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("..") else { continue }
            if path == "AndroidManifest.xml" {
                manifestEntry = entry
                continue
            }
            if path.hasPrefix("assets/i18n/"), path.hasSuffix(".properties") {
                let name = (path as NSString).lastPathComponent
                if !name.isEmpty {
                    propertiesCandidates.append(PropertiesCandidate(
                        locale: propertiesLocale(name),
                        path: path,
                        entry: entry
                    ))
                }
                continue
            }
            if let priority = iconPriority(path) {
                iconCandidates.append(IconCandidate(priority: priority, path: path, entry: entry))
            }
        }

        // assets/i18n/*.properties
        var totalProperties = 0
        for candidate in propertiesCandidates.sorted(by: { $0.path < $1.path }) {
            let remaining = maximumTotalPropertiesSize - totalProperties
            guard remaining > 0 else { break }
            let limit = min(maximumPropertiesSize, remaining)
            guard let data = extractEntry(candidate.entry, from: archive, limit: limit) else { continue }
            totalProperties += data.count
            let parsed = parseProperties(data)
            guard !parsed.isEmpty else { continue }
            var merged = result.i18n[candidate.locale] ?? [:]
            for (key, value) in parsed {
                merged[key] = value
            }
            result.i18n[candidate.locale] = merged
        }

        // Extension icon (root assets first, then launcher mipmaps/drawables).
        if let icon = iconCandidates.sorted(by: { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.path < rhs.path
        }).first {
            result.iconData = extractEntry(icon.entry, from: archive, limit: maximumIconSize)
        }

        // Binary AndroidManifest.xml metadata.
        if let entry = manifestEntry,
           let data = extractEntry(entry, from: archive, limit: maximumManifestSize),
           let manifest = parseManifest(data) {
            result.packageName = manifest.packageName
            result.versionName = manifest.versionName
            result.versionCode = manifest.versionCode
            result.label = manifest.label
        }
        return result
    }

    // MARK: - Archive helpers

    private struct IconCandidate {
        var priority: Int
        var path: String
        var entry: Entry
    }

    private struct PropertiesCandidate {
        var locale: String
        var path: String
        var entry: Entry
    }

    private static func extractEntry(_ entry: Entry, from archive: Archive, limit: Int) -> Data? {
        let declared = entry.uncompressedSize
        guard declared > 0, declared <= UInt64(limit) else { return nil }
        var data = Data()
        data.reserveCapacity(Int(declared))
        do {
            _ = try archive.extract(entry, skipCRC32: true) { chunk in
                data.append(chunk)
            }
        } catch {
            return nil
        }
        guard !data.isEmpty, data.count <= limit else { return nil }
        return data
    }

    private static func normalizedEntryPath(_ raw: String) -> String {
        var path = raw
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        return path
    }

    private static func dexNumber(_ path: String) -> Int? {
        let normalized = normalizedEntryPath(path)
        guard !normalized.contains("/"), !normalized.contains("\\") else { return nil }
        guard normalized.hasPrefix("classes"), normalized.hasSuffix(".dex") else { return nil }
        let middle = normalized.dropFirst("classes".count).dropLast(".dex".count)
        if middle.isEmpty { return 1 }
        guard middle.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(middle), number >= 2 else { return nil }
        return number
    }

    private static func iconPriority(_ path: String) -> Int? {
        let lower = path.lowercased()
        let name = (lower as NSString).lastPathComponent
        if lower == "icon.png" || lower == "assets/icon.png" { return 0 }
        guard lower.hasPrefix("res/") else { return nil }
        let isStandardLauncher = name == "ic_launcher.png" || name == "ic_launcher.webp" || name == "ic_launcher.jpg"
        let isAlternateLauncher = name == "ic_launcher_round.png" || name == "icon.png"
        guard isStandardLauncher || isAlternateLauncher else { return nil }
        let base = isStandardLauncher ? 1 : 30
        if lower.hasPrefix("res/mipmap-xxxhdpi/") { return base }
        if lower.hasPrefix("res/mipmap-xxhdpi/") { return base + 1 }
        if lower.hasPrefix("res/mipmap-xhdpi/") { return base + 2 }
        if lower.hasPrefix("res/mipmap-hdpi/") { return base + 3 }
        if lower.hasPrefix("res/mipmap-mdpi/") { return base + 4 }
        if lower.hasPrefix("res/mipmap-") { return base + 5 }
        if lower.hasPrefix("res/drawable-xxxhdpi/") { return base + 10 }
        if lower.hasPrefix("res/drawable-xxhdpi/") { return base + 11 }
        if lower.hasPrefix("res/drawable-xhdpi/") { return base + 12 }
        if lower.hasPrefix("res/drawable-hdpi/") { return base + 13 }
        if lower.hasPrefix("res/drawable-mdpi/") { return base + 14 }
        if lower.hasPrefix("res/drawable") { return base + 15 }
        return nil
    }

    // MARK: - Properties parsing

    /// Parses a Java `.properties` payload (UTF-8 or ISO-8859-1, escapes and line continuations).
    static func parseProperties(_ data: Data) -> [String: String] {
        guard !data.isEmpty else { return [:] }
        let text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let latin = String(data: data, encoding: .isoLatin1) {
            text = latin
        } else {
            return [:]
        }
        var result: [String: String] = [:]
        for line in logicalPropertyLines(from: text) {
            if let entry = splitPropertyLine(line) {
                result[entry.key] = entry.value
            }
        }
        return result
    }

    private static func propertiesLocale(_ fileName: String) -> String {
        let base = fileName.hasSuffix(".properties")
            ? String(fileName.dropLast(".properties".count))
            : fileName
        if base == "messages" { return "default" }
        if base.hasPrefix("messages_") {
            let locale = String(base.dropFirst("messages_".count))
            return locale.isEmpty ? "default" : locale
        }
        return base.isEmpty ? "default" : base
    }

    private static func logicalPropertyLines(from rawText: String) -> [String] {
        var text = rawText
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let chars = Array(text)
        var lines: [String] = []
        var current = ""
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if ch == "\n" || ch == "\r" {
                if ch == "\r", index + 1 < chars.count, chars[index + 1] == "\n" {
                    index += 1
                }
                if countTrailingBackslashes(current) % 2 == 1 {
                    current.removeLast()
                    index += 1
                    while index < chars.count {
                        let next = chars[index]
                        if next == " " || next == "\t" || next == "\u{0C}" {
                            index += 1
                        } else {
                            break
                        }
                    }
                    continue
                }
                lines.append(current)
                current = ""
                index += 1
                continue
            }
            current.append(ch)
            index += 1
        }
        if !current.isEmpty {
            lines.append(current)
        }
        return lines
    }

    private static func countTrailingBackslashes(_ line: String) -> Int {
        var count = 0
        for ch in line.reversed() {
            if ch == "\\" {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private static func splitPropertyLine(_ rawLine: String) -> (key: String, value: String)? {
        let chars = Array(rawLine)
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if ch == " " || ch == "\t" || ch == "\u{0C}" {
                index += 1
            } else {
                break
            }
        }
        guard index < chars.count else { return nil }
        if chars[index] == "#" || chars[index] == "!" { return nil }

        var keyEnd = chars.count
        var valueStart = chars.count
        var foundSeparator = false
        var escaped = false
        var scan = index
        while scan < chars.count {
            let ch = chars[scan]
            if escaped {
                escaped = false
                scan += 1
                continue
            }
            if ch == "\\" {
                escaped = true
                scan += 1
                continue
            }
            if ch == "=" || ch == ":" || ch == " " || ch == "\t" || ch == "\u{0C}" {
                keyEnd = scan
                valueStart = scan
                foundSeparator = true
                break
            }
            scan += 1
        }

        let keyRaw = String(chars[index..<keyEnd])
        var valueRaw = ""
        if foundSeparator {
            var cursor = valueStart
            while cursor < chars.count {
                let ch = chars[cursor]
                if ch == " " || ch == "\t" || ch == "\u{0C}" {
                    cursor += 1
                } else {
                    break
                }
            }
            if cursor < chars.count, chars[cursor] == "=" || chars[cursor] == ":" {
                cursor += 1
            }
            while cursor < chars.count {
                let ch = chars[cursor]
                if ch == " " || ch == "\t" || ch == "\u{0C}" {
                    cursor += 1
                } else {
                    break
                }
            }
            if cursor < chars.count {
                valueRaw = String(chars[cursor...])
            }
        }
        let key = unescapeProperty(keyRaw)
        let value = unescapeProperty(valueRaw)
        guard !key.isEmpty else { return nil }
        return (key, value)
    }

    private static func unescapeProperty(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let chars = Array(raw)
        var units: [UInt16] = []
        units.reserveCapacity(chars.count)
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if ch != "\\" {
                units.append(contentsOf: Array(String(ch).utf16))
                index += 1
                continue
            }
            index += 1
            guard index < chars.count else { break }
            let escape = chars[index]
            switch escape {
            case "t":
                units.append(9)
                index += 1
            case "n":
                units.append(10)
                index += 1
            case "r":
                units.append(13)
                index += 1
            case "f":
                units.append(12)
                index += 1
            case "u":
                var value: UInt16 = 0
                var digits = 0
                var cursor = index + 1
                while cursor < chars.count, digits < 4 {
                    guard let digit = hexDigitValue(chars[cursor]) else { break }
                    value = value &* 16 &+ UInt16(digit)
                    digits += 1
                    cursor += 1
                }
                if digits == 4 {
                    units.append(value)
                    index = cursor
                } else {
                    units.append(contentsOf: Array(String(escape).utf16))
                    index += 1
                }
            default:
                units.append(contentsOf: Array(String(escape).utf16))
                index += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func hexDigitValue(_ ch: Character) -> Int? {
        guard let ascii = ch.asciiValue else { return nil }
        switch ascii {
        case 48...57: return Int(ascii - 48)
        case 65...70: return Int(ascii - 55)
        case 97...102: return Int(ascii - 87)
        default: return nil
        }
    }

    // MARK: - Binary AndroidManifest.xml (AXML) metadata

    private struct ManifestDocument {
        var packageName: String? = nil
        var versionName: String? = nil
        var versionCode: Int? = nil
        var label: String? = nil
    }

    private struct ManifestAttribute {
        var namespace: UInt32
        var name: String
        var resourceID: UInt32
        var stringValue: String?
        var intValue: Int?
    }

    private struct ManifestElement {
        var name: String
        var attributes: [ManifestAttribute]
    }

    private static let attrVersionCode: UInt32 = 0x0101021b
    private static let attrVersionName: UInt32 = 0x0101021c
    private static let attrLabel: UInt32 = 0x01010001

    private static func parseManifest(_ data: Data) -> ManifestDocument? {
        guard !data.isEmpty, data.count <= maximumManifestSize else { return nil }
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return nil }
        guard let fileType = readU16(bytes, 0, limit: bytes.count), fileType == 0x0003,
              let fileHeaderSize = readU16(bytes, 2, limit: bytes.count),
              let declaredSize = readU32(bytes, 4, limit: bytes.count) else {
            return nil
        }
        let limit = min(bytes.count, Int(declaredSize))
        guard Int(fileHeaderSize) >= 8, Int(fileHeaderSize) <= limit else { return nil }

        var document = ManifestDocument()
        var strings: [String] = []
        var resourceIDs: [UInt32] = []
        var offset = Int(fileHeaderSize)
        var sawManifest = false

        while offset + 8 <= limit {
            guard let chunkType = readU16(bytes, offset, limit: limit),
                  let chunkHeaderSize = readU16(bytes, offset + 2, limit: limit),
                  let chunkSize = readU32(bytes, offset + 4, limit: limit) else {
                break
            }
            let header = Int(chunkHeaderSize)
            let size = Int(chunkSize)
            guard header >= 8, size >= header, size <= limit - offset else { break }
            let chunkEnd = offset + size
            switch chunkType {
            case 0x0001:
                strings = parseStringPool(bytes: bytes, chunkStart: offset, chunkEnd: chunkEnd, headerSize: header)
            case 0x0180:
                resourceIDs = parseResourceMap(bytes: bytes, chunkStart: offset, chunkEnd: chunkEnd, headerSize: header)
            case 0x0102:
                if let element = parseStartElement(
                    bytes: bytes,
                    chunkStart: offset,
                    chunkEnd: chunkEnd,
                    headerSize: header,
                    strings: strings,
                    resourceIDs: resourceIDs
                ) {
                    if element.name == "manifest" {
                        sawManifest = true
                        for attribute in element.attributes {
                            if attribute.name == "package", attribute.namespace == 0xFFFFFFFF {
                                if document.packageName == nil, let value = attribute.stringValue, !value.isEmpty {
                                    document.packageName = value
                                }
                            } else if attribute.name == "versionCode" || attribute.resourceID == attrVersionCode {
                                if document.versionCode == nil, let value = attribute.intValue {
                                    document.versionCode = value
                                }
                            } else if attribute.name == "versionName" || attribute.resourceID == attrVersionName {
                                if document.versionName == nil, let value = attribute.stringValue, !value.isEmpty {
                                    document.versionName = value
                                }
                            }
                        }
                    } else if element.name == "application", document.label == nil {
                        for attribute in element.attributes where attribute.name == "label" || attribute.resourceID == attrLabel {
                            if let value = attribute.stringValue, !value.isEmpty {
                                document.label = value
                                break
                            }
                        }
                    }
                }
            default:
                break
            }
            offset = chunkEnd
        }
        return (sawManifest || document.packageName != nil) ? document : nil
    }

    private static func parseStringPool(bytes: [UInt8], chunkStart: Int, chunkEnd: Int, headerSize: Int) -> [String] {
        guard headerSize >= 28, chunkStart + 28 <= chunkEnd else { return [] }
        guard let countValue = readU32(bytes, chunkStart + 8, limit: chunkEnd),
              let flags = readU32(bytes, chunkStart + 16, limit: chunkEnd),
              let stringsStartValue = readU32(bytes, chunkStart + 20, limit: chunkEnd) else {
            return []
        }
        let stringCount = Int(countValue)
        guard stringCount >= 0, stringCount <= 200_000, stringCount <= (chunkEnd - chunkStart) / 4 else {
            return []
        }
        let stringsBase = chunkStart + Int(stringsStartValue)
        guard stringsBase >= chunkStart, stringsBase <= chunkEnd else { return [] }
        let isUTF8 = (flags & 0x100) != 0
        var result: [String] = []
        result.reserveCapacity(stringCount)
        for index in 0..<stringCount {
            guard let relative = readU32(bytes, chunkStart + headerSize + index * 4, limit: chunkEnd) else {
                break
            }
            let offset = stringsBase + Int(relative)
            if let text = readPoolString(bytes: bytes, offset: offset, limit: chunkEnd, utf8: isUTF8) {
                result.append(text)
            } else {
                result.append("")
            }
        }
        return result
    }

    private static func readPoolString(bytes: [UInt8], offset: Int, limit: Int, utf8: Bool) -> String? {
        guard offset >= 0, offset < limit else { return nil }
        var position = offset
        if utf8 {
            guard let first = readU8(bytes, position, limit: limit) else { return nil }
            position += 1
            if (first & 0x80) != 0 {
                guard let second = readU8(bytes, position, limit: limit) else { return nil }
                position += 1
                _ = second
            }
            guard let lengthFirst = readU8(bytes, position, limit: limit) else { return nil }
            position += 1
            var byteLength = Int(lengthFirst)
            if (lengthFirst & 0x80) != 0 {
                guard let lengthSecond = readU8(bytes, position, limit: limit) else { return nil }
                position += 1
                byteLength = (Int(lengthFirst & 0x7F) << 8) | Int(lengthSecond)
            }
            guard byteLength >= 0, byteLength <= limit - position else { return nil }
            let slice = Array(bytes[position..<(position + byteLength)])
            return String(decoding: slice, as: UTF8.self)
        }
        guard let first = readU16(bytes, position, limit: limit) else { return nil }
        position += 2
        var length = Int(first)
        if (first & 0x8000) != 0 {
            guard let second = readU16(bytes, position, limit: limit) else { return nil }
            position += 2
            length = (Int(first & 0x7FFF) << 16) | Int(second)
        }
        guard length >= 0, length <= (limit - position) / 2 else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(length)
        for _ in 0..<length {
            guard let unit = readU16(bytes, position, limit: limit) else { return nil }
            units.append(unit)
            position += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func parseResourceMap(bytes: [UInt8], chunkStart: Int, chunkEnd: Int, headerSize: Int) -> [UInt32] {
        let start = chunkStart + headerSize
        guard start >= chunkStart, start <= chunkEnd else { return [] }
        let count = (chunkEnd - start) / 4
        guard count > 0 else { return [] }
        let capped = min(count, 100_000)
        var ids: [UInt32] = []
        ids.reserveCapacity(capped)
        for index in 0..<capped {
            guard let value = readU32(bytes, start + index * 4, limit: chunkEnd) else { break }
            ids.append(value)
        }
        return ids
    }

    private static func parseStartElement(
        bytes: [UInt8],
        chunkStart: Int,
        chunkEnd: Int,
        headerSize: Int,
        strings: [String],
        resourceIDs: [UInt32]
    ) -> ManifestElement? {
        guard headerSize >= 16, chunkStart + 36 <= chunkEnd else { return nil }
        guard let nameIndex = readU32(bytes, chunkStart + 20, limit: chunkEnd),
              let attributeStart = readU16(bytes, chunkStart + 24, limit: chunkEnd),
              let attributeSize = readU16(bytes, chunkStart + 26, limit: chunkEnd),
              let attributeCount = readU16(bytes, chunkStart + 28, limit: chunkEnd) else {
            return nil
        }
        let index = Int(nameIndex)
        guard index < strings.count else { return nil }
        let elementName = strings[index]
        let stride = Int(attributeSize)
        guard stride >= 20 else { return nil }
        let base = chunkStart + 16 + Int(attributeStart)
        var attributes: [ManifestAttribute] = []
        for attributeIndex in 0..<Int(attributeCount) {
            let offset = base + attributeIndex * stride
            guard offset >= chunkStart, offset + 20 <= chunkEnd else { break }
            guard let namespace = readU32(bytes, offset, limit: chunkEnd),
                  let attrNameIndex = readU32(bytes, offset + 4, limit: chunkEnd),
                  let rawValueIndex = readU32(bytes, offset + 8, limit: chunkEnd),
                  let dataType = readU8(bytes, offset + 15, limit: chunkEnd),
                  let dataValue = readU32(bytes, offset + 16, limit: chunkEnd) else {
                continue
            }
            let attrName = Int(attrNameIndex) < strings.count ? strings[Int(attrNameIndex)] : ""
            let resourceID = Int(attrNameIndex) < resourceIDs.count ? resourceIDs[Int(attrNameIndex)] : 0
            var stringValue: String?
            if dataType == 0x03, Int(dataValue) < strings.count {
                stringValue = strings[Int(dataValue)]
            }
            if stringValue == nil, rawValueIndex != 0xFFFFFFFF, Int(rawValueIndex) < strings.count {
                stringValue = strings[Int(rawValueIndex)]
            }
            var intValue: Int?
            if dataType == 0x10 || dataType == 0x11 {
                intValue = Int(dataValue)
            }
            attributes.append(ManifestAttribute(
                namespace: namespace,
                name: attrName,
                resourceID: resourceID,
                stringValue: stringValue,
                intValue: intValue
            ))
        }
        return ManifestElement(name: elementName, attributes: attributes)
    }

    private static func readU8(_ bytes: [UInt8], _ offset: Int, limit: Int) -> UInt8? {
        guard offset >= 0, limit <= bytes.count, offset < limit else { return nil }
        return bytes[offset]
    }

    private static func readU16(_ bytes: [UInt8], _ offset: Int, limit: Int) -> UInt16? {
        guard offset >= 0, limit <= bytes.count, offset <= limit - 2 else { return nil }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int, limit: Int) -> UInt32? {
        guard offset >= 0, limit <= bytes.count, offset <= limit - 4 else { return nil }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
