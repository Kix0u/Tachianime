import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Backup and restore screen: `.tachibk` Protobuf archives and readable JSON exports,
/// granular section selection, iCloud Drive / local storage and scheduled automatic backups.
struct BackupView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        BackupContent(backup: env.backup, settings: env.settings)
    }
}

private enum BackupConfirmation: Identifiable {
    case importFile(URL)
    case restoreFile(BackupFile, isICloud: Bool)
    case deleteFile(BackupFile, isICloud: Bool)

    var id: String {
        switch self {
        case let .importFile(url): return "import:\(url.path)"
        case let .restoreFile(file, _): return "restore:\(file.url.path)"
        case let .deleteFile(file, _): return "delete:\(file.url.path)"
        }
    }
}

private struct BackupReportItem: Identifiable {
    let id = UUID()
    let summary: BackupImportSummary
}

private struct BackupContent: View {
    @ObservedObject var backup: BackupService
    @ObservedObject var settings: AppSettings
    @EnvironmentObject private var env: AppEnvironment

    @State private var exportFormat: BackupFormat = .tachibk
    @State private var sections: BackupSections = .all
    @State private var restoreMode: BackupRestoreMode = .replace
    @State private var shareItem: S6ShareItem?
    @State private var showFileImporter = false
    @State private var confirmation: BackupConfirmation?
    @State private var isImporting = false
    @State private var reportItem: BackupReportItem?
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var didLoad = false

