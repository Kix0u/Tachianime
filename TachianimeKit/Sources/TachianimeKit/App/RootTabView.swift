import SwiftUI

private enum AppTab: Hashable {
    case library
    case browse
    case feed
    case downloads
    case settings
}

/// Five-tab shell. The system renders the Liquid Glass tab bar on iOS 26 and the
/// standard tab bar on iOS 17–25.
struct RootTabView: View {
    @State private var selection: AppTab = .library

    var body: some View {
        if #available(iOS 26.0, *) {
            tabs
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            NavigationStack {
                LibraryView()
            }
            .tabItem {
                Label("Bibliothèque", systemImage: "books.vertical.fill")
            }
            .tag(AppTab.library)

            NavigationStack {
                BrowseHomeView()
            }
            .tabItem {
                Label("Explorer", systemImage: "safari.fill")
            }
            .tag(AppTab.browse)

            NavigationStack {
                FeedView()
            }
            .tabItem {
                Label("Feed", systemImage: "dot.radiowaves.left.and.right")
            }
            .tag(AppTab.feed)

            NavigationStack {
                DownloadsView()
            }
            .tabItem {
                Label("Téléchargements", systemImage: "arrow.down.circle.fill")
            }
            .tag(AppTab.downloads)

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("Réglages", systemImage: "gearshape.fill")
            }
            .tag(AppTab.settings)
        }
    }
}
