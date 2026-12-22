import Foundation

/// Describes what the player should play. Used by every screen that can start playback.
struct PlaybackRequest: Identifiable, Hashable, Sendable {
    var anime: Anime
    var episode: Episode
    var playlist: [Episode]

    var id: String { episode.id }

    init(anime: Anime, episode: Episode, playlist: [Episode] = []) {
        self.anime = anime
        self.episode = episode
        self.playlist = playlist.isEmpty ? [episode] : playlist
    }
}

/// One selectable skip interval (opening, ending, recap) returned by the skip-times service.
struct SkipInterval: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case opening = "op"
        case ending = "ed"
        case mixedOpening = "mixed-op"
        case mixedEnding = "mixed-ed"
        case recap = "recap"

        var title: String {
            switch self {
            case .opening, .mixedOpening: return "Passer l'intro"
            case .ending, .mixedEnding: return "Passer l'outro"
            case .recap: return "Passer le résumé"
            }
        }

        var shortTitle: String {
            switch self {
            case .opening, .mixedOpening: return "Intro"
            case .ending, .mixedEnding: return "Outro"
            case .recap: return "Résumé"
            }
        }

        var isIntro: Bool {
            self == .opening || self == .mixedOpening
        }

        var isOutro: Bool {
            self == .ending || self == .mixedEnding
        }
    }

    var id: String
    var kind: Kind
    var startTime: TimeInterval
    var endTime: TimeInterval

    var duration: TimeInterval { max(0, endTime - startTime) }
}
