import SwiftUI

/// Compatibility entry point used by the anime detail screen. The tracking UI lives in
/// `Features/AnimeDetail/TrackSheet.swift` and `TrackSearchDialog.swift`.
struct TrackingSheetView: View {
    let anime: Anime

    init(anime: Anime) {
        self.anime = anime
    }

    var body: some View {
        TrackSheet(anime: anime)
    }
}
