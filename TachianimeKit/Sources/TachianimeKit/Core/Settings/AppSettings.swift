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

        static let libraryLayout = "library.layout"
        static let libraryColumns = "library.columns"
        static let libraryShowBadges = "library.showBadges"

        static let autoMarkSeenThreshold = "player.autoMarkSeenThreshold"
        static let rememberPlaybackPosition = "player.rememberPosition"
        static let aniskipEnabled = "player.aniskipEnabled"
        static let autoSkipIntro = "player.autoSkipIntro"
        static let autoSkipOutro = "player.autoSkipOutro"
        static let autoPlayNext = "player.autoPlayNext"
        static let playerSpeed = "player.speed"
        static let playerAspectMode = "player.aspectMode"
        static let playerGesturesEnabled = "player.gesturesEnabled"
        static let doubleTapSeekSeconds = "player.doubleTapSeekSeconds"
        static let keepScreenOn = "player.keepScreenOn"
        static let quickSkipSeconds = "player.quickSkipSeconds"
        static let hardwareDecode = "player.hardwareDecode"
        static let incognitoMode = "player.incognitoMode"
        static let subtitleDelayMs = "player.subtitleDelayMs"
        static let audioDelayMs = "player.audioDelayMs"
        static let subtitleFontSize = "player.subtitleFontSize"
        static let subtitleTextColorHex = "player.subtitleTextColorHex"
        static let subtitleOutlineColorHex = "player.subtitleOutlineColorHex"
        static let subtitleShadowEnabled = "player.subtitleShadowEnabled"
        static let subtitleVerticalPosition = "player.subtitleVerticalPosition"

        static let autoRemoveDownloadedAfterWatching = "downloads.autoRemoveAfterWatching"
        static let downloadsWiFiOnly = "downloads.wifiOnly"
        static let downloadsMaxConcurrent = "downloads.maxConcurrent"

        static let autoSyncTrackers = "trackers.autoSync"

        static let nsfwHidden = "content.nsfwHidden"
        static let feedAutoRefresh = "feed.autoRefresh"
        static let preferredQuality = "player.preferredQuality"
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

    var autoMarkSeenThreshold: Double {
        get { min(max(double(Key.autoMarkSeenThreshold, default: 0.85), 0.5), 0.99) }
        set { set(min(max(newValue, 0.5), 0.99), forKey: Key.autoMarkSeenThreshold) }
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

    var doubleTapSeekSeconds: Double {
        get { min(max(double(Key.doubleTapSeekSeconds, default: 10), 5), 30) }
        set { set(min(max(newValue, 5), 30), forKey: Key.doubleTapSeekSeconds) }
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

    var autoSyncTrackers: Bool {
        get { bool(Key.autoSyncTrackers, default: true) }
        set { set(newValue, forKey: Key.autoSyncTrackers) }
    }

    var nsfwHidden: Bool {
        get { bool(Key.nsfwHidden, default: true) }
        set { set(newValue, forKey: Key.nsfwHidden) }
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
