import SwiftUI

/// Aggregated latest releases and saved searches across every enabled source. Thin alias kept
/// for existing navigation entry points; the full implementation lives in
/// `Features/Browse/FeedScreen.swift`.
struct FeedView: View {
    var body: some View {
        FeedScreen()
    }
}
