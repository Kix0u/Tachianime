import Foundation

/// Local preferences shared by the Explorer screens: pinned sources, enabled languages,
/// per-source toggles and per-extension incognito switches. Everything is stored in
/// `UserDefaults` so the Sources, Extensions, Search and Feed tabs stay in sync.
enum BrowsePreferences {
    static let didChangeNotification = Notification.Name("app.tachianime.browse.preferencesDidChange")

    enum Key {
        static let pinnedSources = "tachianime.browse.pinnedSources"
        static let enabledSourceLanguages = "tachianime.browse.enabledSourceLanguages"
        static let enabledExtensionLanguages = "tachianime.browse.enabledExtensionLanguages"
        static let disabledSources = "tachianime.browse.disabledSources"
        static let disabledExtensions = "tachianime.browse.disabledExtensions"
        static let incognitoExtensions = "tachianime.browse.incognitoExtensions"
        static let showNsfwExtensions = "tachianime.browse.showNsfwExtensions"
        static let sourceLayout = "tachianime.browse.sourceLayout"
    }

    static func sourceKey(extensionId: String, sourceId: String) -> String {
        "\(extensionId):\(sourceId)"
    }

    // MARK: - Generic string-set helpers

    static func stringSet(forKey key: String, defaults: UserDefaults = .standard) -> Set<String> {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(list)
    }

    static func setStringSet(_ values: Set<String>, forKey key: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(Array(values).sorted()) else { return }
        defaults.set(data, forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func toggle(_ value: String, forKey key: String, defaults: UserDefaults = .standard) {
        var values = stringSet(forKey: key, defaults: defaults)
        if values.contains(value) {
            values.remove(value)
        } else {
            values.insert(value)
        }
        setStringSet(values, forKey: key, defaults: defaults)
    }

    // MARK: - Pinned sources

    static func pinnedSourceKeys() -> Set<String> {
        stringSet(forKey: Key.pinnedSources)
    }

    static func isSourcePinned(extensionId: String, sourceId: String) -> Bool {
        pinnedSourceKeys().contains(sourceKey(extensionId: extensionId, sourceId: sourceId))
    }

    static func togglePinnedSource(extensionId: String, sourceId: String) {
        toggle(sourceKey(extensionId: extensionId, sourceId: sourceId), forKey: Key.pinnedSources)
    }

    // MARK: - Enabled languages (nil means every language is shown)

    static func enabledSourceLanguages() -> Set<String>? {
        storedLanguages(forKey: Key.enabledSourceLanguages)
    }

    static func setEnabledSourceLanguages(_ languages: Set<String>?) {
        storeLanguages(languages, forKey: Key.enabledSourceLanguages)
    }

    static func enabledExtensionLanguages() -> Set<String>? {
        storedLanguages(forKey: Key.enabledExtensionLanguages)
    }

    static func setEnabledExtensionLanguages(_ languages: Set<String>?) {
        storeLanguages(languages, forKey: Key.enabledExtensionLanguages)
    }

    private static func storedLanguages(forKey key: String) -> Set<String>? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return Set(list)
    }

    private static func storeLanguages(_ languages: Set<String>?, forKey key: String) {
        if let languages {
            guard let data = try? JSONEncoder().encode(Array(languages).sorted()) else { return }
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    // MARK: - Source and extension toggles

    static func isSourceEnabled(extensionId: String, sourceId: String) -> Bool {
        !stringSet(forKey: Key.disabledSources).contains(sourceKey(extensionId: extensionId, sourceId: sourceId))
    }

    static func setSourceEnabled(extensionId: String, sourceId: String, enabled: Bool) {
        let key = Key.disabledSources
        var disabled = stringSet(forKey: key)
        let identifier = sourceKey(extensionId: extensionId, sourceId: sourceId)
        if enabled {
            disabled.remove(identifier)
        } else {
            disabled.insert(identifier)
        }
        setStringSet(disabled, forKey: key)
    }

    static func isExtensionEnabled(extensionId: String) -> Bool {
        !stringSet(forKey: Key.disabledExtensions).contains(extensionId)
    }

    static func setExtensionEnabled(extensionId: String, enabled: Bool) {
        let key = Key.disabledExtensions
        var disabled = stringSet(forKey: key)
        if enabled {
            disabled.remove(extensionId)
        } else {
            disabled.insert(extensionId)
        }
        setStringSet(disabled, forKey: key)
    }

    static func isIncognito(extensionId: String) -> Bool {
        stringSet(forKey: Key.incognitoExtensions).contains(extensionId)
    }

    static func setIncognito(extensionId: String, enabled: Bool) {
        let key = Key.incognitoExtensions
        var values = stringSet(forKey: key)
        if enabled {
            values.insert(extensionId)
        } else {
            values.remove(extensionId)
        }
        setStringSet(values, forKey: key)
    }
}
