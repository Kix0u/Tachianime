import Combine
import Foundation
import SwiftUI

private struct SourcesTabEntry: Identifiable, Hashable {
    let extensionId: String
    let extensionName: String
    let extensionIcon: String?
    let sourceId: String
    let name: String
    let lang: String
    let baseUrl: String?
    let nsfw: Bool

    var id: String { BrowsePreferences.sourceKey(extensionId: extensionId, sourceId: sourceId) }
}

private struct SourcesTabLanguageGroup: Identifiable {
    let language: String
    let entries: [SourcesTabEntry]

    var id: String { language }
}

/// Sources tab: pinned sources on top, language sections, quick "Derniers" access,
/// per-language filter sheet and a shortcut to the global search.
struct SourcesTabView: View {
    @EnvironmentObject private var env: AppEnvironment
    let onOpenExtensions: () -> Void

    @State private var searchText = ""
    @State private var showLanguageFilter = false
    @State private var detailsExtensionId: String?
    @State private var pinned: Set<String> = []
    @State private var disabledSources: Set<String> = []
    @State private var enabledLanguages: Set<String>?
    @State private var latestCapable: [String: Bool] = [:]
    @State private var didLoadPreferences = false

    init(onOpenExtensions: @escaping () -> Void = {}) {
        self.onOpenExtensions = onOpenExtensions
    }

    private var manager: ExtensionManager { env.extensions }
    private var settings: AppSettings { env.settings }

    // MARK: - Data

    private var extensionsSignature: String {
        manager.installed
            .map { "\($0.id)@\($0.version)#\($0.enabled ? "1" : "0")" }
            .sorted()
            .joined(separator: ",")
    }

    private var allEntries: [SourcesTabEntry] {
        var result: [SourcesTabEntry] = []
        for ext in manager.installed where ext.enabled {
            if settings.nsfwHidden && ext.nsfw { continue }
            let sources: [RepositorySource]
            if ext.sources.isEmpty {
                sources = [RepositorySource(id: ext.id, name: ext.name, lang: ext.lang, baseUrl: nil)]
            } else {
                sources = ext.sources
            }
            for source in sources {
                let sourceId = source.id.isEmpty ? ext.id : source.id
                let key = BrowsePreferences.sourceKey(extensionId: ext.id, sourceId: sourceId)
                if disabledSources.contains(key) { continue }
                let language = BrowseTabSupport.normalizedLanguage(source.lang ?? ext.lang)
                result.append(
                    SourcesTabEntry(
                        extensionId: ext.id,
                        extensionName: ext.name,
                        extensionIcon: ext.icon,
                        sourceId: sourceId,
                        name: source.name.isEmpty ? ext.name : source.name,
                        lang: language,
                        baseUrl: source.baseUrl,
                        nsfw: ext.nsfw
                    )
                )
            }
        }
        return result
    }

    private var filteredEntries: [SourcesTabEntry] {
        allEntries.filter { entry in
            if let enabledLanguages, !enabledLanguages.contains(entry.lang) {
                return false
            }
            return BrowseTabSupport.matches(searchText, in: [entry.name, entry.extensionName, entry.lang])
        }
    }

