import Foundation

/// Notes envelope embedded in the reference `BackupManga.notes` string to preserve Tachianime
/// metadata that has no direct equivalent in the reference schema (banner, pinned state, merge link,
/// year, studio, alternative titles, tracker identifiers). Other apps simply read it as a note.
struct BackupAnimeExtras: Codable, Hashable, Sendable {
    var banner: String?
    var mergedInto: String?
    var pinned: Bool?
    var year: Int?
    var studio: String?
    var alternativeTitles: [String]?
    var malId: Int?
    var anilistId: Int?
}

struct BackupNotesEnvelope: Codable, Hashable, Sendable {
    var tachianime: BackupAnimeExtras
}

/// Builds `.tachibk` (Protobuf) and `.json` backup payloads from the local stores.
enum BackupCreator {
    // MARK: - Stable source identifiers

    /// Deterministic 63-bit FNV-1a hash used for the reference `BackupManga.source: int64` field.
    static func sourceNumber(_ sourceId: String) -> Int64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in sourceId.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        let masked = hash & 0x7FFF_FFFF_FFFF_FFFF
        return Int64(masked == 0 ? 1 : masked)
    }

    // MARK: - Tracker and status mappings

    /// Reference tracker identifiers (TrackerManager constants): MAL 1, AniList 2, Kitsu 3, Shikimori 4, Simkl 101.
    static func trackerNumber(_ service: TrackerService) -> Int32 {
        switch service {
        case .myanimelist: return 1
        case .anilist: return 2
        case .kitsu: return 3
        case .shikimori: return 4
        case .simkl: return 101
        }
    }

    /// Reference `TrackStatus` integer values stored in backups.
    static func trackerStatusNumber(_ status: TrackerStatus) -> Int32 {
        switch status {
        case .current: return 11
        case .repeating: return 17
        case .planning: return 16
        case .paused: return 4
        case .completed: return 5
        case .dropped: return 6
        }
    }

    /// Reference `SAnime` status constants: UNKNOWN 0, ONGOING 1, COMPLETED 2, PUBLISHING_FINISHED 4, CANCELLED 5, ON_HIATUS 6.
    static func animeStatusNumber(_ status: AnimeStatus) -> Int32 {
        switch status {
        case .unknown: return 0
        case .ongoing: return 1
        case .completed: return 2
        case .hiatus: return 6
        case .cancelled: return 5
        }
    }

    // MARK: - Payload (JSON and intermediate)

    /// Filters the database snapshot according to the selected backup sections.
    static func buildPayload(
        database: AppDatabase,
        settings: AppSettings,
        extensions: ExtensionManager,
        downloads: DownloadManager,
        sections: BackupSections
    ) throws -> BackupPayload {
        var payload = try database.snapshotForBackup()
        payload.formatVersion = BackupPayload.currentFormatVersion
        payload.createdAt = Date()
        payload.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? BackupPayload.appVersion

        if sections.contains(.settings) {
            payload.settings = settings.allValues()
        } else {
            payload.settings = [:]
        }

        if sections.contains(.libraryEntries) {
            let libraryIds = Set(payload.anime.filter(\.inLibrary).map(\.id))
            payload.anime = payload.anime.filter { libraryIds.contains($0.id) }
            payload.savedSearches = payload.savedSearches
            payload.downloads = payload.downloads.filter { libraryIds.contains($0.animeId) }
            if sections.contains(.history) {
                payload.history = payload.history.filter { libraryIds.contains($0.animeId) }
            } else {
                payload.history = []
            }
            if sections.contains(.trackers) {
                payload.trackerLinks = payload.trackerLinks.filter { libraryIds.contains($0.animeId) }
            } else {
                payload.trackerLinks = []
            }
            if sections.contains(.episodesProgress) {
                payload.episodes = payload.episodes.filter { libraryIds.contains($0.animeId) }
            } else {
                payload.episodes = []
            }
        } else {
            payload.anime = []
            payload.episodes = []
            payload.history = []
            payload.trackerLinks = []
            payload.savedSearches = []
            payload.downloads = []
        }

        if !sections.contains(.categories) {
            payload.categories = []
            for index in payload.anime.indices {
                payload.anime[index].categoryId = nil
            }
        }

        if !sections.contains(.history) { payload.history = [] }
        if !sections.contains(.episodesProgress) { payload.episodes = [] }
        if !sections.contains(.trackers) { payload.trackerLinks = [] }

        if !sections.contains(.extensionRepositories) {
            payload.extensions = []
            payload.repositories = []
        }

        if sections.contains(.extensionPreferences) {
            var prefs: [String: [String: JSONValue]] = [:]
            let knownIds = Set(extensions.installed.map(\.id)).union(payload.extensions.map(\.id))
            for id in knownIds {
                let values = (try? database.extensionPreferences(extensionId: id)) ?? [:]
                if !values.isEmpty { prefs[id] = values }
            }
            payload.extensionPreferences = prefs
        } else {
            payload.extensionPreferences = [:]
        }

        return payload
    }

    // MARK: - Protobuf conversion

    /// Converts a payload into the reference-compatible Protobuf root message.
    static func makeProto(from payload: BackupPayload, sections: BackupSections, apkProvider: (InstalledExtension) -> Data? = BackupCreator.defaultAPKData) -> TachibkBackup {
        // Category order lookup.
        var categoryOrderByID: [Int64: Int64] = [:]
        for category in payload.categories {
            if let id = category.id {
                categoryOrderByID[id] = Int64(category.sortOrder)
            }
        }

        var sourceIds = Set<String>()
        for anime in payload.anime { sourceIds.insert(anime.sourceId) }
        for episode in payload.episodes { sourceIds.insert(episode.sourceId) }
        if sections.contains(.libraryEntries) {
            for search in payload.savedSearches { sourceIds.insert(search.extensionId) }
        }
        let sortedSourceIds = sourceIds.sorted()
        let sourceMap = Dictionary(uniqueKeysWithValues: sortedSourceIds.map { ($0, sourceNumber($0)) })

        let episodesByAnime = Dictionary(grouping: payload.episodes, by: \.animeId)
        let episodeById = Dictionary(uniqueKeysWithValues: payload.episodes.map { ($0.id, $0) })
        let historyByAnime = Dictionary(grouping: payload.history, by: \.animeId)
        let linksByAnime = Dictionary(grouping: payload.trackerLinks, by: \.animeId)

        var mangas: [TachibkManga] = []
        for anime in payload.anime where anime.inLibrary {
            let source = sourceMap[anime.sourceId] ?? sourceNumber(anime.sourceId)
            var categories: [Int64] = []
            if sections.contains(.categories), let categoryId = anime.categoryId, let order = categoryOrderByID[categoryId] {
                categories = [order]
            }

            var chapters: [TachibkChapter] = []
            if sections.contains(.episodesProgress) {
                chapters = (episodesByAnime[anime.id] ?? []).map { episode in
                    TachibkChapter(
                        url: episode.url,
                        name: episode.title?.isEmpty == false ? episode.title! : "Épisode \(episode.displayNumber)",
                        scanlator: episode.scanlator ?? "",
                        seen: episode.seen,
                        bookmark: episode.bookmark,
                        fillermark: episode.filler,
                        lastSecondSeen: Int64(max(0, episode.lastPosition).rounded()),
                        totalSeconds: Int64(max(0, episode.duration).rounded()),
                        dateUpload: milliseconds(episode.dateUpload),
                        episodeNumber: Float(episode.number),
                        sourceOrder: Int64(episode.sortOrder),
                        lastModifiedAt: milliseconds(episode.lastSeenAt),
                        previewURL: episode.thumbnail ?? ""
                    )
                }
            }

            var tracks: [TachibkTracking] = []
            if sections.contains(.trackers) {
                tracks = (linksByAnime[anime.id] ?? []).map { link in
                    let numericRemote = Int64(link.remoteId) ?? 0
                    let intRemote = Int32(link.remoteId) ?? 0
                    return TachibkTracking(
                        syncID: trackerNumber(link.tracker),
                        mediaID: numericRemote,
                        mediaIDInt: intRemote,
                        trackingURL: "",
                        title: link.remoteTitle ?? "",
                        lastEpisodeSeen: Float(link.progress),
                        totalEpisodes: Int32(link.totalEpisodes ?? 0),
                        score: Float(link.score),
                        status: trackerStatusNumber(link.status),
                        startedWatchingDate: milliseconds(link.startDate),
                        finishedWatchingDate: milliseconds(link.finishDate)
                    )
                }
            }

            var historyItems: [TachibkHistory] = []
            if sections.contains(.history) {
                historyItems = (historyByAnime[anime.id] ?? []).map { entry in
                    let url = episodeById[entry.episodeId]?.url ?? episodeURL(fromEpisodeID: entry.episodeId)
                    let watchedSeconds = entry.duration > 0 ? min(entry.position, entry.duration) : entry.position
                    return TachibkHistory(
                        url: url,
                        lastRead: milliseconds(entry.watchedAt),
                        readDuration: Int64(max(0, watchedSeconds).rounded())
                    )
                }
            }

            let notes = encodeNotes(for: anime)
            mangas.append(
                TachibkManga(
                    source: source,
                    url: anime.url,
                    title: anime.title,
                    descriptionText: anime.description ?? "",
                    genre: anime.genres,
                    status: animeStatusNumber(anime.status),
                    thumbnailURL: anime.thumbnail ?? "",
                    backgroundURL: anime.banner ?? "",
                    dateAdded: milliseconds(anime.dateAdded),
                    episodes: chapters,
                    categories: categories,
                    tracking: tracks,
                    favorite: anime.favorite,
                    lastModifiedAt: milliseconds(anime.lastUpdated ?? anime.dateAdded),
                    notes: notes,
                    initialized: true,
                    customThumbnailURL: anime.customCoverURL ?? "",
                    customTitle: "",
                    customGenre: []
                )
            )
            // History is nested per manga in the reference schema.
            if !historyItems.isEmpty, let index = mangas.indices.last {
                mangas[index].history = historyItems
            }
        }

        var protoCategories: [TachibkCategory] = []
        if sections.contains(.categories) {
            protoCategories = payload.categories.map { category in
                TachibkCategory(
                    name: category.name,
                    order: Int64(category.sortOrder),
                    id: category.id ?? 0,
                    flags: category.isDefault ? 1 : 0,
                    hidden: false
                )
            }
        }

        let protoSources: [TachibkSource] = sortedSourceIds.map { sourceId in
            TachibkSource(name: sourceId, sourceID: sourceMap[sourceId] ?? sourceNumber(sourceId))
        }

        var protoPreferences: [TachibkPreference] = []
        var sourcePreferences: [TachibkSourcePreferences] = []
        if sections.contains(.settings) {
            protoPreferences = preferenceMessages(from: payload.settings)
        }
        if sections.contains(.extensionPreferences) {
            for key in payload.extensionPreferences.keys.sorted() {
                guard let values = payload.extensionPreferences[key] else { continue }
                let prefs = preferenceMessages(from: values)
                if !prefs.isEmpty {
                    sourcePreferences.append(TachibkSourcePreferences(sourceKey: "extension.\(key)", prefs: prefs))
                }
            }
        }

        var protoExtensions: [TachibkExtension] = []
        if sections.contains(.extensionRepositories) {
            for ext in payload.extensions where ext.kind == .dalvikAPK {
                guard let data = apkProvider(ext), !data.isEmpty else { continue }
                protoExtensions.append(TachibkExtension(pkgName: ext.id, apk: data))
            }
        }

        var protoRepos: [TachibkExtensionRepo] = []
        if sections.contains(.extensionRepositories) {
            protoRepos = payload.repositories.map { repo in
                TachibkExtensionRepo(
                    baseURL: repo.url,
                    name: repo.name,
                    shortName: "",
                    website: repo.url,
                    signingKeyFingerprint: ""
                )
            }
        }

        var protoSavedSearches: [TachibkSavedSearch] = []
        if sections.contains(.libraryEntries) {
            protoSavedSearches = payload.savedSearches.map { search in
                let filtersJSON: String
                if let data = try? JSONEncoder().encode(search.filters), let text = String(data: data, encoding: .utf8) {
                    filtersJSON = text
                } else {
                    filtersJSON = "{}"
                }
                return TachibkSavedSearch(
                    name: search.name,
                    query: search.query,
                    filterList: filtersJSON,
                    source: sourceMap[search.extensionId] ?? sourceNumber(search.extensionId)
                )
            }
        }

        return TachibkBackup(
            backupPreferences: protoPreferences,
            backupSourcePreferences: sourcePreferences,
            isLegacy: false,
            backupManga: mangas,
            backupCategories: protoCategories,
            backupSources: protoSources,
            backupExtensions: protoExtensions,
            backupExtensionRepo: protoRepos,
            backupCustomButton: [],
            backupSavedSearches: protoSavedSearches,
            backupFeeds: []
        )
    }

    /// Reads the APK bytes of an installed extension from the on-device extension storage.
    static func defaultAPKData(for ext: InstalledExtension) -> Data? {
        guard let relative = ext.apkPath, let url = DalvikExtensionStorage.apkURL(relativePath: relative) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    // MARK: - Helpers

    static func preferenceMessages(from values: [String: JSONValue]) -> [TachibkPreference] {
        var result: [TachibkPreference] = []
        for key in values.keys.sorted() {
            guard let value = values[key], let message = preferenceValue(from: value) else { continue }
            result.append(TachibkPreference(key: key, value: message))
        }
        return result
    }

    static func preferenceValue(from value: JSONValue) -> TachibkPreferenceValue? {
        switch value {
        case let .string(text):
            return TachibkPreferenceValue(stringValue: text)
        case let .bool(flag):
            return TachibkPreferenceValue(boolValue: flag)
        case let .int(number):
            return TachibkPreferenceValue(longValue: Int64(number))
        case let .double(number):
            return TachibkPreferenceValue(floatValue: Float(number))
        case let .array(items):
            if items.allSatisfy({ if case .string = $0 { return true } else { return false } }) {
                let strings = items.compactMap(\.stringValue)
                return TachibkPreferenceValue(stringSetValue: strings)
            }
            if let text = JSONValue.encodeToString(value) {
                return TachibkPreferenceValue(stringValue: text)
            }
            return nil
        case .object:
            if let text = JSONValue.encodeToString(value) {
                return TachibkPreferenceValue(stringValue: text)
            }
            return nil
        case .null:
            return nil
        }
    }

    static func encodeNotes(for anime: Anime) -> String {
        let extras = BackupAnimeExtras(
            banner: anime.banner,
            mergedInto: anime.mergedInto,
            pinned: anime.pinned ? true : nil,
            year: anime.year,
            studio: anime.studio,
            alternativeTitles: anime.alternativeTitles.isEmpty ? nil : anime.alternativeTitles,
            malId: anime.malId,
            anilistId: anime.anilistId
        )
        let hasValue = extras.banner != nil || extras.mergedInto != nil || extras.pinned != nil
            || extras.year != nil || extras.studio != nil || extras.alternativeTitles != nil
            || extras.malId != nil || extras.anilistId != nil
        guard hasValue, let data = try? JSONEncoder().encode(BackupNotesEnvelope(tachianime: extras)),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    static func milliseconds(_ date: Date?) -> Int64 {
        guard let date else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// Extracts the episode URL from a Tachianime episode identifier (`sourceId|animeUrl|episodeUrl`).
    static func episodeURL(fromEpisodeID episodeId: String) -> String {
        if let range = episodeId.range(of: "|", options: .backwards) {
            return String(episodeId[range.upperBound...])
        }
        return episodeId
    }
}
