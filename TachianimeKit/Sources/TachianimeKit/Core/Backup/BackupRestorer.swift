import Foundation
import ZIPFoundation

enum BackupFileFormat: String, Sendable {
    case tachibk
    case json
    case legacyZip

    var title: String {
        switch self {
        case .tachibk: return "Protobuf compressé (.tachibk)"
        case .json: return "JSON lisible"
        case .legacyZip: return "Archive ZIP héritée"
        }
    }
}

/// Result of decoding a backup file before it is applied to the database.
struct BackupDecodedArchive: Sendable {
    var payload: BackupPayload
    var format: BackupFileFormat
    /// APK bytes extracted from a `.tachibk` backup, keyed by extension identifier.
    var extensionAPKs: [String: Data] = [:]
    var errors: [String] = []
    var skippedExtensions: Int = 0
}

/// Decodes `.tachibk` (gzip Protobuf), `.proto.gz`, raw Protobuf, `.json` and legacy `.zip` backups
/// into the local `BackupPayload` model.
enum BackupRestorer {
    private static let maxBackupBytes = 100 * 1024 * 1024

    // MARK: - Entry point

    static func decode(data: Data, url: URL? = nil, sections: BackupSections = .all) throws -> BackupDecodedArchive {
        guard !data.isEmpty, data.count <= maxBackupBytes else {
            throw BackupError.unreadableFile
        }

        // Legacy ZIP archive containing backup.json.
        if data.count >= 4, data[data.startIndex] == 0x50, data[data.startIndex + 1] == 0x4B {
            guard let url else { throw BackupError.invalidArchive }
            return try decodeLegacyZip(url: url, sections: sections)
        }

        var body = data
        if BackupCodec.isGzipped(body) {
            body = try BackupCodec.gunzip(body)
        }

        if BackupCodec.isJSON(body) {
            var payload = try decodeJSON(body)
            payload.formatVersion = min(payload.formatVersion, BackupPayload.currentFormatVersion)
            filterSections(&payload, sections: sections)
            return BackupDecodedArchive(payload: payload, format: .json)
        }

        let proto = try BackupCodec.decode(body)
        return payload(from: proto, sections: sections)
    }

    // MARK: - JSON

