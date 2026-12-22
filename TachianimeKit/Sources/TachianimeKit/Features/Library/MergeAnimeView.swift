import Foundation
import SwiftUI

/// Merges several library entries of the same anime into one unified entry.
struct MergeAnimeView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let primary: Anime

    @State private var selectedIds: Set<String> = []
    @State private var isMerging = false
    @State private var errorMessage: String?
    @State private var showError = false

    init(primary: Anime) {
        self.primary = primary
    }

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var primaryAnime: Anime {
        env.library.anime(id: primary.id) ?? primary
    }

    private var candidates: [MergeCandidate] {
        env.library.entries
            .filter { $0.anime.id != primary.id && $0.anime.mergedInto == nil }
            .map { entry in
                MergeCandidate(
                    anime: entry.anime,
                    totalEpisodes: env.library.episodes(for: entry.anime, includeMerged: false).count,
                    similarity: TachiText.similarity(primary.title, entry.anime.title)
                )
            }
            .sorted { lhs, rhs in
                if lhs.similarity != rhs.similarity { return lhs.similarity > rhs.similarity }
                return lhs.anime.title.localizedCaseInsensitiveCompare(rhs.anime.title) == .orderedAscending
            }
    }

    private var selectedCandidates: [MergeCandidate] {
        candidates.filter { selectedIds.contains($0.anime.id) }
    }

    private var suggestedIds: Set<String> {
        Set(candidates.filter { $0.similarity >= 0.5 }.map { $0.anime.id })
    }

    private var previewEpisodeCount: Int {
        let primaryCount = env.library.episodes(for: primaryAnime, includeMerged: true).count
        return primaryCount + selectedCandidates.reduce(0) { $0 + $1.totalEpisodes }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                primaryCard
                infoCard

                SectionHeader(
                    title: "Fiches à fusionner",
                    subtitle: "\(selectedIds.count) sélectionnée\(selectedIds.count > 1 ? "s" : "") sur \(candidates.count)"
                )

                if !suggestedIds.isEmpty {
                    Button {
                        toggleSuggestions()
                    } label: {
                        Label(
                            suggestionsApplied ? "Retirer les suggestions" : "Sélectionner les titres proches",
                            systemImage: "sparkles"
                        )
                        .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                }

                if candidates.isEmpty {
                    AppEmptyState(
                        title: "Aucune autre fiche",
                        message: "Ajoutez d'abord le même animé depuis une autre source à votre bibliothèque pour pouvoir le fusionner ici.",
                        systemImage: "arrow.triangle.merge"
                    )
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(candidates) { candidate in
                            candidateRow(candidate)
                        }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 120)
        }
        .background(TachianimeBackground())
        .navigationTitle("Fusionner")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Annuler") { dismiss() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            mergeBar
        }
        .alert("Erreur", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Sections

    private var primaryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("FICHE PRINCIPALE")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    RemoteImage(url: primaryAnime.coverURL)
                        .frame(width: 62, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(primaryAnime.title)
                            .font(.headline)
                            .lineLimit(3)
                        Text(sourceName(primaryAnime.sourceId))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(previewEpisodeCount) épisode\(previewEpisodeCount > 1 ? "s" : "") au total après fusion")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var infoCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(accent)
            Text("Les fiches sélectionnées seront regroupées sous la fiche principale. Leurs épisodes et leur progression sont conservés, et vous pourrez les défusionner à tout moment depuis la fiche de l'animé.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    private func candidateRow(_ candidate: MergeCandidate) -> some View {
        let isSelected = selectedIds.contains(candidate.anime.id)
        return Button {
            toggle(candidate)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : Color.secondary)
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
                        Text("· \(candidate.totalEpisodes) ép.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if candidate.similarity >= 0.5 {
                        Text("Titre proche · \(Int((candidate.similarity * 100).rounded())) %")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.6) : Color.primary.opacity(0.06),
                        lineWidth: isSelected ? 1.2 : 0.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var mergeBar: some View {
        VStack(spacing: 6) {
            if !selectedIds.isEmpty {
                Text("\(selectedCandidates.count) fiche\(selectedCandidates.count > 1 ? "s" : "") · \(previewEpisodeCount) épisode\(previewEpisodeCount > 1 ? "s" : "") au total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                performMerge()
            } label: {
                HStack(spacing: 8) {
                    if isMerging {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.triangle.merge")
                    }
                    Text(isMerging ? "Fusion en cours…" : "Fusionner")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(TachiProminentButtonStyle(tint: accent))
            .disabled(selectedIds.isEmpty || isMerging)
            .opacity(selectedIds.isEmpty || isMerging ? 0.55 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - Helpers

    private var suggestionsApplied: Bool {
        !suggestedIds.isEmpty && suggestedIds.isSubset(of: selectedIds)
    }

    private func toggle(_ candidate: MergeCandidate) {
        if selectedIds.contains(candidate.anime.id) {
            selectedIds.remove(candidate.anime.id)
        } else {
            selectedIds.insert(candidate.anime.id)
        }
        TachiHaptics.selection()
    }

    private func toggleSuggestions() {
        if suggestionsApplied {
            selectedIds.subtract(suggestedIds)
        } else {
            selectedIds.formUnion(suggestedIds)
        }
        TachiHaptics.selection()
    }

    private func performMerge() {
        guard !selectedIds.isEmpty, !isMerging else { return }
        isMerging = true
        let ordered = candidates.filter { selectedIds.contains($0.anime.id) }.map { $0.anime.id }
        do {
            try env.library.mergeAnime(primaryId: primary.id, secondaryIds: ordered)
            TachiHaptics.success()
            dismiss()
        } catch {
            isMerging = false
            errorMessage = error.localizedDescription
            showError = true
            TachiHaptics.warning()
        }
    }

    private func sourceName(_ sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }
}

private struct MergeCandidate: Identifiable {
    let anime: Anime
    let totalEpisodes: Int
    let similarity: Double

    var id: String { anime.id }
}
