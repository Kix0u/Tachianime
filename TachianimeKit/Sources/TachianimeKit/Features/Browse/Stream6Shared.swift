import Foundation
import SwiftUI
import UIKit

// MARK: - Formatting helpers shared by the secondary screens

enum S6Format {
    private static let frenchLocale = Locale(identifier: "fr_FR")

    // Formatters are expensive to build; reuse them across list rows instead of recreating them in body.
    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter
    }()

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = frenchLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = frenchLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = frenchLocale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = frenchLocale
        formatter.unitsStyle = .full
        return formatter
    }()

    private static let dayTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = frenchLocale
        formatter.dateFormat = "EEEE d MMMM yyyy"
        return formatter
    }()

    static func bytes(_ value: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, value))
    }

    static func watchDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = Int(max(0, seconds)) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours) h \(String(format: "%02d", minutes)) min"
        }
        if totalMinutes > 0 {
            return "\(totalMinutes) min"
        }
        let remainingSeconds = Int(max(0, seconds))
        return "\(remainingSeconds) s"
    }

    static func hours(_ seconds: TimeInterval) -> Double {
        (max(0, seconds) / 3600 * 10).rounded() / 10
    }

    static func shortDate(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }

    static func dateTime(_ date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    static func relative(_ date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    static func dayTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Aujourd'hui" }
        if calendar.isDateInYesterday(date) { return "Hier" }
        let value = dayTitleFormatter.string(from: date)
        return value.prefix(1).uppercased() + value.dropFirst()
    }

    static func episodeLabel(_ number: Double) -> String {
        if number.rounded() == number {
            return "Épisode \(Int(number))"
        }
        return String(format: "Épisode %.1f", number)
    }

    static func scoreLabel(_ score: Double) -> String {
        if score.rounded() == score {
            return String(Int(score))
        }
        return String(format: "%.1f", score)
    }
}

func s6Message(_ error: Error) -> String {
    if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
        return description
    }
    return error.localizedDescription
}

// MARK: - Alerts

extension View {
    func s6ErrorAlert(_ message: Binding<String?>) -> some View {
        self.alert("Erreur", isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { presented in if !presented { message.wrappedValue = nil } }
        )) {
            Button("OK", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }

    func s6NoticeAlert(_ message: Binding<String?>, title: String = "Information") -> some View {
        self.alert(title, isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { presented in if !presented { message.wrappedValue = nil } }
        )) {
            Button("OK", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

// MARK: - Poster card

struct S6AnimeCard: View {
    let anime: Anime
    var width: CGFloat = 128
    var badge: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                RemoteImage(url: anime.coverURL, contentMode: .fill, placeholderSymbol: "sparkles.tv")
                    .frame(width: width, height: width * 1.42)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
                if let badge, !badge.isEmpty {
                    PillBadge(text: badge, tint: .black.opacity(0.65))
                        .padding(7)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(anime.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if anime.status != .unknown || anime.year != nil {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        var parts: [String] = []
        if let year = anime.year { parts.append(String(year)) }
        if anime.status != .unknown { parts.append(anime.status.displayName) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Extension icon

struct S6ExtensionIcon: View {
    let name: String
    let iconURL: URL?
    var size: CGFloat = 46

    var body: some View {
        Group {
            if let iconURL {
                RemoteImage(url: iconURL, contentMode: .fill, placeholderSymbol: "puzzlepiece.extension")
                    .frame(width: size, height: size)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.9), Color.accentColor.opacity(0.42)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Text(initials)
                        .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.6)
                }
                .frame(width: size, height: size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        )
    }

    private var initials: String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).prefix(2)
        let letters = words.compactMap { $0.first }.map(String.init).joined().uppercased()
        return letters.isEmpty ? "T" : letters
    }
}

// MARK: - Share sheet bridge

struct S6ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct S6ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Small inline error banner

struct S6InlineMessage: View {
    let text: String
    var systemImage: String = "exclamationmark.triangle.fill"
    var tint: Color = .orange

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
