import SwiftUI

/// Sheet with every playback setting, track picker and source picker.
struct PlayerSettingsSheet: View {
    @ObservedObject var model: PlayerViewModel
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PlayerSettingsForm(model: model, settings: env.settings)
                .navigationTitle("Lecteur")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Terminé") {
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct PlayerSettingsForm: View {
    @ObservedObject var model: PlayerViewModel
    @ObservedObject var settings: AppSettings

    private let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        Form {
            Section("Lecture") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Vitesse")
                        Spacer()
                        Text(PlayerViewModel.formatRate(model.rate))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { Double(model.rate) },
                            set: { newValue in model.setRate(newValue) }
                        ),
                        in: 0.25...3.0,
                        step: 0.05
                    )
                    HStack(spacing: 6) {
                        ForEach(speedPresets, id: \.self) { value in
                            Button(PlayerViewModel.formatRate(Float(value))) {
                                model.setRate(value)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .tint(abs(Double(model.rate) - value) < 0.01 ? Color.accentColor : Color.secondary)
                        }
                    }
                }
                Picker(
                    "Affichage",
                    selection: Binding(
                        get: { model.aspectMode },
                        set: { mode in model.setAspectMode(mode) }
                    )
                ) {
                    ForEach(PlayerAspectMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Toggle("Épisode suivant automatique", isOn: $settings.autoPlayNext)
                Toggle("Garder l'écran allumé", isOn: $settings.keepScreenOn)
                    .onChange(of: settings.keepScreenOn) { _, _ in model.applySettings() }
            }

            Section("AniSkip") {
                Toggle("Temps de générique (AniSkip)", isOn: $settings.aniskipEnabled)
                    .onChange(of: settings.aniskipEnabled) { _, _ in model.applySettings() }
                Toggle("Passer l'intro automatiquement", isOn: $settings.autoSkipIntro)
                Toggle("Passer l'outro automatiquement", isOn: $settings.autoSkipOutro)
                if model.skipIntervals.isEmpty {
                    Text("Aucun temps de générique détecté pour cet épisode.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(model.skipIntervals.count) intervalle(s) détecté(s) pour cet épisode.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Audio") {
                if model.audioTracks.isEmpty {
                    Text("Aucune piste audio disponible.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.audioTracks) { track in
                        Button {
                            model.selectAudioTrack(track.id)
                        } label: {
                            selectionRow(title: track.title, selected: model.selectedAudioTrackID == track.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("Sous-titres") {
                Button {
                    model.selectSubtitleTrack(-1)
                } label: {
                    selectionRow(title: "Désactivés", selected: model.selectedSubtitleTrackID == -1)
                }
                .buttonStyle(.plain)
                if model.subtitleTracks.isEmpty {
                    Text("Aucun sous-titre disponible pour cette source.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.subtitleTracks) { track in
                    Button {
                        model.selectSubtitleTrack(track.id)
                    } label: {
                        selectionRow(title: track.title, selected: model.selectedSubtitleTrackID == track.id)
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("Source vidéo") {
                if model.sources.isEmpty {
                    Text("Aucune source disponible.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.sources) { source in
                        Button {
                            model.selectSource(source)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                selectionRow(title: sourceLabel(source), selected: model.currentSource?.id == source.id)
                                Text(source.isHLS ? "Flux HLS" : "Fichier direct")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("Gestes et accessibilité") {
                Toggle("Gestes de lecture", isOn: $settings.playerGesturesEnabled)
                    .onChange(of: settings.playerGesturesEnabled) { _, _ in model.applySettings() }
                Picker("Double-tap", selection: $settings.doubleTapSeekSeconds) {
                    Text("5 s").tag(5.0)
                    Text("10 s").tag(10.0)
                    Text("15 s").tag(15.0)
                    Text("30 s").tag(30.0)
                }
                .onChange(of: settings.doubleTapSeekSeconds) { _, _ in model.applySettings() }
            }
        }
    }

    private func selectionRow(title: String, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if selected {
                Image(systemName: "checkmark")
                    .foregroundStyle(Color.accentColor)
                    .font(.footnote.weight(.bold))
            }
        }
        .contentShape(Rectangle())
    }

    private func sourceLabel(_ source: VideoSource) -> String {
        var parts: [String] = [source.quality.isEmpty ? "Auto" : source.quality]
        if let server = source.server, !server.isEmpty {
            parts.append(server)
        }
        let ext = URL(string: source.url)?.pathExtension.uppercased() ?? ""
        if source.isHLS {
            parts.append("HLS")
        } else if !ext.isEmpty {
            parts.append(ext)
        }
        return parts.joined(separator: " · ")
    }
}