    static func decodeJSON(_ data: Data) throws -> BackupPayload {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let payload = try? isoDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        let plainDecoder = JSONDecoder()
        if let payload = try? plainDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        let epochDecoder = JSONDecoder()
        epochDecoder.dateDecodingStrategy = .secondsSince1970
        if let payload = try? epochDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        // Tolerant decoder: mixed ISO-8601, fractional seconds and numeric timestamps.
        let tolerantDecoder = JSONDecoder()
        tolerantDecoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self), let date = DateParser.parse(string) {
                return date
            }
            if let value = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Date de sauvegarde illisible.")
        }
        if let payload = try? tolerantDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        throw BackupError.unreadableFile
    }

    static func filterSections(_ payload: inout BackupPayload, sections: BackupSections) {
        if !sections.contains(.libraryEntries) {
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
        if !sections.contains(.episodesProgress) { payload.episodes = [] }
        if !sections.contains(.history) { payload.history = [] }
        if !sections.contains(.trackers) { payload.trackerLinks = [] }
        if !sections.contains(.settings) { payload.settings = [:] }
        if !sections.contains(.extensionRepositories) {
            payload.extensions = []
            payload.repositories = []
        }
        if !sections.contains(.extensionPreferences) { payload.extensionPreferences = [:] }
    }

    // MARK: - Legacy ZIP

    private static func decodeLegacyZip(url: URL, sections: BackupSections) throws -> BackupDecodedArchive {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw BackupError.invalidArchive
        }
        var payloadEntry: Entry?
        for entry in archive {
            if entry.type == .file, entry.path == "backup.json" || entry.path.hasSuffix("/backup.json") {
                payloadEntry = entry
                break
            }
        }
        guard let entry = payloadEntry, entry.uncompressedSize <= UInt64(maxBackupBytes) else {
            throw BackupError.invalidArchive
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("tachianime-legacy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            _ = try archive.extract(entry, to: temporary)
        } catch {
            throw BackupError.invalidArchive
        }
        guard let data = try? Data(contentsOf: temporary) else {
            throw BackupError.unreadableFile
        }
        var payload = try decodeJSON(data)
        filterSections(&payload, sections: sections)
        return BackupDecodedArchive(payload: payload, format: .legacyZip)
    }

    // MARK: - Protobuf to payload

    static func payload(from backup: TachibkBackup, sections: BackupSections) -> BackupDecodedArchive {
        var errors: [String] = []
        var skippedExtensions = 0
        var payload = BackupPayload()
        var extensionAPKs: [String: Data] = [:]

        var sourceMap: [Int64: String] = [:]
        for source in backup.backupSources where !source.name.isEmpty {
            sourceMap[source.sourceID] = source.name
        }

        // Categories.
        var orderToCategoryID: [Int64: Int64] = [:]
        var protoIdToCategoryID: [Int64: Int64] = [:]
        if sections.contains(.categories) {
            var usedIDs = Set<Int64>()
            for (index, category) in backup.backupCategories.enumerated() {
                var categoryID = category.id != 0 ? category.id : Int64(9_000_000 + index)
                if usedIDs.contains(categoryID) {
                    categoryID = Int64(9_000_000 + index)
                }
                usedIDs.insert(categoryID)
                let mapped = Category(
                    id: categoryID,
                    name: category.name,
                    sortOrder: Int(category.order),
                    isDefault: (category.flags & 1) != 0
                )
                payload.categories.append(mapped)
                if orderToCategoryID[category.order] == nil {
                    orderToCategoryID[category.order] = categoryID
                }
                if category.id != 0, protoIdToCategoryID[category.id] == nil {
                    protoIdToCategoryID[category.id] = categoryID
                }
            }
        }

        // Manga entries.
        for manga in backup.backupManga {
            let sourceId = sourceMap[manga.source] ?? "backup-source-\(manga.source)"
            let animeId = Anime.makeID(sourceId: sourceId, url: manga.url)
            let extras = decodeNotes(manga.notes)

            var categoryID: Int64?
            if sections.contains(.categories), let order = manga.categories.first {
                categoryID = orderToCategoryID[order] ?? protoIdToCategoryID[order]
                if categoryID == nil, let first = payload.categories.first {
                    categoryID = first.id
                }
            }

            let title = !manga.customTitle.isEmpty ? manga.customTitle : manga.title
            let genres = !manga.customGenre.isEmpty ? manga.customGenre : manga.genre
            let thumbnail = !manga.customThumbnailURL.isEmpty ? manga.customThumbnailURL : manga.thumbnailURL
            let anime = Anime(
                id: animeId,
                sourceId: sourceId,
                url: manga.url,
                title: title.isEmpty ? "Sans titre" : title,
                thumbnail: thumbnail.isEmpty ? nil : thumbnail,
                banner: extras?.banner ?? (manga.backgroundURL.isEmpty ? nil : manga.backgroundURL),
                description: manga.description_p.isEmpty ? nil : manga.description_p,
                genres: genres,
                status: animeStatus(from: manga.status),
                studio: extras?.studio,
                year: extras?.year,
                alternativeTitles: extras?.alternativeTitles ?? [],
                inLibrary: true,
                favorite: manga.favorite,
                pinned: extras?.pinned ?? false,
                categoryId: categoryID,
                mergedInto: extras?.mergedInto,
                dateAdded: date(fromMilliseconds: manga.dateAdded) ?? Date(),
                lastUpdated: date(fromMilliseconds: manga.lastModifiedAt),
                lastFetched: nil,
                malId: extras?.malId,
                anilistId: extras?.anilistId,
                customCoverURL: manga.customThumbnailURL.isEmpty ? nil : manga.customThumbnailURL
            )
            payload.anime.append(anime)

            // Episodes and progress.
            var mappedEpisodes: [String: Episode] = [:]
            if sections.contains(.episodesProgress) {
                for chapter in manga.episodes {
                    let episodeId = Episode.makeID(animeId: animeId, url: chapter.url)
                    let episode = Episode(
                        id: episodeId,
                        animeId: animeId,
                        sourceId: sourceId,
                        url: chapter.url,
                        number: Double(chapter.episodeNumber),
                        title: chapter.name.isEmpty ? nil : chapter.name,
                        scanlator: chapter.scanlator.isEmpty ? nil : chapter.scanlator,
                        dateUpload: date(fromMilliseconds: chapter.dateUpload),
                        thumbnail: chapter.previewURL.isEmpty ? nil : chapter.previewURL,
                        seen: chapter.seen,
                        lastSeenAt: date(fromMilliseconds: chapter.lastModifiedAt),
                        bookmark: chapter.bookmark,
                        filler: chapter.fillermark || chapter.fillermarkLegacy,
                        downloaded: false,
                        lastPosition: Double(max(0, chapter.lastSecondSeen)),
                        duration: Double(max(0, chapter.totalSeconds)),
                        sortOrder: Int(chapter.sourceOrder)
                    )
                    payload.episodes.append(episode)
                    mappedEpisodes[chapter.url] = episode
                }
            }

            // History.
            if sections.contains(.history) {
                for item in manga.history {
                    let episode = mappedEpisodes[item.url]
                    let fallbackId = Episode.makeID(animeId: animeId, url: item.url)
                    let entry = HistoryEntry(
                        id: nil,
                        animeId: animeId,
                        episodeId: episode?.id ?? fallbackId,
                        animeTitle: title.isEmpty ? "Sans titre" : title,
                        episodeTitle: episode?.title ?? "",
                        episodeNumber: episode?.number ?? 0,
                        sourceId: sourceId,
                        thumbnail: anime.thumbnail,
                        watchedAt: date(fromMilliseconds: item.lastRead) ?? Date(),
                        position: episode?.lastPosition ?? 0,
                        duration: episode?.duration ?? Double(max(0, item.readDuration))
                    )
                    payload.history.append(entry)
                }
            }

            // Tracker links.
            if sections.contains(.trackers) {
                for track in manga.tracking {
                    guard let service = trackerService(from: track.syncID) else {
                        errors.append("Tracker inconnu ignoré (identifiant \(track.syncID)) pour « \(title) ».")
                        continue
                    }
                    let remoteId: String
                    if track.mediaID != 0 {
                        remoteId = String(track.mediaID)
                    } else if track.mediaIDInt != 0 {
                        remoteId = String(track.mediaIDInt)
                    } else {
                        errors.append("Suivi \(service.displayName) sans identifiant distant ignoré pour « \(title) ».")
                        continue
                    }
                    let link = TrackerLink(
                        animeId: animeId,
                        tracker: service,
                        remoteId: remoteId,
                        remoteTitle: track.title.isEmpty ? title : track.title,
                        status: trackerStatus(from: track.status),
                        score: Double(track.score),
                        progress: Int(track.lastEpisodeSeen.rounded()),
                        totalEpisodes: track.totalEpisodes > 0 ? Int(track.totalEpisodes) : nil,
                        startDate: date(fromMilliseconds: track.startedWatchingDate),
                        finishDate: date(fromMilliseconds: track.finishedWatchingDate),
                        lastSyncedAt: nil,
                        enabled: true
                    )
                    payload.trackerLinks.append(link)
                }
            }
        }

        // Extensions (APK bytes are kept aside and installed after validation).
        if sections.contains(.extensionRepositories) {
            for ext in backup.backupExtensions {
                if ext.pkgName.isEmpty || ext.apk.isEmpty {
                    skippedExtensions += 1
                    continue
                }
                extensionAPKs[ext.pkgName] = ext.apk
            }
            for repo in backup.backupExtensionRepo where !repo.baseURL.isEmpty {
                let name = repo.name.isEmpty ? (URL(string: repo.baseURL)?.host ?? repo.baseURL) : repo.name
                payload.repositories.append(
                    RepositoryRecord(url: repo.baseURL, name: name, isBundled: false, addedAt: Date())
                )
            }
        }

        // Saved searches.
        if sections.contains(.libraryEntries) {
            for search in backup.backupSavedSearches {
                let extensionId = sourceMap[search.source] ?? "backup-source-\(search.source)"
                var filters: [String: String] = [:]
                if let data = search.filterList.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                    filters = decoded
                }
                payload.savedSearches.append(
                    SavedSearch(name: search.name, extensionId: extensionId, query: search.query, filters: filters, createdAt: Date())
                )
            }
        }

        // Application settings.
        if sections.contains(.settings) {
            payload.settings = settingsDictionary(from: backup.backupPreferences)
        }

        // Extension preferences.
        if sections.contains(.extensionPreferences) {
            for sourcePrefs in backup.backupSourcePreferences where sourcePrefs.sourceKey.hasPrefix("extension.") {
                let extensionId = String(sourcePrefs.sourceKey.dropFirst("extension.".count))
                guard !extensionId.isEmpty else { continue }
                let values = settingsDictionary(from: sourcePrefs.prefs)
                if !values.isEmpty {
                    payload.extensionPreferences[extensionId] = values
                }
            }
        }

        return BackupDecodedArchive(
            payload: payload,
            format: .tachibk,
            extensionAPKs: extensionAPKs,
            errors: errors,
            skippedExtensions: skippedExtensions
        )
    }

    // MARK: - Mapping helpers

    static func animeStatus(from value: Int32) -> AnimeStatus {
        switch value {
        case 1, 3, 4: return .ongoing
        case 2: return .completed
        case 5: return .cancelled
        case 6: return .hiatus
        default: return .unknown
        }
    }

    static func trackerService(from syncId: Int32) -> TrackerService? {
        switch syncId {
        case 1: return .myanimelist
        case 2: return .anilist
        case 3: return .kitsu
        case 4: return .shikimori
        case 101: return .simkl
        default: return nil
        }
    }

    static func trackerStatus(from value: Int32) -> TrackerStatus {
        switch value {
        case 11: return .current
        case 17: return .repeating
        case 16: return .planning
        case 4: return .paused
        case 5: return .completed
        case 6: return .dropped
        default: return .current
        }
    }

    static func date(fromMilliseconds value: Int64) -> Date? {
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(value) / 1000)
    }

    static func decodeNotes(_ notes: String) -> BackupAnimeExtras? {
        guard notes.hasPrefix("{"), let data = notes.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(BackupNotesEnvelope.self, from: data) else {
            return nil
        }
        return envelope.tachianime
    }

    static func settingsDictionary(from preferences: [TachibkPreference]) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for preference in preferences where !preference.key.isEmpty {
            guard let raw = preference.value, let value = jsonValue(from: raw, key: preference.key) else { continue }
            result[preference.key] = value
        }
        return result
    }

    /// Keys that are stored as booleans in `AppSettings`. Proto3 has no presence for `false`, so a
    /// false boolean comes back as the default value of `TachibkPreferenceValue`; this table restores it.
    private static let booleanSettingKeys: Set<String> = [
        AppSettings.Key.dynamicThemeEnabled, AppSettings.Key.pureBlackOLED, AppSettings.Key.liquidGlassEnabled,
        AppSettings.Key.relativeDateFormat, AppSettings.Key.libraryShowBadges,
        AppSettings.Key.libraryUpdateWifiOnly, AppSettings.Key.libraryUpdateChargingOnly,
        AppSettings.Key.libraryUpdateSkipCompleted, AppSettings.Key.libraryUpdateSkipUnstarted,
        AppSettings.Key.libraryAutoUpdateMetadata, AppSettings.Key.rememberPlaybackPosition,
        AppSettings.Key.aniskipEnabled, AppSettings.Key.autoSkipIntro, AppSettings.Key.autoSkipOutro,
        AppSettings.Key.autoPlayNext, AppSettings.Key.playerGesturesEnabled,
        AppSettings.Key.playerBrightnessGesture, AppSettings.Key.playerVolumeGesture,
        AppSettings.Key.keepScreenOn, AppSettings.Key.hardwareDecode, AppSettings.Key.incognitoMode,
        AppSettings.Key.playerAniskipShowButton, AppSettings.Key.subtitleShadowEnabled,
        AppSettings.Key.autoRemoveDownloadedAfterWatching, AppSettings.Key.downloadsWiFiOnly,
        AppSettings.Key.autoDownloadNewEpisodes, AppSettings.Key.autoSyncTrackers,
        AppSettings.Key.trackerAutoAddToLibrary, AppSettings.Key.trackerUpdateOnMarkSeen,
        AppSettings.Key.nsfwHidden, AppSettings.Key.showNsfwSources, AppSettings.Key.extensionAutoUpdate,
        AppSettings.Key.feedAutoRefresh, AppSettings.Key.biometricLockEnabled,
        AppSettings.Key.hideAppPreview, AppSettings.Key.backupAutoEnabled, AppSettings.Key.backupAutoICloud
    ]

    static func jsonValue(from value: TachibkPreferenceValue, key: String = "") -> JSONValue? {
        if !value.stringSetValue.isEmpty {
            return .array(value.stringSetValue.map { .string($0) })
        }
        if !value.stringValue.isEmpty {
            if let parsed = JSONValue.decodeFromString(value.stringValue) {
                if case .object = parsed { return parsed }
                if case .array = parsed { return parsed }
            }
            return .string(value.stringValue)
        }
        if value.boolValue {
            return .bool(true)
        }
        if value.floatValue != 0 {
            return .double(Double(value.floatValue))
        }
        if value.intValue != 0 {
            return .int(Int(value.intValue))
        }
        if booleanSettingKeys.contains(key) {
            return .bool(false)
        }
        return .int(Int(value.longValue))
    }
}
