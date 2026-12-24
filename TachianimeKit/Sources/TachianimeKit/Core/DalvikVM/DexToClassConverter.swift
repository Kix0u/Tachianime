import CDalvikVM
import CryptoKit
import Foundation

/// Bridges the DEX → `.class` translator to the Swift session layer.
///
/// Every extension is translated once at installation time: the resulting JAR
/// is cached inside the extension directory and handed to the embedded JVM on
/// later launches, so the DEX images are never translated again.
enum DexToClassConverter {
    private static let converterVersion = "dextoclass-1"
    private static let jarName = "classes-translated.jar"
    private static let digestName = "classes-translated.sha256"

    /// Locates the bundled JVM runtime directory (jdk23.jar and Kotlin jars).
    static func runtimeDirectory() -> URL? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let configured = ProcessInfo.processInfo.environment["TACHIANIME_JVM_RUNTIME_DIR"], !configured.isEmpty {
            candidates.append(URL(fileURLWithPath: configured, isDirectory: true))
        }
        if let bundled = Bundle.main.url(forResource: "JvmRuntime", withExtension: nil) {
            candidates.append(bundled)
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("JvmRuntime", isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("JvmRuntime", isDirectory: true))
        for candidate in candidates {
            let jdk = candidate.appendingPathComponent("jdk23.jar").path
            if fileManager.fileExists(atPath: jdk) {
                return candidate
            }
        }
        return nil
    }

    /// Returns the cached JAR for `dexFiles`, translating them first when needed.
    static func ensureCachedJar(extensionId: String, dexFiles: [Data]) throws -> URL {
        guard !dexFiles.isEmpty else {
            throw DalvikError.invalidDEX("aucune image DEX à traduire.")
        }
        var hasher = SHA256()
        hasher.update(data: Data(converterVersion.utf8))
        for data in dexFiles {
            hasher.update(data: data)
        }
        let digest = hasher.finalize().map { String(format: "%02x", Int($0)) }.joined()
        let root = try DalvikExtensionStorage.rootDirectory()
        let directory = root.appendingPathComponent(DalvikExtensionStorage.safeComponent(extensionId), isDirectory: true)
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw DalvikError.invalidAPK("répertoire de cache inaccessible (\(error.localizedDescription)).")
        }
        let jarURL = directory.appendingPathComponent(jarName)
        let stampURL = directory.appendingPathComponent(digestName)
        if fileManager.fileExists(atPath: jarURL.path),
           let stamp = try? String(contentsOf: stampURL, encoding: .utf8),
           stamp.trimmingCharacters(in: .whitespacesAndNewlines) == digest {
            return jarURL
        }

        let temporaryURL = directory.appendingPathComponent("classes-translated-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporaryURL) }

        var buffers: [UnsafeMutablePointer<UInt8>] = []
        defer { for buffer in buffers { buffer.deallocate() } }
        var pointers: [UnsafePointer<UInt8>?] = []
        var sizes: [Int] = []
        for data in dexFiles {
            let capacity = max(data.count, 1)
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            buffers.append(buffer)
            if !data.isEmpty {
                data.copyBytes(to: buffer, count: data.count)
            }
            pointers.append(UnsafePointer(buffer))
            sizes.append(data.count)
        }
        var errorBuffer = [CChar](repeating: 0, count: 1024)
        let status = temporaryURL.path.withCString { jarPointer -> Int32 in
            pointers.withUnsafeBufferPointer { pointerBuffer in
                sizes.withUnsafeBufferPointer { sizeBuffer in
                    errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
                        dv_dex_to_jar_cache(
                            pointerBuffer.baseAddress,
                            sizeBuffer.baseAddress,
                            dexFiles.count,
                            jarPointer,
                            errorPointer.baseAddress,
                            errorPointer.count
                        )
                    }
                }
            }
        }
        guard status == 0 else {
            let message = errorBuffer.withUnsafeBufferPointer { pointer -> String in
                guard let base = pointer.baseAddress else { return "" }
                return String(cString: base)
            }
            throw DalvikError.invalidDEX(message.isEmpty ? "traduction DEX → classes impossible." : message)
        }
        do {
            if fileManager.fileExists(atPath: jarURL.path) {
                try fileManager.removeItem(at: jarURL)
            }
            try fileManager.moveItem(at: temporaryURL, to: jarURL)
            try digest.write(to: stampURL, atomically: true, encoding: .utf8)
        } catch {
            throw DalvikError.invalidAPK("écriture du cache JVM impossible (\(error.localizedDescription)).")
        }
        return jarURL
    }
}
