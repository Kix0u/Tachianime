import SwiftUI

// MARK: - Shared private chrome

private struct PlayerSheetContainer<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.dismiss) private var dismiss

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct PlayerSheetSection<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        }
    }
}

private struct PlayerTrackRow: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PlayerColorOption: Identifiable {
    let name: String
    let hex: String
    var id: String { hex }
}

private struct PlayerColorSwatchRow: View {
    let title: String
    let options: [PlayerColorOption]
    let selectedHex: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(options) { option in
                    Button {
                        onSelect(option.hex)
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: option.hex))
                                    .frame(width: 30, height: 30)
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
                                    .frame(width: 30, height: 30)
                                if selectedHex.lowercased() == option.hex.lowercased() {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(option.hex.lowercased() == "#ffffff" ? Color.black : Color.white)
                                }
                            }
                            Text(option.name)
                                .font(.caption2)
                                .foregroundStyle(selectedHex.lowercased() == option.hex.lowercased() ? Color.primary : Color.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title) : \(option.name)")
                }
            }
        }
    }
}

// MARK: - Qualities and mirrors

struct PlayerQualitiesSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject var model: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    init(model: PlayerViewModel) {
        self.model = model
    }

    var body: some View {
        PlayerSheetContainer(title: "Qualités et miroirs") {
            PlayerSheetSection("Lecture en cours", systemImage: "play.rectangle.fill") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.currentSource?.quality ?? "Aucune source")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(currentSourceDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if model.isLocalPlayback {
                        Label("Hors-ligne", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text("Moteur : \(model.engineName.isEmpty ? "…" : model.engineName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            PlayerSheetSection("Sources disponibles", systemImage: "server.rack") {
                if model.sources.isEmpty {
                    Text("Aucune source disponible pour cet épisode.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(model.sources.enumerated()), id: \.offset) { entry in
                        sourceRow(entry.element)
                    }
                }
            }
        }
    }

    private var currentSourceDetail: String {
        guard let source = model.currentSource else { return "En attente de la liste des sources" }
        var parts: [String] = []
        if let server = source.server, !server.isEmpty { parts.append(server) }
        parts.append(source.isHLS ? "Flux HLS" : "Fichier direct")
        if !source.subtitles.isEmpty {
            parts.append("\(source.subtitles.count) sous-titre\(source.subtitles.count > 1 ? "s" : "")")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func sourceRow(_ source: VideoSource) -> some View {
        let isSelected = model.currentSource?.id == source.id
        let isLoading = isSelected && (model.playbackState == .loading || model.playbackState == .buffering)
        Button {
            if !isSelected {
                model.selectSource(source)
            }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(source.quality.isEmpty ? "Auto" : source.quality)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let server = source.server, !server.isEmpty {
                            Text(server)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(source.isHLS ? "HLS" : "Direct")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10), in: Capsule())
                        if !source.subtitles.isEmpty {
                            Label("\(source.subtitles.count)", systemImage: "captions.bubble")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if isSelected {
                            Text("Actuelle")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                Spacer(minLength: 8)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "play.circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}

// MARK: - Audio, subtitles and appearance

struct PlayerTracksSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var model: PlayerViewModel

    private let textColors: [PlayerColorOption] = [
        PlayerColorOption(name: "Blanc", hex: "#FFFFFF"),
        PlayerColorOption(name: "Jaune", hex: "#FFE45C"),
        PlayerColorOption(name: "Cyan", hex: "#5CE1E6"),
        PlayerColorOption(name: "Vert", hex: "#7CFF7A"),
        PlayerColorOption(name: "Rose", hex: "#FF8AC9"),
        PlayerColorOption(name: "Orange", hex: "#FFB35C")
    ]

    private let outlineColors: [PlayerColorOption] = [
        PlayerColorOption(name: "Noir", hex: "#000000"),
        PlayerColorOption(name: "Blanc", hex: "#FFFFFF"),
        PlayerColorOption(name: "Bleu nuit", hex: "#0B1B3A"),
        PlayerColorOption(name: "Violet", hex: "#2B124C")
    ]

    init(model: PlayerViewModel) {
        self.model = model
    }

    var body: some View {
        PlayerSheetContainer(title: "Audio et sous-titres") {
            PlayerSheetSection("Pistes audio", systemImage: "speaker.wave.2.fill") {
                if model.audioTracks.isEmpty {
                    Text("Aucune piste audio supplémentaire pour cette source.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.audioTracks) { track in
                        PlayerTrackRow(
                            title: track.title.isEmpty ? "Piste \(track.id)" : track.title,
                            subtitle: trackSubtitle(track),
                            isSelected: model.selectedAudioTrackID == track.id
                        ) {
                            model.selectAudioTrack(track.id)
                        }
                    }
                }
            }

            PlayerSheetSection("Sous-titres", systemImage: "captions.bubble.fill") {
                PlayerTrackRow(
                    title: "Désactivés",
                    subtitle: "Aucun sous-titre affiché",
                    isSelected: model.selectedSubtitleTrackID == -1 || !model.subtitleTracks.contains(where: { $0.isSelected })
                ) {
                    model.selectSubtitleTrack(-1)
                }
                if model.subtitleTracks.isEmpty {
                    Text("Aucune piste de sous-titres détectée.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.subtitleTracks) { track in
                        PlayerTrackRow(
                            title: track.title.isEmpty ? "Sous-titre \(track.id)" : track.title,
                            subtitle: trackSubtitle(track),
                            isSelected: model.selectedSubtitleTrackID == track.id
                        ) {
                            model.selectSubtitleTrack(track.id)
                        }
                    }
                }
            }

            PlayerSheetSection("Décalage des sous-titres", systemImage: "captions.bubble") {
                HStack {
                    Text(delayLabel(model.subtitleDelayMs))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    Spacer()
                    Button("Réinitialiser") {
                        model.setSubtitleDelay(0)
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(model.subtitleDelayMs == 0)
                }
                Slider(value: subtitleDelayBinding, in: -2000...2000, step: 50)
                    .tint(.accentColor)
                delayButtons { delta in
                    model.setSubtitleDelay(clampDelay(model.subtitleDelayMs + delta))
                }
            }

            PlayerSheetSection("Décalage de l'audio", systemImage: "waveform") {
                HStack {
                    Text(delayLabel(model.audioDelayMs))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    Spacer()
                    Button("Réinitialiser") {
                        model.setAudioDelay(0)
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(model.audioDelayMs == 0)
                }
                Slider(value: audioDelayBinding, in: -2000...2000, step: 50)
                    .tint(.accentColor)
                delayButtons { delta in
                    model.setAudioDelay(clampDelay(model.audioDelayMs + delta))
                }
            }

            PlayerSheetSection("Apparence des sous-titres", systemImage: "textformat.size") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Taille de police")
                        Spacer()
                        Text("\(Int(settings.subtitleFontSize.rounded())) pt")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                    Slider(value: styleDouble(\.subtitleFontSize, range: 10...48), in: 10...48, step: 1)
                        .tint(.accentColor)
                }

                PlayerColorSwatchRow(
                    title: "Couleur du texte",
                    options: textColors,
                    selectedHex: settings.subtitleTextColorHex
                ) { hex in
                    settings.subtitleTextColorHex = hex
                    model.applySettings()
                }

                PlayerColorSwatchRow(
                    title: "Couleur du contour",
                    options: outlineColors,
                    selectedHex: settings.subtitleOutlineColorHex
                ) { hex in
                    settings.subtitleOutlineColorHex = hex
                    model.applySettings()
                }

                Toggle(isOn: styleBool(\.subtitleShadowEnabled)) {
                    Label("Ombre et contour", systemImage: "shadow")
                        .font(.subheadline)
                }
                .tint(.accentColor)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Position verticale")
                        Spacer()
                        Text(verticalPositionLabel)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                    Slider(value: styleDouble(\.subtitleVerticalPosition, range: 0...1), in: 0...1, step: 0.01)
                        .tint(.accentColor)
                    HStack {
                        Text("Haut").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Text("Centre").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Text("Bas").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var verticalPositionLabel: String {
        let percent = Int((settings.subtitleVerticalPosition * 100).rounded())
        if settings.subtitleVerticalPosition < 0.34 { return "Haut (\(percent) %)" }
        if settings.subtitleVerticalPosition < 0.67 { return "Centre (\(percent) %)" }
        return "Bas (\(percent) %)"
    }

    private var subtitleDelayBinding: Binding<Double> {
        Binding(
            get: { Double(model.subtitleDelayMs) },
            set: { model.setSubtitleDelay(clampDelay(Int($0.rounded()))) }
        )
    }

    private var audioDelayBinding: Binding<Double> {
        Binding(
            get: { Double(model.audioDelayMs) },
            set: { model.setAudioDelay(clampDelay(Int($0.rounded()))) }
        )
    }

    private func trackSubtitle(_ track: PlaybackTrack) -> String? {
        var parts: [String] = []
        if let language = track.language, !language.isEmpty { parts.append(language.uppercased()) }
        if let codec = track.codec, !codec.isEmpty { parts.append(codec) }
        if track.isExternal { parts.append("Externe") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func clampDelay(_ value: Int) -> Int {
        min(max(value, -10_000), 10_000)
    }

    private func delayLabel(_ milliseconds: Int) -> String {
        if milliseconds == 0 { return "0 ms" }
        return milliseconds > 0 ? "+\(milliseconds) ms" : "\(milliseconds) ms"
    }

    private func delayButtons(_ nudge: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            ForEach([-100, -50, 50, 100], id: \.self) { delta in
                Button {
                    nudge(delta)
                } label: {
                    Text(delta > 0 ? "+\(delta) ms" : "\(delta) ms")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func styleDouble(_ keyPath: ReferenceWritableKeyPath<AppSettings, Double>, range: ClosedRange<Double>) -> Binding<Double> {
        let store = settings
        return Binding(
            get: { store[keyPath: keyPath] },
            set: { value in
                store[keyPath: keyPath] = min(max(value, range.lowerBound), range.upperBound)
                model.applySettings()
            }
        )
    }

    private func styleBool(_ keyPath: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        let store = settings
        return Binding(
            get: { store[keyPath: keyPath] },
            set: { value in
                store[keyPath: keyPath] = value
                model.applySettings()
            }
        )
    }
}

// MARK: - Player settings

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var model: PlayerViewModel

    private let quickSkipPresets: [Double] = [30, 60, 85, 90, 120]

    init(model: PlayerViewModel) {
        self.model = model
    }

    var body: some View {
        PlayerSheetContainer(title: "Paramètres du lecteur") {
            PlayerSheetSection("Image et décodage", systemImage: "cpu") {
                Toggle(isOn: boolBinding(\.hardwareDecode)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Décodage matériel")
                            .font(.subheadline)
                        Text("Metal et VideoToolbox pour les flux HD et 4K.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.accentColor)
            }

            PlayerSheetSection("Progression et enchaînement", systemImage: "forward.end.fill") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Marquer comme vu à partir de")
                            .font(.subheadline)
                        Spacer()
                        Text("\(Int((settings.autoMarkSeenThreshold * 100).rounded())) %")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                    Slider(value: doubleBinding(\.autoMarkSeenThreshold), in: 0.70...0.95, step: 0.05)
                        .tint(.accentColor)
                }

                Toggle(isOn: boolBinding(\.autoPlayNext)) {
                    Label("Lire l'épisode suivant automatiquement", systemImage: "play.square.stack")
                        .font(.subheadline)
                }
                .tint(.accentColor)

                Toggle(isOn: boolBinding(\.autoRemoveDownloadedAfterWatching)) {
                    Label("Supprimer l'épisode téléchargé après visionnage", systemImage: "trash.slash")
                        .font(.subheadline)
                }
                .tint(.accentColor)
            }

            PlayerSheetSection("Gestes et saut rapide", systemImage: "hand.tap.fill") {
                Toggle(isOn: boolBinding(\.playerGesturesEnabled)) {
                    Label("Gestes tactiles activés", systemImage: "hand.draw.fill")
                        .font(.subheadline)
                }
                .tint(.accentColor)

                Stepper(value: doubleBinding(\.doubleTapSeekSeconds), in: 5...60, step: 5) {
                    HStack {
                        Text("Double-tap (avance / recul)")
                            .font(.subheadline)
                        Spacer()
                        Text("±\(Int(settings.doubleTapSeekSeconds)) s")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Saut rapide")
                            .font(.subheadline)
                        Spacer()
                        Text("+\(Int(settings.quickSkipSeconds)) s")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                    Stepper(value: doubleBinding(\.quickSkipSeconds), in: 5...300, step: 5) {
                        Text("Durée configurable (5 à 300 s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickSkipPresets, id: \.self) { value in
                                Button {
                                    settings.quickSkipSeconds = value
                                    model.applySettings()
                                } label: {
                                    Text("+\(Int(value)) s")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            settings.quickSkipSeconds == value ? Color.accentColor : Color.white.opacity(0.08),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            PlayerSheetSection("AniSkip", systemImage: "forward.frame.fill") {
                Toggle(isOn: boolBinding(\.aniskipEnabled)) {
                    Label("Activer AniSkip", systemImage: "sparkles.tv")
                        .font(.subheadline)
                }
                .tint(.accentColor)
                Toggle(isOn: boolBinding(\.autoSkipIntro)) {
                    Label("Passer automatiquement l'intro", systemImage: "backward.end.fill")
                        .font(.subheadline)
                }
                .tint(.accentColor)
                .disabled(!settings.aniskipEnabled)
                Toggle(isOn: boolBinding(\.autoSkipOutro)) {
                    Label("Passer automatiquement l'outro", systemImage: "forward.end.fill")
                        .font(.subheadline)
                }
                .tint(.accentColor)
                .disabled(!settings.aniskipEnabled)
            }

            PlayerSheetSection("Confidentialité et lecture", systemImage: "eye.slash.fill") {
                Toggle(isOn: boolBinding(\.incognitoMode)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mode Incognito")
                            .font(.subheadline)
                        Text("Aucune position ni historique n'est enregistré pendant la lecture.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.accentColor)

                Toggle(isOn: boolBinding(\.keepScreenOn)) {
                    Label("Garder l'écran allumé", systemImage: "sun.max.fill")
                        .font(.subheadline)
                }
                .tint(.accentColor)

                Toggle(isOn: boolBinding(\.autoSyncTrackers)) {
                    Label("Synchroniser les trackers à la fin d'un épisode", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline)
                }
                .tint(.accentColor)
            }

            PlayerSheetSection("Téléchargements", systemImage: "arrow.down.circle.fill") {
                Toggle(isOn: boolBinding(\.downloadsWiFiOnly)) {
                    Label("Télécharger uniquement en Wi-Fi", systemImage: "wifi")
                        .font(.subheadline)
                }
                .tint(.accentColor)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Téléchargements simultanés")
                            .font(.subheadline)
                        Spacer()
                        Text("\(settings.downloadsMaxConcurrent)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                    Picker("Téléchargements simultanés", selection: intBinding(\.downloadsMaxConcurrent)) {
                        ForEach(1...5, id: \.self) { count in
                            Text("\(count)").tag(count)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }

    private func boolBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        let store = settings
        return Binding(
            get: { store[keyPath: keyPath] },
            set: { value in
                store[keyPath: keyPath] = value
                model.applySettings()
            }
        )
    }

    private func doubleBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Double>) -> Binding<Double> {
        let store = settings
        return Binding(
            get: { store[keyPath: keyPath] },
            set: { value in
                store[keyPath: keyPath] = value
                model.applySettings()
            }
        )
    }

    private func intBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Int>) -> Binding<Int> {
        let store = settings
        return Binding(
            get: { store[keyPath: keyPath] },
            set: { value in
                store[keyPath: keyPath] = value
                model.applySettings()
            }
        )
    }
}

// MARK: - Episodes

struct PlayerEpisodesSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject var model: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    init(model: PlayerViewModel) {
        self.model = model
    }

    var body: some View {
        PlayerSheetContainer(title: "Épisodes") {
            PlayerSheetSection(model.anime.title, systemImage: "list.bullet.rectangle") {
                if model.playlist.isEmpty {
                    Text("Aucun autre épisode dans la liste de lecture.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.playlist) { episode in
                        episodeRow(episode)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func episodeRow(_ episode: Episode) -> some View {
        let isCurrent = episode.id == model.currentEpisode.id
        Button {
            if !isCurrent {
                model.playEpisode(episode)
            }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.episodeLabel)
                        .font(.subheadline.weight(isCurrent ? .bold : .medium))
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                    if let title = episode.title, !title.isEmpty {
                        Text(title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Label("En cours", systemImage: "waveform")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else if episode.seen {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Image(systemName: "play.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
