import Foundation
import SwiftUI

private struct PlayerSubtitleFontOption: Identifiable, Hashable {
    let value: String
    let label: String
    var id: String { value }
}

/// Player settings: orientation, gestures, double-tap, quick-skip button, speed,
/// hardware decoding, subtitles, AniSkip and seen-marking threshold.
struct SettingsPlayerScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    private var settings: AppSettings { env.settings }
    private var accent: Color { Color(hex: settings.accentHex) }

    private let speedOptions: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    private let quickSkipPresets: [Int] = [30, 60, 85, 90, 120]
    private let subtitleFonts: [PlayerSubtitleFontOption] = [
        PlayerSubtitleFontOption(value: "system", label: "Système"),
        PlayerSubtitleFontOption(value: "Helvetica Neue", label: "Helvetica Neue"),
        PlayerSubtitleFontOption(value: "Avenir Next", label: "Avenir Next"),
        PlayerSubtitleFontOption(value: "Georgia", label: "Georgia"),
        PlayerSubtitleFontOption(value: "Menlo", label: "Menlo"),
        PlayerSubtitleFontOption(value: "Chalkboard SE", label: "Chalkboard SE")
    ]
    private let textColorPresets: [String] = ["#FFFFFF", "#FFF59D", "#FFD54F", "#81D4FA", "#A5D6A7", "#F48FB1"]
    private let outlineColorPresets: [String] = ["#000000", "#212121", "#3E2723", "#0D47A1", "#FFFFFF"]

    var body: some View {
        Form {
            playbackSection
            displaySection
            gesturesSection
            subtitleSection
            aniSkipSection
            seenThresholdSection
        }
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Lecteur")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
    }

    // MARK: Playback

    private var playbackSection: some View {
        Section {
            Picker("Orientation par défaut", selection: tachiSettingsBinding(settings, \.playerDefaultOrientation)) {
                Text("Système").tag("system")
                Text("Portrait").tag("portrait")
                Text("Paysage").tag("landscape")
            }

            Picker("Vitesse par défaut", selection: tachiSettingsBinding(settings, \.playerSpeed)) {
                ForEach(speedOptions, id: \.self) { value in
                    Text(playerSpeedLabel(value)).tag(value)
                }
            }

            TachiSettingsToggleRow(
                title: "Décodage matériel",
                subtitle: "Utilise Metal et VideoToolbox lorsque c'est possible pour réduire la consommation et la chaleur.",
                isOn: tachiSettingsBinding(settings, \.hardwareDecode)
            )
            TachiSettingsToggleRow(
                title: "Lire l'épisode suivant automatiquement",
                subtitle: "Enchaîne sur l'épisode suivant à la fin de la lecture.",
                isOn: tachiSettingsBinding(settings, \.autoPlayNext)
            )
            TachiSettingsToggleRow(
                title: "Reprendre à la dernière position",
                subtitle: "Rouvre l'épisode exactement là où vous l'aviez laissé.",
                isOn: tachiSettingsBinding(settings, \.rememberPlaybackPosition)
            )
        } header: {
            Text("Lecture")
        }
    }

    // MARK: Display

    private var displaySection: some View {
        Section {
            Picker("Qualité préférée", selection: tachiSettingsBinding(settings, \.preferredQuality)) {
                Text("Automatique (meilleure)").tag("auto")
                Text("1080p").tag("1080p")
                Text("720p").tag("720p")
                Text("480p").tag("480p")
                Text("360p").tag("360p")
            }

            Picker("Mode d'image", selection: tachiSettingsBinding(settings, \.playerAspectMode)) {
                Text("Ajuster").tag("fit")
                Text("Remplir").tag("fill")
                Text("Zoom").tag("zoom")
                Text("Étirer").tag("stretch")
                Text("Original").tag("original")
            }

            TachiSettingsToggleRow(
                title: "Garder l'écran allumé",
                subtitle: "Empêche la mise en veille pendant la lecture.",
                isOn: tachiSettingsBinding(settings, \.keepScreenOn)
            )
        } header: {
            Text("Affichage")
        }
    }

    // MARK: Gestures

    private var gesturesSection: some View {
        Section {
            TachiSettingsToggleRow(
                title: "Gestes tactiles du lecteur",
                subtitle: "Active les gestes de navigation, de luminosité, de volume et de double-tap.",
                isOn: tachiSettingsBinding(settings, \.playerGesturesEnabled)
            )

            TachiSettingsToggleRow(
                title: "Luminosité (glissement vertical)",
                subtitle: "Faites glisser sur la moitié gauche de l'image pour régler la luminosité.",
                isOn: tachiSettingsBinding(settings, \.playerBrightnessGesture)
            )
            .disabled(!settings.playerGesturesEnabled)

            TachiSettingsToggleRow(
                title: "Volume (glissement vertical)",
                subtitle: "Faites glisser sur la moitié droite de l'image pour régler le volume.",
                isOn: tachiSettingsBinding(settings, \.playerVolumeGesture)
            )
            .disabled(!settings.playerGesturesEnabled)

            Stepper(value: tachiSettingsBinding(settings, \.doubleTapSeekSeconds), in: 5...60, step: 5) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Double-tap : ±\(Int(settings.doubleTapSeekSeconds)) s")
                        .font(.body)
                    Text("Avancer ou reculer en double-tapant à gauche ou à droite (5 s à 60 s).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.playerGesturesEnabled)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Bouton de saut rapide")
                        .font(.body)
                    Spacer(minLength: 8)
                    Text("+\(Int(settings.quickSkipSeconds)) s")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .monospacedDigit()
                }
                Text("Durée du bouton dédié pour avancer d'un seul geste (valeur par défaut : +85 s).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Stepper(
                    "Ajuster la durée du saut rapide",
                    value: tachiSettingsBinding(settings, \.quickSkipSeconds),
                    in: 5...300,
                    step: 5
                )
                .labelsHidden()
                HStack(spacing: 8) {
                    ForEach(quickSkipPresets, id: \.self) { value in
                        Button("+\(value) s") {
                            settings.quickSkipSeconds = Double(value)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(settings.quickSkipSeconds == Double(value) ? accent : Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            settings.quickSkipSeconds == Double(value) ? accent.opacity(0.18) : Color.primary.opacity(0.06),
                            in: Capsule()
                        )
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Gestes tactiles")
        } footer: {
            TachiSettingsFootnote("Le double-tap et les gestes verticaux ne sont actifs que si les gestes tactiles du lecteur sont activés.")
        }
    }

    // MARK: Subtitles

    private var subtitleSection: some View {
        Section {
            Picker("Police des sous-titres", selection: subtitleFontBinding) {
                ForEach(subtitleFonts) { font in
                    Text(font.label).tag(font.value)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Taille : \(Int(settings.subtitleFontSize)) pt")
                    .font(.subheadline)
                Slider(value: tachiSettingsBinding(settings, \.subtitleFontSize), in: 10...48, step: 1)
            }
            .padding(.vertical, 2)

            TachiSettingsColorSwatches(
                title: "Couleur du texte",
                hexes: textColorPresets,
                selectedHex: settings.subtitleTextColorHex
            ) { hex in
                settings.subtitleTextColorHex = hex
            }

            TachiSettingsColorSwatches(
                title: "Couleur du contour",
                hexes: outlineColorPresets,
                selectedHex: settings.subtitleOutlineColorHex
            ) { hex in
                settings.subtitleOutlineColorHex = hex
            }

            TachiSettingsToggleRow(
                title: "Contour et ombre",
                subtitle: "Améliore la lisibilité des sous-titres sur les images claires.",
                isOn: tachiSettingsBinding(settings, \.subtitleShadowEnabled)
            )

            VStack(alignment: .leading, spacing: 8) {
                Text("Position verticale : \(Int((settings.subtitleVerticalPosition * 100).rounded())) %")
                    .font(.subheadline)
                Slider(value: tachiSettingsBinding(settings, \.subtitleVerticalPosition), in: 0...1, step: 0.01)
                subtitlePreview
            }
            .padding(.vertical, 2)
        } header: {
            Text("Sous-titres")
        } footer: {
            TachiSettingsFootnote("0 % place les sous-titres en haut de l'image, 100 % en bas. Le réglage s'applique aux pistes ASS, SSA, SRT et VTT.")
        }
    }

    private var subtitleFontBinding: Binding<String> {
        let store = env.settings
        let allowed = Set(subtitleFonts.map { $0.value })
        return Binding(
            get: { allowed.contains(store.subtitleFontName) ? store.subtitleFontName : "system" },
            set: { store.subtitleFontName = $0 }
        )
    }

    private var subtitlePreview: some View {
        let previewSize = max(12, CGFloat(settings.subtitleFontSize) * 0.62)
        let textColor = Color(hex: settings.subtitleTextColorHex)
        let outlineColor = Color(hex: settings.subtitleOutlineColorHex)
        let font: Font = settings.subtitleFontName == "system"
            ? .system(size: previewSize, weight: .bold)
            : .custom(settings.subtitleFontName, size: previewSize)
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.86))
            Text("Exemple de sous-titre")
                .font(font)
                .foregroundStyle(textColor)
                .shadow(color: settings.subtitleShadowEnabled ? outlineColor.opacity(0.95) : .clear, radius: 1.5)
                .shadow(color: settings.subtitleShadowEnabled ? outlineColor.opacity(0.85) : .clear, radius: 0, x: 1, y: 1)
                .padding(.top, 10 + CGFloat(settings.subtitleVerticalPosition) * 74)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .clipped()
        .accessibilityHidden(true)
    }

    // MARK: AniSkip

    private var aniSkipSection: some View {
        Section {
            TachiSettingsToggleRow(
                title: "Activer AniSkip (intro / outro)",
                subtitle: "Récupère les segments d'intro et d'outro de l'épisode pour proposer un saut en un geste.",
                isOn: tachiSettingsBinding(settings, \.aniskipEnabled)
            )
            TachiSettingsToggleRow(
                title: "Passer automatiquement l'intro",
                subtitle: "Saute l'intro dès que le segment démarre.",
                isOn: tachiSettingsBinding(settings, \.autoSkipIntro)
            )
            .disabled(!settings.aniskipEnabled)
            TachiSettingsToggleRow(
                title: "Passer automatiquement l'outro",
                subtitle: "Saute l'outro dès que le segment démarre.",
                isOn: tachiSettingsBinding(settings, \.autoSkipOutro)
            )
            .disabled(!settings.aniskipEnabled)
            TachiSettingsToggleRow(
                title: "Bouton de notification flottant",
                subtitle: "Affiche un bouton pour sauter le segment détecté pendant la lecture.",
                isOn: tachiSettingsBinding(settings, \.playerAniskipShowButton)
            )
            .disabled(!settings.aniskipEnabled)
        } header: {
            Text("AniSkip")
        } footer: {
            TachiSettingsFootnote("Les sauts automatiques restent inactifs lorsque AniSkip est désactivé ou lorsqu'aucun segment n'est disponible.")
        }
    }

    // MARK: Seen threshold

    private var seenThresholdSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Marquer comme vu")
                        .font(.subheadline)
                    Spacer(minLength: 8)
                    Text("\(Int((settings.autoMarkSeenThreshold * 100).rounded())) %")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .monospacedDigit()
                }
                Slider(value: tachiSettingsBinding(settings, \.autoMarkSeenThreshold), in: 0.70...0.95, step: 0.05)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Marquage vu")
        } footer: {
            TachiSettingsFootnote("Un épisode est marqué comme vu lorsque ce seuil de lecture est atteint (70 % à 95 %). La synchro des trackers intervient ensuite si elle est activée.")
        }
    }

    // MARK: Helpers

    private func playerSpeedLabel(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") || text.hasSuffix(",") {
            text.removeLast()
        }
        return text.replacingOccurrences(of: ".", with: ",") + "×"
    }
}
