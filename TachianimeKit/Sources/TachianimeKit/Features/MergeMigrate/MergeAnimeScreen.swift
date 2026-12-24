import Combine
import Foundation
import SwiftUI

/// Merge management screen: searches the same anime across installed extensions, links
/// several source entries into one unified entry stored in GRDB (`merged_animes`) and exposes
/// the per-source settings (info source, episode updates, downloads and priority).
struct MergeAnimeScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let primary: Anime

    @State private var primaryAnime: Anime
    @State private var references: [MergedReference] = []
    @State private var aggregatedEpisodes: [Episode] = []
    @State private var totalBeforeDedupe = 0

    @State private var searchQuery: String
    @State private var sourceGroups: [MergeSourceGroup] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchedSourceCount = 0
    @State private var linkingId: String?

    @State private var actionMessage: String?
    @State private var errorMessage: String?
    @State private var showError = false
    @State private var pendingRemoval: MergedReference?
    @State private var showAllEpisodes = false

    init(primary: Anime) {
        self.primary = primary
        _primaryAnime = State(initialValue: primary)
        _searchQuery = State(initialValue: primary.title)
    }

    // MARK: - Derived values

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var infoSourceName: String? {
        guard let flagged = references.first(where: { $0.isInfoSource }) else { return nil }
        return sourceName(flagged.anime.sourceId)
    }

    private var libraryCandidates: [MergeLibraryCandidate] {
        let linkedIds = Set([primary.id] + references.map(\.id))
        return env.library.entries
            .map(\.anime)
            .filter { $0.id != primary.id && $0.mergedInto == nil && !linkedIds.contains($0.id) }
            .map { candidate in
                MergeLibraryCandidate(
                    anime: candidate,
                    episodeCount: env.library.episodes(for: candidate, includeMerged: false).count,
                    similarity: TitleMatcher.similarity(primaryAnime, candidate)
                )
            }
            .sorted { lhs, rhs in
                if lhs.similarity != rhs.similarity { return lhs.similarity > rhs.similarity }
                return lhs.anime.title.localizedCaseInsensitiveCompare(rhs.anime.title) == .orderedAscending
            }
    }

    private var aggregatedSubtitle: String {
        guard !aggregatedEpisodes.isEmpty else {
            return "Aucun épisode enregistré pour le moment."
        }
        let singular = aggregatedEpisodes.count == 1
        var text = "\(aggregatedEpisodes.count) épisode\(singular ? "" : "s") unique\(singular ? "" : "s")"
        let removed = max(totalBeforeDedupe - aggregatedEpisodes.count, 0)
        if removed > 0 {
            text += " · \(totalBeforeDedupe) avant déduplication (\(removed) doublon\(removed > 1 ? "s" : "") supprimé\(removed > 1 ? "s" : ""))"
        } else {
            text += " sur \(references.count + 1) source\(references.count > 0 ? "s" : "")"
        }
        return text
    }

    private var aggregatedActionTitle: String? {
        guard aggregatedEpisodes.count > 10 else { return nil }
        return showAllEpisodes ? "Réduire" : "Tout afficher"
    }

    private var aggregatedAction: (() -> Void)? {
        guard aggregatedEpisodes.count > 10 else { return nil }
        return { showAllEpisodes.toggle() }
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                primaryCard
                if let actionMessage, !actionMessage.isEmpty {
                    noticeBanner(actionMessage)
                }
                searchSection
                if !libraryCandidates.isEmpty {
                    librarySection
                }
                mergedSourcesSection
                aggregatedSection
            }
            .padding(16)
            .padding(.bottom, 40)
        }
        .background(TachianimeBackground())
        .navigationTitle("Fusionner")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Terminé") {
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .task {
            refreshAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tachianimeLibraryDidChange)) { _ in
            refreshAll()
        }
        .alert("Erreur", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            "Retirer ce lien de fusion ?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { reference in
            Button("Retirer", role: .destructive) {
                removeReference(reference)
                pendingRemoval = nil
            }
            Button("Annuler", role: .cancel) {
                pendingRemoval = nil
            }
        } message: { reference in
            Text("« \(reference.anime.title) » (\(sourceName(reference.anime.sourceId))) sera retirée de la fusion.")
        }
    }

    // MARK: - Primary card

    private var primaryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("FICHE PRINCIPALE")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 12) {
                    RemoteImage(url: primaryAnime.coverURL)
                        .frame(width: 62, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(primaryAnime.title)
                            .font(.headline)
                            .lineLimit(3)
                        Label(sourceName(primaryAnime.sourceId), systemImage: "square.stack.3d.up")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            PillBadge(
                                text: primaryAnime.inLibrary ? "En bibliothèque" : "Hors bibliothèque",
                                systemImage: primaryAnime.inLibrary ? "checkmark.circle.fill" : "plus.circle",
                                tint: primaryAnime.inLibrary ? accent : Color.secondary
                            )
                            if let infoSourceName {
                                PillBadge(text: "Infos : \(infoSourceName)", systemImage: "info.circle.fill", tint: accent)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                if !references.isEmpty {
                    Text(linkedSummary)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
        }
    }

    private var linkedSummary: String {
        let sourceCount = references.count
        let episodeCount = aggregatedEpisodes.count
        return "\(sourceCount) source\(sourceCount > 1 ? "s" : "") liée\(sourceCount > 1 ? "s" : "") · \(episodeCount) épisode\(episodeCount > 1 ? "s" : "") agrégé\(episodeCount > 1 ? "s" : "")"
    }

    private func noticeBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(accent)
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                actionMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Masquer le message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 14)
    }

    // MARK: - Search

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Rechercher sur les autres sources",
                subtitle: "Reliez le même animé depuis plusieurs extensions installées en une seule fiche."
            )
            GlassCard(padding: 12, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Titre à rechercher", text: $searchQuery)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit {
                                Task { @MainActor in await runSearch() }
                            }
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Effacer la recherche")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        Task { @MainActor in await runSearch() }
                    } label: {
                        HStack(spacing: 8) {
                            if isSearching {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(isSearching ? "Recherche en cours…" : "Rechercher")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TachiProminentButtonStyle(tint: accent))
                    .disabled(isSearching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(isSearching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)

                    if isSearching {
                        Text("Interrogation de \(searchedSourceCount) source\(searchedSourceCount > 1 ? "s" : "")…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if hasSearched && !isSearching && sourceGroups.isEmpty {
                Text("Aucune correspondance trouvée sur les autres sources.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }

            ForEach(sourceGroups) { group in
                sourceGroupCard(group)
            }
        }
    }

    private func sourceGroupCard(_ group: MergeSourceGroup) -> some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                    Text(group.extensionName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !group.matches.isEmpty {
                        Text("\(group.matches.count) résultat\(group.matches.count > 1 ? "s" : "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = group.errorMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(group.matches) { match in
                    searchMatchRow(match, extensionId: group.extensionId)
                    if match.id != group.matches.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private func searchMatchRow(_ match: MergeSearchMatch, extensionId: String) -> some View {
        let percent = Int((match.similarity * 100).rounded())
        let isLinking = linkingId == match.anime.id
        return HStack(spacing: 10) {
            RemoteImage(url: match.anime.coverURL)
                .frame(width: 44, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(match.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    PillBadge(
                        text: "\(percent) %",
                        systemImage: "sparkles",
                        tint: match.similarity >= 0.6 ? accent : Color.secondary
                    )
                    if match.similarity >= 0.6 {
                        Text("Titre proche")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                }
                if let year = match.anime.year {
                    Text(String(year))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 4)
            linkButton(candidate: match.anime, isLinking: isLinking, accessibility: "Lier \(match.anime.title) depuis \(sourceName(extensionId))")
        }
    }

    private func linkButton(candidate: Anime, isLinking: Bool, accessibility: String) -> some View {
        Button {
            Task { @MainActor in await link(candidate) }
        } label: {
            if isLinking {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 54, height: 32)
            } else {
                Text("Lier")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(accent, in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .disabled(linkingId != nil)
        .opacity(linkingId != nil && !isLinking ? 0.5 : 1)
        .accessibilityLabel(accessibility)
    }

    // MARK: - Library entries

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Entrées de la bibliothèque",
                subtitle: "Fusionnez une fiche déjà présente dans votre bibliothèque."
            )
            GlassCard(padding: 12, cornerRadius: 18) {
                VStack(spacing: 10) {
                    ForEach(libraryCandidates) { candidate in
                        libraryCandidateRow(candidate)
                        if candidate.id != libraryCandidates.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func libraryCandidateRow(_ candidate: MergeLibraryCandidate) -> some View {
        let percent = Int((candidate.similarity * 100).rounded())
        let isLinking = linkingId == candidate.anime.id
        return HStack(spacing: 10) {
            RemoteImage(url: candidate.anime.coverURL)
                .frame(width: 44, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Text(sourceName(candidate.anime.sourceId))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("· \(candidate.episodeCount) ép.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                PillBadge(
                    text: "\(percent) %",
                    systemImage: "sparkles",
                    tint: candidate.similarity >= 0.6 ? accent : Color.secondary
                )
            }
            Spacer(minLength: 4)
            linkButton(
                candidate: candidate.anime,
                isLinking: isLinking,
                accessibility: "Lier \(candidate.anime.title) depuis la bibliothèque"
            )
        }
    }

    // MARK: - Merged sources

    private var mergedSourcesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Sources fusionnées",
                subtitle: references.isEmpty
                    ? "Aucune source liée pour le moment."
                    : "\(references.count + 1) sources · réorganisez la priorité et choisissez le rôle de chacune."
            )

            primarySourceRow

            if references.isEmpty {
                AppEmptyState(
                    title: "Aucune source fusionnée",
                    message: "Recherchez cet animé sur vos autres extensions ou choisissez une entrée de la bibliothèque pour créer une fiche unifiée.",
                    systemImage: "arrow.triangle.merge"
                )
            } else {
                ForEach(Array(references.enumerated()), id: \.element.id) { index, reference in
                    referenceCard(reference, index: index)
                }
            }
        }
    }

    private var primarySourceRow: some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            HStack(spacing: 10) {
                RemoteImage(url: primaryAnime.coverURL)
                    .frame(width: 40, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(primaryAnime.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        Text(sourceName(primaryAnime.sourceId))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        PillBadge(text: "Source principale", systemImage: "star.fill", tint: accent)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Source principale non supprimable")
            }
        }
    }

    private func referenceCard(_ reference: MergedReference, index: Int) -> some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    RemoteImage(url: reference.anime.coverURL)
                        .frame(width: 44, height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(reference.anime.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        HStack(spacing: 5) {
                            Text(sourceName(reference.anime.sourceId))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            PillBadge(text: "Priorité \(index + 1)", systemImage: "arrow.up.arrow.down", tint: accent)
                            if reference.isInfoSource {
                                PillBadge(text: "Infos", systemImage: "info.circle.fill", tint: accent)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Button {
                                moveReference(reference, by: -1)
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 28, height: 28)
                                    .glassPill(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(index == 0)
                            .opacity(index == 0 ? 0.4 : 1)
                            .accessibilityLabel("Monter la priorité de \(sourceName(reference.anime.sourceId))")

                            Button {
                                moveReference(reference, by: 1)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 28, height: 28)
                                    .glassPill(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(index == references.count - 1)
                            .opacity(index == references.count - 1 ? 0.4 : 1)
                            .accessibilityLabel("Baisser la priorité de \(sourceName(reference.anime.sourceId))")
                        }
                        Button(role: .destructive) {
                            pendingRemoval = reference
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                                .frame(width: 28, height: 28)
                                .glassPill(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Retirer le lien de fusion avec \(sourceName(reference.anime.sourceId))")
                    }
                }

                Divider()

                VStack(spacing: 4) {
                    Toggle(isOn: infoBinding(reference)) {
                        Label("Utiliser les infos de cette source", systemImage: "info.circle")
                            .font(.footnote.weight(.medium))
                    }
                    .tint(accent)

                    Toggle(isOn: updatesBinding(reference)) {
                        Label("Récupérer les mises à jour d'épisodes", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote.weight(.medium))
                    }
                    .tint(accent)

                    Toggle(isOn: downloadsBinding(reference)) {
                        Label("Télécharger les épisodes", systemImage: "arrow.down.circle")
                            .font(.footnote.weight(.medium))
                    }
                    .tint(accent)
                }
            }
        }
    }

    // MARK: - Aggregated episodes

    private var aggregatedSection: some View {
        let visible = showAllEpisodes ? aggregatedEpisodes : Array(aggregatedEpisodes.prefix(10))
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Épisodes agrégés",
                subtitle: aggregatedSubtitle,
                actionTitle: aggregatedActionTitle,
                action: aggregatedAction
            )
            GlassCard(padding: 12, cornerRadius: 18) {
                if visible.isEmpty {
                    Text("Les épisodes des sources liées apparaîtront ici dès qu'ils seront récupérés.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 8) {
                        ForEach(visible) { episode in
                            aggregatedEpisodeRow(episode)
                            if episode.id != visible.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func aggregatedEpisodeRow(_ episode: Episode) -> some View {
        let trimmedTitle = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = trimmedTitle.isEmpty ? episode.episodeLabel : trimmedTitle
        return HStack(spacing: 10) {
            Text(episode.displayNumber)
                .font(.caption.weight(.bold))
                .foregroundStyle(accent)
                .frame(minWidth: 34)
                .padding(.vertical, 5)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(episode.seen ? Color.secondary : Color.primary)
                Text(sourceName(episode.sourceId))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                if episode.bookmark {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(accent)
                        .accessibilityLabel("En signet")
                }
                if episode.downloaded {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .accessibilityLabel("Téléchargé")
                }
                if episode.seen {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Vu")
                }
            }
        }
    }

    // MARK: - Toggle bindings

    private func infoBinding(_ reference: MergedReference) -> Binding<Bool> {
        Binding(
            get: { references.first(where: { $0.id == reference.id })?.isInfoSource ?? false },
            set: { newValue in updateReference(reference, info: newValue) }
        )
    }

    private func updatesBinding(_ reference: MergedReference) -> Binding<Bool> {
        Binding(
            get: { references.first(where: { $0.id == reference.id })?.getEpisodeUpdates ?? true },
            set: { newValue in updateReference(reference, updates: newValue) }
        )
    }

    private func downloadsBinding(_ reference: MergedReference) -> Binding<Bool> {
        Binding(
            get: { references.first(where: { $0.id == reference.id })?.downloadEpisodes ?? false },
            set: { newValue in updateReference(reference, downloads: newValue) }
        )
    }

    // MARK: - Actions

    @MainActor
    private func refreshAll() {
        primaryAnime = env.library.anime(id: primary.id) ?? primary
        references = env.library.mergedReferences(for: primary.id)
        aggregatedEpisodes = env.library.mergedEpisodes(for: primaryAnime)
        let ownCount = env.library.episodes(for: primaryAnime, includeMerged: false).count
        let linkedCount = references.filter(\.getEpisodeUpdates).reduce(0) { partial, reference in
            partial + env.library.episodes(for: reference.anime, includeMerged: false).count
        }
        totalBeforeDedupe = ownCount + linkedCount
    }

    @MainActor
    private func runSearch() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            sourceGroups = []
            hasSearched = false
            return
        }
        refreshAll()
        actionMessage = nil
        isSearching = true
        hasSearched = true
        sourceGroups = []

        let linkedIds = Set([primary.id] + references.map(\.id))
        let excludedSources = Set([primaryAnime.sourceId] + references.map(\.anime.sourceId))
        let targets = env.extensions.enabledExtensions.filter { ext in
            !excludedSources.contains(ext.id) && !(env.settings.nsfwHidden && ext.nsfw)
        }
        searchedSourceCount = targets.count
        guard !targets.isEmpty else {
            isSearching = false
            return
        }

        let targetIds = Set(targets.map(\.id))
        let groups = await env.extensions.globalSearch(query: query, extensionIds: targetIds)
        guard !Task.isCancelled else {
            isSearching = false
            return
        }

        var built: [MergeSourceGroup] = []
        for group in groups {
            let record = env.extensions.extensionRecord(id: group.extensionId)
            let name = group.extensionName.isEmpty ? (record?.name ?? group.extensionId) : group.extensionName
            let matches = group.anime
                .filter { !linkedIds.contains($0.id) && $0.mergedInto == nil }
                .map { item in
                    MergeSearchMatch(anime: item, similarity: TitleMatcher.similarity(primaryAnime, item))
                }
                .sorted { lhs, rhs in
                    if lhs.similarity != rhs.similarity { return lhs.similarity > rhs.similarity }
                    return lhs.anime.title.localizedCaseInsensitiveCompare(rhs.anime.title) == .orderedAscending
                }
            if !matches.isEmpty || group.errorMessage != nil {
                built.append(
                    MergeSourceGroup(
                        extensionId: group.extensionId,
                        extensionName: name,
                        matches: matches,
                        errorMessage: group.errorMessage
                    )
                )
            }
        }
        sourceGroups = built
        isSearching = false
    }

    @MainActor
    private func link(_ candidate: Anime) async {
        guard linkingId == nil else { return }
        linkingId = candidate.id
        actionMessage = nil
        do {
            var detailed = candidate
            if let fetched = try? await env.extensions.details(for: candidate) {
                detailed = fetched
                detailed.id = candidate.id
                detailed.sourceId = candidate.sourceId
                detailed.url = candidate.url
            }
            _ = try env.library.linkMergedSource(primaryId: primary.id, secondary: detailed)
            if let dtos = try? await env.extensions.episodes(for: detailed), !dtos.isEmpty {
                _ = try? env.library.saveEpisodes(dtos, for: detailed)
            }
            linkingId = nil
            refreshAll()
            // A linked source is excluded from further search results.
            sourceGroups.removeAll { $0.extensionId == detailed.sourceId }
            actionMessage = "\(sourceName(detailed.sourceId)) est maintenant liée à cet animé."
            TachiHaptics.success()
        } catch {
            linkingId = nil
            presentError(error)
            TachiHaptics.warning()
        }
    }

    @MainActor
    private func updateReference(
        _ reference: MergedReference,
        info: Bool? = nil,
        updates: Bool? = nil,
        downloads: Bool? = nil
    ) {
        do {
            try env.library.updateMergedReference(
                primaryId: primary.id,
                secondaryId: reference.id,
                isInfoSource: info,
                getEpisodeUpdates: updates,
                downloadEpisodes: downloads
            )
            refreshAll()
            TachiHaptics.selection()
        } catch {
            presentError(error)
        }
    }

    @MainActor
    private func moveReference(_ reference: MergedReference, by offset: Int) {
        var ids = references.map(\.id)
        guard let index = ids.firstIndex(of: reference.id) else { return }
        let target = index + offset
        guard target >= 0, target < ids.count else { return }
        ids.swapAt(index, target)
        do {
            try env.library.reorderMergedReferences(primaryId: primary.id, orderedSecondaryIds: ids)
            refreshAll()
            TachiHaptics.selection()
        } catch {
            presentError(error)
        }
    }

    @MainActor
    private func removeReference(_ reference: MergedReference) {
        do {
            try env.library.removeMergedLink(primaryId: primary.id, secondaryId: reference.id)
            refreshAll()
            actionMessage = "\(sourceName(reference.anime.sourceId)) a été retirée de la fusion."
            TachiHaptics.selection()
        } catch {
            presentError(error)
        }
    }

    @MainActor
    private func presentError(_ error: Error) {
        errorMessage = error.localizedDescription
        showError = true
    }

    private func sourceName(_ sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }
}

// MARK: - Private helper models

private struct MergeSearchMatch: Identifiable, Hashable {
    let anime: Anime
    let similarity: Double

    var id: String { anime.id }
}

private struct MergeSourceGroup: Identifiable, Hashable {
    let extensionId: String
    let extensionName: String
    let matches: [MergeSearchMatch]
    let errorMessage: String?

    var id: String { extensionId }
}

private struct MergeLibraryCandidate: Identifiable, Hashable {
    let anime: Anime
    let episodeCount: Int
    let similarity: Double

    var id: String { anime.id }
}
