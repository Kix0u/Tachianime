import Foundation
import SwiftUI

/// Tracking sheet opened from an anime detail screen: lists linked services, live status /
/// episode progress / score / date controls and "Ajouter le suivi" buttons for other services.
struct TrackSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    let anime: Anime

    init(anime: Anime) {
        self.anime = anime
    }

    var body: some View {
        TrackSheetContent(
            anime: anime,
            trackers: env.trackers,
            settings: env.settings,
            library: env.library
        )
    }
}

// MARK: - Sheet content

private struct TrackSearchTarget: Identifiable {
    let id = UUID()
    let tracker: TrackerService
    let existingLink: TrackerLink?
}

private struct TrackSheetContent: View {
    let anime: Anime
    @ObservedObject var trackers: TrackerManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var library: LibraryStore

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var searchTarget: TrackSearchTarget?
    @State private var noticeMessage: String?
    @State private var errorMessage: String?

    init(anime: Anime, trackers: TrackerManager, settings: AppSettings, library: LibraryStore) {
        self.anime = anime
        self.trackers = trackers
        self.settings = settings
        self.library = library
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
                animeHeader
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
        .s6NoticeAlert($noticeMessage)
        .sheet(item: $searchTarget) { target in
            TrackSearchDialog(
                anime: anime,
                tracker: target.tracker,
                existingLink: target.existingLink
            ) { result in
                if target.existingLink == nil {
                    noticeMessage = "Suivi lié à « \(result.title) » sur \(target.tracker.displayName)."
                } else {
                    noticeMessage = "Correspondance remplacée par « \(result.title) » sur \(target.tracker.displayName)."
                }
            }
            .environmentObject(env)
        }
    }

    // MARK: Header

