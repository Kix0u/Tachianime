import Combine
import SwiftUI

/// Entry point of every Tachianime screen. The app shell only hosts this view.
@MainActor
public struct TachianimeRootView: View {
    @StateObject private var env = AppEnvironment()
    @StateObject private var settings = AppSettings.shared
    @StateObject private var lock = BiometricLockController()
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        ZStack {
            RootTabView()
                .environmentObject(env)
                .environmentObject(env.settings)
                .environmentObject(env.library)
                .environmentObject(env.extensions)
                .environmentObject(env.trackers)
                .environmentObject(env.downloads)
                .environmentObject(env.backup)
                .tint(Color(hex: settings.accentHex))
                .preferredColorScheme(settings.theme.colorScheme)
                .presentsExtensionWebView()
                // Sub-stores are nested ObservableObjects: forward their changes so every screen
                // observing only AppEnvironment still refreshes.
                .onReceive(env.library.objectWillChange) { _ in env.objectWillChange.send() }
                .onReceive(env.extensions.objectWillChange) { _ in env.objectWillChange.send() }
                .onReceive(env.trackers.objectWillChange) { _ in env.objectWillChange.send() }
                .onReceive(env.downloads.objectWillChange) { _ in env.objectWillChange.send() }
                .onReceive(env.backup.objectWillChange) { _ in env.objectWillChange.send() }
                .onReceive(env.settings.objectWillChange) { _ in env.objectWillChange.send() }
                .task {
                    await env.bootstrap()
                    if env.settings.biometricLockEnabled, !lock.isLocked {
                        lock.lockNow()
                        await lock.authenticate()
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background, env.settings.autoSyncTrackers {
                        Task { await env.trackers.syncAll() }
                    }
                    lock.handleScenePhase(newPhase, settings: env.settings)
                }
                .onReceive(NotificationCenter.default.publisher(for: .tachianimeLockRequested)) { _ in
                    lock.lockNow()
                    Task { await lock.authenticate() }
                }

            if env.settings.hideAppPreview, scenePhase != .active {
                PrivacyShieldView()
                    .transition(.opacity)
                    .zIndex(1)
            }

            if lock.isLocked {
                AppLockScreen(lock: lock)
                    .environmentObject(env)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: scenePhase != .active)
        .animation(.easeInOut(duration: 0.18), value: lock.isLocked)
    }
}

// MARK: - Privacy shield (app switcher snapshot)

private struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#6A5DF2"), Color(hex: "#FF5E7A")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 72, height: 72)
                .blur(radius: 2)
                Text("Tachianime")
                    .font(.title3.weight(.bold))
                    .blur(radius: 2.5)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Biometric lock screen

private struct AppLockScreen: View {
    @ObservedObject var lock: BiometricLockController

    private var biometryName: String { BiometricLockController.biometryLabel }

    var body: some View {
        ZStack {
            TachianimeBackground()
                .ignoresSafeArea()
            VStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#6A5DF2"), Color(hex: "#FF5E7A")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "play.fill")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 84, height: 84)
                .shadow(color: Color(hex: "#6A5DF2").opacity(0.35), radius: 16, y: 8)

                VStack(spacing: 6) {
                    Text("Tachianime est verrouillé")
                        .font(.title3.weight(.bold))
                    Text("Authentifiez-vous avec \(biometryName == "code" ? "le code de votre appareil" : biometryName) pour retrouver votre bibliothèque.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 28)

                if let error = lock.lastError, !error.isEmpty {
                    S6InlineMessage(text: error)
                        .padding(.horizontal, 24)
                }

                Button {
                    Task { await lock.authenticate() }
                } label: {
                    HStack(spacing: 8) {
                        if lock.isAuthenticating {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Label("Déverrouiller", systemImage: biometryName == "Face ID" ? "faceid" : "lock.open.fill")
                    }
                    .frame(maxWidth: 260)
                }
                .buttonStyle(TachiProminentButtonStyle(tint: Color(hex: "#6A5DF2")))
                .disabled(lock.isAuthenticating)
                .padding(.top, 4)
            }
            .padding(24)
            .glassSurface(cornerRadius: 28)
            .padding(24)
        }
    }
}
