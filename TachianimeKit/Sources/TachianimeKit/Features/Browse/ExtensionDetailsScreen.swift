import Combine
import Foundation
import SwiftUI
import UIKit

private struct ExtensionDetailsRowButton: View {
    let title: String
    let systemImage: String
    var detail: String? = nil
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Details and actions of an installed APK extension: header, dynamic preferences,
/// interactive WebView, cookies, incognito switch, per-source toggles and uninstall.
struct ExtensionDetailsScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let extensionId: String

    @State private var metadata: ExtensionMetadata?
    @State private var preferenceCount: Int?
    @State private var showPreferences = false
    @State private var showUninstallConfirmation = false
    @State private var incognito = false
    @State private var disabledSourceKeys: Set<String> = []
    @State private var errorMessage: String?
    @State private var noticeMessage: String?

    private var manager: ExtensionManager { env.extensions }
    private var record: InstalledExtension? { manager.extensionRecord(id: extensionId) }

    private var sources: [RepositorySource] {
        guard let record else { return [] }
        if record.sources.isEmpty {
            return [RepositorySource(id: record.id, name: record.name, lang: record.lang, baseUrl: metadata?.baseUrl)]
        }
        return record.sources
    }

    private var hasPreferences: Bool {
        (preferenceCount ?? 0) > 0
    }

    private var preferenceSubtitle: String {
        guard let preferenceCount else { return "Chargement…" }
        if preferenceCount == 0 { return "Aucune préférence déclarée" }
        return "\(preferenceCount) réglage\(preferenceCount > 1 ? "s" : "")"
    }

    private var webURLString: String? {
        if let base = metadata?.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            return base
        }
        if let base = record?.sources
            .compactMap({ $0.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) {
            return base
        }
        return nil
    }

    private var activeSourcesCount: Int {
        guard let record else { return 0 }
        return sources.filter { source in
            let sourceId = source.id.isEmpty ? record.id : source.id
            return !disabledSourceKeys.contains(BrowsePreferences.sourceKey(extensionId: record.id, sourceId: sourceId))
        }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let record {
                    header(record)
                    actionsCard(record)
                    incognitoCard
                    sourcesSection(record)
                    uninstallButton
                } else {
                    AppEmptyState(
                        title: "Extension introuvable",
                        message: "Cette extension n'est plus installée sur l'appareil.",
                        systemImage: "puzzlepiece.extension"
                    )
                    .padding(.top, 24)
                }
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle(record?.name ?? "Extension")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let urlString = webURLString {
                        Button {
                            openWebView(urlString)
                        } label: {
                            Label("Ouvrir dans WebView", systemImage: "safari")
                        }
                    }
                    if let repo = record?.repositoryURL, !repo.isEmpty {
                        Button {
                            openWebView(repo)
                        } label: {
                            Label("Ouvrir le dépôt", systemImage: "building.columns")
                        }
                    }
                    if let record {
                        Button {
                            copyDebugInfo(record)
                        } label: {
                            Label("Copier les informations de débogage", systemImage: "doc.on.doc")
                        }
                    }
                    Button {
                        clearCookies()
                    } label: {
                        Label("Effacer les cookies", systemImage: "trash.slash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(Text("Actions de l'extension"))
            }
        }
        .sheet(isPresented: $showPreferences) {
            if let record {
                ExtensionPreferencesView(extensionId: record.id, extensionName: record.name)
                    .environmentObject(env)
            }
        }
        .alert("Désinstaller l'extension ?", isPresented: $showUninstallConfirmation) {
            Button("Désinstaller", role: .destructive) {
                uninstall()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("L'extension « \(record?.name ?? extensionId) » et ses préférences seront supprimées de l'appareil.")
        }
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
        .onAppear {
            reloadLocalPreferences()
        }
        .onReceive(NotificationCenter.default.publisher(for: BrowsePreferences.didChangeNotification)) { _ in
            reloadLocalPreferences()
        }
        .task(id: extensionId) {
            await loadDetails()
        }
    }

    // MARK: - Header

    private func header(_ record: InstalledExtension) -> some View {
        GlassCard(padding: 16, cornerRadius: 22) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    S6ExtensionIcon(
                        name: record.name,
                        iconURL: record.icon.flatMap { URL(string: $0) },
                        size: 64
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.name)
                            .font(.title3.weight(.bold))
                            .lineLimit(2)
                        Text(packageLabel(record))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        HStack(spacing: 6) {
                            PillBadge(text: "v\(record.version)", systemImage: "tag.fill")
                            if let code = record.versionCode {
                                PillBadge(text: "code \(code)", tint: .secondary)
                            }
                            PillBadge(
                                text: BrowseTabSupport.languageShortLabel(record.lang),
                                systemImage: "globe",
                                tint: .blue
                            )
                        }
                    }
                }

