import Foundation

/// Runs installed APK/DEX extensions on the embedded bjvm JVM and converts their
/// results to the JSON contract consumed by `ExtensionManager`.
///
/// Every extension owns one isolated `DalvikSession` (bjvm-backed) behind a serial
/// queue. The session translates every `classes*.dex` image to one verified JAR
/// (`DexToClassConverter`) and loads it with the Kotlin/Kotlinx runtime JARs bundled
/// in `JvmRuntime` plus the native iOS shims.
final class JvmExtensionRuntime: @unchecked Sendable {
    private let database: AppDatabase
    private let lock = NSLock()
    private var sessions: [String: DalvikSession] = [:]

    init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Calls

    func call(extension ext: InstalledExtension, method: String, arguments: [JSONValue]) async throws -> JSONValue {
        switch method {
        case "popular":
            return try await fetchPopularAnime(extension: ext, page: intArgument(arguments, 0) ?? 1)
        case "latest":
            return try await fetchLatestUpdates(extension: ext, page: intArgument(arguments, 0) ?? 1)
        case "search":
            let query = arguments.first?.stringValue ?? ""
            var filters: [String: String] = [:]
            if arguments.count > 1, let object = arguments[1].objectValue {
                for (key, value) in object {
                    if let text = value.stringValue {
                        filters[key] = text
                    }
                }
            }
            return try await fetchSearchAnime(extension: ext, page: intArgument(arguments, 2) ?? 1, query: query, filters: filters)
        case "details":
            return try await fetchAnimeDetails(extension: ext, anime: arguments.first?.objectValue ?? [:])
        case "episodes":
            return try await fetchEpisodeList(extension: ext, anime: arguments.first?.objectValue ?? [:])
        case "videos":
            return try await fetchVideoList(extension: ext, episode: arguments.first?.objectValue ?? [:])
        default:
            try requireRuntimeDirectory()
            let session = session(for: ext)
            return try await perform(on: session) { try $0.call(method: method, arguments: arguments) }
        }
    }

    func fetchPopularAnime(extension ext: InstalledExtension, page: Int = 1) async throws -> JSONValue {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.fetchPopularAnime(page: page) }
    }

    func fetchLatestUpdates(extension ext: InstalledExtension, page: Int = 1) async throws -> JSONValue {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.fetchLatestUpdates(page: page) }
    }

    func fetchSearchAnime(
        extension ext: InstalledExtension,
        page: Int = 1,
        query: String,
        filters: [String: String] = [:]
    ) async throws -> JSONValue {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.fetchSearchAnime(page: page, query: query, filters: filters) }
    }

    func fetchAnimeDetails(extension ext: InstalledExtension, anime: [String: JSONValue]) async throws -> JSONValue {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.fetchAnimeDetails(argument: anime) }
    }

    func fetchEpisodeList(extension ext: InstalledExtension, anime: [String: JSONValue]) async throws -> JSONValue {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.fetchEpisodeList(argument: anime) }
    }

    func fetchVideoList(extension ext: InstalledExtension, episode: [String: JSONValue]) async throws -> JSONValue {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.fetchVideoList(argument: episode) }
    }

    private func intArgument(_ arguments: [JSONValue], _ index: Int) -> Int? {
        guard index < arguments.count else { return nil }
        if let value = arguments[index].intValue { return value }
        if let value = arguments[index].doubleValue { return Int(value) }
        return nil
    }

    func metadata(for ext: InstalledExtension) async throws -> ExtensionMetadata {
        try requireRuntimeDirectory()
        let session = session(for: ext)
        var meta = try await perform(on: session) { try $0.metadata() }
        meta.id = ext.id
        if !ext.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.version = ext.version
        }
        if meta.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.name = ext.name
        }
        if meta.lang.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.lang = ext.lang
        }
        return meta
    }

    func validate(apkData: Data, expectedId: String?) async throws -> DalvikValidation {
        try requireRuntimeDirectory()
        let session = DalvikSession(
            extensionId: expectedId ?? "validation",
            packageHint: expectedId,
            apkData: apkData,
            apkRelativePath: nil,
            signature: "validation",
            database: database
        )
        return try await perform(on: session) { try $0.validate(expectedId: expectedId) }
    }

    func preferenceFields(extensionId: String) async throws -> [ExtensionPreferenceField] {
        guard let ext = (try? database.fetchExtensions())?.first(where: { $0.id == extensionId }), ext.kind == .dalvikAPK else {
            return []
        }
        try requireRuntimeDirectory()
        let session = session(for: ext)
        return try await perform(on: session) { try $0.preferenceFields() }
    }

    // MARK: - Cache control

    func invalidate(extensionId: String) {
        lock.lock()
        sessions.removeValue(forKey: extensionId)
        lock.unlock()
    }

    func prune(keeping extensionIds: Set<String>) {
        lock.lock()
        sessions = sessions.filter { extensionIds.contains($0.key) }
        lock.unlock()
    }

    func invalidateAll() {
        lock.lock()
        sessions.removeAll()
        lock.unlock()
    }

    // MARK: - Internal

    /// The bundled JVM runtime (jdk23.jar + Kotlin/Kotlinx JARs) must be present before
    /// any extension is translated or executed; the translated extension JAR itself is
    /// passed to bjvm by `DalvikSession` through `DalvikVM.setCachedJar`.
    private func requireRuntimeDirectory() throws {
        guard DexToClassConverter.runtimeDirectory() != nil else {
            throw DalvikError.runtime(
                "Runtime JVM introuvable dans le bundle (JvmRuntime : jdk23.jar, kotlin-stdlib et kotlinx requis)."
            )
        }
    }

    private func session(for ext: InstalledExtension) -> DalvikSession {
        let signature = "\(ext.apkPath ?? "")|\(ext.version)|\(ext.sha256 ?? "")"
        lock.lock()
        defer { lock.unlock() }
        if let existing = sessions[ext.id], existing.signature == signature {
            return existing
        }
        let created = DalvikSession(
            extensionId: ext.id,
            packageHint: ext.packageName ?? ext.id,
            apkData: nil,
            apkRelativePath: ext.apkPath,
            signature: signature,
            database: database
        )
        sessions[ext.id] = created
        return created
    }

    private func perform<T>(on session: DalvikSession, _ operation: @escaping (DalvikSession) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            session.queue.submit {
                do {
                    continuation.resume(returning: try operation(session))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
