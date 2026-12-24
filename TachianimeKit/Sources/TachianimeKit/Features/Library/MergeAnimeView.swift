import SwiftUI

/// Navigation entry point kept for existing call sites. The full merge screen lives in
/// `Features/MergeMigrate/MergeAnimeScreen.swift`.
struct MergeAnimeView: View {
    let primary: Anime

    init(primary: Anime) {
        self.primary = primary
    }

    var body: some View {
        MergeAnimeScreen(primary: primary)
    }
}
