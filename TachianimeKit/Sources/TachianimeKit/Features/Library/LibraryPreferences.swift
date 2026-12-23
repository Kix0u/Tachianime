import Foundation

// MARK: - Display mode

/// The four library layouts shared by the library screen, the settings sheet and the cells.
enum LibraryDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case compactGrid = "compact_grid"
    case comfortableGrid = "comfortable_grid"
    case coverOnlyGrid = "cover_only_grid"
    case list = "list"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compactGrid: return "Grille compacte"
        case .comfortableGrid: return "Grille confortable"
        case .coverOnlyGrid: return "Grille sans couverture"
        case .list: return "Liste"
        }
    }

    var shortTitle: String {
        switch self {
        case .compactGrid: return "Compacte"
        case .comfortableGrid: return "Confortable"
        case .coverOnlyGrid: return "Sans couverture"
        case .list: return "Liste"
        }
    }

    var systemImage: String {
        switch self {
        case .compactGrid: return "rectangle.grid.2x2.fill"
        case .comfortableGrid: return "square.grid.3x2.fill"
        case .coverOnlyGrid: return "text.justify.left"
        case .list: return "list.bullet"
        }
    }
}

// MARK: - Tri-state filters

/// Three-state filter used by the filters tab: ignore, include or exclude matching items.
enum LibraryTriState: String, CaseIterable, Identifiable, Codable, Sendable {
    case ignore
    case include
    case exclude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ignore: return "Ignorer"
        case .include: return "Inclure"
        case .exclude: return "Exclure"
        }
    }

    var systemImage: String {
        switch self {
        case .ignore: return "minus.circle"
        case .include: return "checkmark.circle.fill"
        case .exclude: return "xmark.circle.fill"
        }
    }

    /// Next state in the cycle ignore → include → exclude → ignore.
    var next: LibraryTriState {
        switch self {
        case .ignore: return .include
        case .include: return .exclude
        case .exclude: return .ignore
        }
    }

    /// Expected boolean value for a predicate, or nil when the filter is ignored.
    var expected: Bool? {
        switch self {
        case .ignore: return nil
        case .include: return true
        case .exclude: return false
        }
    }

    func matches(_ value: Bool) -> Bool {
        switch self {
        case .ignore: return true
        case .include: return value
        case .exclude: return !value
        }
    }
}

// MARK: - Sorting

enum LibrarySortType: String, CaseIterable, Identifiable, Codable, Sendable {
    case alphabetical
    case lastSeen
    case dateAdded
    case lastUpdated
    case unreadCount
    case totalEpisodes
    case trackerScore
    case latestRelease

    var id: String { rawValue }

    var title: String {
        switch self {
        case .alphabetical: return "Alphabétique"
        case .lastSeen: return "Dernier épisode vu"
        case .dateAdded: return "Date d'ajout"
        case .lastUpdated: return "Dernière mise à jour"
        case .unreadCount: return "Nombre d'épisodes non vus"
        case .totalEpisodes: return "Nombre total d'épisodes"
        case .trackerScore: return "Score tracker"
        case .latestRelease: return "Dernière sortie"
        }
    }

    var shortTitle: String {
        switch self {
        case .alphabetical: return "Alphabétique"
        case .lastSeen: return "Dernier vu"
        case .dateAdded: return "Date d'ajout"
        case .lastUpdated: return "Mise à jour"
        case .unreadCount: return "Non vus"
        case .totalEpisodes: return "Total épisodes"
        case .trackerScore: return "Score tracker"
        case .latestRelease: return "Dernière sortie"
        }
    }

    var systemImage: String {
        switch self {
        case .alphabetical: return "textformat.abc"
        case .lastSeen: return "clock.arrow.circlepath"
        case .dateAdded: return "calendar.badge.plus"
        case .lastUpdated: return "arrow.triangle.2.circlepath"
        case .unreadCount: return "circle.badge.exclamationmark"
        case .totalEpisodes: return "number.circle"
        case .trackerScore: return "star.circle"
        case .latestRelease: return "sparkles"
        }
    }
}

enum LibrarySortDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case ascending
    case descending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ascending: return "Ascendant"
        case .descending: return "Descendant"
        }
    }

    var systemImage: String {
        switch self {
        case .ascending: return "arrow.up"
        case .descending: return "arrow.down"
        }
    }
}

// MARK: - Badges

enum LibraryBadge: String, CaseIterable, Identifiable, Codable, Sendable {
    case unread
    case downloaded
    case language
    case source
    case tracking
    case favorite
    case pinned
    case continued

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unread: return "Épisodes non vus"
        case .downloaded: return "Épisodes téléchargés"
        case .language: return "Langue de la source"
        case .source: return "Source"
        case .tracking: return "Suivi tracker"
        case .favorite: return "Favori"
        case .pinned: return "Épinglé"
        case .continued: return "Bouton Continuer"
        }
    }

    var systemImage: String {
        switch self {
        case .unread: return "circle.badge.exclamationmark"
        case .downloaded: return "arrow.down.circle"
        case .language: return "globe"
        case .source: return "square.stack.3d.up"
        case .tracking: return "chart.line.uptrend.xyaxis"
        case .favorite: return "heart"
        case .pinned: return "pin"
        case .continued: return "play.circle"
        }
    }
}

/// Resolved visibility of every badge, read from the individual `@AppStorage` toggles.
struct LibraryBadgeVisibility: Equatable, Sendable {
    var unread: Bool = true
    var downloaded: Bool = true
    var language: Bool = true
    var source: Bool = true
    var tracking: Bool = true
    var favorite: Bool = true
    var pinned: Bool = true
    var continued: Bool = true

