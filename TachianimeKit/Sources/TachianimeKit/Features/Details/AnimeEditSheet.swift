import Foundation
import SwiftUI
import UIKit

/// Lets the user correct the metadata of an anime (stored locally) and set a custom cover or tracker IDs.
struct AnimeEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let original: Anime
    let onSave: (Anime) -> Void

    @State private var title: String
    @State private var alternativeTitles: String
    @State private var synopsis: String
    @State private var genres: String
    @State private var studio: String
    @State private var year: String
    @State private var coverURL: String
    @State private var malId: String
    @State private var anilistId: String

    init(anime: Anime, onSave: @escaping (Anime) -> Void) {
        self.original = anime
        self.onSave = onSave
        _title = State(initialValue: anime.title)
        _alternativeTitles = State(initialValue: anime.alternativeTitles.joined(separator: ", "))
        _synopsis = State(initialValue: anime.description ?? "")
        _genres = State(initialValue: anime.genres.joined(separator: ", "))
        _studio = State(initialValue: anime.studio ?? "")
        _year = State(initialValue: anime.year.map(String.init) ?? "")
        _coverURL = State(initialValue: anime.customCoverURL ?? "")
        _malId = State(initialValue: anime.malId.map(String.init) ?? "")
        _anilistId = State(initialValue: anime.anilistId.map(String.init) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Informations") {
                    TextField("Titre", text: $title)
                        .textInputAutocapitalization(.sentences)
                    TextField("Titres alternatifs (séparés par des virgules)", text: $alternativeTitles)
                        .textInputAutocapitalization(.sentences)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Synopsis")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $synopsis)
                            .frame(minHeight: 110)
                            .scrollContentBackground(.hidden)
                    }
                    TextField("Genres (séparés par des virgules)", text: $genres)
                        .textInputAutocapitalization(.words)
                    TextField("Studio", text: $studio)
                        .textInputAutocapitalization(.words)
                    TextField("Année", text: $year)
                        .keyboardType(.numberPad)
                }

                Section {
                    TextField("URL de la pochette personnalisée", text: $coverURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                } header: {
                    Text("Pochette")
                } footer: {
                    Text("Laissez vide pour utiliser la pochette fournie par la source. L'image doit être accessible publiquement (https).")
                }

                Section {
                    TextField("Identifiant MyAnimeList", text: $malId)
                        .keyboardType(.numberPad)
                    TextField("Identifiant AniList", text: $anilistId)
                        .keyboardType(.numberPad)
                } header: {
                    Text("Trackers")
                } footer: {
                    Text("Ces identifiants servent au suivi de progression et au passage automatique des intros et des outros. Ils sont détectés automatiquement quand la source les fournit.")
                }
            }
            .navigationTitle("Modifier l'animé")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Enregistrer") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        var updated = original
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            updated.title = cleanTitle
        }
        updated.alternativeTitles = TachiText.splitCommaList(alternativeTitles)
        let cleanSynopsis = synopsis.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.description = cleanSynopsis.isEmpty ? nil : cleanSynopsis
        updated.genres = TachiText.splitCommaList(genres)
        let cleanStudio = studio.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.studio = cleanStudio.isEmpty ? nil : cleanStudio
        let cleanYear = year.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.year = Int(cleanYear)
        let cleanCover = coverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.customCoverURL = cleanCover.isEmpty ? nil : cleanCover
        let cleanMal = malId.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.malId = Int(cleanMal)
        let cleanAniList = anilistId.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.anilistId = Int(cleanAniList)
        onSave(updated)
        TachiHaptics.success()
        dismiss()
    }
}
