import Foundation
import GRDB

// MARK: - Merge models

/// One source linked to a merged anime, with its per-source settings stored in `merged_animes`.
struct MergedReference: Identifiable, Hashable, Sendable {
    var anime: Anime
    var priority: Int
    var isInfoSource: Bool
    var getEpisodeUpdates: Bool
    var downloadEpisodes: Bool

    var id: String { anime.id }
}

/// Options selected in the migration confirmation dialog.
struct MigrationOptions: Hashable, Sendable {
    var copySeenEpisodes: Bool
    var copyCategories: Bool
    var copyTrackers: Bool
    var copyDownloads: Bool
    var removeOldLibraryEntry: Bool

    init(
        copySeenEpisodes: Bool = true,
        copyCategories: Bool = true,
        copyTrackers: Bool = true,
        copyDownloads: Bool = true,
        removeOldLibraryEntry: Bool = false
    ) {
        self.copySeenEpisodes = copySeenEpisodes
        self.copyCategories = copyCategories
        self.copyTrackers = copyTrackers
        self.copyDownloads = copyDownloads
        self.removeOldLibraryEntry = removeOldLibraryEntry
    }
}

enum MigrationError: LocalizedError, Sendable {
    case sameEntry
    case missingURL
    case notInLibrary

    var errorDescription: String? {
        switch self {
        case .sameEntry: return "La fiche cible est identique à la fiche d'origine."
        case .missingURL: return "L'adresse de la fiche cible est vide."
        case .notInLibrary: return "Cette fiche n'est pas disponible dans la bibliothèque."
        }
    }
}

private struct MergedRowSnapshot: Hashable {
    var primaryId: String
    var secondaryId: String
    var isInfoSource: Bool
    var getEpisodeUpdates: Bool
    var downloadEpisodes: Bool
    var priority: Int
}

// MARK: - Merge

