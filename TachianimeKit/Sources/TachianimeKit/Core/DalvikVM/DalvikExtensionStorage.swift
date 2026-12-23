import Foundation

/// On-device storage of installed APK archives, outside of the SQLite database.
enum DalvikExtensionStorage {
    static func rootDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = base
            .appendingPathComponent("Tachianime", isDirectory: true)
            .appendingPathComponent("Extensions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func safeComponent(_ raw: String) -> String {
        let mapped = raw.map { character -> Character in
            if character.isLetter || character.isNumber || character == "-" || character == "_" || character == "." {
                return character
            }
            return "_"
        }
        let value = String(mapped)
        if value.isEmpty || value == "." || value == ".." {
            return "extension"
        }
        return value
    }

    /// Stores the APK in its own extension directory and returns the relative path stored in SQLite.
    @discardableResult
    static func saveAPK(_ data: Data, extensionId: String, version: String) throws -> String {
        let directoryName = safeComponent(extensionId)
        let versionPart = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = "\(safeComponent(versionPart.isEmpty ? "version" : versionPart)).apk"
        let root = try rootDirectory()
        let directory = root.appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let existing = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in existing where file.pathExtension.lowercased() == "apk" && file.lastPathComponent != fileName {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let destination = directory.appendingPathComponent(fileName)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw DalvikError.invalidAPK("écriture de l'archive impossible (\(error.localizedDescription)).")
        }
        return "\(directoryName)/\(fileName)"
    }

    static func apkURL(relativePath: String) -> URL? {
        guard !relativePath.isEmpty, let root = try? rootDirectory() else { return nil }
        let components = relativePath
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !components.isEmpty else { return nil }
        return components.reduce(root) { url, component in
            url.appendingPathComponent(component)
        }
    }

    static func deleteAPK(relativePath: String?) {
        guard let relativePath, let url = apkURL(relativePath: relativePath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func deleteDirectory(extensionId: String) {
        guard let root = try? rootDirectory() else { return }
        let directory = root.appendingPathComponent(safeComponent(extensionId), isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }
}
