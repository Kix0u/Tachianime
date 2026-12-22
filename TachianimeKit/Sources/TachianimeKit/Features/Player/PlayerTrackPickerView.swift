import SwiftUI

/// Audio and subtitle track picker.
struct PlayerTrackPickerView: View {
    @ObservedObject var model: PlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: TrackTab = .audio

    enum TrackTab: String, CaseIterable, Identifiable {
        case audio = "Audio"
        case subtitles = "Sous-titres"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Pistes", selection: $selection) {
                ForEach(TrackTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            List {
                if selection == .audio {
                    if model.audioTracks.isEmpty {
                        Text("Aucune piste audio disponible.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.audioTracks) { track in
                        trackRow(title: track.title, selected: model.selectedAudioTrackID == track.id) {
                            model.selectAudioTrack(track.id)
                            dismiss()
                        }
                    }
                } else {
                    trackRow(title: "Désactivés", selected: model.selectedSubtitleTrackID == -1) {
                        model.selectSubtitleTrack(-1)
                        dismiss()
                    }
                    if model.subtitleTracks.isEmpty {
                        Text("Aucun sous-titre disponible pour cette source.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.subtitleTracks) { track in
                        trackRow(title: track.title, selected: model.selectedSubtitleTrackID == track.id) {
                            model.selectSubtitleTrack(track.id)
                            dismiss()
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("Pistes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Fermer") {
                    dismiss()
                }
            }
        }
    }

    private func trackRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .font(.footnote.weight(.bold))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
