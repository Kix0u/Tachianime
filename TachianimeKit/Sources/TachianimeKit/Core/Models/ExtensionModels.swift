import Foundation

// MARK: - Extension kinds and shared value types

enum ExtensionKind: String, Codable, Hashable, Sendable {
    case javascript
    case dalvikAPK = "apk"
}

struct RepositorySource: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var lang: String?
    var baseUrl: String?
    var versionId: Int?

    init(id: String = "", name: String = "", lang: String? = nil, baseUrl: String? = nil, versionId: Int? = nil) {
        self.id = id
        self.name = name
        self.lang = lang
        self.baseUrl = baseUrl
        self.versionId = versionId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = container.flexibleString(.id) ?? ""
        id = rawId
        name = ExtensionNaming.sanitizeDisplayName(container.flexibleString(.name) ?? rawId)
        lang = container.flexibleString(.lang)
        baseUrl = container.flexibleString(.baseUrl)
        versionId = container.flexibleInt(.versionId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(lang, forKey: .lang)
        try container.encodeIfPresent(baseUrl, forKey: .baseUrl)
        try container.encodeIfPresent(versionId, forKey: .versionId)
    }

    private enum CodingKeys: String, CodingKey { case id, name, lang, baseUrl, versionId }
}

enum ExtensionPreferenceKind: String, Codable, Hashable, Sendable {
    case text
    case secureText
    case toggle
    case list
    case multiSelect
    case info
}

struct ExtensionPreferenceOption: Codable, Hashable, Sendable, Identifiable {
    var value: String
    var label: String

    var id: String { value }

    init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

struct ExtensionPreferenceField: Codable, Hashable, Sendable, Identifiable {
    var key: String
    var title: String
    var summary: String?
    var kind: ExtensionPreferenceKind
    var defaultValue: String?
    var options: [ExtensionPreferenceOption]
    /// Optional category title declared by `PreferenceCategory` / `PreferenceScreen` groups.
    var section: String?

    var id: String { key }

    init(
        key: String,
        title: String,
        summary: String? = nil,
        kind: ExtensionPreferenceKind = .text,
        defaultValue: String? = nil,
        options: [ExtensionPreferenceOption] = [],
        section: String? = nil
    ) {
        self.key = key
        self.title = title
        self.summary = summary
        self.kind = kind
        self.defaultValue = defaultValue
        self.options = options
        self.section = section
    }
}

// MARK: - Installed extensions and repositories

struct InstalledExtension: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var version: String
    var lang: String
    var nsfw: Bool
    var icon: String?
    var summary: String?
    var scriptURL: String?
    var repositoryURL: String?
    var code: String
    var installedAt: Date
    var enabled: Bool
    var sha256: String?
    var kind: ExtensionKind
    var packageName: String?
    var apkPath: String?
    var versionCode: Int?
    var sources: [RepositorySource]

