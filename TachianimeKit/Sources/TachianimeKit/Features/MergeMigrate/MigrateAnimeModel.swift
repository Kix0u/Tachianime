import Combine
import Foundation

// MARK: - Migration presentation models

/// One candidate match returned by a target source during migration.
struct MigrateCandidate: Identifiable, Hashable, Sendable {
    var sourceId: String
    var sourceName: String
    var anime: Anime
    var score: Double

    var id: String { "\(sourceId)|\(anime.url)" }
}

enum MigrateEntryStatus: Hashable, Sendable {
    case idle
    case searching
    case matched
    case unmatched
    case migrating
    case migrated
    case failed(String)
}

enum MigrateSourceState: Hashable, Sendable {
    case waiting
    case searching
    case done
    case failed
}

struct MigrateSourceProgress: Identifiable, Hashable, Sendable {
    var sourceId: String
    var sourceName: String
    var state: MigrateSourceState

    var id: String { sourceId }
}

/// One anime to migrate with its live search state.
struct MigrateEntry: Identifiable, Hashable, Sendable {
    var anime: Anime
    var selected: Bool
    var status: MigrateEntryStatus
    var sourceProgress: [MigrateSourceProgress]
    var candidates: [MigrateCandidate]
    var selectedCandidateId: String?
    var errorMessage: String?
    var migratedTitle: String?

    var id: String { anime.id }

    var selectedCandidate: MigrateCandidate? {
        guard let selectedCandidateId else { return nil }
        return candidates.first(where: { $0.id == selectedCandidateId })
    }

    var isEligibleForMigration: Bool {
        selected && selectedCandidate != nil && status != .migrated && status != .migrating
    }
}

struct MigrateSourceResult: Sendable {
    var sourceId: String
    var sourceName: String
    var candidates: [MigrateCandidate]
    var errorMessage: String?
}

// MARK: - Model

/// State and asynchronous work of the migration screen (unit migration and mass migration).
/// Every search calls the real extensions through `ExtensionManager`; every write goes through
/// `LibraryStore.migrateAnime` (single GRDB write transaction).
@MainActor
final class MigrateAnimeModel: ObservableObject {
    @Published var entries: [MigrateEntry] = []
    @Published var selectedSourceIds: Set<String> = []
    @Published var isSearching = false
    @Published var isMigrating = false
    @Published var searchProgress: Double = 0
    @Published var migrationProgress: Double = 0
    @Published var summary: MigrationSummary?
    @Published var failureMessages: [String] = []
    @Published var notice: String?

    private var searchTask: Task<Void, Never>?
    private var migrateTask: Task<Void, Never>?
    private var isConfigured = false

    // MARK: Configuration

    func configure(animes: [Anime], enabledExtensions: [InstalledExtension]) {
        guard !isConfigured else { return }
        isConfigured = true
        entries = animes.map { anime in
            MigrateEntry(
                anime: anime,
                selected: true,
                status: .idle,
                sourceProgress: [],
                candidates: [],
                selectedCandidateId: nil,
                errorMessage: nil,
                migratedTitle: nil
            )
        }
        let available = enabledExtensions.map(\.id)
        if animes.count == 1, let sourceId = animes.first?.sourceId {
            let withoutOrigin = available.filter { $0 != sourceId }
            selectedSourceIds = Set(withoutOrigin.isEmpty ? available : withoutOrigin)
        } else {
            selectedSourceIds = Set(available)
        }
    }

    func setSource(_ sourceId: String, selected: Bool) {
        guard !isSearching, !isMigrating else { return }
        if selected {
            selectedSourceIds.insert(sourceId)
        } else {
            selectedSourceIds.remove(sourceId)
        }
    }

    func setAllSources(_ ids: [String], selected: Bool) {
        guard !isSearching, !isMigrating else { return }
        if selected {
            selectedSourceIds.formUnion(ids)
        } else {
            selectedSourceIds.subtract(ids)
        }
    }

    func toggleEntrySelection(_ entryId: String) {
        guard !isMigrating else { return }
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        let status = entries[index].status
        guard status != .migrating, status != .migrated else { return }
        entries[index].selected.toggle()
    }

    func setAllEntriesSelected(_ selected: Bool) {
        guard !isMigrating else { return }
        for index in entries.indices {
            let status = entries[index].status
            guard entries[index].selectedCandidateId != nil, status != .migrating, status != .migrated else { continue }
            entries[index].selected = selected
        }
    }

