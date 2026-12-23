# Tachianime — Internal Build Contracts

> Historical note: this document records the initial Phase 1 build contracts used to split the first implementation pass. The shipped code is the source of truth where behavior, file names, flags or APIs differ (for example local downloaded HLS playback now uses MPV, signing flags were cleaned up, and unused Info.plist keys were removed).

It defined the module boundaries between the parallel work streams of the first implementation pass.
Everything lives in the single module `TachianimeKit` (`TachianimeKit/Sources/TachianimeKit`).
The app target only hosts `Tachianime/TachianimeApp.swift` and `TachianimeRootView`.

## Global rules

- **Identity**: never mention any other anime app, fork, or reference project in code, comments, UI, docs, or asset names. Tachianime is a standalone product.
- **Language**: Swift 6 toolchain, Swift 5 language mode (strict concurrency warnings off). Use `@MainActor` for UI and observable stores, `ObservableObject` + `@Published`, `async/await`, and avoid data races. Do not use the Observation macro (`@Observable`).
- **Deployment target**: iOS 17.0. Guard every newer API with `if #available(iOS 26.0, *)` / `#available(iOS 18.0, *)`. Never use an unguarded iOS 18+ API (for example the new `Tab("x", systemImage:)` builder) because the minimum is iOS 17.
- **iOS 26 Liquid Glass**: only in `Core/DesignSystem` and the root tab bar, gated by `#available(iOS 26.0, *)`:
  `glassEffect(_:in:)`, `GlassEffectContainer`, `.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`, `.tabBarMinimizeBehavior(.onScrollDown)`.
  Fallback on iOS 17–25: `.background(.ultraThinMaterial, in: RoundedRectangle(...))` or `Capsule()`.
- **UI string language**: French. Code identifiers and comments: English.
- **No stubs**: every function you declare must be fully implemented and connected. No `TODO`, no `fatalError("not implemented")`, no empty view bodies.
- **Shared files are frozen**: do not edit `Core/Models/*`, `Core/Settings/AppSettings.swift`, `Core/App/AppEnvironment.swift`, `Package.swift`, `project.yml`, `.github/workflows/*`, `Tachianime/TachianimeApp.swift` unless your assignment explicitly owns them. Do not redefine any type that already exists in `Core/Models`.
- **File ownership**: only create/edit files inside the folders assigned to you. Other agents work concurrently in the same workspace.
- **Dependencies available** (already in `Package.swift`): `GRDB` (`GRDB.swift`), `Nuke` + `NukeUI`, `SwiftSoup`, `ZIPFoundation`, `MPVKit` (C module is `Libmpv`; write `import Libmpv`). System frameworks: SwiftUI, UIKit, AVFoundation, AVKit, WebKit, JavaScriptCore, CryptoKit, Security, BackgroundTasks, CoreImage, Charts, PhotosUI, UniformTypeIdentifiers, MediaPlayer.
- **Resources**: only `Bundle.module` (SPM resource bundle) exists. Extension demo files live in `TachianimeKit/Sources/TachianimeKit/Resources/ExtensionRepo/`. The app target asset catalog only contains `AppIcon`, `AccentColor`, `LaunchBackground`.
- **Networking**: use `URLSession` with explicit timeouts. The app has no backend; all content comes from extensions or public APIs (AniList GraphQL, Jikan, AniSkip, tracker APIs).
- **No local Swift compiler exists in this environment.** Be exact with signatures and imports. Validate JS with `node --check`, JSON with `python3 -m json.tool`, YAML with Python if available.

## Shared types already written (read them before coding)

- `Core/Models/JSONValue.swift` — `JSONValue`, flexible decoding helpers, `DateParser`, `JSONCoding`.
- `Core/Models/CoreModels.swift` — `AnimeStatus`, `Anime`, `Episode`, `Category`, `HistoryEntry`, `LibraryEntry`, `LibraryLayout`, `LibraryFilter`, `LibrarySort`, `WatchStatistics`, notification names.
- `Core/Models/ExtensionModels.swift` — `InstalledExtension`, `RepositoryRecord`, `RepositoryIndex`, `RepositoryExtension`, `FilterType`, `FilterOption`, `FilterDefinition`, `AnimeDTO`, `EpisodeDTO`, `AnimePage`, `AnimePageDTO`, `VideoSubtitle`, `VideoSource`, `SavedSearch`, `FeedSection`, `GlobalSearchGroup`, `RecommendationItem`, `ExtensionSearchQuery`, `ExtensionBrowseMode`, `ExtensionError`.
- `Core/Models/TrackerModels.swift` — `TrackerService`, `TrackerStatus`, `TrackerLink`, `TrackerAccount`, `RemoteTrackerResult`, `TrackerError`.
- `Core/Models/DownloadModels.swift` — `DownloadStatus`, `DownloadItem`.
- `Core/Models/BackupModels.swift` — `BackupPayload`, `BackupImportSummary`, `BackupFile`, `BackupError`.
- `Core/Models/PlaybackModels.swift` — `PlaybackRequest`, `SkipInterval`.
- `Core/Models/LibraryModels.swift` — `MigrationCandidate`, `MigrationSummary`, `MergePreview`.
- `Core/Settings/AppSettings.swift` — `AppTheme`, `AppSettings` (`@EnvironmentObject var settings`), typed keys and generic accessors.
- `Core/App/AppEnvironment.swift` — `AppEnvironment` composition root referencing the exact initializers listed below.

---

## Stream 1 — Architecture, CI, docs (`project.yml`, `.github/workflows/`, `README.md`, `docs/`, `tools/`)

Owns: `project.yml`, `.github/workflows/build-ios.yml`, `README.md`, `docs/ARCHITECTURE.md`, `docs/BUILD.md`, `tools/validate_repo.py`, `Tachianime/Info.plist` keys (via project.yml). Do not edit `docs/CONTRACTS.md` or `docs/EXTENSIONS.md` (owned by stream 3).

- Keep the existing workflow contract: `macos-latest`, `push` on `main`, `workflow_dispatch` (+ `pull_request`), `brew install xcodegen`, `xcodegen generate`, `xcodebuild -resolvePackageDependencies`, Release build for `iphoneos` with `CODE_SIGN_IDENTITY="" CODE_SIGN_REQUIRED=NO CODE_SIGNING_ALLOWED=NO`, package `Payload/Tachianime.app` into `Tachianime-unsigned.ipa`, upload artifact. Keep the compiler diagnostics annotation step on failure.
- Validate `project.yml` schema keys against XcodeGen documentation (do not invent keys). Keep `SWIFT_VERSION: "5.0"`, deployment 17.0, Info.plist keys (ATS, background modes, URL scheme `tachianime`, orientations, photo library usage).
- `README.md` in French, sober, only about Tachianime: presentation, feature list, architecture, extension format summary, dependencies, build (XcodeGen + GitHub Actions artifact), sideload via SideStore/AltStore, tracker OAuth setup (client IDs entered in Settings, redirect `tachianime://oauth/callback`), legal note. Zero mention of any other app.
- `docs/ARCHITECTURE.md`: module map, data flow, storage, runtime, player engines.
- `docs/BUILD.md`: build locally and in CI, artifact extraction, sideload steps.
- `tools/validate_repo.py`: static checks (forbidden identity names list, JSON parse, JS syntax via node, unresolved markers like `TODO`/`FIXME`/`fatalError("not implemented")`, duplicate type declarations, balanced braces in Swift). Must exit non-zero on failure. Run it at the end and fix only files you own; report other findings.

## Stream 2 — Database, models, library store (`Core/Database/`, `Core/Stores/`)

Owns: `Core/Database/AppDatabase.swift`, `Core/Database/Migrations.swift`, `Core/Database/RecordConformances.swift`, `Core/Stores/LibraryStore.swift`, `Core/Utilities/TitleMatcher.swift`.

### GRDB

- `Anime` (table `anime`, PK `id`), `Episode` (table `episode`, PK `id`), `Category` (table `category`, auto-increment `id`), `HistoryEntry` (table `history`, auto-increment `id`), `InstalledExtension` (table `extension`, PK `id`), `RepositoryRecord` (table `repository`, PK `url`), `SavedSearch` (table `savedSearch`, auto-increment `id`), `TrackerLink` (table `trackerLink`, PK `id`), `DownloadItem` (table `download`, PK `id`). Plus `extensionPreference` (`extensionId` TEXT, `key` TEXT, `value` TEXT JSON, PK (`extensionId`,`key`)).
- Add `FetchableRecord`/`PersistableRecord` conformance in `RecordConformances.swift`. For auto-increment types (`Category`, `HistoryEntry`, `SavedSearch`) conform to `MutablePersistableRecord` and implement `mutating func didInsert(_ inserted: InsertionSuccess)`. Use `DatabaseMigrator` with one migration creating all tables and indexes.
- Use `json` text encoding through GRDB Codable records (nested arrays/dictionaries are encoded automatically). Do not change model definitions.

### `AppDatabase`

