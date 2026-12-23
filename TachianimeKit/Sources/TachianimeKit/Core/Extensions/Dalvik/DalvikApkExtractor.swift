import Foundation
import ZIPFoundation

struct ExtractedDEX: Sendable {
    var name: String
    var data: Data
}

/// Extracts the Dalvik bytecode (`classes.dex`, `classes2.dex`, ...) from an APK archive.
enum DalvikApkExtractor {
    static let maximumDEXSize = 64 * 1024 * 1024
    static let maximumTotalSize = 192 * 1024 * 1024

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

        var found: [(number: Int, entry: Entry)] = []
        for entry in archive where entry.type == .file {
            if let number = dexNumber(entry.path) {
                found.append((number, entry))
            }
        }
        guard !found.isEmpty else {
            throw DalvikError.missingDEX("classes.dex est absent de l'archive.")
        }
        found.sort { $0.number < $1.number }

        var results: [ExtractedDEX] = []
        var total = 0
        for item in found {
            let size = Int(item.entry.uncompressedSize)
            guard size <= maximumDEXSize else {
                throw DalvikError.invalidAPK("\(item.entry.path) dépasse la taille maximale autorisée.")
            }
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
                throw DalvikError.invalidAPK("lecture de \(item.entry.path) impossible (\(error.localizedDescription)).")
            }
            guard !data.isEmpty else { continue }
            total += data.count
            results.append(ExtractedDEX(name: item.entry.path, data: data))
        }
        guard !results.isEmpty else {
            throw DalvikError.missingDEX("les fichiers DEX de l'archive sont vides.")
        }
        return results
    }

    private static func dexNumber(_ path: String) -> Int? {
        let normalized = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard !normalized.contains("/") else { return nil }
        guard normalized.hasPrefix("classes"), normalized.hasSuffix(".dex") else { return nil }
        let middle = normalized.dropFirst("classes".count).dropLast(".dex".count)
        if middle.isEmpty { return 1 }
        guard middle.allSatisfy({ $0.isNumber }), let number = Int(middle), number >= 2 else { return nil }
        return number
    }
}
