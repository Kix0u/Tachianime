import Foundation
import SwiftUI

/// Sheet used from an anime detail screen to manage tracker links and sync.
struct TrackingSheetView: View {
    @EnvironmentObject private var env: AppEnvironment
    private let anime: Anime

    init(anime: Anime) {
        self.anime = anime
    }

    var body: some View {
        S6TrackingContent(anime: anime, trackers: env.trackers)
    }
}

private struct S6TrackingContent: View {
    let anime: Anime
    @ObservedObject var trackers: TrackerManager

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTracker: TrackerService = .anilist
    @State private var searchQuery = ""
    @State private var remoteResults: [RemoteTrackerResult] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchToken = 0
    @State private var linkingId: String?
    @State private var errorMessage: String?
    @State private var didInit = false

    init(anime: Anime, trackers: TrackerManager) {
        self.anime = anime
        self.trackers = trackers
    }

    private var authenticatedTrackers: [TrackerService] {
        TrackerService.allCases.filter { trackers.isAuthenticated($0) }
    }

    private var links: [TrackerLink] {
        let order = Dictionary(uniqueKeysWithValues: TrackerService.allCases.enumerated().map { ($1, $0) })
        return trackers.links(for: anime.id).sorted { lhs, rhs in
            (order[lhs.tracker] ?? 0) < (order[rhs.tracker] ?? 0)
        }
    }

    private var availableTrackers: [TrackerService] {
        let linked = Set(links.map(\.tracker))
        return authenticatedTrackers.filter { !linked.contains($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                linkedSection
                addSection
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Suivi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Fermer") { dismiss() }
            }
        }
        .s6ErrorAlert($errorMessage)
        .onAppear {
            initializeIfNeeded()
        }
        .onChange(of: trackers.accounts) { _, _ in
            reconcileSelection()
        }
        .onChange(of: trackers.links) { _, _ in
            reconcileSelection()
        }
        .onChange(of: selectedTracker) { _, _ in
            // Results from the previous service must never be linked to the newly selected one.
            invalidateSearch()
        }
    }

    // MARK: Linked trackers