    init(
        id: String,
        name: String,
        version: String = "1.0.0",
        lang: String = "fr",
        nsfw: Bool = false,
        icon: String? = nil,
        summary: String? = nil,
        scriptURL: String? = nil,
        repositoryURL: String? = nil,
        code: String,
        installedAt: Date = Date(),
        enabled: Bool = true,
        sha256: String? = nil,
        kind: ExtensionKind = .dalvikAPK,
        packageName: String? = nil,
        apkPath: String? = nil,
        versionCode: Int? = nil,
        sources: [RepositorySource] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.lang = lang
        self.nsfw = nsfw
        self.icon = icon
        self.summary = summary
        self.scriptURL = scriptURL
        self.repositoryURL = repositoryURL
        self.code = code
        self.installedAt = installedAt
        self.enabled = enabled
        self.sha256 = sha256
        self.kind = kind
        self.packageName = packageName
        self.apkPath = apkPath
        self.versionCode = versionCode
        self.sources = sources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.flexibleString(.id) ?? ""
        name = container.flexibleString(.name) ?? id
        version = container.flexibleString(.version) ?? "1.0.0"
        lang = container.flexibleString(.lang) ?? "fr"
        nsfw = container.flexibleBool(.nsfw) ?? false
        icon = container.flexibleString(.icon)
        summary = container.flexibleString(.summary)
        scriptURL = container.flexibleString(.scriptURL)
        repositoryURL = container.flexibleString(.repositoryURL)
        code = (try? container.decodeIfPresent(String.self, forKey: .code)) ?? ""
        if let date = try? container.decodeIfPresent(Date.self, forKey: .installedAt) {
            installedAt = date
        } else if let parsed = container.flexibleDate(.installedAt) {
            installedAt = parsed
        } else {
            installedAt = Date()
        }
        enabled = container.flexibleBool(.enabled) ?? true
        sha256 = container.flexibleString(.sha256)
        kind = (try? container.decodeIfPresent(ExtensionKind.self, forKey: .kind)) ?? .dalvikAPK
        packageName = container.flexibleString(.packageName)
        apkPath = container.flexibleString(.apkPath)
        versionCode = container.flexibleInt(.versionCode)
        sources = (try? container.decodeIfPresent([RepositorySource].self, forKey: .sources)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(version, forKey: .version)
        try container.encode(lang, forKey: .lang)
        try container.encode(nsfw, forKey: .nsfw)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encodeIfPresent(scriptURL, forKey: .scriptURL)
        try container.encodeIfPresent(repositoryURL, forKey: .repositoryURL)
        try container.encode(code, forKey: .code)
        try container.encode(installedAt, forKey: .installedAt)
        try container.encode(enabled, forKey: .enabled)
        try container.encodeIfPresent(sha256, forKey: .sha256)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(packageName, forKey: .packageName)
        try container.encodeIfPresent(apkPath, forKey: .apkPath)
        try container.encodeIfPresent(versionCode, forKey: .versionCode)
        try container.encode(sources, forKey: .sources)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, lang, nsfw, icon, summary, scriptURL, repositoryURL, code
        case installedAt, enabled, sha256, kind, packageName, apkPath, versionCode, sources
    }

    var isDalvik: Bool { kind == .dalvikAPK }
}

struct RepositoryRecord: Identifiable, Codable, Hashable, Sendable {
    var url: String
    var name: String
    var isBundled: Bool
    var addedAt: Date
    var lastRefreshedAt: Date?
    var extensionCount: Int

    var id: String { url }

    init(
        url: String,
        name: String,
        isBundled: Bool = false,
        addedAt: Date = Date(),
        lastRefreshedAt: Date? = nil,
        extensionCount: Int = 0
    ) {
        self.url = url
        self.name = name
        self.isBundled = isBundled
        self.addedAt = addedAt
        self.lastRefreshedAt = lastRefreshedAt
        self.extensionCount = extensionCount
    }
}

/// An installed extension for which one of the user's repositories lists a newer build.
struct ExtensionUpdate: Identifiable, Hashable, Sendable {
    var installed: InstalledExtension
    var candidate: RepositoryExtension
    var repositoryURL: String

    var id: String { installed.id }
}

struct RepositoryIndex: Codable, Hashable, Sendable {
    var name: String?
    var version: Int?
    var extensions: [RepositoryExtension]

    init(name: String? = nil, version: Int? = nil, extensions: [RepositoryExtension] = []) {
        self.name = name
        self.version = version
        self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        if let array = try? decoder.singleValueContainer().decode([RepositoryExtension].self) {
            name = nil
            version = nil
            extensions = array
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.flexibleString(.name)
        version = container.flexibleInt(.version)
        extensions = (try? container.decodeIfPresent([RepositoryExtension].self, forKey: .extensions)) ?? []
    }

    private enum CodingKeys: String, CodingKey { case name, version, extensions }
}

struct RepositoryExtension: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var version: String
    var lang: String
    var nsfw: Bool
    var icon: String?
    var summary: String?
    var script: String
    var sha256: String?
    var kind: ExtensionKind
    var packageName: String?
    var apk: String?
    var versionCode: Int?
    var sources: [RepositorySource]

