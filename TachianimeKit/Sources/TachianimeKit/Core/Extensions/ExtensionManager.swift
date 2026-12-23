import Combine
import Foundation

private struct FeedJob: Sendable {
    enum Kind: Sendable {
        case search
        case latest
    }

    let index: Int
    let id: String
    let title: String
    let extensionId: String
    let extensionName: String
    let savedSearchId: Int64?
    let kind: Kind
    let query: String
    let filters: [String: String]
}

/// Owns installed extensions, repositories, the JavaScript runtime and every browse operation.
@MainActor
final class ExtensionManager: ObservableObject {
    static let bundledRepositoryURL = "bundled://tachianime-demo-repo"

    @Published private(set) var installed: [InstalledExtension] = []
    @Published private(set) var repositories: [RepositoryRecord] = []
    @Published private(set) var repositoryIndexes: [String: RepositoryIndex] = [:]
    @Published private(set) var busyExtensionIds: Set<String> = []
    @Published var lastError: String?

    let database: AppDatabase
    let settings: AppSettings

    private let runtime: ExtensionRuntime
    private let recommendations = RecommendationsService()
    private var metadataCache: [String: ExtensionMetadata] = [:]
    private var filtersCache: [String: [FilterDefinition]] = [:]
    private var warmingIds: Set<String> = []
    private var isBootstrapping = false

    init(database: AppDatabase, settings: AppSettings) {
        self.database = database
        self.settings = settings
        self.runtime = ExtensionRuntime(database: database)
    }

    // MARK: - Lifecycle

