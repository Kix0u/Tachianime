import Foundation
import SwiftUI

/// Repository manager: add an `index.min.json` URL, refresh or remove repositories.
struct ExtensionReposView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var isAdding = false
    @State private var refreshingURLs: Set<String> = []
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var pendingRemoval: RepositoryRecord?

    private var manager: ExtensionManager { env.extensions }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    addForm

                    if let error = manager.lastError, !error.isEmpty {
                        S6InlineMessage(text: error, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }

                    if manager.repositories.isEmpty {
                        AppEmptyState(
                            title: "Aucun dépôt",
                            message: "Ajoutez l'URL d'un fichier index.min.json pour découvrir et installer des extensions APK. Aucun dépôt n'est fourni par défaut.",
                            systemImage: "tray.and.arrow.down"
                        )
                    } else {
                        SectionHeader(
                            title: "Dépôts",
                            subtitle: "\(manager.repositories.count) dépôt(s) enregistré(s)"
                        )
                        ForEach(manager.repositories) { repo in
                            repositoryCard(repo)
                        }
                    }
                }
                .padding(16)
            }
            .background(TachianimeBackground())
            .navigationTitle("Dépôts d'extensions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Terminé") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog(
                "Supprimer ce dépôt ?",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { presented in if !presented { pendingRemoval = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingRemoval
            ) { repo in
                Button("Supprimer", role: .destructive) {
                    remove(repo)
                }
                Button("Annuler", role: .cancel) {
                    pendingRemoval = nil
                }
            } message: { repo in
                Text("Le dépôt « \(repo.name) » sera retiré de la liste. Les extensions déjà installées restent sur l'appareil.")
            }
            .s6ErrorAlert($errorMessage)
            .s6NoticeAlert($noticeMessage)
        }
    }

    // MARK: - Add form

    private var addForm: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ajouter un dépôt")
                    .font(.headline)
                Text("Saisissez l'URL du fichier index.min.json du dépôt (HTTP ou HTTPS). Exemple : https://exemple.org/index.min.json")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("https://exemple.org/index.min.json", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit { add() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )

                Button {
                    add()
                } label: {
                    HStack(spacing: 8) {
                        if isAdding {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "plus")
                        }
                        Text(isAdding ? "Ajout en cours…" : "Ajouter le dépôt")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TachiProminentButtonStyle())
                .disabled(isAdding || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(isAdding || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.6 : 1)
            }
        }
    }

    // MARK: - Repository card

    private func repositoryCard(_ repo: RepositoryRecord) -> some View {
        let isRefreshing = refreshingURLs.contains(repo.url)
        return GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "building.columns.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.accentColor.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(repo.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text(repo.url)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 4)
                    Menu {
                        Button {
                            refresh(repo)
                        } label: {
                            Label("Rafraîchir", systemImage: "arrow.clockwise")
                        }
                        Button(role: .destructive) {
                            pendingRemoval = repo
                        } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Actions pour le dépôt \(repo.name)"))
                }

                HStack(spacing: 8) {
                    PillBadge(text: "\(repo.extensionCount) extension(s)", systemImage: "puzzlepiece.extension")
                    if let date = repo.lastRefreshedAt {
                        PillBadge(text: "Actualisé \(S6Format.relative(date))", systemImage: "clock", tint: .secondary)
                    }
                    Spacer(minLength: 0)
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Rafraîchir") {
                            refresh(repo)
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func add() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAdding else { return }
        isAdding = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let index = try await manager.addRepository(urlString: trimmed)
                urlText = ""
                TachiHaptics.success()
                noticeMessage = "Dépôt ajouté : \(index.name ?? trimmed) (\(index.extensions.count) extension(s))."
            } catch {
                errorMessage = s6Message(error)
            }
            isAdding = false
        }
    }

    private func refresh(_ repo: RepositoryRecord) {
        guard !refreshingURLs.contains(repo.url) else { return }
        refreshingURLs.insert(repo.url)
        errorMessage = nil
        Task { @MainActor in
            do {
                let index = try await manager.refreshRepository(url: repo.url)
                noticeMessage = "Dépôt actualisé : \(index.name ?? repo.name) (\(index.extensions.count) extension(s))."
            } catch {
                errorMessage = s6Message(error)
            }
            refreshingURLs.remove(repo.url)
        }
    }

    private func remove(_ repo: RepositoryRecord) {
        pendingRemoval = nil
        do {
            try manager.removeRepository(url: repo.url)
            noticeMessage = "Dépôt supprimé : \(repo.name)."
        } catch {
            errorMessage = s6Message(error)
        }
    }
}
