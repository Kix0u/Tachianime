import AVKit
import SwiftUI

/// Player overlay with a top bar, central transport controls and a custom scrubber.
struct PlayerControlsView: View {
    @ObservedObject var model: PlayerViewModel
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    let onOpenTracks: () -> Void
    let onOpenSources: () -> Void
    let onOpenEpisodes: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 8)
            centerControls
            Spacer(minLength: 8)
            bottomBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background(alignment: .center) {
            LinearGradient(
                colors: [Color.black.opacity(0.62), Color.black.opacity(0.06), Color.black.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            circleButton(systemName: "chevron.down", accessibility: "Fermer le lecteur") {
                onClose()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.anime.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if model.isPiPAvailable {
                circleButton(
                    systemName: model.isPiPActive ? "pip.exit" : "pip.enter",
                    accessibility: model.isPiPActive ? "Quitter l'incrustation vidéo" : "Incrustation vidéo"
                ) {
                    model.togglePictureInPicture()
                }
            }
            if model.supportsAirPlay {
                AirPlayRoutePicker()
                    .frame(width: 40, height: 40)
                    .accessibilityLabel("Diffusion AirPlay")
            }
            circleButton(systemName: "list.bullet", accessibility: "Choisir un épisode") {
                onOpenEpisodes()
            }
            circleButton(systemName: "lock.open", accessibility: "Verrouiller les commandes") {
                model.toggleLock()
            }
        }
    }

    private var subtitleText: String {
        var parts: [String] = [model.currentEpisode.episodeLabel]
        if let source = model.currentSource {
            parts.append(source.quality.isEmpty ? "Auto" : source.quality)
            if let server = source.server, !server.isEmpty {
                parts.append(server)
            }
        }
        if !model.engineName.isEmpty {
            parts.append(model.engineName)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Center controls

    private var centerControls: some View {
        HStack(spacing: 20) {
            Button {
                model.showControls()
                model.playPrevious()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(!model.hasPreviousEpisode)
            .opacity(model.hasPreviousEpisode ? 1 : 0.35)
            .accessibilityLabel("Épisode précédent")

            Button {
                let step = model.doubleTapSeekSeconds
                model.seek(by: -step)
                model.showTransientHUD(
                    kind: .seek,
                    systemImage: "gobackward.10",
                    text: "−\(Int(step.rounded())) s",
                    progress: nil,
                    autoHide: 0.8
                )
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.title2)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reculer de \(Int(model.doubleTapSeekSeconds.rounded())) secondes")

            Button {
                model.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 74, height: 74)
                    if model.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.2)
                    } else {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .offset(x: model.isPlaying ? 0 : 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Lecture")

            Button {
                let step = model.doubleTapSeekSeconds
                model.seek(by: step)
                model.showTransientHUD(
                    kind: .seek,
                    systemImage: "goforward.10",
                    text: "+\(Int(step.rounded())) s",
                    progress: nil,
                    autoHide: 0.8
                )
            } label: {
                Image(systemName: "goforward.10")
                    .font(.title2)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Avancer de \(Int(model.doubleTapSeekSeconds.rounded())) secondes")

            Button {
                model.showControls()
                model.playNext()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(!model.hasNextEpisode)
            .opacity(model.hasNextEpisode ? 1 : 0.35)
            .accessibilityLabel("Épisode suivant")
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            PlayerScrubber(
                currentTime: model.currentTime,
                duration: model.duration,
                onSeek: { time in
                    model.seek(to: time)
                },
                onInteract: {
                    model.showControls()
                }
            )
            HStack(spacing: 6) {
                Text(PlayerTimeFormatter.string(model.currentTime))
                    .font(.caption.monospacedDigit())
                Text("/")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                Text(PlayerTimeFormatter.string(model.duration))
                    .font(.caption.monospacedDigit())
                Spacer(minLength: 6)
                Button {
                    model.showControls()
                    onOpenSettings()
                } label: {
                    Text(PlayerViewModel.formatRate(model.rate))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Vitesse de lecture")
                circleButton(systemName: "captions.bubble", accessibility: "Sous-titres et audio") {
                    onOpenTracks()
                }
                circleButton(systemName: "rectangle.stack", accessibility: "Sources vidéo") {
                    onOpenSources()
                }
                circleButton(systemName: "aspectratio", accessibility: "Mode d'affichage") {
                    model.cycleAspectMode()
                }
                circleButton(systemName: "gearshape", accessibility: "Réglages du lecteur") {
                    onOpenSettings()
                }
            }
        }
    }

    // MARK: - Buttons

    private func circleButton(systemName: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button {
            model.showControls()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }
}

// MARK: - Scrubber

struct PlayerScrubber: View {
    let currentTime: Double
    let duration: Double
    let onSeek: (Double) -> Void
    let onInteract: () -> Void

    @State private var isDragging = false
    @State private var dragTime: Double = 0

    private var effectiveDuration: Double { max(duration, 0.001) }
    private var displayedTime: Double {
        let value = isDragging ? dragTime : currentTime
        return min(max(value, 0), effectiveDuration)
    }
    private var progress: Double {
        min(max(displayedTime / effectiveDuration, 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let knobSize: CGFloat = isDragging ? 18 : 13
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.25))
                    .frame(height: 4)
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(4, width * progress), height: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: max(0, min(width - knobSize, width * progress - knobSize / 2)))
                if isDragging {
                    Text(PlayerTimeFormatter.string(dragTime))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .foregroundStyle(.white)
                        .fixedSize()
                        .offset(x: max(0, min(width - 56, width * progress - 28)), y: -28)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: 34, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onInteract()
                        if !isDragging {
                            isDragging = true
                        }
                        let fraction = min(max(value.location.x / width, 0), 1)
                        dragTime = fraction * effectiveDuration
                    }
                    .onEnded { value in
                        let fraction = min(max(value.location.x / width, 0), 1)
                        let target = fraction * effectiveDuration
                        isDragging = false
                        onSeek(target)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isDragging)
        }
        .frame(height: 34)
        .opacity(duration > 0 ? 1 : 0.55)
        .disabled(duration <= 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position de lecture")
        .accessibilityValue("\(PlayerTimeFormatter.string(currentTime)) sur \(PlayerTimeFormatter.string(duration))")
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
}

// MARK: - AirPlay

struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.backgroundColor = .clear
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
    }
}

// MARK: - Time formatting

enum PlayerTimeFormatter {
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
}
