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

/// Owns installed extensions, user-added repositories, the Dalvik runtime and every browse operation.
@MainActor
final class ExtensionManager: ObservableObject {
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

    /// Loads persisted extensions and repositories, warms metadata caches and refreshes
    /// user-added repositories in the background. No repository is registered by default.
    func bootstrap() async {
        guard !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }
        purgeLegacyContent()
        reload()
        warmAllMetadata()
        if !repositories.isEmpty {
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
            lhs.addedAt < rhs.addedAt
        }
        let validURLs = Set(repositories.map(\.url))
        repositoryIndexes = repositoryIndexes.filter { key, _ in
            validURLs.contains(key)
        }
        hydrateRepositoryIndexesFromCache()
        NotificationCenter.default.post(name: .tachianimeExtensionsDidChange, object: nil)
    }

    /// Removes content created by earlier formats: the pre-registered demo repository,
    /// its installed demo extensions and any non-APK extension record.
    private func purgeLegacyContent() {
        let storedRepositories = (try? database.fetchRepositories()) ?? []
        for repo in storedRepositories where repo.isBundled || repo.url.hasPrefix("bundled://") {
            try? database.deleteRepository(url: repo.url)
            try? database.deleteRepositoryIndex(url: repo.url)
        }
        let storedExtensions = (try? database.fetchExtensions()) ?? []
        for ext in storedExtensions where ext.kind != .dalvikAPK {
            try? database.deleteExtension(id: ext.id)
            DalvikPreferenceStore(database: database, extensionId: ext.id).clear()
            try? database.deleteExtensionPreferences(extensionId: ext.id)
            DalvikExtensionStorage.deleteDirectory(extensionId: ext.id)
        }
    }

    var enabledExtensions: [InstalledExtension] {
        installed.filter { $0.enabled }
    }

    func extensionRecord(id: String) -> InstalledExtension? {
        installed.first { $0.id == id }
    }

    /// Installed extensions for which a repository lists a newer build.
    var availableUpdates: [ExtensionUpdate] {
        var updates: [ExtensionUpdate] = []
        for ext in installed {
            guard let repositoryURL = ext.repositoryURL, !repositoryURL.isEmpty,
                  let index = repositoryIndexes[repositoryURL],
                  let candidate = index.extensions.first(where: { $0.id == ext.id }) else {
                continue
            }
            let newerVersion = candidate.version != ext.version
            let newerCode = (candidate.versionCode ?? 0) > (ext.versionCode ?? 0)
            if newerVersion || newerCode {
                updates.append(ExtensionUpdate(installed: ext, candidate: candidate, repositoryURL: repositoryURL))
            }
        }
        return updates.sorted { $0.installed.name.localizedCaseInsensitiveCompare($1.installed.name) == .orderedAscending }
    }

    /// Installs every available update. Returns the number of updated extensions.
    @discardableResult
    func updateAllExtensions() async -> Int {
        let pending = availableUpdates
        guard !pending.isEmpty else { return 0 }
        var updated = 0
        var failures: [String] = []
        for item in pending {
            do {
                _ = try await updateExtension(id: item.installed.id)
                updated += 1
            } catch {
                failures.append("\(item.installed.name) : \(error.localizedDescription)")
            }
        }
        lastError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        return updated
    }

    /// Restores cached `index.min.json` payloads from SQLite so repositories stay browsable offline.
    private func hydrateRepositoryIndexesFromCache() {
        for repo in repositories {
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
        try database.deleteRepository(url: url)
        try? database.deleteRepositoryIndex(url: url)
        repositoryIndexes.removeValue(forKey: url)
        reload()
    }

    func extensionsAvailable(in repositoryURL: String) -> [RepositoryExtension] {
        repositoryIndexes[repositoryURL]?.extensions ?? []
    }

    /// Every extension listed by the user's repositories, in repository order.
    func availableExtensions() -> [(repositoryURL: String, extension: RepositoryExtension)] {
        var result: [(repositoryURL: String, extension: RepositoryExtension)] = []
        for repo in repositories {
            for ext in extensionsAvailable(in: repo.url) {
                result.append((repo.url, ext))
            }
        }
        return result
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
        guard ext.isDalvik else {
            throw ExtensionError.invalidScript("Seules les extensions au format APK sont prises en charge.")
        }
        busyExtensionIds.insert(id)
        defer { busyExtensionIds.remove(id) }
        return try await installAPK(extension: ext, repositoryURL: repositoryURL)
    }

    /// Downloads, validates and installs a Dalvik APK extension. The archive is stored on disk
    /// and its identifier, package name, version, sources and relative APK path are saved in SQLite.
    private func installAPK(extension ext: RepositoryExtension, repositoryURL: String) async throws -> InstalledExtension {
        let id = ext.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let apkReference = (ext.apk ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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

        let validation = try await runtime.validate(apkData: data, expectedId: id)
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
        if !validation.packageName.isEmpty {
            packageName = validation.packageName
        } else if let pkg = ext.packageName, !pkg.isEmpty {
            packageName = pkg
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
    func updateExtension(id: String) async throws -> InstalledExtension? {
        guard let record = extensionRecord(id: id) ?? ((try? database.fetchExtensions()) ?? []).first(where: { $0.id == id }) else {
            throw ExtensionError.notFound(id)
        }
        guard let repositoryURL = record.repositoryURL, !repositoryURL.isEmpty else {
            throw ExtensionError.runtime("Cette extension n'a pas de dépôt de mise à jour.")
        }
        if repositoryIndexes[repositoryURL] == nil {
            _ = try? await refreshRepository(url: repositoryURL)
        }
        guard let index = repositoryIndexes[repositoryURL], let ext = index.extensions.first(where: { $0.id == id }) else {
            throw ExtensionError.notFound("\(id) dans le dépôt \(repositoryURL)")
        }
        return try await install(extension: ext, repositoryURL: repositoryURL)
    }

    func uninstall(id: String) throws {
        guard installed.contains(where: { $0.id == id }) || ((try? database.fetchExtensions()) ?? []).contains(where: { $0.id == id }) else {
            throw ExtensionError.notFound(id)
        }
        try database.deleteExtension(id: id)
        DalvikPreferenceStore(database: database, extensionId: id).clear()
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

    // MARK: - Metadata and filters

    func metadata(for extensionId: String) async -> ExtensionMetadata? {
        guard let ext = extensionRecord(id: extensionId) ?? ((try? database.fetchExtensions()) ?? []).first(where: { $0.id == extensionId }) else {
            return nil
        }
        return await metadataFor(ext)
    }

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

    func globalSearch(
        query: String,
        filtersByExtension: [String: [String: String]] = [:],
        extensionIds: Set<String>? = nil
    ) async -> [GlobalSearchGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var targets = installed.filter { $0.enabled && !(settings.nsfwHidden && $0.nsfw) }
        if let extensionIds {
            targets = targets.filter { extensionIds.contains($0.id) }
        }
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

    // MARK: - Cache control and cookies

    func invalidateRuntime(for extensionId: String) {
        runtime.invalidate(extensionId: extensionId)
        metadataCache.removeValue(forKey: extensionId)
        filtersCache.removeValue(forKey: extensionId)
    }

    /// Clears the cookies shared between WebView sessions and network requests for every source.
    func clearCookies() {
        PlatformCookieStore.shared.clear()
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        URLCache.shared.removeAllCachedResponses()
    }

    // MARK: - Dynamic preferences

    /// Returns the preference form declared by an extension (`setupPreferenceScreen`).
    func preferenceFields(for extensionId: String) async throws -> [ExtensionPreferenceField] {
        let record = installed.first(where: { $0.id == extensionId })
            ?? ((try? database.fetchExtensions()) ?? []).first(where: { $0.id == extensionId })
        guard let record else {
            throw ExtensionError.notFound(extensionId)
        }
        return try await runtime.preferenceFields(extensionId: extensionId)
    }

    /// Current stored preference values of an extension (isolated per extension identifier).
    func storedPreferences(for extensionId: String) -> [String: JSONValue] {
        DalvikPreferenceStore(database: database, extensionId: extensionId).all()
    }

    /// Persists one preference value for an extension. A `nil` value removes the key.
    func setPreference(extensionId: String, key: String, value: JSONValue?) throws {
        let exists = installed.contains(where: { $0.id == extensionId })
            || ((try? database.fetchExtensions()) ?? []).contains(where: { $0.id == extensionId })
        guard exists else {
            throw ExtensionError.notFound(extensionId)
        }
        guard !key.isEmpty else { return }
        DalvikPreferenceStore(database: database, extensionId: extensionId).setValue(value, forKey: key)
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