    func selectCandidate(entryId: String, candidateId: String) {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        guard entries[index].candidates.contains(where: { $0.id == candidateId }) else { return }
        entries[index].selectedCandidateId = candidateId
        if entries[index].status != .migrated, entries[index].status != .migrating {
            entries[index].status = .matched
            entries[index].selected = true
            entries[index].errorMessage = nil
        }
        TachiHaptics.selection()
    }

    func addManualCandidate(entryId: String, candidate: MigrateCandidate) {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        if let existing = entries[index].candidates.firstIndex(where: { $0.id == candidate.id }) {
            entries[index].candidates[existing] = candidate
        } else {
            entries[index].candidates.append(candidate)
        }
        entries[index].candidates.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.id < rhs.id
        }
        entries[index].selectedCandidateId = candidate.id
        entries[index].status = .matched
        entries[index].selected = true
        entries[index].errorMessage = nil
    }

    func resetResults() {
        guard !isSearching, !isMigrating else { return }
        summary = nil
        failureMessages = []
        notice = nil
    }

    // MARK: Search

    func startSearch(using env: AppEnvironment) {
        let targets = env.extensions.enabledExtensions.filter { selectedSourceIds.contains($0.id) }
        guard !targets.isEmpty, !entries.isEmpty, !isSearching, !isMigrating else {
            notice = "Sélectionnez au moins une source cible et un animé."
            return
        }
        searchTask?.cancel()
        isSearching = true
        searchProgress = 0
        summary = nil
        failureMessages = []
        notice = nil
        for index in entries.indices {
            if entries[index].selected {
                entries[index].status = .searching
                entries[index].candidates = []
                entries[index].selectedCandidateId = nil
                entries[index].errorMessage = nil
                entries[index].migratedTitle = nil
                entries[index].sourceProgress = targets.map {
                    MigrateSourceProgress(sourceId: $0.id, sourceName: $0.name, state: .waiting)
                }
            } else {
                entries[index].status = .idle
                entries[index].candidates = []
                entries[index].selectedCandidateId = nil
                entries[index].errorMessage = nil
                entries[index].migratedTitle = nil
                entries[index].sourceProgress = []
            }
        }
        let snapshots = entries.filter(\.selected).map(\.anime)
        guard !snapshots.isEmpty else {
            isSearching = false
            return
        }
        let totalEntries = snapshots.count
        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for (offset, anime) in snapshots.enumerated() {
                if Task.isCancelled { break }
                let results = await self.searchSources(for: anime, targets: targets, using: env)
                self.applySearchResults(entryId: anime.id, results: results)
                self.searchProgress = Double(offset + 1) / Double(max(totalEntries, 1))
            }
            if Task.isCancelled {
                for index in self.entries.indices where self.entries[index].status == .searching {
                    self.entries[index].status = .idle
                    self.entries[index].sourceProgress = []
                }
            }
            self.isSearching = false
            self.searchTask = nil
        }
    }

    func cancelSearch() {
        searchTask?.cancel()
    }

    private func searchSources(
        for anime: Anime,
        targets: [InstalledExtension],
        using env: AppEnvironment
    ) async -> [MigrateSourceResult] {
        await withTaskGroup(of: MigrateSourceResult.self) { group in
            for source in targets {
                group.addTask { @MainActor [weak self] in
                    guard let self else {
                        return MigrateSourceResult(
                            sourceId: source.id,
                            sourceName: source.name,
                            candidates: [],
                            errorMessage: nil
                        )
                    }
                    self.markSource(entryId: anime.id, sourceId: source.id, state: .searching)
                    do {
                        let page = try await env.extensions.search(
                            extensionId: source.id,
                            query: anime.title,
                            filters: [:],
                            page: 1
                        )
                        let candidates = page.anime.map { item -> MigrateCandidate in
                            var result = item
                            if result.sourceId.isEmpty { result.sourceId = source.id }
                            return MigrateCandidate(
                                sourceId: source.id,
                                sourceName: source.name,
                                anime: result,
                                score: TitleMatcher.similarity(anime, result)
                            )
                        }.sorted { $0.score > $1.score }
                        self.markSource(entryId: anime.id, sourceId: source.id, state: .done)
                        return MigrateSourceResult(
                            sourceId: source.id,
                            sourceName: source.name,
                            candidates: Array(candidates.prefix(4)),
                            errorMessage: nil
                        )
                    } catch {
                        self.markSource(entryId: anime.id, sourceId: source.id, state: .failed)
                        return MigrateSourceResult(
                            sourceId: source.id,
                            sourceName: source.name,
                            candidates: [],
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }
            var collected: [MigrateSourceResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
    }

    private func markSource(entryId: String, sourceId: String, state: MigrateSourceState) {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        guard let sourceIndex = entries[index].sourceProgress.firstIndex(where: { $0.sourceId == sourceId }) else { return }
        entries[index].sourceProgress[sourceIndex].state = state
    }

    private func applySearchResults(entryId: String, results: [MigrateSourceResult]) {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        let order = entries[index].sourceProgress.map(\.sourceId)
        let sortedResults = results.sorted { lhs, rhs in
            let left = order.firstIndex(of: lhs.sourceId) ?? Int.max
            let right = order.firstIndex(of: rhs.sourceId) ?? Int.max
            return left < right
        }
        var candidates: [MigrateCandidate] = []
        var messages: [String] = []
        for result in sortedResults {
            candidates.append(contentsOf: result.candidates)
            if let message = result.errorMessage, !message.isEmpty {
                messages.append("\(result.sourceName) : \(message)")
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.sourceName.localizedCaseInsensitiveCompare(rhs.sourceName) == .orderedAscending
        }
        entries[index].candidates = candidates
        entries[index].errorMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
        if let best = candidates.first {
            entries[index].selectedCandidateId = best.id
            if best.score >= 0.5 {
                entries[index].status = .matched
                entries[index].selected = true
            } else {
                entries[index].status = .unmatched
                entries[index].selected = false
            }
        } else {
            entries[index].selectedCandidateId = nil
            entries[index].status = .unmatched
            entries[index].selected = false
        }
    }

    // MARK: Migration

    func migrateSelection(options: MigrationOptions, using env: AppEnvironment) {
        guard !isMigrating, !isSearching else { return }
        let targetIndices = entries.indices.filter { entries[$0].isEligibleForMigration }
        guard !targetIndices.isEmpty else { return }
        migrateTask?.cancel()
        isMigrating = true
        migrationProgress = 0
        summary = nil
        failureMessages = []
        notice = nil
        migrateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var migrated = 0
            var skipped = 0
            var failed = 0
            let total = Double(max(targetIndices.count, 1))
            for (offset, index) in targetIndices.enumerated() {
                if Task.isCancelled {
                    skipped += targetIndices.count - offset
                    break
                }
                let entry = self.entries[index]
                guard let candidate = entry.selectedCandidate else {
                    skipped += 1
                    continue
                }
                self.entries[index].status = .migrating
                let dto = Self.makeDTO(from: candidate.anime)
                do {
                    let migratedAnime = try await env.library.migrateAnime(
                        entry.anime,
                        to: dto,
                        targetSourceId: candidate.sourceId,
                        options: options
                    )
                    self.entries[index].status = .migrated
                    self.entries[index].migratedTitle = migratedAnime.title
                    self.entries[index].selected = false
                    migrated += 1
                } catch {
                    self.entries[index].status = .failed(error.localizedDescription)
                    self.failureMessages.append("\(entry.anime.title) : \(error.localizedDescription)")
                    failed += 1
                }
                self.migrationProgress = Double(offset + 1) / total
            }
            var result = MigrationSummary()
            result.migrated = migrated
            result.skipped = skipped
            result.failed = failed
            self.summary = result
            self.isMigrating = false
            self.migrateTask = nil
            env.downloads.load()
            env.trackers.refreshLinks()
            if migrated > 0 {
                TachiHaptics.success()
            } else if failed > 0 {
                TachiHaptics.warning()
            }
        }
    }

    func cancelMigration() {
        migrateTask?.cancel()
    }

    static func makeDTO(from result: Anime) -> AnimeDTO {
        AnimeDTO(
            url: result.url,
            title: result.title,
            thumbnail: result.thumbnail,
            banner: result.banner,
            description: result.description,
            genres: result.genres,
            status: result.status,
            studio: result.studio,
            year: result.year,
            alternativeTitles: result.alternativeTitles,
            malId: result.malId,
            anilistId: result.anilistId
        )
    }
}
