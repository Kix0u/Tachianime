import Foundation
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Système"
        case .light: return "Clair"
        case .dark: return "Sombre"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Observable, UserDefaults-backed user preferences. Every key is also part of local backups.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults
    private let prefix = "tachianime.setting."

    /// Bumped on every change so SwiftUI views observing the object refresh their computed properties.
    @Published private(set) var revision: Int = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: Keys

    enum Key {
        static let theme = "appearance.theme"
        static let accentHex = "appearance.accentHex"
        static let dynamicThemeEnabled = "appearance.dynamicThemeEnabled"
        static let pureBlackOLED = "appearance.pureBlackOLED"
        static let liquidGlassEnabled = "appearance.liquidGlassEnabled"
        static let relativeDateFormat = "appearance.relativeDateFormat"

        static let libraryLayout = "library.layout"
        static let libraryColumns = "library.columns"
        static let libraryShowBadges = "library.showBadges"
        static let libraryDefaultCategoryId = "library.defaultCategoryId"
        static let libraryUpdateFrequency = "library.updateFrequency"
        static let libraryUpdateWifiOnly = "library.updateWifiOnly"
        static let libraryUpdateChargingOnly = "library.updateChargingOnly"
        static let libraryUpdateSkipCompleted = "library.updateSkipCompleted"
        static let libraryUpdateSkipUnstarted = "library.updateSkipUnstarted"
        static let libraryAutoUpdateMetadata = "library.autoUpdateMetadata"

        static let autoMarkSeenThreshold = "player.autoMarkSeenThreshold"
        static let rememberPlaybackPosition = "player.rememberPosition"
        static let aniskipEnabled = "player.aniskipEnabled"
        static let autoSkipIntro = "player.autoSkipIntro"
        static let autoSkipOutro = "player.autoSkipOutro"
        static let autoPlayNext = "player.autoPlayNext"
        static let playerSpeed = "player.speed"
        static let playerAspectMode = "player.aspectMode"
        static let playerGesturesEnabled = "player.gesturesEnabled"
        static let playerBrightnessGesture = "player.brightnessGesture"
        static let playerVolumeGesture = "player.volumeGesture"
        static let playerDefaultOrientation = "player.defaultOrientation"
        static let playerAniskipShowButton = "player.aniskipShowButton"
        static let doubleTapSeekSeconds = "player.doubleTapSeekSeconds"
        static let keepScreenOn = "player.keepScreenOn"
        static let quickSkipSeconds = "player.quickSkipSeconds"
        static let hardwareDecode = "player.hardwareDecode"
        static let incognitoMode = "player.incognitoMode"
        static let subtitleDelayMs = "player.subtitleDelayMs"
        static let audioDelayMs = "player.audioDelayMs"
        static let subtitleFontName = "player.subtitleFontName"
        static let subtitleFontSize = "player.subtitleFontSize"
        static let subtitleTextColorHex = "player.subtitleTextColorHex"
        static let subtitleOutlineColorHex = "player.subtitleOutlineColorHex"
        static let subtitleShadowEnabled = "player.subtitleShadowEnabled"
        static let subtitleVerticalPosition = "player.subtitleVerticalPosition"

        static let autoRemoveDownloadedAfterWatching = "downloads.autoRemoveAfterWatching"
        static let downloadsWiFiOnly = "downloads.wifiOnly"
        static let downloadsMaxConcurrent = "downloads.maxConcurrent"
        static let autoDownloadNewEpisodes = "downloads.autoDownloadNewEpisodes"

        static let autoSyncTrackers = "trackers.autoSync"
        static let trackerAutoAddToLibrary = "trackers.autoAddToLibrary"
        static let trackerUpdateOnMarkSeen = "trackers.updateOnMarkSeen"

        static let nsfwHidden = "content.nsfwHidden"
        static let showNsfwSources = "browse.showNsfwSources"
        static let extensionAutoUpdate = "browse.extensionAutoUpdate"
        static let enabledLanguages = "browse.enabledLanguages"
        static let feedAutoRefresh = "feed.autoRefresh"
        static let preferredQuality = "player.preferredQuality"

        static let biometricLockEnabled = "security.biometricLock"
        static let biometricLockDelay = "security.biometricLockDelay"
        static let hideAppPreview = "security.hideAppPreview"

        static let backupAutoEnabled = "backup.autoEnabled"
        static let backupAutoIntervalDays = "backup.autoIntervalDays"
        static let backupAutoICloud = "backup.autoICloud"
        static let backupAutoLastRun = "backup.autoLastRun"
    }

    // MARK: Generic access

    func value(forKey key: String) -> JSONValue? {
        guard let data = defaults.data(forKey: prefix + key) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    func set(_ value: JSONValue?, forKey key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: prefix + key)
        } else {
            defaults.removeObject(forKey: prefix + key)
        }
        revision &+= 1
    }

    func set(_ value: String, forKey key: String) { set(JSONValue.string(value), forKey: key) }
    func set(_ value: Bool, forKey key: String) { set(JSONValue.bool(value), forKey: key) }
    func set(_ value: Int, forKey key: String) { set(JSONValue.int(value), forKey: key) }
    func set(_ value: Double, forKey key: String) { set(JSONValue.double(value), forKey: key) }
    func removeValue(forKey key: String) { set(nil, forKey: key) }

    func string(_ key: String, default defaultValue: String = "") -> String {
        value(forKey: key)?.stringValue ?? defaultValue
    }

    func bool(_ key: String, default defaultValue: Bool = false) -> Bool {
        value(forKey: key)?.boolValue ?? defaultValue
    }

    func int(_ key: String, default defaultValue: Int = 0) -> Int {
        value(forKey: key)?.intValue ?? defaultValue
    }

    func double(_ key: String, default defaultValue: Double = 0) -> Double {
        value(forKey: key)?.doubleValue ?? defaultValue
    }

    func allValues() -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for (rawKey, rawValue) in defaults.dictionaryRepresentation() where rawKey.hasPrefix(prefix) {
            let key = String(rawKey.dropFirst(prefix.count))
            if let data = rawValue as? Data, let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                result[key] = value
            }
        }
        return result
    }

    func replaceAll(_ values: [String: JSONValue]) {
        for rawKey in defaults.dictionaryRepresentation().keys where rawKey.hasPrefix(prefix) {
            defaults.removeObject(forKey: rawKey)
        }
        for (key, value) in values {
            if let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: prefix + key)
            }
        }
        revision &+= 1
    }

    func resetAll() {
        replaceAll([:])
    }

    // MARK: Typed preferences

    var theme: AppTheme {
        get { AppTheme(rawValue: string(Key.theme, default: AppTheme.system.rawValue)) ?? .system }
        set { set(newValue.rawValue, forKey: Key.theme) }
    }

    var accentHex: String {
        get { string(Key.accentHex, default: "#6A5DF2") }
        set { set(newValue, forKey: Key.accentHex) }
    }

    var dynamicThemeEnabled: Bool {
        get { bool(Key.dynamicThemeEnabled, default: true) }
        set { set(newValue, forKey: Key.dynamicThemeEnabled) }
    }

    /// True black background for OLED panels when the dark theme is active.
    var pureBlackOLED: Bool {
        get { bool(Key.pureBlackOLED, default: false) }
        set { set(newValue, forKey: Key.pureBlackOLED) }
    }

    /// Liquid Glass surfaces on iOS 26 and later; falls back to `.ultraThinMaterial` when disabled.
    var liquidGlassEnabled: Bool {
        get { bool(Key.liquidGlassEnabled, default: true) }
        set { set(newValue, forKey: Key.liquidGlassEnabled) }
    }

    /// "relative" (Aujourd'hui / Hier / il y a 2 h) or "absolute" (date and time).
    var relativeDateFormat: Bool {
        get { bool(Key.relativeDateFormat, default: true) }
        set { set(newValue, forKey: Key.relativeDateFormat) }
    }

    // MARK: Library updates

    /// Identifier of the category assigned by default to new library entries (0 = none).
    var libraryDefaultCategoryId: Int64 {
        get { Int64(int(Key.libraryDefaultCategoryId, default: 0)) }
        set { set(Int(newValue), forKey: Key.libraryDefaultCategoryId) }
    }

    /// Hours between two global library updates (0 disables scheduled updates).
    var libraryUpdateFrequency: Int {
        get { max(0, int(Key.libraryUpdateFrequency, default: 12)) }
        set { set(max(0, newValue), forKey: Key.libraryUpdateFrequency) }
    }

    var libraryUpdateWifiOnly: Bool {
        get { bool(Key.libraryUpdateWifiOnly, default: true) }
        set { set(newValue, forKey: Key.libraryUpdateWifiOnly) }
    }

    var libraryUpdateChargingOnly: Bool {
        get { bool(Key.libraryUpdateChargingOnly, default: false) }
        set { set(newValue, forKey: Key.libraryUpdateChargingOnly) }
    }

    var libraryUpdateSkipCompleted: Bool {
        get { bool(Key.libraryUpdateSkipCompleted, default: false) }
        set { set(newValue, forKey: Key.libraryUpdateSkipCompleted) }
    }

    var libraryUpdateSkipUnstarted: Bool {
        get { bool(Key.libraryUpdateSkipUnstarted, default: false) }
        set { set(newValue, forKey: Key.libraryUpdateSkipUnstarted) }
    }

    var libraryAutoUpdateMetadata: Bool {
        get { bool(Key.libraryAutoUpdateMetadata, default: true) }
        set { set(newValue, forKey: Key.libraryAutoUpdateMetadata) }
    }

    var libraryLayout: LibraryLayout {
        get { LibraryLayout(rawValue: string(Key.libraryLayout, default: LibraryLayout.grid.rawValue)) ?? .grid }
        set { set(newValue.rawValue, forKey: Key.libraryLayout) }
    }

    var libraryColumns: Int {
        get { min(max(int(Key.libraryColumns, default: 3), 2), 4) }
        set { set(min(max(newValue, 2), 4), forKey: Key.libraryColumns) }
    }

    var libraryShowBadges: Bool {
        get { bool(Key.libraryShowBadges, default: true) }
        set { set(newValue, forKey: Key.libraryShowBadges) }
    }

    /// Share of the episode watched before it is marked as seen (70 % to 95 %).
    var autoMarkSeenThreshold: Double {
        get { min(max(double(Key.autoMarkSeenThreshold, default: 0.85), 0.70), 0.95) }
        set { set(min(max(newValue, 0.70), 0.95), forKey: Key.autoMarkSeenThreshold) }
    }

    var rememberPlaybackPosition: Bool {
        get { bool(Key.rememberPlaybackPosition, default: true) }
        set { set(newValue, forKey: Key.rememberPlaybackPosition) }
    }

    var aniskipEnabled: Bool {
        get { bool(Key.aniskipEnabled, default: true) }
        set { set(newValue, forKey: Key.aniskipEnabled) }
    }

    var autoSkipIntro: Bool {
        get { bool(Key.autoSkipIntro, default: false) }
        set { set(newValue, forKey: Key.autoSkipIntro) }
    }

    var autoSkipOutro: Bool {
        get { bool(Key.autoSkipOutro, default: false) }
        set { set(newValue, forKey: Key.autoSkipOutro) }
    }

    var autoPlayNext: Bool {
        get { bool(Key.autoPlayNext, default: true) }
        set { set(newValue, forKey: Key.autoPlayNext) }
    }

    var playerSpeed: Double {
        get { min(max(double(Key.playerSpeed, default: 1.0), 0.25), 3.0) }
        set { set(min(max(newValue, 0.25), 3.0), forKey: Key.playerSpeed) }
    }

    /// "fit", "fill", "zoom", "stretch" or "original"
    var playerAspectMode: String {
        get {
            let raw = string(Key.playerAspectMode, default: "fit")
            return PlayerAspectMode(rawValue: raw) != nil ? raw : "fit"
        }
        set { set(PlayerAspectMode(rawValue: newValue) != nil ? newValue : "fit", forKey: Key.playerAspectMode) }
    }

    var playerGesturesEnabled: Bool {
        get { bool(Key.playerGesturesEnabled, default: true) }
        set { set(newValue, forKey: Key.playerGesturesEnabled) }
    }

    /// Double-tap seek step on the left / right halves of the player (5 s to 60 s).
    var doubleTapSeekSeconds: Double {
        get { min(max(double(Key.doubleTapSeekSeconds, default: 10), 5), 60) }
        set { set(min(max(newValue, 5), 60), forKey: Key.doubleTapSeekSeconds) }
    }

    /// "system", "portrait" or "landscape".
    var playerDefaultOrientation: String {
        get {
            let raw = string(Key.playerDefaultOrientation, default: "system")
            return ["system", "portrait", "landscape"].contains(raw) ? raw : "system"
        }
        set { set(["system", "portrait", "landscape"].contains(newValue) ? newValue : "system", forKey: Key.playerDefaultOrientation) }
    }

    var playerBrightnessGesture: Bool {
        get { bool(Key.playerBrightnessGesture, default: true) }
        set { set(newValue, forKey: Key.playerBrightnessGesture) }
    }

    var playerVolumeGesture: Bool {
        get { bool(Key.playerVolumeGesture, default: true) }
        set { set(newValue, forKey: Key.playerVolumeGesture) }
    }

    /// Shows the floating AniSkip button when a segment is available.
    var playerAniskipShowButton: Bool {
        get { bool(Key.playerAniskipShowButton, default: true) }
        set { set(newValue, forKey: Key.playerAniskipShowButton) }
    }

    var keepScreenOn: Bool {
        get { bool(Key.keepScreenOn, default: true) }
        set { set(newValue, forKey: Key.keepScreenOn) }
    }

    /// Duration of the dedicated quick-skip button (default +85 s).
    var quickSkipSeconds: Double {
        get { min(max(double(Key.quickSkipSeconds, default: 85), 5), 300) }
        set { set(min(max(newValue, 5), 300), forKey: Key.quickSkipSeconds) }
    }

    /// Hardware decoding (Metal / VideoToolbox) enabled by default.
    var hardwareDecode: Bool {
        get { bool(Key.hardwareDecode, default: true) }
        set { set(newValue, forKey: Key.hardwareDecode) }
    }

    /// Incognito mode: pauses history and position persistence while active.
    var incognitoMode: Bool {
        get { bool(Key.incognitoMode, default: false) }
        set { set(newValue, forKey: Key.incognitoMode) }
    }

    var subtitleDelayMs: Int {
        get { min(max(int(Key.subtitleDelayMs, default: 0), -10_000), 10_000) }
        set { set(min(max(newValue, -10_000), 10_000), forKey: Key.subtitleDelayMs) }
    }

    var audioDelayMs: Int {
        get { min(max(int(Key.audioDelayMs, default: 0), -10_000), 10_000) }
        set { set(min(max(newValue, -10_000), 10_000), forKey: Key.audioDelayMs) }
    }

    /// Subtitle font family name ("system" for the system font).
    var subtitleFontName: String {
        get { string(Key.subtitleFontName, default: "system") }
        set { set(newValue.isEmpty ? "system" : newValue, forKey: Key.subtitleFontName) }
    }

    var subtitleFontSize: Double {
        get { min(max(double(Key.subtitleFontSize, default: 18), 10), 48) }
        set { set(min(max(newValue, 10), 48), forKey: Key.subtitleFontSize) }
    }

    var subtitleTextColorHex: String {
        get { string(Key.subtitleTextColorHex, default: "#FFFFFF") }
        set { set(newValue, forKey: Key.subtitleTextColorHex) }
    }

    var subtitleOutlineColorHex: String {
        get { string(Key.subtitleOutlineColorHex, default: "#000000") }
        set { set(newValue, forKey: Key.subtitleOutlineColorHex) }
    }

    var subtitleShadowEnabled: Bool {
        get { bool(Key.subtitleShadowEnabled, default: true) }
        set { set(newValue, forKey: Key.subtitleShadowEnabled) }
    }

    /// Normalized vertical subtitle anchor (0 = top, 1 = bottom).
    var subtitleVerticalPosition: Double {
        get { min(max(double(Key.subtitleVerticalPosition, default: 0.86), 0), 1) }
        set { set(min(max(newValue, 0), 1), forKey: Key.subtitleVerticalPosition) }
    }

    var subtitleStyle: SubtitleStyle {
        SubtitleStyle(
            fontSize: subtitleFontSize,
            textColorHex: subtitleTextColorHex,
            outlineColorHex: subtitleOutlineColorHex,
            shadowEnabled: subtitleShadowEnabled,
            verticalPosition: subtitleVerticalPosition
        )
    }

    var autoRemoveDownloadedAfterWatching: Bool {
        get { bool(Key.autoRemoveDownloadedAfterWatching, default: false) }
        set { set(newValue, forKey: Key.autoRemoveDownloadedAfterWatching) }
    }

    var downloadsWiFiOnly: Bool {
        get { bool(Key.downloadsWiFiOnly, default: false) }
        set { set(newValue, forKey: Key.downloadsWiFiOnly) }
    }

    /// Number of simultaneous downloads processed by the queue (1...5).
    var downloadsMaxConcurrent: Int {
        get { min(max(int(Key.downloadsMaxConcurrent, default: 2), 1), 5) }
        set { set(min(max(newValue, 1), 5), forKey: Key.downloadsMaxConcurrent) }
    }

    /// Adds newly downloaded episodes of tracked anime to the queue automatically.
    var autoDownloadNewEpisodes: Bool {
        get { bool(Key.autoDownloadNewEpisodes, default: false) }
        set { set(newValue, forKey: Key.autoDownloadNewEpisodes) }
    }

    var autoSyncTrackers: Bool {
        get { bool(Key.autoSyncTrackers, default: true) }
        set { set(newValue, forKey: Key.autoSyncTrackers) }
    }

    /// Adds an anime to the library when a tracker link is created.
    var trackerAutoAddToLibrary: Bool {
        get { bool(Key.trackerAutoAddToLibrary, default: true) }
        set { set(newValue, forKey: Key.trackerAutoAddToLibrary) }
    }

    /// Pushes tracker progress when the user marks an episode as seen manually.
    var trackerUpdateOnMarkSeen: Bool {
        get { bool(Key.trackerUpdateOnMarkSeen, default: true) }
        set { set(newValue, forKey: Key.trackerUpdateOnMarkSeen) }
    }

    var nsfwHidden: Bool {
        get { bool(Key.nsfwHidden, default: true) }
        set { set(newValue, forKey: Key.nsfwHidden) }
    }

    /// Shows NSFW extension sources in the Explorer.
    var showNsfwSources: Bool {
        get { bool(Key.showNsfwSources, default: false) }
        set { set(newValue, forKey: Key.showNsfwSources) }
    }

    /// Checks extension repositories for updates automatically.
    var extensionAutoUpdate: Bool {
        get { bool(Key.extensionAutoUpdate, default: true) }
        set { set(newValue, forKey: Key.extensionAutoUpdate) }
    }

    /// Comma-separated list of enabled source languages ("all" enables every language).
    var enabledLanguages: String {
        get { string(Key.enabledLanguages, default: "all") }
        set { set(newValue.isEmpty ? "all" : newValue, forKey: Key.enabledLanguages) }
    }

    // MARK: Security

    var biometricLockEnabled: Bool {
        get { bool(Key.biometricLockEnabled, default: false) }
        set { set(newValue, forKey: Key.biometricLockEnabled) }
    }

    /// Seconds of inactivity before the biometric lock engages (0 = always on launch and on background).
    var biometricLockDelay: Int {
        get { [0, 60, 300].contains(int(Key.biometricLockDelay, default: 0)) ? int(Key.biometricLockDelay, default: 0) : 0 }
        set { set([0, 60, 300].contains(newValue) ? newValue : 0, forKey: Key.biometricLockDelay) }
    }

    /// Blurs the app snapshot in the iOS app switcher.
    var hideAppPreview: Bool {
        get { bool(Key.hideAppPreview, default: true) }
        set { set(newValue, forKey: Key.hideAppPreview) }
    }

    // MARK: Backups

    /// Enables the scheduled automatic backup (.tachibk) in the local / iCloud Drive folder.
    var backupAutoEnabled: Bool {
        get { bool(Key.backupAutoEnabled, default: false) }
        set { set(newValue, forKey: Key.backupAutoEnabled) }
    }

    /// Days between two scheduled automatic backups (1 to 30).
    var backupAutoIntervalDays: Int {
        get { min(max(int(Key.backupAutoIntervalDays, default: 7), 1), 30) }
        set { set(min(max(newValue, 1), 30), forKey: Key.backupAutoIntervalDays) }
    }

    /// Stores scheduled backups in iCloud Drive when available; otherwise in the local Documents folder.
    var backupAutoICloud: Bool {
        get { bool(Key.backupAutoICloud, default: true) }
        set { set(newValue, forKey: Key.backupAutoICloud) }
    }

    /// Timestamp of the last scheduled automatic backup.
    var backupAutoLastRun: Date? {
        get {
            let raw = string(Key.backupAutoLastRun, default: "")
            guard !raw.isEmpty else { return nil }
            return ISO8601DateFormatter().date(from: raw)
        }
        set {
            if let newValue {
                set(ISO8601DateFormatter().string(from: newValue), forKey: Key.backupAutoLastRun)
            } else {
                removeValue(forKey: Key.backupAutoLastRun)
            }
        }
    }

    var feedAutoRefresh: Bool {
        get { bool(Key.feedAutoRefresh, default: true) }
        set { set(newValue, forKey: Key.feedAutoRefresh) }
    }

    /// "auto", "1080p", "720p", "480p", "360p" or any label proposed by an extension.
    var preferredQuality: String {
        get { string(Key.preferredQuality, default: "auto") }
        set { set(newValue, forKey: Key.preferredQuality) }
    }
}
