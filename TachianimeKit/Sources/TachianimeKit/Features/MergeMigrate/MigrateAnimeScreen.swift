import Foundation
import SwiftUI

/// Unit and mass migration screen: choose target sources, search in parallel with progress bars,
/// compare the current entry with the best matches, pick the data to transfer and migrate through
/// `LibraryStore.migrateAnime` (single GRDB transaction).
struct MigrateAnimeScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    private let initialAnimes: [Anime]

    @StateObject private var model = MigrateAnimeModel()
    @State private var phase: MigratePhase = .configuring
    @State private var sourceFilter = ""
    @State private var options = MigrationOptions()
    @State private var showOptions = false
    @State private var overrideRequest: MigrateOverrideRequest?
    @State private var didConfigure = false

    init(animes: [Anime]) {
        self.initialAnimes = animes
    }

    init(anime: Anime) {
        self.initialAnimes = [anime]
    }

    // MARK: - Derived values

    private var accent: Color { Color(hex: env.settings.accentHex) }
    private var isSingle: Bool { initialAnimes.count == 1 }

    private var enabledExtensions: [InstalledExtension] {
        env.extensions.enabledExtensions
    }

    private var filteredExtensions: [InstalledExtension] {
        let query = sourceFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return enabledExtensions }
        return enabledExtensions.filter { ext in
            ext.name.localizedCaseInsensitiveContains(query)
                || ext.lang.localizedCaseInsensitiveContains(query)
                || ext.id.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectedSourceList: [InstalledExtension] {
        enabledExtensions.filter { model.selectedSourceIds.contains($0.id) }
    }

    private var allSourcesSelected: Bool {
        let ids = enabledExtensions.map(\.id)
        return !ids.isEmpty && ids.allSatisfy { model.selectedSourceIds.contains($0) }
    }

    private var selectedEntryCount: Int {
        model.entries.filter(\.selected).count
    }

    private var eligibleCount: Int {
        model.entries.filter(\.isEligibleForMigration).count
    }

    private var eligibleEntries: [MigrateEntry] {
        model.entries.filter { $0.selectedCandidate != nil && $0.status != .migrated && $0.status != .migrating }
    }

    private var allEligibleSelected: Bool {
        let eligible = eligibleEntries
        return !eligible.isEmpty && eligible.allSatisfy(\.selected)
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if initialAnimes.isEmpty {
                    AppEmptyState(
                        title: "Aucun animé à migrer",
                        message: "Ajoutez des animés à votre bibliothèque pour pouvoir les migrer vers une autre source.",
                        systemImage: "arrow.left.arrow.right"
                    )
                } else {
                    if let summary = model.summary {
                        summaryCard(summary)
                    }
                    if phase == .configuring {
                        sourcesCard
                        entriesSelectionCard
                    } else {
                        selectedSourcesSummary
                        resultsSection
                    }
                    if let notice = model.notice, !notice.isEmpty {
                        S6InlineMessage(text: notice)
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 130)
        }
        .background(TachianimeBackground())
        .navigationTitle(isSingle ? "Migrer l'animé" : "Migration en masse")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Fermer") { dismiss() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            bottomBar
        }
        .sheet(isPresented: $showOptions) {
            MigrateOptionsSheet(options: $options, targetCount: eligibleCount) {
                phase = .migrating
                model.migrateSelection(options: options, using: env)
            }
            .environmentObject(env)
        }
        .sheet(item: $overrideRequest) { request in
            overrideSheet(for: request)
        }
        .task {
            configureIfNeeded()
        }
        .onChange(of: model.isMigrating) { _, migrating in
            if !migrating, phase == .migrating, model.summary != nil {
                phase = .finished
            }
        }
    }

    // MARK: - Configuration

    private func configureIfNeeded() {
        guard !didConfigure else { return }
        didConfigure = true
        model.configure(animes: initialAnimes, enabledExtensions: env.extensions.enabledExtensions)
    }

    private var sourcesCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: "Sources cibles",
                    subtitle: "\(model.selectedSourceIds.count) sur \(enabledExtensions.count) sélectionnée\(model.selectedSourceIds.count > 1 ? "s" : "")",
                    actionTitle: allSourcesSelected ? "Aucune" : "Toutes",
                    action: { toggleAllSources() }
                )
                Text("Choisissez les extensions dans lesquelles rechercher une correspondance pour chaque animé.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Rechercher une source", text: $sourceFilter)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !sourceFilter.isEmpty {
                        Button {
                            sourceFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Effacer la recherche de source")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if enabledExtensions.isEmpty {
                    Text("Aucune extension activée. Installez et activez une extension dans l'onglet Explorer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if filteredExtensions.isEmpty {
                    Text("Aucune source ne correspond à cette recherche.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredExtensions) { ext in
                            sourceRow(ext)
                        }
                    }
                }
            }
        }
    }

    private func sourceRow(_ ext: InstalledExtension) -> some View {
        let isSelected = model.selectedSourceIds.contains(ext.id)
        let isOrigin = isSingle && initialAnimes.first?.sourceId == ext.id
        return Button {
            model.setSource(ext.id, selected: !isSelected)
            TachiHaptics.selection()
        } label: {
            HStack(spacing: 10) {
                S6ExtensionIcon(name: ext.name, iconURL: ext.icon.flatMap { URL(string: $0) }, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ext.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(ext.lang.uppercased())
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if isOrigin {
                            Text("· source actuelle")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : Color.secondary)
            }
            .padding(8)
            .background(
                isSelected ? accent.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.isSearching || model.isMigrating)
    }

    private var entriesSelectionCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: isSingle ? "Animé à migrer" : "Animés à migrer",
                    subtitle: isSingle
                        ? "Vérifiez la fiche d'origine avant de lancer la recherche."
                        : "\(selectedEntryCount) sélectionné\(selectedEntryCount > 1 ? "s" : "") sur \(model.entries.count)"
                )
                if isSingle, let entry = model.entries.first {
                    currentAnimeRow(entry.anime)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(model.entries) { entry in
                            Button {
                                model.toggleEntrySelection(entry.id)
                                TachiHaptics.selection()
                            } label: {
                                entrySelectionRow(entry)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func entrySelectionRow(_ entry: MigrateEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(entry.selected ? accent : Color.secondary)
            RemoteImage(url: entry.anime.coverURL)
                .frame(width: 40, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(sourceName(entry.anime.sourceId))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                episodeSummary(entry.anime)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(
            entry.selected ? accent.opacity(0.07) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func currentAnimeRow(_ anime: Anime) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteImage(url: anime.coverURL)
                .frame(width: 68, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(anime.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                Label(sourceName(anime.sourceId), systemImage: "square.stack.3d.up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                episodeSummary(anime)
                if anime.inLibrary {
                    PillBadge(text: "Dans la bibliothèque", systemImage: "books.vertical.fill", tint: accent)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Results

    private var selectedSourcesSummary: some View {
        GlassCard(padding: 12, cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label(
                        "\(model.selectedSourceIds.count) source\(model.selectedSourceIds.count > 1 ? "s" : "") cible\(model.selectedSourceIds.count > 1 ? "s" : "")",
                        systemImage: "square.stack.3d.up.fill"
                    )
                    .font(.footnote.weight(.semibold))
                    Spacer(minLength: 4)
                    if !model.isSearching && !model.isMigrating {
                        Button("Modifier les sources") {
                            model.resetResults()
                            phase = .configuring
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                    }
                }
                if selectedSourceList.isEmpty {
                    Text("Aucune source cible sélectionnée.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(selectedSourceList) { ext in
                                Text(ext.name)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .glassPill()
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        if isSingle, let entry = model.entries.first {
            singleComparisonCard(entry)
        } else {
            multiResultsHeader
            LazyVStack(spacing: 10) {
                ForEach(model.entries) { entry in
                    multiEntryRow(entry)
                }
            }
        }
    }

    private var multiResultsHeader: some View {
        SectionHeader(
            title: "Correspondances",
            subtitle: "\(eligibleEntries.filter(\.selected).count) sélectionnée\(eligibleEntries.filter(\.selected).count > 1 ? "s" : "") sur \(model.entries.count)",
            actionTitle: allEligibleSelected ? "Tout désélectionner" : "Tout sélectionner",
            action: { model.setAllEntriesSelected(!allEligibleSelected) }
        )
    }

    private func singleComparisonCard(_ entry: MigrateEntry) -> some View {
        let candidate = entry.selectedCandidate
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                compareColumn(
                    title: "ACTUEL",
                    anime: entry.anime,
                    sourceLabel: sourceName(entry.anime.sourceId),
                    placeholder: ""
                )
                Image(systemName: "arrow.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(accent)
                    .padding(.top, 68)
                compareColumn(
                    title: "NOUVELLE SOURCE",
                    anime: candidate?.anime,
                    sourceLabel: candidate.map { sourceName($0.sourceId) } ?? "",
                    placeholder: entry.status == .searching ? "Recherche…" : "Aucune sélection"
                )
            }
            if entry.status == .searching {
                searchProgressView(entry)
            } else {
                if let message = entry.errorMessage, !message.isEmpty {
                    S6InlineMessage(text: message)
                }
                candidatesList(entry)
                if !model.isMigrating {
                    Button {
                        overrideRequest = MigrateOverrideRequest(entryId: entry.id)
                    } label: {
                        Label("Rechercher manuellement une autre correspondance", systemImage: "magnifyingglass")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private func compareColumn(title: String, anime: Anime?, sourceLabel: String, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption2.weight(.bold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            if let anime {
                RemoteImage(url: anime.coverURL)
                    .frame(maxWidth: .infinity)
                    .frame(height: 146)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(anime.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Label(sourceLabel, systemImage: "square.stack.3d.up")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                episodeSummary(anime)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 146)
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "questionmark.square.dashed")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text(placeholder)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(6)
                    }
                Text(placeholder)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private func candidatesList(_ entry: MigrateEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.candidates.isEmpty ? "Aucun résultat proposé" : "Meilleurs résultats par source")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if entry.candidates.isEmpty {
                Text("Lancez une recherche manuelle pour trouver cette fiche sur une autre source.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(entry.candidates) { candidate in
                    candidateRow(
                        entryId: entry.id,
                        candidate: candidate,
                        selected: entry.selectedCandidateId == candidate.id
                    )
                }
            }
        }
    }

    private func candidateRow(entryId: String, candidate: MigrateCandidate, selected: Bool) -> some View {
        Button {
            model.selectCandidate(entryId: entryId, candidateId: candidate.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? accent : Color.secondary)
                RemoteImage(url: candidate.anime.coverURL)
                    .frame(width: 38, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.anime.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        Text(candidate.sourceName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        PillBadge(
                            text: "\(Int((candidate.score * 100).rounded())) %",
                            tint: candidate.score >= 0.55 ? .green : .orange
                        )
                    }
                    episodeSummary(candidate.anime)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(
                selected ? accent.opacity(0.1) : Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? accent.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.isMigrating)
    }

    private func multiEntryRow(_ entry: MigrateEntry) -> some View {
        let candidate = entry.selectedCandidate
        let isMatched = candidate != nil
        let isHighlighted = entry.selected && isMatched && entry.status != .migrated
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if isMatched {
                    Button {
                        model.toggleEntrySelection(entry.id)
                        TachiHaptics.selection()
                    } label: {
                        Image(systemName: entry.selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(entry.selected ? accent : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isMigrating || entry.status == .migrated || entry.status == .migrating)
                } else {
                    Image(systemName: "circle.dashed")
                        .font(.title3)
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .frame(width: 22)
                }
                RemoteImage(url: entry.anime.coverURL)
                    .frame(width: 44, height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.anime.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(sourceName(entry.anime.sourceId))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    statusLine(entry)
                }
                Spacer(minLength: 0)
            }
            if entry.status == .searching {
                searchProgressView(entry)
            }
            if let candidate {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RemoteImage(url: candidate.anime.coverURL)
                        .frame(width: 34, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.anime.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(candidate.sourceName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            PillBadge(
                                text: "\(Int((candidate.score * 100).rounded())) %",
                                tint: candidate.score >= 0.55 ? .green : .orange
                            )
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Modifier") {
                        overrideRequest = MigrateOverrideRequest(entryId: entry.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isMigrating || entry.status == .migrating || entry.status == .migrated)
                }
                .padding(8)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if entry.status != .searching && entry.status != .migrated {
                HStack(spacing: 8) {
                    if let message = entry.errorMessage, !message.isEmpty {
                        S6InlineMessage(text: message)
                    } else {
                        Text("Aucune correspondance fiable trouvée.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Spacer(minLength: 4)
                    Button("Rechercher") {
                        overrideRequest = MigrateOverrideRequest(entryId: entry.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isMigrating)
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    isHighlighted ? accent.opacity(0.45) : Color.primary.opacity(0.06),
                    lineWidth: isHighlighted ? 1.1 : 0.5
                )
        )
    }

    @ViewBuilder
    private func statusLine(_ entry: MigrateEntry) -> some View {
        switch entry.status {
        case .idle:
            Text("En attente")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .searching:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                Text("Recherche…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .matched:
            PillBadge(text: "Correspondance trouvée", systemImage: "checkmark.circle.fill", tint: .green)
        case .unmatched:
            PillBadge(text: "Introuvable", systemImage: "questionmark.circle", tint: .orange)
        case .migrating:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                Text("Migration…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .migrated:
            PillBadge(text: "Migré", systemImage: "checkmark.seal.fill", tint: .green)
        case let .failed(message):
            VStack(alignment: .leading, spacing: 3) {
                PillBadge(text: "Échec", systemImage: "exclamationmark.triangle.fill", tint: .red)
                if !message.isEmpty {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func searchProgressView(_ entry: MigrateEntry) -> some View {
        let done = entry.sourceProgress.filter { $0.state == .done || $0.state == .failed }.count
        let total = max(entry.sourceProgress.count, 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Recherche sur \(done)/\(total) source\(total > 1 ? "s" : "")…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(done), total: Double(total))
                .tint(accent)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 130), spacing: 6, alignment: .leading)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(entry.sourceProgress) { progress in
                    HStack(spacing: 5) {
                        Image(systemName: sourceStateSymbol(progress.state))
                            .font(.caption2)
                            .foregroundStyle(sourceStateTint(progress.state))
                        Text(progress.sourceName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func sourceStateSymbol(_ state: MigrateSourceState) -> String {
        switch state {
        case .waiting: return "clock"
        case .searching: return "arrow.triangle.2.circlepath"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func sourceStateTint(_ state: MigrateSourceState) -> Color {
        switch state {
        case .waiting: return .secondary
        case .searching: return accent
        case .done: return .green
        case .failed: return .orange
        }
    }

    // MARK: - Summary

    private func summaryCard(_ summary: MigrationSummary) -> some View {
        let hasErrorsOnly = summary.failed > 0 && summary.migrated == 0
        return GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(
                    hasErrorsOnly ? "Migration terminée avec des erreurs" : "Migration terminée",
                    systemImage: hasErrorsOnly ? "exclamationmark.triangle.fill" : "checkmark.seal.fill"
                )
                .font(.headline)
                .foregroundStyle(hasErrorsOnly ? .orange : .green)
                HStack(spacing: 18) {
                    summaryStat(title: "Migrés", value: summary.migrated, tint: .green)
                    summaryStat(title: "Ignorés", value: summary.skipped, tint: .secondary)
                    summaryStat(title: "Échecs", value: summary.failed, tint: summary.failed > 0 ? .orange : .secondary)
                }
                if !model.failureMessages.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(model.failureMessages.enumerated()), id: \.offset) { item in
                            Text("• \(item.element)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Text("Les fiches migrées apparaissent désormais sous leur nouvelle source dans la bibliothèque.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func summaryStat(title: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.title2.weight(.bold))
                .foregroundStyle(tint)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if !initialAnimes.isEmpty {
            VStack(spacing: 8) {
                if model.isSearching {
                    VStack(spacing: 6) {
                        ProgressView(value: model.searchProgress)
                            .tint(accent)
                        Text("Recherche des correspondances… \(Int((model.searchProgress * 100).rounded())) %")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(role: .destructive) {
                        model.cancelSearch()
                        phase = .configuring
                    } label: {
                        Label("Annuler la recherche", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TachiProminentButtonStyle(tint: .red))
                } else {
                    switch phase {
                    case .configuring:
                        searchBar
                    case .results:
                        resultsBar
                    case .migrating:
                        migratingBar
                    case .finished:
                        Button {
                            dismiss()
                        } label: {
                            Label("Terminer", systemImage: "checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TachiProminentButtonStyle(tint: accent))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
        }
    }

    private var searchBar: some View {
        let entryCount = selectedEntryCount
        let canSearch = !model.selectedSourceIds.isEmpty && entryCount > 0 && !model.isSearching
        return VStack(spacing: 6) {
            if entryCount == 0 {
                Text("Sélectionnez au moins un animé à migrer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.selectedSourceIds.isEmpty {
                Text("Sélectionnez au moins une source cible.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(entryCount) animé\(entryCount > 1 ? "s" : "") · \(model.selectedSourceIds.count) source\(model.selectedSourceIds.count > 1 ? "s" : "") cible\(model.selectedSourceIds.count > 1 ? "s" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                model.startSearch(using: env)
                if model.isSearching {
                    phase = .results
                }
                TachiHaptics.impact()
            } label: {
                Label("Rechercher les correspondances", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TachiProminentButtonStyle(tint: accent))
            .disabled(!canSearch)
            .opacity(canSearch ? 1 : 0.55)
        }
    }

    private var resultsBar: some View {
        let count = eligibleCount
        return VStack(spacing: 6) {
            if count == 0 {
                Text("Sélectionnez une correspondance pour lancer la migration.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                showOptions = true
            } label: {
                Label(
                    count > 0 ? "Migrer la sélection (\(count))" : "Migrer",
                    systemImage: "arrow.left.arrow.right"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(TachiProminentButtonStyle(tint: accent))
            .disabled(count == 0 || model.isMigrating)
            .opacity(count == 0 || model.isMigrating ? 0.55 : 1)
        }
    }

    private var migratingBar: some View {
        VStack(spacing: 8) {
            ProgressView(value: model.migrationProgress)
                .tint(accent)
            Text("Migration en cours… \(Int((model.migrationProgress * 100).rounded())) %")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                model.cancelMigration()
            } label: {
                Label("Annuler après l'animé en cours", systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TachiProminentButtonStyle(tint: .red))
        }
    }

    // MARK: - Manual search sheet

    @ViewBuilder
    private func overrideSheet(for request: MigrateOverrideRequest) -> some View {
        if let entry = model.entries.first(where: { $0.id == request.entryId }) {
            let targets = selectedSourceList.isEmpty ? enabledExtensions : selectedSourceList
            MigrateManualSearchSheet(
                anime: entry.anime,
                sources: targets,
                initialSourceId: entry.selectedCandidate?.sourceId
            ) { candidate in
                model.addManualCandidate(entryId: request.entryId, candidate: candidate)
            }
            .environmentObject(env)
        }
    }

    // MARK: - Helpers

    private func toggleAllSources() {
        let ids = enabledExtensions.map(\.id)
        model.setAllSources(ids, selected: !allSourcesSelected)
        TachiHaptics.selection()
    }

    private func sourceName(_ sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }

    @ViewBuilder
    private func episodeSummary(_ anime: Anime) -> some View {
        let episodes = env.library.episodes(for: anime, includeMerged: true)
        if let latest = episodes.map(\.number).max() {
            Text("Dernier épisode : \(TachiText.formatEpisodeNumber(latest)) · \(episodes.count) épisode\(episodes.count > 1 ? "s" : "")")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else {
            Text("Aucun épisode enregistré")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Phase

private enum MigratePhase: Equatable {
    case configuring
    case results
    case migrating
    case finished
}

private struct MigrateOverrideRequest: Identifiable {
    let id = UUID()
    let entryId: String
}

// MARK: - Migration options sheet

private struct MigrateOptionsSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @Binding var options: MigrationOptions
    let targetCount: Int
    let onConfirm: () -> Void

    private var accent: Color { Color(hex: env.settings.accentHex) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GlassCard(padding: 12, cornerRadius: 16) {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.left.arrow.right.circle.fill")
                                .font(.title2)
                                .foregroundStyle(accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(targetCount) animé\(targetCount > 1 ? "s" : "") à migrer")
                                    .font(.subheadline.weight(.semibold))
                                Text("Les données cochées sont copiées vers la nouvelle fiche dans une transaction atomique de la base GRDB.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    GlassCard(padding: 4, cornerRadius: 18) {
                        VStack(spacing: 0) {
                            optionToggle(
                                "Épisodes vus",
                                detail: "Progression, épisodes non vus, signets et remplissage",
                                systemImage: "checkmark.circle",
                                isOn: $options.copySeenEpisodes
                            )
                            Divider().padding(.leading, 46)
                            optionToggle(
                                "Catégories",
                                detail: "Catégorie de la fiche d'origine",
                                systemImage: "folder",
                                isOn: $options.copyCategories
                            )
                            Divider().padding(.leading, 46)
                            optionToggle(
                                "Trackers",
                                detail: "Liens AniList, MyAnimeList, Kitsu, Simkl et Shikimori",
                                systemImage: "chart.line.uptrend.xyaxis",
                                isOn: $options.copyTrackers
                            )
                            Divider().padding(.leading, 46)
                            optionToggle(
                                "Épisodes téléchargés",
                                detail: "Fichiers hors-ligne rattachés à la nouvelle fiche",
                                systemImage: "arrow.down.circle",
                                isOn: $options.copyDownloads
                            )
                            Divider().padding(.leading, 46)
                            optionToggle(
                                "Supprimer l'ancienne entrée de la bibliothèque",
                                detail: "Retire définitivement l'ancienne fiche et ses épisodes locaux",
                                systemImage: "trash",
                                isOn: $options.removeOldLibraryEntry
                            )
                        }
                    }

                    Button {
                        onConfirm()
                        dismiss()
                    } label: {
                        Label(
                            "Migrer \(targetCount) animé\(targetCount > 1 ? "s" : "")",
                            systemImage: "arrow.left.arrow.right"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TachiProminentButtonStyle(tint: accent))
                    .disabled(targetCount == 0)
                    .opacity(targetCount == 0 ? 0.55 : 1)
                }
                .padding(16)
            }
            .background(TachianimeBackground())
            .navigationTitle("Options de migration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func optionToggle(_ title: String, detail: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

// MARK: - Manual search sheet

private struct MigrateManualSearchSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let anime: Anime
    let sources: [InstalledExtension]
    let onSelect: (MigrateCandidate) -> Void

    @State private var query: String
    @State private var selectedSourceId: String
    @State private var results: [MigrateCandidate] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var didSearch = false
    @State private var searchTask: Task<Void, Never>?

    init(
        anime: Anime,
        sources: [InstalledExtension],
        initialSourceId: String? = nil,
        onSelect: @escaping (MigrateCandidate) -> Void
    ) {
        self.anime = anime
        self.sources = sources
        self.onSelect = onSelect
        _query = State(initialValue: anime.title)
        let preferred = initialSourceId.flatMap { id in
            sources.contains(where: { $0.id == id }) ? id : nil
        }
        _selectedSourceId = State(initialValue: preferred ?? sources.first?.id ?? "")
    }

    private var accent: Color { Color(hex: env.settings.accentHex) }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSearch: Bool { !isSearching && !trimmedQuery.isEmpty && !selectedSourceId.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    currentCard
                    sourceChips
                    searchField
                    Button {
                        runSearch()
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
                    .disabled(!canSearch)
                    .opacity(canSearch ? 1 : 0.55)

                    if let errorMessage, !errorMessage.isEmpty {
                        S6InlineMessage(text: errorMessage)
                    }

                    if isSearching && results.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Recherche dans \(sourceLabel(selectedSourceId))…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else if didSearch && results.isEmpty && (errorMessage ?? "").isEmpty {
                        AppEmptyState(
                            title: "Aucun résultat",
                            message: "Aucune fiche ne correspond à cette recherche dans cette source.",
                            systemImage: "magnifyingglass"
                        )
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(results) { candidate in
                                Button {
                                    onSelect(candidate)
                                    TachiHaptics.success()
                                    dismiss()
                                } label: {
                                    resultRow(candidate)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .background(TachianimeBackground())
            .navigationTitle("Recherche manuelle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
            .task {
                if !didSearch && !isSearching {
                    runSearch()
                }
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
    }

    // MARK: - Subviews

    private var currentCard: some View {
        GlassCard(padding: 12, cornerRadius: 16) {
            HStack(spacing: 10) {
                RemoteImage(url: anime.coverURL)
                    .frame(width: 40, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(anime.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text("Source actuelle : \(env.extensions.extensionRecord(id: anime.sourceId)?.name ?? anime.sourceId)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sources) { source in
                    Button {
                        selectedSourceId = source.id
                        TachiHaptics.selection()
                    } label: {
                        TagChip(text: source.name, isSelected: selectedSourceId == source.id)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSearching)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Titre à rechercher", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit {
                    runSearch()
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func resultRow(_ candidate: MigrateCandidate) -> some View {
        let previewGenres = Array(candidate.anime.genres.prefix(3))
        return HStack(spacing: 10) {
            RemoteImage(url: candidate.anime.coverURL)
                .frame(width: 46, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    PillBadge(
                        text: "\(Int((candidate.score * 100).rounded())) %",
                        tint: candidate.score >= 0.55 ? .green : .orange
                    )
                    if let year = candidate.anime.year {
                        Text(String(year))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if !previewGenres.isEmpty {
                    Text(previewGenres.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "checkmark.circle")
                .foregroundStyle(accent)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Search

    private func runSearch() {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty, !selectedSourceId.isEmpty, !isSearching else { return }
        searchTask?.cancel()
        isSearching = true
        errorMessage = nil
        didSearch = false
        results = []
        let sourceId = selectedSourceId
        let sourceName = sourceLabel(sourceId)
        let referenceTitle = anime
        searchTask = Task { @MainActor in
            do {
                let page = try await env.extensions.search(
                    extensionId: sourceId,
                    query: trimmed,
                    filters: [:],
                    page: 1
                )
                guard !Task.isCancelled else { return }
                results = page.anime.map { item -> MigrateCandidate in
                    var result = item
                    if result.sourceId.isEmpty { result.sourceId = sourceId }
                    return MigrateCandidate(
                        sourceId: sourceId,
                        sourceName: sourceName,
                        anime: result,
                        score: TitleMatcher.similarity(referenceTitle, result)
                    )
                }.sorted { $0.score > $1.score }
                didSearch = true
                isSearching = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                didSearch = true
                isSearching = false
            }
        }
    }

    private func sourceLabel(_ sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name
            ?? sources.first(where: { $0.id == sourceId })?.name
            ?? sourceId
    }
}
