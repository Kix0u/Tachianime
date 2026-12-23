import Foundation
import SwiftUI

/// Moves library entries from one source extension to another, keeping progress when a match is found.
struct MassMigrationView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var fromSourceId: String?
    @State private var toSourceId: String?
    @State private var candidates: [MigrationCandidate] = []
    @State private var isAnalyzing = false
    @State private var isMigrating = false
    @State private var didAnalyze = false
    @State private var summary: MigrationSummary?
    @State private var showMigrationConfirmation = false

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var librarySourceIds: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in env.library.entries where !seen.contains(entry.anime.sourceId) {
            seen.insert(entry.anime.sourceId)
            result.append(entry.anime.sourceId)
        }
        return result
    }

    private var targetSourceIds: [String] {
        env.extensions.enabledExtensions
            .map { $0.id }
            .filter { $0 != fromSourceId }
    }

    private var canAnalyze: Bool {
        guard let fromSourceId, let toSourceId else { return false }
        return fromSourceId != toSourceId && !isAnalyzing && !isMigrating
    }

    private var selectedCount: Int {
        candidates.filter { $0.selected && $0.target != nil }.count
    }

    private var allSelected: Bool {
        let selectable = candidates.filter { $0.target != nil }
        return !selectable.isEmpty && selectable.allSatisfy { $0.selected }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                configurationCard

                if let summary {
                    summaryCard(summary)
                }

                if isAnalyzing {
                    analyzingCard
                } else if didAnalyze {
                    if candidates.isEmpty {
                        AppEmptyState(
                            title: "Aucune fiche à migrer",
                            message: "Aucun animé de cette source n'a pu être analysé. Vérifiez que l'extension cible est installée et activée.",
                            systemImage: "arrow.left.arrow.right"
                        )
                    } else {
                        SectionHeader(
                            title: "Correspondances",
                            subtitle: "\(selectedCount) sélectionnée\(selectedCount > 1 ? "s" : "") sur \(candidates.count)",
                            actionTitle: allSelected ? "Tout désélectionner" : "Tout sélectionner",
                            action: { toggleAll() }
                        )
                        LazyVStack(spacing: 10) {
                            ForEach(candidates) { candidate in
                                candidateRow(candidate)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 120)
        }
        .background(TachianimeBackground())
        .navigationTitle("Migration en masse")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Fermer") { dismiss() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            migrationBar
        }
        .confirmationDialog(
            "Migrer la sélection ?",
            isPresented: $showMigrationConfirmation,
            titleVisibility: .visible
        ) {
            Button("Migrer \(selectedCount) animé\(selectedCount > 1 ? "s" : "")") {
                Task { await migrateSelection() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les fiches migrées quitteront la bibliothèque et suivront la nouvelle source. La progression est conservée lorsque la correspondance est trouvée.")
        }
    }

    // MARK: - Sections

    private var configurationCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("Déplacez tout ou partie de votre bibliothèque d'une source vers une autre. Les épisodes vus, la position de lecture et les liens de suivi sont conservés lorsque la correspondance est trouvée.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                sourcePicker(
                    title: "Source actuelle",
                    current: fromSourceId,
                    options: librarySourceIds,
                    placeholder: librarySourceIds.isEmpty ? "Aucun animé dans la bibliothèque" : "Choisir une source"
                ) { id in
                    fromSourceId = id
                    if toSourceId == id { toSourceId = nil }
                    resetAnalysis()
                }

                sourcePicker(
                    title: "Source cible",
                    current: toSourceId,
                    options: targetSourceIds,
                    placeholder: targetSourceIds.isEmpty ? "Aucune autre extension activée" : "Choisir une source"
                ) { id in
                    toSourceId = id
                    resetAnalysis()
                }

                Button {
                    Task { await analyze() }
                } label: {
                    HStack(spacing: 8) {
                        if isAnalyzing {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "magnifyingglass")
                        }
                        Text(isAnalyzing ? "Analyse en cours…" : "Analyser la bibliothèque")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TachiProminentButtonStyle(tint: accent))
                .disabled(!canAnalyze)
                .opacity(canAnalyze ? 1 : 0.55)
            }
        }
    }

    private func summaryCard(_ summary: MigrationSummary) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Migration terminée", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                HStack(spacing: 18) {
                    summaryStat(title: "Migrés", value: summary.migrated, tint: .green)
                    summaryStat(title: "Ignorés", value: summary.skipped, tint: .secondary)
                    summaryStat(title: "Échecs", value: summary.failed, tint: summary.failed > 0 ? .orange : .secondary)
                }
                Text("Les fiches migrées apparaissent désormais sous leur nouvelle source dans la bibliothèque.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    private var analyzingCard: some View {
        GlassCard {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recherche des correspondances")
                        .font(.subheadline.weight(.semibold))
                    Text("Chaque animé de la source actuelle est recherché sur la source cible, puis comparé par similarité de titre.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var migrationBar: some View {
        VStack(spacing: 6) {
            if isMigrating {
                Text("Migration de \(selectedCount) animé\(selectedCount > 1 ? "s" : "")…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                showMigrationConfirmation = true
            } label: {
                HStack(spacing: 8) {
                    if isMigrating {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    Text(isMigrating ? "Migration en cours…" : "Migrer la sélection (\(selectedCount))")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(TachiProminentButtonStyle(tint: accent))
            .disabled(selectedCount == 0 || isMigrating || isAnalyzing)
            .opacity(selectedCount == 0 || isMigrating || isAnalyzing ? 0.55 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - Pickers

    private func sourcePicker(
        title: String,
        current: String?,
        options: [String],
        placeholder: String,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Menu {
                ForEach(options, id: \.self) { id in
                    Button {
                        onSelect(id)
                    } label: {
                        Label(sourceName(id), systemImage: current == id ? "checkmark" : "square.stack.3d.up")
                    }
                }
            } label: {
                HStack {
                    Text(current.map { sourceName($0) } ?? placeholder)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(current == nil ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .disabled(options.isEmpty)
            .opacity(options.isEmpty ? 0.6 : 1)
        }
    }

    private func candidateRow(_ candidate: MigrationCandidate) -> some View {
        let hasTarget = candidate.target != nil
        let isSelected = candidate.selected && hasTarget
        return Button {
            toggle(candidate)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : Color.secondary)
                RemoteImage(url: candidate.anime.coverURL)
                    .frame(width: 42, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.anime.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(sourceName(candidate.anime.sourceId))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let target = candidate.target {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(target.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        Text("\(candidate.note) · \(Int((candidate.confidence * 100).rounded())) %")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(candidate.confidence >= 0.55 ? Color.green : Color.orange)
                    } else {
                        Text(candidate.note.isEmpty ? "Aucune correspondance" : candidate.note)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                if let target = candidate.target, let url = TachiMediaURL.resolve(target.thumbnail) {
                    RemoteImage(url: url)
                        .frame(width: 42, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.55) : Color.primary.opacity(0.06),
                        lineWidth: isSelected ? 1.2 : 0.5
                    )
            )
            .opacity(hasTarget ? 1 : 0.72)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!hasTarget || isMigrating)
    }

    // MARK: - Actions

    private func resetAnalysis() {
        candidates = []
        summary = nil
        didAnalyze = false
    }

    @MainActor
    private func analyze() async {
        guard let from = fromSourceId, let to = toSourceId, from != to, !isAnalyzing else { return }
        isAnalyzing = true
        candidates = []
        summary = nil
        didAnalyze = false
        let result = await env.library.migrationCandidates(from: from, to: to)
        candidates = result
        didAnalyze = true
        isAnalyzing = false
        if result.isEmpty {
            TachiHaptics.warning()
        } else {
            TachiHaptics.success()
        }
    }

    @MainActor
    private func migrateSelection() async {
        let selected = candidates.filter { $0.selected && $0.target != nil }
        guard !selected.isEmpty, !isMigrating else { return }
        isMigrating = true
        let result = await env.library.migrate(selected)
        summary = result
        candidates = []
        didAnalyze = false
        isMigrating = false
        TachiHaptics.success()
    }

    private func toggle(_ candidate: MigrationCandidate) {
        guard candidate.target != nil, !isMigrating else { return }
        guard let index = candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        candidates[index].selected.toggle()
        TachiHaptics.selection()
    }

    private func toggleAll() {
        let shouldSelect = !allSelected
        for index in candidates.indices where candidates[index].target != nil {
            candidates[index].selected = shouldSelect
        }
        TachiHaptics.selection()
    }

    private func sourceName(_ sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }
}