```swift
final class AppDatabase: @unchecked Sendable {
    let dbQueue: DatabaseQueue
    static func makeDefault() -> AppDatabase            // Application Support/Tachianime/tachianime.sqlite, falls back to in-memory on failure
    init(path: String) throws
    init(inMemory: Bool) throws
    func wipeAll() throws                                // delete every row, keep schema

    func fetchAnime(id: String) throws -> Anime?
    func fetchAllAnime() throws -> [Anime]
    func fetchLibraryAnime() throws -> [Anime]           // inLibrary == true AND mergedInto == nil
    func saveAnime(_ anime: Anime) throws
    func deleteAnime(id: String) throws                  // also deletes its episodes
    func upsertAnimeMetadata(_ anime: Anime) throws -> Anime   // refresh metadata of an existing row, keep inLibrary/favorite/pinned/categoryId/mergedInto/dateAdded/customCoverURL; inserts if missing

    func fetchEpisodes(animeId: String) throws -> [Episode]    // sorted sortOrder, number
    func fetchAllEpisodes() throws -> [Episode]
    func fetchEpisode(id: String) throws -> Episode?
    func saveEpisode(_ episode: Episode) throws
    func saveEpisodes(_ episodes: [Episode]) throws
    func deleteEpisodes(animeId: String) throws

    func fetchCategories() throws -> [Category]          // sorted sortOrder, id
    func saveCategory(_ category: Category) throws -> Category
    func deleteCategory(id: Int64) throws
    func defaultCategory() throws -> Category?

    func fetchHistory(limit: Int?) throws -> [HistoryEntry]    // newest first
    func addHistory(_ entry: HistoryEntry) throws
    func deleteHistory(id: Int64) throws
    func clearHistory() throws

    func fetchExtensions() throws -> [InstalledExtension]
    func saveExtension(_ ext: InstalledExtension) throws
    func deleteExtension(id: String) throws
    func extensionPreferences(extensionId: String) throws -> [String: JSONValue]
    func setExtensionPreference(extensionId: String, key: String, value: JSONValue?) throws
    func deleteExtensionPreferences(extensionId: String) throws

    func fetchRepositories() throws -> [RepositoryRecord]
    func saveRepository(_ repo: RepositoryRecord) throws
    func deleteRepository(url: String) throws

    func fetchSavedSearches() throws -> [SavedSearch]    // newest first
    func saveSavedSearch(_ search: SavedSearch) throws -> SavedSearch
    func deleteSavedSearch(id: Int64) throws

    func fetchTrackerLinks() throws -> [TrackerLink]
    func fetchTrackerLinks(animeId: String) throws -> [TrackerLink]
    func saveTrackerLink(_ link: TrackerLink) throws
    func deleteTrackerLink(id: String) throws

    func fetchDownloads() throws -> [DownloadItem]
    func fetchDownload(id: String) throws -> DownloadItem?
    func saveDownload(_ item: DownloadItem) throws
    func deleteDownload(id: String) throws

    func snapshotForBackup() throws -> BackupPayload
    func restore(payload: BackupPayload, replaceExisting: Bool) throws -> BackupImportSummary
}
```

- `snapshotForBackup` fills all arrays from DB (settings left empty, filled by `BackupService`).
- `restore(payload:replaceExisting:)` runs in one transaction. If `replaceExisting`, wipe tables first, then upsert every entity in dependency order; categories keep ids if possible (insert with explicit id). Returns counts. Does not touch `AppSettings`.
- `makeDefault()` must never crash: fall back to `try! AppDatabase(inMemory: true)`.
- Default category: seed "Par défaut" (isDefault true) in the migration if the category table is empty.
- Use `try dbQueue.write { ... }` / `read`. Enable `PRAGMA journal_mode = WAL` for the file database and `foreignKeys` on. Log errors with `print` only; never crash on a failed optional read (throw from throwing APIs).

### `LibraryStore` (exact API consumed by UI, player and other stores)

```swift
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var categories: [Category] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var statistics: WatchStatistics = WatchStatistics()
    @Published var selectedCategoryId: Int64? = nil      // nil = all categories
    @Published var filter: LibraryFilter = .all
    @Published var sort: LibrarySort = .alphabetical

    let database: AppDatabase
    let settings: AppSettings
    let trackers: TrackerManager
    let extensions: ExtensionManager

    var displayedEntries: [LibraryEntry] { get }         // applies selectedCategoryId, filter, sort; pinned first

    init(database: AppDatabase, settings: AppSettings, trackers: TrackerManager, extensions: ExtensionManager)

    func reload()
    func anime(id: String) -> Anime?
    func episodes(for anime: Anime, includeMerged: Bool = true) -> [Episode]
    func episode(id: String) -> Episode?
    func isInLibrary(_ animeId: String) -> Bool
    func mergedAnime(for primaryId: String) -> [Anime]
    func isTracked(animeId: String) -> Bool

    @discardableResult func addToLibrary(_ anime: Anime, categoryId: Int64? = nil) throws -> Anime
    func removeFromLibrary(animeId: String)              // inLibrary = false, keeps record and episodes
    func updateAnime(_ anime: Anime)                     // persist edited metadata (title, description, genres, customCoverURL, malId, anilistId, ...)
    func toggleFavorite(animeId: String)
    func togglePinned(animeId: String)
    func setCategory(animeId: String, categoryId: Int64?)
    func markAllEpisodesSeen(animeId: String, seen: Bool)   // includes merged sources, triggers tracker sync when seen == true
    func setEpisodeSeen(episodeId: String, seen: Bool)      // triggers tracker sync (autoSyncTrackers) when seen == true and anime linked
    func updatePlayback(episodeId: String, position: Double, duration: Double)
    func recordHistory(anime: Anime, episode: Episode, position: Double, duration: Double)
    func markEpisodeDownloaded(episodeId: String, downloaded: Bool, localPath: String? = nil)

    @discardableResult func saveEpisodes(_ dtos: [EpisodeDTO], for anime: Anime) throws -> [Episode]
    @discardableResult func addToLibrary(dto: AnimeDTO, sourceId: String, categoryId: Int64? = nil) throws -> Anime

    @discardableResult func addCategory(name: String) throws -> Category
    func renameCategory(id: Int64, name: String) throws
    func deleteCategory(id: Int64) throws               // moves its anime to default category
    func setDefaultCategory(id: Int64) throws
    func reorderCategories(_ ordered: [Category]) throws

    func mergeAnime(primaryId: String, secondaryIds: [String]) throws
    func unmergeAnime(secondaryId: String) throws
    func migrationCandidates(from sourceId: String, to targetSourceId: String) async -> [MigrationCandidate]
    @discardableResult func migrate(_ candidates: [MigrationCandidate]) async -> MigrationSummary

    func deleteHistoryEntry(id: Int64)
    func clearHistory()
    func recomputeStatistics()
}
```

Behavior details:

- `reload()`: reads library anime + all episodes + tracker links to build `entries` (`unreadCount` = episodes (including merged secondary sources) with `seen == false`; `downloadedCount`; `totalEpisodes`; `latestEpisodeNumber`; `isTracked`; tracker progress/total from first link). Reads categories, history (limit 500), recomputes statistics. Posts `.tachianimeLibraryDidChange` on main actor.
- `displayedEntries`: category filter (`selectedCategoryId == nil` → all), filter (`.unread`: unreadCount > 0; `.downloaded`: downloadedCount > 0; `.reading`: has a partially watched episode (lastPosition > 0 and not seen) or `status == .ongoing` with unread>0; `.completed`: totalEpisodes > 0 && unreadCount == 0; `.tracked`: isTracked; `.favorites`; `.pinned`), sort as named in `LibrarySort` (`.lastSeen`: latest `lastSeenAt` of episodes or `dateAdded`; pinned entries first in every sort).
- `episodes(for:includeMerged:)`: fetch own episodes and, when `includeMerged`, episodes of anime whose `mergedInto == anime.id`; sort by `number` then `sortOrder` then `id`.
- `addToLibrary`: sets `inLibrary = true`, `dateAdded = existing ?? now`, default category if `categoryId == nil` (use default category id), saves, reloads. Keeps existing episodes.
- `saveEpisodes(dtos:for:)`: map DTO → `Episode(animeId: anime.id, sourceId: anime.sourceId, url: dto.url, number: dto.number ?? Double(index+1), title:, scanlator:, dateUpload: DateParser.parse(dto.dateUpload), thumbnail:, filler:, sortOrder: index)`. Preserve existing `seen`, `lastSeenAt`, `bookmark`, `downloaded`, `lastPosition`, `duration` for matching ids. Upsert and delete stale episodes of that anime that are no longer listed (only when dtos is non-empty). Reload, return stored episodes sorted.
- `setEpisodeSeen`: updates seen/lastSeenAt, if seen sets lastPosition = max(duration, lastPosition), records history entry? No — history is recorded by `recordHistory` from player; but marking seen manually should also notify trackers. When `seen == true` and `settings.autoSyncTrackers`, start `Task { await trackers.syncEpisodeSeen(anime: anime, episodeNumber: episode.number) }`. Reload entries. For merged secondary episodes, tracker sync uses the primary anime if the episode's owner is merged (find primary via mergedInto).
- `recordHistory`: insert HistoryEntry (watchedAt now) and update episode lastPosition/duration; keep the history list reloaded; post `.tachianimeHistoryDidChange`.
- `mergeAnime`: all ids exist in library; primary must not be merged. For each secondary: `mergedInto = primary.id`, `inLibrary = false`; keep secondary episodes. Reload. `unmergeAnime`: `mergedInto = nil`, `inLibrary = true`, `dateAdded = now` if nil. Reload.
- `migrationCandidates`: for each library anime with `sourceId == fromSourceId`, call `await extensions.search(extensionId: toTargetSourceId, query: anime.title, filters: [:], page: 1)`, pick best match by normalized title similarity with `TitleMatcher.bestMatch(for:in:)` (token overlap + normalized Levenshtein, case/diacritics/punctuation insensitive). `confidence` = score; if best confidence >= 0.55, `target = best` and `selected = true` else `target = nil`, `selected = false`, note explains. Note for candidates: "Correspondance trouvée (XX %)" or "Aucune correspondance".
- `migrate`: for each selected candidate with a target: create/refresh target `Anime` (new id from target source), inLibrary true, copy favorite/pinned/categoryId/dateAdded; fetch target episodes via `try await extensions.episodes(for: newAnime)` and save them (preserving existing seen state for the target); copy progress from old episodes (include merged) by matching episode `number`: seen = old.seen || new.seen, if old has lastPosition > 0 and new has none, copy position/duration; move `TrackerLink` rows (delete old links, insert with new animeId, progress = max(old, seen count), keep remoteId/status/score/dates); set old anime `inLibrary = false` and `mergedInto = nil`; keep old episodes. Count migrated/skipped/failed. On completion reload and post notifications. Wrap each candidate in do/catch → failed += 1.
- `recomputeStatistics`: as described in `WatchStatistics` — totalWatchTime = sum over episodes with progress/seen of `min(duration > 0 ? duration : watched, watched)` where `watched = seen ? (duration > 0 ? duration : lastPosition) : lastPosition`; episodesWatched = seen count; animeCompleted = library entries with totalEpisodes > 0 and unreadCount == 0; animeInLibrary = entries.count; downloadedEpisodes; genreBreakdown from library anime genres; scoreBreakdown from tracker link scores normalized to /10 in buckets "Non noté", "0–4", "5–6", "7–8", "9–10"; monthlyActivity for the last 6 months from history (episodes count, seconds = min(position, duration) when duration > 0 else position).
- All non-throwing mutators use `try?` internally and reload.