    init(
        id: String,
        name: String,
        version: String = "1.0.0",
        lang: String = "fr",
        nsfw: Bool = false,
        icon: String? = nil,
        summary: String? = nil,
        script: String = "",
        sha256: String? = nil,
        kind: ExtensionKind = .dalvikAPK,
        packageName: String? = nil,
        apk: String? = nil,
        versionCode: Int? = nil,
        sources: [RepositorySource] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.lang = lang
        self.nsfw = nsfw
        self.icon = icon
        self.summary = summary
        self.script = script
        self.sha256 = sha256
        self.kind = kind
        self.packageName = packageName
        self.apk = apk
        self.versionCode = versionCode
        self.sources = sources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPkg = container.flexibleNonEmptyString(.pkg)
        let rawApk = container.flexibleNonEmptyString(.apk) ?? container.flexibleNonEmptyString(.apkUrl)
        let rawId = container.flexibleNonEmptyString(.id) ?? rawPkg ?? ""
        let isAPK = rawApk != nil || rawPkg != nil
        let parsedSources = (try? container.decodeIfPresent([RepositorySource].self, forKey: .sources)) ?? []
        let firstSource = parsedSources.first(where: { !$0.name.isEmpty })
        id = rawId
        packageName = rawPkg ?? rawId
        let declaredName = container.flexibleNonEmptyString(.name) ?? firstSource?.name
        name = ExtensionNaming.sanitizeDisplayName(declaredName ?? rawId)
        version = container.flexibleString(.version) ?? "1.0.0"
        kind = isAPK ? .dalvikAPK : .javascript
        let declaredLang = container.flexibleNonEmptyString(.lang) ?? firstSource?.lang
        lang = declaredLang ?? (isAPK ? "all" : "fr")
        nsfw = container.flexibleBool(.nsfw) ?? false
        icon = container.flexibleNonEmptyString(.icon) ?? container.flexibleNonEmptyString(.iconUrl)
        summary = container.flexibleString(.summary) ?? container.flexibleString(.description)
        script = container.flexibleString(.script) ?? container.flexibleString(.scriptURL) ?? ""
        sha256 = container.flexibleNonEmptyString(.sha256)
        apk = rawApk
        versionCode = container.flexibleInt(.code) ?? container.flexibleInt(.versionCode)
        sources = parsedSources
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(version, forKey: .version)
        try container.encode(lang, forKey: .lang)
        try container.encode(nsfw, forKey: .nsfw)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encode(script, forKey: .script)
        try container.encodeIfPresent(sha256, forKey: .sha256)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(packageName, forKey: .packageName)
        try container.encodeIfPresent(apk, forKey: .apk)
        try container.encodeIfPresent(versionCode, forKey: .versionCode)
        try container.encode(sources, forKey: .sources)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, lang, nsfw, icon, iconUrl, summary, description, script, scriptURL, sha256
        case pkg, apk, apkUrl, code, versionCode, sources, kind, packageName
    }

    var isDalvik: Bool { kind == .dalvikAPK }
}

// MARK: - Source filters

enum FilterType: String, Codable, Sendable {
    case select
    case multiSelect = "multi-select"
    case sort
    case text
    case checkbox
    case triState = "tri-state"
    case header
    case separator
    case group

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.lowercased() ?? "select"
        switch raw {
        case "text", "string", "input": self = .text
        case "checkbox", "check", "boolean", "bool": self = .checkbox
        case "tri-state", "tristate", "tri_state", "tristatecheckbox": self = .triState
        case "multi-select", "multiselect", "multi_select", "multiselectlistpreference": self = .multiSelect
        case "sort": self = .sort
        case "header": self = .header
        case "separator", "divider": self = .separator
        case "group": self = .group
        default: self = .select
        }
    }
}

struct FilterOption: Codable, Hashable, Sendable, Identifiable {
    var value: String
    var label: String

    var id: String { value }

    init(value: String, label: String) {
        self.value = value
        self.label = label
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = container.flexibleString(.value) ?? container.flexibleString(.label) ?? ""
        label = container.flexibleString(.label) ?? container.flexibleString(.value) ?? ""
    }

    private enum CodingKeys: String, CodingKey { case value, label }
}

