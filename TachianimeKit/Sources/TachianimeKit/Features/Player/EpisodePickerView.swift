import SwiftUI

/// Playlist picker shown from the player.
struct EpisodePickerView: View {
    @ObservedObject var model: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(model.playlist) { episode in
                Button {
                    if episode.id != model.currentEpisode.id {
                        model.playEpisode(episode)
                    }
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(episode.episodeLabel)
                                .font(.body.weight(episode.id == model.currentEpisode.id ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            if let title = episode.title, !title.isEmpty {
                                Text(title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        if episode.id == model.currentEpisode.id {
                            Image(systemName: "play.circle.fill")
                                .foregroundStyle(Color.accentColor)
                                .font(.title3)
                        } else if episode.seen {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        if episode.downloaded {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Épisodes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Fermer") {
                    dismiss()
                }
            }
        }
    }
}
