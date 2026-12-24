import Foundation
import SwiftUI

/// Searches a tracker service for the matching entry of an anime and links (or replaces) it.
struct TrackSearchDialog: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let anime: Anime
    let tracker: TrackerService
    let existingLink: TrackerLink?
    let onLinked: ((RemoteTrackerResult) -> Void)?

    @State private var query: String
    @State private var results: [RemoteTrackerResult] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var linkingId: String?
    @State private var errorMessage: String?
    @State private var searchToken = 0
    @State private var didStart = false

    init(
        anime: Anime,
        tracker: TrackerService,
        existingLink: TrackerLink? = nil,
        onLinked: ((RemoteTrackerResult) -> Void)? = nil
    ) {
        self.anime = anime
        self.tracker = tracker
        self.existingLink = existingLink
        self.onLinked = onLinked
        _query = State(initialValue: anime.title)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                if let errorMessage, !errorMessage.isEmpty {
                    S6InlineMessage(text: errorMessage)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }

                content
            }
            .background(TachianimeBackground())
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
            .onAppear {
                guard !didStart else { return }
                didStart = true
                runSearch()
            }
            .onDisappear {
                // Invalidate any in-flight search so late responses are ignored.
                searchToken += 1
            }
        }
    }

    // MARK: - Header

    private var navigationTitle: String {
        existingLink == nil
            ? "Ajouter · \(tracker.displayName)"
            : "Remplacer · \(tracker.displayName)"
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Titre de l'anime", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassSurface(cornerRadius: 14)

            Button {
                runSearch()
            } label: {
                if isSearching {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.title2)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .disabled(isSearching || linkingId != nil || trimmedQuery.isEmpty)
            .accessibilityLabel("Rechercher sur \(tracker.displayName)")
        }
    }

    // MARK: - Body content

    @ViewBuilder
    private var content: some View {
        if isSearching && results.isEmpty {
            searchingState
        } else if hasSearched && results.isEmpty {
            emptyState
        } else if results.isEmpty {
            hintState
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let existingLink {
                        S6InlineMessage(
                            text: "Correspondance actuelle : \(existingLink.remoteTitle?.isEmpty == false ? existingLink.remoteTitle! : existingLink.remoteId). Choisissez une fiche ci-dessous pour la remplacer sur \(tracker.displayName).",
                            systemImage: "arrow.triangle.2.circlepath",
                            tint: .blue
                        )
                    }
                    if existingLink == nil {
                        S6InlineMessage(
                            text: "Sélectionnez la fiche correspondante sur \(tracker.displayName) pour lier cet animé.",
                            systemImage: "link",
                            tint: .blue
                        )
                    }
                    ForEach(results) { result in
                        resultRow(result)
                    }
                }
                .padding(16)
            }
        }
    }

    private var searchingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Recherche sur \(tracker.displayName)…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Aucun résultat sur \(tracker.displayName)")
                .font(.headline)
            Text("Essayez avec un autre titre ou le titre original de l'anime.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hintState: some View {
        VStack(spacing: 10) {
            Text("Saisissez un titre puis lancez la recherche.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultRow(_ result: RemoteTrackerResult) -> some View {
        Button {
            select(result)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                RemoteImage(
                    url: coverURL(result.coverURL),
                    contentMode: .fill,
                    placeholderSymbol: "photo"
                )
                .frame(width: 62, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 5) {
                    Text(result.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        if let type = formatLabel(result.format) {
                            PillBadge(text: type, tint: Color(hex: tracker.colorHex))
                        }
                        if let year = result.year, year > 0 {
                            PillBadge(text: String(year), systemImage: "calendar", tint: .secondary)
                        }
                        if let episodes = result.episodes, episodes > 0 {
                            PillBadge(text: "\(episodes) ép.", systemImage: "play.rectangle", tint: .secondary)
                        }
                    }

                    if let synopsis = synopsisText(result.synopsis) {
                        Text(synopsis)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 4)

                Group {
                    if linkingId == result.remoteId {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: existingLink == nil ? "plus.circle.fill" : "arrow.triangle.2.circlepath.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .frame(width: 28, height: 28)
                .padding(.top, 4)
            }
            .padding(10)
            .glassSurface(cornerRadius: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(linkingId != nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint(existingLink == nil ? "Lier cette fiche à l'animé" : "Remplacer la correspondance actuelle")
    }

    // MARK: - Derived values

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func coverURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        return URL(string: raw)
    }

    private func formatLabel(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        switch raw.uppercased() {
        case "TV": return "TV"
        case "TV_SHORT", "TV SHORT": return "TV court"
        case "MOVIE", "FILM": return "Film"
        case "OVA": return "OVA"
        case "ONA": return "ONA"
        case "SPECIAL": return "Spécial"
        case "MUSIC": return "Musique"
        default:
            return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func synopsisText(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        // Tracker APIs sometimes return HTML markup or escaped newlines in synopsis fields.
        let cleaned = raw
            .replacingOccurrences(of: "<br>", with: " ")
            .replacingOccurrences(of: "<br/>", with: " ")
            .replacingOccurrences(of: "<br />", with: " ")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "\\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - Actions

    private func runSearch() {
        let text = trimmedQuery
        guard !text.isEmpty, linkingId == nil else { return }
        searchToken += 1
        let token = searchToken
        isSearching = true
        hasSearched = false
        errorMessage = nil
        results = []
        Task { @MainActor in
            do {
                let found = try await env.trackers.searchRemote(tracker: tracker, query: text)
                guard token == searchToken else { return }
                results = found
                hasSearched = true
                isSearching = false
            } catch {
                guard token == searchToken else { return }
                if let trackerError = error as? TrackerError, case .cancelled = trackerError {
                    isSearching = false
                    return
                }
                errorMessage = s6Message(error)
                isSearching = false
            }
        }
    }

    private func select(_ result: RemoteTrackerResult) {
        guard linkingId == nil else { return }
        linkingId = result.remoteId
        errorMessage = nil
        Task { @MainActor in
            do {
                // Tracker links are keyed by anime and service, so linking a new remote id
                // replaces the previous match in place while keeping it until this call succeeds.
                _ = try await env.trackers.link(anime: anime, tracker: tracker, remote: result)
                if env.settings.trackerAutoAddToLibrary && !env.library.isInLibrary(anime.id) {
                    let configured = env.settings.libraryDefaultCategoryId
                    _ = try? env.library.addToLibrary(anime, categoryId: configured > 0 ? configured : nil)
                }
                linkingId = nil
                onLinked?(result)
                dismiss()
            } catch {
                linkingId = nil
                if let trackerError = error as? TrackerError, case .cancelled = trackerError {
                    return
                }
                errorMessage = s6Message(error)
            }
        }
    }
}
