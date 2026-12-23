import Foundation
import SwiftUI

/// Searches a genre (or tag) directly on the anime's source extension and opens the matching entries.
struct AnimeGenreSearchSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let sourceId: String
    let genre: String

    @State private var results: [Anime] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var didLoad = false

    init(sourceId: String, genre: String) {
        self.sourceId = sourceId
        self.genre = genre
    }

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var sourceName: String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }

    private var sourceIconURL: URL? {
        env.extensions.extensionRecord(id: sourceId)?.icon.flatMap { URL(string: $0) }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 118, maximum: 168), spacing: 14, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard

                    if isLoading && results.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Recherche dans \(sourceName)…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else if let errorMessage, results.isEmpty {
                        VStack(spacing: 12) {
                            AppEmptyState(
                                title: "Recherche impossible",
                                message: errorMessage,
                                systemImage: "exclamationmark.triangle"
                            )
                            Button("Réessayer") {
                                Task { await load() }
                            }
                            .buttonStyle(TachiProminentButtonStyle(tint: accent))
                        }
                    } else if results.isEmpty {
                        AppEmptyState(
                            title: "Aucun résultat",
                            message: "Aucun animé ne correspond au genre « \(genre) » dans cette source.",
                            systemImage: "tag"
                        )
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                            ForEach(results) { item in
                                NavigationLink {
                                    AnimeDetailView(anime: item)
                                } label: {
                                    resultCard(item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .background(TachianimeBackground())
            .navigationTitle(genre)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
            }
            .task {
                if !didLoad {
                    didLoad = true
                    await load()
                }
            }
        }
    }

    // MARK: - Sections

    private var headerCard: some View {
        GlassCard(padding: 14, cornerRadius: 18) {
            HStack(spacing: 12) {
                S6ExtensionIcon(name: sourceName, iconURL: sourceIconURL, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Recherche par genre")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(genre)
                        .font(.headline)
                        .lineLimit(2)
                    Text(sourceName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    PillBadge(text: "\(results.count) résultat\(results.count > 1 ? "s" : "")", systemImage: "film", tint: accent)
                }
            }
        }
    }

    private func resultCard(_ item: Anime) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            RemoteImage(url: item.coverURL, placeholderSymbol: "photo")
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .overlay(alignment: .bottomLeading) {
                    if env.library.isInLibrary(item.id) {
                        PillBadge(text: "Dans la bibliothèque", systemImage: "checkmark.circle.fill", tint: accent)
                            .padding(6)
                    }
                }
            Text(item.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let studio = item.studio, !studio.isEmpty {
                Text(studio)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Loading

    @MainActor
    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let page = try await env.extensions.search(
                extensionId: sourceId,
                query: genre,
                filters: [:],
                page: 1
            )
            results = page.anime
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
