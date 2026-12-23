import Foundation
import GRDB

/// Projection of one category with its in-library anime count.
struct LibraryCategorySummary: Identifiable, Hashable, Sendable {
    var id: Int64
    var name: String
    var sort: Int
    var flags: Int
    var hidden: Bool
    var animeCount: Int

    /// Bit 0 of `flags` marks the default category.
    var isDefault: Bool { flags & 1 != 0 }
}

/// Reactive access to categories and bulk category assignments.
final class CategoryRepository: Sendable {
    private let databaseManager: DatabaseManager

    init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    // MARK: - Observation

    @MainActor
    func startObservingCategories(
        onError: @escaping @MainActor (Error) -> Void,
        onChange: @escaping @MainActor ([LibraryCategorySummary]) -> Void
    ) -> AnyDatabaseCancellable {
        ValueObservation
            .tracking { db in try CategoryRepository.fetchCategories(db) }
            .start(in: databaseManager.dbQueue, onError: onError, onChange: onChange)
    }

    func categories() throws -> [LibraryCategorySummary] {
        try databaseManager.dbQueue.read { db in
            try Self.fetchCategories(db)
        }
    }

    // MARK: - CRUD (delegated to the canonical library store)

    @MainActor
    @discardableResult
    func createCategory(name: String, in library: LibraryStore) throws -> Category {
        try library.addCategory(name: name)
    }

    @MainActor
    func renameCategory(id: Int64, name: String, in library: LibraryStore) throws {
        try library.renameCategory(id: id, name: name)
    }

    @MainActor
    func deleteCategory(id: Int64, in library: LibraryStore) throws {
        try library.deleteCategory(id: id)
    }

    @MainActor
    func setDefaultCategory(id: Int64, in library: LibraryStore) throws {
        try library.setDefaultCategory(id: id)
    }

    @MainActor
    func reorderCategories(ids: [Int64], in library: LibraryStore) throws {
        guard !ids.isEmpty else { return }
        let byId = Dictionary(uniqueKeysWithValues: library.categories.compactMap { category -> (Int64, Category)? in
            guard let id = category.id else { return nil }
            return (id, category)
        })
        let ordered = ids.compactMap { byId[$0] }
        guard !ordered.isEmpty else { return }
        try library.reorderCategories(ordered)
    }

    // MARK: - Bulk assignment

    /// Assigns several library animes (normalized ids) to a single category.
    @MainActor
    func assign(animeIds: [Int64], toCategory categoryId: Int64, in library: LibraryStore) throws {
        guard !animeIds.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: animeIds.count).joined(separator: ",")
        let arguments = Self.int64Arguments(animeIds)
        let legacyIds: [String] = try databaseManager.dbQueue.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT sourceId, url FROM animes WHERE id IN (\(placeholders))",
                arguments: arguments
            )
            var resolved: [String] = []
            resolved.reserveCapacity(rows.count)
            for row in rows {
                let sourceId: String = row["sourceId"]
                let url: String = row["url"]
                resolved.append(Anime.makeID(sourceId: sourceId, url: url))
            }
            for legacyId in resolved {
                try db.execute(
                    sql: "UPDATE anime SET categoryId = ? WHERE id = ?",
                    arguments: [categoryId, legacyId]
                )
            }
            return resolved
        }
        guard !legacyIds.isEmpty else { return }
        library.reload()
    }

    /// Assigns legacy anime identifiers to a category, updating the canonical table in one transaction.
    @MainActor
    func assign(legacyAnimeIds: [String], toCategory categoryId: Int64, in library: LibraryStore) throws {
        guard !legacyAnimeIds.isEmpty else { return }
        try databaseManager.dbQueue.write { db in
            for legacyId in legacyAnimeIds {
                try db.execute(
                    sql: "UPDATE anime SET categoryId = ? WHERE id = ?",
                    arguments: [categoryId, legacyId]
                )
            }
        }
        library.reload()
    }

    // MARK: - Fetching

    static func fetchCategories(_ db: Database) throws -> [LibraryCategorySummary] {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT id, name, sort, flags, hidden FROM categories ORDER BY sort ASC, id ASC"
        )
        let countRows = try Row.fetchAll(
            db,
            sql: """
            SELECT ac.categoryId AS categoryId, COUNT(DISTINCT ac.animeId) AS total
            FROM animes_categories ac
            JOIN animes a ON a.id = ac.animeId
            WHERE a.favorite = 1
            GROUP BY ac.categoryId
            """
        )
        var counts: [Int64: Int] = [:]
        for row in countRows {
            let categoryId: Int64 = row["categoryId"]
            let total: Int64 = row["total"]
            counts[categoryId] = Int(total)
        }
        return rows.map { row in
            let id: Int64 = row["id"]
            let name: String = row["name"]
            let sort: Int = row["sort"]
            let flags: Int = row["flags"]
            let hiddenRaw: Int64 = row["hidden"]
            return LibraryCategorySummary(
                id: id,
                name: name,
                sort: sort,
                flags: flags,
                hidden: hiddenRaw != 0,
                animeCount: counts[id] ?? 0
            )
        }
    }

    // MARK: - Helpers

    private static func int64Arguments(_ ids: [Int64]) -> StatementArguments {
        var values: [(any DatabaseValueConvertible)?] = []
        values.reserveCapacity(ids.count)
        for id in ids {
            values.append(id)
        }
        return StatementArguments(values)
    }
}