    private var animeHeader: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            HStack(spacing: 12) {
                RemoteImage(
                    url: anime.coverURL,
                    contentMode: .fill,
                    placeholderSymbol: "sparkles.tv"
                )
                .frame(width: 46, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(anime.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(links.isEmpty
                         ? "Aucun service associé"
                         : "\(links.count) service(s) associé(s) · \(authenticatedTrackers.count) connecté(s)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Linked services

    private var linkedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Trackers associés",
                subtitle: links.isEmpty ? "Aucun" : "\(links.count) tracker(s)"
            )
            if links.isEmpty {
                S6InlineMessage(
                    text: "Aucun tracker associé à cet animé. Ajoutez-en un ci-dessous pour synchroniser votre progression, votre statut, votre note et vos dates.",
                    systemImage: "chart.line.uptrend.xyaxis",
                    tint: .blue
                )
            } else {
                ForEach(links) { link in
                    TrackLinkCard(
                        link: link,
                        accountName: trackers.account(for: link.tracker)?.username,
                        trackers: trackers,
                        onReplace: {
                            searchTarget = TrackSearchTarget(tracker: link.tracker, existingLink: link)
                        }
                    )
                }
            }
        }
    }

    // MARK: Add tracking

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Ajouter le suivi",
                subtitle: availableTrackers.isEmpty ? nil : "Associer un autre service à cet animé"
            )
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    if authenticatedTrackers.isEmpty {
                        Text("Connectez-vous d'abord à un tracker dans Réglages › Tracking.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if availableTrackers.isEmpty {
                        Text("Cet animé est déjà associé à tous vos trackers connectés.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(availableTrackers) { service in
                            addRow(service)
                            if service != availableTrackers.last {
                                Divider()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func addRow(_ service: TrackerService) -> some View {
        HStack(spacing: 12) {
            trackServiceBadge(service, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.displayName)
                    .font(.subheadline.weight(.semibold))
                if let username = trackers.account(for: service)?.username, !username.isEmpty {
                    Text("Connecté en tant que \(username)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Compte connecté")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button {
                searchTarget = TrackSearchTarget(tracker: service, existingLink: nil)
            } label: {
                Label("Ajouter le suivi", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }
}

// MARK: - Service badge

private func trackServiceBadge(_ service: TrackerService, size: CGFloat) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(Color(hex: service.colorHex))
        Text(service.shortName)
            .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .minimumScaleFactor(0.6)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
}

// MARK: - Link editor card

private struct TrackLinkCard: View {
    let link: TrackerLink
    let accountName: String?
    @ObservedObject var trackers: TrackerManager
    let onReplace: () -> Void

    @State private var status: TrackerStatus = .current
    @State private var progress: Int = 0
    @State private var score: Double = 0
    @State private var startDateEnabled = false
    @State private var startDate = Date()
    @State private var finishDateEnabled = false
    @State private var finishDate = Date()
    @State private var isBusy = false
    @State private var localError: String?
    @State private var successNote: String?
    @State private var showUnlinkConfirmation = false
    @State private var loadedLinkID: String?

    private var format: TrackerScoreFormat { link.tracker.scoreFormat }

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                header
                Divider()
                statusRow
                progressRow
                scoreRow
                dateRows

                if let localError, !localError.isEmpty {
                    S6InlineMessage(text: localError)
                }
                if let successNote, !successNote.isEmpty {
                    S6InlineMessage(text: successNote, systemImage: "checkmark.circle.fill", tint: .green)
                }

                actions
                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            if loadedLinkID != link.id {
                apply(link)
            }
        }
        .onChange(of: link) { _, newLink in
            apply(newLink)
        }
        .confirmationDialog(
            "Délier \(link.tracker.displayName) ?",
            isPresented: $showUnlinkConfirmation,
            titleVisibility: .visible
        ) {
            Button("Délier le tracker", role: .destructive) { unlink() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("La progression enregistrée dans la bibliothèque est conservée, mais cet animé n'est plus synchronisé avec \(link.tracker.displayName).")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            trackServiceBadge(link.tracker, size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(link.remoteTitle?.isEmpty == false ? link.remoteTitle! : link.tracker.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(headerSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

    private var headerSubtitle: String {
        var parts: [String] = [link.tracker.displayName]
        if let accountName, !accountName.isEmpty {
            parts.append(accountName)
        } else {
            parts.append("ID \(link.remoteId)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Controls

    private var statusRow: some View {
        HStack(spacing: 10) {
            Image(systemName: status.systemImage)
                .foregroundStyle(Color(hex: link.tracker.colorHex))
                .frame(width: 22)
            Picker("Statut", selection: $status) {
                ForEach(TrackerStatus.allCases) { item in
                    Label(item.displayName, systemImage: item.systemImage).tag(item)
                }
            }
            .pickerStyle(.menu)
            .tint(.primary)
            Spacer(minLength: 0)
        }
        .disabled(isBusy)
    }

    private var progressRow: some View {
        Stepper(value: $progress, in: 0...progressUpperBound) {
            HStack(spacing: 8) {
                Image(systemName: "play.rectangle.fill")
                    .foregroundStyle(Color(hex: link.tracker.colorHex))
                    .frame(width: 22)
                Text("Épisodes vus")
                    .font(.subheadline)
                Spacer(minLength: 4)
                Text(progressText)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
        }
        .disabled(isBusy)
    }

    @ViewBuilder
    private var scoreRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "star.fill")
                .foregroundStyle(.yellow)
                .frame(width: 22)
            Text("Score")
                .font(.subheadline)
            Spacer(minLength: 4)
            Text(scoreSummary)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        TrackScoreEditor(tracker: link.tracker, score: $score)
            .disabled(isBusy)
    }

    @ViewBuilder
    private var dateRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle(isOn: $startDateEnabled) {
                    Label("Date de début", systemImage: "calendar.badge.plus")
                        .font(.subheadline)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            if startDateEnabled {
                DatePicker("Date de début", selection: $startDate, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 32)
            }

            HStack(spacing: 10) {
                Toggle(isOn: $finishDateEnabled) {
                    Label("Date de fin", systemImage: "calendar.badge.checkmark")
                        .font(.subheadline)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            if finishDateEnabled {
                DatePicker("Date de fin", selection: $finishDate, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 32)
            }
        }
        .disabled(isBusy)
    }

    private var actions: some View {
        VStack(spacing: 8) {
            Button {
                saveAndPush()
            } label: {
                HStack(spacing: 6) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Image(systemName: "arrow.up.circle.fill")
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

                Button {
                    onReplace()
                } label: {
                    Label("Remplacer", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)

                Button(role: .destructive) {
                    showUnlinkConfirmation = true
                } label: {
                    Label("Délier", systemImage: "link.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)

                Spacer(minLength: 0)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let synced = link.lastSyncedAt {
                Text("Dernière synchronisation : \(S6Format.relative(synced))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if let started = link.startDate, !startDateEnabled {
                Text("Début enregistré : \(S6Format.shortDate(started))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if let finished = link.finishDate, !finishDateEnabled {
                Text("Fin enregistrée : \(S6Format.shortDate(finished))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Derived values

    private var progressUpperBound: Int {
        let total = link.totalEpisodes ?? 9999
        return max(total, progress, 1)
    }

    private var progressText: String {
        if let total = link.totalEpisodes, total > 0 {
            return "\(progress) / \(total)"
        }
        return "\(progress)"
    }

    private var scoreSummary: String {
        let widget = format.widgetValue(forScore: score, service: link.tracker)
        switch format {
        case .points10:
            return "\(S6Format.scoreLabel(widget)) / 10"
        case .points100:
            return "\(S6Format.scoreLabel(widget)) / 100"
        case .stars5:
            return "\(S6Format.scoreLabel(widget)) / 5 étoiles"
        case .emoji5:
            return score <= 0 ? "Non noté" : "\(S6Format.scoreLabel(widget)) / 5"
        }
    }

    // MARK: Draft sync

    private func apply(_ source: TrackerLink) {
        status = source.status
        progress = max(0, source.progress)
        score = min(max(source.score, 0), source.tracker.maximumScore)
        if let start = source.startDate {
            startDateEnabled = true
            startDate = start
        } else {
            startDateEnabled = false
            startDate = Date()
        }
        if let finish = source.finishDate {
            finishDateEnabled = true
            finishDate = finish
        } else {
            finishDateEnabled = false
            finishDate = Date()
        }
        loadedLinkID = source.id
    }

    // MARK: Actions

    private func saveAndPush() {
        guard !isBusy else { return }
        isBusy = true
        localError = nil
        successNote = nil
        var updated = link
        updated.status = status
        updated.progress = max(0, progress)
        updated.score = min(max(score, 0), link.tracker.maximumScore)
        updated.startDate = startDateEnabled ? startDate : nil
        updated.finishDate = finishDateEnabled ? finishDate : nil
        if updated.status == .completed, let total = updated.totalEpisodes, total > 0, updated.progress < total {
            updated.progress = total
        }
        let canPush = trackers.isAuthenticated(updated.tracker)
        Task { @MainActor in
            do {
                try await trackers.updateLink(updated, push: canPush)
                successNote = canPush ? "Enregistré et synchronisé." : "Enregistré localement."
            } catch {
                if let trackerError = error as? TrackerError, case .cancelled = trackerError {
                    successNote = nil
                } else {
                    localError = s6Message(error)
                }
            }
            isBusy = false
        }
    }

    private func pullRemote() {
        guard !isBusy else { return }
        isBusy = true
        localError = nil
        successNote = nil
        let current = link
        Task { @MainActor in
            do {
                let pulled = try await trackers.pull(link: current)
                apply(pulled)
                successNote = "Progression récupérée depuis \(current.tracker.displayName)."
            } catch {
                if let trackerError = error as? TrackerError, case .cancelled = trackerError {
                    successNote = nil
                } else {
                    localError = s6Message(error)
                }
            }
            isBusy = false
        }
    }

    private func unlink() {
        guard !isBusy else { return }
        localError = nil
        do {
            try trackers.unlink(animeId: link.animeId, tracker: link.tracker)
        } catch {
            localError = s6Message(error)
        }
    }
}

// MARK: - Score editor

private struct TrackScoreEditor: View {
    let tracker: TrackerService
    @Binding var score: Double

    private static let starEmojis = ["😞", "😐", "🙂", "😄", "🤩"]

    private var format: TrackerScoreFormat { tracker.scoreFormat }

    private var widgetValue: Double {
        format.widgetValue(forScore: score, service: tracker)
    }

    var body: some View {
        switch format {
        case .points10, .points100:
            pointsStepper
        case .stars5:
            starsPicker
        case .emoji5:
            emojiPicker
        }
    }

    private var pointsStepper: some View {
        Stepper(value: widgetBinding, in: 0...format.maximum, step: 1) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Note sur \(Int(format.maximum))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(widgetValue <= 0 ? "Non noté" : "\(S6Format.scoreLabel(widgetValue)) / \(Int(format.maximum))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
        }
    }

    private var starsPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { index in
                    Button {
                        let target = Double(index)
                        score = target == widgetValue.rounded() && score > 0
                            ? 0
                            : format.serviceScore(fromWidget: target, service: tracker)
                    } label: {
                        Image(systemName: Double(index) <= widgetValue.rounded() + 0.001 ? "star.fill" : "star")
                            .font(.title2)
                            .foregroundStyle(Double(index) <= widgetValue.rounded() + 0.001 ? Color.yellow : Color.secondary.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(index) étoile\(index > 1 ? "s" : "")")
                }
                Spacer(minLength: 0)
                if score > 0 {
                    Button("Effacer") {
                        score = 0
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }
            Text(score <= 0 ? "Touchez une étoile pour noter" : "\(Int(widgetValue.rounded())) / 5 étoiles")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var emojiPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ForEach(Array(Self.starEmojis.enumerated()), id: \.offset) { offset, emoji in
                    Button {
                        let target = Double(offset + 1)
                        score = target == widgetValue.rounded() && score > 0
                            ? 0
                            : format.serviceScore(fromWidget: target, service: tracker)
                    } label: {
                        Text(emoji)
                            .font(.title2)
                            .padding(4)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Double(offset + 1) == widgetValue.rounded() && score > 0
                                          ? Color.accentColor.opacity(0.22)
                                          : Color.clear)
                            )
                            .opacity(score > 0 && Double(offset + 1) > widgetValue.rounded() + 0.001 ? 0.4 : 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Note \(offset + 1) sur 5")
                }
                Spacer(minLength: 0)
                if score > 0 {
                    Button("Effacer") {
                        score = 0
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }
            Text(score <= 0 ? "Touchez un émoji pour noter" : "\(Int(widgetValue.rounded())) / 5")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var widgetBinding: Binding<Double> {
        Binding(
            get: { widgetValue.rounded() },
            set: { newValue in
                score = format.serviceScore(fromWidget: newValue.rounded(), service: tracker)
            }
        )
    }
}