struct FilterDefinition: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var type: FilterType
    var options: [FilterOption]
    var defaultValue: String?
    var placeholder: String?

    init(
        id: String,
        name: String,
        type: FilterType = .select,
        options: [FilterOption] = [],
        defaultValue: String? = nil,
        placeholder: String? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.options = options
        self.defaultValue = defaultValue
        self.placeholder = placeholder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.flexibleString(.id) ?? UUID().uuidString
        name = container.flexibleString(.name) ?? container.flexibleString(.label) ?? id
        type = (try? container.decodeIfPresent(FilterType.self, forKey: .type)) ?? .select
        options = (try? container.decodeIfPresent([FilterOption].self, forKey: .options)) ?? []
        defaultValue = container.flexibleString(.defaultValue) ?? container.flexibleString(.defaultKey)
        placeholder = container.flexibleString(.placeholder)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(type, forKey: .type)
        try container.encode(options, forKey: .options)
        try container.encodeIfPresent(defaultValue, forKey: .defaultValue)
        try container.encodeIfPresent(placeholder, forKey: .placeholder)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, label, type, options, defaultValue, placeholder
        case defaultKey = "default"
    }
}

// MARK: - Extension data transfer objects

struct AnimeDTO: Codable, Hashable, Sendable {
    var url: String
    var title: String
    var thumbnail: String?
    var banner: String?
    var description: String?
    var genres: [String]
    var status: AnimeStatus
    var studio: String?
    var year: Int?
    var alternativeTitles: [String]
    var malId: Int?
    var anilistId: Int?

    init(
        url: String,
        title: String,
        thumbnail: String? = nil,
        banner: String? = nil,
        description: String? = nil,
        genres: [String] = [],
        status: AnimeStatus = .unknown,
        studio: String? = nil,
        year: Int? = nil,
        alternativeTitles: [String] = [],
        malId: Int? = nil,
        anilistId: Int? = nil
    ) {
        self.url = url
        self.title = title
        self.thumbnail = thumbnail
        self.banner = banner
        self.description = description
        self.genres = genres
        self.status = status
        self.studio = studio
        self.year = year
        self.alternativeTitles = alternativeTitles
        self.malId = malId
        self.anilistId = anilistId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = container.flexibleNonEmptyString(.url) ?? container.flexibleNonEmptyString(.id) ?? ""
        title = container.flexibleNonEmptyString(.title) ?? container.flexibleNonEmptyString(.name) ?? "Sans titre"
        thumbnail = container.flexibleNonEmptyString(.thumbnail) ?? container.flexibleNonEmptyString(.thumbnailURL) ?? container.flexibleString(.thumbnailUrl) ?? container.flexibleString(.cover) ?? container.flexibleString(.image)
        banner = container.flexibleNonEmptyString(.banner) ?? container.flexibleString(.bannerURL) ?? container.flexibleString(.bannerUrl)
        description = container.flexibleString(.description) ?? container.flexibleString(.synopsis)
        genres = container.flexibleStringArray(.genres) ?? []
        status = AnimeStatus.parse(container.flexibleString(.status))
        studio = container.flexibleString(.studio)
        year = container.flexibleInt(.year)
        alternativeTitles = container.flexibleStringArray(.alternativeTitles) ?? container.flexibleStringArray(.altTitles) ?? []
        malId = container.flexibleInt(.malId)
        anilistId = container.flexibleInt(.anilistId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try container.encodeIfPresent(banner, forKey: .banner)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encode(genres, forKey: .genres)
        try container.encode(status.rawValue, forKey: .status)
        try container.encodeIfPresent(studio, forKey: .studio)
        try container.encodeIfPresent(year, forKey: .year)
        try container.encode(alternativeTitles, forKey: .alternativeTitles)
        try container.encodeIfPresent(malId, forKey: .malId)
        try container.encodeIfPresent(anilistId, forKey: .anilistId)
    }

    private enum CodingKeys: String, CodingKey {
        case url, id, title, name, thumbnail, thumbnailURL, thumbnailUrl, cover, image, banner, bannerURL, bannerUrl
        case description, synopsis, genres, status, studio, year, alternativeTitles, altTitles, malId, anilistId
    }
}

struct EpisodeDTO: Codable, Hashable, Sendable {
    var url: String
    var number: Double?
    var title: String?
    var scanlator: String?
    var dateUpload: String?
    var thumbnail: String?
    var filler: Bool?

