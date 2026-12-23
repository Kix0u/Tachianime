import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Local backup export/import with share sheet, Files/iCloud Drive and iCloud listing.
struct BackupView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6BackupContent(backup: env.backup)
    }
}

private enum S6BackupConfirmation: Identifiable {
    case importFile(URL)
    case restoreFile(BackupFile)
    case deleteFile(BackupFile)

    var id: String {
        switch self {
        case let .importFile(url): return "import:\(url.path)"
        case let .restoreFile(file): return "restore:\(file.url.path)"
        case let .deleteFile(file): return "delete:\(file.url.path)"
        }
    }
}

private struct S6BackupContent: View {
    @ObservedObject var backup: BackupService
    @EnvironmentObject private var env: AppEnvironment

    @State private var shareItem: S6ShareItem?
    @State private var showFileImporter = false
    @State private var confirmation: S6BackupConfirmation?
    @State private var isImporting = false
    @State private var importSummary: BackupImportSummary?
    @State private var showImportSummary = false
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var exportFormat: BackupFormat = .json
    @State private var didLoad = false

    init(backup: BackupService) {
        self.backup = backup
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                exportSection
                importSection
                iCloudSection
                S6InlineMessage(
                    text: "Les sauvegardes incluent la bibliothèque, les catégories, les épisodes, l'historique, les extensions, les dépôts, les recherches enregistrées, les liens de tracking, les téléchargements (métadonnées) et les réglages. Les archives .zip embarquent aussi les scripts JavaScript et les paquets APK des extensions ; les jetons de tracking et les fichiers vidéo téléchargés ne sont jamais exportés.",
                    systemImage: "lock.shield.fill",
                    tint: .blue
                )
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Sauvegardes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    backup.refreshICloudBackups()
                } label: {
                    Label("Actualiser iCloud", systemImage: "arrow.clockwise.icloud")
                }
            }
        }
        .refreshable {
            await refreshBackups()
        }
        .task {
            if !didLoad {
                didLoad = true
                await refreshBackups()
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.json, .zip],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first {
                    confirmation = .importFile(url)
                }
            case let .failure(error):
                errorMessage = "Sélection du fichier impossible : \(error.localizedDescription)"
            }
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(
                get: { confirmation != nil },
                set: { presented in if !presented { confirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(confirmationButtonTitle, role: .destructive) {
                performConfirmation()
            }
            Button("Annuler", role: .cancel) {
                confirmation = nil
            }
        } message: {
            Text(confirmationMessage)
        }
        .alert("Restauration terminée", isPresented: $showImportSummary) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importSummary.map { summaryText($0) } ?? "")
        }
        .sheet(item: $shareItem) { item in
            S6ActivityView(items: [item.url])
        }
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
    }

    // MARK: Export

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Exporter", subtitle: "Créer une sauvegarde complète de l'application")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Format d'export", selection: $exportFormat) {
                        ForEach(BackupFormat.allCases) { format in
                            Text(formatTitle(format)).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("Le format JSON est lisible et léger. Le format ZIP ajoute les scripts des extensions installées dans une archive.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        exportAndShare()
                    } label: {
                        Label("Exporter et partager", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        exportToICloud()
                    } label: {
                        Label("Enregistrer dans iCloud Drive", systemImage: "icloud.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    if backup.isBusy {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Opération en cours…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Import

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Importer", subtitle: "Restaurer une sauvegarde Tachianime")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choisissez un fichier .json ou .zip exporté depuis Tachianime. Les données actuelles de la bibliothèque, des catégories, de l'historique, des extensions et des réglages seront remplacées par le contenu de la sauvegarde.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 8) {
                            if isImporting {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Label("Choisir un fichier de sauvegarde", systemImage: "folder")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isImporting)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: iCloud

    private var iCloudSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Sauvegardes iCloud",
                subtitle: backup.iCloudBackups.isEmpty ? "Aucune sauvegarde détectée" : "\(backup.iCloudBackups.count) fichier(s)"
            )
            if backup.iCloudBackups.isEmpty {
                GlassCard(padding: 14, cornerRadius: 20) {
                    Text("Les sauvegardes enregistrées dans iCloud Drive depuis l'application apparaissent ici. Vous pouvez aussi exporter vers l'app Fichiers ou iCloud Drive avec la feuille de partage.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(backup.iCloudBackups) { file in
                    iCloudRow(file)
                }
            }
        }
    }

    private func iCloudRow(_ file: BackupFile) -> some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: iconName(for: file))
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text(fileSubtitle(file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                HStack(spacing: 8) {
                    Button {
                        confirmation = .restoreFile(file)
                    } label: {
                        Label("Restaurer", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isImporting)

                    Button(role: .destructive) {
                        confirmation = .deleteFile(file)
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isImporting)

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Confirmation text

    private var confirmationTitle: String {
        switch confirmation {
        case .importFile:
            return "Importer cette sauvegarde ?"
        case let .restoreFile(file):
            return "Restaurer « \(file.name) » ?"
        case let .deleteFile(file):
            return "Supprimer « \(file.name) » ?"
        case .none:
            return ""
        }
    }

    private var confirmationButtonTitle: String {
        switch confirmation {
        case .importFile:
            return "Remplacer et importer"
        case .restoreFile:
            return "Remplacer et restaurer"
        case .deleteFile:
            return "Supprimer"
        case .none:
            return "Confirmer"
        }
    }

    private var confirmationMessage: String {
        switch confirmation {
        case .importFile, .restoreFile:
            return "La bibliothèque, les catégories, l'historique, les extensions et les réglages actuels seront remplacés par le contenu de la sauvegarde. Cette action est irréversible."
        case .deleteFile:
            return "Le fichier de sauvegarde sera supprimé de iCloud Drive."
        case .none:
            return ""
        }
    }

    // MARK: Actions

    @MainActor
    private func refreshBackups() async {
        backup.refreshICloudBackups()
    }

    private func formatTitle(_ format: BackupFormat) -> String {
        format == .json ? "JSON" : "ZIP"
    }

    private func exportAndShare() {
        do {
            let url = try backup.exportBackup(format: exportFormat)
            shareItem = S6ShareItem(url: url)
        } catch {
            errorMessage = s6Message(error)
        }
    }

    private func exportToICloud() {
        do {
            let url = try backup.exportBackupToICloud(format: exportFormat)
            backup.refreshICloudBackups()
            noticeMessage = "Sauvegarde enregistrée dans iCloud Drive : \(url.lastPathComponent)."
        } catch let error as BackupError {
            if case .iCloudUnavailable = error {
                noticeMessage = "iCloud Drive n'est pas disponible pour cette installation. Utilisez « Exporter et partager » puis choisissez « Enregistrer dans Fichiers » pour déposer la sauvegarde dans iCloud Drive."
            } else {
                errorMessage = s6Message(error)
            }
        } catch {
            errorMessage = s6Message(error)
        }
    }

    private func performConfirmation() {
        guard let action = confirmation else { return }
        confirmation = nil
        switch action {
        case let .importFile(url):
            runImport(from: url, securityScoped: true)
        case let .restoreFile(file):
            runImport(from: file.url, securityScoped: false)
        case let .deleteFile(file):
            do {
                try backup.deleteICloudBackup(file)
                backup.refreshICloudBackups()
                noticeMessage = "Sauvegarde supprimée de iCloud Drive."
            } catch {
                errorMessage = s6Message(error)
            }
        }
    }

    private func runImport(from url: URL, securityScoped: Bool) {
        guard !isImporting else { return }
        isImporting = true
        errorMessage = nil
        Task { @MainActor in
            let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let summary = try await backup.importBackup(from: url)
                await env.reloadAll()
                backup.refreshICloudBackups()
                importSummary = summary
                showImportSummary = true
            } catch {
                errorMessage = s6Message(error)
            }
            isImporting = false
        }
    }

    private func summaryText(_ summary: BackupImportSummary) -> String {
        var lines: [String] = []
        lines.append("Bibliothèque : \(summary.anime) animé(s), \(summary.episodes) épisode(s)")
        lines.append("Catégories : \(summary.categories)")
        lines.append("Historique : \(summary.history) entrée(s)")
        lines.append("Extensions : \(summary.extensions) · Dépôts : \(summary.repositories)")
        if summary.skippedExtensions > 0 {
            lines.append("Extensions ignorées (archive APK absente ou illisible) : \(summary.skippedExtensions)")
        }
        lines.append("Recherches sauvegardées : \(summary.savedSearches)")
        lines.append("Trackers : \(summary.trackerLinks) lien(s)")
        lines.append("Téléchargements : \(summary.downloads)")
        lines.append("Réglages : \(summary.settings)")
        return lines.joined(separator: "\n")
    }

    private func iconName(for file: BackupFile) -> String {
        let lower = file.name.lowercased()
        if lower.hasSuffix(".zip") { return "doc.zipper" }
        return "doc.text"
    }

    private func fileSubtitle(_ file: BackupFile) -> String {
        var parts: [String] = []
        if let createdAt = file.createdAt {
            parts.append(S6Format.dateTime(createdAt))
        }
        if let size = file.sizeBytes {
            parts.append(S6Format.bytes(size))
        }
        if parts.isEmpty {
            parts.append("Sauvegarde Tachianime")
        }
        return parts.joined(separator: " · ")
    }
}