## Stream 3 — Extension engine & demo extensions (`Core/Extensions/`, `Resources/ExtensionRepo/`, `docs/EXTENSIONS.md`)

Owns: `Core/Extensions/ExtensionManager.swift`, `Core/Extensions/ExtensionRuntime.swift`, `Core/Extensions/HTMLBridge.swift`, `Core/Extensions/HeadlessWebView.swift`, `Core/Extensions/ExtensionRepositoryService.swift`, `Core/Extensions/RecommendationsService.swift`, `Resources/ExtensionRepo/index.min.json`, `Resources/ExtensionRepo/openarchive.js`, `Resources/ExtensionRepo/blenderopen.js`, `docs/EXTENSIONS.md`.

### `ExtensionManager` (exact API consumed by UI and LibraryStore)

```swift
@MainActor
final class ExtensionManager: ObservableObject {
    @Published private(set) var installed: [InstalledExtension] = []
    @Published private(set) var repositories: [RepositoryRecord] = []
    @Published private(set) var repositoryIndexes: [String: RepositoryIndex] = [:]
    @Published private(set) var busyExtensionIds: Set<String> = []
    @Published var lastError: String?

    static let bundledRepositoryURL = "bundled://tachianime-demo-repo"

    let database: AppDatabase
    let settings: AppSettings

    init(database: AppDatabase, settings: AppSettings)

    func bootstrap() async                               // register bundled repo (once), load index from Bundle.module, auto-install bundled demo extensions if never installed, reload
    func reload()
    var enabledExtensions: [InstalledExtension] { get }
    func extensionRecord(id: String) -> InstalledExtension?

    func addRepository(urlString: String) async throws -> RepositoryIndex
    func refreshRepository(url: String) async throws -> RepositoryIndex
    func refreshAllRepositories() async
    func removeRepository(url: String) throws            // removes repo row + its index; keeps installed extensions
    func extensionsAvailable(in repositoryURL: String) -> [RepositoryExtension]
    func install(extension ext: RepositoryExtension, repositoryURL: String) async throws -> InstalledExtension
    func installBundledExtensionsIfNeeded() async -> Int
    func updateExtension(id: String) async throws -> InstalledExtension?
    func uninstall(id: String) throws
    func setEnabled(id: String, enabled: Bool) throws
    func installScript(fromRemoteURL urlString: String) async throws -> InstalledExtension
    func filters(for extensionId: String) -> [FilterDefinition]

    func popular(extensionId: String, page: Int = 1) async throws -> AnimePage
    func latest(extensionId: String, page: Int = 1) async throws -> AnimePage
    func search(extensionId: String, query: String, filters: [String: String] = [:], page: Int = 1) async throws -> AnimePage
    func details(for anime: Anime) async throws -> Anime
    func episodes(for anime: Anime) async throws -> [EpisodeDTO]
    func videos(for episode: Episode, anime: Anime) async throws -> [VideoSource]
    func sourceRecommendations(for anime: Anime) async -> [Anime]

    func globalSearch(query: String, filtersByExtension: [String: [String: String]] = [:]) async -> [GlobalSearchGroup]
    func communityRecommendations(for anime: Anime) async -> [RecommendationItem]
    func allRecommendations(for anime: Anime) async -> [RecommendationItem]
    func feedSections() async -> [FeedSection]

    func savedSearches() -> [SavedSearch]
    @discardableResult func saveSearch(name: String, extensionId: String, query: String, filters: [String: String]) throws -> SavedSearch
    func deleteSavedSearch(id: Int64) throws

    func invalidateRuntime(for extensionId: String)
    func clearAllCaches()
}
```

- **Repository format** (`index.min.json`): `{ "name": String, "version": Int, "extensions": [ { "id", "name", "version", "lang", "nsfw", "icon", "summary", "script", "sha256"? } ] }`. `script` is relative to the index URL or absolute; for the bundled repository use `"bundled://openarchive.js"` / `"bundled://blenderopen.js"`. `install` resolves the URL, downloads code (URLSession, 30 s timeout), checks SHA-256 when present, validates it through the runtime, stores in DB. `addRepository(urlString:)` fetches + parses the index and stores the repository row.
- **Bundled repo**: `bootstrap()` registers `bundledRepositoryURL`, loads `ExtensionRepo/index.min.json` from `Bundle.module`, maps `bundled://<file>` to bundled files, auto-installs the two demo extensions when `installed` is empty (and the repo index has entries). `updateExtension` re-downloads script and updates version/code.
- **Runtime**: JavaScriptCore on a dedicated background serial queue per extension (never execute JS on the main thread). Bridge API exposed to JS exactly as documented in `docs/EXTENSIONS.md`:
  - `http.get(url, options?)` / `http.post(url, body, options?)` returning `{ status, url, headers, body }`; add JS helper functions `http.getJSON(url, options?)` and `http.postJSON(url, body, options?)`. Network calls are synchronous from JS's point of view (block the JS queue thread, not the main thread) and support custom headers, redirects, 30 s default timeout.
  - `html.parse(html, baseUrl?)` returning a SwiftSoup-backed DOM wrapper with `select(css)`, `selectFirst(css)`, `text()`, `ownText()`, `html()`, `attr(name)`, `hasAttr(name)`, `hasClass(name)`.
  - `webview.solve(url, options?)` (and alias `webview.get`) using a hidden `WKWebView` on the main actor: load URL, optional headers/user-agent, wait for Cloudflare/interstitial challenges to clear (detect title/URL markers such as "just a moment", "checking your browser", `cf-chl`, `__cf_chl`), poll every 1–1.5 s, up to `options.timeout` (default 45 s), then return `{ url, html, cookies, userAgent }`. Cookies come from `WKWebsiteDataStore.default().httpCookieStore` as `"name=value; ..."`. Must reuse a shared data store so solved cookies are automatically sent by later `http.*` calls. Screenshot not needed.
  - `crypto.md5(input)`, `crypto.sha1(input)`, `crypto.sha256(input)`, `crypto.base64Encode(input)`, `crypto.base64Decode(input)`, `crypto.hmacSHA256(input, key)`.
  - `preferences.get(key, defaultValue?)`, `preferences.set(key, value)`, `preferences.remove(key)`, `preferences.all()`, `preferences.clear()` persisted through `database` extension preferences.
  - `utils.log(...)`, `utils.now()`, `utils.joinUrl(base, part)`, `utils.decodeEntities(str)`, `utils.parseM3U8(text)` (optional helper in JS bootstrap).
- Extension script contract: script registers a definition with `registerExtension({ id, name, version, lang, baseUrl, supportsLatest, filters, popular(page), latest(page), search(query, filters, page), details(anime), episodes(anime), videos(episode), recommendations?(anime) })`. Functions are synchronous (host bridge calls return values directly). Results:
  - `popular/latest/search` → `{ anime: [ { url, title, thumbnail?, banner?, description?, genres?, status?, studio?, year?, alternativeTitles?, malId?, anilistId? } ], hasNextPage }`
  - `details(anime)` → one anime object (same fields, `url` of the anime)
  - `episodes(anime)` → `[ { url, number?, title?, scanlator?, dateUpload?, thumbnail?, filler? } ]`
  - `videos(episode)` → `[ { url, quality?, server?, type?, headers?, subtitles?: [ { url, lang?, label?, format? } ] } ]`
  - `recommendations(anime)` → `[ anime objects ]`
- `details(for:)` maps DTO → `Anime` with the same id/sourceId/url as the input, merging new fields. `sourceRecommendations` returns `[Anime]` mapped with sourceId. `videos(for:)` calls with `{ url: episode.url, number: episode.number, title: episode.title, animeUrl: anime.url }`, validates URLs (`http`/`https` only), throws `ExtensionError.runtime` if empty. Use `episode.sourceId` to resolve the extension.
- `globalSearch`: query all enabled extensions (skip bundled NSFW if `settings.nsfwHidden` and extension.nsfw), keep installed order, run concurrently with `withTaskGroup` (the runtime calls are async), collect errors in `GlobalSearchGroup.errorMessage`.
- `feedSections`: one section per saved search ("name"), plus "Dernières sorties" for each enabled extension with `supportsLatest` (skip duplicates: if a saved search exists for an extension with empty query and no filters, use only it). Build sections concurrently; errors captured per section.
- `communityRecommendations(for:)`: AniList GraphQL (public, no auth) — find media by `anime.anilistId`, else `anime.malId` (`idMal`), else search by title; fetch `recommendations { nodes { mediaRecommendation { id title { romaji english } coverImage { large } } } }` (limit 12). MAL recommendations via Jikan v4: `https://api.jikan.moe/v4/anime/{malId}/recommendations` (limit 12, map entry title/images). Map to `RecommendationItem` with `.anilist` / `.myanimelist` origins. Ignore failures (return []).
- `allRecommendations`: run source + community concurrently, source first.
- Error handling: wrap JS exceptions in `ExtensionError.runtime`, network errors in `.network`; never crash.
- `filters(for:)`: cached `[FilterDefinition]` read from the runtime definition (populate on install/bootstrap; return [] on failure).
- `installScript(fromRemoteURL:)`: fetch JS; run in runtime to read `{ id, name, version, lang, supportsLatest }`; reject if `id` missing.
- Demo extensions (must actually work with the API and be verifiable with curl):
  1. **Open Toon Archive** (`id: "openarchive"`, lang `"en"`): archive.org public-domain animation. Use `https://archive.org/advancedsearch.php?q=...&fl[]=identifier&fl[]=title&fl[]=description&fl[]=year&fl[]=subject&fl[]=downloads&sort[]=downloads+desc&rows=24&page=N&output=json`; query base: `mediatype:movies AND (collection:animationandcartoons OR collection:classic_cartoons OR collection:short_films) AND -collection:television`; latest sort `publicdate desc`; search adds `AND (title:(query) OR description:(query))`; filters: genre (Cartoons/Animation/Public domain), year era maybe. Details: metadata API `https://archive.org/metadata/{identifier}` → description, subject/genre, year/date, studio/creator. Episodes: files ending `.mp4`, `.m4v`, `.webm`, `.mkv`, `.ogv` (exclude `.ia.mp4` duplicates and files < 1 MB when size is present; if several derived versions of the same video, list e.g. up to 6 playable video files as episodes ordered by size ascending, title from file name; or treat each video file as an episode). Videos: `https://archive.org/download/{identifier}/{urlencoded file name}` with `type` mp4/webm/mkv/ogv, headers `{ "Referer": "https://archive.org/" }`; subtitles from `.srt`/`.vtt` files if any. Verified examples: `ElephantsDream` (`ed_hd.mp4` 67 MB, `ed_1024_512kb.mp4` 47 MB), `Sintel` (`sintel-2048-stereo.mp4`, `sintel-2048-stereo_512kb.mp4`), `Popeye_forPresident` (`Popeye_forPresident_512kb.mp4`).
  2. **Blender Open Movies** (`id: "blenderopen"`, lang `"en"`): static curated catalog (6–8 open films: Elephants Dream, Sintel, Tears of Steel, Big Buck Bunny, Cosmos Laundromat, Spring, Charge, Coffee Run). Every entry must have a verified playable URL (archive.org copies work well: `ElephantsDream`, `Sintel`, and other archive items if present; plus HLS demo `https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8` for Big Buck Bunny and Sintel trailer MP4s `https://download.blender.org/durian/trailer/sintel_trailer-720p.mp4` / `-1080p.mp4` verified). Support search, filters (genre/format), `details`, one or more episodes per film, multiple qualities/servers, and an `.m3u8` HLS source at least once. No external JS libraries.
