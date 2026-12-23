import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Full screen native player. Reads the shared environment and dismisses itself when closed.
struct PlayerScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PlayerViewModel()

    private let anime: Anime
    private let episode: Episode
    private let playlist: [Episode]
    private let initialSources: [VideoSource]

    @State private var showSettings = false
    @State private var showTracks = false
    @State private var showQualities = false
    @State private var showEpisodes = false
    @State private var showUnlockButton = false

    init(anime: Anime, episode: Episode, playlist: [Episode] = [], initialSources: [VideoSource] = []) {
        self.anime = anime
        self.episode = episode
        self.playlist = playlist
        self.initialSources = initialSources
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerSurfaceRepresentable(container: model.surface)
                .ignoresSafeArea()

            switch model.phase {
            case .loading:
                loadingOverlay
            case let .failed(message):
                errorOverlay(message: message)
            case .ready:
                readyContent
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .environment(\.colorScheme, .dark)
        .task {
            await model.start(env: env, anime: anime, episode: episode, playlist: playlist, initialSources: initialSources)
        }
        .onDisappear {
            model.stop()
        }
        .onChange(of: model.isLocked) { _, locked in
            if !locked {
                showUnlockButton = false
            }
        }
        .onChange(of: showSettings) { _, presented in model.setSheetPresented(presented) }
        .onChange(of: showTracks) { _, presented in model.setSheetPresented(presented) }
        .onChange(of: showQualities) { _, presented in model.setSheetPresented(presented) }
        .onChange(of: showEpisodes) { _, presented in model.setSheetPresented(presented) }
        .sheet(isPresented: $showQualities) {
            PlayerQualitiesSheet(model: model)
                .environmentObject(env)
                .environmentObject(env.settings)
        }
        .sheet(isPresented: $showTracks) {
            PlayerTracksSheet(model: model)
                .environmentObject(env)
                .environmentObject(env.settings)
        }
        .sheet(isPresented: $showSettings) {
            PlayerSettingsSheet(model: model)
                .environmentObject(env)
                .environmentObject(env.settings)
        }
        .sheet(isPresented: $showEpisodes) {
            PlayerEpisodesSheet(model: model)
                .environmentObject(env)
                .environmentObject(env.settings)
        }
    }

    // MARK: - Ready state

    @ViewBuilder
    private var readyContent: some View {
        ZStack {
            PlayerGestureLayer(model: model)
                .ignoresSafeArea()

            PlayerOverlayView(
                model: model,
                onClose: close,
                onOpenSettings: { showSettings = true },
                onOpenTracks: { showTracks = true },
                onOpenQualities: { showQualities = true },
                onOpenEpisodes: { showEpisodes = true }
            )

            if model.isLocked {
                lockedLayer
            }

            skipButton

            if let countdown = model.countdownToNext, let next = model.nextEpisode {
                nextEpisodeOverlay(countdown: countdown, next: next)
            }

            if model.isTemporaryBoost {
                boostBadge
            }
        }
    }

    // MARK: - Loading and error overlays

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text("Chargement de la vidéo…")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("\(model.anime.title) · \(model.currentEpisode.episodeLabel)")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(26)
            .glassSurface(cornerRadius: 22)
            .padding(.horizontal, 28)

            VStack {
                HStack {
                    cornerCloseButton
                    Spacer()
                }
                Spacer()
            }
        }
    }

    private var cornerCloseButton: some View {
        Button {
            close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 40, height: 40)
                .foregroundStyle(.white)
                .glassPill(interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.top, 8)
        .accessibilityLabel("Fermer le lecteur")
    }

    private func errorOverlay(message: String) -> some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                Text("Lecture impossible")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                HStack(spacing: 12) {
                    Button("Réessayer") {
                        model.retry()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.tachianimeAccent)
                    Button("Fermer") {
                        close()
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
            }
            .padding(24)
            .glassSurface(cornerRadius: 24)
            .padding(.horizontal, 24)

            VStack {
                HStack {
                    cornerCloseButton
                    Spacer()
                }
                Spacer()
            }
        }
    }

    // MARK: - Locked controls

    private var lockedLayer: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showUnlockButton.toggle()
                    }
                }

            if showUnlockButton {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            model.toggleLock()
                            showUnlockButton = false
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.open.fill")
                                    .font(.caption.weight(.bold))
                                Text("Déverrouiller")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .glassPill(interactive: true)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Déverrouiller les commandes")
                        .padding(.trailing, 16)
                        .padding(.top, 10)
                    }
                    Spacer()
                }
                .transition(.opacity)
            }
        }
    }

    // MARK: - AniSkip floating button

    @ViewBuilder
    private var skipButton: some View {
        if let interval = model.activeSkipInterval {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        model.skipCurrentInterval()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "forward.end.fill")
                                .font(.footnote.weight(.bold))
                            Text(interval.kind.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .glassPill(interactive: true)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(interval.kind.title)
                    .padding(.trailing, 16)
                    .padding(.bottom, skipButtonBottomPadding)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .trailing)))
            .animation(.easeInOut(duration: 0.2), value: model.activeSkipInterval?.id)
        }
    }

    private var skipButtonBottomPadding: CGFloat {
        model.isLocked || !model.controlsVisible ? 36 : 172
    }

    // MARK: - Next episode countdown

    private func nextEpisodeOverlay(countdown: Int, next: Episode) -> some View {
        VStack(spacing: 12) {
            Text("Épisode suivant dans \(countdown) s")
                .font(.headline)
                .foregroundStyle(.white)
            Text(nextEpisodeTitle(next))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            HStack(spacing: 12) {
                Button("Lire maintenant") {
                    model.playNextNow()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.tachianimeAccent)
                Button("Annuler") {
                    model.cancelAutoNext()
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .padding(22)
        .glassSurface(cornerRadius: 24)
        .padding(.horizontal, 28)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func nextEpisodeTitle(_ episode: Episode) -> String {
        var parts: [String] = [episode.episodeLabel]
        if let title = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            parts.append(title)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Temporary speed badge

    private var boostBadge: some View {
        VStack {
            HStack(spacing: 5) {
                Image(systemName: "forward.fill")
                    .font(.caption.weight(.bold))
                Text("2x")
                    .font(.subheadline.weight(.heavy).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassPill()
            .padding(.top, 72)
            Spacer()
        }
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
        .accessibilityLabel("Lecture accélérée 2x")
    }

    // MARK: - Actions

    private func close() {
        model.stop()
        dismiss()
    }
}

// MARK: - Surface host

private struct PlayerSurfaceRepresentable: UIViewRepresentable {
    let container: UIView

    func makeUIView(context: Context) -> UIView {
        container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
    }
}

// MARK: - Gesture layer

private struct PlayerGestureLayer: View {
    @ObservedObject var model: PlayerViewModel

    var body: some View {
        PlayerGestureRepresentable(model: model)
    }
}

private struct PlayerGestureRepresentable: UIViewRepresentable {
    @ObservedObject var model: PlayerViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> PlayerUIGestureCaptureView {
        let view = PlayerUIGestureCaptureView(frame: .zero)
        view.backgroundColor = .clear
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: PlayerUIGestureCaptureView, context: Context) {
        context.coordinator.model = model
        let active = model.gesturesActive
        uiView.isUserInteractionEnabled = active
        if !active {
            context.coordinator.cancelActiveGesture()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: PlayerViewModel
        private weak var gestureView: PlayerUIGestureCaptureView?
        private let volumeControl = PlayerUIVolumeControl()

        private var dragMode: DragMode = .none
        private var dragStartLocation: CGPoint = .zero
        private var dragStartTime: Double = 0
        private var dragPreviewTime: Double = 0
        private var dragStartBrightness: Float = 0.5
        private var dragStartVolume: Float = 0.5
        private var isBoostActive = false
        private var lastHUDDate: Date = .distantPast

        private enum DragMode {
            case none
            case seek
            case brightness
            case volume
        }

        init(model: PlayerViewModel) {
            self.model = model
            super.init()
        }

        func attach(to view: PlayerUIGestureCaptureView) {
            gestureView = view
            view.clipsToBounds = true

            let volumeView = volumeControl.volumeView
            volumeView.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
            volumeView.alpha = 0.01
            volumeView.isUserInteractionEnabled = false
            view.addSubview(volumeView)
            volumeView.setNeedsLayout()
            volumeView.layoutIfNeeded()

            view.onSingleTap = { [weak self] _ in
                self?.handleSingleTap()
            }
            view.onDoubleTap = { [weak self] location in
                self?.handleDoubleTap(at: location)
            }
            view.onLongPressBegan = { [weak self] in
                self?.beginBoost()
            }
            view.onLongPressEnded = { [weak self] in
                self?.endBoost()
            }
            view.onPanBegan = { [weak self] location in
                self?.beginDrag(at: location)
            }
            view.onPanChanged = { [weak self] translation in
                self?.updateDrag(translation: translation)
            }
            view.onPanEnded = { [weak self] in
                self?.endDrag()
            }
            view.onPanCancelled = { [weak self] in
                self?.cancelDrag()
            }
        }

        func cancelActiveGesture() {
            if isBoostActive {
                isBoostActive = false
                model.endTemporaryBoost()
            }
            if dragMode != .none {
                dragMode = .none
                model.dismissHUD(after: 0.3)
            }
        }

        // MARK: - Taps

        private func handleSingleTap() {
            guard model.gesturesActive, !isBoostActive else { return }
            model.toggleControls()
        }

        private func handleDoubleTap(at location: CGPoint) {
            guard model.gesturesActive else { return }
            let width = max(gestureView?.bounds.width ?? 1, 1)
            let seconds = model.doubleTapSeekSeconds
            let forward = location.x >= width / 2
            let delta = forward ? seconds : -seconds
            model.seek(by: delta)
            model.showTransientHUD(
                kind: .seek,
                systemImage: forward ? "goforward" : "gobackward",
                text: "\(forward ? "+" : "-")\(Int(seconds.rounded())) s",
                progress: nil,
                autoHide: 0.8
            )
        }

        // MARK: - Long press

        private func beginBoost() {
            guard model.gesturesActive, model.isPlaying, !isBoostActive else { return }
            isBoostActive = true
            dragMode = .none
            model.beginTemporaryBoost()
        }

        private func endBoost() {
            guard isBoostActive else { return }
            isBoostActive = false
            model.endTemporaryBoost()
        }

        // MARK: - Pan gestures

        private func beginDrag(at location: CGPoint) {
            guard model.gesturesActive else { return }
            dragStartLocation = location
            dragMode = .none
            dragStartTime = model.currentTime
            dragPreviewTime = model.currentTime
            dragStartBrightness = Float(UIScreen.main.brightness)
            dragStartVolume = volumeControl.volume
        }

        private func updateDrag(translation: CGPoint) {
            guard model.gesturesActive, let view = gestureView else { return }
            let width = max(view.bounds.width, 1)
            let height = max(view.bounds.height, 1)
            let dx = translation.x
            let dy = translation.y

            if dragMode == .none {
                guard abs(dx) > 12 || abs(dy) > 12 else { return }
                if abs(dx) > abs(dy) * 1.15 {
                    guard model.duration > 0 else { return }
                    dragMode = .seek
                    dragPreviewTime = min(max(dragStartTime, 0), model.duration)
                } else {
                    dragMode = dragStartLocation.x < width / 2 ? .brightness : .volume
                }
            }

            let now = Date()
            switch dragMode {
            case .none:
                break
            case .seek:
                let total = max(model.duration, 0.1)
                let secondsPerPoint = 0.25
                let deltaSeconds = Double(dx) * secondsPerPoint
                let target = min(max(dragStartTime + deltaSeconds, 0), total)
                dragPreviewTime = target
                if now.timeIntervalSince(lastHUDDate) >= 0.05 {
                    lastHUDDate = now
                    model.showTransientHUD(
                        kind: .seek,
                        systemImage: "clock.arrow.circlepath",
                        text: "\(PlayerUIGestureFormatter.string(target)) · \(PlayerUIGestureFormatter.delta(deltaSeconds))",
                        progress: total > 0 ? target / total : nil,
                        autoHide: nil
                    )
                }
            case .brightness:
                let delta = -Float(dy / height) * 1.1
                let value = min(max(dragStartBrightness + delta, 0), 1)
                UIScreen.main.brightness = CGFloat(value)
                if now.timeIntervalSince(lastHUDDate) >= 0.05 {
                    lastHUDDate = now
                    model.showTransientHUD(
                        kind: .brightness,
                        systemImage: value <= 0.02 ? "sun.min.fill" : "sun.max.fill",
                        text: "Luminosité \(Int((value * 100).rounded())) %",
                        progress: Double(value),
                        autoHide: nil
                    )
                }
            case .volume:
                let delta = -Float(dy / height)
                let value = min(max(dragStartVolume + delta, 0), 1)
                volumeControl.volume = value
                if now.timeIntervalSince(lastHUDDate) >= 0.05 {
                    lastHUDDate = now
                    model.showTransientHUD(
                        kind: .volume,
                        systemImage: value <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        text: "Volume \(Int((value * 100).rounded())) %",
                        progress: Double(value),
                        autoHide: nil
                    )
                }
            }
        }

        private func endDrag() {
            let mode = dragMode
            dragMode = .none
            switch mode {
            case .seek:
                model.seek(to: dragPreviewTime)
                model.dismissHUD(after: 0.6)
            case .brightness, .volume:
                model.dismissHUD(after: 0.6)
            case .none:
                break
            }
        }

        private func cancelDrag() {
            if dragMode != .none {
                model.dismissHUD(after: 0.3)
            }
            dragMode = .none
        }
    }
}

// MARK: - UIKit gesture capture view

final class PlayerUIGestureCaptureView: UIView {
    var onSingleTap: ((CGPoint) -> Void)?
    var onDoubleTap: ((CGPoint) -> Void)?
    var onLongPressBegan: (() -> Void)?
    var onLongPressEnded: (() -> Void)?
    var onPanBegan: ((CGPoint) -> Void)?
    var onPanChanged: ((CGPoint) -> Void)?
    var onPanEnded: (() -> Void)?
    var onPanCancelled: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUpRecognizers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUpRecognizers()
    }

    private func setUpRecognizers() {
        let single = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        single.numberOfTapsRequired = 1
        let double = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.allowableMovement = 24

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false

        addGestureRecognizer(single)
        addGestureRecognizer(double)
        addGestureRecognizer(longPress)
        addGestureRecognizer(pan)
    }

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        onSingleTap?(recognizer.location(in: self))
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        onDoubleTap?(recognizer.location(in: self))
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            onLongPressBegan?()
        case .ended, .cancelled, .failed:
            onLongPressEnded?()
        default:
            break
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            onPanBegan?(recognizer.location(in: self))
        case .changed:
            onPanChanged?(recognizer.translation(in: self))
        case .ended:
            onPanEnded?()
        case .cancelled, .failed:
            onPanCancelled?()
        default:
            break
        }
    }
}

// MARK: - System volume

/// Drives the system volume through a hidden MPVolumeView slider.
@MainActor
private final class PlayerUIVolumeControl {
    let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 24, height: 24))

    private var slider: UISlider? {
        if let direct = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            return direct
        }
        return PlayerUIVolumeControl.findSlider(in: volumeView)
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider {
                return slider
            }
            if let nested = findSlider(in: subview) {
                return nested
            }
        }
        return nil
    }

    var volume: Float {
        get {
            slider?.value ?? AVAudioSession.sharedInstance().outputVolume
        }
        set {
            let clamped = min(max(newValue, 0), 1)
            if slider == nil {
                volumeView.setNeedsLayout()
                volumeView.layoutIfNeeded()
            }
            guard let slider else { return }
            slider.value = clamped
            slider.sendActions(for: .touchUpInside)
        }
    }
}

// MARK: - Gesture time formatting

private enum PlayerUIGestureFormatter {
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
        let minutes = total / 60
        let secs = total % 60
        return sign + String(format: "%02d:%02d", minutes, secs)
    }
}
