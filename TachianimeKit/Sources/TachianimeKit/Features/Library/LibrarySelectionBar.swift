import Foundation
import SwiftUI

/// Floating action bar displayed while one or more library animes are selected.
/// Every action goes through the reactive repositories and the canonical library store.
struct LibrarySelectionBar: View {
    @EnvironmentObject private var env: AppEnvironment
    let selected: [LibraryAnimeSummary]
    let onClear: () -> Void
    let onMerge: () -> Void
    let onMigrate: () -> Void
    let onMessage: (String) -> Void

    @State private var isWorking = false
    @State private var showDeleteConfirmation = false

    private var accent: Color { Color(hex: env.settings.accentHex) }

    var body: some View {
        VStack(spacing: 8) {
            header
            actionRow
        }
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 24, interactive: false)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .confirmationDialog(
            "Supprimer de la bibliothèque ?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Supprimer \(selected.count) animé(s)", role: .destructive) {
                removeSelected()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les animés sélectionnés seront retirés de votre bibliothèque. Leur progression reste enregistrée.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("\(selected.count)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(minWidth: 24, minHeight: 24)
                .padding(.horizontal, 6)
                .background(accent, in: Capsule())
            Text(selected.count > 1 ? "animés sélectionnés" : "animé sélectionné")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if isWorking {
                ProgressView()
                    .controlSize(.small)
            }
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .glassPill(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Annuler la sélection")
        }
        .padding(.horizontal, 12)
    }

    // MARK: - Actions

    private var actionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryMenu
                    .disabled(isWorking || env.library.categories.isEmpty)
                actionButton(title: "Marquer vu", systemImage: "checkmark.circle", action: markSeen)
                    .disabled(isWorking)
                actionButton(title: "Non vu", systemImage: "circle", action: markUnseen)
                    .disabled(isWorking)
                actionButton(title: "Télécharger", systemImage: "arrow.down.circle", action: downloadUnseen)
                    .disabled(isWorking)
                actionButton(title: "Fusionner", systemImage: "arrow.triangle.merge", action: onMerge)
                    .disabled(isWorking || selected.count < 2)
                actionButton(title: "Migrer", systemImage: "arrow.left.arrow.right", action: onMigrate)
                    .disabled(isWorking)
                actionButton(
                    title: "Supprimer",
                    systemImage: "trash",
                    tint: .red,
                    action: { showDeleteConfirmation = true }
                )
                .disabled(isWorking)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
    }

    private var categoryMenu: some View {
        Menu {
            ForEach(env.library.categories, id: \.id) { category in
                if let categoryId = category.id {
                    Button {
                        assign(categoryId: categoryId)
                    } label: {
                        Label(
                            category.name + (category.isDefault ? " (par défaut)" : ""),
                            systemImage: "folder"
                        )
                    }
                }
            }
        } label: {
            actionLabel(title: "Catégorie", systemImage: "folder")
        }
        .accessibilityLabel("Changer de catégorie")
    }

    private func actionButton(
        title: String,
        systemImage: String,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            actionLabel(title: title, systemImage: systemImage, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func actionLabel(title: String, systemImage: String, tint: Color? = nil) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint ?? Color.primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Mutations

    private func assign(categoryId: Int64) {
        guard !selected.isEmpty, !isWorking else { return }
        let ids = selected.map(\.id)
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try env.categoryRepository.assign(animeIds: ids, toCategory: categoryId, in: env.library)
                TachiHaptics.success()
                onMessage("Catégorie mise à jour pour \(ids.count) animé(s).")
                onClear()
            } catch {
                TachiHaptics.warning()
                onMessage(error.localizedDescription)
            }
        }
    }

    private func markSeen() {
        mark(seen: true)
    }

    private func markUnseen() {
        mark(seen: false)
    }

    private func mark(seen: Bool) {
        guard !selected.isEmpty, !isWorking else { return }
        let ids = selected.map(\.id)
        isWorking = true
        Task { @MainActor in
            env.episodeRepository.setSeen(animeIds: ids, seen: seen, in: env.library)
            TachiHaptics.success()
            isWorking = false
            onMessage(seen ? "Épisodes marqués comme vus." : "Épisodes marqués comme non vus.")
            onClear()
        }
    }

    private func downloadUnseen() {
        guard !selected.isEmpty, !isWorking else { return }
        let summaries = selected
        isWorking = true
        onMessage("Préparation des téléchargements…")
        Task { @MainActor in
            var queued = 0
            var failed = 0
            var skipped = 0

            for summary in summaries {
                let anime = env.library.anime(id: summary.legacyId) ?? Anime(
                    id: summary.legacyId,
                    sourceId: summary.sourceId,
                    url: summary.url,
                    title: summary.title,
                    thumbnail: summary.thumbnailUrl,
                    genres: summary.genres
                )
                let targets = env.library.episodes(for: anime).filter { episode in
                    !episode.seen && !episode.downloaded && env.downloads.downloadItem(for: episode.id) == nil
                }
                guard !targets.isEmpty else {
                    skipped += 1
                    continue
                }
                for episode in targets {
                    do {
                        let sources = try await env.extensions.videos(for: episode, anime: anime)
                        if let best = DownloadManager.pickBestSource(
                            from: sources,
                            preferredQuality: env.settings.preferredQuality
                        ), env.downloads.enqueue(anime: anime, episode: episode, source: best) != nil {
                            queued += 1
                        } else {
                            failed += 1
                        }
                    } catch {
                        failed += 1
                    }
                }
            }

            isWorking = false
            if queued > 0 {
                TachiHaptics.success()
            } else if failed > 0 {
                TachiHaptics.warning()
            }

            var parts: [String] = []
            if queued > 0 {
                parts.append("\(queued) épisode(s) en file de téléchargement")
            }
            if failed > 0 {
                parts.append("\(failed) échec(s)")
            }
            if skipped > 0 {
                parts.append("\(skipped) animé(s) sans épisode non vu à télécharger")
            }
            onMessage(parts.isEmpty ? "Aucun épisode non vu à télécharger." : parts.joined(separator: " · "))
        }
    }

    private func removeSelected() {
        guard !selected.isEmpty, !isWorking else { return }
        let legacyIds = selected.map(\.legacyId)
        isWorking = true
        Task { @MainActor in
            for legacyId in legacyIds {
                env.library.removeFromLibrary(animeId: legacyId)
            }
            TachiHaptics.warning()
            isWorking = false
            onMessage("\(legacyIds.count) animé(s) retiré(s) de la bibliothèque.")
            onClear()
        }
    }
}
