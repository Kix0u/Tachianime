import Foundation
import SwiftUI

/// Request used to present the quality picker before downloading one episode.
struct QualityPickerRequest: Identifiable {
    let id = UUID()
    let episode: Episode
    let anime: Anime
    let sources: [VideoSource]
}

// MARK: - Quality picker sheet

struct QualityPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: QualityPickerRequest
    let onPick: (VideoSource) -> Void

    init(request: QualityPickerRequest, onPick: @escaping (VideoSource) -> Void) {
        self.request = request
        self.onPick = onPick
    }

    private var sortedSources: [VideoSource] {
        request.sources.sorted { lhs, rhs in
            let left = rank(for: lhs)
            let right = rank(for: rhs)
            if left != right { return left > right }
            // Prefer direct files over HLS at equal quality for offline downloads.
            if lhs.isHLS != rhs.isHLS { return !lhs.isHLS }
            return lhs.quality.localizedCaseInsensitiveCompare(rhs.quality) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        RemoteImage(url: request.anime.coverURL)
                            .frame(width: 42, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(request.anime.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text(request.episode.episodeLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("Choisir une qualité") {
                    ForEach(sortedSources) { source in
                        Button {
                            onPick(source)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: source.isHLS ? "dot.radiowaves.left.and.right" : "film")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(qualityLabel(for: source))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        if let server = source.server, !server.isEmpty {
                                            Text(server)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Text(source.isHLS ? "HLS" : source.fileExtension.uppercased())
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        if !source.subtitles.isEmpty {
                                            Label(
                                                "\(source.subtitles.count) sous-titre\(source.subtitles.count > 1 ? "s" : "")",
                                                systemImage: "captions.bubble"
                                            )
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Télécharger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
    }

    private func qualityLabel(for source: VideoSource) -> String {
        let trimmed = source.quality.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.lowercased() != "auto" {
            return trimmed
        }
        return source.isHLS ? "Flux HLS" : "Source \(source.fileExtension.uppercased())"
    }

    private func rank(for source: VideoSource) -> Int {
        let label = source.quality.lowercased()
        if label.contains("2160") || label.contains("4k") { return 5 }
        if label.contains("1440") { return 4 }
        if label.contains("1080") || label.contains("full") { return 3 }
        if label.contains("720") { return 2 }
        if label.contains("480") { return 1 }
        return 0
    }
}

// MARK: - Expandable synopsis

struct TachiExpandableText: View {
    let text: String
    var collapsedLineLimit: Int
    @State private var expanded = false

    init(text: String, collapsedLineLimit: Int = 6) {
        self.text = text
        self.collapsedLineLimit = collapsedLineLimit
    }

    private var isLong: Bool {
        text.count > 220 || text.filter { $0 == "\n" }.count >= collapsedLineLimit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : collapsedLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isLong {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expanded.toggle()
                    }
                } label: {
                    Label(expanded ? "Lire moins" : "Lire plus", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