- `docs/EXTENSIONS.md` (French): full guide — repository index format, script lifecycle, every bridge function with examples, return schema, installation from URL, security notes, how to author/test an extension. Must match the implemented API exactly.

## Stream 4 — Player (`Core/Player/`, `Features/Player/`)

Owns: `Core/Player/AniSkipService.swift`, `Core/Player/PlayerEngine.swift` (protocol + shared types), `Core/Player/AVPlayerEngine.swift`, `Core/Player/MPVPlayerEngine.swift`, `Core/Player/PlayerViewModel.swift`, `Features/Player/PlayerScreen.swift`, `PlayerControlsView.swift`, `PlayerSettingsSheet.swift`, `PlayerGestureLayer.swift`, `PlayerTrackPickerView.swift`, `EpisodePickerView.swift`.

Public entry point (used by Library, Details, History, Downloads):

```swift
struct PlayerScreen: View {
    init(anime: Anime, episode: Episode, playlist: [Episode] = [], initialSources: [VideoSource] = [])
}
```

- `PlayerScreen` reads `@EnvironmentObject var env: AppEnvironment`, `@Environment(\.dismiss)`.
- `AniSkipService`:
```swift
enum AniSkipService {
    static func fetchSkipTimes(malId: Int, episodeNumber: Double, episodeLength: Double = 0) async throws -> [SkipInterval]
    static func resolveMalId(anilistId: Int, title: String) async -> Int?   // AniList GraphQL Media(id:){idMal}, fallback search
}
```
Use `https://api.aniskip.com/v2/skip-times/{malId}/{episode}?types[]=op&types[]=ed&types[]=mixed-op&types[]=mixed-ed&types[]=recap&episodeLength={len}`. Response `{ found: Bool, results: [ { interval: { startTime, endTime }, skipType, skipId } ] }`. 404 → return []. Map to `SkipInterval` with stable ids (`skipId` or type+start). Tests not needed.
- **Two engines**, both rendered inside a SwiftUI `UIViewRepresentable` surface owned by the player:
  1. **AVPlayer engine** for HLS/MP4/MOV/M4V: `AVPlayer` + `AVPlayerLayer` (custom `UIView` subclass with `layerClass = AVPlayerLayer.self`), native PiP with `AVPictureInPictureController(playerLayer:)` (guard `AVPictureInPictureController.isPictureInPictureSupported()`), AirPlay via `AVRoutePickerView`, external subtitles: `.vtt` and `.srt` (convert SRT → WebVTT in memory/temp file and load as `AVURLAsset` `mediaSelectionGroup`/legible media option; for remote subtitle URLs, download to temp first). Multiple audio/subtitle track selection via `AVMediaSelectionGroup`. Observe time with `addPeriodicTimeObserver`, duration/status via KVO (`AVPlayerItem.status`, `duration`). Handle `AVPlayerItem.didPlayToEndTime`.
  2. **MPV engine** using MPVKit (`import Libmpv`) for MKV/WebM/anything AVPlayer cannot play or when AVPlayer reports failure: create `mpv_handle` with `mpv_create()`, set options `wid` (pointer to a `CAMetalLayer` or the Metal layer approach from the MPVKit demo; consult https://github.com/mpvkit/MPVKit/tree/main/Demo/Demo-iOS/Demo-iOS/Player/Metal), `vo=gpu-next`, `gpu-api=vulkan`, `gpu-context=moltenvk`, `hwdec=videotoolbox`, `subs-match-os-language=yes`, `subs-fallback=yes`, `keep-open=yes`, `input-cursor=no`; set `http-header-fields` for custom headers, `start` for resume, load with `mpv_command(["loadfile", url, "replace"])`; observe properties `time-pos`, `duration`, `pause`, `eof-reached`, `track-list` (or use `mpv_observe_property` + wakeup callback / `mpv_wait_event` loop on a dedicated queue); select audio/subtitle tracks with `set_property("aid", ...)`, `set_property("sid", ...)`; `set_property("speed", ...)`, `seek` via `mpv_command(["seek", seconds, "absolute"])`; aspect: `keepaspect=yes`/`panscan=1.0`/`video-zoom`. Subtitles `.ass/.ssa/.srt/.vtt` are rendered by libass; external subtitles loaded via `sub-add <url> select` (download to temp if headers are required). Never touch mpv from the main thread without serializing through a dedicated queue. Tear down with `mpv_terminate_destroy` on deinit. If MPVKit initialization fails, show a clear French error.
  - Engine choice: if the URL is HLS (`.m3u8`) or the path extension is `mp4`, `mov`, `m4v` or `ts` AND no `.ass`/`.ssa` subtitle is requested → AVPlayer first, fallback to MPV on failure. Otherwise (`.mkv`, `.webm`, unknown, ASS subtitles) → MPV. Downloaded local files follow the same rule (HLS local `.m3u8` → AVPlayer; local mp4/mkv → matching engine). If MPV cannot be used, still allow AVPlayer for everything as a last resort.
- **Loading pipeline** in `PlayerViewModel` / `PlayerScreen`:
  1. If `env.downloads.localURL(for: episode)` exists → build local `VideoSource(url: localFileURL.absoluteString, quality: "Téléchargé")` (subtitles from the download if any) and skip network.
  2. Otherwise if `initialSources` is empty, call `try await env.extensions.videos(for: episode, anime: anime)`. Show loading state; on error show retry + message.
  3. Sort/choose source: prefer best quality matching `env.settings.preferredQuality` (`1080p` > `720p` > `480p` > `360p`; "auto" = highest quality label available), or let user pick in the source/track sheet. Support switching source at runtime (reload engine at current time).
  4. Resume at `episode.lastPosition` when `env.settings.rememberPlaybackPosition` and `lastPosition > 5` and `lastPosition < duration * 0.95` (otherwise 0).
  5. Periodically (every 5 s) call `env.library.updatePlayback(episodeId:position:duration:)`; on first play record `env.library.recordHistory(anime:episode:position:duration:)` and update again on pause/close/finish. When `duration > 0 && position / duration >= env.settings.autoMarkSeenThreshold` and episode not seen → `env.library.setEpisodeSeen(episodeId: episode.id, seen: true)` (LibraryStore syncs trackers). If the episode is downloaded and `autoRemoveDownloadedAfterWatching` is on → `env.downloads.setWatched(id:)`. On finish, auto-play next playlist episode after a short 2 s countdown overlay if `autoPlayNext` (and next exists; update `currentEpisode`/`currentAnime`, load its position). Playlist episodes may belong to merged secondary anime → resolve the owner anime via `env.library.anime(id: next.animeId) ?? anime`.
- **AniSkip**: if `settings.aniskipEnabled`, when duration known and `anime.malId` (or resolved via `AniSkipService.resolveMalId(anilistId:title:)`) and episode number > 0, fetch `fetchSkipTimes` (once per episode); show a floating "Passer l'intro / l'outro" button when current time is inside a skip interval (start - 1 ... end - 2); tapping seeks to interval.endTime. If `autoSkipIntro`/`autoSkipOutro`, seek automatically once per interval when playback enters it. No skip data for a source must never block playback.
- **Controls & gestures** (custom overlay, hidden while controls are hidden; video aspect fill; supports portrait and landscape):
  - Top bar: dismiss button, anime title + episode label, source/quality label, episode picker button (list of playlist episodes with seen markers), lock button, PiP button (AVPlayer engine), AirPlay route picker.
  - Center: play/pause, skip -10/+10, previous/next episode; buffering spinner; double-tap seek feedback ("+10 s" / "−10 s").
  - Bottom bar: current time / total time, custom scrubber with drag preview time bubble, speed button, subtitles/audio button, source picker, aspect mode button (Ajuster / Remplir / Zoom), settings button.
  - Gestures (only when `settings.playerGesturesEnabled` and screen unlocked): tap toggles controls (auto-hide after 3.5 s), vertical drag on left half adjusts `UIScreen.main.brightness` (0...1) with HUD, vertical drag on right half adjusts system volume via an `MPVolumeView` slider (find `UISlider` in subviews) with HUD, horizontal drag seeks with preview HUD (only commit on release), double-tap left/right seeks ±`settings.doubleTapSeekSeconds`, long-press temporarily plays at 2× (restores previous rate on release).
  - Lock button disables all gestures except the lock button (and shows a "Déverrouiller" control).
  - `PlayerSettingsSheet`: speed slider/stepper 0.25×–3× (persist `settings.playerSpeed`), aspect mode, subtitles/audio track pickers, source picker, auto-skip intro/outro toggles, AniSkip toggle, auto-play next toggle, keep screen on. Persist changes through `env.settings`.
  - Keep screen on while playing when `settings.keepScreenOn` (`UIApplication.shared.isIdleTimerDisabled`), restore on dismiss. Configure `AVAudioSession` category `.playback` (allows background audio/PiP) and restore on exit. Support remote control center play/pause/seek via `MPRemoteCommandCenter` + `MPNowPlayingInfoCenter` (title, artwork URL optional, duration, position); this is required for background audio.
  - On dismiss: persist progress, record history, stop engines, clear idle timer, deactivate audio session.

## Stream 5 — Design system, root navigation, Library, Details, art theme (`Core/DesignSystem/`, `Features/Library/`, `Features/Details/`, `Features/Artwork/`, `App/TachianimeRootView.swift`, `App/RootTabView.swift`)

Owns those folders and files. Must NOT edit `Features/Browse`, `Features/Extensions`, `Features/Feed`, `Features/Settings`, etc.

### Design system (contract used by Stream 6)

Implement exactly these reusable components in `Core/DesignSystem/DesignSystem.swift` (split into a few files if useful):

```swift
extension Color {
    init(hex: String)
    static var tachianimeAccent: Color { get }        // reads AppSettings.shared.accentHex? Provide a fixed default #6A5DF2; views use env.settings.accentHex via .tint
}
struct RemoteImage: View { init(url: URL?, contentMode: ContentMode = .fill, placeholderSymbol: String = "photo") }   // NukeUI LazyImage, fills frame, clipped placeholder
struct GlassCard<Content: View>: View { init(padding: CGFloat = 16, cornerRadius: CGFloat = 22, @ViewBuilder content: () -> Content) }
extension View { func glassSurface(cornerRadius: CGFloat = 18, interactive: Bool = false) -> some View }
struct PillBadge: View { init(text: String, systemImage: String? = nil, tint: Color = .accentColor) }
struct TagChip: View { init(text: String, isSelected: Bool = false) }
struct SectionHeader: View { init(title: String, subtitle: String? = nil, actionTitle: String? = nil, action: (() -> Void)? = nil) }
struct AppEmptyState: View { init(title: String, message: String, systemImage: String) }
struct TachianimeBackground: View { init() }
```

- `glassSurface`: on iOS 26 use `glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))` (or `Capsule` for pills); on iOS 17–25 use `.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))` plus a hairline stroke. `GlassCard` uses a content layer surface (ultraThinMaterial / secondarySystemBackground) — do not overuse glass.
- Layout: `TachianimeBackground` is a soft gradient using accent color + dark/light system background, `ignoresSafeArea()`.
- Look & feel: premium, clean, Apple HIG; SF Symbols; rounded cards; fluid spring animations; haptics (`.sensoryFeedback` or `UIImpactFeedbackGenerator`); context menus (`.contextMenu`); swipe actions; `ContentUnavailableView` for empty states; dynamic type; dark mode support via semantic colors.
- **Art theme** (`Features/Artwork/ArtworkTheme.swift`): `struct ArtworkPalette: Hashable, Sendable { var primary: Color; var secondary: Color; var background: Color }`; `@MainActor final class ArtworkThemeLoader: ObservableObject` or `enum ArtworkThemeExtractor { static func extract(from url: URL) async -> ArtworkPalette? }` using CoreImage (`CIAreaAverage` / k-means via `CIContext` or downsampled pixel histogram) on the downloaded image (URLSession + UIImage); cache results in memory by URL. In `AnimeDetailView`, when `settings.dynamicThemeEnabled`, load palette for the anime cover and tint the header/background/buttons with a smooth animation; fallback to accent color.

### Root (`App/TachianimeRootView.swift`, `App/RootTabView.swift`)

- `public struct TachianimeRootView: View` must keep `public init()`. Owns `@StateObject private var env = AppEnvironment()`. Runs `await env.bootstrap()` in `.task`. Applies `.preferredColorScheme(env.settings.theme.colorScheme)`, `.tint(Color(hex: env.settings.accentHex))`, `.environmentObject(env)`.
- `RootTabView` with a `TabView` (iOS 17 compatible `.tabItem` + `.tag`) containing exactly:
  1. `NavigationStack { LibraryView() }` — "Bibliothèque" (`books.vertical.fill`)
  2. `NavigationStack { BrowseHomeView() }` — "Explorer" (`safari.fill` or `sparkles.rectangle.stack`)
  3. `NavigationStack { FeedView() }` — "Feed" (`dot.radiowaves.left.and.right`)
  4. `NavigationStack { DownloadsView() }` — "Téléchargements" (`arrow.down.circle.fill`)
  5. `NavigationStack { SettingsView() }` — "Réglages" (`gearshape.fill`)
  Tabs 2–5 are implemented by Stream 6 (`BrowseHomeView`, `FeedView`, `DownloadsView`, `SettingsView`, each with a no-argument `init()`).
- On iOS 26 add `.tabBarMinimizeBehavior(.onScrollDown)` inside `if #available(iOS 26.0, *)`. Do not add a custom glass tab bar; the system tab bar provides Liquid Glass on iOS 26 and standard style on iOS 17+.
- Also handle scene phase: on `.background` trigger `await env.trackers.syncAll()` if `autoSyncTrackers`? Optional. Keep simple.

### Library (`Features/Library/`)

- `LibraryView`: NavigationStack root content (the stack is provided by `RootTabView`). Toolbar: layout toggle (grid/list), sort menu, filter menu, category management button, history button → `HistoryView()`, statistics button → `StatisticsView()` (both from Stream 6). Search field (`.searchable` bound to `env.library.searchText` — add `@Published var searchText: String = ""` to LibraryStore? It is NOT in the contract; instead use local `@State private var searchText` and filter displayedEntries with a local helper, or use the searchable text to filter `env.library.displayedEntries` by title). Category tab bar: horizontal scrollable chips: "Toutes" + categories + "+" button (opens category manager / add alert). Show count badges.
- Adaptive grid: `LazyVGrid` with 2...4 columns from `settings.libraryColumns` (also user can pick 2/3/4 in a menu; persist via settings). List: compact rows with cover, title, unread badge, progress bar for partially watched episode, downloaded/tracker icons.
- Cells show: cover (RemoteImage), title, unread count badge, downloaded badge, language/source badge, pinned indicator, favorite heart; context menu: "Ajouter à la bibliothèque"/"Retirer", "Favori", "Épingler", "Déplacer vers une catégorie" submenu, "Marquer tous les épisodes comme vus/non vus", "Fusionner…" (primary), "Partager"? no. Swipe actions in list for favorite / remove.
- Filters: `LibraryFilter` menu/chips (Tous, Non vus, Téléchargés, En cours, Terminés, Trackés, Favoris, Épinglés) and `LibrarySort` menu; these bind to `env.library.filter` / `.sort`.
- Category management (`CategoryManagementView`, sheet): list with drag reorder, rename, delete (not the default), set default, add new. Uses LibraryStore category APIs.
- Merge UI (`MergeAnimeView` sheet from a library cell context menu or detail view): choose primary anime, list other library entries sorted by title similarity (token overlap), multi-select secondaries, preview total episode count, confirm calls `env.library.mergeAnime(primaryId:secondaryIds:)`. Detail view shows merged sources with an "Défusionner" button per secondary.
- Mass migration (`MassMigrationView` sheet, toolbar menu "Migration en masse"): pick source extension (with library anime) → target extension; runs `await env.library.migrationCandidates(from:to:)` with progress; lists candidates with checkbox, match title/cover, confidence %, note; button "Migrer la sélection" calls `env.library.migrate(selected)`; shows summary. Cancel button. Handle empty/errors.
- Empty library state: `AppEmptyState` with button "Explorer les extensions" (switch to Explorer tab? simplest: explain to open the Explorer tab; or use a closure? RootTabView owns selected tab. Could use `@EnvironmentObject var tabRouter: TabRouter`? Not in contract. Keep simple message "Rendez-vous dans l'onglet Explorer pour installer des extensions et ajouter des animés.").
- Navigation: tapping a cell pushes `AnimeDetailView(anime: entry.anime)` via `NavigationLink`.

### Details (`Features/Details/`)

- `struct AnimeDetailView: View { init(anime: Anime) }`. Reads env. On appear: loads fresh details (`await env.extensions.details(for: displayAnime)`; merge with library state), loads episodes:
  - stored = `env.library.episodes(for: currentAnime)`; if empty or after refreshing details, fetch from source `try await env.extensions.episodes(for: currentAnime)` and if the anime is in library (or will be) call `env.library.saveEpisodes(dtos, for: currentAnime)`; if not in library, map DTOs locally to `Episode` values for preview.
  - The primary display anime: `env.library.anime(id: initial.id) ?? initial`; after details refresh, if in library call `env.library.updateAnime(merged)`? Details should persist metadata via `addToLibrary`/DB upsert only if in library; use `env.library.updateAnime` after merging library flags into fresh details when in library (don't add automatically). Keep library flags from stored anime.
- Layout: parallax header (banner/cover blurred + gradient), cover with rounded corners, title, alternative titles, status/studio/year badges, action row: "Ajouter à la bibliothèque" / category menu + favorite heart + "Suivi" (opens `TrackingSheetView(anime:)` from Stream 6) + merge button (sheet `MergeAnimeView` if in library) + "Modifier" (edit sheet: title, description, genres comma separated, custom cover URL, MAL ID, AniList ID → `env.library.updateAnime`). Episode / Synopsis / Recommandations segments or scroll sections. Clickable genre `TagChip`s open `.sheet { NavigationStack { GlobalSearchView(initialQuery: genre) } }` (Stream 6 type). Synopsis with "Lire plus / moins". Dynamic art tint from `ArtworkThemeExtractor` (gated by `settings.dynamicThemeEnabled`) applied to header background/accent.
- Episodes section: sort toggle (asc/desc), filter menu (Tous, Non vus, Téléchargés, Remplis/filler), selection/edit mode with "Tout sélectionner", "Marquer comme vus / non vus" (calls `markAllEpisodesSeen` or per-episode `setEpisodeSeen`), "Télécharger la sélection" (batch: for each selected episode not downloaded, fetch sources via `env.extensions.videos(for:anime:)`, pick best via `DownloadManager.pickBestSource(from:preferredQuality:)`, call `env.downloads.enqueue(...)`; show progress/alert; skip if no source), and per-row: seen toggle (circle checkmark), thumbnail/number/title, progress bar, downloaded badge, filler badge, menu (marquer vu/non vu, télécharger with quality choice / supprimer le téléchargement via `env.downloads.remove(id:)`, marquer filler). Tapping a row: if downloaded → play local, else play via present `PlayerScreen` (`PlaybackRequest`) full-screen cover; mark selection? Single tap plays; use a small play button/row tap and a separate edit mode for selection. If anime isn't in library when playing, first add it? For progress tracking, episodes need to exist in DB. Ensure episodes are saved via `env.library.saveEpisodes` when episode list fetched (even if anime isn't in library). Player updates playback by episode id — LibraryStore handles missing anime gracefully. Good. When user starts playback from details for a non-library anime, keep it non-library (user can add explicitly). `playlist` = displayed episodes (all, sorted ascending) owned by their anime ids.
  - Merged secondaries: show episodes of merged sources too (with a small source label badge); the playlist passed to player contains all; tapping uses `env.library.anime(id: episode.animeId) ?? currentAnime`.
  - Local episode preview for non-library anime: ids computed the same way so playback works.
- Recommendations section: `await env.extensions.allRecommendations(for: currentAnime)` → horizontal scroll of cover cards; tapping a source recommendation pushes another `AnimeDetailView(anime:)`; tapping community recommendation opens `.sheet { NavigationStack { GlobalSearchView(initialQuery: title) } }`.
- Loading/error states with retry; refreshable.

## Stream 6 — Remaining UI (`Features/Browse/`, `Features/Search/`, `Features/Extensions/`, `Features/Feed/`, `Features/History/`, `Features/Stats/`, `Features/Downloads/`, `Features/Settings/`, `Features/Trackers/`, `Features/Backup/`)

Owns those folders. Uses Stream 5 design components listed above (`RemoteImage`, `GlassCard`, `.glassSurface`, `PillBadge`, `TagChip`, `SectionHeader`, `AppEmptyState`, `TachianimeBackground`, `Color(hex:)`), `PlayerScreen`, `AnimeDetailView(anime:)`, `AppEnvironment`, models.

Required entry points (exact names/signatures):

```swift
struct BrowseHomeView: View { init() }
struct ExtensionBrowseView: View { init(extensionId: String, initialMode: ExtensionBrowseMode = .popular) }
struct ExtensionStoreView: View { init() }
struct GlobalSearchView: View { init(initialQuery: String? = nil, initialGenre: String? = nil) }
struct FeedView: View { init() }
struct DownloadsView: View { init() }
struct HistoryView: View { init() }
struct StatisticsView: View { init() }
struct SettingsView: View { init() }
struct TrackerSettingsView: View { init() }
struct TrackingSheetView: View { init(anime: Anime) }
struct BackupView: View { init() }
```

- **BrowseHomeView** (tab "Explorer"): header search button/field that pushes `GlobalSearchView()`; installed extensions grid/list (cover icon/initials, name, lang, NSFW badge, enabled state, error if runtime invalid) → pushes `ExtensionBrowseView(extensionId:)`; toolbar buttons: "Extensions" (`ExtensionStoreView`) and "Dépôts" (inside store). Pull to refresh. If no extensions installed, show onboarding pointing to the store (bootstrap normally auto-installs the demo extensions). NSFW extensions hidden when `settings.nsfwHidden`.
- **ExtensionBrowseView**: source header with filters button (sheet with `env.extensions.filters(for:)` rendered as segmented pickers / text fields / toggles / tri-state menus; reset/apply) and search bar; segmented mode picker Populaires / Derniers ajouts (only if the extension supports latest; `filters` can't tell supportsLatest — just always show both; if `latest` throws, show error) / Recherche; infinite scroll pagination (`page += 1` while `hasNextPage`); grid of `Anime` cards (cover, title, badges) → `AnimeDetailView(anime:)`; "Enregistrer la recherche" button (sheet asking for a name → `env.extensions.saveSearch(name:extensionId:query:filters:)`) when a query or filters are active. Empty and error states with retry.
- **GlobalSearchView**: search bar; on submit runs `await env.extensions.globalSearch(query: query, filtersByExtension:)`; results as sections per extension (source name header, horizontal scroll or grid of cards → `AnimeDetailView(anime:)`); show per-extension error messages; initialQuery/initialGenre auto-run on appear; loading state; empty state. Optional filter by genre query prefix (if `initialGenre` and empty query, query = genre).
- **ExtensionStoreView**: sections: "Dépôts" (bundled demo repo read-only + added repos via URL; add repo sheet with URL text field → `env.extensions.addRepository(urlString:)`; refresh/remove context menu), and under each repository its available extensions with name, version, lang, summary, NSFW badge, and Install / Update / Installed state; "Installées" section with enabled toggle, uninstall (confirmation), update button; "Installer depuis une URL de script" option (uses `installScript(fromRemoteURL:)`). Error alerts from thrown errors.
- **FeedView** (tab "Feed"): sections from `await env.extensions.feedSections()`; each section shows title + extension name and a horizontal shelf of anime cards; pull to refresh; toolbar button to manage saved searches (list with delete via `env.extensions.deleteSavedSearch(id:)`, and link "Ajouter une recherche depuis une extension"). Each card → `AnimeDetailView(anime:)`. Last refreshed timestamp. Auto-refresh on appear if `settings.feedAutoRefresh`.
- **DownloadsView** (tab "Téléchargements"): storage header (total bytes used; count active/completed); filter picker (Tous, En cours, Terminés); list of `DownloadItem`s: cover placeholder/initials, anime title, episode label, quality/server, progress bar with percentage and bytes, status badge; buttons: pause/resume/cancel/retry/remove(confirm, deletes file); completed item tap plays local file via `PlayerScreen` (resolve `Anime` with `env.library.anime(id:)` fallback from item fields, `Episode` via `env.library.episode(id:)` fallback constructed with `url = item.id` suffix? Use stored episode if available; else construct `Episode(animeId: item.animeId, sourceId: item.sourceId, url: item.remoteURL, number: item.episodeNumber, title: item.episodeTitle)` — the player checks `env.downloads.localURL(for: episode)` by episode id, which matches `item.id == episodeId`). Swipe actions. Empty state explains downloading from an anime's episode list. React to `.tachianimeDownloadsDidChange` and observe `env.downloads.items`.
- **HistoryView**: list of `env.library.history` grouped by day (Aujourd'hui, Hier, date), each row: thumbnail, anime title, episode label, time, progress bar if partially watched, "Reprendre" tap → resolve anime (`env.library.anime(id:) ?? placeholder Anime(sourceId: entry.sourceId, url: entry.animeId, title: entry.animeTitle, thumbnail: entry.thumbnail)`) and episode (`env.library.episode(id: entry.episodeId)`; if nil, alert that the episode is no longer available / fallback using url parsed from id after first "|"), then present `PlayerScreen` with `.fullScreenCover(item:)`. Swipe delete → `env.library.deleteHistoryEntry(id:)`; toolbar "Effacer" (confirm) → `clearHistory()`. Link to `StatisticsView`.
- **StatisticsView**: cards for total watch time (formatted "X h Y min"), episodes watched, anime completed, anime in library, downloaded episodes; Swift Charts (`import Charts`): bar chart of genre breakdown (top 8), monthly activity (last 6 months, episodes and hours), score distribution. Uses `env.library.statistics` and `recomputeStatistics()` on appear. Empty state when no data.
- **SettingsView** (tab "Réglages"): `Form`/`List` grouped sections with navigation links:
  - Apparence: theme picker (Système/Clair/Sombre), accent palette (6 preset hex swatches: #6A5DF2, #FF5E7A, #F59E0B, #10B981, #3B82F6, #A855F7 → `settings.accentHex`), dynamic theme toggle, library layout & columns (2–4), badges toggle.
  - Lecture: auto-seen threshold slider (0.5...0.99 shown as %), resume toggle, AniSkip toggle, auto-skip intro/outro toggles, auto-play next, playback speed picker (0.25...3), aspect mode picker, gestures toggle, double-tap seek picker (5/10/15/30 s), preferred quality picker (auto/1080p/720p/480p/360p), keep screen on.
  - Contenu: masquer NSFW toggle, feed auto refresh.
  - Téléchargements: Wi-Fi uniquement, supprimer après visionnage.
  - Trackers: NavigationLink "Comptes et synchronisation" → `TrackerSettingsView()`; auto-sync toggle.
  - Données: NavigationLink "Sauvegardes" → `BackupView()`; NavigationLink "Historique" → `HistoryView()`; NavigationLink "Statistiques" → `StatisticsView()`.
  - À propos: app name Tachianime, version (read from `Bundle.main` or "1.0.0"), short description "Application native de streaming et de gestion d'animés. 100 % locale, sans serveur.", link to the project repository `https://github.com/Kix0u/Tachianime`, mention open-source dependencies (GRDB.swift, MPVKit, Nuke, SwiftSoup, ZIPFoundation) — no other app names.
  - Reset settings button (confirmation) → `settings.resetAll()`.
- **TrackerSettingsView**: for each `TrackerService` (AniList, MyAnimeList, Kitsu, Simkl, Shikimori): account status (logged in as username + logout button) or credential fields: Client ID, Client Secret (only when `needsClientSecret`), Redirect URI shown read-only with copy button (`service.redirectURI`), "Se connecter" button (calls `try await env.trackers.login(tracker:)`, shows error alert). Selector for `env.trackers.credentials(for:)` + `setCredentials`. Explanation: create an OAuth application with the provider, register the redirect URI, paste the client ID/secret here. "Synchroniser tout" button (`await env.trackers.syncAll()`) with progress indicator (`syncingTrackers`). Use `SecureField` for secrets. Handle `TrackerError` messages.
- **TrackingSheetView(anime:)**: presented as a sheet (wrapped in NavigationStack by the presenter or itself). Shows linked trackers (`env.trackers.links(for: anime.id)`) with status picker, score stepper/slider (max from service), progress stepper, dates, "Synchroniser" and "Détacher" buttons; and an "Ajouter un tracker" section: choose authenticated tracker → search remote by anime title (`env.trackers.searchRemote`), list results (cover, title, episodes, format) → tap "Lier" (`env.trackers.link(anime:tracker:remote:)`). Show errors. Reflect changes immediately (`@Published links` in TrackerManager).
- **BackupView**: "Exporter" section: buttons "Exporter en JSON" / "Exporter en ZIP" → generates file via `env.backup.exportBackup(format:)` and presents `ShareLink(item: url)` (or UIActivityViewController sheet wrapper; ShareLink is simpler and native — requirement mentions UIActivityViewController compatibility; use a small `ActivityView` UIViewControllerRepresentable wrapping UIActivityViewController for full compatibility) + "Enregistrer dans iCloud Drive" (`exportBackupToICloud`) when available (handle `BackupError.iCloudUnavailable` with explanation that Files/iCloud Drive export via share sheet works without entitlement). "Importer" section: button "Choisir un fichier" → `.fileImporter(allowedContentTypes: [.json, .zip])` → security-scoped access → `env.backup.importBackup(from:)` → confirmation dialog (replace vs merge? importBackup handles replace; show summary alert) and then `await env.reloadAll()`. "Sauvegardes iCloud" section: list `env.backup.iCloudBackups` (date, size) with Restore / Delete. Info footer: backups include library, categories, episodes, history, extensions, repositories, saved searches, tracker links and settings; tokens are never exported.
- Design polish: consistent section styling, empty states, `NavigationTitle`, toolbars, alerts, sheets, confirmation dialogs, progress views, pull-to-refresh, `ContentUnavailableView` usage.

## Stream 7 — Trackers, downloads, backups services (`Core/Services/Trackers/`, `Core/Services/Downloads/`, `Core/Services/Backup/`)

Owns those folders.

### `TrackerManager` (`Core/Services/Trackers/TrackerManager.swift`, plus one client per service)

```swift
struct TrackerCredentials: Codable, Hashable, Sendable { var clientId: String; var clientSecret: String? }

@MainActor
final class TrackerManager: ObservableObject {
    @Published private(set) var accounts: [TrackerService: TrackerAccount] = [:]
    @Published private(set) var links: [TrackerLink] = []
    @Published private(set) var syncingTrackers: Set<TrackerService> = []
    @Published var lastError: String?

    let database: AppDatabase
    let settings: AppSettings

    init(database: AppDatabase, settings: AppSettings)

    func load()                                                  // loads accounts (keychain) + links (DB)
    func isAuthenticated(_ tracker: TrackerService) -> Bool
    func account(for tracker: TrackerService) -> TrackerAccount?
    func credentials(for tracker: TrackerService) -> TrackerCredentials
    func setCredentials(_ credentials: TrackerCredentials, for tracker: TrackerService)
    func login(tracker: TrackerService) async throws -> TrackerAccount
    func logout(tracker: TrackerService)

    func links(for animeId: String) -> [TrackerLink]
    func isTracked(animeId: String) -> Bool
    func searchRemote(tracker: TrackerService, query: String) async throws -> [RemoteTrackerResult]
    func link(anime: Anime, tracker: TrackerService, remote: RemoteTrackerResult) async throws -> TrackerLink
    func unlink(animeId: String, tracker: TrackerService) throws
    func updateLink(_ link: TrackerLink, push: Bool = true) async throws     // saves locally, then pushes to remote when push == true and authenticated
    func syncEpisodeSeen(anime: Anime, episodeNumber: Double) async          // bumps progress to max(progress, episodeNumber) on every enabled link of anime, pushes
    func sync(link: TrackerLink) async throws
    func pull(link: TrackerLink) async throws -> TrackerLink
    func syncAll() async
    func refreshLinks()
}
```

- **OAuth2 via `ASWebAuthenticationSession`** with `callbackURLScheme: "tachianime"` and redirect URI from `TrackerService.redirectURI`. Credentials are required before login (`TrackerError.missingClientID` / `.missingClientSecret`). Store client IDs in UserDefaults (prefix `tachianime.tracker.credentials.`), secrets and tokens in Keychain (`kSecClassGenericPassword`, service `app.tachianime.trackers`). Accounts persist as JSON in Keychain. Never log tokens. No tokens in backups.
- Endpoints (verify against official docs while implementing):
  - **AniList**: implicit grant `https://anilist.co/api/v2/oauth/authorize?client_id=...&response_type=token` (token in callback fragment `access_token`); GraphQL `https://graphql.anilist.co` with `Authorization: Bearer`; Viewer query for username/avatar/id; search `Page(media: {search, type: ANIME})`; SaveMediaListEntry mutation (`mediaId`, `status` mapping CURRENT/PLANNING/COMPLETED/DROPPED/PAUSED/REPEATING, `progress`, `score` 0–100, `startDate`/`completionDate` `{year, month, day}`); read `Media(id).mediaListEntry`.
  - **MyAnimeList**: OAuth2 authorization code + PKCE (`https://myanimelist.net/v1/oauth2/authorize`, token `https://myanimelist.net/v1/oauth2/token`), scopes none needed; API `https://api.myanimelist.net/v2` (search `GET /anime?q=&limit=10&fields=id,title,main_picture,num_episodes,start_date,media_type`; list update `PATCH /anime/{id}/my_list_status` form `status, score, num_watched_episodes, start_date, finish_date`; get `GET /anime/{id}?fields=my_list_status`); user `GET /users/@me`; refresh token support. Include `X-MAL-CLIENT-ID` only where needed (user token requests use Bearer).
  - **Kitsu**: OAuth2 authorization code `https://kitsu.app/oauth/authorize` + token `https://kitsu.app/oauth/token` (client_id, client_secret, redirect_uri, code, grant_type); API `https://kitsu.app/api/edge` JSON:API; user `GET /users?filter[self]=true`; search `GET /anime?filter[text]=...&page[limit]=10`; library entries `GET /library-entries?filter[userId]=...&filter[kind]=anime&filter[animeId]=...&include=anime`; create/update `POST/PATCH /library-entries` with `status` (`current`, `planned`, `completed`, `dropped`, `on_hold`), `progress`, `ratingTwenty` (score 0–100 → ratingTwenty = score/5, 0–20), `startedAt`/`finishedAt`; headers `Accept: application/vnd.api+json`, `Content-Type: application/vnd.api+json`. Pause/skip gracefully with `TrackerError.api` when endpoints require a backend; if the API refuses public-client auth, surface the API error message honestly.
  - **Simkl**: OAuth2 PKCE S256, authorize `https://simkl.com/oauth2/authorize` (`response_type=code`, `client_id`, `redirect_uri`, `scope=media:read media:write`? verify, `state`, `code_challenge`, `code_challenge_method=S256`), token `POST https://api.simkl.com/oauth2/token` (form `grant_type=authorization_code`, `code`, `redirect_uri`, `client_id`, `code_verifier`), headers `simkl-api-key: <clientId>`? verify; API `https://api.simkl.com`: search `GET /search/anime?q=&client_id=&extended=full` (or v2 endpoints), add to list `POST /sync/history` with `{ videos: [{ id: malId, watched_at }] }` / `POST /sync/add-to-list` with `{ anime: [{ ids: { simkl: remoteId, mal: malId } }] }`; statuses via `/sync/all-items/anime`; map statuses (watching/completed/hold/dropped/plantowatch). If API shape differs, implement best-effort against current docs and return clear errors.
  - **Shikimori**: OAuth2 authorization code + PKCE S256 (`https://shikimori.io/oauth/authorize`, token `https://shikimori.io/oauth/token` form `grant_type=authorization_code, client_id, code, redirect_uri, code_verifier`), User-Agent required; API base `https://shikimori.io/api`; whoami `GET /users/whoami`; search `GET /animes?search=...&limit=10`; rates `GET /v2/user_rates?user_id=&target_type=Anime&target_id=` and create/update `POST /v2/user_rates` / `PATCH /v2/user_rates/{id}` with `user_rate: { user_id, target_id, target_type: "Anime", score: 0..10, status: "watching|planned|completed|on_hold|dropped|rewatching", episodes }`.
- Token refresh: implement where refresh tokens are returned (`refresh_token` grant); auto-refresh once on 401 when possible, otherwise throw `TrackerError.notAuthenticated`.
- `link`: creates `TrackerLink` with `status = .current`, `totalEpisodes` from remote, progress = seen episode count (if in library) else 0, `startDate` = today when progress > 0, saves. `searchRemote` maps provider results to `RemoteTrackerResult`.
- `syncEpisodeSeen`: for each link of `anime.id` (and also links of the primary anime if `anime.mergedInto != nil`, and links of any anime merged into it) with `enabled`, set progress = max(progress, Int(episodeNumber.rounded())) and if total episodes known and progress >= total → status `.completed`, finishDate = now; then push via `sync(link:)` (catch errors into `lastError`, don't throw). If `settings.autoSyncTrackers == false`, still update local link progress without network? Contract: LibraryStore only calls when autoSyncTrackers; but syncEpisodeSeen should always update locally. `syncAll`: for each enabled link, `try? await sync(link:)`; sets `syncingTrackers`.
- `updateLink`: save locally; if push && authenticated → push to remote then update `lastSyncedAt`, save again. `pull`: fetch remote list entry and merge into local link. `sync`: push local values (status, score, progress, startDate, finishDate) and set `lastSyncedAt`.
- All network calls async with 20 s timeout, JSON tolerant decoding, explicit French `TrackerError` messages. Thread safety: `@MainActor` methods; network via URLSession async. Network calls should not block UI.

### `DownloadManager` (`Core/Services/Downloads/...`)

```swift
@MainActor
final class DownloadManager: NSObject, ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    @Published var lastError: String?

    let database: AppDatabase
    let settings: AppSettings

    init(database: AppDatabase, settings: AppSettings)

    func load()                                                    // load items from DB; mark orphaned .downloading as paused; resume queued? start queued items after a short delay
    var activeCount: Int { get }
    var totalStorageBytes: Int64 { get }
    static func pickBestSource(from sources: [VideoSource], preferredQuality: String) -> VideoSource?

    @discardableResult func enqueue(anime: Anime, episode: Episode, source: VideoSource) -> DownloadItem?
    @discardableResult func enqueue(anime: Anime, episode: Episode, sources: [VideoSource]) -> DownloadItem?
    func pause(id: String)
    func resume(id: String)
    func cancel(id: String)
    func retry(id: String)
    func remove(id: String, deleteFile: Bool = true)
    func setWatched(id: String)
    func localURL(for episode: Episode) -> URL?
    func downloadItem(for episodeId: String) -> DownloadItem?

    static func storageDirectory() -> URL                       // Application Support/Tachianime/Downloads
}
```

- Directory layout: `Downloads/<sanitized episode id hash>/` containing `video.<ext>` (or HLS: `index.m3u8` + `seg_00001.ts` ... + `key_0.key`), `subtitles/<lang>.<ext>`, and `metadata.json` (`DownloadItem`). `localPath` points to the playable file (`video.mp4` / `index.m3u8`). Store `localPath` in DB item. Use a stable filesystem-safe folder name from a SHA-256 hash of `episode.id` (CryptoKit).
- `enqueue`: if an item for the same episodeId is completed/downloading, return nil; reuse existing paused item by resetting; create `DownloadItem` with status `.queued`, save to DB, update `items`, post `.tachianimeDownloadsDidChange`, call `env`? It has no env; LibraryStore must be informed about downloaded flag: DownloadManager updates the `episode.downloaded` flag in the DB directly (`database.fetchEpisode(id:)` → set downloaded, save) and posts `.tachianimeLibraryDidChange`. Wait — `enqueue(anime:episode:source:)` should not mark downloaded until completion. On completion mark `downloaded = true` and update `localPath`? Episode has no localPath field; Player/UI uses DownloadManager.localURL. Good.
- **Direct files (MP4/MKV/WebM/MOV)**: background `URLSession` with a background configuration (`URLSessionConfiguration.background(withIdentifier: "app.tachianime.downloads")`, `sessionSendsLaunchEvents = true`, `isDiscretionary = false`, `httpMaximumConnectionsPerHost = 3`) and a delegate (`URLSessionDownloadDelegate`) — implement pause (`cancel(byProducingResumeData:)` and store resumeData in memory/file) and resume (`downloadTask(withResumeData:)`), progress via `urlSession(_:downloadTask:didWriteData:...)`, completion moves temp file to final destination, then update item `.completed`. Support custom `headers` (`Referer`, `User-Agent`, `Cookie`, ...). Use `URLSessionConfiguration.background` only when the app has background modes; it is declared in Info.plist. Note: delegate callbacks arrive on a background queue; hop to `@MainActor` via `Task { @MainActor in ... }`. For custom headers on resume data, resume data preserves them from original request (fine).
- **HLS (`.m3u8`)**: implement `HLSDownloader` (actor or class) that: fetches the playlist with headers; if master playlist (`#EXT-X-STREAM-INF`), picks highest `BANDWIDTH` variant (resolving relative URIs); parses media playlist lines (`#EXTINF`, segment URIs, `#EXT-X-KEY` METHOD=AES-128 + URI + IV, `#EXT-X-MAP` URI, `#EXT-X-BYTERANGE` optional — handle basic non-byterange VOD; if unsupported features appear, fail with a clear message); downloads encryption keys, init map and all segments sequentially (or limited concurrency 3, preserving order), decrypting AES-128-CBC segments with CommonCrypto? (CryptoKit has no AES-CBC; use `CCCrypt` via `import CommonCrypto`) and PKCS7 padding removal; writes segments locally (`seg_00000.ts` / `.m4s`) and a local `index.m3u8` with relative URIs and rewritten `#EXT-X-KEY` removed (decrypted segments); progress = completed segments / total; pause/cancel support with a task flag (`Task` cancellation + check between segments); on completion `localPath = index.m3u8`. Use `URLSession` data tasks (foreground/async) with headers. Segments should support resume: skip already downloaded files on resume.
- Subtitles: download each `VideoSubtitle` into `subtitles/` with a safe name; keep them in the item (`subtitles` field could keep remote URLs; add local rewritten paths? On playback of local file with external subtitles: Player's local source uses `DownloadItem.subtitles` remote URLs downloaded by AVPlayer/MPV? Better: DownloadManager downloads subtitle files and rewrites local file URLs in the completed item's `subtitles`; but item.subtitles is stored in DB with remote URLs. On completion, update `item.subtitles` entries to local file URLs using `URL(fileURLWithPath:).absoluteString` while keeping `lang`/`label`/`format`. Player picks up local subtitles. For AVPlayer, local `.srt` converted to vtt; for MPV loaded directly.)
- Queue: max 2 concurrent downloads; pending `.queued` items start when a slot frees; respect `settings.downloadsWiFiOnly` via `NWPathMonitor`? Use `Network` framework (`import Network`) to check `nw_path_monitor` / `NWPathMonitor().currentPath.isExpensive`/`usesInterfaceType(.wifi)`; if WiFi-only and not on WiFi, pause new downloads with `errorMessage = "En attente d'une connexion Wi-Fi"`, keep queued; observe path updates to resume. Keep simple but real.
- `cancel`/`remove`: cancel tasks, delete folder/files, remove DB row (or mark cancelled; `cancel` sets status `.cancelled`, keeps row; `remove` deletes row + files). `pause`: cancels task with resume data or sets pause flag for HLS; status `.paused`. `resume`: paused → queued then pump. `retry`: failed/cancelled → queued (reset progress for failed? For direct tasks, restart; HLS resumes by skipping existing segments). `setWatched(id:)`: mark item.watched true, save; if `settings.autoRemoveDownloadedAfterWatching`, call `remove(id:deleteFile:true)`.
- On completion/failure update `items` (sorted: active first then newest), save to DB, post `.tachianimeDownloadsDidChange`, update episode downloaded flag via DB, post `.tachianimeLibraryDidChange`. `totalStorageBytes`: sum of `totalBytes`? Better compute folder sizes (disk usage) over completed items; keep simple: sum sizes of files in storage directory.
- `pickBestSource(from:preferredQuality:)`: filter valid URLs, prefer sources matching preferred quality (case-insensitive contains e.g. "1080"), then quality ranking 2160>1440>1080>720>480>360>unknown; "auto" picks highest ranked; avoid HLS when a direct file with equal quality exists? Actually HLS works too. Prefer direct MP4 for downloads only when quality equal? HLS downloader is implemented so either is fine; prefer direct file slightly for reliability, then HLS. Return nil on empty.

### `BackupService` (`Core/Services/Backup/...`)

```swift
enum BackupFormat: String, CaseIterable, Identifiable, Sendable { case json, zip; var id: String { rawValue }; var title: String; var fileExtension: String }

@MainActor
final class BackupService: ObservableObject {
    @Published private(set) var isBusy = false
    @Published var lastError: String?
    @Published private(set) var iCloudBackups: [BackupFile] = []

    let database: AppDatabase
    let settings: AppSettings
    let extensions: ExtensionManager
    let trackers: TrackerManager
    let library: LibraryStore
    let downloads: DownloadManager

    init(database: AppDatabase, settings: AppSettings, extensions: ExtensionManager, trackers: TrackerManager, library: LibraryStore, downloads: DownloadManager)

    func exportBackup(format: BackupFormat = .json) throws -> URL
    func exportBackupToICloud(format: BackupFormat = .json) throws -> URL
    func importBackup(from url: URL) throws -> BackupImportSummary
    func listICloudBackups() -> [BackupFile]
    func refreshICloudBackups()
    func deleteICloudBackup(_ file: BackupFile) throws
}
```

- `exportBackup`: payload = `try database.snapshotForBackup()`, then `payload.settings = settings.allValues()`, `createdAt = now`, app version from `Bundle.main` fallback "1.0.0". JSON file named `Tachianime-YYYYMMDD-HHmmss.tachibackup.json` written to `FileManager.default.temporaryDirectory.appendingPathComponent("TachianimeBackups", isDirectory: true)`. ZIP: archive `backup.json` + `extensions/<id>.js` (extension code) + `manifest.json` (formatVersion, createdAt, appVersion, counts) using `ZIPFoundation`'s `Archive(url:accessMode:.create)` + `addEntry(with:type:uncompressedSize:provider:)` (or temp directory + `FileManager.zipItem`). Filename `Tachianime-YYYYMMDD-HHmmss.tachibackup.zip`. Use ISO8601 date encoding (`JSONEncoder.dateEncodingStrategy = .iso8601`) for `backup.json`; decoder `.iso8601` on import. Note `BackupPayload` decode uses flexibleDate for createdAt but remaining Date fields use decoder strategy — use `.iso8601` consistently.
- `importBackup`: handle `.json` (payload at top level, or inside ZIP found in `backup.json`), and `.zip` via `ZIPFoundation.Archive(url:accessMode:.read)` extracting `backup.json` safely into temp; validate formatVersion <= current; parse payload; call `try database.restore(payload: payload, replaceExisting: true)`; apply `settings.replaceAll(payload.settings)` if non-empty; reload `trackers.load()`, `extensions.reload()`, `library.reload()`, `downloads.load()`, and post notifications. Return summary. Reject files > 100 MB. Clean temp files.
- iCloud Drive: use `FileManager.default.url(forUbiquityContainerIdentifier: nil)` → `Documents/Tachianime/Backups` when available (works only when iCloud entitlement is present/signed; catch and throw `BackupError.iCloudUnavailable` with clear message otherwise). `exportBackupToICloud` copies exported file there and refreshes list; `listICloudBackups` lists JSON/ZIP backups with metadata; `deleteICloudBackup`. Never fail the whole app if iCloud is absent.
- Threading: file IO may use `Task.detached` but API is synchronous throwing for simplicity; keep sizes small. `isBusy` toggled around operations. Errors mapped to `BackupError`.
- Do not include tracker tokens, download files, or extension preferences in backups. Tracker links are included.

---

## Cross-stream wiring summary

- `AppEnvironment` constructs: `ExtensionManager(database:settings:)`, `TrackerManager(database:settings:)`, `LibraryStore(database:settings:trackers:extensions:)`, `DownloadManager(database:settings:)`, `BackupService(database:settings:extensions:trackers:library:downloads:)`.
- Library → Details → Player: `PlaybackRequest` + `.fullScreenCover(item:) { PlayerScreen(anime:episode:playlist:) }`.
- Stream 6 views pushed from Stream 5: `HistoryView()`, `StatisticsView()`, `GlobalSearchView(initialQuery:)`, `TrackingSheetView(anime:)`; pushed from Stream 6: `AnimeDetailView(anime:)`, `PlayerScreen(anime:episode:playlist:)`.
- Root tabs from Stream 5 reference Stream 6: `BrowseHomeView()`, `FeedView()`, `DownloadsView()`, `SettingsView()`.
