import SwiftUI

private enum AppTab: Hashable {
    case library
    case updates
    case history
    case browse
    case more
}

/// Destinations pushed from the "Mises à jour" tab without a value-based link.
enum UpdatesRoute: Hashable {
    case downloads
}

/// Destinations pushed from the "Explorer" tab on reselection.
enum BrowseRoute: Hashable {
    case globalSearch
}

/// Destinations pushed from the "Plus" tab.
enum MoreRoute: Hashable {
    case downloads
    case categories
    case statistics
    case backup
    case trackers
    case history
    case settings
    case playerSettings
    case about
}

/// Five-tab shell matching the reference navigation order:
/// Bibliothèque, Mises à jour, Historique, Explorer, Plus.
/// The system renders the Liquid Glass tab bar on iOS 26; on iOS 17–25 the tab bar
/// uses an `.ultraThinMaterial` background and the shared surfaces fall back to materials.
struct RootTabView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var selection: AppTab = .library
    @State private var updatesPath = NavigationPath()
    @State private var browsePath = NavigationPath()
    @State private var morePath = NavigationPath()

    var body: some View {
        if #available(iOS 26.0, *) {
            tabs
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: tabSelection) {
            NavigationStack {
                tabRoot { LibraryView() }
            }
            .tabItem {
                Label("Bibliothèque", systemImage: "books.vertical.fill")
            }
            .tag(AppTab.library)

            NavigationStack(path: $updatesPath) {
                tabRoot { UpdatesView() }
                    .navigationDestination(for: UpdatesRoute.self) { route in
                        switch route {
                        case .downloads:
                            DownloadQueueScreen()
                        }
                    }
            }
            .tabItem {
                Label("Mises à jour", systemImage: "sparkles")
            }
            .tag(AppTab.updates)

            NavigationStack {
                tabRoot { HistoryView() }
            }
            .tabItem {
                Label("Historique", systemImage: "clock.arrow.circlepath")
            }
            .tag(AppTab.history)

            NavigationStack(path: $browsePath) {
                tabRoot { BrowseHomeView() }
                    .navigationDestination(for: BrowseRoute.self) { route in
                        switch route {
                        case .globalSearch:
                            GlobalSearchView()
                        }
                    }
            }
            .tabItem {
                Label("Explorer", systemImage: "safari.fill")
            }
            .tag(AppTab.browse)

            NavigationStack(path: $morePath) {
                tabRoot { MoreView() }
                    .navigationDestination(for: MoreRoute.self) { route in
                        moreDestination(route)
                    }
            }
            .tabItem {
                Label("Plus", systemImage: "ellipsis.circle.fill")
            }
            .badge(downloadBadgeCount)
            .tag(AppTab.more)
        }
    }

    /// Number of queued, downloading or paused items shown as the download badge.
    private var downloadBadgeCount: Int {
        env.downloads.items.filter { $0.status == .queued || $0.status == .downloading || $0.status == .paused }.count
    }

    /// Tracks the selected tab and triggers the reference reselect actions on a second tap.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { selection },
            set: { tab in
                if tab == selection {
                    reselect(tab)
                } else {
                    selection = tab
                }
            }
        )
    }

    private func reselect(_ tab: AppTab) {
        switch tab {
        case .updates:
            updatesPath = NavigationPath()
            updatesPath.append(UpdatesRoute.downloads)
        case .browse:
            browsePath = NavigationPath()
            browsePath.append(BrowseRoute.globalSearch)
        case .more:
            morePath = NavigationPath()
            morePath.append(MoreRoute.settings)
        case .library, .history:
            break
        }
    }

    @ViewBuilder
    private func tabRoot<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(iOS 26.0, *) {
            content()
        } else {
            content()
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
        }
    }

    @ViewBuilder
    private func moreDestination(_ route: MoreRoute) -> some View {
        switch route {
        case .downloads:
            DownloadQueueScreen()
        case .categories:
            CategoryManagementView()
        case .statistics:
            StatisticsView()
        case .backup:
            BackupView()
        case .trackers:
            TrackerSettingsView()
        case .history:
            HistoryView()
        case .settings:
            SettingsView()
        case .playerSettings:
            SettingsPlayerScreen()
        case .about:
            AboutScreen()
        }
    }
}
