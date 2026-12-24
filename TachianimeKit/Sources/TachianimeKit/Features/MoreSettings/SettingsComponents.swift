import SwiftUI

/// Builds a two-way binding from a writable key path on `AppSettings`.
/// `AppSettings` is main-actor isolated, so the helper is too; every call site is a SwiftUI view.
@MainActor
func tachiSettingsBinding<Value>(
    _ settings: AppSettings,
    _ keyPath: ReferenceWritableKeyPath<AppSettings, Value>
) -> Binding<Value> {
    Binding(
        get: { settings[keyPath: keyPath] },
        set: { settings[keyPath: keyPath] = $0 }
    )
}

/// Rounded tinted icon tile reused by the "Plus" hub, the settings hub and every sub-screen.
struct TachiSettingsIconTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(tint.opacity(0.16))
            Image(systemName: systemImage)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Navigation row with an icon tile, a title and an optional subtitle, used in every settings screen.
struct TachiSettingsLinkRow<Destination: View>: View {
    let title: String
    let subtitle: String?
    let systemImage: String
    let tint: Color
    let destination: Destination

    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        tint: Color,
        @ViewBuilder destination: () -> Destination
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.destination = destination()
    }

    var body: some View {
        NavigationLink {
            destination
        } label: {
            HStack(spacing: 12) {
                TachiSettingsIconTile(systemImage: systemImage, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
    }
}

/// Toggle row with a title and a descriptive subtitle.
struct TachiSettingsToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool

    init(title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Small footer text used at the bottom of a settings section.
struct TachiSettingsFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Horizontal row of selectable colour swatches.
struct TachiSettingsColorSwatches: View {
    let title: String
    let hexes: [String]
    let selectedHex: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer(minLength: 8)
                Text(selectedHex.uppercased())
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(hexes, id: \.self) { hex in
                        Button {
                            onSelect(hex)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 30, height: 30)
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
                                    .frame(width: 30, height: 30)
                                if hex.lowercased() == selectedHex.lowercased() {
                                    Circle()
                                        .strokeBorder(Color.primary, lineWidth: 2)
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(contrastingColor(for: hex))
                                }
                            }
                            .frame(width: 40, height: 40)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(title) \(hex)")
                        .accessibilityAddTraits(hex.lowercased() == selectedHex.lowercased() ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 2)
    }

    private func contrastingColor(for hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return .white }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        let luminance = 0.299 * red + 0.587 * green + 0.114 * blue
        return luminance > 0.62 ? .black : .white
    }
}
