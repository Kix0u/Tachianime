import SwiftUI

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
    @State private var showSources = false
    @State private var showEpisodes = false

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
                PlayerGestureLayer(model: model)
                    .ignoresSafeArea()
                if let countdown = model.countdownToNext, let next = model.nextEpisode {
                    nextEpisodeOverlay(countdown: countdown, next: next)
                }
                if model.isLocked {
                    lockedOverlay
                    skipButton
                } else {
                    PlayerControlsView(
                        model: model,
                        onClose: close,
                        onOpenSettings: { showSettings = true },
                        onOpenTracks: { showTracks = true },
                        onOpenSources: { showSources = true },
                        onOpenEpisodes: { showEpisodes = true }
                    )
                    .opacity(model.controlsVisible ? 1 : 0)
                    .allowsHitTesting(model.controlsVisible)
                    .animation(.easeInOut(duration: 0.2), value: model.controlsVisible)
                    skipButton
                }
            }

            if let hud = model.hud {
                PlayerHUDView(hud: hud)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .allowsHitTesting(false)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task {
            await model.start(env: env, anime: anime, episode: episode, playlist: playlist, initialSources: initialSources)
        }
        .onDisappear {
            model.stop()
        }
        .onChange(of: showSettings) { _, presented in model.setSheetPresented(presented) }
        .onChange(of: showTracks) { _, presented in model.setSheetPresented(presented) }
        .onChange(of: showSources) { _, presented in model.setSheetPresented(presented) }
        .onChange(of: showEpisodes) { _, presented in model.setSheetPresented(presented) }
        .sheet(isPresented: $showSettings) {
            PlayerSettingsSheet(model: model)
                .environmentObject(env)
        }
        .sheet(isPresented: $showTracks) {
            NavigationStack {
                PlayerTrackPickerView(model: model)
            }
            .environmentObject(env)
        }
        .sheet(isPresented: $showSources) {
            NavigationStack {
                sourcePickerSheet
            }
            .environmentObject(env)
        }
        .sheet(isPresented: $showEpisodes) {
            NavigationStack {
                EpisodePickerView(model: model)
            }
            .environmentObject(env)
        }
    }

    // MARK: - Overlays

    private var loadingOverlay: some View {
        ZStack {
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
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 28)

            VStack {
                HStack {
                    closeButton
                    Spacer()
                }
                Spacer()
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var closeButton: some View {
        Button {
            close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.top, 8)
        .accessibilityLabel("Fermer le lecteur")
    }

    private func errorOverlay(message: String) -> some View {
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
                Button("Fermer") {
                    close()
                }
                .buttonStyle(.bordered)
            }
            .tint(.white)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 22)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var skipButton: some View {
        if !model.isLocked, let interval = model.activeSkipInterval {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        model.skipCurrentInterval()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.end.fill")
                            Text(interval.kind.title)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 16)
                    .padding(.bottom, model.controlsVisible ? 128 : 28)
                }
            }
            .environment(\.colorScheme, .dark)
            .animation(.easeInOut(duration: 0.2), value: model.activeSkipInterval)
        }
    }

    private func nextEpisodeOverlay(countdown: Int, next: Episode) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Épisode suivant")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(next.title?.isEmpty == false ? "\(next.episodeLabel) · \(next.title ?? "")" : next.episodeLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("Lecture dans \(countdown) s")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer(minLength: 8)
                Button("Lire") {
                    model.playNextNow()
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                Button {
                    model.cancelAutoNext()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 26)
        }
        .environment(\.colorScheme, .dark)
    }

    private var lockedOverlay: some View {
        VStack {
            HStack {
                Button {
                    model.toggleLock()
                } label: {
                    Label("Déverrouiller", systemImage: "lock.open.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .padding(.top, 8)
                Spacer()
            }
            Spacer()
        }
        .environment(\.colorScheme, .dark)
    }

    private var sourcePickerSheet: some View {
        List {
            if model.sources.isEmpty {
                Text("Aucune source disponible.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.sources) { source in
                Button {
                    model.selectSource(source)
                    showSources = false
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sourceTitle(source))
                                .foregroundStyle(.primary)
                            Text(source.isHLS ? "Flux HLS" : "Fichier direct")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.currentSource?.id == source.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Fermer") {
                    showSources = false
                }
            }
        }
    }

    private func sourceTitle(_ source: VideoSource) -> String {
        var parts: [String] = [source.quality.isEmpty ? "Auto" : source.quality]
        if let server = source.server, !server.isEmpty {
            parts.append(server)
        }
        return parts.joined(separator: " · ")
    }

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

// MARK: - HUD

struct PlayerHUDView: View {
    let hud: PlayerHUD

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: hud.systemImage)
                .font(.system(size: 28, weight: .semibold))
            if let progress = hud.progress {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(.white)
                    .frame(width: 140)
            }
            Text(hud.text)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }
}
