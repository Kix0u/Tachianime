import CDalvikVM
import CryptoKit
import Foundation
import ZIPFoundation

/// Consistency report produced after translating every DEX image of an extension to a JAR.
struct DexTranslationReport: Sendable {
    let jarURL: URL
    /// Internal JVM class names (without `.class`) present in the JAR, sorted.
    let classNames: [String]
    /// Number of classes declared across the DEX images.
    let dexClassCount: Int
    /// Every class descriptor declared by the DEX images (`L...;`).
    let declaredDescriptors: [String]
    /// DEX-declared classes absent from the JAR.
    let missingDeclaredClasses: [String]
    /// Main extension class descriptor (generated entry point or factory) resolved inside the JAR.
    let resolvedMainClass: String?
    /// DEX-declared superclass chain of the main class (main first), present in the JAR.
    let resolvedSuperChain: [String]
    /// DEX-declared superclasses of the main class absent from the JAR.
    let missingSuperChain: [String]
    /// Candidate main classes discovered from the DEX images (preferred descriptors first).
    let mainClassCandidates: [String]

    var isComplete: Bool {
        missingDeclaredClasses.isEmpty
            && missingSuperChain.isEmpty
            && (resolvedMainClass != nil || mainClassCandidates.isEmpty)
    }

    var summary: String {
        let main = resolvedMainClass ?? "aucune"
        let missing = missingDeclaredClasses.count + missingSuperChain.count
        return "\(classNames.count) classes dans le JAR, \(dexClassCount) classes DEX, principale=\(main), superclasses=\(resolvedSuperChain.count), manquantes=\(missing)"
    }
}

private struct DexClassDeclaration {
    let descriptor: String
    let superDescriptor: String?
    let methodNames: [String]
}

/// Bridges the DEX → `.class` translator to the Swift session layer.
///
/// Every extension is translated once at installation time: all `classes*.dex`
/// images are merged into a single JAR which is verified (every DEX-declared
/// class and the main extension class with its superclass chain must be
/// present) before being cached inside the extension directory and handed to
/// the embedded JVM.
enum DexToClassConverter {
    private static let converterVersion = "dextoclass-2"
    private static let jarName = "classes-translated.jar"
    private static let digestName = "classes-translated.sha256"
    private static let classesListName = "classes-translated.classes.txt"
    private static let maximumReportedMissing = 16

    /// JAR filename prefixes that must be present next to `jdk23.jar` in the runtime directory.
    static let requiredRuntimePrefixes: [String] = [
        "kotlin-stdlib-",
        "kotlinx-serialization-json-jvm-",
        "kotlinx-coroutines-core-jvm-"
    ]

    // MARK: - Runtime directory

    /// Candidate runtime directories, from the explicit override to the app bundle.
    static func runtimeDirectoryCandidates() -> [URL] {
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
        return candidates
    }

    /// Lists the runtime artifacts (`jdk23.jar`, `kotlin-stdlib-*.jar`,
    /// `kotlinx-serialization-json-jvm-*.jar`, `kotlinx-coroutines-core-jvm-*.jar`)
    /// missing from `directory`.
    static func missingRuntimeArtifacts(in directory: URL) -> [String] {
        let fileManager = FileManager.default
        var missing: [String] = []
        if !fileManager.fileExists(atPath: directory.appendingPathComponent("jdk23.jar").path) {
            missing.append("jdk23.jar")
        }
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        for prefix in requiredRuntimePrefixes {
            let found = names.contains { name in
                name.hasPrefix(prefix) && name.hasSuffix(".jar") && !name.hasPrefix(".")
            }
            if !found {
                missing.append("\(prefix)*.jar")
            }
        }
        return missing
    }