    private var pinnedEntries: [SourcesTabEntry] {
        filteredEntries
            .filter { pinned.contains($0.id) }
            .sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    private var languageGroups: [SourcesTabLanguageGroup] {
        let unpinned = filteredEntries.filter { !pinned.contains($0.id) }
        let grouped = Dictionary(grouping: unpinned, by: \.lang)
        return grouped
            .map { language, entries in
                SourcesTabLanguageGroup(
                    language: language,
                    entries: entries.sorted { lhs, rhs in
                        if lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedSame {
                            return lhs.extensionName.localizedCaseInsensitiveCompare(rhs.extensionName) == .orderedAscending
                        }
                        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                    }
                )
            }
            .sorted { lhs, rhs in
                BrowseTabSupport.languageTitle(lhs.language)
                    .localizedCaseInsensitiveCompare(BrowseTabSupport.languageTitle(rhs.language)) == .orderedAscending
            }
    }

    private var availableLanguages: [String] {
        var codes = Set<String>()
        for ext in manager.installed where ext.enabled {
            if settings.nsfwHidden && ext.nsfw { continue }
            let sources: [RepositorySource]
            if ext.sources.isEmpty {
                sources = [RepositorySource(id: ext.id, name: ext.name, lang: ext.lang, baseUrl: nil)]
            } else {
                sources = ext.sources
            }
            for source in sources {
                codes.insert(BrowseTabSupport.normalizedLanguage(source.lang ?? ext.lang))
            }
        }
        return BrowseTabSupport.sortedLanguages(codes)
    }

    private var hiddenNSFWCount: Int {
        guard settings.nsfwHidden else { return 0 }
        return manager.installed.filter { $0.enabled && $0.nsfw }.count
    }

    private var subtitle: String {
        let total = allEntries.count
        let visible = filteredEntries.count
        if total == 0 { return "Aucune source active" }
        if visible == total { return "\(total) source(s)" }
        return "\(visible) sur \(total) source(s)"
    }

    private var filterActionTitle: String {
        BrowseTabSupport.languageFilterLabel(enabledLanguages, total: availableLanguages.count)
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                searchBar

                SectionHeader(
                    title: "Sources",
                    subtitle: subtitle,
                    actionTitle: filterActionTitle,
                    action: { showLanguageFilter = true }
                )

                if allEntries.isEmpty {
                    emptyState
                } else if filteredEntries.isEmpty {
                    AppEmptyState(
                        title: "Aucune source",
                        message: "Aucune source ne correspond à la recherche ou aux langues activées.",
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                } else {
                    if !pinnedEntries.isEmpty {
                        sectionTitle("Épinglées", count: pinnedEntries.count, systemImage: "pin.fill")
                        LazyVStack(spacing: 10) {
                            ForEach(pinnedEntries) { entry in
                                sourceRow(entry)
                            }
                        }
                    }

                    ForEach(languageGroups) { group in
                        sectionTitle(
                            BrowseTabSupport.languageTitle(group.language),
                            count: group.entries.count,
                            systemImage: "globe"
                        )
                        LazyVStack(spacing: 10) {
                            ForEach(group.entries) { entry in
                                sourceRow(entry)
                            }
                        }
                    }
                }

                if let error = manager.lastError, !error.isEmpty {
                    S6InlineMessage(
                        text: error,
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .orange
                    )
                }

                if hiddenNSFWCount > 0 {
                    S6InlineMessage(
                        text: "\(hiddenNSFWCount) extension(s) réservée(s) aux adultes sont masquées. Modifiez le réglage « Contenu +18 » dans les réglages.",
                        systemImage: "eye.slash.fill",
                        tint: .pink
                    )
                }
            }
            .padding(16)
        }
        .onAppear {
            refreshPreferences()
            if !didLoadPreferences {
                didLoadPreferences = true
                if manager.installed.isEmpty {
                    Task { @MainActor in await manager.bootstrap() }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BrowsePreferences.didChangeNotification)) { _ in
            refreshPreferences()
        }
        .task(id: extensionsSignature) {
            await loadMetadata()
        }
        .sheet(isPresented: $showLanguageFilter) {
            BrowseLanguageFilterSheet(
                title: "Langues des sources",
                languages: availableLanguages,
                initialSelection: enabledLanguages
            ) { selection in
                BrowsePreferences.setEnabledSourceLanguages(selection)
                refreshPreferences()
            }
        }
        .navigationDestination(item: $detailsExtensionId) { id in
            ExtensionDetailsScreen(extensionId: id)
        }
    }

    // MARK: - Sections

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Rechercher une source", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Effacer la recherche"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 14)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            AppEmptyState(
                title: "Aucune source disponible",
                message: "Installez une extension APK depuis l'onglet Extensions pour retrouver ses sources ici. Aucun dépôt n'est pré-enregistré : ajoutez l'URL de votre dépôt index.min.json.",
                systemImage: "square.stack.3d.up.slash"
            )
            Button {
                onOpenExtensions()
            } label: {
                Label("Ouvrir l'onglet Extensions", systemImage: "puzzlepiece.extension.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func sectionTitle(_ title: String, count: Int, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.subheadline.weight(.bold))
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.07), in: Capsule())
            Spacer()
        }
        .padding(.top, 4)
    }

    private func sourceRow(_ entry: SourcesTabEntry) -> some View {
        let isPinned = pinned.contains(entry.id)
        return GlassCard(padding: 12, cornerRadius: 18) {
            HStack(spacing: 10) {
                NavigationLink {
                    BrowseSourceScreen(extensionId: entry.extensionId)
                } label: {
                    HStack(spacing: 12) {
                        S6ExtensionIcon(
                            name: entry.name,
                            iconURL: entry.extensionIcon.flatMap { URL(string: $0) },
                            size: 42
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(entry.extensionName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                PillBadge(
                                    text: BrowseTabSupport.languageShortLabel(entry.lang),
                                    systemImage: "globe",
                                    tint: .blue
                                )
                                if entry.nsfw {
                                    PillBadge(text: "18+", tint: .pink)
                                }
                                if latestCapable[entry.extensionId] == true {
                                    PillBadge(text: "Derniers", systemImage: "sparkles", tint: .orange)
                                }
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        togglePin(entry)
                    } label: {
                        Label(isPinned ? "Désépingler" : "Épingler", systemImage: isPinned ? "pin.slash" : "pin")
                    }
                    Button {
                        detailsExtensionId = entry.extensionId
                    } label: {
                        Label("Détails de l'extension", systemImage: "puzzlepiece.extension")
                    }
                    Button(role: .destructive) {
                        disableSource(entry)
                    } label: {
                        Label("Désactiver la source", systemImage: "eye.slash")
                    }
                }

                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        togglePin(entry)
                    } label: {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                            .frame(width: 32, height: 32)
                            .glassPill(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(isPinned ? "Désépingler" : "Épingler"))

                    if latestCapable[entry.extensionId] == true {
                        NavigationLink {
                            BrowseSourceScreen(extensionId: entry.extensionId, initialMode: .latest)
                        } label: {
                            Text("Derniers")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Derniers ajouts de \(entry.name)"))
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func refreshPreferences() {
        pinned = BrowsePreferences.pinnedSourceKeys()
        disabledSources = BrowsePreferences.stringSet(forKey: BrowsePreferences.Key.disabledSources)
        enabledLanguages = BrowsePreferences.enabledSourceLanguages()
    }

    private func togglePin(_ entry: SourcesTabEntry) {
        TachiHaptics.selection()
        BrowsePreferences.togglePinnedSource(extensionId: entry.extensionId, sourceId: entry.sourceId)
        refreshPreferences()
    }

    private func disableSource(_ entry: SourcesTabEntry) {
        BrowsePreferences.setSourceEnabled(extensionId: entry.extensionId, sourceId: entry.sourceId, enabled: false)
        refreshPreferences()
    }

    @MainActor
    private func loadMetadata() async {
        var result: [String: Bool] = [:]
        for ext in manager.installed where ext.enabled {
            if let meta = await manager.metadata(for: ext.id) {
                result[ext.id] = meta.supportsLatest
            }
        }
        latestCapable = result
    }
}
