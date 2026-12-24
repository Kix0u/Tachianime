import Combine
import Foundation

/// Observable store for the library, categories, episodes, history and statistics.
/// It is the single entry point used by views, the player and the other stores.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var categories: [Category] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var statistics: WatchStatistics = WatchStatistics()

    @Published var selectedCategoryId: Int64? = nil
    @Published var filter: LibraryFilter = .all
    @Published var sort: LibrarySort = .alphabetical

    let database: AppDatabase
    let settings: AppSettings
    let trackers: TrackerManager
    let extensions: ExtensionManager
    private let databaseManager: DatabaseManager?

    // In-memory mirrors rebuilt by reload().
    private var animeCache: [String: Anime] = [:]
    private var mergedCache: [String: [Anime]] = [:]
    private var episodesCache: [String: [Episode]] = [:]
    private var episodeById: [String: Episode] = [:]
    private var linkCache: [String: [TrackerLink]] = [:]

    init(
        database: AppDatabase,
        settings: AppSettings,
        trackers: TrackerManager,
        extensions: ExtensionManager,
        databaseManager: DatabaseManager? = nil
    ) {
        self.database = database
        self.settings = settings
        self.trackers = trackers
        self.extensions = extensions
        self.databaseManager = databaseManager
        reload()
    }

    // MARK: - Read access

    func reload() {
        do {
            let allAnime = try database.fetchAllAnime()
            let allEpisodes = try database.fetchAllEpisodes()
            let allLinks = try database.fetchTrackerLinks()
            let fetchedCategories = try database.fetchCategories()
            let fetchedHistory = try database.fetchHistory(limit: 500)

            var animeMap: [String: Anime] = [:]
            for item in allAnime { animeMap[item.id] = item }

            var groupedEpisodes: [String: [Episode]] = [:]
            var episodeMap: [String: Episode] = [:]
            for episode in allEpisodes {
                groupedEpisodes[episode.animeId, default: []].append(episode)
                episodeMap[episode.id] = episode
            }
            for key in groupedEpisodes.keys {
                groupedEpisodes[key] = (groupedEpisodes[key] ?? []).sorted(by: Self.episodeSort)
            }

            var linksByAnime: [String: [TrackerLink]] = [:]
            for link in allLinks { linksByAnime[link.animeId, default: []].append(link) }

            var merged: [String: [Anime]] = [:]
            for item in allAnime {
                if let primaryId = item.mergedInto, primaryId != item.id {
                    merged[primaryId, default: []].append(item)
                }
            }

            var builtEntries: [LibraryEntry] = []
            for item in allAnime where item.inLibrary && item.mergedInto == nil {
                let secondaries = merged[item.id] ?? []
                var combined: [Episode] = []
                for related in [item] + secondaries {
                    combined.append(contentsOf: groupedEpisodes[related.id] ?? [])
                }
                let relatedIds = [item.id] + secondaries.map { $0.id }
                let links = relatedIds.flatMap { linksByAnime[$0] ?? [] }
                let primaryLink = links.first(where: { $0.enabled }) ?? links.first
                builtEntries.append(
                    LibraryEntry(
                        anime: item,
                        unreadCount: combined.filter { !$0.seen }.count,
                        downloadedCount: combined.filter { $0.downloaded }.count,
                        totalEpisodes: combined.count,
                        latestEpisodeNumber: combined.map { $0.number }.max(),
                        isTracked: !links.isEmpty,
                        trackerProgress: primaryLink?.progress,
                        trackerTotal: primaryLink?.totalEpisodes
                    )
                )
            }

            animeCache = animeMap
            mergedCache = merged
            episodesCache = groupedEpisodes
            episodeById = episodeMap
            linkCache = linksByAnime
            categories = fetchedCategories
            history = fetchedHistory
            entries = builtEntries.sorted(by: Self.defaultEntrySort)
            if let selected = selectedCategoryId, !fetchedCategories.contains(where: { $0.id == selected }) {
                selectedCategoryId = nil
            }
            statistics = computeStatistics()

            // Keep the normalized GRDB tables in sync so the reactive repositories and the
            // Library / Updates screens always observe fresh data.
            if let databaseManager {
                LibraryProjection.sync(
                    databaseManager: databaseManager,
                    database: database,
                    animes: allAnime,
                    episodes: allEpisodes,
                    categories: fetchedCategories,
                    history: fetchedHistory,
                    trackerLinks: allLinks
                )
            }
        } catch {
            print("[Tachianime] Library reload failed: \(error)")
        }
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
    }

    var displayedEntries: [LibraryEntry] {
        var result = entries
        if let categoryId = selectedCategoryId {
            result = result.filter { $0.anime.categoryId == categoryId }
        }
        switch filter {
        case .all:
            break
        case .unread:
            result = result.filter { $0.unreadCount > 0 }
        case .downloaded:
            result = result.filter { $0.downloadedCount > 0 }
        case .reading:
            result = result.filter { entry in
                if hasPartiallyWatchedEpisode(for: entry.anime.id) { return true }
                return entry.anime.status == .ongoing && entry.unreadCount > 0
            }
        case .completed:
            result = result.filter { $0.totalEpisodes > 0 && $0.unreadCount == 0 }
        case .tracked:
            result = result.filter { $0.isTracked || isTracked(animeId: $0.anime.id) }
        case .favorites:
            result = result.filter { $0.anime.favorite }
        case .pinned:
            result = result.filter { $0.anime.pinned }
        }
        return result.sorted(by: entrySort)
    }

    func anime(id: String) -> Anime? {
        if let cached = animeCache[id] { return cached }
        return try? database.fetchAnime(id: id)
    }

    func episodes(for anime: Anime, includeMerged: Bool = true) -> [Episode] {
        var result = episodesCache[anime.id] ?? []
        if includeMerged {
            for secondary in mergedCache[anime.id] ?? [] {
                result.append(contentsOf: episodesCache[secondary.id] ?? [])
            }
        }
        return result.sorted(by: Self.episodeSort)
    }

    func episode(id: String) -> Episode? {
        if let cached = episodeById[id] { return cached }
        return try? database.fetchEpisode(id: id)
    }

    func isInLibrary(_ animeId: String) -> Bool {
        anime(id: animeId)?.inLibrary ?? false
    }

    func mergedAnime(for primaryId: String) -> [Anime] {
        mergedCache[primaryId] ?? []
    }

    func isTracked(animeId: String) -> Bool {
        let ids = [animeId] + (mergedCache[animeId] ?? []).map { $0.id }
        if ids.contains(where: { !(linkCache[$0] ?? []).isEmpty }) { return true }
        return ids.contains(where: { !trackers.links(for: $0).isEmpty })
    }

    // MARK: - Library mutations

    @discardableResult
    func addToLibrary(_ anime: Anime, categoryId: Int64? = nil) throws -> Anime {
        var updated: Anime
        if let existing = try database.fetchAnime(id: anime.id) {
            updated = mergeMetadata(from: anime, into: existing)
            updated.inLibrary = true
            updated.mergedInto = nil
            if updated.dateAdded == nil { updated.dateAdded = Date() }
            if let categoryId {
                updated.categoryId = categoryId
            } else if updated.categoryId == nil {
                updated.categoryId = try database.defaultCategory()?.id
            }
            updated.lastUpdated = Date()
        } else {
            updated = anime
            updated.inLibrary = true
            updated.mergedInto = nil
            let now = Date()
            if updated.dateAdded == nil { updated.dateAdded = now }
            updated.lastUpdated = now
            if let categoryId {
                updated.categoryId = categoryId
            } else if updated.categoryId == nil {
                updated.categoryId = try database.defaultCategory()?.id
            }
        }
        try database.saveAnime(updated)
        reload()
        return updated
    }

    @discardableResult
    func addToLibrary(dto: AnimeDTO, sourceId: String, categoryId: Int64? = nil) throws -> Anime {
        let anime = Self.makeAnime(from: dto, sourceId: sourceId)
        return try addToLibrary(anime, categoryId: categoryId)
    }

    func removeFromLibrary(animeId: String) {
        guard var item = anime(id: animeId) else { return }
        item.inLibrary = false
        var updates: [Anime] = [item]
        // Entries merged into this one become visible again so nothing disappears from the library.
        for var secondary in mergedAnime(for: animeId) {
            secondary.mergedInto = nil
            secondary.inLibrary = true
            if secondary.dateAdded == nil { secondary.dateAdded = Date() }
            updates.append(secondary)
        }
        do {
            try database.saveAnimeBatch(updates)
        } catch {
            print("[Tachianime] Unable to remove anime \(animeId) from library: \(error)")
        }
        reload()
    }

    func updateAnime(_ anime: Anime) {
        var updated = anime
        updated.lastUpdated = Date()
        do {
            try database.saveAnime(updated)
            reload()
        } catch {
            print("[Tachianime] Unable to update anime \(anime.id): \(error)")
        }
    }

    func toggleFavorite(animeId: String) {
        mutateAnime(animeId) { $0.favorite.toggle() }
    }

    func togglePinned(animeId: String) {
        mutateAnime(animeId) { $0.pinned.toggle() }
    }

    func setCategory(animeId: String, categoryId: Int64?) {
        mutateAnime(animeId) { $0.categoryId = categoryId }
    }

    func markAllEpisodesSeen(animeId: String, seen: Bool) {
        guard let target = anime(id: animeId) else { return }
        let root = rootAnime(for: target)
        let affected = episodes(for: root, includeMerged: true)
        guard !affected.isEmpty else { return }
        let now = Date()
        let updated: [Episode] = affected.map { episode in
            var copy = episode
            copy.seen = seen
            if seen {
                copy.lastSeenAt = episode.lastSeenAt ?? now
                copy.lastPosition = max(copy.duration, copy.lastPosition)
            } else {
                copy.lastSeenAt = nil
                copy.lastPosition = 0
            }
            return copy
        }
        do {
            try database.saveEpisodes(updated)
        } catch {
            print("[Tachianime] Unable to update episodes for \(animeId): \(error)")
        }
        reload()
        guard seen, settings.autoSyncTrackers, let highest = updated.map({ $0.number }).max() else { return }
        let animeForSync = root
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.trackers.syncEpisodeSeen(anime: animeForSync, episodeNumber: highest)
        }
    }

    func setEpisodeSeen(episodeId: String, seen: Bool) {
        guard var stored = self.episode(id: episodeId) else { return }
        stored.seen = seen
        if seen {
            stored.lastSeenAt = Date()
            stored.lastPosition = max(stored.duration, stored.lastPosition)
        } else {
            stored.lastSeenAt = nil
            stored.lastPosition = 0
        }
        do {
            try database.saveEpisode(stored)
        } catch {
            print("[Tachianime] Unable to update episode \(episodeId): \(error)")
        }
        reload()
        guard seen, settings.autoSyncTrackers, let owner = anime(id: stored.animeId) else { return }
        let root = rootAnime(for: owner)
        let number = stored.number
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.trackers.syncEpisodeSeen(anime: root, episodeNumber: number)
        }
    }

    /// Marks several episodes as seen or unseen in a single database write and one store reload.
    func setEpisodesSeen(episodeIds: Set<String>, seen: Bool) {
        guard !episodeIds.isEmpty else { return }
        let now = Date()
        var updated: [Episode] = []
        var syncTargets: [(root: Anime, number: Double)] = []
        for id in episodeIds {
            guard var stored = self.episode(id: id), stored.seen != seen else { continue }
            stored.seen = seen
            if seen {
                stored.lastSeenAt = now
                stored.lastPosition = max(stored.duration, stored.lastPosition)
            } else {
                stored.lastSeenAt = nil
                stored.lastPosition = 0
            }
            updated.append(stored)
            if seen, settings.autoSyncTrackers, let owner = anime(id: stored.animeId) {
                syncTargets.append((rootAnime(for: owner), stored.number))
            }
        }
        guard !updated.isEmpty else { return }
        do {
            try database.saveEpisodes(updated)
        } catch {
            print("[Tachianime] Unable to update \(updated.count) episodes: \(error)")
        }
        reload()
        guard !syncTargets.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for target in syncTargets {
                await self.trackers.syncEpisodeSeen(anime: target.root, episodeNumber: target.number)
            }
        }
    }

    func updatePlayback(episodeId: String, position: Double, duration: Double) {
        guard var stored = self.episode(id: episodeId) else { return }
        let clampedDuration = max(0, duration)
        let clampedPosition = clampedDuration > 0 ? min(max(0, position), clampedDuration) : max(0, position)
        if abs(stored.lastPosition - clampedPosition) < 0.2, abs(stored.duration - clampedDuration) < 0.2 {
            return
        }
        stored.lastPosition = clampedPosition
        if clampedDuration > 0 { stored.duration = clampedDuration }
        do {
            try database.saveEpisode(stored)
        } catch {
            print("[Tachianime] Unable to save playback position for \(episodeId): \(error)")
            return
        }
        updateCachedEpisode(stored)
    }

    func recordHistory(anime: Anime, episode: Episode, position: Double, duration: Double) {
        let cleanPosition = max(0, position)
        let cleanDuration = max(0, duration)
        let trimmedTitle = (episode.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? episode.episodeLabel : "\(episode.episodeLabel) · \(trimmedTitle)"
        let entry = HistoryEntry(
            animeId: anime.id,
            episodeId: episode.id,
            animeTitle: anime.title,
            episodeTitle: displayTitle,
            episodeNumber: episode.number,
            sourceId: episode.sourceId,
            thumbnail: anime.thumbnail,
            watchedAt: Date(),
            position: cleanPosition,
            duration: cleanDuration
        )
        do {
            try database.upsertHistory(entry)
            if var stored = self.episode(id: episode.id) {
                stored.lastPosition = cleanPosition
                if cleanDuration > 0 { stored.duration = cleanDuration }
                try database.saveEpisode(stored)
                updateCachedEpisode(stored)
            }
            history = try database.fetchHistory(limit: 500)
        } catch {
            print("[Tachianime] Unable to record history for \(episode.id): \(error)")
        }
        NotificationCenter.default.post(name: .tachianimeHistoryDidChange, object: nil)
    }

    /// Keeps the history row in sync with the player without creating duplicates.
    func updateHistory(episodeId: String, position: Double, duration: Double) {
        let cleanPosition = max(0, position)
        let cleanDuration = max(0, duration)
        do {
            try database.updateHistory(episodeId: episodeId, position: cleanPosition, duration: cleanDuration)
        } catch {
            print("[Tachianime] Unable to update history for \(episodeId): \(error)")
            return
        }
        if let index = history.firstIndex(where: { $0.episodeId == episodeId }) {
            var entry = history.remove(at: index)
            entry.position = cleanPosition
            if cleanDuration > 0 { entry.duration = cleanDuration }
            entry.watchedAt = Date()
            history.insert(entry, at: 0)
        }
        NotificationCenter.default.post(name: .tachianimeHistoryDidChange, object: nil)
    }

    func markEpisodeDownloaded(episodeId: String, downloaded: Bool, localPath: String? = nil) {
        _ = localPath
        guard var stored = self.episode(id: episodeId) else { return }
        guard stored.downloaded != downloaded else { return }
        stored.downloaded = downloaded
        do {
            try database.saveEpisode(stored)
        } catch {
            print("[Tachianime] Unable to update download flag for \(episodeId): \(error)")
        }
        reload()
    }

    // MARK: - Episodes from sources

    @discardableResult
    func saveEpisodes(_ dtos: [EpisodeDTO], for anime: Anime) throws -> [Episode] {
        let existing = try database.fetchEpisodes(animeId: anime.id)
        let result = mappedEpisodes(from: dtos, for: anime, existing: existing)
        guard !result.episodes.isEmpty else {
            reload()
            return episodes(for: anime, includeMerged: false)
        }

        // Episodes can be loaded from a detail sheet before the anime joins the library;
        // persist the parent row so tracker sync and history always resolve it.
        if (try? database.fetchAnime(id: anime.id)) == nil {
            var record = anime
            record.inLibrary = false
            try database.saveAnime(record)
        }

        try database.saveEpisodes(result.episodes)
        if !result.staleIds.isEmpty {
            try database.deleteEpisodes(ids: result.staleIds)
        }
        reload()
        return episodes(for: anime, includeMerged: false)
    }

    // MARK: - Categories

    @discardableResult
    func addCategory(name: String) throws -> Category {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyName }
        let nextOrder = (categories.map { $0.sortOrder }.max() ?? -1) + 1
        let created = Category(name: trimmed, sortOrder: nextOrder, isDefault: categories.isEmpty)
        let saved = try database.saveCategory(created)
        reload()
        return saved
    }

    func renameCategory(id: Int64, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyName }
        guard var category = categories.first(where: { $0.id == id }) else { throw LibraryError.categoryNotFound }
        category.name = trimmed
        _ = try database.saveCategory(category)
        reload()
    }

    func deleteCategory(id: Int64) throws {
        guard categories.contains(where: { $0.id == id }) else { throw LibraryError.categoryNotFound }
        let remaining = categories.filter { $0.id != id }
        let hasDefault = remaining.contains(where: { $0.isDefault })
        let fallback = remaining.first(where: { $0.isDefault }) ?? remaining.first

        try database.deleteCategory(
            id: id,
            reassignTo: fallback?.id,
            markFallbackDefault: fallback != nil && !hasDefault
        )
        reload()
    }

    func setDefaultCategory(id: Int64) throws {
        guard categories.contains(where: { $0.id == id }) else { throw LibraryError.categoryNotFound }
        var updates: [Category] = []
        for var category in categories {
            let shouldBeDefault = category.id == id
            guard category.isDefault != shouldBeDefault else { continue }
            category.isDefault = shouldBeDefault
            updates.append(category)
        }
        try database.saveCategories(updates)
        reload()
    }

    func reorderCategories(_ ordered: [Category]) throws {
        var updates: [Category] = []
        for (index, var category) in ordered.enumerated() where category.id != nil {
            category.sortOrder = index
            updates.append(category)
        }
        try database.saveCategories(updates)
        reload()
    }

    // MARK: - Merge

    func mergeAnime(primaryId: String, secondaryIds: [String]) throws {
        guard let primary = anime(id: primaryId) else { throw LibraryError.notInLibrary }
        guard primary.mergedInto == nil else { throw LibraryError.invalidMerge }
        guard !secondaryIds.isEmpty else { return }

        var pending: [String: Anime] = [:]
        var order: [String] = []
        func stage(_ item: Anime) {
            if pending[item.id] == nil { order.append(item.id) }
            pending[item.id] = item
        }

        var updatedPrimary = primary
        if !updatedPrimary.inLibrary {
            updatedPrimary.inLibrary = true
            if updatedPrimary.dateAdded == nil { updatedPrimary.dateAdded = Date() }
            updatedPrimary.lastUpdated = Date()
            stage(updatedPrimary)
        }

        let allAnime = try database.fetchAllAnime()
        let allById: [String: Anime] = Dictionary(allAnime.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for secondaryId in secondaryIds where secondaryId != primaryId {
            guard let secondary = allById[secondaryId] else { continue }
            if secondary.mergedInto == primaryId { continue }

            // If the secondary currently owns merged entries, attach them to the new primary.
            for child in allAnime where child.mergedInto == secondaryId && child.id != primaryId {
                var updatedChild = child
                updatedChild.mergedInto = primaryId
                stage(updatedChild)
            }

            var updatedSecondary = secondary
            updatedSecondary.mergedInto = primaryId
            updatedSecondary.inLibrary = false
            stage(updatedSecondary)
        }
        let updates = order.compactMap { pending[$0] }
        if !updates.isEmpty {
            try database.saveAnimeBatch(updates)
        }
        reload()
    }

    func unmergeAnime(secondaryId: String) {
        guard var secondary = anime(id: secondaryId), secondary.mergedInto != nil else { return }
        secondary.mergedInto = nil
        secondary.inLibrary = true
        if secondary.categoryId == nil {
            secondary.categoryId = (try? database.defaultCategory())?.id
        }
        if secondary.dateAdded == nil { secondary.dateAdded = Date() }
        secondary.lastUpdated = Date()
        do {
            try database.saveAnime(secondary)
            reload()
        } catch {
            print("[Tachianime] Unable to unmerge \(secondaryId): \(error)")
        }
    }

    // MARK: - Mass migration

    func migrationCandidates(from sourceId: String, to targetSourceId: String) async -> [MigrationCandidate] {
        let sourceAnime = entries.map { $0.anime }.filter { $0.sourceId == sourceId }
        guard !sourceAnime.isEmpty else { return [] }

        var candidates: [MigrationCandidate] = []
        for item in sourceAnime {
            do {
                let page = try await extensions.search(
                    extensionId: targetSourceId,
                    query: item.title,
                    filters: [:],
                    page: 1
                )
                let dtos = page.anime.map { Self.makeDTO(from: $0) }
                if let best = TitleMatcher.bestMatch(for: item.title, in: dtos), best.score >= 0.55 {
                    let percent = Int((best.score * 100).rounded())
                    candidates.append(
                        MigrationCandidate(
                            anime: item,
                            targetSourceId: targetSourceId,
                            target: best.dto,
                            confidence: best.score,
                            note: "Correspondance trouvée (\(percent) %)",
                            selected: true
                        )
                    )
                } else {
                    let score = TitleMatcher.bestMatch(for: item.title, in: dtos)?.score ?? 0
                    candidates.append(
                        MigrationCandidate(
                            anime: item,
                            targetSourceId: targetSourceId,
                            target: nil,
                            confidence: score,
                            note: "Aucune correspondance",
                            selected: false
                        )
                    )
                }
            } catch {
                candidates.append(
                    MigrationCandidate(
                        anime: item,
                        targetSourceId: targetSourceId,
                        target: nil,
                        confidence: 0,
                        note: "Erreur : \(error.localizedDescription)",
                        selected: false
                    )
                )
            }
        }
        return candidates
    }

    @discardableResult
    func migrate(_ candidates: [MigrationCandidate]) async -> MigrationSummary {
        var summary = MigrationSummary()
        for candidate in candidates {
            guard candidate.selected, candidate.targetSourceId != candidate.anime.sourceId else {
                summary.skipped += 1
                continue
            }
            guard let target = candidate.target, !target.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                summary.skipped += 1
                continue
            }
            do {
                try await migrateOne(candidate: candidate, target: target)
                summary.migrated += 1
            } catch {
                print("[Tachianime] Migration failed for \(candidate.anime.title): \(error)")
                summary.failed += 1
            }
        }
        reload()
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
        return summary
    }

    private func migrateOne(candidate: MigrationCandidate, target: AnimeDTO) async throws {
        let old = candidate.anime
        let targetSourceId = candidate.targetSourceId
        let newId = Anime.makeID(sourceId: targetSourceId, url: target.url)
        let existingNew = try database.fetchAnime(id: newId)

        var newAnime = Anime(
            id: newId,
            sourceId: targetSourceId,
            url: target.url,
            title: target.title,
            thumbnail: target.thumbnail ?? old.thumbnail,
            banner: target.banner ?? old.banner,
            description: target.description ?? old.description,
            genres: target.genres.isEmpty ? old.genres : target.genres,
            status: target.status == .unknown ? old.status : target.status,
            studio: target.studio ?? old.studio,
            year: target.year ?? old.year,
            alternativeTitles: target.alternativeTitles.isEmpty ? old.alternativeTitles : target.alternativeTitles,
            inLibrary: true,
            favorite: existingNew?.favorite ?? old.favorite,
            pinned: existingNew?.pinned ?? old.pinned,
            categoryId: existingNew?.categoryId ?? old.categoryId,
            mergedInto: nil,
            dateAdded: existingNew?.dateAdded ?? old.dateAdded ?? Date(),
            lastUpdated: Date(),
            lastFetched: Date(),
            malId: target.malId ?? existingNew?.malId ?? old.malId,
            anilistId: target.anilistId ?? existingNew?.anilistId ?? old.anilistId,
            customCoverURL: existingNew?.customCoverURL ?? old.customCoverURL
        )
        if newAnime.categoryId == nil {
            newAnime.categoryId = try database.defaultCategory()?.id
        }

        // Fetch the target episode list first so a network failure leaves the library untouched.
        let dtos = try await extensions.episodes(for: newAnime)

        // Build every database change in memory, then commit it in a single transaction.
        let existingNewEpisodes = try database.fetchEpisodes(animeId: newId)
        let mapping = mappedEpisodes(from: dtos, for: newAnime, existing: existingNewEpisodes)
        let staleNewEpisodeIds = mapping.episodes.isEmpty ? [] : mapping.staleIds
        var newEpisodes = mapping.episodes.isEmpty ? existingNewEpisodes : mapping.episodes

        // Copy progress from the old primary entry, matching episodes by number.
        // Merged children keep their own progress and follow the migration, so they are excluded here.
        let oldEpisodes = episodes(for: old, includeMerged: false)
        if !oldEpisodes.isEmpty, !newEpisodes.isEmpty {
            var oldByNumber: [Double: Episode] = [:]
            for oldEpisode in oldEpisodes where oldByNumber[oldEpisode.number] == nil {
                oldByNumber[oldEpisode.number] = oldEpisode
            }
            for index in newEpisodes.indices {
                let current = newEpisodes[index]
                guard let oldEpisode = oldByNumber[current.number] else { continue }
                if oldEpisode.bookmark { newEpisodes[index].bookmark = true }
                if oldEpisode.filler { newEpisodes[index].filler = true }
                if oldEpisode.seen {
                    newEpisodes[index].seen = true
                    newEpisodes[index].lastSeenAt = newEpisodes[index].lastSeenAt ?? oldEpisode.lastSeenAt ?? Date()
                    newEpisodes[index].lastPosition = max(newEpisodes[index].duration, newEpisodes[index].lastPosition)
                    newEpisodes[index].lastPosition = max(newEpisodes[index].lastPosition, oldEpisode.lastPosition)
                } else if oldEpisode.lastPosition > 0, newEpisodes[index].lastPosition <= 0 {
                    newEpisodes[index].lastPosition = oldEpisode.lastPosition
                    if oldEpisode.duration > 0, newEpisodes[index].duration <= 0 {
                        newEpisodes[index].duration = oldEpisode.duration
                    }
                }
            }
        }

        // Move tracker links to the migrated entry.
        let oldLinks = try database.fetchTrackerLinks(animeId: old.id)
        var trackerLinkIdsToDelete: [String] = []
        var trackerLinksToSave: [TrackerLink] = []
        if !oldLinks.isEmpty {
            let seenCount = newEpisodes.filter { $0.seen }.count
            let existingNewLinkIds = Set((try database.fetchTrackerLinks(animeId: newId)).map { $0.id })
            for oldLink in oldLinks {
                trackerLinkIdsToDelete.append(oldLink.id)
                let newLinkId = TrackerLink.makeID(animeId: newId, tracker: oldLink.tracker)
                if existingNewLinkIds.contains(newLinkId) || trackerLinksToSave.contains(where: { $0.id == newLinkId }) {
                    continue
                }
                var moved = oldLink
                moved.id = newLinkId
                moved.animeId = newId
                moved.progress = max(oldLink.progress, seenCount)
                if let total = moved.totalEpisodes, total > 0, moved.progress >= total {
                    moved.status = .completed
                    if moved.finishDate == nil { moved.finishDate = Date() }
                }
                trackerLinksToSave.append(moved)
            }
        }

        var animeToSave: [Anime] = [newAnime]

        // Entries merged into the old anime follow the migration.
        let oldChildren = try database.fetchAllAnime().filter { $0.mergedInto == old.id }
        for var child in oldChildren where child.id != newId {
            child.mergedInto = newId
            animeToSave.append(child)
        }

        // Retire the old entry without deleting its episodes (still reachable for history and merged views).
        if var oldRecord = try database.fetchAnime(id: old.id) {
            oldRecord.inLibrary = false
            oldRecord.mergedInto = nil
            animeToSave.append(oldRecord)
        }

        // Watch progress now lives on the migrated entry; keep the old rows only as history anchors.
        let retiredEpisodes = try database.fetchEpisodes(animeId: old.id)
        let clearedRetired = retiredEpisodes.map { episode -> Episode in
            var copy = episode
            copy.seen = false
            copy.lastSeenAt = nil
            copy.lastPosition = 0
            return copy
        }

        var episodesToSave = newEpisodes
        episodesToSave.append(contentsOf: clearedRetired)

        try database.applyMigration(
            AppDatabase.MigrationBatch(
                animeToSave: animeToSave,
                episodesToSave: episodesToSave,
                episodeIdsToDelete: staleNewEpisodeIds,
                trackerLinkIdsToDelete: trackerLinkIdsToDelete,
                trackerLinksToSave: trackerLinksToSave
            )
        )
    }

    // MARK: - History and statistics

    func deleteHistoryEntry(id: Int64) {
        do {
            try database.deleteHistory(id: id)
            history = try database.fetchHistory(limit: 500)
            statistics = computeStatistics()
        } catch {
            print("[Tachianime] Unable to delete history entry \(id): \(error)")
        }
        NotificationCenter.default.post(name: .tachianimeHistoryDidChange, object: nil)
    }

    func clearHistory() {
        do {
            try database.clearHistory()
            history = []
            statistics = computeStatistics()
        } catch {
            print("[Tachianime] Unable to clear history: \(error)")
        }
        NotificationCenter.default.post(name: .tachianimeHistoryDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
    }

    /// Removes every history entry recorded for one anime.
    func deleteHistoryForAnime(animeId: String) {
        do {
            try database.deleteHistory(animeId: animeId)
            history = try database.fetchHistory(limit: 500)
            statistics = computeStatistics()
        } catch {
            print("[Tachianime] Unable to delete history for anime \(animeId): \(error)")
        }
        NotificationCenter.default.post(name: .tachianimeHistoryDidChange, object: nil)
    }

    func recomputeStatistics() {
        statistics = computeStatistics()
    }

    private func computeStatistics() -> WatchStatistics {
        var stats = WatchStatistics()
        guard let allAnime = try? database.fetchAllAnime(),
              let allEpisodes = try? database.fetchAllEpisodes(),
              let allHistory = try? database.fetchHistory(limit: nil),
              let allLinks = try? database.fetchTrackerLinks()
        else {
            return stats
        }

        var mergedByPrimary: [String: [String]] = [:]
        for item in allAnime {
            if let primaryId = item.mergedInto, primaryId != item.id {
                mergedByPrimary[primaryId, default: []].append(item.id)
            }
        }
        var episodesByAnime: [String: [Episode]] = [:]
        for episode in allEpisodes {
            episodesByAnime[episode.animeId, default: []].append(episode)
        }

        let library = allAnime.filter { $0.inLibrary && $0.mergedInto == nil }
        stats.animeInLibrary = library.count

        // Count every stored episode (including detail sheets not added to the library and merged sources).
        // Migrated-out entries no longer hold watch progress, so episodes are never counted twice.
        for episode in allEpisodes {
            if episode.downloaded { stats.downloadedEpisodes += 1 }
            if episode.seen {
                stats.episodesWatched += 1
                let watched = episode.duration > 0 ? episode.duration : episode.lastPosition
                stats.totalWatchTime += max(0, watched)
            } else if episode.lastPosition > 0 {
                let watched = episode.duration > 0 ? min(episode.lastPosition, episode.duration) : episode.lastPosition
                stats.totalWatchTime += max(0, watched)
            }
        }

        for item in library {
            let ids = [item.id] + (mergedByPrimary[item.id] ?? [])
            let related = ids.flatMap { episodesByAnime[$0] ?? [] }
            if !related.isEmpty, related.allSatisfy({ $0.seen }) {
                stats.animeCompleted += 1
            }
        }

        // Watch status breakdown (library entries grouped by viewing state).
        var watchStatusCounts: [String: Int] = [:]
        for item in library {
            let ids = [item.id] + (mergedByPrimary[item.id] ?? [])
            let related = ids.flatMap { episodesByAnime[$0] ?? [] }
            let seen = related.filter(\.seen).count
            let label: String
            if related.isEmpty {
                label = "Aucun épisode"
            } else if seen == 0 {
                label = "Non commencé"
            } else if seen == related.count {
                label = "Terminé"
            } else {
                label = "En cours"
            }
            watchStatusCounts[label, default: 0] += 1
        }
        let watchStatusOrder = ["En cours", "Terminé", "Non commencé", "Aucun épisode"]
        stats.watchStatusBreakdown = watchStatusOrder.compactMap { label in
            guard let count = watchStatusCounts[label], count > 0 else { return nil }
            return WatchStatistics.StatusStat(label: label, count: count)
        }

        // Tracker status breakdown and mean score (normalized on a 10-point scale).
        var trackerStatusCounts: [String: Int] = [:]
        var scoredLinks: [TrackerLink] = []
        var countedTrackerLinks = Set<String>()
        var activeTrackers = Set<TrackerService>()
        for link in allLinks {
            guard countedTrackerLinks.insert(link.id).inserted else { continue }
            trackerStatusCounts[link.status.displayName, default: 0] += 1
            activeTrackers.insert(link.tracker)
            if link.score > 0 { scoredLinks.append(link) }
        }
        stats.trackedCount = countedTrackerLinks.count
        stats.activeTrackerCount = activeTrackers.count
        let trackerStatusOrder: [TrackerStatus] = [.current, .completed, .planning, .paused, .dropped, .repeating]
        stats.trackerStatusBreakdown = trackerStatusOrder.compactMap { status in
            guard let count = trackerStatusCounts[status.displayName], count > 0 else { return nil }
            return WatchStatistics.StatusStat(label: status.displayName, count: count)
        }
        if !scoredLinks.isEmpty {
            let total = scoredLinks.reduce(0.0) { partial, link in
                let maximum = link.tracker.maximumScore
                let normalized = maximum > 0 ? min(max(link.score, 0), maximum) / maximum * 10 : 0
                return partial + normalized
            }
            stats.averageScore = total / Double(scoredLinks.count)
        }

        // Top sources among library entries (resolved through installed extensions when possible).
        let installedExtensions = extensions.installed
        var sourceCounts: [String: Int] = [:]
        for item in library {
            let sourceName = installedExtensions
                .flatMap { $0.sources }
                .first(where: { $0.id == item.sourceId })?.name
                ?? installedExtensions.first(where: { $0.id == item.sourceId })?.name
                ?? item.sourceId
            sourceCounts[sourceName, default: 0] += 1
        }
        stats.sourceBreakdown = sourceCounts
            .map { WatchStatistics.StatusStat(label: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
            }

        var genreCounts: [String: Int] = [:]
        for item in library {
            let relatedAnime = allAnime.filter { $0.id == item.id || $0.mergedInto == item.id }
            for related in relatedAnime {
                for rawGenre in related.genres {
                    let genre = rawGenre.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !genre.isEmpty else { continue }
                    genreCounts[genre, default: 0] += 1
                }
            }
        }
        stats.genreBreakdown = genreCounts
            .map { WatchStatistics.GenreStat(genre: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.genre.localizedCaseInsensitiveCompare(rhs.genre) == .orderedAscending
            }

        var bucketCounts: [String: Int] = [:]
        var countedLinks = Set<String>()
        for link in allLinks where link.enabled {
            let (inserted, _) = countedLinks.insert(link.id)
            guard inserted else { continue }
            if link.score <= 0 {
                bucketCounts["Non noté", default: 0] += 1
                continue
            }
            let maximum = link.tracker.maximumScore
            let normalized = maximum > 0 ? link.score / maximum * 10 : link.score
            let bucket: String
            if normalized < 5 {
                bucket = "0–4"
            } else if normalized < 7 {
                bucket = "5–6"
            } else if normalized < 9 {
                bucket = "7–8"
            } else {
                bucket = "9–10"
            }
            bucketCounts[bucket, default: 0] += 1
        }
        let bucketOrder = ["Non noté", "0–4", "5–6", "7–8", "9–10"]
        stats.scoreBreakdown = bucketOrder.compactMap { bucket in
            guard let count = bucketCounts[bucket], count > 0 else { return nil }
            return WatchStatistics.ScoreStat(bucket: bucket, count: count)
        }

        let calendar = Calendar.current
        let now = Date()
        let currentMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        var months: [Date] = []
        for offset in stride(from: 5, through: 0, by: -1) {
            if let month = calendar.date(byAdding: .month, value: -offset, to: currentMonth) {
                months.append(month)
            }
        }
        var episodesPerMonth: [Date: Int] = [:]
        var secondsPerMonth: [Date: Double] = [:]
        var countedHistoryEpisodes = Set<String>()
        for entry in allHistory {
            guard countedHistoryEpisodes.insert(entry.episodeId).inserted else { continue }
            guard let month = calendar.date(from: calendar.dateComponents([.year, .month], from: entry.watchedAt)) else { continue }
            let seconds = entry.duration > 0 ? max(0, min(entry.position, entry.duration)) : max(0, entry.position)
            episodesPerMonth[month, default: 0] += 1
            secondsPerMonth[month, default: 0] += seconds
        }
        stats.monthlyActivity = months.map { month in
            WatchStatistics.MonthlyStat(
                month: month,
                episodes: episodesPerMonth[month] ?? 0,
                seconds: secondsPerMonth[month] ?? 0
            )
        }
        return stats
    }

    // MARK: - Private helpers

    /// Maps source episode DTOs onto stored rows, preserving user flags and progress, and lists stale rows to delete.
    private func mappedEpisodes(
        from dtos: [EpisodeDTO],
        for anime: Anime,
        existing: [Episode]
    ) -> (episodes: [Episode], staleIds: [String]) {
        var existingById: [String: Episode] = [:]
        var existingByNumber: [Double: Episode] = [:]
        var numberCounts: [Double: Int] = [:]
        for episode in existing {
            existingById[episode.id] = episode
            numberCounts[episode.number, default: 0] += 1
            if existingByNumber[episode.number] == nil { existingByNumber[episode.number] = episode }
        }

        var mapped: [Episode] = []
        var seenIds = Set<String>()
        for (index, dto) in dtos.enumerated() {
            let url = dto.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { continue }
            let number = dto.number ?? Double(index + 1)
            let id = Episode.makeID(animeId: anime.id, url: url)
            guard seenIds.insert(id).inserted else { continue }

            let trimmedTitle = dto.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedTitle = (trimmedTitle?.isEmpty ?? true) ? nil : trimmedTitle
            var episode = Episode(
                id: id,
                animeId: anime.id,
                sourceId: anime.sourceId,
                url: url,
                number: number,
                title: cleanedTitle,
                scanlator: dto.scanlator,
                dateUpload: DateParser.parse(dto.dateUpload),
                thumbnail: dto.thumbnail,
                filler: dto.filler ?? false,
                sortOrder: index
            )

            var previous = existingById[id]
            if previous == nil, numberCounts[number] == 1 {
                previous = existingByNumber[number]
            }
            if let previous {
                episode.seen = previous.seen
                episode.lastSeenAt = previous.lastSeenAt
                episode.bookmark = previous.bookmark
                episode.downloaded = previous.downloaded
                episode.lastPosition = previous.lastPosition
                episode.duration = previous.duration
            }
            mapped.append(episode)
        }

        let newIds = Set(mapped.map { $0.id })
        let staleIds = existing.filter { !newIds.contains($0.id) && !$0.downloaded }.map { $0.id }
        return (mapped, staleIds)
    }

    private static func episodeSort(_ lhs: Episode, _ rhs: Episode) -> Bool {
        if lhs.number != rhs.number { return lhs.number < rhs.number }
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.id < rhs.id
    }

    private static func defaultEntrySort(_ lhs: LibraryEntry, _ rhs: LibraryEntry) -> Bool {
        if lhs.anime.pinned != rhs.anime.pinned { return lhs.anime.pinned && !rhs.anime.pinned }
        let comparison = lhs.anime.title.localizedCaseInsensitiveCompare(rhs.anime.title)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.anime.id < rhs.anime.id
    }

    private func entrySort(_ lhs: LibraryEntry, _ rhs: LibraryEntry) -> Bool {
        if lhs.anime.pinned != rhs.anime.pinned { return lhs.anime.pinned && !rhs.anime.pinned }
        switch sort {
        case .alphabetical:
            let comparison = lhs.anime.title.localizedCaseInsensitiveCompare(rhs.anime.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.anime.id < rhs.anime.id
        case .lastSeen:
            let left = lastSeenDate(for: lhs.anime.id)
            let right = lastSeenDate(for: rhs.anime.id)
            if left != right { return left > right }
        case .dateAdded:
            let left = lhs.anime.dateAdded ?? .distantPast
            let right = rhs.anime.dateAdded ?? .distantPast
            if left != right { return left > right }
        case .lastUpdated:
            let left = lhs.anime.lastUpdated ?? lhs.anime.dateAdded ?? .distantPast
            let right = rhs.anime.lastUpdated ?? rhs.anime.dateAdded ?? .distantPast
            if left != right { return left > right }
        case .unreadCount:
            if lhs.unreadCount != rhs.unreadCount { return lhs.unreadCount > rhs.unreadCount }
        }
        let comparison = lhs.anime.title.localizedCaseInsensitiveCompare(rhs.anime.title)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.anime.id < rhs.anime.id
    }

    private func lastSeenDate(for animeId: String) -> Date {
        var dates = (episodesCache[animeId] ?? []).compactMap { $0.lastSeenAt }
        for secondary in mergedCache[animeId] ?? [] {
            dates.append(contentsOf: (episodesCache[secondary.id] ?? []).compactMap { $0.lastSeenAt })
        }
        if let latest = dates.max() { return latest }
        return animeCache[animeId]?.dateAdded ?? .distantPast
    }

    private func hasPartiallyWatchedEpisode(for animeId: String) -> Bool {
        let ids = [animeId] + (mergedCache[animeId] ?? []).map { $0.id }
        for id in ids {
            if (episodesCache[id] ?? []).contains(where: { $0.lastPosition > 0 && !$0.seen }) {
                return true
            }
        }
        return false
    }

    private func rootAnime(for anime: Anime) -> Anime {
        var current = anime
        var visited = Set<String>()
        while let primaryId = current.mergedInto, !visited.contains(current.id) {
            visited.insert(current.id)
            guard let primary = self.anime(id: primaryId) else { break }
            current = primary
        }
        return current
    }

    private func mutateAnime(_ animeId: String, _ change: (inout Anime) -> Void) {
        guard var item = anime(id: animeId) else { return }
        change(&item)
        item.lastUpdated = Date()
        do {
            try database.saveAnime(item)
            reload()
        } catch {
            print("[Tachianime] Unable to update anime \(animeId): \(error)")
        }
    }

    private func mergeMetadata(from incoming: Anime, into existing: Anime) -> Anime {
        var updated = existing
        if !incoming.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { updated.title = incoming.title }
        if let value = incoming.thumbnail, !value.isEmpty { updated.thumbnail = value }
        if let value = incoming.banner, !value.isEmpty { updated.banner = value }
        if let value = incoming.description, !value.isEmpty { updated.description = value }
        if !incoming.genres.isEmpty { updated.genres = incoming.genres }
        if incoming.status != .unknown { updated.status = incoming.status }
        if let value = incoming.studio, !value.isEmpty { updated.studio = value }
        if let value = incoming.year { updated.year = value }
        if !incoming.alternativeTitles.isEmpty { updated.alternativeTitles = incoming.alternativeTitles }
        if let value = incoming.malId { updated.malId = value }
        if let value = incoming.anilistId { updated.anilistId = value }
        if let value = incoming.customCoverURL, !value.isEmpty { updated.customCoverURL = value }
        return updated
    }

    private func updateCachedEpisode(_ episode: Episode) {
        episodeById[episode.id] = episode
        var list = episodesCache[episode.animeId] ?? []
        if let index = list.firstIndex(where: { $0.id == episode.id }) {
            list[index] = episode
        } else {
            list.append(episode)
        }
        episodesCache[episode.animeId] = list.sorted(by: Self.episodeSort)
    }

    private static func makeAnime(from dto: AnimeDTO, sourceId: String) -> Anime {
        Anime(
            sourceId: sourceId,
            url: dto.url,
            title: dto.title,
            thumbnail: dto.thumbnail,
            banner: dto.banner,
            description: dto.description,
            genres: dto.genres,
            status: dto.status,
            studio: dto.studio,
            year: dto.year,
            alternativeTitles: dto.alternativeTitles,
            malId: dto.malId,
            anilistId: dto.anilistId
        )
    }

    private static func makeDTO(from anime: Anime) -> AnimeDTO {
        AnimeDTO(
            url: anime.url,
            title: anime.title,
            thumbnail: anime.thumbnail,
            banner: anime.banner,
            description: anime.description,
            genres: anime.genres,
            status: anime.status,
            studio: anime.studio,
            year: anime.year,
            alternativeTitles: anime.alternativeTitles,
            malId: anime.malId,
            anilistId: anime.anilistId
        )
    }
}

enum LibraryError: LocalizedError {
    case emptyName
    case notInLibrary
    case invalidMerge
    case categoryNotFound

    var errorDescription: String? {
        switch self {
        case .emptyName: return "Le nom ne peut pas être vide."
        case .notInLibrary: return "Cet animé n'est pas dans la bibliothèque."
        case .invalidMerge: return "Impossible de fusionner ces fiches."
        case .categoryNotFound: return "Catégorie introuvable."
        }
    }
}