    static func read(from defaults: UserDefaults = .standard) -> LibraryBadgeVisibility {
        func flag(_ badge: LibraryBadge) -> Bool {
            let key = LibrarySettingsKey.badge(badge)
            guard defaults.object(forKey: key) != nil else { return true }
            return defaults.bool(forKey: key)
        }
        var visibility = LibraryBadgeVisibility()
        visibility.unread = flag(.unread)
        visibility.downloaded = flag(.downloaded)
        visibility.language = flag(.language)
        visibility.source = flag(.source)
        visibility.tracking = flag(.tracking)
        visibility.favorite = flag(.favorite)
        visibility.pinned = flag(.pinned)
        visibility.continued = flag(.continued)
        return visibility
    }
}

// MARK: - Settings keys

enum LibrarySettingsKey {
    static let displayMode = "library.display.mode"
    static let columnsPortrait = "library.columns.portrait"
    static let columnsLandscape = "library.columns.landscape"
    static let showCategoryTabs = "library.show.categoryTabs"
    static let showItemCount = "library.show.itemCount"
    static let filterDownloaded = "library.filter.downloaded"
    static let filterUnread = "library.filter.unread"
    static let filterStarted = "library.filter.started"
    static let filterCompleted = "library.filter.completed"
    static let filterTracked = "library.filter.tracked"
    static let sortType = "library.sort.type"
    static let sortDirection = "library.sort.direction"
    static let filtersRevision = "library.filters.revision"
    static let badgesRevision = "library.badges.revision"

    static func trackerFilter(_ trackerId: String) -> String {
        "library.filter.tracker.\(trackerId)"
    }

    static func badge(_ badge: LibraryBadge) -> String {
        "library.badge.\(badge.rawValue)"
    }
}

// MARK: - Filter state

/// Snapshot of every active filter and sort option, read from `UserDefaults` (`@AppStorage` keys).
struct LibraryFilterState: Equatable, Sendable {
    var downloaded: LibraryTriState = .ignore
    var unread: LibraryTriState = .ignore
    var started: LibraryTriState = .ignore
    var completed: LibraryTriState = .ignore
    var tracked: LibraryTriState = .ignore
    var trackerFilters: [String: LibraryTriState] = [:]
    var sortType: LibrarySortType = .alphabetical
    var sortDirection: LibrarySortDirection = .ascending

    var hasActiveFilters: Bool {
        if downloaded != .ignore || unread != .ignore || started != .ignore || completed != .ignore || tracked != .ignore {
            return true
        }
        return trackerFilters.values.contains { $0 != .ignore }
    }

    var activeFilterCount: Int {
        var count = 0
        for state in [downloaded, unread, started, completed, tracked] where state != .ignore {
            count += 1
        }
        count += trackerFilters.values.filter { $0 != .ignore }.count
        return count
    }
}

// MARK: - Preferences helpers

enum LibraryPreferences {
    static let portraitColumnRange: ClosedRange<Int> = 2...6
    static let landscapeColumnRange: ClosedRange<Int> = 3...8

    static func triState(_ key: String, defaults: UserDefaults = .standard) -> LibraryTriState {
        guard let raw = defaults.string(forKey: key), let value = LibraryTriState(rawValue: raw) else {
            return .ignore
        }
        return value
    }

    static func filterState(defaults: UserDefaults = .standard) -> LibraryFilterState {
        var state = LibraryFilterState()
        state.downloaded = triState(LibrarySettingsKey.filterDownloaded, defaults: defaults)
        state.unread = triState(LibrarySettingsKey.filterUnread, defaults: defaults)
        state.started = triState(LibrarySettingsKey.filterStarted, defaults: defaults)
        state.completed = triState(LibrarySettingsKey.filterCompleted, defaults: defaults)
        state.tracked = triState(LibrarySettingsKey.filterTracked, defaults: defaults)
        var trackerFilters: [String: LibraryTriState] = [:]
        for service in TrackerService.allCases {
            let value = triState(LibrarySettingsKey.trackerFilter(service.rawValue), defaults: defaults)
            if value != .ignore {
                trackerFilters[service.rawValue] = value
            }
        }
        state.trackerFilters = trackerFilters
        if let raw = defaults.string(forKey: LibrarySettingsKey.sortType), let type = LibrarySortType(rawValue: raw) {
            state.sortType = type
        }
        if let raw = defaults.string(forKey: LibrarySettingsKey.sortDirection),
           let direction = LibrarySortDirection(rawValue: raw) {
            state.sortDirection = direction
        }
        return state
    }

    static func displayMode(from raw: String) -> LibraryDisplayMode {
        LibraryDisplayMode(rawValue: raw) ?? .compactGrid
    }

    static func columns(landscape: Bool, portraitValue: Int, landscapeValue: Int) -> Int {
        if landscape {
            return min(max(landscapeValue, landscapeColumnRange.lowerBound), landscapeColumnRange.upperBound)
        }
        return min(max(portraitValue, portraitColumnRange.lowerBound), portraitColumnRange.upperBound)
    }

    static func bumpFiltersRevision(defaults: UserDefaults = .standard) {
        defaults.set(defaults.integer(forKey: LibrarySettingsKey.filtersRevision) + 1, forKey: LibrarySettingsKey.filtersRevision)
    }

    static func bumpBadgesRevision(defaults: UserDefaults = .standard) {
        defaults.set(defaults.integer(forKey: LibrarySettingsKey.badgesRevision) + 1, forKey: LibrarySettingsKey.badgesRevision)
    }
}
