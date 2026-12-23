import Foundation

/// Pure filtering, search and sorting engine for the library screen.
/// It works on the real summaries observed from the GRDB repositories and never invents data.
enum LibraryFilterEngine {
    /// Applies the selected category, the instant search query, every tri-state filter and the sort
    /// criteria to the given library summaries.
    static func apply(
        items: [LibraryAnimeSummary],
        categoryId: Int64?,
        searchText: String,
        state: LibraryFilterState
    ) -> [LibraryAnimeSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = items.filter { item in
            if let categoryId, !item.categoryIds.contains(categoryId) {
                return false
            }
            if !query.isEmpty, !matchesQuery(item, query: query) {
                return false
            }
            guard state.downloaded.matches(item.downloadedCount > 0) else { return false }
            guard state.unread.matches(item.unseenCount > 0) else { return false }
            guard state.started.matches(item.isStarted) else { return false }
            guard state.completed.matches(item.isCompleted) else { return false }
            guard state.tracked.matches(item.isTracked) else { return false }
            for (trackerId, triState) in state.trackerFilters where triState != .ignore {
                guard triState.matches(item.trackerIds.contains(trackerId)) else { return false }
            }
            return true
        }
        return filtered.sorted { lhs, rhs in
            isOrderedBefore(lhs, rhs, type: state.sortType, direction: state.sortDirection)
        }
    }

    /// Case and diacritic insensitive match on the title and the genres.
    static func matchesQuery(_ item: LibraryAnimeSummary, query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if item.title.range(of: query, options: options) != nil {
            return true
        }
        return item.genres.contains { $0.range(of: query, options: options) != nil }
    }

    private static func isOrderedBefore(
        _ lhs: LibraryAnimeSummary,
        _ rhs: LibraryAnimeSummary,
        type: LibrarySortType,
        direction: LibrarySortDirection
    ) -> Bool {
        let comparison = primaryComparison(lhs, rhs, type: type)
        if comparison != .orderedSame {
            let lhsFirst = comparison == .orderedAscending
            return direction == .ascending ? lhsFirst : !lhsFirst
        }
        // Deterministic tie-breaker so the order never flickers between refreshes.
        let titleComparison = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titleComparison != .orderedSame {
            return titleComparison == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    private static func primaryComparison(
        _ lhs: LibraryAnimeSummary,
        _ rhs: LibraryAnimeSummary,
        type: LibrarySortType
    ) -> ComparisonResult {
        switch type {
        case .alphabetical:
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        case .lastSeen:
            return compareDates(lhs.lastSeenAt, rhs.lastSeenAt)
        case .dateAdded:
            return compareDates(lhs.dateAdded, rhs.dateAdded)
        case .lastUpdated:
            return compareDates(lhs.lastUpdate, rhs.lastUpdate)
        case .unreadCount:
            return compareNumbers(Double(lhs.unseenCount), Double(rhs.unseenCount))
        case .totalEpisodes:
            return compareNumbers(Double(lhs.totalEpisodes), Double(rhs.totalEpisodes))
        case .trackerScore:
            return compareNumbers(lhs.trackerScore, rhs.trackerScore)
        case .latestRelease:
            return compareDates(lhs.latestReleaseDate, rhs.latestReleaseDate)
        }
    }

    private static func compareDates(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        let left = lhs ?? .distantPast
        let right = rhs ?? .distantPast
        if left == right { return .orderedSame }
        return left < right ? .orderedAscending : .orderedDescending
    }

    private static func compareNumbers(_ lhs: Double, _ rhs: Double) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }
}
