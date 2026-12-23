import SwiftUI

/// Catalogue of one source. Thin alias kept for existing navigation entry points; the full
/// implementation lives in `Features/Browse/BrowseSourceScreen.swift`.
struct ExtensionBrowseView: View {
    let extensionId: String
    let initialMode: ExtensionBrowseMode

    init(extensionId: String, initialMode: ExtensionBrowseMode = .popular) {
        self.extensionId = extensionId
        self.initialMode = initialMode
    }

    var body: some View {
        BrowseSourceScreen(extensionId: extensionId, initialMode: initialMode)
    }
}
