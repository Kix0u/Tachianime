import Foundation
import GRDB

/// Persists the playback position in real time (legacy `episode` / `history` tables plus the
/// normalized GRDB `episodes` / `library_history` tables), marks an episode as seen when the configured
/// threshold is crossed, lets `LibraryStore` queue the linked-tracker sync and removes a finished
/// download when the matching option is enabled.
///
/// Every database write is skipped while the Incognito mode is active. All methods run on the
/// main actor because they are driven by the player view model.
@MainActor
final class PlaybackProgressCoordinator {
    private let env: AppEnvironment
    private let persistInterval: TimeInterval = 5.0

    private var anime: Anime?
    private var episode: Episode?
    private var normalizedEpisodeID: Int64?
    private var baseTimeSeen: Int64 = 0
    private var watchedAccumulated: Double = 0
    private var lastObservedPosition: Double = 0
    private var lastPersistDate: Date = .distantPast
    private var historyRecorded = false
    private var markedSeen = false
    private var began = false

    init(env: AppEnvironment) {
        self.env = env
    }

    var isIncognito: Bool {
        env.settings.incognitoMode
    }

    // MARK: - Session lifecycle

    /// Starts a tracking session for one episode. Nothing is written until `record` or `finish`.
    func begin(anime: Anime, episode: Episode) {
        reset()
        self.anime = anime
        self.episode = episode
        began = true
        markedSeen = episode.seen
        lastObservedPosition = 0
        loadNormalizedState()
    }

    /// Ends the current session and clears every state flag.
    func reset() {
        anime = nil
        episode = nil
        normalizedEpisodeID = nil
        baseTimeSeen = 0
        watchedAccumulated = 0
        lastObservedPosition = 0
        lastPersistDate = .distantPast
        historyRecorded = false
        markedSeen = false
        began = false
    }

    // MARK: - Periodic tracking

    /// Called for each playback time update. Writes at most once every five seconds, records the
    /// history row once per session and marks the episode as seen at the configured threshold.
    /// Returns `true` when the episode has just been marked as seen.
    @discardableResult
    func record(position: Double, duration: Double) -> Bool {
        guard began, anime != nil, episode != nil, !isIncognito else { return false }
        let values = normalizedValues(position: position, duration: duration)
        accumulateWatchTime(position: values.position)

        let newlyMarked = markSeenIfNeeded(position: values.position, duration: values.duration, force: false)

        if !historyRecorded, values.position > 1 || values.duration > 0 {
            if let anime, let episode {
                env.library.recordHistory(
                    anime: anime,
                    episode: episode,
                    position: values.position,
                    duration: values.duration
                )
                historyRecorded = true
                persist(position: values.position, duration: values.duration, ended: false)
            }
        } else if Date().timeIntervalSince(lastPersistDate) >= persistInterval {
            persist(position: values.position, duration: values.duration, ended: false)
        }
        return newlyMarked
    }

    /// Marks the episode as seen once the threshold is reached (or immediately when `force` is true).
    /// Returns `true` when this call marked the episode as seen.
    @discardableResult
    func markSeenIfNeeded(position: Double, duration: Double, force: Bool) -> Bool {
        guard began, !markedSeen, !isIncognito, let episode, anime != nil else { return false }
        let values = normalizedValues(position: position, duration: duration)
        let threshold = min(max(env.settings.autoMarkSeenThreshold, 0.01), 1.0)
        let reached: Bool
        if values.duration > 0 {
            reached = force || (values.position / values.duration) >= threshold
        } else {
            reached = force
        }
        guard reached else { return false }

        markedSeen = true
        // LibraryStore updates the legacy row, reloads the library (which mirrors the normalized
        // tables) and queues the linked-tracker sync when automatic tracker sync is enabled.
        env.library.setEpisodeSeen(episodeId: episode.id, seen: true)

        if env.settings.autoRemoveDownloadedAfterWatching,
           let item = env.downloads.downloadItem(for: episode.id) {
            env.downloads.setWatched(id: item.id)
        }
        return true
    }

