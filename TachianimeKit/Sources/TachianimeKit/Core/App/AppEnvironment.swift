import Foundation
import SwiftUI

/// Composition root. Every screen reads services and stores from this object.
@MainActor
final class AppEnvironment: ObservableObject {
    let database: AppDatabase
    let settings: AppSettings
    let extensions: ExtensionManager
    let trackers: TrackerManager
    let library: LibraryStore
    let downloads: DownloadManager
    let backup: BackupService

    private var didBootstrap = false

    init(database: AppDatabase = AppDatabase.makeDefault()) {
        self.database = database
        let settings = AppSettings.shared
        self.settings = settings
        let extensions = ExtensionManager(database: database, settings: settings)
        self.extensions = extensions
        let trackers = TrackerManager(database: database, settings: settings)
        self.trackers = trackers
        let library = LibraryStore(database: database, settings: settings, trackers: trackers, extensions: extensions)
        self.library = library
        let downloads = DownloadManager(database: database, settings: settings)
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

    /// Loads persisted state and prepares the bundled extension repository. Safe to call more than once.
    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        trackers.load()
        library.reload()
        downloads.load()
        await extensions.bootstrap()
        extensions.reload()
        library.reload()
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
