import Foundation
import SwiftUI

/// Composition root. Every screen reads services and stores from this object.
@MainActor
final class AppEnvironment: ObservableObject {
    let database: AppDatabase
    let databaseManager: DatabaseManager
    let animeRepository: AnimeRepository
    let episodeRepository: EpisodeRepository
    let categoryRepository: CategoryRepository
    let updatesRepository: UpdatesRepository
    let settings: AppSettings
    let extensions: ExtensionManager
    let trackers: TrackerManager
    let library: LibraryStore
    let torrents: TorrentStreamService
    let downloads: DownloadManager
    let backup: BackupService

    private var bootstrapTask: Task<Void, Never>?

    init(database: AppDatabase = AppDatabase.makeDefault()) {
        self.database = database
        let databaseManager = DatabaseManager(database: database)
        self.databaseManager = databaseManager
        self.animeRepository = AnimeRepository(databaseManager: databaseManager)
        self.episodeRepository = EpisodeRepository(databaseManager: databaseManager)
        self.categoryRepository = CategoryRepository(databaseManager: databaseManager)
        self.updatesRepository = UpdatesRepository(databaseManager: databaseManager)
        let settings = AppSettings.shared
        self.settings = settings
        let extensions = ExtensionManager(database: database, settings: settings)
        self.extensions = extensions
        let trackers = TrackerManager(database: database, settings: settings)
        self.trackers = trackers
        let library = LibraryStore(
            database: database,
            settings: settings,
            trackers: trackers,
            extensions: extensions,
            databaseManager: databaseManager
        )
        self.library = library
        let torrents = TorrentStreamService()
        self.torrents = torrents
        let downloads = DownloadManager(database: database, settings: settings, torrents: torrents)
        self.downloads = downloads
        let backup = BackupService(
            database: database,
            settings: settings,
            extensions: extensions,
            trackers: trackers,
            library: library,
            downloads: downloads
        )
        self.backup = backup
    }

    /// Loads persisted state and refreshes the user's extension repositories. Safe to call more than once.
    func bootstrap() async {
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        // An unstructured task keeps the first launch seeding alive even if the calling SwiftUI task is cancelled.
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.trackers.load()
            self.library.reload()
            self.downloads.load()
            await self.extensions.bootstrap()
            self.extensions.reload()
            self.library.reload()
            await self.backup.runScheduledBackupIfNeeded()
        }
        bootstrapTask = task
        await task.value
    }

    /// Reloads every store after a large operation (restore, migration, reset).
    func reloadAll() async {
        trackers.load()
        extensions.reload()
        library.reload()
        downloads.load()
        await extensions.bootstrap()
    }
}
