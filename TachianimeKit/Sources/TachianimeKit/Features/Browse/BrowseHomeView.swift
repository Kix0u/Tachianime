import Foundation
import SwiftUI

/// Explorer tab root: installed sources, global search entry and store shortcut.
struct BrowseHomeView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6BrowseHomeContent(extensions: env.extensions, settings: env.settings)
    }
}

private struct S6BrowseHomeContent: View {
    @ObservedObject var extensions: ExtensionManager
    @ObservedObject var settings: AppSettings
    @EnvironmentObject private var env: AppEnvironment
    @State private var isRefreshing = false

    init(extensions: ExtensionManager, settings: AppSettings) {
        self.extensions = extensions
        self.settings = settings
    }

    private var visibleExtensions: [InstalledExtension] {
        extensions.installed
            .filter { !($0.nsfw && settings.nsfwHidden) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var hiddenNSFWCount: Int {
        guard settings.nsfwHidden else { return 0 }
        return extensions.installed.filter { $0.nsfw }.count
    }

    private var enabledCount: Int {
        visibleExtensions.filter { $0.enabled }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NavigationLink {
                    GlobalSearchView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Color.accentColor)
                        Text("Rechercher dans toutes les sources")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .glassSurface(cornerRadius: 16)
                }
                .buttonStyle(.plain)

                if visibleExtensions.isEmpty {
                    VStack(spacing: 16) {
                        AppEmptyState(
                            title: "Aucune source disponible",
                            message: "Installez une extension depuis la boutique pour découvrir des animés. Les extensions de démonstration s'installent automatiquement au premier lancement.",
                            systemImage: "puzzlepiece.extension"
                        )
                        NavigationLink {
                            ExtensionStoreView()
                        } label: {
                            Label("Ouvrir la boutique d'extensions", systemImage: "bag.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                } else {
                    SectionHeader(
                        title: "Sources",
                        subtitle: "\(enabledCount) active(s) sur \(visibleExtensions.count) installée(s)"
                    )

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 154), spacing: 14)], alignment: .leading, spacing: 14) {
                        ForEach(visibleExtensions) { ext in
                            if ext.enabled {
                                NavigationLink {
                                    ExtensionBrowseView(extensionId: ext.id)
                                } label: {
                                    S6ExtensionSourceCard(ext: ext)
                                }
                                .buttonStyle(.plain)
                            } else {
                                S6ExtensionSourceCard(ext: ext)
                                    .opacity(0.62)
                            }
                        }
                    }

                    if let lastError = extensions.lastError, !lastError.isEmpty {
                        S6InlineMessage(
                            text: lastError,
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    }

                    if visibleExtensions.contains(where: { !$0.enabled }) {
                        S6InlineMessage(
                            text: "Les extensions désactivées peuvent être réactivées dans la boutique d'extensions.",
                            systemImage: "info.circle.fill",
                            tint: .orange
                        )
                    }
                }

                if hiddenNSFWCount > 0 {
                    S6InlineMessage(
                        text: "\(hiddenNSFWCount) extension(s) réservée(s) aux adultes sont masquées. Modifiez ce réglage dans l'onglet Réglages.",
                        systemImage: "eye.slash.fill",
                        tint: .pink
                    )
                }

                if extensions.installed.isEmpty && extensions.repositories.isEmpty {
                    S6InlineMessage(
                        text: "Le dépôt de démonstration est en cours de préparation. Tirez vers le bas pour actualiser.",
                        systemImage: "arrow.clockwise",
                        tint: .blue
                    )
                }
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Explorer")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ExtensionStoreView()
                } label: {
                    Label("Extensions", systemImage: "puzzlepiece.extension")
                }
            }
        }
        .refreshable {
            await reloadSources()
        }
        .task {
            if extensions.installed.isEmpty {
                await env.bootstrap()
            }
        }
    }

    @MainActor
    private func reloadSources() async {
        isRefreshing = true
        await extensions.refreshAllRepositories()
        extensions.reload()
        isRefreshing = false
    }
}

private struct S6ExtensionSourceCard: View {
    let ext: InstalledExtension

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    S6ExtensionIcon(name: ext.name, iconURL: ext.icon.flatMap { URL(string: $0) }, size: 42)
                    Spacer(minLength: 4)
                    if ext.isDalvik {
                        PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                    }
                    if ext.nsfw {
                        PillBadge(text: "18+", tint: .pink)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(ext.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    PillBadge(text: ext.lang.uppercased(), systemImage: "globe")
                    if !ext.enabled {
                        PillBadge(text: "Désactivée", systemImage: "pause.circle.fill", tint: .orange)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summaryText: String {
        if let summary = ext.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        return "Source d'animés · v\(ext.version)"
    }
}
