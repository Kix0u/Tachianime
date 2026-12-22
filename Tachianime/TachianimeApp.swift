import SwiftUI
import TachianimeKit

@main
struct TachianimeApp: App {
    @UIApplicationDelegateAdaptor(TachianimeAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            TachianimeRootView()
        }
    }
}
