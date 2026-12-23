import Foundation
import LocalAuthentication
import SwiftUI

/// Security & privacy settings: Face ID / Touch ID lock (at launch or after an inactivity
/// delay), blurred app-switcher preview and immediate lock action.
struct SettingsSecurityScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var noticeMessage: String?
    @State private var errorMessage: String?
    @State private var showLockConfirmation = false

    private var settings: AppSettings { env.settings }

    /// Biometry / passcode availability is queried once per screen appearance.
    private let authenticationAvailable = BiometricLockController.authenticationAvailable
    private let biometricsAvailable = BiometricLockController.biometricsAvailable

    private let delayOptions: [(value: Int, label: String)] = [
        (0, "Immédiatement"),
        (60, "Après 1 minute"),
        (300, "Après 5 minutes")
    ]

    private var biometryName: String { BiometricLockController.biometryLabel }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                biometricSection
                previewSection
                infoCard
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Sécurité et confidentialité")
        .navigationBarTitleDisplayMode(.inline)
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
        .confirmationDialog(
            "Verrouiller Tachianime maintenant ?",
            isPresented: $showLockConfirmation,
            titleVisibility: .visible
        ) {
            Button("Verrouiller") {
                NotificationCenter.default.post(name: .tachianimeLockRequested, object: nil)
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("L'application demandera \(biometryName == "code" ? "votre code" : biometryName) pour revenir à votre bibliothèque.")
        }
    }

    // MARK: - Biometric lock

    private var biometricSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Verrouillage de l'application",
                subtitle: biometricsAvailable
                    ? "\(biometryName) ou code de l'appareil"
                    : "Code de l'appareil"
            )
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { settings.biometricLockEnabled },
                        set: { newValue in
                            guard authenticationAvailable else {
                                errorMessage = "Aucune authentification biométrique ou code n'est configuré sur cet appareil."
                                return
                            }
                            settings.biometricLockEnabled = newValue
                            DiagnosticsLog.shared.append(newValue
                                                         ? "Verrouillage biométrique activé."
                                                         : "Verrouillage biométrique désactivé.")
                        }
                    )) {
                        HStack(spacing: 12) {
                            TachiSettingsIconTile(systemImage: biometricsAvailable ? "faceid" : "lock.fill", tint: .indigo, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Verrouiller avec \(biometryName == "code" ? "le code" : biometryName)")
                                    .font(.body)
                                Text("Demande une authentification au lancement et à la reprise de l'application.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .disabled(!authenticationAvailable)

                    if !authenticationAvailable {
                        S6InlineMessage(
                            text: "Configurez Face ID, Touch ID ou un code dans les Réglages iOS pour activer le verrouillage.",
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Verrouiller après inactivité")
                            .font(.body)
                        Text("Délai avant de redemander l'authentification lorsque l'application passe en arrière-plan.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker("Verrouiller après inactivité", selection: Binding(
                            get: { settings.biometricLockDelay },
                            set: { settings.biometricLockDelay = $0 }
                        )) {
                            ForEach(delayOptions, id: \.value) { option in
                                Text(option.label).tag(option.value)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(!settings.biometricLockEnabled)
                    }

                    if settings.biometricLockEnabled {
                        Divider()
                        Button {
                            showLockConfirmation = true
                        } label: {
                            Label("Verrouiller maintenant", systemImage: "lock.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - App preview

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Confidentialité", subtitle: "Aperçu dans le sélecteur d'applications")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    TachiSettingsToggleRow(
                        title: "Masquer l'aperçu de l'application",
                        subtitle: "Floute l'écran dans le sélecteur d'applications iOS et lors du passage en arrière-plan.",
                        isOn: tachiSettingsBinding(settings, \.hideAppPreview)
                    )
                    Divider()
                    TachiSettingsToggleRow(
                        title: "Masquer le contenu NSFW",
                        subtitle: "Réduit l'affichage des contenus classés adultes dans l'application.",
                        isOn: tachiSettingsBinding(settings, \.nsfwHidden)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Info

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            S6InlineMessage(
                text: "L'authentification utilise LocalAuthentication (Face ID, Touch ID ou code de l'appareil). Aucune donnée biométrique n'est lue ni conservée par Tachianime.",
                systemImage: "lock.shield.fill",
                tint: .green
            )
            S6InlineMessage(
                text: "L'aperçu masqué remplace le contenu par un voile flouté dès que l'application n'est plus au premier plan, y compris dans le sélecteur d'applications.",
                systemImage: "eye.slash.fill",
                tint: .blue
            )
        }
    }
}