    /// Finalizes the session: optionally forces the seen state (natural end of the episode),
    /// records the history row if needed and persists the final position.
    /// Returns `true` when this call marked the episode as seen.
    @discardableResult
    func finish(position: Double, duration: Double, ended: Bool) -> Bool {
        guard began, let anime, let episode, !isIncognito else { return false }
        var values = normalizedValues(position: position, duration: duration)
        if ended, values.duration > 0 {
            values.position = values.duration
        }
        accumulateWatchTime(position: values.position)

        let newlyMarked = markSeenIfNeeded(position: values.position, duration: values.duration, force: ended)

        if !historyRecorded, values.position > 1 || values.duration > 0 {
            env.library.recordHistory(
                anime: anime,
                episode: episode,
                position: values.position,
                duration: values.duration
            )
            historyRecorded = true
        }
        persist(position: values.position, duration: values.duration, ended: ended)
        return newlyMarked
    }

    // MARK: - Persistence

    private func persist(position: Double, duration: Double, ended: Bool) {
        guard let episode, !isIncognito else { return }
        let values = normalizedValues(position: position, duration: duration)

        // Legacy tables and in-memory library store.
        env.library.updatePlayback(episodeId: episode.id, position: values.position, duration: values.duration)
        if historyRecorded {
            env.library.updateHistory(episodeId: episode.id, position: values.position, duration: values.duration)
        }

        lastPersistDate = Date()

        // Normalized GRDB tables (`episodes` and `library_history`).
        guard let normalizedEpisodeID else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let seconds = Int64(values.position.rounded())
        let totalSeconds = Int64(values.duration.rounded())
        let accumulated = Int64(watchedAccumulated.rounded())
        let timeSeenValue = baseTimeSeen + accumulated
        let finalPosition = ended && values.duration > 0

        do {
            try env.databaseManager.dbQueue.write { db in
                try db.execute(
                    sql: """
                    UPDATE episodes
                    SET lastSecondSeen = ?,
                        totalSeconds = CASE WHEN ? > 0 THEN ? ELSE totalSeconds END,
                        lastModifiedAt = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        finalPosition ? totalSeconds : seconds,
                        totalSeconds,
                        totalSeconds,
                        nowMs,
                        normalizedEpisodeID
                    ]
                )
                try db.execute(
                    sql: """
                    INSERT INTO library_history (episodeId, lastSeen, timeSeen)
                    VALUES (?, ?, ?)
                    ON CONFLICT(episodeId) DO UPDATE SET
                        lastSeen = excluded.lastSeen,
                        timeSeen = MAX(library_history.timeSeen, excluded.timeSeen)
                    """,
                    arguments: [normalizedEpisodeID, nowMs, timeSeenValue]
                )
            }
        } catch {
            // The legacy tables remain the source of truth if the normalized mirror cannot be written.
        }
    }

    private func loadNormalizedState() {
        normalizedEpisodeID = nil
        baseTimeSeen = 0
        guard let anime, let episode else { return }
        do {
            let state: (episodeID: Int64, timeSeen: Int64)? = try env.databaseManager.dbQueue.read { db -> (episodeID: Int64, timeSeen: Int64)? in
                guard let animeRow = try Row.fetchOne(
                    db,
                    sql: "SELECT id FROM animes WHERE sourceId = ? AND url = ?",
                    arguments: [anime.sourceId, anime.url]
                ) else { return nil }
                let animeID: Int64 = animeRow["id"]
                guard let episodeRow = try Row.fetchOne(
                    db,
                    sql: "SELECT id FROM episodes WHERE animeId = ? AND url = ?",
                    arguments: [animeID, episode.url]
                ) else { return nil }
                let episodeID: Int64 = episodeRow["id"]
                let timeSeen = try Int64.fetchOne(
                    db,
                    sql: "SELECT timeSeen FROM library_history WHERE episodeId = ?",
                    arguments: [episodeID]
                ) ?? 0
                return (episodeID, max(0, timeSeen))
            }
            if let state {
                normalizedEpisodeID = state.episodeID
                baseTimeSeen = state.timeSeen
            }
        } catch {
            // Normalized mirror is optional; legacy persistence still runs.
        }
    }

    // MARK: - Helpers

    private func normalizedValues(position: Double, duration: Double) -> (position: Double, duration: Double) {
        let total = duration.isFinite ? max(0, duration) : 0
        var pos = position.isFinite ? max(0, position) : 0
        if total > 0 {
            pos = min(pos, total)
        }
        return (pos, total)
    }

    /// Adds only small forward jumps to the cumulative watch time. Large forward jumps (seeks)
    /// and backward jumps are ignored, but the observed position still follows the playhead.
    private func accumulateWatchTime(position: Double) {
        let delta = position - lastObservedPosition
        if delta > 0, delta <= 5 {
            watchedAccumulated += delta
        }
        if delta != 0 {
            lastObservedPosition = position
        }
    }
}
