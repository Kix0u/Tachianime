import Combine
import SwiftUI

/// Entry point of every Tachianime screen. The app shell only hosts this view.
@MainActor
public struct TachianimeRootView: View {
    @StateObject private var env = AppEnvironment()
    @StateObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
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
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background, env.settings.autoSyncTrackers {
                    Task { await env.trackers.syncAll() }
                }
            }
    }
}
