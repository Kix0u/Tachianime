import Foundation
import SwiftProtobuf

// Wire-compatible Protobuf messages for the `.tachibk` backup schema.
//
// The schema mirrors the reference Kotlin `@ProtoNumber` annotations from the backup models:
//   Backup (root, fields 104/105/500..506/600/610) and LegacyBackup (fields 3/4/103..109/600/610),
//   BackupManga, BackupChapter, BackupHistory, BackupTracking, BackupCategory, BackupSource,
//   BackupExtension, BackupExtensionRepos, BackupSavedSearch, BackupPreference,
//   BackupSourcePreferences, BackupFeed, BackupMergedMangaReference, BackupCustomButtons.
// Field numbers, wire types and presence rules follow the reference because the reference app
// encodes them with kotlinx.serialization ProtoBuf. Unknown fields are preserved on decode.
//
// The `Tachibk` prefix keeps the public type namespace of the app free of third-party names.
// See Protos/tachianime_backup.proto for the documented schema.

// MARK: - Root

struct TachibkBackup: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "Backup"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        104: .same(proto: "backupPreferences"),
        105: .same(proto: "backupSourcePreferences"),
        500: .same(proto: "isLegacy"),
        501: .same(proto: "backupManga"),
        502: .same(proto: "backupCategories"),
        503: .same(proto: "backupSources"),
        504: .same(proto: "backupExtensions"),
        505: .same(proto: "backupExtensionRepo"),
        506: .same(proto: "backupCustomButton"),
        600: .same(proto: "backupSavedSearches"),
        610: .same(proto: "backupFeeds")
    ]

    var backupPreferences: [TachibkPreference] = []
    var backupSourcePreferences: [TachibkSourcePreferences] = []
    var isLegacy: Bool = false
    var backupManga: [TachibkManga] = []
    var backupCategories: [TachibkCategory] = []
    var backupSources: [TachibkSource] = []
    var backupExtensions: [TachibkExtension] = []
    var backupExtensionRepo: [TachibkExtensionRepo] = []
    var backupCustomButton: [TachibkCustomButton] = []
    var backupSavedSearches: [TachibkSavedSearch] = []
    var backupFeeds: [TachibkFeed] = []
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(
        backupPreferences: [TachibkPreference] = [],
        backupSourcePreferences: [TachibkSourcePreferences] = [],
        isLegacy: Bool = false,
        backupManga: [TachibkManga] = [],
        backupCategories: [TachibkCategory] = [],
        backupSources: [TachibkSource] = [],
        backupExtensions: [TachibkExtension] = [],
        backupExtensionRepo: [TachibkExtensionRepo] = [],
        backupCustomButton: [TachibkCustomButton] = [],
        backupSavedSearches: [TachibkSavedSearch] = [],
        backupFeeds: [TachibkFeed] = []
    ) {
        self.backupPreferences = backupPreferences
        self.backupSourcePreferences = backupSourcePreferences
        self.isLegacy = isLegacy
        self.backupManga = backupManga
        self.backupCategories = backupCategories
        self.backupSources = backupSources
        self.backupExtensions = backupExtensions
        self.backupExtensionRepo = backupExtensionRepo
        self.backupCustomButton = backupCustomButton
        self.backupSavedSearches = backupSavedSearches
        self.backupFeeds = backupFeeds
    }

    var hasKnownContent: Bool {
        !backupManga.isEmpty || !backupCategories.isEmpty || !backupSources.isEmpty
            || !backupPreferences.isEmpty || !backupSourcePreferences.isEmpty
            || !backupExtensions.isEmpty || !backupExtensionRepo.isEmpty
            || !backupSavedSearches.isEmpty || !backupFeeds.isEmpty || !backupCustomButton.isEmpty
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 104: try decoder.decodeRepeatedMessageField(value: &self.backupPreferences)
            case 105: try decoder.decodeRepeatedMessageField(value: &self.backupSourcePreferences)
            case 500: try decoder.decodeSingularBoolField(value: &self.isLegacy)
            case 501: try decoder.decodeRepeatedMessageField(value: &self.backupManga)
            case 502: try decoder.decodeRepeatedMessageField(value: &self.backupCategories)
            case 503: try decoder.decodeRepeatedMessageField(value: &self.backupSources)
            case 504: try decoder.decodeRepeatedMessageField(value: &self.backupExtensions)
            case 505: try decoder.decodeRepeatedMessageField(value: &self.backupExtensionRepo)
            case 506: try decoder.decodeRepeatedMessageField(value: &self.backupCustomButton)
            case 600: try decoder.decodeRepeatedMessageField(value: &self.backupSavedSearches)
            case 610: try decoder.decodeRepeatedMessageField(value: &self.backupFeeds)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.backupPreferences.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupPreferences, fieldNumber: 104)
        }
        if !self.backupSourcePreferences.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupSourcePreferences, fieldNumber: 105)
        }
        // `isLegacy` is a required field in the reference schema: always write it, even when false.
        try visitor.visitSingularBoolField(value: self.isLegacy, fieldNumber: 500)
        if !self.backupManga.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupManga, fieldNumber: 501)
        }
        if !self.backupCategories.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupCategories, fieldNumber: 502)
        }
        if !self.backupSources.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupSources, fieldNumber: 503)
        }
        if !self.backupExtensions.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupExtensions, fieldNumber: 504)
        }
        if !self.backupExtensionRepo.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupExtensionRepo, fieldNumber: 505)
        }
        if !self.backupCustomButton.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupCustomButton, fieldNumber: 506)
        }
        if !self.backupSavedSearches.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupSavedSearches, fieldNumber: 600)
        }
        if !self.backupFeeds.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupFeeds, fieldNumber: 610)
        }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkBackup, rhs: TachibkBackup) -> Bool {
        if lhs.backupPreferences != rhs.backupPreferences { return false }
        if lhs.backupSourcePreferences != rhs.backupSourcePreferences { return false }
        if lhs.isLegacy != rhs.isLegacy { return false }
        if lhs.backupManga != rhs.backupManga { return false }
        if lhs.backupCategories != rhs.backupCategories { return false }
        if lhs.backupSources != rhs.backupSources { return false }
        if lhs.backupExtensions != rhs.backupExtensions { return false }
        if lhs.backupExtensionRepo != rhs.backupExtensionRepo { return false }
        if lhs.backupCustomButton != rhs.backupCustomButton { return false }
        if lhs.backupSavedSearches != rhs.backupSavedSearches { return false }
        if lhs.backupFeeds != rhs.backupFeeds { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

struct TachibkLegacyBackup: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "LegacyBackup"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        3: .same(proto: "backupManga"),
        4: .same(proto: "backupCategories"),
        103: .same(proto: "backupSources"),
        104: .same(proto: "backupPreferences"),
        105: .same(proto: "backupSourcePreferences"),
        106: .same(proto: "backupExtensions"),
        107: .same(proto: "backupExtensionRepo"),
        109: .same(proto: "backupCustomButton"),
        600: .same(proto: "backupSavedSearches"),
        610: .same(proto: "backupFeeds")
    ]

    var backupManga: [TachibkManga] = []
    var backupCategories: [TachibkCategory] = []
    var backupSources: [TachibkSource] = []
    var backupPreferences: [TachibkPreference] = []
    var backupSourcePreferences: [TachibkSourcePreferences] = []
    var backupExtensions: [TachibkExtension] = []
    var backupExtensionRepo: [TachibkExtensionRepo] = []
    var backupCustomButton: [TachibkCustomButton] = []
    var backupSavedSearches: [TachibkSavedSearch] = []
    var backupFeeds: [TachibkFeed] = []
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    var hasKnownContent: Bool {
        !backupManga.isEmpty || !backupCategories.isEmpty || !backupSources.isEmpty
            || !backupPreferences.isEmpty || !backupSourcePreferences.isEmpty
            || !backupExtensions.isEmpty || !backupExtensionRepo.isEmpty
            || !backupCustomButton.isEmpty || !backupSavedSearches.isEmpty || !backupFeeds.isEmpty
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 3: try decoder.decodeRepeatedMessageField(value: &self.backupManga)
            case 4: try decoder.decodeRepeatedMessageField(value: &self.backupCategories)
            case 103: try decoder.decodeRepeatedMessageField(value: &self.backupSources)
            case 104: try decoder.decodeRepeatedMessageField(value: &self.backupPreferences)
            case 105: try decoder.decodeRepeatedMessageField(value: &self.backupSourcePreferences)
            case 106: try decoder.decodeRepeatedMessageField(value: &self.backupExtensions)
            case 107: try decoder.decodeRepeatedMessageField(value: &self.backupExtensionRepo)
            case 109: try decoder.decodeRepeatedMessageField(value: &self.backupCustomButton)
            case 600: try decoder.decodeRepeatedMessageField(value: &self.backupSavedSearches)
            case 610: try decoder.decodeRepeatedMessageField(value: &self.backupFeeds)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.backupManga.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupManga, fieldNumber: 3)
        }
        if !self.backupCategories.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupCategories, fieldNumber: 4)
        }
        if !self.backupSources.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupSources, fieldNumber: 103)
        }
        if !self.backupPreferences.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupPreferences, fieldNumber: 104)
        }
        if !self.backupSourcePreferences.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupSourcePreferences, fieldNumber: 105)
        }
        if !self.backupExtensions.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupExtensions, fieldNumber: 106)
        }
        if !self.backupExtensionRepo.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupExtensionRepo, fieldNumber: 107)
        }
        if !self.backupCustomButton.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupCustomButton, fieldNumber: 109)
        }
        if !self.backupSavedSearches.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupSavedSearches, fieldNumber: 600)
        }
        if !self.backupFeeds.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.backupFeeds, fieldNumber: 610)
        }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkLegacyBackup, rhs: TachibkLegacyBackup) -> Bool {
        if lhs.backupManga != rhs.backupManga { return false }
        if lhs.backupCategories != rhs.backupCategories { return false }
        if lhs.backupSources != rhs.backupSources { return false }
        if lhs.backupPreferences != rhs.backupPreferences { return false }
        if lhs.backupSourcePreferences != rhs.backupSourcePreferences { return false }
        if lhs.backupExtensions != rhs.backupExtensions { return false }
        if lhs.backupExtensionRepo != rhs.backupExtensionRepo { return false }
        if lhs.backupCustomButton != rhs.backupCustomButton { return false }
        if lhs.backupSavedSearches != rhs.backupSavedSearches { return false }
        if lhs.backupFeeds != rhs.backupFeeds { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Manga entry

struct TachibkManga: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupManga"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "source"),
        2: .same(proto: "url"),
        3: .same(proto: "title"),
        4: .same(proto: "artist"),
        5: .same(proto: "author"),
        6: .same(proto: "description"),
        7: .same(proto: "genre"),
        8: .same(proto: "status"),
        9: .same(proto: "thumbnailUrl"),
        13: .same(proto: "dateAdded"),
        16: .same(proto: "episodes"),
        17: .same(proto: "categories"),
        18: .same(proto: "tracking"),
        100: .same(proto: "favorite"),
        101: .same(proto: "episodeFlags"),
        103: .same(proto: "viewerFlags"),
        104: .same(proto: "history"),
        105: .same(proto: "updateStrategy"),
        106: .same(proto: "lastModifiedAt"),
        107: .same(proto: "favoriteModifiedAt"),
        108: .same(proto: "excludedScanlators"),
        109: .same(proto: "version"),
        110: .same(proto: "notes"),
        111: .same(proto: "initialized"),
        500: .same(proto: "backgroundUrl"),
        502: .same(proto: "parentId"),
        503: .same(proto: "id"),
        504: .same(proto: "seasonFlags"),
        505: .same(proto: "seasonNumber"),
        506: .same(proto: "seasonSourceOrder"),
        507: .same(proto: "fetchType"),
        600: .same(proto: "mergedMangaReferences"),
        602: .same(proto: "customStatus"),
        603: .same(proto: "customThumbnailUrl"),
        800: .same(proto: "customTitle"),
        801: .same(proto: "customArtist"),
        802: .same(proto: "customAuthor"),
        804: .same(proto: "customDescription"),
        805: .same(proto: "customGenre")
    ]

    var source: Int64 = 0
    var url: String = ""
    var title: String = ""
    var artist: String = ""
    var author: String = ""
    var description_p: String = ""
    var genre: [String] = []
    var status: Int32 = 0
    var thumbnailURL: String = ""
    var dateAdded: Int64 = 0
    var episodes: [TachibkChapter] = []
    var categories: [Int64] = []
    var tracking: [TachibkTracking] = []
    var favorite: Bool = true
    var episodeFlags: Int32 = 0
    var viewerFlags: Int32 = 0
    var history: [TachibkHistory] = []
    var updateStrategy: Int32 = 0
    var lastModifiedAt: Int64 = 0
    var favoriteModifiedAt: Int64 = 0
    var excludedScanlators: [String] = []
    var version: Int64 = 0
    var notes: String = ""
    var initialized: Bool = false
    var backgroundURL: String = ""
    var parentID: Int64 = 0
    var id: Int64 = 0
    var seasonFlags: Int64 = 0
    var seasonNumber: Double = -1.0
    var seasonSourceOrder: Int64 = 0
    var fetchType: Int32 = 0
    var mergedMangaReferences: [TachibkMergedMangaReference] = []
    var customStatus: Int32 = 0
    var customThumbnailURL: String = ""
    var customTitle: String = ""
    var customArtist: String = ""
    var customAuthor: String = ""
    var customDescription: String = ""
    var customGenre: [String] = []
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(
        source: Int64,
        url: String,
        title: String = "",
        descriptionText: String = "",
        genre: [String] = [],
        status: Int32 = 0,
        thumbnailURL: String = "",
        backgroundURL: String = "",
        dateAdded: Int64 = 0,
        episodes: [TachibkChapter] = [],
        categories: [Int64] = [],
        tracking: [TachibkTracking] = [],
        favorite: Bool = true,
        lastModifiedAt: Int64 = 0,
        notes: String = "",
        initialized: Bool = true,
        customThumbnailURL: String = "",
        customTitle: String = "",
        customGenre: [String] = []
    ) {
        self.source = source
        self.url = url
        self.title = title
        self.description_p = descriptionText
        self.genre = genre
        self.status = status
        self.thumbnailURL = thumbnailURL
        self.backgroundURL = backgroundURL
        self.dateAdded = dateAdded
        self.episodes = episodes
        self.categories = categories
        self.tracking = tracking
        self.favorite = favorite
        self.lastModifiedAt = lastModifiedAt
        self.notes = notes
        self.initialized = initialized
        self.customThumbnailURL = customThumbnailURL
        self.customTitle = customTitle
        self.customGenre = customGenre
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularInt64Field(value: &self.source)
            case 2: try decoder.decodeSingularStringField(value: &self.url)
            case 3: try decoder.decodeSingularStringField(value: &self.title)
            case 4: try decoder.decodeSingularStringField(value: &self.artist)
            case 5: try decoder.decodeSingularStringField(value: &self.author)
            case 6: try decoder.decodeSingularStringField(value: &self.description_p)
            case 7: try decoder.decodeRepeatedStringField(value: &self.genre)
            case 8: try decoder.decodeSingularInt32Field(value: &self.status)
            case 9: try decoder.decodeSingularStringField(value: &self.thumbnailURL)
            case 13: try decoder.decodeSingularInt64Field(value: &self.dateAdded)
            case 16: try decoder.decodeRepeatedMessageField(value: &self.episodes)
            case 17: try decoder.decodeRepeatedInt64Field(value: &self.categories)
            case 18: try decoder.decodeRepeatedMessageField(value: &self.tracking)
            case 100: try decoder.decodeSingularBoolField(value: &self.favorite)
            case 101: try decoder.decodeSingularInt32Field(value: &self.episodeFlags)
            case 103: try decoder.decodeSingularInt32Field(value: &self.viewerFlags)
            case 104: try decoder.decodeRepeatedMessageField(value: &self.history)
            case 105: try decoder.decodeSingularInt32Field(value: &self.updateStrategy)
            case 106: try decoder.decodeSingularInt64Field(value: &self.lastModifiedAt)
            case 107: try decoder.decodeSingularInt64Field(value: &self.favoriteModifiedAt)
            case 108: try decoder.decodeRepeatedStringField(value: &self.excludedScanlators)
            case 109: try decoder.decodeSingularInt64Field(value: &self.version)
            case 110: try decoder.decodeSingularStringField(value: &self.notes)
            case 111: try decoder.decodeSingularBoolField(value: &self.initialized)
            case 500: try decoder.decodeSingularStringField(value: &self.backgroundURL)
            case 502: try decoder.decodeSingularInt64Field(value: &self.parentID)
            case 503: try decoder.decodeSingularInt64Field(value: &self.id)
            case 504: try decoder.decodeSingularInt64Field(value: &self.seasonFlags)
            case 505: try decoder.decodeSingularDoubleField(value: &self.seasonNumber)
            case 506: try decoder.decodeSingularInt64Field(value: &self.seasonSourceOrder)
            case 507: try decoder.decodeSingularInt32Field(value: &self.fetchType)
            case 600: try decoder.decodeRepeatedMessageField(value: &self.mergedMangaReferences)
            case 602: try decoder.decodeSingularInt32Field(value: &self.customStatus)
            case 603: try decoder.decodeSingularStringField(value: &self.customThumbnailURL)
            case 800: try decoder.decodeSingularStringField(value: &self.customTitle)
            case 801: try decoder.decodeSingularStringField(value: &self.customArtist)
            case 802: try decoder.decodeSingularStringField(value: &self.customAuthor)
            case 804: try decoder.decodeSingularStringField(value: &self.customDescription)
            case 805: try decoder.decodeRepeatedStringField(value: &self.customGenre)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if self.source != 0 { try visitor.visitSingularInt64Field(value: self.source, fieldNumber: 1) }
        if !self.url.isEmpty { try visitor.visitSingularStringField(value: self.url, fieldNumber: 2) }
        if !self.title.isEmpty { try visitor.visitSingularStringField(value: self.title, fieldNumber: 3) }
        if !self.artist.isEmpty { try visitor.visitSingularStringField(value: self.artist, fieldNumber: 4) }
        if !self.author.isEmpty { try visitor.visitSingularStringField(value: self.author, fieldNumber: 5) }
        if !self.description_p.isEmpty { try visitor.visitSingularStringField(value: self.description_p, fieldNumber: 6) }
        if !self.genre.isEmpty { try visitor.visitRepeatedStringField(value: self.genre, fieldNumber: 7) }
        if self.status != 0 { try visitor.visitSingularInt32Field(value: self.status, fieldNumber: 8) }
        if !self.thumbnailURL.isEmpty { try visitor.visitSingularStringField(value: self.thumbnailURL, fieldNumber: 9) }
        if self.dateAdded != 0 { try visitor.visitSingularInt64Field(value: self.dateAdded, fieldNumber: 13) }
        if !self.episodes.isEmpty { try visitor.visitRepeatedMessageField(value: self.episodes, fieldNumber: 16) }
        if !self.categories.isEmpty { try visitor.visitRepeatedInt64Field(value: self.categories, fieldNumber: 17) }
        if !self.tracking.isEmpty { try visitor.visitRepeatedMessageField(value: self.tracking, fieldNumber: 18) }
        if self.favorite != true { try visitor.visitSingularBoolField(value: self.favorite, fieldNumber: 100) }
        if self.episodeFlags != 0 { try visitor.visitSingularInt32Field(value: self.episodeFlags, fieldNumber: 101) }
        if self.viewerFlags != 0 { try visitor.visitSingularInt32Field(value: self.viewerFlags, fieldNumber: 103) }
        if !self.history.isEmpty { try visitor.visitRepeatedMessageField(value: self.history, fieldNumber: 104) }
        if self.updateStrategy != 0 { try visitor.visitSingularInt32Field(value: self.updateStrategy, fieldNumber: 105) }
        if self.lastModifiedAt != 0 { try visitor.visitSingularInt64Field(value: self.lastModifiedAt, fieldNumber: 106) }
        if self.favoriteModifiedAt != 0 { try visitor.visitSingularInt64Field(value: self.favoriteModifiedAt, fieldNumber: 107) }
        if !self.excludedScanlators.isEmpty { try visitor.visitRepeatedStringField(value: self.excludedScanlators, fieldNumber: 108) }
        if self.version != 0 { try visitor.visitSingularInt64Field(value: self.version, fieldNumber: 109) }
        if !self.notes.isEmpty { try visitor.visitSingularStringField(value: self.notes, fieldNumber: 110) }
        if self.initialized { try visitor.visitSingularBoolField(value: self.initialized, fieldNumber: 111) }
        if !self.backgroundURL.isEmpty { try visitor.visitSingularStringField(value: self.backgroundURL, fieldNumber: 500) }
        if self.parentID != 0 { try visitor.visitSingularInt64Field(value: self.parentID, fieldNumber: 502) }
        if self.id != 0 { try visitor.visitSingularInt64Field(value: self.id, fieldNumber: 503) }
        if self.seasonFlags != 0 { try visitor.visitSingularInt64Field(value: self.seasonFlags, fieldNumber: 504) }
        if self.seasonNumber != -1.0 { try visitor.visitSingularDoubleField(value: self.seasonNumber, fieldNumber: 505) }
        if self.seasonSourceOrder != 0 { try visitor.visitSingularInt64Field(value: self.seasonSourceOrder, fieldNumber: 506) }
        if self.fetchType != 0 { try visitor.visitSingularInt32Field(value: self.fetchType, fieldNumber: 507) }
        if !self.mergedMangaReferences.isEmpty {
            try visitor.visitRepeatedMessageField(value: self.mergedMangaReferences, fieldNumber: 600)
        }
        if self.customStatus != 0 { try visitor.visitSingularInt32Field(value: self.customStatus, fieldNumber: 602) }
        if !self.customThumbnailURL.isEmpty {
            try visitor.visitSingularStringField(value: self.customThumbnailURL, fieldNumber: 603)
        }
        if !self.customTitle.isEmpty { try visitor.visitSingularStringField(value: self.customTitle, fieldNumber: 800) }
        if !self.customArtist.isEmpty { try visitor.visitSingularStringField(value: self.customArtist, fieldNumber: 801) }
        if !self.customAuthor.isEmpty { try visitor.visitSingularStringField(value: self.customAuthor, fieldNumber: 802) }
        if !self.customDescription.isEmpty {
            try visitor.visitSingularStringField(value: self.customDescription, fieldNumber: 804)
        }
        if !self.customGenre.isEmpty { try visitor.visitRepeatedStringField(value: self.customGenre, fieldNumber: 805) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkManga, rhs: TachibkManga) -> Bool {
        if lhs.source != rhs.source { return false }
        if lhs.url != rhs.url { return false }
        if lhs.title != rhs.title { return false }
        if lhs.artist != rhs.artist { return false }
        if lhs.author != rhs.author { return false }
        if lhs.description_p != rhs.description_p { return false }
        if lhs.genre != rhs.genre { return false }
        if lhs.status != rhs.status { return false }
        if lhs.thumbnailURL != rhs.thumbnailURL { return false }
        if lhs.dateAdded != rhs.dateAdded { return false }
        if lhs.episodes != rhs.episodes { return false }
        if lhs.categories != rhs.categories { return false }
        if lhs.tracking != rhs.tracking { return false }
        if lhs.favorite != rhs.favorite { return false }
        if lhs.episodeFlags != rhs.episodeFlags { return false }
        if lhs.viewerFlags != rhs.viewerFlags { return false }
        if lhs.history != rhs.history { return false }
        if lhs.updateStrategy != rhs.updateStrategy { return false }
        if lhs.lastModifiedAt != rhs.lastModifiedAt { return false }
        if lhs.favoriteModifiedAt != rhs.favoriteModifiedAt { return false }
        if lhs.excludedScanlators != rhs.excludedScanlators { return false }
        if lhs.version != rhs.version { return false }
        if lhs.notes != rhs.notes { return false }
        if lhs.initialized != rhs.initialized { return false }
        if lhs.backgroundURL != rhs.backgroundURL { return false }
        if lhs.parentID != rhs.parentID { return false }
        if lhs.id != rhs.id { return false }
        if lhs.seasonFlags != rhs.seasonFlags { return false }
        if lhs.seasonNumber != rhs.seasonNumber { return false }
        if lhs.seasonSourceOrder != rhs.seasonSourceOrder { return false }
        if lhs.fetchType != rhs.fetchType { return false }
        if lhs.mergedMangaReferences != rhs.mergedMangaReferences { return false }
        if lhs.customStatus != rhs.customStatus { return false }
        if lhs.customThumbnailURL != rhs.customThumbnailURL { return false }
        if lhs.customTitle != rhs.customTitle { return false }
        if lhs.customArtist != rhs.customArtist { return false }
        if lhs.customAuthor != rhs.customAuthor { return false }
        if lhs.customDescription != rhs.customDescription { return false }
        if lhs.customGenre != rhs.customGenre { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Chapter (episode)

struct TachibkChapter: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupChapter"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "url"),
        2: .same(proto: "name"),
        3: .same(proto: "scanlator"),
        4: .same(proto: "seen"),
        5: .same(proto: "bookmark"),
        6: .same(proto: "lastSecondSeen"),
        7: .same(proto: "dateFetch"),
        8: .same(proto: "dateUpload"),
        9: .same(proto: "episodeNumber"),
        10: .same(proto: "sourceOrder"),
        11: .same(proto: "lastModifiedAt"),
        12: .same(proto: "version"),
        15: .same(proto: "fillermarkLegacy"),
        16: .same(proto: "totalSeconds"),
        501: .same(proto: "fillermark"),
        502: .same(proto: "summary"),
        503: .same(proto: "previewUrl")
    ]

    var url: String = ""
    var name: String = ""
    var scanlator: String = ""
    var seen: Bool = false
    var bookmark: Bool = false
    var fillermarkLegacy: Bool = false
    var lastSecondSeen: Int64 = 0
    var totalSeconds: Int64 = 0
    var dateFetch: Int64 = 0
    var dateUpload: Int64 = 0
    var episodeNumber: Float = 0
    var sourceOrder: Int64 = 0
    var lastModifiedAt: Int64 = 0
    var version: Int64 = 0
    var fillermark: Bool = false
    var summary: String = ""
    var previewURL: String = ""
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(
        url: String,
        name: String,
        scanlator: String = "",
        seen: Bool = false,
        bookmark: Bool = false,
        fillermark: Bool = false,
        lastSecondSeen: Int64 = 0,
        totalSeconds: Int64 = 0,
        dateUpload: Int64 = 0,
        episodeNumber: Float = 0,
        sourceOrder: Int64 = 0,
        lastModifiedAt: Int64 = 0,
        previewURL: String = ""
    ) {
        self.url = url
        self.name = name
        self.scanlator = scanlator
        self.seen = seen
        self.bookmark = bookmark
        self.fillermarkLegacy = fillermark
        self.lastSecondSeen = lastSecondSeen
        self.totalSeconds = totalSeconds
        self.dateUpload = dateUpload
        self.episodeNumber = episodeNumber
        self.sourceOrder = sourceOrder
        self.lastModifiedAt = lastModifiedAt
        self.fillermark = fillermark
        self.previewURL = previewURL
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.url)
            case 2: try decoder.decodeSingularStringField(value: &self.name)
            case 3: try decoder.decodeSingularStringField(value: &self.scanlator)
            case 4: try decoder.decodeSingularBoolField(value: &self.seen)
            case 5: try decoder.decodeSingularBoolField(value: &self.bookmark)
            case 6: try decoder.decodeSingularInt64Field(value: &self.lastSecondSeen)
            case 7: try decoder.decodeSingularInt64Field(value: &self.dateFetch)
            case 8: try decoder.decodeSingularInt64Field(value: &self.dateUpload)
            case 9: try decoder.decodeSingularFloatField(value: &self.episodeNumber)
            case 10: try decoder.decodeSingularInt64Field(value: &self.sourceOrder)
            case 11: try decoder.decodeSingularInt64Field(value: &self.lastModifiedAt)
            case 12: try decoder.decodeSingularInt64Field(value: &self.version)
            case 15: try decoder.decodeSingularBoolField(value: &self.fillermarkLegacy)
            case 16: try decoder.decodeSingularInt64Field(value: &self.totalSeconds)
            case 501: try decoder.decodeSingularBoolField(value: &self.fillermark)
            case 502: try decoder.decodeSingularStringField(value: &self.summary)
            case 503: try decoder.decodeSingularStringField(value: &self.previewURL)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.url.isEmpty { try visitor.visitSingularStringField(value: self.url, fieldNumber: 1) }
        if !self.name.isEmpty { try visitor.visitSingularStringField(value: self.name, fieldNumber: 2) }
        if !self.scanlator.isEmpty { try visitor.visitSingularStringField(value: self.scanlator, fieldNumber: 3) }
        if self.seen { try visitor.visitSingularBoolField(value: self.seen, fieldNumber: 4) }
        if self.bookmark { try visitor.visitSingularBoolField(value: self.bookmark, fieldNumber: 5) }
        if self.lastSecondSeen != 0 { try visitor.visitSingularInt64Field(value: self.lastSecondSeen, fieldNumber: 6) }
        if self.dateFetch != 0 { try visitor.visitSingularInt64Field(value: self.dateFetch, fieldNumber: 7) }
        if self.dateUpload != 0 { try visitor.visitSingularInt64Field(value: self.dateUpload, fieldNumber: 8) }
        if self.episodeNumber != 0 { try visitor.visitSingularFloatField(value: self.episodeNumber, fieldNumber: 9) }
        if self.sourceOrder != 0 { try visitor.visitSingularInt64Field(value: self.sourceOrder, fieldNumber: 10) }
        if self.lastModifiedAt != 0 { try visitor.visitSingularInt64Field(value: self.lastModifiedAt, fieldNumber: 11) }
        if self.version != 0 { try visitor.visitSingularInt64Field(value: self.version, fieldNumber: 12) }
        if self.fillermarkLegacy { try visitor.visitSingularBoolField(value: self.fillermarkLegacy, fieldNumber: 15) }
        if self.totalSeconds != 0 { try visitor.visitSingularInt64Field(value: self.totalSeconds, fieldNumber: 16) }
        if self.fillermark { try visitor.visitSingularBoolField(value: self.fillermark, fieldNumber: 501) }
        if !self.summary.isEmpty { try visitor.visitSingularStringField(value: self.summary, fieldNumber: 502) }
        if !self.previewURL.isEmpty { try visitor.visitSingularStringField(value: self.previewURL, fieldNumber: 503) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkChapter, rhs: TachibkChapter) -> Bool {
        if lhs.url != rhs.url { return false }
        if lhs.name != rhs.name { return false }
        if lhs.scanlator != rhs.scanlator { return false }
        if lhs.seen != rhs.seen { return false }
        if lhs.bookmark != rhs.bookmark { return false }
        if lhs.fillermarkLegacy != rhs.fillermarkLegacy { return false }
        if lhs.lastSecondSeen != rhs.lastSecondSeen { return false }
        if lhs.totalSeconds != rhs.totalSeconds { return false }
        if lhs.dateFetch != rhs.dateFetch { return false }
        if lhs.dateUpload != rhs.dateUpload { return false }
        if lhs.episodeNumber != rhs.episodeNumber { return false }
        if lhs.sourceOrder != rhs.sourceOrder { return false }
        if lhs.lastModifiedAt != rhs.lastModifiedAt { return false }
        if lhs.version != rhs.version { return false }
        if lhs.fillermark != rhs.fillermark { return false }
        if lhs.summary != rhs.summary { return false }
        if lhs.previewURL != rhs.previewURL { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - History

struct TachibkHistory: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupHistory"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "url"),
        2: .same(proto: "lastRead"),
        3: .same(proto: "readDuration")
    ]

    var url: String = ""
    var lastRead: Int64 = 0
    var readDuration: Int64 = 0
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(url: String, lastRead: Int64, readDuration: Int64 = 0) {
        self.url = url
        self.lastRead = lastRead
        self.readDuration = readDuration
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.url)
            case 2: try decoder.decodeSingularInt64Field(value: &self.lastRead)
            case 3: try decoder.decodeSingularInt64Field(value: &self.readDuration)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.url.isEmpty { try visitor.visitSingularStringField(value: self.url, fieldNumber: 1) }
        if self.lastRead != 0 { try visitor.visitSingularInt64Field(value: self.lastRead, fieldNumber: 2) }
        if self.readDuration != 0 { try visitor.visitSingularInt64Field(value: self.readDuration, fieldNumber: 3) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkHistory, rhs: TachibkHistory) -> Bool {
        if lhs.url != rhs.url { return false }
        if lhs.lastRead != rhs.lastRead { return false }
        if lhs.readDuration != rhs.readDuration { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Tracking

struct TachibkTracking: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupTracking"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "syncId"),
        2: .same(proto: "libraryId"),
        3: .same(proto: "mediaIdInt"),
        4: .same(proto: "trackingUrl"),
        5: .same(proto: "title"),
        6: .same(proto: "lastEpisodeSeen"),
        7: .same(proto: "totalEpisodes"),
        8: .same(proto: "score"),
        9: .same(proto: "status"),
        10: .same(proto: "startedWatchingDate"),
        11: .same(proto: "finishedWatchingDate"),
        12: .same(proto: "private"),
        100: .same(proto: "mediaId")
    ]

    var syncID: Int32 = 0
    var libraryID: Int64 = 0
    var mediaIDInt: Int32 = 0
    var trackingURL: String = ""
    var title: String = ""
    var lastEpisodeSeen: Float = 0
    var totalEpisodes: Int32 = 0
    var score: Float = 0
    var status: Int32 = 0
    var startedWatchingDate: Int64 = 0
    var finishedWatchingDate: Int64 = 0
    var `private`: Bool = false
    var mediaID: Int64 = 0
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(
        syncID: Int32,
        mediaID: Int64 = 0,
        mediaIDInt: Int32 = 0,
        trackingURL: String = "",
        title: String = "",
        lastEpisodeSeen: Float = 0,
        totalEpisodes: Int32 = 0,
        score: Float = 0,
        status: Int32 = 0,
        startedWatchingDate: Int64 = 0,
        finishedWatchingDate: Int64 = 0
    ) {
        self.syncID = syncID
        self.mediaID = mediaID
        self.mediaIDInt = mediaIDInt
        self.trackingURL = trackingURL
        self.title = title
        self.lastEpisodeSeen = lastEpisodeSeen
        self.totalEpisodes = totalEpisodes
        self.score = score
        self.status = status
        self.startedWatchingDate = startedWatchingDate
        self.finishedWatchingDate = finishedWatchingDate
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularInt32Field(value: &self.syncID)
            case 2: try decoder.decodeSingularInt64Field(value: &self.libraryID)
            case 3: try decoder.decodeSingularInt32Field(value: &self.mediaIDInt)
            case 4: try decoder.decodeSingularStringField(value: &self.trackingURL)
            case 5: try decoder.decodeSingularStringField(value: &self.title)
            case 6: try decoder.decodeSingularFloatField(value: &self.lastEpisodeSeen)
            case 7: try decoder.decodeSingularInt32Field(value: &self.totalEpisodes)
            case 8: try decoder.decodeSingularFloatField(value: &self.score)
            case 9: try decoder.decodeSingularInt32Field(value: &self.status)
            case 10: try decoder.decodeSingularInt64Field(value: &self.startedWatchingDate)
            case 11: try decoder.decodeSingularInt64Field(value: &self.finishedWatchingDate)
            case 12: try decoder.decodeSingularBoolField(value: &self.`private`)
            case 100: try decoder.decodeSingularInt64Field(value: &self.mediaID)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if self.syncID != 0 { try visitor.visitSingularInt32Field(value: self.syncID, fieldNumber: 1) }
        if self.libraryID != 0 { try visitor.visitSingularInt64Field(value: self.libraryID, fieldNumber: 2) }
        if self.mediaIDInt != 0 { try visitor.visitSingularInt32Field(value: self.mediaIDInt, fieldNumber: 3) }
        if !self.trackingURL.isEmpty { try visitor.visitSingularStringField(value: self.trackingURL, fieldNumber: 4) }
        if !self.title.isEmpty { try visitor.visitSingularStringField(value: self.title, fieldNumber: 5) }
        if self.lastEpisodeSeen != 0 { try visitor.visitSingularFloatField(value: self.lastEpisodeSeen, fieldNumber: 6) }
        if self.totalEpisodes != 0 { try visitor.visitSingularInt32Field(value: self.totalEpisodes, fieldNumber: 7) }
        if self.score != 0 { try visitor.visitSingularFloatField(value: self.score, fieldNumber: 8) }
        if self.status != 0 { try visitor.visitSingularInt32Field(value: self.status, fieldNumber: 9) }
        if self.startedWatchingDate != 0 {
            try visitor.visitSingularInt64Field(value: self.startedWatchingDate, fieldNumber: 10)
        }
        if self.finishedWatchingDate != 0 {
            try visitor.visitSingularInt64Field(value: self.finishedWatchingDate, fieldNumber: 11)
        }
        if self.`private` { try visitor.visitSingularBoolField(value: self.`private`, fieldNumber: 12) }
        if self.mediaID != 0 { try visitor.visitSingularInt64Field(value: self.mediaID, fieldNumber: 100) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkTracking, rhs: TachibkTracking) -> Bool {
        if lhs.syncID != rhs.syncID { return false }
        if lhs.libraryID != rhs.libraryID { return false }
        if lhs.mediaIDInt != rhs.mediaIDInt { return false }
        if lhs.trackingURL != rhs.trackingURL { return false }
        if lhs.title != rhs.title { return false }
        if lhs.lastEpisodeSeen != rhs.lastEpisodeSeen { return false }
        if lhs.totalEpisodes != rhs.totalEpisodes { return false }
        if lhs.score != rhs.score { return false }
        if lhs.status != rhs.status { return false }
        if lhs.startedWatchingDate != rhs.startedWatchingDate { return false }
        if lhs.finishedWatchingDate != rhs.finishedWatchingDate { return false }
        if lhs.`private` != rhs.`private` { return false }
        if lhs.mediaID != rhs.mediaID { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Category

struct TachibkCategory: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupCategory"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "name"),
        2: .same(proto: "order"),
        3: .same(proto: "id"),
        100: .same(proto: "flags"),
        900: .same(proto: "hidden")
    ]

    var name: String = ""
    var order: Int64 = 0
    var id: Int64 = 0
    var flags: Int64 = 0
    var hidden: Bool = false
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(name: String, order: Int64 = 0, id: Int64 = 0, flags: Int64 = 0, hidden: Bool = false) {
        self.name = name
        self.order = order
        self.id = id
        self.flags = flags
        self.hidden = hidden
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.name)
            case 2: try decoder.decodeSingularInt64Field(value: &self.order)
            case 3: try decoder.decodeSingularInt64Field(value: &self.id)
            case 100: try decoder.decodeSingularInt64Field(value: &self.flags)
            case 900: try decoder.decodeSingularBoolField(value: &self.hidden)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.name.isEmpty { try visitor.visitSingularStringField(value: self.name, fieldNumber: 1) }
        if self.order != 0 { try visitor.visitSingularInt64Field(value: self.order, fieldNumber: 2) }
        if self.id != 0 { try visitor.visitSingularInt64Field(value: self.id, fieldNumber: 3) }
        if self.flags != 0 { try visitor.visitSingularInt64Field(value: self.flags, fieldNumber: 100) }
        if self.hidden { try visitor.visitSingularBoolField(value: self.hidden, fieldNumber: 900) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkCategory, rhs: TachibkCategory) -> Bool {
        if lhs.name != rhs.name { return false }
        if lhs.order != rhs.order { return false }
        if lhs.id != rhs.id { return false }
        if lhs.flags != rhs.flags { return false }
        if lhs.hidden != rhs.hidden { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Source

struct TachibkSource: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupSource"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "name"),
        2: .same(proto: "sourceId")
    ]

    var name: String = ""
    var sourceID: Int64 = 0
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(name: String = "", sourceID: Int64) {
        self.name = name
        self.sourceID = sourceID
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.name)
            case 2: try decoder.decodeSingularInt64Field(value: &self.sourceID)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.name.isEmpty { try visitor.visitSingularStringField(value: self.name, fieldNumber: 1) }
        if self.sourceID != 0 { try visitor.visitSingularInt64Field(value: self.sourceID, fieldNumber: 2) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkSource, rhs: TachibkSource) -> Bool {
        if lhs.name != rhs.name { return false }
        if lhs.sourceID != rhs.sourceID { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Extension and repository

struct TachibkExtension: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupExtension"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "pkgName"),
        2: .same(proto: "apk")
    ]

    var pkgName: String = ""
    var apk: Data = Data()
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(pkgName: String, apk: Data = Data()) {
        self.pkgName = pkgName
        self.apk = apk
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.pkgName)
            case 2: try decoder.decodeSingularBytesField(value: &self.apk)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.pkgName.isEmpty { try visitor.visitSingularStringField(value: self.pkgName, fieldNumber: 1) }
        if !self.apk.isEmpty { try visitor.visitSingularBytesField(value: self.apk, fieldNumber: 2) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkExtension, rhs: TachibkExtension) -> Bool {
        if lhs.pkgName != rhs.pkgName { return false }
        if lhs.apk != rhs.apk { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

struct TachibkExtensionRepo: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupExtensionRepos"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "baseUrl"),
        2: .same(proto: "name"),
        3: .same(proto: "shortName"),
        4: .same(proto: "website"),
        5: .same(proto: "signingKeyFingerprint")
    ]

    var baseURL: String = ""
    var name: String = ""
    var shortName: String = ""
    var website: String = ""
    var signingKeyFingerprint: String = ""
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(baseURL: String, name: String, shortName: String = "", website: String = "", signingKeyFingerprint: String = "") {
        self.baseURL = baseURL
        self.name = name
        self.shortName = shortName
        self.website = website
        self.signingKeyFingerprint = signingKeyFingerprint
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.baseURL)
            case 2: try decoder.decodeSingularStringField(value: &self.name)
            case 3: try decoder.decodeSingularStringField(value: &self.shortName)
            case 4: try decoder.decodeSingularStringField(value: &self.website)
            case 5: try decoder.decodeSingularStringField(value: &self.signingKeyFingerprint)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        // The reference schema declares these five fields as required: always write them.
        try visitor.visitSingularStringField(value: self.baseURL, fieldNumber: 1)
        try visitor.visitSingularStringField(value: self.name, fieldNumber: 2)
        try visitor.visitSingularStringField(value: self.shortName, fieldNumber: 3)
        try visitor.visitSingularStringField(value: self.website, fieldNumber: 4)
        try visitor.visitSingularStringField(value: self.signingKeyFingerprint, fieldNumber: 5)
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkExtensionRepo, rhs: TachibkExtensionRepo) -> Bool {
        if lhs.baseURL != rhs.baseURL { return false }
        if lhs.name != rhs.name { return false }
        if lhs.shortName != rhs.shortName { return false }
        if lhs.website != rhs.website { return false }
        if lhs.signingKeyFingerprint != rhs.signingKeyFingerprint { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Saved search and feeds

struct TachibkSavedSearch: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupSavedSearch"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "name"),
        2: .same(proto: "query"),
        3: .same(proto: "filterList"),
        4: .same(proto: "source")
    ]

    var name: String = ""
    var query: String = ""
    var filterList: String = ""
    var source: Int64 = 0
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(name: String, query: String = "", filterList: String = "", source: Int64 = 0) {
        self.name = name
        self.query = query
        self.filterList = filterList
        self.source = source
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.name)
            case 2: try decoder.decodeSingularStringField(value: &self.query)
            case 3: try decoder.decodeSingularStringField(value: &self.filterList)
            case 4: try decoder.decodeSingularInt64Field(value: &self.source)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.name.isEmpty { try visitor.visitSingularStringField(value: self.name, fieldNumber: 1) }
        if !self.query.isEmpty { try visitor.visitSingularStringField(value: self.query, fieldNumber: 2) }
        if !self.filterList.isEmpty { try visitor.visitSingularStringField(value: self.filterList, fieldNumber: 3) }
        if self.source != 0 { try visitor.visitSingularInt64Field(value: self.source, fieldNumber: 4) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkSavedSearch, rhs: TachibkSavedSearch) -> Bool {
        if lhs.name != rhs.name { return false }
        if lhs.query != rhs.query { return false }
        if lhs.filterList != rhs.filterList { return false }
        if lhs.source != rhs.source { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

struct TachibkFeed: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupFeed"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "source"),
        2: .same(proto: "global"),
        9: .same(proto: "savedSearch")
    ]

    var source: Int64 = 0
    var global: Bool = true
    var savedSearch: TachibkSavedSearch?
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularInt64Field(value: &self.source)
            case 2: try decoder.decodeSingularBoolField(value: &self.global)
            case 9: try decoder.decodeSingularMessageField(value: &self.savedSearch)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if self.source != 0 { try visitor.visitSingularInt64Field(value: self.source, fieldNumber: 1) }
        if self.global != true { try visitor.visitSingularBoolField(value: self.global, fieldNumber: 2) }
        if let v = self.savedSearch { try visitor.visitSingularMessageField(value: v, fieldNumber: 9) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkFeed, rhs: TachibkFeed) -> Bool {
        if lhs.source != rhs.source { return false }
        if lhs.global != rhs.global { return false }
        if lhs.savedSearch != rhs.savedSearch { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Preferences

struct TachibkPreferenceValue: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "PreferenceValue"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "intValue"),
        2: .same(proto: "longValue"),
        3: .same(proto: "floatValue"),
        4: .same(proto: "stringValue"),
        5: .same(proto: "boolValue"),
        6: .same(proto: "stringSetValue")
    ]

    var intValue: Int32 = 0
    var longValue: Int64 = 0
    var floatValue: Float = 0
    var stringValue: String = ""
    var boolValue: Bool = false
    var stringSetValue: [String] = []
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init(boolValue: Bool) {
        self.boolValue = boolValue
    }

    init(longValue: Int64) {
        self.longValue = longValue
    }

    init(floatValue: Float) {
        self.floatValue = floatValue
    }

    init(stringSetValue: [String]) {
        self.stringSetValue = stringSetValue
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularInt32Field(value: &self.intValue)
            case 2: try decoder.decodeSingularInt64Field(value: &self.longValue)
            case 3: try decoder.decodeSingularFloatField(value: &self.floatValue)
            case 4: try decoder.decodeSingularStringField(value: &self.stringValue)
            case 5: try decoder.decodeSingularBoolField(value: &self.boolValue)
            case 6: try decoder.decodeRepeatedStringField(value: &self.stringSetValue)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if self.intValue != 0 { try visitor.visitSingularInt32Field(value: self.intValue, fieldNumber: 1) }
        if self.longValue != 0 { try visitor.visitSingularInt64Field(value: self.longValue, fieldNumber: 2) }
        if self.floatValue != 0 { try visitor.visitSingularFloatField(value: self.floatValue, fieldNumber: 3) }
        if !self.stringValue.isEmpty { try visitor.visitSingularStringField(value: self.stringValue, fieldNumber: 4) }
        if self.boolValue { try visitor.visitSingularBoolField(value: self.boolValue, fieldNumber: 5) }
        if !self.stringSetValue.isEmpty { try visitor.visitRepeatedStringField(value: self.stringSetValue, fieldNumber: 6) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkPreferenceValue, rhs: TachibkPreferenceValue) -> Bool {
        if lhs.intValue != rhs.intValue { return false }
        if lhs.longValue != rhs.longValue { return false }
        if lhs.floatValue != rhs.floatValue { return false }
        if lhs.stringValue != rhs.stringValue { return false }
        if lhs.boolValue != rhs.boolValue { return false }
        if lhs.stringSetValue != rhs.stringSetValue { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

struct TachibkPreference: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupPreference"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "key"),
        2: .same(proto: "value")
    ]

    var key: String = ""
    var value: TachibkPreferenceValue?
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(key: String, value: TachibkPreferenceValue) {
        self.key = key
        self.value = value
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.key)
            case 2: try decoder.decodeSingularMessageField(value: &self.value)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.key.isEmpty { try visitor.visitSingularStringField(value: self.key, fieldNumber: 1) }
        if let v = self.value { try visitor.visitSingularMessageField(value: v, fieldNumber: 2) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkPreference, rhs: TachibkPreference) -> Bool {
        if lhs.key != rhs.key { return false }
        if lhs.value != rhs.value { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

struct TachibkSourcePreferences: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupSourcePreferences"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "sourceKey"),
        2: .same(proto: "prefs")
    ]

    var sourceKey: String = ""
    var prefs: [TachibkPreference] = []
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    init(sourceKey: String, prefs: [TachibkPreference] = []) {
        self.sourceKey = sourceKey
        self.prefs = prefs
    }

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.sourceKey)
            case 2: try decoder.decodeRepeatedMessageField(value: &self.prefs)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.sourceKey.isEmpty { try visitor.visitSingularStringField(value: self.sourceKey, fieldNumber: 1) }
        if !self.prefs.isEmpty { try visitor.visitRepeatedMessageField(value: self.prefs, fieldNumber: 2) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkSourcePreferences, rhs: TachibkSourcePreferences) -> Bool {
        if lhs.sourceKey != rhs.sourceKey { return false }
        if lhs.prefs != rhs.prefs { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

// MARK: - Merged references and custom buttons

struct TachibkMergedMangaReference: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupMergedMangaReference"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "isInfoManga"),
        2: .same(proto: "getChapterUpdates"),
        3: .same(proto: "chapterSortMode"),
        4: .same(proto: "chapterPriority"),
        5: .same(proto: "downloadChapters"),
        6: .same(proto: "mergeUrl"),
        7: .same(proto: "mangaUrl"),
        8: .same(proto: "mangaSourceId")
    ]

    var isInfoManga: Bool = false
    var getChapterUpdates: Bool = false
    var chapterSortMode: Int32 = 0
    var chapterPriority: Int32 = 0
    var downloadChapters: Bool = false
    var mergeURL: String = ""
    var mangaURL: String = ""
    var mangaSourceID: Int64 = 0
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularBoolField(value: &self.isInfoManga)
            case 2: try decoder.decodeSingularBoolField(value: &self.getChapterUpdates)
            case 3: try decoder.decodeSingularInt32Field(value: &self.chapterSortMode)
            case 4: try decoder.decodeSingularInt32Field(value: &self.chapterPriority)
            case 5: try decoder.decodeSingularBoolField(value: &self.downloadChapters)
            case 6: try decoder.decodeSingularStringField(value: &self.mergeURL)
            case 7: try decoder.decodeSingularStringField(value: &self.mangaURL)
            case 8: try decoder.decodeSingularInt64Field(value: &self.mangaSourceID)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if self.isInfoManga { try visitor.visitSingularBoolField(value: self.isInfoManga, fieldNumber: 1) }
        if self.getChapterUpdates { try visitor.visitSingularBoolField(value: self.getChapterUpdates, fieldNumber: 2) }
        if self.chapterSortMode != 0 { try visitor.visitSingularInt32Field(value: self.chapterSortMode, fieldNumber: 3) }
        if self.chapterPriority != 0 { try visitor.visitSingularInt32Field(value: self.chapterPriority, fieldNumber: 4) }
        if self.downloadChapters { try visitor.visitSingularBoolField(value: self.downloadChapters, fieldNumber: 5) }
        if !self.mergeURL.isEmpty { try visitor.visitSingularStringField(value: self.mergeURL, fieldNumber: 6) }
        if !self.mangaURL.isEmpty { try visitor.visitSingularStringField(value: self.mangaURL, fieldNumber: 7) }
        if self.mangaSourceID != 0 { try visitor.visitSingularInt64Field(value: self.mangaSourceID, fieldNumber: 8) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkMergedMangaReference, rhs: TachibkMergedMangaReference) -> Bool {
        if lhs.isInfoManga != rhs.isInfoManga { return false }
        if lhs.getChapterUpdates != rhs.getChapterUpdates { return false }
        if lhs.chapterSortMode != rhs.chapterSortMode { return false }
        if lhs.chapterPriority != rhs.chapterPriority { return false }
        if lhs.downloadChapters != rhs.downloadChapters { return false }
        if lhs.mergeURL != rhs.mergeURL { return false }
        if lhs.mangaURL != rhs.mangaURL { return false }
        if lhs.mangaSourceID != rhs.mangaSourceID { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}

struct TachibkCustomButton: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase, SwiftProtobuf._ProtoNameProviding, Sendable {
    static let protoMessageName: String = "BackupCustomButtons"
    static let _protobuf_nameMap: SwiftProtobuf._NameMap = [
        1: .same(proto: "name"),
        2: .same(proto: "isFavorite"),
        3: .same(proto: "sortIndex"),
        4: .same(proto: "content"),
        5: .same(proto: "longPressContent"),
        6: .same(proto: "onStartup")
    ]

    var name: String = ""
    var isFavorite: Bool = false
    var sortIndex: Int64 = 0
    var content: String = ""
    var longPressContent: String = ""
    var onStartup: String = ""
    var unknownFields = SwiftProtobuf.UnknownStorage()

    init() {}

    mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
        while let fieldNumber = try decoder.nextFieldNumber() {
            switch fieldNumber {
            case 1: try decoder.decodeSingularStringField(value: &self.name)
            case 2: try decoder.decodeSingularBoolField(value: &self.isFavorite)
            case 3: try decoder.decodeSingularInt64Field(value: &self.sortIndex)
            case 4: try decoder.decodeSingularStringField(value: &self.content)
            case 5: try decoder.decodeSingularStringField(value: &self.longPressContent)
            case 6: try decoder.decodeSingularStringField(value: &self.onStartup)
            default: break
            }
        }
    }

    func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
        if !self.name.isEmpty { try visitor.visitSingularStringField(value: self.name, fieldNumber: 1) }
        if self.isFavorite { try visitor.visitSingularBoolField(value: self.isFavorite, fieldNumber: 2) }
        if self.sortIndex != 0 { try visitor.visitSingularInt64Field(value: self.sortIndex, fieldNumber: 3) }
        if !self.content.isEmpty { try visitor.visitSingularStringField(value: self.content, fieldNumber: 4) }
        if !self.longPressContent.isEmpty {
            try visitor.visitSingularStringField(value: self.longPressContent, fieldNumber: 5)
        }
        if !self.onStartup.isEmpty { try visitor.visitSingularStringField(value: self.onStartup, fieldNumber: 6) }
        try unknownFields.traverse(visitor: &visitor)
    }

    static func == (lhs: TachibkCustomButton, rhs: TachibkCustomButton) -> Bool {
        if lhs.name != rhs.name { return false }
        if lhs.isFavorite != rhs.isFavorite { return false }
        if lhs.sortIndex != rhs.sortIndex { return false }
        if lhs.content != rhs.content { return false }
        if lhs.longPressContent != rhs.longPressContent { return false }
        if lhs.onStartup != rhs.onStartup { return false }
        if lhs.unknownFields != rhs.unknownFields { return false }
        return true
    }
}
