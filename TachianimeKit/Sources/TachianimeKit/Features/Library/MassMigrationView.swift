import Foundation
import SwiftUI

/// Entry point kept for existing navigation. Without an explicit selection, migrates every anime
/// of the library through `MigrateAnimeScreen`.
struct MassMigrationView: View {
    @EnvironmentObject private var env: AppEnvironment
    private let animes: [Anime]?

    init(animes: [Anime]? = nil) {
        self.animes = animes
    }

    var body: some View {
        MigrateAnimeScreen(animes: animes ?? env.library.entries.map(\.anime))
    }
}