    init(
        url: String,
        number: Double? = nil,
        title: String? = nil,
        scanlator: String? = nil,
        dateUpload: String? = nil,
        thumbnail: String? = nil,
        filler: Bool? = nil
    ) {
        self.url = url
        self.number = number
        self.title = title
        self.scanlator = scanlator
        self.dateUpload = dateUpload
        self.thumbnail = thumbnail
        self.filler = filler
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = container.flexibleNonEmptyString(.url) ?? container.flexibleNonEmptyString(.id) ?? ""
        number = container.flexibleDouble(.number) ?? container.flexibleDouble(.episodeNumber) ?? container.flexibleDouble(.episode)
        title = container.flexibleString(.title) ?? container.flexibleString(.name)
        scanlator = container.flexibleString(.scanlator) ?? container.flexibleString(.group)
        dateUpload = container.flexibleString(.dateUpload) ?? container.flexibleString(.date)
        thumbnail = container.flexibleString(.thumbnail)
        filler = container.flexibleBool(.filler)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(number, forKey: .number)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(scanlator, forKey: .scanlator)
        try container.encodeIfPresent(dateUpload, forKey: .dateUpload)
        try container.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try container.encodeIfPresent(filler, forKey: .filler)
    }

    private enum CodingKeys: String, CodingKey {
        case url, id, number, episodeNumber, episode, title, name, scanlator, group, dateUpload, date, thumbnail, filler
    }
}

struct AnimePage: Sendable {
    var anime: [Anime]
    var hasNextPage: Bool

    init(anime: [Anime] = [], hasNextPage: Bool = false) {
        self.anime = anime
        self.hasNextPage = hasNextPage
    }
}

struct AnimePageDTO: Codable, Sendable {
    var anime: [AnimeDTO]
    var hasNextPage: Bool

    init(anime: [AnimeDTO] = [], hasNextPage: Bool = false) {
        self.anime = anime
        self.hasNextPage = hasNextPage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        anime = (try? container.decodeIfPresent([AnimeDTO].self, forKey: .anime)) ?? []
        hasNextPage = container.flexibleBool(.hasNextPage) ?? container.flexibleBool(.hasNext) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(anime, forKey: .anime)
        try container.encode(hasNextPage, forKey: .hasNextPage)
    }

    private enum CodingKeys: String, CodingKey { case anime, hasNextPage, hasNext }
}

// MARK: - Video sources and subtitles

struct VideoSubtitle: Codable, Hashable, Sendable, Identifiable {
    var url: String
    var lang: String
    var label: String?
    var format: String?

    var id: String { url + "|" + lang }

    init(url: String, lang: String = "und", label: String? = nil, format: String? = nil) {
        self.url = url
        self.lang = lang
        self.label = label
        self.format = format
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = container.flexibleString(.url) ?? container.flexibleString(.file) ?? ""
        lang = container.flexibleString(.lang) ?? container.flexibleString(.language) ?? "und"
        label = container.flexibleString(.label) ?? container.flexibleString(.name)
        format = container.flexibleString(.format)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(lang, forKey: .lang)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(format, forKey: .format)
    }

    private enum CodingKeys: String, CodingKey { case url, file, lang, language, label, name, format }
}

struct VideoSource: Codable, Hashable, Sendable, Identifiable {
    var url: String
    var quality: String
    var server: String?
    var type: String?
    var headers: [String: String]
    var subtitles: [VideoSubtitle]

    var id: String { "\(server ?? "")|\(quality)|\(url)" }

    init(
        url: String,
        quality: String = "Auto",
        server: String? = nil,
        type: String? = nil,
        headers: [String: String] = [:],
        subtitles: [VideoSubtitle] = []
    ) {
        self.url = url
        self.quality = quality
        self.server = server
        self.type = type
        self.headers = headers
        self.subtitles = subtitles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = container.flexibleString(.url) ?? container.flexibleString(.file) ?? ""
        quality = container.flexibleString(.quality) ?? container.flexibleString(.label) ?? "Auto"
        server = container.flexibleString(.server) ?? container.flexibleString(.hoster)
        type = container.flexibleString(.type) ?? container.flexibleString(.format)
        headers = container.flexibleStringDictionary(.headers) ?? [:]
        subtitles = (try? container.decodeIfPresent([VideoSubtitle].self, forKey: .subtitles)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(quality, forKey: .quality)
        try container.encodeIfPresent(server, forKey: .server)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encode(headers, forKey: .headers)
        try container.encode(subtitles, forKey: .subtitles)
    }

    private enum CodingKeys: String, CodingKey { case url, file, quality, label, server, hoster, type, format, headers, subtitles }

    var isHLS: Bool {
        if type?.lowercased() == "hls" { return true }
        let lower = url.lowercased()
        return lower.contains(".m3u8") || lower.contains("m3u8")
    }

    var isDirectFile: Bool {
        !isHLS
    }

    var resolvedURL: URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") { return URL(string: "https:" + trimmed) }
        return URL(string: trimmed)
    }

