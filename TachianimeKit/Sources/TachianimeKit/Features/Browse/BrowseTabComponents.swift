import Combine
import Foundation
import SwiftUI

/// Shared helpers for the Explorer tabs (language labels, search matching, filters).
enum BrowseTabSupport {
    /// Normalises a language code: empty, "all", "multi" and "other" all mean "every language".
    static func normalizedLanguage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "all" || trimmed == "multi" || trimmed == "other" || trimmed == "und" {
            return "all"
        }
        return trimmed
    }

    static func languageTitle(_ code: String) -> String {
        let normalized = normalizedLanguage(code)
        if normalized == "all" { return "Toutes langues" }
        let base = normalized.split(separator: "-").first.map(String.init) ?? normalized
        let localized = Locale(identifier: "fr_FR").localizedString(forLanguageCode: base) ?? base
        let capitalized = localized.prefix(1).uppercased() + String(localized.dropFirst())
        return "\(capitalized) (\(normalized.uppercased()))"
    }

    static func languageShortLabel(_ code: String) -> String {
        let normalized = normalizedLanguage(code)
        return normalized == "all" ? "ALL" : normalized.uppercased()
    }

    static func languageFilterLabel(_ languages: Set<String>?, total: Int) -> String {
        guard let languages else { return "Toutes les langues" }
        if languages.isEmpty { return "Aucune langue" }
        if total > 0, languages.count >= total { return "Toutes les langues" }
        return "\(languages.count) langue\(languages.count > 1 ? "s" : "")"
    }

    static func matches(_ query: String, in fields: [String?]) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return fields.contains { field in
            guard let field, !field.isEmpty else { return false }
            return field.localizedCaseInsensitiveContains(trimmed)
        }
    }

    static func sortedLanguages(_ codes: Set<String>) -> [String] {
        codes.sorted { lhs, rhs in
            let left = languageTitle(lhs)
            let right = languageTitle(rhs)
            if lhs == "all" { return true }
            if rhs == "all" { return false }
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        }
    }
}

/// Multi-select language filter sheet shared by the Sources and Extensions tabs.
/// A `nil` selection means every language is enabled.
struct BrowseLanguageFilterSheet: View {
    let title: String
    let languages: [String]
    let initialSelection: Set<String>?
    let onApply: (Set<String>?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var initialized = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if languages.isEmpty {
                        AppEmptyState(
                            title: "Aucune langue",
                            message: "Aucune langue n'est disponible pour le moment.",
                            systemImage: "globe"
                        )
                    } else {
                        HStack(spacing: 10) {
                            Button("Tout sélectionner") {
                                selected = Set(languages)
                                TachiHaptics.selection()
                            }
                            .font(.footnote.weight(.semibold))

                            Button("Tout désélectionner") {
                                selected = []
                                TachiHaptics.selection()
                            }
                            .font(.footnote.weight(.semibold))

                            Spacer()
                        }

                        GlassCard(padding: 4, cornerRadius: 20) {
                            VStack(spacing: 0) {
                                ForEach(languages, id: \.self) { code in
                                    if languages.firstIndex(of: code) ?? 0 > 0 {
                                        Divider().padding(.leading, 60)
                                    }
                                    Button {
                                        if selected.contains(code) {
                                            selected.remove(code)
                                        } else {
                                            selected.insert(code)
                                        }
                                        TachiHaptics.selection()
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(BrowseTabSupport.languageShortLabel(code))
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(Color.accentColor)
                                                .frame(width: 42, height: 30)
                                                .background(
                                                    Color.accentColor.opacity(0.12),
                                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                )
                                            Text(BrowseTabSupport.languageTitle(code))
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                            Spacer(minLength: 8)
                                            Image(systemName: selected.contains(code) ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundStyle(selected.contains(code) ? Color.accentColor : Color.secondary)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Text("Choisissez les langues affichées dans cet onglet. « Tout sélectionner » rétablit toutes les langues.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
            .background(TachianimeBackground())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Appliquer") {
                        let all = Set(languages)
                        if selected.isEmpty {
                            onApply([])
                        } else if selected == all {
                            onApply(nil)
                        } else {
                            onApply(selected)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            let available = Set(languages)
            if let initialSelection {
                selected = initialSelection.intersection(available)
            } else {
                selected = available
            }
        }
    }
}