    /// Registers the bundled demo repository, installs the bundled demo extensions on first launch,
    /// warms metadata caches and refreshes remote repositories in the background.
    func bootstrap() async {
        guard !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }
        reload()
        if let index = bundledIndex() {
            let existing = repositories.first { $0.url == Self.bundledRepositoryURL }
            let record = RepositoryRecord(
                url: Self.bundledRepositoryURL,
                name: index.name ?? existing?.name ?? "Dépôt de démonstration",
                isBundled: true,
                addedAt: existing?.addedAt ?? Date(),
                lastRefreshedAt: Date(),
                extensionCount: index.extensions.count
            )
            try? database.saveRepository(record)
            reload()
        }
        _ = await installBundledExtensionsIfNeeded()
        warmAllMetadata()
        let hasRemoteRepositories = repositories.contains { !$0.isBundled }
        if hasRemoteRepositories {
            Task { [weak self] in
                guard let self else { return }
                await self.refreshAllRepositories()
            }
        }
    }

    func reload() {
        let loadedExtensions = (try? database.fetchExtensions()) ?? []
        let loadedRepositories = (try? database.fetchRepositories()) ?? []
        installed = loadedExtensions
        runtime.prune(keeping: Set(loadedExtensions.map { $0.id }))
        repositories = loadedRepositories.sorted { lhs, rhs in
            if lhs.isBundled != rhs.isBundled { return lhs.isBundled }
            return lhs.addedAt < rhs.addedAt
        }
        let validRemoteURLs = Set(repositories.filter { !$0.isBundled }.map { $0.url })
        repositoryIndexes = repositoryIndexes.filter { key, _ in
            key == Self.bundledRepositoryURL || validRemoteURLs.contains(key)
        }
        _ = bundledIndex()
        hydrateRepositoryIndexesFromCache()
        NotificationCenter.default.post(name: .tachianimeExtensionsDidChange, object: nil)
    }

    var enabledExtensions: [InstalledExtension] {
        installed.filter { $0.enabled }
    }

    func extensionRecord(id: String) -> InstalledExtension? {
        installed.first { $0.id == id }
    }

    private func bundledIndex() -> RepositoryIndex? {
        if let existing = repositoryIndexes[Self.bundledRepositoryURL] {
            return existing
        }
        do {
            let index = try ExtensionRepositoryService.loadBundledIndex()
            repositoryIndexes[Self.bundledRepositoryURL] = index
            return index
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Restores cached `index.min.json` payloads from SQLite so repositories stay browsable offline.
    private func hydrateRepositoryIndexesFromCache() {
        for repo in repositories where !repo.isBundled {
            guard repositoryIndexes[repo.url] == nil else { continue }
            guard let cached = try? database.fetchRepositoryIndex(url: repo.url),
                  let data = cached.payload.data(using: .utf8),
                  let index = try? JSONDecoder().decode(RepositoryIndex.self, from: data) else {
                continue
            }
            repositoryIndexes[repo.url] = index
        }
    }

    // MARK: - Repositories

    @discardableResult
    func addRepository(urlString: String) async throws -> RepositoryIndex {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == Self.bundledRepositoryURL {
            reload()
            if let index = bundledIndex() { return index }
            throw ExtensionError.notFound("dépôt de démonstration")
        }
        guard let url = ExtensionRepositoryService.normalizeRepositoryURL(trimmed) else {
            throw ExtensionError.network("URL de dépôt invalide. Exemple : https://exemple.org/index.min.json")
        }
        let index = try await fetchIndex(from: url)
        let key = url.absoluteString
        let existing = repositories.first { $0.url == key }
        let record = RepositoryRecord(
            url: key,
            name: index.name ?? existing?.name ?? (url.host ?? "Dépôt"),
            isBundled: false,
            addedAt: existing?.addedAt ?? Date(),
            lastRefreshedAt: Date(),
            extensionCount: index.extensions.count
        )
        try database.saveRepository(record)
        repositoryIndexes[key] = index
        reload()
        return index
    }

    @discardableResult
    func refreshRepository(url: String) async throws -> RepositoryIndex {
        if url == Self.bundledRepositoryURL {
            let index = try ExtensionRepositoryService.loadBundledIndex()
            repositoryIndexes[Self.bundledRepositoryURL] = index
            let existing = repositories.first { $0.url == Self.bundledRepositoryURL }
            let record = RepositoryRecord(
                url: Self.bundledRepositoryURL,
                name: index.name ?? existing?.name ?? "Dépôt de démonstration",
                isBundled: true,
                addedAt: existing?.addedAt ?? Date(),
                lastRefreshedAt: Date(),
                extensionCount: index.extensions.count
            )
            try? database.saveRepository(record)
            reload()
            return index
        }
        guard let normalized = ExtensionRepositoryService.normalizeRepositoryURL(url) else {
            throw ExtensionError.network("URL de dépôt invalide.")
        }
        let existing = repositories.first { $0.url == url || $0.url == normalized.absoluteString }
        let key = existing?.url ?? normalized.absoluteString
        let index = try await fetchIndex(from: normalized)
        let record = RepositoryRecord(
            url: key,
            name: index.name ?? existing?.name ?? (normalized.host ?? "Dépôt"),
            isBundled: false,
            addedAt: existing?.addedAt ?? Date(),
            lastRefreshedAt: Date(),
            extensionCount: index.extensions.count
        )
        try database.saveRepository(record)
        if key != normalized.absoluteString, let cached = try? database.fetchRepositoryIndex(url: normalized.absoluteString) {
            try? database.saveRepositoryIndex(url: key, payload: cached.payload, fetchedAt: cached.fetchedAt)
        }
        repositoryIndexes[key] = index
        reload()
        return index
    }

    func refreshAllRepositories() async {
        let urls = repositories.map(\.url)
        var failures: [String] = []
        for url in urls {
            do {
                _ = try await refreshRepository(url: url)
            } catch {
                failures.append("\(url) : \(error.localizedDescription)")
            }
        }
        lastError = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    func removeRepository(url: String) throws {
        if url == Self.bundledRepositoryURL {
            throw ExtensionError.runtime("Le dépôt de démonstration ne peut pas être supprimé.")
        }
        try database.deleteRepository(url: url)
        repositoryIndexes.removeValue(forKey: url)
        reload()
    }

    func extensionsAvailable(in repositoryURL: String) -> [RepositoryExtension] {
        repositoryIndexes[repositoryURL]?.extensions ?? []
    }

    private func fetchIndex(from url: URL) async throws -> RepositoryIndex {
        let data: Data
        do {
            data = try await ExtensionRepositoryService.fetchData(from: url, headers: ["Accept": "application/json"], timeout: 30)
        } catch {
            // Network failure: reuse the cached index payload when available.
            if let cached = try? database.fetchRepositoryIndex(url: url.absoluteString),
               let cachedData = cached.payload.data(using: .utf8),
               let index = try? JSONDecoder().decode(RepositoryIndex.self, from: cachedData) {
                return index
            }
            throw error
        }
        do {
            let index = try JSONDecoder().decode(RepositoryIndex.self, from: data)
            if let payload = String(data: data, encoding: .utf8), !payload.isEmpty {
                try? database.saveRepositoryIndex(url: url.absoluteString, payload: payload, fetchedAt: Date())
            }
            return index
        } catch {
            throw ExtensionError.decoding("Index de dépôt illisible : \(error.localizedDescription)")
        }
    }

    // MARK: - Installation

    @discardableResult
    func install(extension ext: RepositoryExtension, repositoryURL: String) async throws -> InstalledExtension {
        let id = ext.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw ExtensionError.invalidScript("Extension sans identifiant dans l'index du dépôt.")
        }
        busyExtensionIds.insert(id)
        defer { busyExtensionIds.remove(id) }

        if ext.kind == .dalvikAPK {
            return try await installAPK(extension: ext, repositoryURL: repositoryURL)
        }

        let loaded = try await loadScript(script: ext.script, repositoryURL: repositoryURL)
        if let expected = ext.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !expected.isEmpty {
            let actual = ExtensionRepositoryService.sha256Hex(loaded.data)
            guard actual == expected else {
                throw ExtensionError.invalidScript("Empreinte SHA-256 incorrecte pour « \(ext.name) ».")
            }
        }

        let meta = try await runtime.validate(code: loaded.code, expectedId: id)
        let existing = installed.first { $0.id == id } ?? ((try? database.fetchExtensions()) ?? []).first { $0.id == id }
        let indexName = ext.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let indexVersion = ext.version.trimmingCharacters(in: .whitespacesAndNewlines)
        let indexLang = ext.lang.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = !indexName.isEmpty ? indexName : (meta.name.isEmpty ? id : meta.name)
        let resolvedVersion = !indexVersion.isEmpty ? indexVersion : meta.version
        let resolvedLang = !indexLang.isEmpty ? indexLang : meta.lang
        let record = InstalledExtension(
            id: id,
            name: resolvedName,
            version: resolvedVersion,
            lang: resolvedLang,
            nsfw: ext.nsfw,
            icon: ext.icon,
            summary: ext.summary,
            scriptURL: loaded.resolvedURL,
            repositoryURL: repositoryURL,
            code: loaded.code,
            installedAt: existing?.installedAt ?? Date(),
            enabled: existing?.enabled ?? true,
            sha256: ExtensionRepositoryService.sha256Hex(loaded.data)
        )
        try database.saveExtension(record)
        runtime.invalidate(extensionId: id)
        metadataCache[id] = meta
        filtersCache[id] = meta.filters
        reload()
        return record
    }

    /// Downloads, validates and installs a Dalvik APK extension. The archive is stored on disk
    /// and its identifier, package name, version, sources and relative APK path are saved in SQLite.
    private func installAPK(extension ext: RepositoryExtension, repositoryURL: String) async throws -> InstalledExtension {
        let id = ext.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let apkReference = (ext.apk ?? ext.script).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apkReference.isEmpty else {
            throw ExtensionError.invalidScript("Aucune archive APK déclarée pour cette extension.")
        }
        guard let apkURL = ExtensionRepositoryService.resolveAPKURL(apk: apkReference, repositoryURL: repositoryURL) else {
            throw ExtensionError.invalidScript("URL d'archive APK invalide : \(apkReference)")
        }
        let data = try await ExtensionRepositoryService.fetchData(
            from: apkURL,
            headers: ["Accept": "application/vnd.android.package-archive, application/octet-stream, */*"],
            timeout: 60
        )
        guard !data.isEmpty else {
            throw ExtensionError.invalidScript("L'archive APK téléchargée est vide.")
        }
        if let expected = ext.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !expected.isEmpty {
            let actual = ExtensionRepositoryService.sha256Hex(data)
            guard actual == expected else {
                throw ExtensionError.invalidScript("Empreinte SHA-256 incorrecte pour « \(ext.name) ».")
            }
        }

        let validation = try await runtime.validateAPK(apkData: data, expectedId: id)
        let existing = installed.first { $0.id == id } ?? ((try? database.fetchExtensions()) ?? []).first { $0.id == id }
        let indexName = ext.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let indexVersion = ext.version.trimmingCharacters(in: .whitespacesAndNewlines)
        let indexLang = ext.lang.trimmingCharacters(in: .whitespacesAndNewlines)
        let metaName = validation.metadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = validation.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = !indexName.isEmpty
            ? indexName
            : (!fallbackName.isEmpty ? fallbackName : (!metaName.isEmpty ? metaName : id))
        let resolvedVersion = !indexVersion.isEmpty ? indexVersion : validation.metadata.version
        let resolvedLang = !indexLang.isEmpty ? indexLang : (validation.metadata.lang.isEmpty ? "all" : validation.metadata.lang)
        let packageName: String
        if let pkg = ext.packageName, !pkg.isEmpty {
            packageName = pkg
        } else if !validation.packageName.isEmpty {
            packageName = validation.packageName
        } else {
            packageName = id
        }
        let sources = validation.sources.isEmpty ? ext.sources : validation.sources
        let relativePath = try DalvikExtensionStorage.saveAPK(data, extensionId: id, version: resolvedVersion)
        let record = InstalledExtension(
            id: id,
            name: resolvedName,
            version: resolvedVersion,
            lang: resolvedLang,
            nsfw: ext.nsfw,
            icon: ext.icon,
            summary: ext.summary,
            scriptURL: apkURL.absoluteString,
            repositoryURL: repositoryURL,
            code: "",
            installedAt: existing?.installedAt ?? Date(),
            enabled: existing?.enabled ?? true,
            sha256: ExtensionRepositoryService.sha256Hex(data),
            kind: .dalvikAPK,
            packageName: packageName,
            apkPath: relativePath,
            versionCode: ext.versionCode ?? validation.versionCode,
            sources: sources
        )
        do {
            try database.saveExtension(record)
        } catch {
            DalvikExtensionStorage.deleteAPK(relativePath: relativePath)
            throw error
        }
        if let oldPath = existing?.apkPath, oldPath != relativePath {
            DalvikExtensionStorage.deleteAPK(relativePath: oldPath)
        }
        runtime.invalidate(extensionId: id)
        var meta = validation.metadata
        meta.id = id
        meta.name = resolvedName
        meta.version = resolvedVersion
        meta.lang = resolvedLang
        metadataCache[id] = meta
        filtersCache[id] = meta.filters
        reload()
        return record
    }

    @discardableResult
    func installBundledExtensionsIfNeeded() async -> Int {
        reload()
        guard let index = bundledIndex() else { return 0 }
        let seedKey = "tachianime.bundledExtensionsSeeded"
        let alreadySeeded = UserDefaults.standard.bool(forKey: seedKey)
        let existingIds = Set(installed.map { $0.id })
        if !installed.isEmpty, index.extensions.allSatisfy({ existingIds.contains($0.id) }) {
            // Everything is already present (e.g. seeded before the flag existed): record the flag once.
            if !alreadySeeded {
                UserDefaults.standard.set(true, forKey: seedKey)
            }
            return 0
        }
        // First launch (or a previous partial seeding): install every missing demo extension.
        // Once a complete seeding succeeded, respect deliberate uninstalls (even of all demos).
        guard !alreadySeeded else { return 0 }
        var count = 0
        for ext in index.extensions where !existingIds.contains(ext.id) {
            do {
                _ = try await install(extension: ext, repositoryURL: Self.bundledRepositoryURL)
                count += 1
            } catch {
                lastError = "Installation de « \(ext.name) » impossible : \(error.localizedDescription)"
            }
        }
        reload()
        let installedIds = Set(installed.map { $0.id })
        if index.extensions.allSatisfy({ installedIds.contains($0.id) }) {
            UserDefaults.standard.set(true, forKey: seedKey)
        }
        return count
    }

    @discardableResult
    func updateExtension(id: String) async throws -> InstalledExtension? {
        guard let record = extensionRecord(id: id) ?? ((try? database.fetchExtensions()) ?? []).first(where: { $0.id == id }) else {
            throw ExtensionError.notFound(id)
        }
        if let repositoryURL = record.repositoryURL, !repositoryURL.isEmpty {
            if repositoryURL == Self.bundledRepositoryURL {
                if bundledIndex() == nil {
                    throw ExtensionError.notFound("index du dépôt de démonstration")
                }
            } else if repositoryIndexes[repositoryURL] == nil {
                _ = try? await refreshRepository(url: repositoryURL)
            }
            guard let index = repositoryIndexes[repositoryURL], let ext = index.extensions.first(where: { $0.id == id }) else {
                throw ExtensionError.notFound("\(id) dans le dépôt \(repositoryURL)")
            }
            return try await install(extension: ext, repositoryURL: repositoryURL)
        }
        if record.kind == .dalvikAPK {
            throw ExtensionError.runtime("Cette extension APK n'a pas de dépôt de mise à jour.")
        }
        if let scriptURL = record.scriptURL, scriptURL.hasPrefix("http") {
            return try await installStandaloneScript(remoteURL: scriptURL, repositoryURL: nil, existing: record)
        }
        throw ExtensionError.runtime("Cette extension n'a pas de source de mise à jour.")
    }

    func uninstall(id: String) throws {
        guard installed.contains(where: { $0.id == id }) || ((try? database.fetchExtensions()) ?? []).contains(where: { $0.id == id }) else {
            throw ExtensionError.notFound(id)
        }
        try database.deleteExtension(id: id)
        try? database.deleteExtensionPreferences(extensionId: id)
        DalvikExtensionStorage.deleteDirectory(extensionId: id)
        runtime.invalidate(extensionId: id)
        metadataCache.removeValue(forKey: id)
        filtersCache.removeValue(forKey: id)
        reload()
    }

    func setEnabled(id: String, enabled: Bool) throws {
        var record: InstalledExtension
        if let current = installed.first(where: { $0.id == id }) {
            record = current
        } else if let stored = try database.fetchExtensions().first(where: { $0.id == id }) {
            record = stored
        } else {
            throw ExtensionError.notFound(id)
        }
        guard record.enabled != enabled else { return }
        record.enabled = enabled
        try database.saveExtension(record)
        if !enabled {
            runtime.invalidate(extensionId: id)
        }
        reload()
    }

    @discardableResult
    func installScript(fromRemoteURL urlString: String) async throws -> InstalledExtension {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ExtensionError.network("URL de script invalide. Exemple : https://exemple.org/extension.js")
        }
        return try await installStandaloneScript(remoteURL: url.absoluteString, repositoryURL: nil, existing: nil)
    }

    private func installStandaloneScript(remoteURL: String, repositoryURL: String?, existing: InstalledExtension?) async throws -> InstalledExtension {
        guard let url = URL(string: remoteURL) else {
            throw ExtensionError.network("URL de script invalide.")
        }
        busyExtensionIds.insert("standalone-\(url.lastPathComponent)")
        defer { busyExtensionIds.remove("standalone-\(url.lastPathComponent)") }
        let data = try await ExtensionRepositoryService.fetchData(from: url, headers: ["Accept": "*/*"], timeout: 30)
        guard let code = String(data: data, encoding: .utf8), !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtensionError.invalidScript("Le script téléchargé est vide ou illisible.")
        }
        let meta = try await runtime.validate(code: code, expectedId: nil)
        if let existing, existing.id != meta.id {
            throw ExtensionError.invalidScript("L'identifiant du script (« \(meta.id) ») ne correspond pas à celui de l'extension installée (« \(existing.id) »).")
        }
        let record = InstalledExtension(
            id: meta.id,
            name: meta.name.isEmpty ? meta.id : meta.name,
            version: meta.version,
            lang: meta.lang,
            nsfw: false,
            icon: nil,
            summary: "Script installé depuis \(url.host ?? "une URL")",
            scriptURL: remoteURL,
            repositoryURL: repositoryURL,
            code: code,
            installedAt: existing?.installedAt ?? Date(),
            enabled: existing?.enabled ?? true,
            sha256: ExtensionRepositoryService.sha256Hex(data)
        )
        try database.saveExtension(record)
        runtime.invalidate(extensionId: record.id)
        metadataCache[record.id] = meta
        filtersCache[record.id] = meta.filters
        reload()
        return record
    }

    private func loadScript(script: String, repositoryURL: String) async throws -> (code: String, data: Data, resolvedURL: String) {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ExtensionError.invalidScript("Aucun script déclaré pour cette extension.")
        }
        let isBundled = repositoryURL == Self.bundledRepositoryURL || trimmed.hasPrefix("bundled://")
        if isBundled {
            let fileName: String
            if trimmed.hasPrefix("bundled://") {
                fileName = String(trimmed.dropFirst("bundled://".count))
            } else {
                fileName = trimmed
            }
            let safeName = (fileName as NSString).lastPathComponent
            let code = try ExtensionRepositoryService.loadBundledCode(fileName: safeName)
            guard let data = code.data(using: .utf8) else {
                throw ExtensionError.invalidScript("Script embarqué illisible : \(safeName)")
            }
            return (code, data, "bundled://\(safeName)")
        }
        guard let url = ExtensionRepositoryService.resolveScriptURL(script: trimmed, repositoryURL: repositoryURL) else {
            throw ExtensionError.invalidScript("URL de script invalide : \(trimmed)")
        }
        let data = try await ExtensionRepositoryService.fetchData(from: url, headers: ["Accept": "*/*"], timeout: 30)
        guard let code = String(data: data, encoding: .utf8), !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtensionError.invalidScript("Le script téléchargé est vide ou illisible.")
        }
        return (code, data, url.absoluteString)
    }

    // MARK: - Metadata and filters

    func filters(for extensionId: String) -> [FilterDefinition] {
        if let cached = filtersCache[extensionId] {
            return cached
        }
        if let ext = extensionRecord(id: extensionId), metadataCache[extensionId]?.version != ext.version {
            Task { [weak self] in
                await self?.warmMetadata(for: ext, force: true)
            }
        }
        return []
    }

    private func warmAllMetadata() {
        let targets = installed.filter { $0.enabled }
        guard !targets.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            for ext in targets {
                await self.warmMetadata(for: ext, force: false)
            }
        }
    }

    private func warmMetadata(for ext: InstalledExtension, force: Bool) async {
        if !force, let cached = metadataCache[ext.id], cached.version == ext.version, filtersCache[ext.id] != nil {
            return
        }
        guard !warmingIds.contains(ext.id) else { return }
        warmingIds.insert(ext.id)
        defer { warmingIds.remove(ext.id) }
        do {
            let meta = try await runtime.metadata(for: ext)
            metadataCache[ext.id] = meta
            filtersCache[ext.id] = meta.filters
            objectWillChange.send()
        } catch {
            print("[Tachianime][extensions] Métadonnées indisponibles pour \(ext.id) : \(error.localizedDescription)")
        }
    }

    private func requireMetadata(for ext: InstalledExtension) async throws -> ExtensionMetadata {
        if let cached = metadataCache[ext.id], cached.version == ext.version {
            return cached
        }
        let meta = try await runtime.metadata(for: ext)
        metadataCache[ext.id] = meta
        filtersCache[ext.id] = meta.filters
        objectWillChange.send()
        return meta
    }

    // MARK: - Browse

    func popular(extensionId: String, page: Int = 1) async throws -> AnimePage {
        let ext = try requireEnabledExtension(extensionId)
        let value = try await runtime.call(extension: ext, method: "popular", arguments: [.int(max(page, 1))])
        return parseAnimePage(value, sourceId: ext.id)
    }

    func latest(extensionId: String, page: Int = 1) async throws -> AnimePage {
        let ext = try requireEnabledExtension(extensionId)
        let meta = try await requireMetadata(for: ext)
        guard meta.supportsLatest else {
            throw ExtensionError.runtime("Cette extension ne propose pas de derniers ajouts.")
        }
        let value = try await runtime.call(extension: ext, method: "latest", arguments: [.int(max(page, 1))])
        return parseAnimePage(value, sourceId: ext.id)
    }

    func search(extensionId: String, query: String, filters: [String: String] = [:], page: Int = 1) async throws -> AnimePage {
        let ext = try requireEnabledExtension(extensionId)
        var filterObject: [String: JSONValue] = [:]
        for (key, value) in filters where !key.isEmpty {
            filterObject[key] = .string(value)
        }
        let value = try await runtime.call(
            extension: ext,
            method: "search",
            arguments: [.string(query), .object(filterObject), .int(max(page, 1))]
        )
        return parseAnimePage(value, sourceId: ext.id)
    }

    func details(for anime: Anime) async throws -> Anime {
        let ext = try requireEnabledExtension(anime.sourceId)
        let raw = try await runtime.call(extension: ext, method: "details", arguments: [animeArgument(anime)])
        var detailValue = raw
        if let object = raw.objectValue {
            if let nested = object["anime"] ?? object["data"] {
                detailValue = nested
            }
        }
        guard let dto = decodeJSON(AnimeDTO.self, from: detailValue) else {
            return anime
        }
        let title = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = dto.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let studio = dto.studio?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Anime(
            id: anime.id,
            sourceId: anime.sourceId,
            url: anime.url,
            title: (!title.isEmpty && title != "Sans titre") ? title : anime.title,
            thumbnail: normalizedURLString(dto.thumbnail) ?? anime.thumbnail,
            banner: normalizedURLString(dto.banner) ?? anime.banner ?? normalizedURLString(dto.thumbnail) ?? anime.thumbnail,
            description: (description?.isEmpty == false) ? description : anime.description,
            genres: dto.genres.isEmpty ? anime.genres : dto.genres,
            status: dto.status == .unknown ? anime.status : dto.status,
            studio: (studio?.isEmpty == false) ? studio : anime.studio,
            year: dto.year ?? anime.year,
            alternativeTitles: dto.alternativeTitles.isEmpty ? anime.alternativeTitles : dto.alternativeTitles,
            malId: dto.malId ?? anime.malId,
            anilistId: dto.anilistId ?? anime.anilistId
        )
    }

    func episodes(for anime: Anime) async throws -> [EpisodeDTO] {
        let ext = try requireEnabledExtension(anime.sourceId)
        let raw = try await runtime.call(extension: ext, method: "episodes", arguments: [animeArgument(anime)])
        var listValue = raw
        if let object = raw.objectValue, let nested = object["episodes"] ?? object["data"] {
            listValue = nested
        }
        guard let array = listValue.arrayValue else {
            return []
        }
        var result: [EpisodeDTO] = []
        var seen = Set<String>()
        for item in array {
            guard var dto = decodeJSON(EpisodeDTO.self, from: item) else { continue }
            let url = dto.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, !seen.contains(url) else { continue }
            seen.insert(url)
            dto.url = url
            if dto.number == nil {
                dto.number = Double(result.count + 1)
            }
            result.append(dto)
        }
        return result
    }

    func videos(for episode: Episode, anime: Anime) async throws -> [VideoSource] {
        let sourceId = episode.sourceId.isEmpty ? anime.sourceId : episode.sourceId
        let ext = try requireEnabledExtension(sourceId)
        var argument: [String: JSONValue] = [
            "url": .string(episode.url),
            "number": .double(episode.number),
            "title": .string(episode.title ?? ""),
            "animeUrl": .string(anime.url),
            "animeTitle": .string(anime.title)
        ]
        if let scanlator = episode.scanlator, !scanlator.isEmpty {
            argument["scanlator"] = .string(scanlator)
        }
        let raw = try await runtime.call(extension: ext, method: "videos", arguments: [.object(argument)])
        let listValue = flattenVideoValue(raw)
        let items = listValue.arrayValue ?? []

        var sources: [VideoSource] = []
        var seen = Set<String>()
        for item in items {
            guard var source = decodeJSON(VideoSource.self, from: item) else { continue }
            let trimmedURL = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = trimmedURL.hasPrefix("//") ? "https:" + trimmedURL : trimmedURL
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  url.host != nil else {
                continue
            }
            source.url = url.absoluteString
            if source.quality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                source.quality = "Auto"
            }
            var cleanHeaders: [String: String] = [:]
            for (name, value) in source.headers where !name.isEmpty && !value.isEmpty {
                cleanHeaders[name] = value
            }
            source.headers = cleanHeaders
            source.subtitles = source.subtitles.compactMap { subtitle in
                var clean = subtitle
                let rawURL = clean.url.trimmingCharacters(in: .whitespacesAndNewlines)
                let candidateURL = rawURL.hasPrefix("//") ? "https:" + rawURL : rawURL
                guard let subtitleURL = URL(string: candidateURL),
                      let subtitleScheme = subtitleURL.scheme?.lowercased(),
                      subtitleScheme == "http" || subtitleScheme == "https" else {
                    return nil
                }
                clean.url = subtitleURL.absoluteString
                if clean.lang.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    clean.lang = "und"
                }
                return clean
            }
            if source.type == nil || source.type?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                if source.isHLS {
                    source.type = "hls"
                } else {
                    let ext = (URL(string: source.url)?.pathExtension ?? "").lowercased()
                    if ["mp4", "m4v", "mkv", "webm", "mov", "ogv", "ts"].contains(ext) {
                        source.type = ext
                    }
                }
            }
            let key = source.id
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            sources.append(source)
        }
        guard !sources.isEmpty else {
            throw ExtensionError.runtime("Aucune source vidéo lisible trouvée pour cet épisode.")
        }
        return sources
    }

    private func flattenVideoValue(_ raw: JSONValue) -> JSONValue {
        guard let object = raw.objectValue else { return raw }
        if let nested = object["sources"] ?? object["videos"] ?? object["data"] {
            return nested
        }
        if let hosters = object["hosters"]?.arrayValue {
            var flattened: [JSONValue] = []
            for hoster in hosters {
                guard let hosterObject = hoster.objectValue else { continue }
                let serverName = hosterObject["name"]?.stringValue ?? hosterObject["server"]?.stringValue
                let videos = hosterObject["videos"]?.arrayValue ?? hosterObject["sources"]?.arrayValue ?? []
                for video in videos {
                    if case let .object(videoObject) = video {
                        var copy = videoObject
                        if copy["server"] == nil, let serverName, !serverName.isEmpty {
                            copy["server"] = .string(serverName)
                        }
                        flattened.append(.object(copy))
                    } else {
                        flattened.append(video)
                    }
                }
            }
            return .array(flattened)
        }
        return raw
    }

    func sourceRecommendations(for anime: Anime) async -> [Anime] {
        guard let ext = try? requireEnabledExtension(anime.sourceId) else { return [] }
        do {
            let raw = try await runtime.call(extension: ext, method: "recommendations", arguments: [animeArgument(anime)])
            return parseAnimeList(raw, sourceId: ext.id).filter { $0.url != anime.url }
        } catch {
            return []
        }
    }

    // MARK: - Global search

    func globalSearch(query: String, filtersByExtension: [String: [String: String]] = [:]) async -> [GlobalSearchGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let targets = installed.filter { $0.enabled && !(settings.nsfwHidden && $0.nsfw) }
        guard !targets.isEmpty else { return [] }

        let groups: [GlobalSearchGroup] = await withTaskGroup(of: (Int, GlobalSearchGroup).self) { group in
            for (index, ext) in targets.enumerated() {
                let filters = filtersByExtension[ext.id] ?? [:]
                group.addTask { @MainActor [manager = self] in
                    do {
                        let page = try await manager.search(extensionId: ext.id, query: trimmed, filters: filters, page: 1)
                        return (index, GlobalSearchGroup(extensionId: ext.id, extensionName: ext.name, anime: page.anime, errorMessage: nil))
                    } catch {
                        return (index, GlobalSearchGroup(extensionId: ext.id, extensionName: ext.name, anime: [], errorMessage: error.localizedDescription))
                    }
                }
            }
            var collected: [(Int, GlobalSearchGroup)] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        return groups
    }

    // MARK: - Recommendations

    func communityRecommendations(for anime: Anime) async -> [RecommendationItem] {
        await recommendations.community(for: anime)
    }

    func allRecommendations(for anime: Anime) async -> [RecommendationItem] {
        async let sourceTask = sourceRecommendations(for: anime)
        async let communityTask = communityRecommendations(for: anime)
        let (source, community) = await (sourceTask, communityTask)
        let sourceName = extensionRecord(id: anime.sourceId)?.name ?? "la source"
        let sourceItems = source.map { item in
            RecommendationItem(
                id: "source-\(item.id)",
                title: item.title,
                coverURL: item.thumbnail,
                subtitle: "Suggestion de \(sourceName)",
                anime: item,
                remoteId: nil,
                origin: .source
            )
        }
        return sourceItems + community
    }

    // MARK: - Feed

    func feedSections() async -> [FeedSection] {
        let searches = savedSearches()
        let targets = installed.filter { $0.enabled && !(settings.nsfwHidden && $0.nsfw) }
        let targetIds = Set(targets.map(\.id))
        let relevantSearches = searches.filter { targetIds.contains($0.extensionId) }

        var jobs: [FeedJob] = []
        var coveredLatest = Set<String>()
        for (index, search) in relevantSearches.enumerated() {
            let ext = targets.first { $0.id == search.extensionId }
            jobs.append(FeedJob(
                index: index,
                id: "saved-\(search.id ?? Int64(index))-\(search.extensionId)",
                title: search.name,
                extensionId: search.extensionId,
                extensionName: ext?.name ?? search.extensionId,
                savedSearchId: search.id,
                kind: .search,
                query: search.query,
                filters: search.filters
            ))
            let trimmedQuery = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasActiveFilters = search.filters.contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if trimmedQuery.isEmpty && !hasActiveFilters {
                coveredLatest.insert(search.extensionId)
            }
        }

        var nextIndex = jobs.count
        for ext in targets {
            if coveredLatest.contains(ext.id) { continue }
            guard let meta = await metadataFor(ext), meta.supportsLatest else { continue }
            jobs.append(FeedJob(
                index: nextIndex,
                id: "latest-\(ext.id)",
                title: "Dernières sorties",
                extensionId: ext.id,
                extensionName: ext.name,
                savedSearchId: nil,
                kind: .latest,
                query: "",
                filters: [:]
            ))
            nextIndex += 1
        }

        guard !jobs.isEmpty else { return [] }

        let sections: [FeedSection] = await withTaskGroup(of: (Int, FeedSection).self) { group in
            for job in jobs {
                group.addTask { @MainActor [manager = self] in
                    var anime: [Anime] = []
                    var errorMessage: String?
                    do {
                        switch job.kind {
                        case .search:
                            let page = try await manager.search(extensionId: job.extensionId, query: job.query, filters: job.filters, page: 1)
                            anime = page.anime
                        case .latest:
                            let page = try await manager.latest(extensionId: job.extensionId, page: 1)
                            anime = page.anime
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                    let section = FeedSection(
                        id: job.id,
                        title: job.title,
                        extensionId: job.extensionId,
                        extensionName: job.extensionName,
                        anime: anime,
                        errorMessage: errorMessage,
                        savedSearchId: job.savedSearchId
                    )
                    return (job.index, section)
                }
            }
            var collected: [(Int, FeedSection)] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        return sections
    }

    private func metadataFor(_ ext: InstalledExtension) async -> ExtensionMetadata? {
        if let cached = metadataCache[ext.id], cached.version == ext.version {
            return cached
        }
        do {
            let meta = try await runtime.metadata(for: ext)
            metadataCache[ext.id] = meta
            filtersCache[ext.id] = meta.filters
            objectWillChange.send()
            return meta
        } catch {
            return nil
        }
    }

    // MARK: - Saved searches

    func savedSearches() -> [SavedSearch] {
        (try? database.fetchSavedSearches()) ?? []
    }

    @discardableResult
    func saveSearch(name: String, extensionId: String, query: String, filters: [String: String]) throws -> SavedSearch {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName: String
        if !trimmedName.isEmpty {
            finalName = trimmedName
        } else if !trimmedQuery.isEmpty {
            finalName = trimmedQuery
        } else {
            finalName = "Recherche \(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short))"
        }
        var cleanFilters: [String: String] = [:]
        for (key, value) in filters where !key.isEmpty && !value.isEmpty {
            cleanFilters[key] = value
        }
        let search = SavedSearch(name: finalName, extensionId: extensionId, query: trimmedQuery, filters: cleanFilters)
        return try database.saveSavedSearch(search)
    }

    func deleteSavedSearch(id: Int64) throws {
        try database.deleteSavedSearch(id: id)
    }

    // MARK: - Cache control

    func invalidateRuntime(for extensionId: String) {
        runtime.invalidate(extensionId: extensionId)
        metadataCache.removeValue(forKey: extensionId)
        filtersCache.removeValue(forKey: extensionId)
    }

    // MARK: - Dynamic preferences

    /// Returns the preference form declared by an extension (APK extensions with a preference screen).
    func preferenceFields(for extensionId: String) async throws -> [ExtensionPreferenceField] {
        let record = installed.first(where: { $0.id == extensionId })
            ?? ((try? database.fetchExtensions()) ?? []).first(where: { $0.id == extensionId })
        guard let record else {
            throw ExtensionError.notFound(extensionId)
        }
        return try await runtime.preferenceFields(extensionId: record)
    }

    /// Current stored preference values of an extension (isolated per extension identifier).
    func storedPreferences(for extensionId: String) -> [String: JSONValue] {
        (try? database.extensionPreferences(extensionId: extensionId)) ?? [:]
    }

    /// Persists one preference value for an extension. A `nil` value removes the key.
    func setPreference(extensionId: String, key: String, value: JSONValue?) throws {
        let exists = installed.contains(where: { $0.id == extensionId })
            || ((try? database.fetchExtensions()) ?? []).contains(where: { $0.id == extensionId })
        guard exists else {
            throw ExtensionError.notFound(extensionId)
        }
        guard !key.isEmpty else { return }
        try database.setExtensionPreference(extensionId: extensionId, key: key, value: value)
    }

    func clearAllCaches() {
        runtime.invalidateAll()
        metadataCache.removeAll()
        filtersCache.removeAll()
        warmAllMetadata()
        objectWillChange.send()
    }

    // MARK: - Mapping helpers

    private func requireEnabledExtension(_ id: String) throws -> InstalledExtension {
        let candidates = installed + ((try? database.fetchExtensions()) ?? []).filter { dbExt in
            !installed.contains(where: { $0.id == dbExt.id })
        }
        guard let ext = candidates.first(where: { $0.id == id }) else {
            throw ExtensionError.notFound(id)
        }
        guard ext.enabled else {
            throw ExtensionError.disabled(ext.name)
        }
        return ext
    }

    private func animeArgument(_ anime: Anime) -> JSONValue {
        var object: [String: JSONValue] = [
            "url": .string(anime.url),
            "title": .string(anime.title),
            "genres": .array(anime.genres.map { .string($0) }),
            "status": .string(anime.status.rawValue),
            "alternativeTitles": .array(anime.alternativeTitles.map { .string($0) })
        ]
        if let value = anime.thumbnail, !value.isEmpty { object["thumbnail"] = .string(value) }
        if let value = anime.banner, !value.isEmpty { object["banner"] = .string(value) }
        if let value = anime.description, !value.isEmpty { object["description"] = .string(value) }
        if let value = anime.studio, !value.isEmpty { object["studio"] = .string(value) }
        if let value = anime.year { object["year"] = .int(value) }
        if let value = anime.malId { object["malId"] = .int(value) }
        if let value = anime.anilistId { object["anilistId"] = .int(value) }
        return .object(object)
    }

    private func parseAnimePage(_ value: JSONValue, sourceId: String) -> AnimePage {
        if let array = value.arrayValue {
            return AnimePage(anime: mapAnimeList(array, sourceId: sourceId), hasNextPage: false)
        }
        guard let object = value.objectValue else {
            return AnimePage()
        }
        var animeArray: [JSONValue] = []
        var hasNext = object["hasNextPage"]?.boolValue ?? object["hasNext"]?.boolValue ?? false
        if let list = object["anime"]?.arrayValue {
            animeArray = list
        } else if let list = object["data"]?.arrayValue {
            animeArray = list
        } else if let list = object["results"]?.arrayValue {
            animeArray = list
        } else if let list = object["items"]?.arrayValue {
            animeArray = list
        } else if let nested = object["data"]?.objectValue, let list = nested["anime"]?.arrayValue {
            animeArray = list
            hasNext = hasNext || (nested["hasNextPage"]?.boolValue ?? false)
        }
        return AnimePage(anime: mapAnimeList(animeArray, sourceId: sourceId), hasNextPage: hasNext)
    }

    private func parseAnimeList(_ value: JSONValue, sourceId: String) -> [Anime] {
        var listValue = value
        if let object = value.objectValue, let nested = object["anime"] ?? object["data"] ?? object["results"] {
            listValue = nested
        }
        guard let array = listValue.arrayValue else { return [] }
        return mapAnimeList(array, sourceId: sourceId)
    }

    private func mapAnimeList(_ array: [JSONValue], sourceId: String) -> [Anime] {
        var seen = Set<String>()
        var result: [Anime] = []
        for item in array {
            guard let dto = decodeJSON(AnimeDTO.self, from: item) else { continue }
            let url = dto.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, !seen.contains(url) else { continue }
            seen.insert(url)
            let title = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let thumbnail = normalizedURLString(dto.thumbnail)
            let description = dto.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(Anime(
                sourceId: sourceId,
                url: url,
                title: title.isEmpty ? "Sans titre" : title,
                thumbnail: thumbnail,
                banner: normalizedURLString(dto.banner) ?? thumbnail,
                description: (description?.isEmpty == false) ? description : nil,
                genres: dto.genres.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
                status: dto.status,
                studio: dto.studio,
                year: dto.year,
                alternativeTitles: dto.alternativeTitles,
                malId: dto.malId,
                anilistId: dto.anilistId
            ))
        }
        return result
    }

    private func normalizedURLString(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("//") {
            value = "https:" + value
        }
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url.absoluteString
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from value: JSONValue) -> T? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
