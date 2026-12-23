import Foundation
import SwiftUI

/// Internal sections of the Explorer tab.
enum BrowseScreenTab: String, CaseIterable, Identifiable {
    case sources
    case feed
    case extensions
    case migration

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sources: return "Sources"
        case .feed: return "Flux"
        case .extensions: return "Extensions"
        case .migration: return "Migration"
        }
    }

    var systemImage: String {
        switch self {
        case .sources: return "square.stack.3d.up.fill"
        case .feed: return "dot.radiowaves.left.and.right"
        case .extensions: return "puzzlepiece.extension.fill"
        case .migration: return "arrow.triangle.swap"
        }
    }
}

/// Explorer screen: Sources, Feed, Extensions and Migration tabs with a global search entry.
struct BrowseScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var selection: BrowseScreenTab = .sources
    @State private var isRefreshing = false

    private var manager: ExtensionManager { env.extensions }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().opacity(0.4)
            Group {
                switch selection {
                case .sources:
                    SourcesTabView(onOpenExtensions: {
                        selection = .extensions
                    })
                case .feed:
                    FeedScreen()
                case .extensions:
                    ExtensionsTabView()
                case .migration:
                    MigrationSourcesTabView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(TachianimeBackground())
        .navigationTitle("Explorer")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    GlobalSearchScreen()
                } label: {
                    Label("Recherche globale", systemImage: "magnifyingglass")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { @MainActor in await refreshAll() }
                } label: {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Actualiser", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
            }
        }
    }

    // MARK: - Tab bar

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BrowseScreenTab.allCases) { tab in
                    tabButton(tab)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func tabButton(_ tab: BrowseScreenTab) -> some View {
        let isSelected = selection == tab
        return Button {
            selection = tab
            TachiHaptics.selection()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: tab.systemImage)
                    .font(.caption.weight(.semibold))
                Text(tab.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if tab == .extensions, !manager.availableUpdates.isEmpty {
                    Text("\(manager.availableUpdates.count)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassPill(interactive: true)
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.55) : Color.clear,
                    lineWidth: 1.2
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tab.title))
    }

    // MARK: - Refresh

    @MainActor
    private func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        if !manager.repositories.isEmpty {
            await manager.refreshAllRepositories()
        }
        manager.reload()
        env.library.reload()
        isRefreshing = false
    }
}
