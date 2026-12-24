import Foundation
import LocalAuthentication
import SwiftUI

extension Notification.Name {
    /// Posted when the user asks to lock the app immediately from the security settings.
    static let tachianimeLockRequested = Notification.Name("app.tachianime.lockRequested")
}

/// Drives the Face ID / Touch ID app lock and its inactivity delay.
/// The controller is owned by the app root and follows the scene phase.
@MainActor
final class BiometricLockController: ObservableObject {
    @Published private(set) var isLocked = false
    @Published private(set) var isAuthenticating = false
    @Published var lastError: String?

    /// Moment at which the app moved to the background (used for the delayed lock).
    private var backgroundedAt: Date?

    /// Localized biometry name available on this device ("Face ID", "Touch ID" or "code").
    nonisolated static var biometryLabel: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "code"
        }
    }

    /// True when the device can authenticate with biometrics or its passcode.
    nonisolated static var authenticationAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// True when hardware biometrics (Face ID / Touch ID) are enrolled.
    nonisolated static var biometricsAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    func lockNow() {
        isLocked = true
        lastError = nil
    }

    /// Presents the system authentication prompt and unlocks the app on success.
    func authenticate() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        lastError = nil
        let context = LAContext()
        context.localizedCancelTitle = "Annuler"
        context.localizedFallbackTitle = "Utiliser le code"
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Déverrouillez Tachianime pour accéder à votre bibliothèque."
            )
            if success {
                isLocked = false
                lastError = nil
            } else {
                lastError = "Authentification refusée."
            }
        } catch {
            lastError = "Déverrouillage impossible. Réessayez."
        }
        isAuthenticating = false
    }

    /// Applies the lock policy when the scene phase changes.
    func handleScenePhase(_ phase: ScenePhase, settings: AppSettings) {
        switch phase {
        case .background:
            backgroundedAt = Date()
            if settings.biometricLockEnabled, settings.biometricLockDelay == 0 {
                lockNow()
            }
        case .active:
            defer { backgroundedAt = nil }
            guard settings.biometricLockEnabled else {
                isLocked = false
                lastError = nil
                return
            }
            // The system biometry prompt briefly inactivates the scene: never restart auth from there.
            if isAuthenticating { return }
            if isLocked {
                // Locked while in the background (immediate lock) or manually: ask to unlock now.
                Task { await authenticate() }
                return
            }
            // Cold launch transitions to active without a background timestamp: the root view
            // handles the initial lock, so only enforce the delay after a real background stay.
            if let backgroundedAt {
                let delay = TimeInterval(max(0, settings.biometricLockDelay))
                if Date().timeIntervalSince(backgroundedAt) >= delay {
                    lockNow()
                    Task { await authenticate() }
                }
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }
}
