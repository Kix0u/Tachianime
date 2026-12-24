import Foundation
import UIKit

/// Lightweight in-memory log of notable app events, included in diagnostic exports.
final class DiagnosticsLog: @unchecked Sendable {
    static let shared = DiagnosticsLog()

    private let lock = NSLock()
    private var storage: [String] = []
    private let maximumEntries = 200

    private init() {}

    func append(_ message: String) {
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] \(message)"
        lock.lock()
        storage.append(line)
        if storage.count > maximumEntries {
            storage.removeFirst(storage.count - maximumEntries)
        }
        lock.unlock()
    }

    func entries() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func clear() {
        lock.lock()
        storage.removeAll()
        lock.unlock()
    }
}

/// Builds and exports a plain-text diagnostic report (device, database counts, services state).
enum DiagnosticsSupport {
    @MainActor
    static func makeReport(env: AppEnvironment) -> String {
        let settings = env.settings
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let build = (info?["CFBundleVersion"] as? String) ?? "1"

        let animeCount = (try? env.database.fetchAllAnime().count) ?? 0
        let episodeCount = (try? env.database.fetchAllEpisodes().count) ?? 0
        let categoryCount = (try? env.database.fetchCategories().count) ?? 0
        let historyCount = (try? env.database.fetchHistory(limit: nil).count) ?? 0
        let linkCount = (try? env.database.fetchTrackerLinks().count) ?? 0
        let downloadCount = (try? env.database.fetchDownloads().count) ?? 0
        let repositoryCount = (try? env.database.fetchRepositories().count) ?? 0

        var lines: [String] = []
        lines.append("Tachianime — rapport de diagnostic")
        lines.append("Généré le : \(formattedDate(Date()))")
        lines.append("")
        lines.append("## Application")
        lines.append("Version : \(version) (\(build))")
        lines.append("iOS : \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
        lines.append("Appareil : \(deviceModel())")
        lines.append("")
        lines.append("## Base de données locale")
        lines.append("Animés : \(animeCount)")
        lines.append("Épisodes : \(episodeCount)")
        lines.append("Catégories : \(categoryCount)")
        lines.append("Historique : \(historyCount)")
        lines.append("Liens de suivi : \(linkCount)")
        lines.append("Téléchargements : \(downloadCount)")
        lines.append("")
        lines.append("## Extensions")
        lines.append("Extensions installées : \(env.extensions.installed.count)")
        lines.append("Extensions actives : \(env.extensions.enabledExtensions.count)")
        lines.append("Dépôts : \(repositoryCount)")
        lines.append("Mises à jour disponibles : \(env.extensions.availableUpdates.count)")
        if let error = env.extensions.lastError, !error.isEmpty {
            lines.append("Dernière erreur extensions : \(error)")
        }
        lines.append("")
        lines.append("## Trackers")
        let connected = TrackerService.allCases.filter { env.trackers.isAuthenticated($0) }
        lines.append("Services connectés : \(connected.isEmpty ? "aucun" : connected.map(\.displayName).joined(separator: ", "))")
        lines.append("Synchronisation automatique : \(settings.autoSyncTrackers ? "activée" : "désactivée")")
        lines.append("Suivi des épisodes synchronisé : \(linkCount)")
        if let error = env.trackers.lastError, !error.isEmpty {
            lines.append("Dernière erreur trackers : \(error)")
        }
        lines.append("")
        lines.append("## Préférences")
        lines.append("Thème : \(settings.theme.title)")
        lines.append("Mode incognito : \(settings.incognitoMode ? "activé" : "désactivé")")
        lines.append("Téléchargements Wi-Fi uniquement : \(settings.downloadsWiFiOnly ? "oui" : "non")")
        lines.append("Téléchargements simultanés : \(settings.downloadsMaxConcurrent)")
        lines.append("Verrouillage biométrique : \(settings.biometricLockEnabled ? "activé" : "désactivé")")
        lines.append("Aperçu masqué dans le sélecteur d'apps : \(settings.hideAppPreview ? "oui" : "non")")
        lines.append("Sauvegarde automatique : \(settings.backupAutoEnabled ? "activée tous les \(settings.backupAutoIntervalDays) jour(s)" : "désactivée")")
        if let lastRun = settings.backupAutoLastRun {
            lines.append("Dernière sauvegarde automatique : \(formattedDate(lastRun))")
        }
        lines.append("")
        lines.append("## Journal des événements récents")
        let entries = DiagnosticsLog.shared.entries()
        if entries.isEmpty {
            lines.append("Aucun événement enregistré.")
        } else {
            lines.append(contentsOf: entries)
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    @MainActor
    static func exportReport(env: AppEnvironment) throws -> URL {
        let report = makeReport(env: env)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TachianimeDiagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let url = directory.appendingPathComponent("Tachianime-diagnostic-\(stamp.string(from: Date())).txt")
        try report.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }

    private static func deviceModel() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce(into: "") { result, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            result.append(String(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? UIDevice.current.model : identifier
    }
}