    init(backup: BackupService, settings: AppSettings) {
        self.backup = backup
        self.settings = settings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                exportSection
                sectionsSection
                importSection
                automaticSection
                backupsSection(title: "Sauvegardes iCloud", subtitle: iCloudSubtitle, files: backup.iCloudBackups, isICloud: true)
                backupsSection(title: "Sauvegardes locales", subtitle: localSubtitle, files: backup.localBackups, isICloud: false)
                S6InlineMessage(
                    text: "Les sauvegardes incluent les sections sélectionnées de la bibliothèque, des catégories, des épisodes, de l'historique, des correspondances de trackers, des extensions (paquets APK et dépôts), des préférences d'extensions et des réglages. Les jetons OAuth des trackers et les fichiers vidéo téléchargés ne sont jamais exportés.",
                    systemImage: "lock.shield.fill",
                    tint: .blue
                )
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Sauvegarde et restauration")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    refreshLists()
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
            }
        }
        .refreshable {
            refreshLists()
        }
        .task {
            if !didLoad {
                didLoad = true
                refreshLists()
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: importTypes,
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
            Button(confirmationButtonTitle, role: confirmationIsDestructive ? ButtonRole.destructive : nil) {
                performConfirmation()
            }
            Button("Annuler", role: .cancel) {
                confirmation = nil
            }
        } message: {
            Text(confirmationMessage)
        }
        .sheet(item: $shareItem) { item in
            S6ActivityView(items: [item.url])
        }
        .sheet(item: $reportItem) { item in
            BackupReportSheet(summary: item.summary)
        }
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
    }

    // MARK: - Export

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Exporter", subtitle: "Créer une sauvegarde de l'application")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Format d'export", selection: $exportFormat) {
                        ForEach(BackupFormat.allCases) { format in
                            Text(format.title).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(exportFormat.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if exportFormat == .tachibk {
                        HStack(spacing: 8) {
                            Image(systemName: "shippingbox.fill")
                                .foregroundStyle(Color.accentColor)
                            Text("Archive Protobuf compressée en gzip (.tachibk), lue et écrite avec SwiftProtobuf.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        exportAndShare()
                    } label: {
                        Label("Exporter et partager", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(backup.isBusy || sections.isEmpty)

                    Button {
                        exportToICloud()
                    } label: {
                        Label("Enregistrer dans iCloud Drive", systemImage: "icloud.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(backup.isBusy || sections.isEmpty)

                    Button {
                        exportLocally()
                    } label: {
                        Label("Enregistrer localement", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(backup.isBusy || sections.isEmpty)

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

    // MARK: - Sections

    private var sectionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Sections",
                subtitle: "\(selectedSectionCount) / \(BackupSections.ordered.count) sélectionnée(s)",
                actionTitle: allSectionsSelected ? "Tout désélectionner" : "Tout sélectionner",
                action: toggleAllSections
            )
            GlassCard(padding: 12, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(BackupSections.ordered, id: \.rawValue) { section in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: section.systemImage)
                                .font(.callout)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title)
                                    .font(.subheadline.weight(.medium))
                                Text(section.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Toggle("", isOn: sectionBinding(section))
                                .labelsHidden()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Import

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Restaurer", subtitle: "Importer une sauvegarde .tachibk, .proto.gz ou .json")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Mode de restauration", selection: $restoreMode) {
                        ForEach(BackupRestoreMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(restoreMode.explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Seules les sections cochées ci-dessus sont restaurées. La restauration s'effectue dans une transaction unique : en cas d'erreur, la base de données reste inchangée.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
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
                    .buttonStyle(.borderedProminent)
                    .disabled(isImporting || backup.isBusy || sections.isEmpty)

                    Text("Formats acceptés : .tachibk (Protobuf gzip), .proto.gz, .json, archives ZIP héritées.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Automatic backup

    private var automaticSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Sauvegarde automatique", subtitle: "Planifiée au lancement de l'application")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { settings.backupAutoEnabled },
                        set: { settings.backupAutoEnabled = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sauvegarde automatique complète")
                                .font(.subheadline.weight(.medium))
                            Text("Crée une archive .tachibk avec toutes les sections.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("Fréquence", selection: Binding(
                        get: { settings.backupAutoIntervalDays },
                        set: { settings.backupAutoIntervalDays = $0 }
                    )) {
                        Text("Chaque jour").tag(1)
                        Text("Tous les 3 jours").tag(3)
                        Text("Chaque semaine").tag(7)
                        Text("Tous les 14 jours").tag(14)
                        Text("Chaque mois").tag(30)
                    }
                    .disabled(!settings.backupAutoEnabled)

                    Toggle(isOn: Binding(
                        get: { settings.backupAutoICloud },
                        set: { settings.backupAutoICloud = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stocker dans iCloud Drive")
                                .font(.subheadline.weight(.medium))
                            Text("Si iCloud Drive est indisponible, la sauvegarde va dans le dossier local de l'application.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!settings.backupAutoEnabled)

                    if let last = settings.backupAutoLastRun {
                        Label("Dernière sauvegarde automatique : \(S6Format.dateTime(last))", systemImage: "clock.arrow.circlepath")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Aucune sauvegarde automatique effectuée pour le moment.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        runScheduledBackupNow()
                    } label: {
                        Label("Exécuter maintenant", systemImage: "clock.arrow.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Backup lists

    private func backupsSection(title: String, subtitle: String, files: [BackupFile], isICloud: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, subtitle: subtitle)
            if files.isEmpty {
                GlassCard(padding: 14, cornerRadius: 20) {
                    Text(isICloud
                         ? "Les sauvegardes enregistrées dans iCloud Drive depuis l'application apparaissent ici. Vous pouvez aussi exporter vers l'application Fichiers avec la feuille de partage."
                         : "Les sauvegardes enregistrées localement dans Documents/Tachianime/Backups apparaissent ici.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(files) { file in
                    backupRow(file, isICloud: isICloud)
                }
            }
        }
    }

    private func backupRow(_ file: BackupFile, isICloud: Bool) -> some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: file.isProtobuf ? "shippingbox.fill" : "doc.text.fill")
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
                        confirmation = .restoreFile(file, isICloud: isICloud)
                    } label: {
                        Label("Restaurer", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isImporting || backup.isBusy)

                    Button {
                        shareItem = S6ShareItem(url: file.url)
                    } label: {
                        Label("Partager", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer(minLength: 0)

                    Button(role: .destructive) {
                        confirmation = .deleteFile(file, isICloud: isICloud)
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isImporting || backup.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Computed strings and bindings

    private var selectedSectionCount: Int {
        BackupSections.ordered.filter { sections.contains($0) }.count
    }

    private var allSectionsSelected: Bool {
        selectedSectionCount == BackupSections.ordered.count
    }

    private var importTypes: [UTType] {
        var types: [UTType] = [.json, .gzip, .zip, .data]
        if let tachibk = UTType(filenameExtension: "tachibk") {
            types.insert(tachibk, at: 0)
        }
        return types
    }

    private var iCloudSubtitle: String {
        backup.iCloudBackups.isEmpty ? "Aucune sauvegarde détectée" : "\(backup.iCloudBackups.count) fichier(s)"
    }

    private var localSubtitle: String {
        backup.localBackups.isEmpty ? "Aucune sauvegarde locale" : "\(backup.localBackups.count) fichier(s)"
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .importFile: return "Restaurer cette sauvegarde ?"
        case let .restoreFile(file, _): return "Restaurer « \(file.name) » ?"
        case let .deleteFile(file, _): return "Supprimer « \(file.name) » ?"
        case .none: return ""
        }
    }

    private var confirmationButtonTitle: String {
        switch confirmation {
        case .importFile, .restoreFile:
            return restoreMode == .replace ? "Remplacer et restaurer" : "Fusionner et restaurer"
        case .deleteFile:
            return "Supprimer"
        case .none:
            return "Confirmer"
        }
    }

    private var confirmationIsDestructive: Bool {
        switch confirmation {
        case .deleteFile:
            return true
        case .importFile, .restoreFile:
            return restoreMode == .replace
        case .none:
            return false
        }
    }

    private var confirmationMessage: String {
        switch confirmation {
        case .importFile, .restoreFile:
            if restoreMode == .replace {
                return "Les données actuelles des sections sélectionnées seront remplacées par le contenu de la sauvegarde. Cette action est irréversible."
            }
            return "Le contenu de la sauvegarde sera fusionné avec vos données actuelles. Les doublons sont fusionnés sans suppression."
        case .deleteFile:
            return "Le fichier de sauvegarde sera supprimé définitivement."
        case .none:
            return ""
        }
    }

    private func sectionBinding(_ section: BackupSections) -> Binding<Bool> {
        Binding(
            get: { sections.contains(section) },
            set: { enabled in
                if enabled {
                    sections.insert(section)
                } else {
                    sections.remove(section)
                }
            }
        )
    }

    private func toggleAllSections() {
        sections = allSectionsSelected ? [] : .all
    }

    // MARK: - Actions

    private func refreshLists() {
        backup.refreshICloudBackups()
        backup.refreshLocalBackups()
    }

    private func exportAndShare() {
        do {
            let url = try backup.exportBackup(format: exportFormat, sections: sections)
            shareItem = S6ShareItem(url: url)
        } catch {
            errorMessage = s6Message(error)
        }
    }

    private func exportToICloud() {
        do {
            let url = try backup.exportBackupToICloud(format: exportFormat, sections: sections)
            refreshLists()
            noticeMessage = "Sauvegarde enregistrée dans iCloud Drive : \(url.lastPathComponent)."
        } catch let error as BackupError {
            if case .iCloudUnavailable = error {
                noticeMessage = "iCloud Drive n'est pas disponible pour cette installation. Utilisez « Exporter et partager » puis « Enregistrer dans Fichiers », ou « Enregistrer localement »."
            } else {
                errorMessage = s6Message(error)
            }
        } catch {
            errorMessage = s6Message(error)
        }
    }

    private func exportLocally() {
        do {
            let url = try backup.exportBackupLocally(format: exportFormat, sections: sections)
            refreshLists()
            noticeMessage = "Sauvegarde enregistrée localement : \(url.lastPathComponent)."
        } catch {
            errorMessage = s6Message(error)
        }
    }

    private func runScheduledBackupNow() {
        Task { @MainActor in
            await backup.runScheduledBackupIfNeeded()
            refreshLists()
            if let error = backup.lastError, !error.isEmpty {
                errorMessage = error
            } else if let last = settings.backupAutoLastRun {
                noticeMessage = "Sauvegarde automatique effectuée : \(S6Format.dateTime(last))."
            } else {
                noticeMessage = "Activez d'abord la sauvegarde automatique pour planifier une archive."
            }
        }
    }

    private func performConfirmation() {
        guard let action = confirmation else { return }
        confirmation = nil
        switch action {
        case let .importFile(url):
            runImport(from: url, securityScoped: true)
        case let .restoreFile(file, _):
            runImport(from: file.url, securityScoped: file.isICloud)
        case let .deleteFile(file, isICloud):
            do {
                if isICloud {
                    try backup.deleteICloudBackup(file)
                } else {
                    try backup.deleteLocalBackup(file)
                }
                refreshLists()
                noticeMessage = "Sauvegarde supprimée."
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
                let summary = try await backup.importBackup(from: url, sections: sections, mode: restoreMode)
                await env.reloadAll()
                refreshLists()
                reportItem = BackupReportItem(summary: summary)
            } catch {
                errorMessage = s6Message(error)
            }
            isImporting = false
        }
    }

    private func fileSubtitle(_ file: BackupFile) -> String {
        var parts: [String] = []
        parts.append(file.isProtobuf ? "Protobuf gzip" : "JSON")
        if let createdAt = file.createdAt {
            parts.append(S6Format.dateTime(createdAt))
        }
        if let size = file.sizeBytes {
            parts.append(S6Format.bytes(size))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Report sheet

private struct BackupReportSheet: View {
    let summary: BackupImportSummary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GlassCard(padding: 14, cornerRadius: 20) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Restauration terminée", systemImage: "checkmark.seal.fill")
                                .font(.headline)
                                .foregroundStyle(.green)
                            if let format = summary.format {
                                Text("Format détecté : \(formatTitle(format))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("Les données ont été appliquées dans une transaction unique.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GlassCard(padding: 14, cornerRadius: 20) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Rapport détaillé")
                                .font(.headline)
                            reportRow("books.vertical.fill", "Animés restaurés", summary.anime)
                            reportRow("play.rectangle.fill", "Épisodes restaurés", summary.episodes)
                            reportRow("folder.fill", "Catégories restaurées", summary.categories)
                            reportRow("clock.arrow.circlepath", "Entrées d'historique", summary.history)
                            reportRow("chart.line.uptrend.xyaxis", "Suivis de trackers", summary.trackerLinks)
                            reportRow("puzzlepiece.extension.fill", "Extensions restaurées", summary.extensions)
                            if summary.skippedExtensions > 0 {
                                reportRow("exclamationmark.triangle.fill", "Extensions ignorées", summary.skippedExtensions, tint: .orange)
                            }
                            reportRow("externaldrive.fill", "Dépôts restaurés", summary.repositories)
                            reportRow("magnifyingglass", "Recherches enregistrées", summary.savedSearches)
                            reportRow("arrow.down.circle.fill", "Téléchargements (métadonnées)", summary.downloads)
                            reportRow("gearshape.fill", "Réglages restaurés", summary.settings)
                            reportRow("slider.horizontal.3", "Préférences d'extensions", summary.extensionPreferences)
                            Divider()
                            reportRow("arrow.triangle.merge", "Doublons fusionnés", summary.duplicatesMerged, tint: .blue)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !summary.errors.isEmpty {
                        GlassCard(padding: 14, cornerRadius: 20) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Erreurs et avertissements (\(summary.errors.count))", systemImage: "exclamationmark.triangle.fill")
                                    .font(.headline)
                                    .foregroundStyle(.orange)
                                ForEach(Array(summary.errors.enumerated()), id: \.offset) { _, message in
                                    Text("• \(message)")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Rapport de restauration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Terminer") { dismiss() }
                }
            }
        }
    }

    private func formatTitle(_ raw: String) -> String {
        switch raw {
        case BackupFileFormat.tachibk.rawValue: return "Protobuf compressé (.tachibk)"
        case BackupFileFormat.json.rawValue: return "JSON lisible"
        case BackupFileFormat.legacyZip.rawValue: return "Archive ZIP héritée"
        default: return raw
        }
    }

    private func reportRow(_ symbol: String, _ title: String, _ value: Int, tint: Color = .accentColor) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 22)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text("\(value)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
    }
}
