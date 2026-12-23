import Foundation
import SwiftUI

/// Dynamic form generated from the native preference screen exposed by an APK extension
/// (`setupPreferenceScreen` with `PreferenceScreen`, `ListPreference`, `MultiSelectListPreference`,
/// `EditTextPreference` and `SwitchPreferenceCompat`).
struct ExtensionPreferencesView: View {
    @EnvironmentObject private var env: AppEnvironment
    let extensionId: String
    let extensionName: String

    var body: some View {
        S6ExtensionPreferencesContent(manager: env.extensions, extensionId: extensionId, extensionName: extensionName)
    }
}

private struct S6ExtensionPreferencesContent: View {
    @ObservedObject var manager: ExtensionManager
    let extensionId: String
    let extensionName: String

    @Environment(\.dismiss) private var dismiss
    @State private var fields: [ExtensionPreferenceField] = []
    @State private var currentValues: [String: JSONValue] = [:]
    @State private var textValues: [String: String] = [:]
    @State private var isLoading = true
    @State private var didLoad = false
    @State private var loadError: String?
    @State private var saveError: String?
    @FocusState private var focusedField: String?

    init(manager: ExtensionManager, extensionId: String, extensionName: String) {
        self.manager = manager
        self.extensionId = extensionId
        self.extensionName = extensionName
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let saveError {
                        S6InlineMessage(text: saveError)
                    }
                    content
                }
                .padding(16)
            }
            .background(TachianimeBackground())
            .navigationTitle("Préférences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Terminé") {
                        commitPendingText()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                guard !didLoad else { return }
                didLoad = true
                await load()
            }
            .onChange(of: focusedField) { oldValue, newValue in
                guard let oldValue, oldValue != newValue else { return }
                commitText(forKey: oldValue)
            }
            .onDisappear {
                commitPendingText()
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(extensionName)
                    .font(.headline)
                Text("Ces réglages sont propres à cette extension et restent enregistrés sur l'appareil.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            VStack(spacing: 12) {
                ProgressView()
                Text("Chargement des préférences…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
        } else if let loadError {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    S6InlineMessage(text: loadError)
                    Button {
                        Task { @MainActor in await load() }
                    } label: {
                        Label("Réessayer", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if fields.isEmpty {
            AppEmptyState(
                title: "Aucune préférence",
                message: "Cette extension ne propose pas de préférences.",
                systemImage: "slider.horizontal.3"
            )
            .padding(.vertical, 12)
        } else {
            let sections = ExtensionPreferencesBridge.sections(from: fields)
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 12) {
                    if let title = section.title, !title.isEmpty {
                        SectionHeader(title: title)
                    }
                    ForEach(section.fields) { field in
                        fieldCard(field)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func fieldCard(_ field: ExtensionPreferenceField) -> some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            switch field.kind {
            case .info:
                fieldLabel(field)
            case .toggle:
                Toggle(isOn: Binding(
                    get: { currentBool(field) },
                    set: { newValue in save(field, value: .bool(newValue)) }
                )) {
                    fieldLabel(field)
                }
                .tint(Color.accentColor)
            case .list:
                listField(field)
            case .multiSelect:
                multiSelectField(field)
            case .text, .secureText:
                textField(field)
            }
        }
    }

    private func fieldLabel(_ field: ExtensionPreferenceField) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(field.title)
                .font(.subheadline.weight(.semibold))
            if let summary = field.summary, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func listField(_ field: ExtensionPreferenceField) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldLabel(field)
            if field.options.isEmpty {
                Text("Aucune valeur disponible.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(field.options) { option in
                        Button {
                            save(field, value: .string(option.value))
                        } label: {
                            if currentString(field) == option.value {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(selectedOptionLabel(field))
                            .foregroundStyle(currentString(field) == nil ? Color.secondary : Color.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(field.title))
                .accessibilityValue(Text(selectedOptionLabel(field)))
            }
        }
    }

    @ViewBuilder
    private func multiSelectField(_ field: ExtensionPreferenceField) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldLabel(field)
            if field.options.isEmpty {
                Text("Aucune valeur disponible.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let selected = currentMultiSelect(field)
                VStack(spacing: 0) {
                    ForEach(field.options) { option in
                        Button {
                            toggleMultiSelect(field, value: option.value)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected.contains(option.value) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(option.value) ? Color.accentColor : Color.secondary)
                                Text(option.label)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if option.id != field.options.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func textField(_ field: ExtensionPreferenceField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel(field)
            Group {
                if field.kind == .secureText {
                    SecureField("Saisir une valeur", text: textBinding(for: field))
                } else {
                    TextField("Saisir une valeur", text: textBinding(for: field))
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focusedField, equals: field.key)
            .onSubmit { commitText(forKey: field.key) }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: - Values

    private func currentString(_ field: ExtensionPreferenceField) -> String? {
        if let value = currentValues[field.key], let string = value.stringValue {
            return string
        }
        return field.defaultValue
    }

    private func currentBool(_ field: ExtensionPreferenceField) -> Bool {
        if let value = currentValues[field.key] {
            return value.boolValue ?? false
        }
        if let defaultValue = field.defaultValue {
            let lowered = defaultValue.lowercased()
            return lowered == "true" || lowered == "1"
        }
        return false
    }

    private func currentMultiSelect(_ field: ExtensionPreferenceField) -> Set<String> {
        if let value = currentValues[field.key] {
            return Set(ExtensionPreferencesBridge.stringValues(value))
        }
        return Set(ExtensionPreferencesBridge.defaultStringValues(field))
    }

    private func selectedOptionLabel(_ field: ExtensionPreferenceField) -> String {
        guard let current = currentString(field) else { return "Choisir…" }
        return field.options.first(where: { $0.value == current })?.label ?? current
    }

    private func textBinding(for field: ExtensionPreferenceField) -> Binding<String> {
        Binding(
            get: { textValues[field.key] ?? "" },
            set: { textValues[field.key] = $0 }
        )
    }

    // MARK: - Loading and saving

    @MainActor
    private func load() async {
        isLoading = true
        loadError = nil
        do {
            let loaded = try await manager.preferenceFields(for: extensionId)
            let stored = manager.storedPreferences(for: extensionId)
            var initialText: [String: String] = [:]
            for field in loaded where field.kind == .text || field.kind == .secureText {
                if let value = stored[field.key]?.stringValue {
                    initialText[field.key] = value
                } else if let defaultValue = field.defaultValue {
                    initialText[field.key] = defaultValue
                } else {
                    initialText[field.key] = ""
                }
            }
            fields = loaded
            currentValues = stored
            textValues = initialText
            isLoading = false
        } catch {
            fields = []
            loadError = preferencesErrorMessage(error)
            isLoading = false
        }
    }

    @MainActor
    private func save(_ field: ExtensionPreferenceField, value: JSONValue) {
        do {
            try manager.setPreference(extensionId: extensionId, key: field.key, value: value)
            currentValues[field.key] = value
            saveError = nil
        } catch {
            saveError = preferencesErrorMessage(error)
        }
    }

    private func toggleMultiSelect(_ field: ExtensionPreferenceField, value: String) {
        var selected = currentMultiSelect(field)
        if selected.contains(value) {
            selected.remove(value)
        } else {
            selected.insert(value)
        }
        save(field, value: ExtensionPreferencesBridge.multiSelectValue(selected))
    }

    private func commitText(forKey key: String) {
        guard let field = fields.first(where: { $0.key == key }), field.kind == .text || field.kind == .secureText else { return }
        let text = textValues[key] ?? ""
        if let stored = currentValues[key]?.stringValue {
            if stored == text { return }
        } else if text == (field.defaultValue ?? "") {
            return
        }
        save(field, value: .string(text))
    }

    private func commitPendingText() {
        for field in fields where field.kind == .text || field.kind == .secureText {
            commitText(forKey: field.key)
        }
    }

    private func preferencesErrorMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }
}
