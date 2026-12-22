import Foundation

/// A proposed correspondence between a library entry and an entry of another source during mass migration.
struct MigrationCandidate: Identifiable, Hashable, Sendable {
    var anime: Anime
    var targetSourceId: String
    var target: AnimeDTO?
    var confidence: Double
    var note: String
    var selected: Bool

    var id: String { anime.id }

    init(
        anime: Anime,
        targetSourceId: String,
        target: AnimeDTO? = nil,
        confidence: Double = 0,
        note: String = "",
        selected: Bool = true
    ) {
        self.anime = anime
        self.targetSourceId = targetSourceId
        self.target = target
        self.confidence = confidence
        self.note = note
        self.selected = selected
    }
}

struct MigrationSummary: Sendable {
    var migrated: Int = 0
    var skipped: Int = 0
    var failed: Int = 0

    var total: Int { migrated + skipped + failed }
}

/// A lightweight, value-typed description of a merge operation shown to the user.
struct MergePreview: Identifiable, Hashable, Sendable {
    var id: String { primary.id }
    var primary: Anime
    var secondaries: [Anime]
    var totalEpisodes: Int
}
