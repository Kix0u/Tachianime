import AVKit
import SwiftUI

/// Floating player controls: Liquid Glass top bar, interactive timeline with AniSkip markers,
/// quality / speed / aspect selectors, transport buttons and the HUD gauges.
struct PlayerOverlayView: View {
    @ObservedObject var model: PlayerViewModel

    let onClose: () -> Void
    let onOpenSettings: () -> Void
    let onOpenTracks: () -> Void
    let onOpenQualities: () -> Void
    let onOpenEpisodes: () -> Void

    @State private var showRemaining = false
    @State private var scrubTime: Double?

    private static let speedOptions: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    init(
        model: PlayerViewModel,
        onClose: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenTracks: @escaping () -> Void,
        onOpenQualities: @escaping () -> Void,
        onOpenEpisodes: @escaping () -> Void
    ) {
        self._model = ObservedObject(wrappedValue: model)
        self.onClose = onClose
        self.onOpenSettings = onOpenSettings
        self.onOpenTracks = onOpenTracks
        self.onOpenQualities = onOpenQualities
        self.onOpenEpisodes = onOpenEpisodes
    }

    var body: some View {
        ZStack {
            scrim

            VStack(spacing: 0) {
                if model.controlsVisible && !model.isLocked {
                    topBar
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let banner = model.skipBanner, !banner.isEmpty {
                    skipBanner(banner)
                }
                Spacer(minLength: 0)
                if model.controlsVisible && !model.isLocked {
                    bottomBar
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)

            hudLayer
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: model.controlsVisible)
        .animation(.easeInOut(duration: 0.22), value: model.skipBanner)
        .animation(.easeInOut(duration: 0.18), value: model.isLocked)
        .animation(.easeOut(duration: 0.16), value: model.hud?.id)
    }

    // MARK: - Scrim

    private var scrim: some View {
        LinearGradient(
            colors: [Color.black.opacity(0.58), Color.black.opacity(0.08), Color.black.opacity(0.68)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            barButton("chevron.left", accessibility: "Retour") {
                onClose()
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(model.anime.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(episodeSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 4)

            barButton("lock.open", accessibility: "Verrouiller les commandes") {
                model.toggleLock()
            }

            barButton(
                model.isPiPActive ? "pip.exit" : "pip.enter",
                accessibility: model.isPiPActive ? "Quitter l'incrustation vidéo" : "Incrustation vidéo",
                disabled: !model.isPiPAvailable
            ) {
                model.togglePictureInPicture()
            }

            if model.supportsAirPlay {
                PlayerAirPlayRoutePicker()
                    .frame(width: 34, height: 34)
                    .accessibilityLabel("Diffusion AirPlay")
            }

            barButton("captions.bubble", accessibility: "Pistes audio et sous-titres") {
                model.showControls()
                onOpenTracks()
            }

            barButton("gearshape", accessibility: "Réglages du lecteur") {
                model.showControls()
                onOpenSettings()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .glassSurface(cornerRadius: 22)
    }

    private var episodeSubtitle: String {
        var parts: [String] = [model.currentEpisode.episodeLabel]
        if let title = model.currentEpisode.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            parts.append(title)
        }
        if model.isIncognito {
            parts.append("Incognito")
        }
        return parts.joined(separator: " · ")
    }

    private func barButton(
        _ systemName: String,
        accessibility: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .opacity(disabled ? 0.35 : 1)
        .disabled(disabled)
        .accessibilityLabel(accessibility)
    }

    // MARK: - Skip banner

    private func skipBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "forward.end.fill")
                .font(.caption.weight(.bold))
            Text(text)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassPill()
        .padding(.top, 8)
        .allowsHitTesting(false)
        .accessibilityLabel(text)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            PlayerTimelineView(
                currentTime: model.currentTime,
                duration: model.duration,
                skipIntervals: model.skipIntervals,
                onScrub: { time in
                    scrubTime = time
                },
                onSeek: { time in
                    scrubTime = nil
                    model.seek(to: time)
                },
                onInteract: {
                    model.showControls()
                }
            )

            HStack(spacing: 8) {
                timeToggle
                Spacer(minLength: 4)
                qualitySelector
                speedSelector
                aspectSelector
            }

            HStack(spacing: 18) {
                transportButton(
                    systemName: "backward.end.fill",
                    label: "Épisode précédent",
                    disabled: !model.hasPreviousEpisode
                ) {
                    model.showControls()
                    model.playPrevious()
                }

                quickSkipButton

                playPauseButton

                transportButton(
                    systemName: "forward.end.fill",
                    label: "Épisode suivant",
                    disabled: !model.hasNextEpisode
                ) {
                    model.showControls()
                    model.playNext()
                }

                transportButton(systemName: "list.bullet", label: "Choisir un épisode") {
                    model.showControls()
                    onOpenEpisodes()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 24)
    }

    private var displayedTime: Double {
        scrubTime ?? model.currentTime
    }

    private var timeToggle: some View {
        Button {
            showRemaining.toggle()
            model.showControls()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: showRemaining ? "hourglass" : "clock")
                    .font(.caption2.weight(.semibold))
                Text(timeText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.white.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showRemaining ? "Temps restant" : "Temps écoulé")
        .accessibilityHint("Toucher pour basculer entre le temps écoulé et le temps restant")
    }

    private var timeText: String {
        let duration = max(model.duration, 0)
        let raw = displayedTime.isFinite ? displayedTime : 0
        let time = duration > 0 ? min(max(raw, 0), duration) : max(raw, 0)
        if showRemaining {
            return "-" + PlayerTimeFormatter.string(max(duration - time, 0))
        }
        return PlayerTimeFormatter.string(time)
    }

    private var qualityText: String {
        let raw = model.currentSource?.quality.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "Auto" : raw
    }

    private var qualitySelector: some View {
        Button {
            model.showControls()
            onOpenQualities()
        } label: {
            chipLabel(text: qualityText, systemImage: "rectangle.stack")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Qualité et miroirs : \(qualityText)")
    }

    private var speedSelector: some View {
        Menu {
            ForEach(Self.speedOptions, id: \.self) { option in
                Button {
                    model.setRate(option)
                } label: {
                    if isCurrentRate(option) {
                        Label(PlayerViewModel.formatRate(Float(option)), systemImage: "checkmark")
                    } else {
                        Text(PlayerViewModel.formatRate(Float(option)))
                    }
                }
            }
        } label: {
            chipLabel(text: PlayerViewModel.formatRate(model.rate), systemImage: "speedometer")
        }
        .accessibilityLabel("Vitesse de lecture : \(PlayerViewModel.formatRate(model.rate))")
    }

    private var aspectSelector: some View {
        Menu {
            ForEach(PlayerAspectMode.allCases) { mode in
                Button {
                    model.setAspectMode(mode)
                } label: {
                    if model.aspectMode == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Label(mode.title, systemImage: mode.systemImage)
                    }
                }
            }
        } label: {
            chipLabel(text: model.aspectMode.title, systemImage: "aspectratio")
        }
        .accessibilityLabel("Ratio d'aspect : \(model.aspectMode.title)")
    }

    private func isCurrentRate(_ option: Double) -> Bool {
        abs(Double(model.rate) - option) < 0.005
    }

    private func chipLabel(text: String, systemImage: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.white.opacity(0.10), in: Capsule())
        .contentShape(Capsule())
    }

    private func transportButton(
        systemName: String,
        label: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 42, height: 42)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .opacity(disabled ? 0.32 : 1)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private var quickSkipButton: some View {
        let seconds = max(1, Int(model.quickSkipSeconds.rounded()))
        return Button {
            model.skipForward()
            model.showControls()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "goforward.plus")
                    .font(.caption2.weight(.bold))
                Text("+\(seconds)s")
                    .font(.footnote.weight(.bold).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.white.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Avancer de \(seconds) secondes")
    }

    private var playPauseButton: some View {
        Button {
            model.togglePlayPause()
        } label: {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 58, height: 58)
                Circle()
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                    .frame(width: 58, height: 58)
                if model.isBuffering {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 23, weight: .bold))
                        .offset(x: model.isPlaying ? 0 : 2)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel(model.isPlaying ? "Pause" : "Lecture")
    }

    // MARK: - HUD

    @ViewBuilder
    private var hudLayer: some View {
        if let hud = model.hud {
            if hud.kind == .brightness || hud.kind == .volume {
                HStack {
                    if hud.kind == .volume {
                        Spacer(minLength: 0)
                    }
                    PlayerSideGauge(hud: hud)
                    if hud.kind == .brightness {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 24)
                .allowsHitTesting(false)
                .transition(.opacity)
            } else {
                PlayerCenterHUD(hud: hud)
                    .padding(.horizontal, 28)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
    }
}

// MARK: - Timeline

private struct PlayerTimelineView: View {
    let currentTime: Double
    let duration: Double
    let skipIntervals: [SkipInterval]
    let onScrub: (Double?) -> Void
    let onSeek: (Double) -> Void
    let onInteract: () -> Void

    @State private var isDragging = false
    @State private var dragTime: Double = 0

    private var effectiveDuration: Double {
        max(duration, 0.001)
    }

    private var displayedTime: Double {
        let raw = isDragging ? dragTime : currentTime
        return min(max(raw.isFinite ? raw : 0, 0), effectiveDuration)
    }

    private var progress: Double {
        min(max(displayedTime / effectiveDuration, 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(width: width, height: 5)
                    .offset(y: 10)
                Capsule()
                    .fill(.white.opacity(0.62))
                    .frame(width: width * progress, height: 5)
                    .offset(y: 10)
                ForEach(skipIntervals) { interval in
                    marker(for: interval, width: width)
                }
                Circle()
                    .fill(.white)
                    .frame(width: isDragging ? 16 : 12, height: isDragging ? 16 : 12)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: knobOffset(width: width), y: isDragging ? 4 : 6)
                if isDragging {
                    Text(PlayerTimeFormatter.string(displayedTime))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .fixedSize()
                        .offset(x: bubbleOffset(width: width), y: -16)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: 30, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        onInteract()
                        if !isDragging {
                            isDragging = true
                        }
                        let fraction = min(max(value.location.x / width, 0), 1)
                        dragTime = fraction * effectiveDuration
                        onScrub(dragTime)
                    }
                    .onEnded { value in
                        guard duration > 0 else {
                            isDragging = false
                            onScrub(nil)
                            return
                        }
                        let fraction = min(max(value.location.x / width, 0), 1)
                        let target = fraction * effectiveDuration
                        isDragging = false
                        onSeek(target)
                    }
            )
        }
        .frame(height: 30)
        .opacity(duration > 0 ? 1 : 0.55)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position de lecture")
        .accessibilityValue("\(PlayerTimeFormatter.string(displayedTime)) sur \(PlayerTimeFormatter.string(duration))")
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let step = max(duration / 100, 5)
            switch direction {
            case .increment:
                onSeek(min(currentTime + step, duration))
            case .decrement:
                onSeek(max(currentTime - step, 0))
            @unknown default:
                break
            }
        }
    }

    @ViewBuilder
    private func marker(for interval: SkipInterval, width: CGFloat) -> some View {
        let startFraction = min(max(interval.startTime / effectiveDuration, 0), 1)
        let endFraction = min(max(interval.endTime / effectiveDuration, 0), 1)
        let markerWidth = max(3, width * (endFraction - startFraction))
        let x = min(width * startFraction, max(0, width - markerWidth))
        Capsule()
            .fill(markerColor(for: interval.kind))
            .frame(width: markerWidth, height: 6)
            .offset(x: x, y: 9.5)
            .allowsHitTesting(false)
    }

    private func markerColor(for kind: SkipInterval.Kind) -> Color {
        switch kind {
        case .opening, .mixedOpening:
            return Color(red: 0.25, green: 0.85, blue: 0.45)
        case .ending, .mixedEnding:
            return Color(red: 1.0, green: 0.62, blue: 0.20)
        case .recap:
            return Color(red: 0.98, green: 0.85, blue: 0.25)
        }
    }

    private func knobOffset(width: CGFloat) -> CGFloat {
        let knob: CGFloat = isDragging ? 16 : 12
        return min(max(width * progress - knob / 2, 0), max(0, width - knob))
    }

    private func bubbleOffset(width: CGFloat) -> CGFloat {
        min(max(width * progress - 30, 0), max(0, width - 62))
    }
}

// MARK: - HUD views

private struct PlayerSideGauge: View {
    let hud: PlayerHUD

    var body: some View {
        let value = min(max(hud.progress ?? 0, 0), 1)
        VStack(spacing: 10) {
            Image(systemName: hud.systemImage)
                .font(.system(size: 22, weight: .semibold))
                .frame(height: 26)
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(.white.opacity(0.22))
                    .frame(width: 8, height: 120)
                Capsule()
                    .fill(.white)
                    .frame(width: 8, height: max(6, 120 * value))
            }
            Text(hud.text)
                .font(.caption.weight(.semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: 96)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .glassSurface(cornerRadius: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hud.text)
    }
}

private struct PlayerCenterHUD: View {
    let hud: PlayerHUD

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: hud.systemImage)
                .font(.system(size: 28, weight: .semibold))
            if let progress = hud.progress {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(.white)
                    .frame(width: 150)
            }
            Text(hud.text)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .glassSurface(cornerRadius: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hud.text)
    }
}

// MARK: - AirPlay

private struct PlayerAirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.backgroundColor = .clear
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = .white
        uiView.activeTintColor = .white
    }
}

// MARK: - Time formatting

private enum PlayerTimeFormatter {
    static func string(_ time: Double) -> String {
        guard time.isFinite, time > 0 else { return "0:00" }
        let total = Int(time.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    static func delta(_ seconds: Double) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let total = Int(abs(seconds).rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return sign + String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return sign + String(format: "%02d:%02d", minutes, secs)
    }
}
