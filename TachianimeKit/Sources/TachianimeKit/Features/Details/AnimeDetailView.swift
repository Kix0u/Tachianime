import SwiftUI

/// Entry point kept for every navigation route that opens an anime detail screen.
/// The full implementation lives in `Features/AnimeDetail/AnimeDetailScreen.swift`.
struct AnimeDetailView: View {
    private let anime: Anime

    init(anime: Anime) {
        self.anime = anime
    }

    var body: some View {
        AnimeDetailScreen(anime: anime)
    }
}
