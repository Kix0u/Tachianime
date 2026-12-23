import Foundation
import UIKit

/// Boxes a system completion handler so it can cross concurrency domains safely.
final class BackgroundCompletionHandler: @unchecked Sendable {
    let run: () -> Void

    init(_ run: @escaping () -> Void) {
        self.run = run
    }
}

/// Stores the system completion handlers delivered for background URLSession events.
final class BackgroundSessionRegistry: @unchecked Sendable {
    static let shared = BackgroundSessionRegistry()

    private let lock = NSLock()
    private var handlers: [String: BackgroundCompletionHandler] = [:]

    func register(_ handler: @escaping () -> Void, for identifier: String) {
        let box = BackgroundCompletionHandler(handler)
        lock.lock()
        handlers[identifier] = box
        lock.unlock()
    }

    func takeHandler(for identifier: String) -> BackgroundCompletionHandler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers.removeValue(forKey: identifier)
    }
}

/// App delegate bridge for background download events.
/// Wire it in the SwiftUI app with `@UIApplicationDelegateAdaptor(TachianimeAppDelegate.self)`.
public final class TachianimeAppDelegate: NSObject, UIApplicationDelegate {
    public override init() {
        super.init()
    }

    public func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundSessionRegistry.shared.register(completionHandler, for: identifier)
    }
}