                HStack(spacing: 6) {
                    if record.isDalvik {
                        PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                    }
                    if record.nsfw {
                        PillBadge(text: "18+", tint: .pink)
                    }
                    if !record.enabled {
                        PillBadge(text: "Désactivée", systemImage: "pause.circle.fill", tint: .orange)
                    }
                    if BrowsePreferences.isIncognito(extensionId: record.id) {
                        PillBadge(text: "Incognito", systemImage: "eye.slash.fill", tint: .purple)
                    }
                    Spacer(minLength: 0)
                }

                if let summary = record.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let repo = record.repositoryURL, !repo.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "building.columns")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(repositoryName(for: repo))
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text(repositoryHost(repo))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func actionsCard(_ record: InstalledExtension) -> some View {
        GlassCard(padding: 4, cornerRadius: 20) {
            VStack(spacing: 0) {
                ExtensionDetailsRowButton(
                    title: "Préférences de l'extension",
                    systemImage: "slider.horizontal.3",
                    detail: preferenceSubtitle
                ) {
                    showPreferences = true
                }
                Divider().padding(.leading, 46)
                ExtensionDetailsRowButton(
                    title: "Ouvrir dans WebView",
                    systemImage: "safari",
                    detail: webURLString == nil ? "Aucune URL de source déclarée" : webURLString,
                    isEnabled: webURLString != nil
                ) {
                    if let urlString = webURLString {
                        openWebView(urlString)
                    }
                }
                Divider().padding(.leading, 46)
                ExtensionDetailsRowButton(
                    title: "Effacer les cookies",
                    systemImage: "trash.slash",
                    detail: "Vide les cookies partagés avec le client réseau"
                ) {
                    clearCookies()
                }
                Divider().padding(.leading, 46)
                ExtensionDetailsRowButton(
                    title: "Copier les informations de débogage",
                    systemImage: "doc.on.doc",
                    detail: nil
                ) {
                    copyDebugInfo(record)
                }
            }
        }
    }

    private var incognitoCard: some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            Toggle(
                isOn: Binding(
                    get: { incognito },
                    set: { newValue in
                        incognito = newValue
                        BrowsePreferences.setIncognito(extensionId: extensionId, enabled: newValue)
                        TachiHaptics.selection()
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mode incognito")
                        .font(.subheadline.weight(.semibold))
                    Text("Met en pause l'historique de lecture pour cette extension.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(Color.accentColor)
        }
    }

    // MARK: - Sources

    private func sourcesSection(_ record: InstalledExtension) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Sources",
                subtitle: "\(activeSourcesCount) active(s) sur \(sources.count)"
            )
            if sources.count > 1 {
                HStack(spacing: 8) {
                    Button("Tout activer") {
                        setAllSources(true)
                    }
                    .font(.footnote.weight(.semibold))

                    Button("Tout désactiver") {
                        setAllSources(false)
                    }
                    .font(.footnote.weight(.semibold))

                    Spacer()
                }
            }
            if sources.isEmpty {
                GlassCard(padding: 14, cornerRadius: 18) {
                    Text("Cette extension ne déclare aucune source.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                GlassCard(padding: 4, cornerRadius: 20) {
                    VStack(spacing: 0) {
                        ForEach(sources.indices, id: \.self) { index in
                            if index > 0 {
                                Divider().padding(.leading, 14)
                            }
                            let source = sources[index]
                            sourceRow(record: record, source: source)
                        }
                    }
                }
            }
        }
    }

    private func sourceRow(record: InstalledExtension, source: RepositorySource) -> some View {
        let sourceId = source.id.isEmpty ? record.id : source.id
        let identifier = BrowsePreferences.sourceKey(extensionId: record.id, sourceId: sourceId)
        let isEnabled = !disabledSourceKeys.contains(identifier)
        let title = source.name.isEmpty ? record.name : source.name
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(sourceId)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    PillBadge(
                        text: BrowseTabSupport.languageShortLabel(source.lang ?? record.lang),
                        systemImage: "globe",
                        tint: .blue
                    )
                    if let base = source.baseUrl, !base.isEmpty {
                        Text(base)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            Spacer(minLength: 8)
            if hasPreferences {
                Button {
                    showPreferences = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 32, height: 32)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Préférences de \(title)"))
            }
            Toggle(
                "",
                isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        BrowsePreferences.setSourceEnabled(
                            extensionId: record.id,
                            sourceId: sourceId,
                            enabled: newValue
                        )
                        reloadLocalPreferences()
                        TachiHaptics.selection()
                    }
                )
            )
            .labelsHidden()
            .tint(Color.accentColor)
            .accessibilityLabel(Text("Activer \(title)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var uninstallButton: some View {
        Button(role: .destructive) {
            showUninstallConfirmation = true
        } label: {
            Label("Désinstaller l'extension", systemImage: "trash")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.red)
        .glassSurface(cornerRadius: 16)
    }

    // MARK: - Formatting helpers

    private func packageLabel(_ record: InstalledExtension) -> String {
        if let pkg = record.packageName?.trimmingCharacters(in: .whitespacesAndNewlines), !pkg.isEmpty {
            return pkg
        }
        return record.id
    }

    private func repositoryName(for repositoryURL: String) -> String {
        if let repo = manager.repositories.first(where: { $0.url == repositoryURL }) {
            return repo.name
        }
        return repositoryHost(repositoryURL)
    }

    private func repositoryHost(_ repositoryURL: String) -> String {
        if let host = URL(string: repositoryURL)?.host, !host.isEmpty {
            return host
        }
        return repositoryURL
    }

    // MARK: - Preferences state

    private func reloadLocalPreferences() {
        disabledSourceKeys = BrowsePreferences.stringSet(forKey: BrowsePreferences.Key.disabledSources)
        incognito = BrowsePreferences.isIncognito(extensionId: extensionId)
    }

    private func setAllSources(_ enabled: Bool) {
        guard let record else { return }
        for source in sources {
            let sourceId = source.id.isEmpty ? record.id : source.id
            BrowsePreferences.setSourceEnabled(extensionId: record.id, sourceId: sourceId, enabled: enabled)
        }
        reloadLocalPreferences()
        TachiHaptics.selection()
    }

    // MARK: - Actions

    private func openWebView(_ urlString: String) {
        WebViewBridgeController.shared.present(url: urlString, userAgent: nil, headers: [:])
    }

    private func clearCookies() {
        manager.clearCookies()
        noticeMessage = "Cookies effacés pour toutes les sources."
    }

    private func copyDebugInfo(_ record: InstalledExtension) {
        var lines: [String] = []
        lines.append("Nom : \(record.name)")
        lines.append("Identifiant : \(record.id)")
        lines.append("Paquet : \(packageLabel(record))")
        var versionLine = "Version : \(record.version)"
        if let code = record.versionCode {
            versionLine += " (code \(code))"
        }
        lines.append(versionLine)
        lines.append("Langue : \(record.lang)")
        lines.append("NSFW : \(record.nsfw ? "oui" : "non")")
        lines.append("Type : \(record.isDalvik ? "APK / Dalvik" : "inconnu")")
        lines.append("Activée : \(record.enabled ? "oui" : "non")")
        if let repo = record.repositoryURL {
            lines.append("Dépôt : \(repo)")
        }
        if let path = record.apkPath {
            lines.append("Archive : \(path)")
        }
        if let sha = record.sha256 {
            lines.append("SHA-256 : \(sha)")
        }
        lines.append("Sources : \(sources.count)")
        for source in sources {
            let name = source.name.isEmpty ? record.name : source.name
            lines.append("  - \(name) [\(source.id)] (\(source.lang ?? record.lang))")
        }
        UIPasteboard.general.string = lines.joined(separator: "\n")
        noticeMessage = "Informations de débogage copiées dans le presse-papiers."
    }

    private func uninstall() {
        do {
            try manager.uninstall(id: extensionId)
            TachiHaptics.success()
            dismiss()
        } catch {
            errorMessage = s6Message(error)
        }
    }

    @MainActor
    private func loadDetails() async {
        metadata = await manager.metadata(for: extensionId)
        do {
            let fields = try await manager.preferenceFields(for: extensionId)
            preferenceCount = fields.count
        } catch {
            preferenceCount = 0
        }
    }
}