extension LibraryStore {
    /// Returns the sources linked to a merged primary anime, ordered by priority.
    func mergedReferences(for primaryId: String) -> [MergedReference] {
        let secondaries = mergedAnime(for: primaryId)
        guard !secondaries.isEmpty else { return [] }
        let snapshots = mergedRowSnapshots().filter { $0.primaryId == primaryId }
        var bySecondary: [String: MergedRowSnapshot] = [:]
        for snapshot in snapshots where bySecondary[snapshot.secondaryId] == nil {
            bySecondary[snapshot.secondaryId] = snapshot
        }
        let references = secondaries.map { secondary -> MergedReference in
            let snapshot = bySecondary[secondary.id]
            return MergedReference(
                anime: secondary,
                priority: snapshot?.priority ?? 0,
                isInfoSource: snapshot?.isInfoSource ?? false,
                getEpisodeUpdates: snapshot?.getEpisodeUpdates ?? true,
                downloadEpisodes: snapshot?.downloadEpisodes ?? false
            )
        }
        return references.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.id < rhs.id
        }
    }

    /// Links another source entry to the primary anime and stores the link in `merged_animes`.
    @discardableResult
    func linkMergedSource(primaryId: String, secondary: Anime) throws -> MergedReference {
        guard var primary = anime(id: primaryId) else { throw LibraryError.notInLibrary }
        guard secondary.id != primaryId else { throw LibraryError.invalidMerge }
        if let owner = secondary.mergedInto, owner != primaryId {
            throw LibraryError.invalidMerge
        }
        if !primary.inLibrary {
            primary = try addToLibrary(primary)
        }
        if let existing = mergedReferences(for: primaryId).first(where: { $0.id == secondary.id }) {
            return existing
        }
        var stored = secondary
        stored.mergedInto = primaryId
        stored.inLibrary = false
        try database.saveAnime(stored)
        reload()
        let existing = mergedReferences(for: primaryId)
        let nextPriority = (existing.map(\.priority).max() ?? -1) + 1
        try writeMergedRow(
            primary: primary,
            secondary: stored,
            isInfoSource: false,
            getEpisodeUpdates: true,
            downloadEpisodes: false,
            priority: nextPriority
        )
        return mergedReferences(for: primaryId).first(where: { $0.id == stored.id })
            ?? MergedReference(
                anime: stored,
                priority: nextPriority,
                isInfoSource: false,
                getEpisodeUpdates: true,
                downloadEpisodes: false
            )
    }

    /// Updates the per-source switches. Enabling "info source" disables it on the other references.
    func updateMergedReference(
        primaryId: String,
        secondaryId: String,
        isInfoSource: Bool? = nil,
        getEpisodeUpdates: Bool? = nil,
        downloadEpisodes: Bool? = nil
    ) throws {
        guard let primary = anime(id: primaryId) else { throw LibraryError.notInLibrary }
        let references = mergedReferences(for: primaryId)
        guard let current = references.first(where: { $0.id == secondaryId }) else {
            throw LibraryError.invalidMerge
        }
        let newInfo = isInfoSource ?? current.isInfoSource
        let newUpdates = getEpisodeUpdates ?? current.getEpisodeUpdates
        let newDownloads = downloadEpisodes ?? current.downloadEpisodes
        if newInfo {
            for reference in references where reference.id != secondaryId && reference.isInfoSource {
                try writeMergedRow(
                    primary: primary,
                    secondary: reference.anime,
                    isInfoSource: false,
                    getEpisodeUpdates: reference.getEpisodeUpdates,
                    downloadEpisodes: reference.downloadEpisodes,
                    priority: reference.priority
                )
            }
        }
        try writeMergedRow(
            primary: primary,
            secondary: current.anime,
            isInfoSource: newInfo,
            getEpisodeUpdates: newUpdates,
            downloadEpisodes: newDownloads,
            priority: current.priority
        )
    }

    /// Reorders the merged sources; the first identifier gets the highest priority (0).
    func reorderMergedReferences(primaryId: String, orderedSecondaryIds: [String]) throws {
        guard let primary = anime(id: primaryId) else { throw LibraryError.notInLibrary }
        let references = mergedReferences(for: primaryId)
        var ordered: [MergedReference] = orderedSecondaryIds.compactMap { id in
            references.first(where: { $0.id == id })
        }
        for reference in references where !ordered.contains(where: { $0.id == reference.id }) {
            ordered.append(reference)
        }
        for (index, reference) in ordered.enumerated() {
            try writeMergedRow(
                primary: primary,
                secondary: reference.anime,
                isInfoSource: reference.isInfoSource,
                getEpisodeUpdates: reference.getEpisodeUpdates,
                downloadEpisodes: reference.downloadEpisodes,
                priority: index
            )
        }
    }

    /// Removes a merged link. Entries that came from the library return to it.
    func removeMergedLink(primaryId: String, secondaryId: String) throws {
        guard secondaryId != primaryId else { throw LibraryError.invalidMerge }
        guard var secondary = anime(id: secondaryId), secondary.mergedInto != nil else { return }
        secondary.mergedInto = nil
        if secondary.categoryId != nil || secondary.dateAdded != nil {
            secondary.inLibrary = true
        }
        try database.saveAnime(secondary)
        reload()
    }

    /// Aggregates and deduplicates episodes from the primary anime and every merged source.
    /// Episodes with the same number are merged into one row; a downloaded copy wins, then the
    /// primary source, then the reference with the highest priority.
    func mergedEpisodes(for primary: Anime) -> [Episode] {
        let root = anime(id: primary.id) ?? primary
        let references = mergedReferences(for: root.id)
        var rank: [String: Int] = [root.id: 0]
        var sources: [(animeId: String, episodes: [Episode])] = [
            (root.id, episodes(for: root, includeMerged: false))
        ]
        for (index, reference) in references.enumerated() {
            rank[reference.anime.id] = index + 1
            guard reference.getEpisodeUpdates else { continue }
            sources.append((reference.anime.id, episodes(for: reference.anime, includeMerged: false)))
        }

        var groups: [Double: [Episode]] = [:]
        var numbers: [Double] = []
        for source in sources {
            for episode in source.episodes {
                if groups[episode.number] == nil { numbers.append(episode.number) }
                groups[episode.number, default: []].append(episode)
            }
        }

        var result: [Episode] = []
        result.reserveCapacity(numbers.count)
        for number in numbers {
            let candidates = groups[number] ?? []
            let sorted = candidates.sorted { lhs, rhs in
                if lhs.downloaded != rhs.downloaded { return lhs.downloaded && !rhs.downloaded }
                let leftRank = rank[lhs.animeId] ?? Int.max
                let rightRank = rank[rhs.animeId] ?? Int.max
                if leftRank != rightRank { return leftRank < rightRank }
                return lhs.id < rhs.id
            }
            guard var chosen = sorted.first else { continue }
            chosen.seen = candidates.contains { $0.seen }
            chosen.bookmark = candidates.contains { $0.bookmark }
            chosen.downloaded = candidates.contains { $0.downloaded }
            chosen.filler = chosen.filler || candidates.contains { $0.filler }
            chosen.lastPosition = candidates.map(\.lastPosition).max() ?? chosen.lastPosition
            chosen.duration = candidates.map(\.duration).max() ?? chosen.duration
            chosen.lastSeenAt = candidates.compactMap(\.lastSeenAt).max()
            chosen.dateUpload = candidates.compactMap(\.dateUpload).max()
            if chosen.title == nil || chosen.title?.isEmpty == true {
                chosen.title = candidates.compactMap(\.title).first
            }
            if chosen.thumbnail == nil {
                chosen.thumbnail = candidates.compactMap(\.thumbnail).first
            }
            if chosen.scanlator == nil {
                chosen.scanlator = candidates.compactMap(\.scanlator).first
            }
            result.append(chosen)
        }
        return result.sorted { lhs, rhs in
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    /// The anime that owns an aggregated episode (primary or a merged source).
    func ownerAnime(for episode: Episode, primary: Anime) -> Anime {
        if episode.animeId == primary.id { return anime(id: primary.id) ?? primary }
        return anime(id: episode.animeId)
            ?? mergedAnime(for: primary.id).first(where: { $0.id == episode.animeId })
            ?? primary
    }

    /// Whether the source that owns this episode is allowed to download episodes.
    func allowsDownload(episode: Episode, primary: Anime) -> Bool {
        let root = anime(id: primary.id) ?? primary
        if episode.animeId == root.id { return true }
        guard let reference = mergedReferences(for: root.id).first(where: { $0.anime.id == episode.animeId }) else {
            return true
        }
        return reference.downloadEpisodes
    }

    /// Anime whose metadata is used for the detail screen (the reference flagged as info source, or the primary).
    func infoSourceAnime(for primary: Anime) -> Anime {
        let root = anime(id: primary.id) ?? primary
        if let reference = mergedReferences(for: root.id).first(where: { $0.isInfoSource }) {
            return reference.anime
        }
        return root
    }

    /// Marks every episode with the same number across the primary and its merged sources.
    func setMergedEpisodesSeen(primary: Anime, episodes targets: [Episode], seen: Bool) {
        let numbers = Set(targets.map(\.number))
        guard !numbers.isEmpty else { return }
        let root = anime(id: primary.id) ?? primary
        let sources = [root] + mergedAnime(for: root.id)
        var ids = Set<String>()
        for source in sources {
            for episode in episodes(for: source, includeMerged: false) where numbers.contains(episode.number) {
                ids.insert(episode.id)
            }
        }
        guard !ids.isEmpty else { return }
        setEpisodesSeen(episodeIds: ids, seen: seen)
    }

    /// Bookmarks or unbookmarks every episode with the same number across the primary and its merged sources.
    func setMergedEpisodesBookmarked(primary: Anime, episodes targets: [Episode], bookmarked: Bool) {
        let numbers = Set(targets.map(\.number))
        guard !numbers.isEmpty else { return }
        let root = anime(id: primary.id) ?? primary
        let sources = [root] + mergedAnime(for: root.id)
        var updated: [Episode] = []
        for source in sources {
            for var episode in episodes(for: source, includeMerged: false)
                where numbers.contains(episode.number) && episode.bookmark != bookmarked {
                episode.bookmark = bookmarked
                updated.append(episode)
            }
        }
        guard !updated.isEmpty else { return }
        do {
            try database.saveEpisodes(updated)
        } catch {
            print("[Tachianime] Unable to bookmark episodes: \(error)")
        }
        reload()
    }

    /// Marks every episode before the given episode number (across merged sources) as seen.
    func markPreviousEpisodesSeen(primary: Anime, before number: Double) {
        let root = anime(id: primary.id) ?? primary
        let sources = [root] + mergedAnime(for: root.id)
        var ids = Set<String>()
        for source in sources {
            for episode in episodes(for: source, includeMerged: false)
                where episode.number < number && !episode.seen {
                ids.insert(episode.id)
            }
        }
        guard !ids.isEmpty else { return }
        setEpisodesSeen(episodeIds: ids, seen: true)
    }

    // MARK: - Migration

    /// Migrates one anime to another source in a single GRDB write transaction.
    /// Network episode fetch happens before the transaction so a failure leaves the library untouched.
    @discardableResult
    func migrateAnime(
        _ anime: Anime,
        to target: AnimeDTO,
        targetSourceId: String,
        options: MigrationOptions
    ) async throws -> Anime {
        let old = self.anime(id: anime.id) ?? anime
        let targetURL = target.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetURL.isEmpty else { throw MigrationError.missingURL }
        let newId = Anime.makeID(sourceId: targetSourceId, url: targetURL)
        guard newId != old.id else { throw MigrationError.sameEntry }

        let existingNew = try database.fetchAnime(id: newId)
        let oldEpisodes = episodes(for: old, includeMerged: false)
        let targetTitle = target.title.trimmingCharacters(in: .whitespacesAndNewlines)

        var newAnime = Anime(
            id: newId,
            sourceId: targetSourceId,
            url: targetURL,
            title: targetTitle.isEmpty ? old.title : target.title,
            thumbnail: target.thumbnail ?? existingNew?.thumbnail ?? old.thumbnail,
            banner: target.banner ?? existingNew?.banner ?? old.banner,
            description: target.description ?? existingNew?.description ?? old.description,
            genres: target.genres.isEmpty ? ((existingNew?.genres.isEmpty == false ? existingNew?.genres : nil) ?? old.genres) : target.genres,
            status: target.status == .unknown ? (existingNew?.status ?? old.status) : target.status,
            studio: target.studio ?? existingNew?.studio ?? old.studio,
            year: target.year ?? existingNew?.year ?? old.year,
            alternativeTitles: target.alternativeTitles.isEmpty
                ? ((existingNew?.alternativeTitles.isEmpty == false ? existingNew?.alternativeTitles : nil) ?? old.alternativeTitles)
                : target.alternativeTitles,
            inLibrary: true,
            favorite: existingNew?.favorite ?? old.favorite,
            pinned: existingNew?.pinned ?? old.pinned,
            categoryId: options.copyCategories ? (existingNew?.categoryId ?? old.categoryId) : existingNew?.categoryId,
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

        // Fetch the target episode list first so a network failure keeps the old library entry intact.
        let dtos = try await extensions.episodes(for: newAnime)
        let existingNewEpisodes = try database.fetchEpisodes(animeId: newId)
        let mapping = Self.mapMigrationEpisodes(dtos, for: newAnime, existing: existingNewEpisodes)
        var newEpisodes = mapping.episodes.isEmpty ? existingNewEpisodes : mapping.episodes
        let staleNewIds = mapping.episodes.isEmpty ? [] : mapping.staleIds

        var oldByNumber: [Double: Episode] = [:]
        for episode in oldEpisodes where oldByNumber[episode.number] == nil {
            oldByNumber[episode.number] = episode
        }

        var downloadsToMove: [(old: Episode, new: Episode)] = []
        if !oldEpisodes.isEmpty, !newEpisodes.isEmpty {
            for index in newEpisodes.indices {
                let current = newEpisodes[index]
                guard let oldEpisode = oldByNumber[current.number] else { continue }
                if options.copySeenEpisodes {
                    if oldEpisode.bookmark { newEpisodes[index].bookmark = true }
                    if oldEpisode.filler { newEpisodes[index].filler = true }
                    if oldEpisode.seen {
                        newEpisodes[index].seen = true
                        newEpisodes[index].lastSeenAt = newEpisodes[index].lastSeenAt ?? oldEpisode.lastSeenAt ?? Date()
                        newEpisodes[index].duration = max(newEpisodes[index].duration, oldEpisode.duration)
                        newEpisodes[index].lastPosition = max(newEpisodes[index].duration, newEpisodes[index].lastPosition)
                        newEpisodes[index].lastPosition = max(newEpisodes[index].lastPosition, oldEpisode.lastPosition)
                    } else if oldEpisode.lastPosition > 0, newEpisodes[index].lastPosition <= 0 {
                        newEpisodes[index].lastPosition = oldEpisode.lastPosition
                        if oldEpisode.duration > 0, newEpisodes[index].duration <= 0 {
                            newEpisodes[index].duration = oldEpisode.duration
                        }
                    }
                }
                if options.copyDownloads, oldEpisode.downloaded {
                    newEpisodes[index].downloaded = true
                    downloadsToMove.append((oldEpisode, newEpisodes[index]))
                }
            }
        }

        // Move tracker links to the migrated entry.
        let oldLinks = (try? database.fetchTrackerLinks(animeId: old.id)) ?? []
        var trackerLinkIdsToDelete: [String] = []
        var trackerLinksToSave: [TrackerLink] = []
        if options.copyTrackers, !oldLinks.isEmpty {
            let seenCount = newEpisodes.filter(\.seen).count
            let existingNewLinkIds = Set(((try? database.fetchTrackerLinks(animeId: newId)) ?? []).map(\.id))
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
        let allAnimes = (try? database.fetchAllAnime()) ?? []
        for var child in allAnimes where child.mergedInto == old.id && child.id != newId {
            child.mergedInto = newId
            animeToSave.append(child)
        }

        var retiredAnime: Anime?
        var retiredEpisodes: [Episode] = []
        if !options.removeOldLibraryEntry, var oldRecord = try database.fetchAnime(id: old.id) {
            oldRecord.inLibrary = false
            oldRecord.favorite = false
            oldRecord.pinned = false
            if options.copyCategories { oldRecord.categoryId = nil }
            oldRecord.mergedInto = nil
            oldRecord.lastUpdated = Date()
            retiredAnime = oldRecord
            let movedOldIds = Set(downloadsToMove.map(\.old.id))
            retiredEpisodes = oldEpisodes.map { episode -> Episode in
                var copy = episode
                if options.copySeenEpisodes {
                    copy.seen = false
                    copy.lastSeenAt = nil
                    copy.lastPosition = 0
                }
                if movedOldIds.contains(copy.id) {
                    copy.downloaded = false
                }
                return copy
            }
        }

        try await database.dbQueue.write { db in
            for item in animeToSave { try item.save(db) }
            for id in staleNewIds { try Episode.deleteOne(db, key: id) }
            for episode in newEpisodes { try episode.save(db) }
            for id in trackerLinkIdsToDelete { try TrackerLink.deleteOne(db, key: id) }
            for link in trackerLinksToSave { try link.save(db) }

            if let retiredAnime { try retiredAnime.save(db) }
            for episode in retiredEpisodes { try episode.save(db) }

            // Re-key downloaded items so the local file stays attached to the new episode row.
            for pair in downloadsToMove {
                guard let oldItem = try DownloadItem.fetchOne(db, key: pair.old.id) else { continue }
                if try DownloadItem.fetchOne(db, key: pair.new.id) != nil {
                    try DownloadItem.deleteOne(db, key: pair.old.id)
                    continue
                }
                try DownloadItem.deleteOne(db, key: pair.old.id)
                var item = oldItem
                item.id = pair.new.id
                item.episodeId = pair.new.id
                item.animeId = newId
                item.animeTitle = newAnime.title
                item.episodeTitle = pair.new.title ?? pair.new.episodeLabel
                item.episodeNumber = pair.new.number
                item.sourceId = targetSourceId
                try item.save(db)
            }

            if options.removeOldLibraryEntry {
                try db.execute(sql: "DELETE FROM episode WHERE animeId = ?", arguments: [old.id])
                try db.execute(sql: "DELETE FROM trackerLink WHERE animeId = ?", arguments: [old.id])
                try db.execute(sql: "DELETE FROM anime WHERE id = ?", arguments: [old.id])
            }
        }

        reload()
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
        return newAnime
    }

    // MARK: - Private helpers

    private func mergedRowSnapshots() -> [MergedRowSnapshot] {
        let rows = (try? database.dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT p.sourceId AS primarySourceId, p.url AS primaryUrl,
                       c.sourceId AS secondarySourceId, c.url AS secondaryUrl,
                       m.isInfoSource AS isInfoSource, m.getEpisodeUpdates AS getEpisodeUpdates,
                       m.downloadChapters AS downloadChapters, m.priority AS priority
                FROM merged_animes m
                JOIN animes p ON p.id = m.mergeId
                JOIN animes c ON c.id = m.animeId
                """
            )
        }) ?? []
        return rows.map { row in
            let primarySource: String = row["primarySourceId"]
            let primaryURL: String = row["primaryUrl"]
            let secondarySource: String = row["secondarySourceId"]
            let secondaryURL: String = row["secondaryUrl"]
            let info: Bool = row["isInfoSource"]
            let updates: Bool = row["getEpisodeUpdates"]
            let downloads: Bool = row["downloadChapters"]
            let priority: Int64 = row["priority"]
            return MergedRowSnapshot(
                primaryId: Anime.makeID(sourceId: primarySource, url: primaryURL),
                secondaryId: Anime.makeID(sourceId: secondarySource, url: secondaryURL),
                isInfoSource: info,
                getEpisodeUpdates: updates,
                downloadEpisodes: downloads,
                priority: Int(priority)
            )
        }
    }

    private func writeMergedRow(
        primary: Anime,
        secondary: Anime,
        isInfoSource: Bool,
        getEpisodeUpdates: Bool,
        downloadEpisodes: Bool,
        priority: Int
    ) throws {
        try database.dbQueue.write { db in
            guard let mergeId = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM animes WHERE sourceId = ? AND url = ?",
                arguments: [primary.sourceId, primary.url]
            ) else { return }
            guard let animeId = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM animes WHERE sourceId = ? AND url = ?",
                arguments: [secondary.sourceId, secondary.url]
            ) else { return }
            try db.execute(
                sql: "DELETE FROM merged_animes WHERE mergeId = ? AND animeId = ?",
                arguments: [mergeId, animeId]
            )
            try db.execute(
                sql: """
                INSERT INTO merged_animes (mergeId, animeId, animeUrl, animeSourceId, isInfoSource, getEpisodeUpdates, downloadChapters, priority)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    mergeId,
                    animeId,
                    secondary.url,
                    secondary.sourceId,
                    isInfoSource,
                    getEpisodeUpdates,
                    downloadEpisodes,
                    priority
                ]
            )
        }
    }

    private static func mapMigrationEpisodes(
        _ dtos: [EpisodeDTO],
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

        let newIds = Set(mapped.map(\.id))
        let staleIds = existing.filter { !newIds.contains($0.id) && !$0.downloaded }.map(\.id)
        return (mapped, staleIds)
    }
}
