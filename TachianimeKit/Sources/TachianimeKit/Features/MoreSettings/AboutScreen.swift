import Foundation
import SwiftUI

/// About screen: Tachianime identity, version, privacy note, project link and open-source components.
struct AboutScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    private var buildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

    private let components: [(name: String, role: String)] = [
        ("GRDB.swift", "Base de données SQLite locale"),
        ("Nuke", "Chargement et cache des images"),
        ("KSPlayer", "Moteur vidéo et sous-titres"),
        ("LibTorrentSPM", "Lecture des flux torrent"),
        ("SwiftSoup", "Analyse HTML des extensions"),
        ("ZIPFoundation", "Archives ZIP"),
        ("SwiftProtobuf", "Sauvegardes .tachibk"),
        ("KeychainAccess", "Stockage sécurisé des jetons"),
        ("UIImageColors", "Thème dynamique des pochettes"),
        ("CryptoSwift", "Chiffrement et hachage"),
        ("Kanna", "Analyse XML"),
        ("Alamofire", "Réseau HTTP")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                identityCard
                valuesCard
                projectCard
                componentsCard
                privacyNote
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("À propos")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
    }

    // MARK: Identity

    private var identityCard: some View {
        GlassCard(padding: 18, cornerRadius: 24) {
            VStack(spacing: 12) {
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
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 82, height: 82)
                .shadow(color: accent.opacity(0.35), radius: 14, y: 6)

                Text("Tachianime")
                    .font(.title2.weight(.bold))
                Text("Version \(appVersion) (\(buildNumber))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Application native de streaming et de gestion d'animés pour iPhone et iPad.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Values

    private var valuesCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                AboutBulletRow(
                    systemImage: "iphone",
                    tint: .blue,
                    title: "Native et locale",
                    detail: "Votre bibliothèque, votre historique, vos extensions et vos réglages restent sur cet appareil : aucun compte n'est requis."
                )
                Divider()
                AboutBulletRow(
                    systemImage: "square.and.arrow.down.on.square",
                    tint: .teal,
                    title: "Sauvegardes exportables",
                    detail: "Exportez et restaurez vos données au format .tachibk, .proto.gz ou .json, dans Fichiers, iCloud Drive ou via la feuille de partage."
                )
                Divider()
                AboutBulletRow(
                    systemImage: "chart.line.uptrend.xyaxis",
                    tint: .green,
                    title: "Suivi complet",
                    detail: "AniList, MyAnimeList, Kitsu, Simkl et Shikimori se connectent par OAuth2, avec des jetons protégés dans le trousseau de l'appareil."
                )
            }
        }
    }

    // MARK: Project

    private var projectCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Projet")
                    .font(.headline)
                Text("Le code source de Tachianime est ouvert. Consultez le dépôt pour suivre les versions, signaler un problème ou proposer une amélioration.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = URL(string: "https://github.com/Kix0u/Tachianime") {
                    Link(destination: url) {
                        Label("github.com/Kix0u/Tachianime", systemImage: "link")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: Components

    private var componentsCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Composants open source")
                    .font(.headline)
                ForEach(0..<components.count, id: \.self) { index in
                    let component = components[index]
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(component.name)
                            .font(.footnote.weight(.semibold))
                            .frame(minWidth: 120, alignment: .leading)
                        Text(component.role)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var privacyNote: some View {
        Text("Tachianime n'inclut ni régie publicitaire, ni pistage analytique. Les connexions aux trackers et aux dépôts d'extensions se font directement depuis votre appareil vers les services que vous choisissez.")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

private struct AboutBulletRow: View {
    let systemImage: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TachiSettingsIconTile(systemImage: systemImage, tint: tint, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