    private var linkedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Trackers associés",
                subtitle: links.isEmpty ? "Aucun" : "\(links.count) tracker(s)"
            )
            if links.isEmpty {
                Text("Aucun tracker associé à cet animé. Ajoutez-en un ci-dessous pour synchroniser votre progression, votre statut et vos notes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(cornerRadius: 16)
            } else {
                ForEach(links) { link in
                    S6LinkEditorCard(link: link, trackers: trackers)
                }
            }
        }
    }

    // MARK: Add tracker

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Ajouter un tracker",
                subtitle: availableTrackers.isEmpty ? nil : "Recherchez la fiche correspondante"
            )
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    if authenticatedTrackers.isEmpty {
                        Text("Connectez-vous d'abord à un tracker dans Réglages › Trackers.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if availableTrackers.isEmpty {
                        Text("Cet animé est déjà associé à tous vos trackers connectés.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Service", selection: $selectedTracker) {
                            ForEach(availableTrackers) { service in
                                Text(service.displayName).tag(service)
                            }
                        }
                        .pickerStyle(.menu)

                        HStack(spacing: 8) {
                            TextField("Titre à rechercher", text: $searchQuery)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .onSubmit { searchRemote() }
                            Button {
                                searchRemote()
                            } label: {
                                if isSearching {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "magnifyingglass")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isSearching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityLabel("Rechercher sur le tracker")
                        }

                        if isSearching {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Recherche sur \(selectedTracker.displayName)…")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } else if hasSearched && remoteResults.isEmpty {
                            Text("Aucun résultat sur \(selectedTracker.displayName). Essayez un autre titre.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if !remoteResults.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(remoteResults) { result in
                                    remoteRow(result)
                                    if result.id != remoteResults.last?.id {
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func remoteRow(_ result: RemoteTrackerResult) -> some View {
        HStack(spacing: 10) {
            RemoteImage(
                url: result.coverURL.flatMap { URL(string: $0) },
                contentMode: .fill,
                placeholderSymbol: "photo"
            )
            .frame(width: 44, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(result.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(remoteSubtitle(result))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if linkingId == result.remoteId {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Lier") {
                    link(result)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(linkingId != nil)
            }
        }
    }

    private func remoteSubtitle(_ result: RemoteTrackerResult) -> String {
        var parts: [String] = []
        if let format = result.format, !format.isEmpty { parts.append(format) }
        if let year = result.year { parts.append(String(year)) }
        if let episodes = result.episodes, episodes > 0 { parts.append("\(episodes) ép.") }
        if parts.isEmpty {
            parts.append("\(selectedTracker.displayName) #\(result.remoteId)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private func initializeIfNeeded() {
        guard !didInit else { return }
        didInit = true
        if searchQuery.isEmpty {
            searchQuery = anime.title
        }
        reconcileSelection()
    }

    private func reconcileSelection() {
        guard !availableTrackers.contains(selectedTracker) else { return }
        if let first = availableTrackers.first {
            selectedTracker = first
        } else if let firstAuth = authenticatedTrackers.first {
            selectedTracker = firstAuth
        }
    }

    private func invalidateSearch() {
        searchToken += 1
        isSearching = false
        hasSearched = false
        remoteResults = []
    }

    private func searchRemote() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let service = selectedTracker
        searchToken += 1
        let token = searchToken
        isSearching = true
        hasSearched = false
        remoteResults = []
        Task { @MainActor in
            do {
                let results = try await trackers.searchRemote(tracker: service, query: trimmed)
                guard token == searchToken else { return }
                remoteResults = results
                hasSearched = true
                isSearching = false
            } catch {
                guard token == searchToken else { return }
                errorMessage = s6Message(error)
                isSearching = false
            }
        }
    }

    private func link(_ result: RemoteTrackerResult) {
        let service = selectedTracker
        guard linkingId == nil else { return }
        linkingId = result.remoteId
        Task { @MainActor in
            do {
                _ = try await trackers.link(anime: anime, tracker: service, remote: result)
                remoteResults = []
                hasSearched = false
                linkingId = nil
                reconcileSelection()
            } catch {
                linkingId = nil
                errorMessage = s6Message(error)
            }
        }
    }
}

// MARK: - Link editor card

private struct S6LinkEditorCard: View {
    let link: TrackerLink
    @ObservedObject var trackers: TrackerManager

    @State private var status: TrackerStatus = .current
    @State private var score: Double = 0
    @State private var progress: Int = 0
    @State private var enabled = true
    @State private var isBusy = false
    @State private var localError: String?
    @State private var loadedLinkID: String?

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 11) {
                header
                Picker("Statut", selection: $status) {
                    ForEach(TrackerStatus.allCases) { item in
                        Label(item.displayName, systemImage: item.systemImage).tag(item)
                    }
                }
                Stepper(value: $score, in: 0...link.tracker.maximumScore, step: link.tracker.defaultScoreStep) {
                    HStack {
                        Text("Score")
                        Spacer()
                        Text("\(S6Format.scoreLabel(score)) / \(Int(link.tracker.maximumScore))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Stepper(value: $progress, in: 0...progressUpperBound) {
                    HStack {
                        Text("Progression")
                        Spacer()
                        Text(progressText)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Toggle("Synchroniser ce tracker", isOn: $enabled)

                if let localError, !localError.isEmpty {
                    S6InlineMessage(text: localError)
                }

                Button {
                    saveAndSync()
                } label: {
                    HStack(spacing: 6) {
                        if isBusy {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text("Enregistrer et synchroniser")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)

                HStack(spacing: 8) {
                    Button {
                        pullRemote()
                    } label: {
                        Label("Récupérer", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)

                    Button(role: .destructive) {
                        unlink()
                    } label: {
                        Label("Détacher", systemImage: "link.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)

                    Spacer(minLength: 0)
                }

                if let synced = link.lastSyncedAt {
                    Text("Dernière synchronisation : \(S6Format.relative(synced))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            loadIfNeeded()
        }
        .onChange(of: link) { _, newLink in
            apply(newLink)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(hex: link.tracker.colorHex))
                Text(link.tracker.shortName)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(link.remoteTitle?.isEmpty == false ? link.remoteTitle! : link.tracker.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text("\(link.tracker.displayName) · ID \(link.remoteId)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if link.enabled {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Lien actif")
            } else {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Lien en pause")
            }
        }
    }

    private var progressUpperBound: Int {
        max(link.totalEpisodes ?? 9999, 1)
    }

    private var progressText: String {
        if let total = link.totalEpisodes, total > 0 {
            return "\(progress) / \(total)"
        }
        return "\(progress) épisode(s)"
    }

    private func loadIfNeeded() {
        if loadedLinkID != link.id {
            apply(link)
        }
    }

    private func apply(_ source: TrackerLink) {
        status = source.status
        score = source.score
        progress = source.progress
        enabled = source.enabled
        loadedLinkID = source.id
    }

    private func saveAndSync() {
        guard !isBusy else { return }
        isBusy = true
        localError = nil
        var updated = link
        updated.status = status
        updated.score = min(max(score, 0), link.tracker.maximumScore)
        updated.progress = max(0, progress)
        updated.enabled = enabled
        if updated.progress > 0, updated.startDate == nil {
            updated.startDate = Date()
        }
        if updated.status == .completed {
            updated.finishDate = updated.finishDate ?? Date()
            if let total = updated.totalEpisodes, total > 0 {
                updated.progress = max(updated.progress, total)
            }
        } else {
            updated.finishDate = nil
        }

        Task { @MainActor in
            do {
                try await trackers.updateLink(updated, push: true)
                localError = nil
            } catch {
                localError = s6Message(error)
            }
            isBusy = false
        }
    }

    private func pullRemote() {
        guard !isBusy else { return }
        isBusy = true
        localError = nil
        let current = link
        Task { @MainActor in
            do {
                let pulled = try await trackers.pull(link: current)
                apply(pulled)
            } catch {
                localError = s6Message(error)
            }
            isBusy = false
        }
    }

    private func unlink() {
        guard !isBusy else { return }
        isBusy = true
        localError = nil
        let animeId = link.animeId
        let service = link.tracker
        Task { @MainActor in
            do {
                try trackers.unlink(animeId: animeId, tracker: service)
            } catch {
                localError = s6Message(error)
            }
            isBusy = false
        }
    }
}