    /// File extension used for local downloads.
    var fileExtension: String {
        if isHLS { return "m3u8" }
        let ext = (URL(string: url)?.pathExtension ?? "").lowercased()
        if ["mp4", "mkv", "webm", "mov", "m4v", "ts"].contains(ext) { return ext }
        if type?.lowercased() == "mkv" { return "mkv" }
        if type?.lowercased() == "webm" { return "webm" }
        return "mp4"
    }
}

// MARK: - Saved searches and feed

struct SavedSearch: Identifiable, Codable, Hashable, Sendable {
    var id: Int64?
    var name: String
    var extensionId: String
    var query: String
    var filters: [String: String]
    var createdAt: Date

    init(
        id: Int64? = nil,
        name: String,
        extensionId: String,
        query: String = "",
        filters: [String: String] = [:],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.extensionId = extensionId
        self.query = query
        self.filters = filters
        self.createdAt = createdAt
    }
}

struct FeedSection: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var extensionId: String
    var extensionName: String
    var anime: [Anime]
    var errorMessage: String?
    var savedSearchId: Int64?

    init(
        id: String,
        title: String,
        extensionId: String,
        extensionName: String,
        anime: [Anime] = [],
        errorMessage: String? = nil,
        savedSearchId: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.extensionId = extensionId
        self.extensionName = extensionName
        self.anime = anime
        self.errorMessage = errorMessage
        self.savedSearchId = savedSearchId
    }
}

/// Result returned by a source for a global search, grouped by extension.
struct GlobalSearchGroup: Identifiable, Hashable, Sendable {
    var extensionId: String
    var extensionName: String
    var anime: [Anime]
    var errorMessage: String?

    var id: String { extensionId }
}

/// Recommendation payload combining source suggestions and community recommendations.
struct RecommendationItem: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var coverURL: String?
    var subtitle: String?
    var anime: Anime?
    var remoteId: Int?
    var origin: Origin

    enum Origin: String, Sendable {
        case source
        case anilist
        case myanimelist
    }

    init(id: String, title: String, coverURL: String? = nil, subtitle: String? = nil, anime: Anime? = nil, remoteId: Int? = nil, origin: Origin = .source) {
        self.id = id
        self.title = title
        self.coverURL = coverURL
        self.subtitle = subtitle
        self.anime = anime
        self.remoteId = remoteId
        self.origin = origin
    }
}

// MARK: - Extension browsing helpers

struct ExtensionSearchQuery: Hashable, Sendable {
    var query: String
    var filters: [String: String]
    var page: Int

    init(query: String = "", filters: [String: String] = [:], page: Int = 1) {
        self.query = query
        self.filters = filters
        self.page = page
    }
}

enum ExtensionBrowseMode: String, CaseIterable, Identifiable, Sendable {
    case popular
    case latest
    case search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .popular: return "Populaires"
        case .latest: return "Derniers ajouts"
        case .search: return "Recherche"
        }
    }
}

enum ExtensionError: LocalizedError, Sendable {
    case notFound(String)
    case invalidScript(String)
    case runtime(String)
    case dalvik(String)
    case network(String)
    case decoding(String)
    case cancelled
    case disabled(String)

    var errorDescription: String? {
        switch self {
        case let .notFound(name): return "Extension introuvable : \(name)"
        case let .invalidScript(reason): return "Script d'extension invalide : \(reason)"
        case let .runtime(reason): return "Erreur d'exécution de l'extension : \(reason)"
        case let .dalvik(reason): return "Erreur du moteur Dalvik : \(reason)"
        case let .network(reason): return "Erreur réseau : \(reason)"
        case let .decoding(reason): return "Réponse illisible : \(reason)"
        case .cancelled: return "Opération annulée"
        case let .disabled(name): return "Extension désactivée : \(name)"
        }
    }
}
