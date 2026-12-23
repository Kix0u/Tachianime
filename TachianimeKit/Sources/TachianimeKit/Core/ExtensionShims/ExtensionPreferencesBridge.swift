import Foundation

/// Section of dynamic extension preferences rendered by `ExtensionPreferencesView`.
struct ExtensionPreferencesSection: Identifiable {
    var id: String
    var title: String?
    var fields: [ExtensionPreferenceField]
}

/// Helpers shared between the preference shims and the SwiftUI preference form.
enum ExtensionPreferencesBridge {
    /// Splits fields into sections while preserving the order declared by `setupPreferenceScreen`.
    static func sections(from fields: [ExtensionPreferenceField]) -> [ExtensionPreferencesSection] {
        var result: [ExtensionPreferencesSection] = []
        var currentTitle: String?
        var currentFields: [ExtensionPreferenceField] = []
        var index = 0

        func flush() {
            guard !currentFields.isEmpty else { return }
            let trimmed = currentTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (trimmed?.isEmpty == false) ? trimmed : nil
            result.append(ExtensionPreferencesSection(
                id: "section-\(index)-\(title ?? "general")",
                title: title,
                fields: currentFields
            ))
            index += 1
            currentFields = []
        }

        for field in fields {
            let raw = field.section?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (raw?.isEmpty == false) ? raw : nil
            if normalized != currentTitle, !currentFields.isEmpty {
                flush()
            }
            currentTitle = normalized
            currentFields.append(field)
        }
        flush()
        return result
    }

    /// Reads a string list from a stored JSON value, a comma-separated string or an array.
    static func stringValues(_ value: JSONValue?) -> [String] {
        guard let value else { return [] }
        if let list = value.stringArrayValue { return list }
        if let text = value.stringValue {
            return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    static func multiSelectValue(_ values: Set<String>) -> JSONValue {
        .array(values.sorted().map { .string($0) })
    }

    static func defaultStringValues(_ field: ExtensionPreferenceField) -> [String] {
        guard let raw = field.defaultValue, !raw.isEmpty else { return [] }
        return raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func optionLabel(for field: ExtensionPreferenceField, value: String) -> String {
        field.options.first(where: { $0.value == value })?.label ?? value
    }
}
