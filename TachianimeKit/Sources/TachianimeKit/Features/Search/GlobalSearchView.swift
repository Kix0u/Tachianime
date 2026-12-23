import SwiftUI

/// Searches every enabled extension at once and groups results by source. Thin alias kept for
/// existing navigation entry points; the full implementation lives in
/// `Features/Browse/GlobalSearchScreen.swift`.
struct GlobalSearchView: View {
    private let initialQuery: String?
    private let initialGenre: String?

    init(initialQuery: String? = nil, initialGenre: String? = nil) {
        self.initialQuery = initialQuery
        self.initialGenre = initialGenre
    }

    var body: some View {
        GlobalSearchScreen(initialQuery: initialQuery, initialGenre: initialGenre)
    }
}