    /// Every runtime JAR (Kotlin/Kotlinx) that bjvm must load from `directory`.
    static func runtimeJarURLs(in directory: URL) -> [URL] {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasSuffix(".jar") && $0 != "jdk23.jar" && !$0.hasPrefix(".") }
            .sorted()
            .map { directory.appendingPathComponent($0) }
    }

    /// Locates the bundled JVM runtime directory (jdk23.jar and the Kotlin/Kotlinx jars).
    /// Returns nil when `jdk23.jar` or any required Kotlin/Kotlinx artifact is missing.
    static func runtimeDirectory() -> URL? {
        let fileManager = FileManager.default
        for candidate in runtimeDirectoryCandidates() {
            let jdk = candidate.appendingPathComponent("jdk23.jar").path
            if fileManager.fileExists(atPath: jdk), missingRuntimeArtifacts(in: candidate).isEmpty {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Cached JAR

    /// Returns the cached JAR for `dexFiles`, translating and verifying them first when needed.
    ///
    /// `requiredDescriptors` lists the expected main extension class(es) (`L...;`). When empty,
    /// the main class is discovered from the DEX images (`ExtensionGenerated`, `SourceFactory`,
    /// `AnimeSourceFactory` or a class declaring `createSources`).
    static func ensureCachedJar(
        extensionId: String,
        dexFiles: [Data],
        requiredDescriptors: [String] = []
    ) throws -> URL {
        guard !dexFiles.isEmpty else {
            throw DalvikError.invalidDEX("aucune image DEX à traduire.")
        }
        var hasher = SHA256()
        hasher.update(data: Data(converterVersion.utf8))
        for data in dexFiles {
            // Length-prefix each image so two different partitions cannot hash to the same digest.
            var length = UInt64(data.count).bigEndian
            hasher.update(data: Data(bytes: &length, count: MemoryLayout<UInt64>.size))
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
        let classesListURL = directory.appendingPathComponent(classesListName)

        if fileManager.fileExists(atPath: jarURL.path),
           let stamp = try? String(contentsOf: stampURL, encoding: .utf8),
           stamp.trimmingCharacters(in: .whitespacesAndNewlines) == digest {
            if let report = try? verifyTranslatedJar(
                jarURL: jarURL,
                dexFiles: dexFiles,
                requiredDescriptors: requiredDescriptors
            ) {
                writeClassList(report, to: classesListURL)
                return jarURL
            }
            // Incomplete or stale cache (for example produced before multi-DEX support):
            // discard it and translate every DEX image again.
            try? fileManager.removeItem(at: jarURL)
            try? fileManager.removeItem(at: stampURL)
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

        // Verify the freshly translated JAR before replacing any cached copy.
        _ = try verifyTranslatedJar(
            jarURL: temporaryURL,
            dexFiles: dexFiles,
            requiredDescriptors: requiredDescriptors
        )
        do {
            if fileManager.fileExists(atPath: jarURL.path) {
                try fileManager.removeItem(at: jarURL)
            }
            try fileManager.moveItem(at: temporaryURL, to: jarURL)
        } catch {
            throw DalvikError.invalidAPK("écriture du cache JVM impossible (\(error.localizedDescription)).")
        }
        let report: DexTranslationReport
        do {
            report = try verifyTranslatedJar(
                jarURL: jarURL,
                dexFiles: dexFiles,
                requiredDescriptors: requiredDescriptors
            )
        } catch {
            try? fileManager.removeItem(at: jarURL)
            try? fileManager.removeItem(at: stampURL)
            throw error
        }
        do {
            try digest.write(to: stampURL, atomically: true, encoding: .utf8)
        } catch {
            throw DalvikError.invalidAPK("écriture du cache JVM impossible (\(error.localizedDescription)).")
        }
        writeClassList(report, to: classesListURL)
        return jarURL
    }

    // MARK: - Verification

    /// Opens the translated JAR, lists every loaded class and checks that:
    /// - every class declared by the DEX images is present in the JAR;
    /// - the main extension class (preferred descriptors or DEX-discovered candidates) is resolved;
    /// - every superclass declared in the DEX is present in the JAR.
    static func verifyTranslatedJar(
        jarURL: URL,
        dexFiles: [Data],
        requiredDescriptors: [String] = []
    ) throws -> DexTranslationReport {
        guard !dexFiles.isEmpty else {
            throw DalvikError.invalidDEX("aucune image DEX à vérifier.")
        }
        let declarations = try loadDexDeclarations(from: dexFiles)
        guard !declarations.isEmpty else {
            throw DalvikError.invalidDEX("les images DEX ne déclarent aucune classe.")
        }
        let jarNames = try jarClassNames(at: jarURL)
        let jarSet = Set(jarNames)

        var missingDeclared: [String] = []
        for declaration in declarations {
            guard let internalName = internalName(fromDescriptor: declaration.descriptor) else { continue }
            if !jarSet.contains(internalName) {
                missingDeclared.append(declaration.descriptor)
            }
        }
        missingDeclared.sort()

        let declaredSet = Set(declarations.map { $0.descriptor })
        let declarationByDescriptor = Dictionary(
            declarations.map { ($0.descriptor, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let candidates = discoverMainClassCandidates(declarations: declarations, preferred: requiredDescriptors)
        var resolvedMain: String?
        for candidate in candidates {
            if let internalName = internalName(fromDescriptor: candidate), jarSet.contains(internalName) {
                resolvedMain = candidate
                break
            }
        }

        var superChain: [String] = []
        var missingSuper: [String] = []
        if let start = resolvedMain ?? candidates.first {
            var current: String? = start
            var visited = Set<String>()
            while let descriptor = current, visited.insert(descriptor).inserted, superChain.count < 64 {
                guard declaredSet.contains(descriptor) else { break }
                let inJar: Bool
                if let internalName = internalName(fromDescriptor: descriptor) {
                    inJar = jarSet.contains(internalName)
                } else {
                    inJar = false
                }
                if inJar {
                    superChain.append(descriptor)
                } else if descriptor != start {
                    missingSuper.append(descriptor)
                }
                current = declarationByDescriptor[descriptor]?.superDescriptor
            }
        }
        missingSuper.sort()

        let report = DexTranslationReport(
            jarURL: jarURL,
            classNames: jarNames,
            dexClassCount: declarations.count,
            declaredDescriptors: declarations.map { $0.descriptor }.sorted(),
            missingDeclaredClasses: missingDeclared,
            resolvedMainClass: resolvedMain,
            resolvedSuperChain: superChain,
            missingSuperChain: missingSuper,
            mainClassCandidates: candidates
        )
        guard report.isComplete else {
            var reasons: [String] = []
            if !missingDeclared.isEmpty {
                reasons.append("classes déclarées dans les DEX mais absentes du JAR : \(formatMissing(missingDeclared))")
            }
            if !missingSuper.isEmpty {
                reasons.append("superclasses absentes du JAR : \(formatMissing(missingSuper))")
            }
            if !candidates.isEmpty && resolvedMain == nil {
                reasons.append("classe principale introuvable dans le JAR (candidates : \(formatMissing(candidates)))")
            }
            let detail = reasons.isEmpty ? "JAR traduit incomplet" : reasons.joined(separator: " ; ")
            throw DalvikError.invalidDEX(
                "vérification DEX → JAR échouée pour \(jarURL.lastPathComponent) : \(detail). Vérifiez l'extraction multi-DEX (classes*.dex) et le classpath JVM."
            )
        }
        return report
    }

    // MARK: - Helpers

    private static func loadDexDeclarations(from dexFiles: [Data]) throws -> [DexClassDeclaration] {
        var declarations: [DexClassDeclaration] = []
        var seen = Set<String>()
        for (index, data) in dexFiles.enumerated() {
            let size = data.count
            let byteCount = max(size, 1)
            let buffer = UnsafeMutableRawPointer.allocate(
                byteCount: byteCount,
                alignment: MemoryLayout<UInt8>.alignment
            )
            defer { buffer.deallocate() }
            let bytes = buffer.bindMemory(to: UInt8.self, capacity: byteCount)
            if size > 0 {
                data.copyBytes(to: bytes, count: size)
            }
            var dex: OpaquePointer?
            var errorBuffer = [CChar](repeating: 0, count: 512)
            let status = errorBuffer.withUnsafeMutableBufferPointer { errorPointer -> Int32 in
                dv_dex_load(UnsafePointer(bytes), size, &dex, errorPointer.baseAddress, errorPointer.count)
            }
            guard status == 0, let dex else {
                let message = errorBuffer.withUnsafeBufferPointer { pointer -> String in
                    guard let base = pointer.baseAddress else { return "" }
                    return String(cString: base)
                }
                throw DalvikError.invalidDEX(
                    "DEX #\(index + 1) illisible : \(message.isEmpty ? "format invalide" : message)"
                )
            }
            defer { dv_dex_free(dex) }
            let classCount = Int(dv_dex_class_count(dex))
            for classIndex in 0..<classCount {
                let index32 = Int32(classIndex)
                guard let descriptorPointer = dv_dex_class_descriptor(dex, index32) else { continue }
                let descriptor = String(cString: descriptorPointer)
                if seen.contains(descriptor) { continue }
                seen.insert(descriptor)
                var superDescriptor: String?
                if let superPointer = dv_dex_class_super(dex, index32) {
                    superDescriptor = String(cString: superPointer)
                }
                var methodNames: [String] = []
                let methodCount = Int(dv_dex_class_method_count(dex, index32))
                for methodIndex in 0..<methodCount {
                    if let namePointer = dv_dex_class_method_name(dex, index32, Int32(methodIndex)) {
                        methodNames.append(String(cString: namePointer))
                    }
                }
                declarations.append(DexClassDeclaration(
                    descriptor: descriptor,
                    superDescriptor: superDescriptor,
                    methodNames: methodNames
                ))
            }
        }
        return declarations
    }

    private static func discoverMainClassCandidates(
        declarations: [DexClassDeclaration],
        preferred: [String]
    ) -> [String] {
        var candidates: [String] = []
        func append(_ descriptor: String) {
            guard descriptor.hasPrefix("L"), descriptor.hasSuffix(";") else { return }
            if !candidates.contains(descriptor) {
                candidates.append(descriptor)
            }
        }
        for descriptor in preferred {
            append(descriptor)
        }
        for declaration in declarations {
            if declaration.descriptor.hasSuffix("/ExtensionGenerated;")
                || declaration.descriptor.hasSuffix("/SourceFactory;")
                || declaration.descriptor.hasSuffix("/AnimeSourceFactory;")
                || declaration.methodNames.contains("createSources") {
                append(declaration.descriptor)
            }
        }
        if preferred.isEmpty {
            candidates.sort { lhs, rhs in
                let left = lhs.hasSuffix("/ExtensionGenerated;") ? 0 : 1
                let right = rhs.hasSuffix("/ExtensionGenerated;") ? 0 : 1
                return left != right ? left < right : lhs < rhs
            }
        }
        return candidates
    }

    private static func jarClassNames(at jarURL: URL) throws -> [String] {
        let archive: Archive
        do {
            archive = try Archive(url: jarURL, accessMode: .read)
        } catch {
            throw DalvikError.invalidDEX("JAR traduit illisible (\(error.localizedDescription)).")
        }
        var names: [String] = []
        for entry in archive where entry.type == .file {
            let path = entry.path
            guard path.hasSuffix(".class"), !path.hasPrefix("META-INF/") else { continue }
            let name = String(path.dropLast(".class".count))
            if !name.isEmpty {
                names.append(name)
            }
        }
        return names.sorted()
    }

    private static func internalName(fromDescriptor descriptor: String) -> String? {
        guard descriptor.hasPrefix("L"), descriptor.hasSuffix(";"), descriptor.count > 2 else { return nil }
        return String(descriptor.dropFirst().dropLast())
    }

    private static func formatMissing(_ items: [String]) -> String {
        if items.count <= maximumReportedMissing {
            return items.joined(separator: ", ")
        }
        let head = items.prefix(maximumReportedMissing).joined(separator: ", ")
        return "\(head), … (+\(items.count - maximumReportedMissing))"
    }

    private static func writeClassList(_ report: DexTranslationReport, to url: URL) {
        guard !report.classNames.isEmpty else { return }
        let payload = report.classNames.joined(separator: "\n") + "\n"
        try? payload.write(to: url, atomically: true, encoding: .utf8)
    }
}
