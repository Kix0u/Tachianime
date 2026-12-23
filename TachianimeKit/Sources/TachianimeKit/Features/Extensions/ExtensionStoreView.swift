import Foundation
import SwiftUI

/// Compatibility entry point for the extensions screen. The Explorer tab now hosts the full
/// Extensions tab (repositories, updates, installed and available extensions).
struct ExtensionStoreView: View {
    var body: some View {
        ExtensionsTabView()
            .navigationTitle("Extensions")
            .navigationBarTitleDisplayMode(.inline)
    }
}
