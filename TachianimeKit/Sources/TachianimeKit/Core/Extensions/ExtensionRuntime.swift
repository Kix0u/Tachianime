import Foundation

// MARK: - Metadata

/// Metadata declared by an installed extension: name, version, language, latest flag and filters.
struct ExtensionMetadata: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var version: String
    var lang: String
    var baseUrl: String?
    var supportsLatest: Bool
    var filters: [FilterDefinition]

    init(
        id: String,
        name: String,
        version: String = "1.0.0",
        lang: String = "en",
        baseUrl: String? = nil,
        supportsLatest: Bool = false,
        filters: [FilterDefinition] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.lang = lang
        self.baseUrl = baseUrl
        self.supportsLatest = supportsLatest
        self.filters = filters
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.flexibleString(.id) ?? ""
        name = container.flexibleString(.name) ?? id
        version = container.flexibleString(.version) ?? "1.0.0"
        lang = container.flexibleString(.lang) ?? "en"
        baseUrl = container.flexibleString(.baseUrl)
        supportsLatest = container.flexibleBool(.supportsLatest) ?? false
        filters = (try? container.decodeIfPresent([FilterDefinition].self, forKey: .filters)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, lang, baseUrl, supportsLatest, filters
    }
}

// MARK: - Runtime

/// Facade over the embedded bjvm JVM runtime that runs every installed APK/DEX extension.
///
/// Each extension runs in its own `DalvikSession` on a dedicated serial background queue.
/// Native Android/JVM calls made by the translated bytecode are served by the iOS shims.
/// Every operation goes through `JvmExtensionRuntime`; no legacy interpreter path remains.
final class ExtensionRuntime: @unchecked Sendable {
    private let jvm: JvmExtensionRuntime

    init(database: AppDatabase) {
        self.jvm = JvmExtensionRuntime(database: database)
    }

    /// Calls an exported source operation (`popular`, `latest`, `search`, `details`, `episodes`, `videos`).
    func call(extension ext: InstalledExtension, method: String, arguments: [JSONValue]) async throws -> JSONValue {
        guard ext.kind == .dalvikAPK else {
            throw ExtensionError.runtime("Seules les extensions au format APK sont prises en charge.")
        }
        return try await jvm.call(extension: ext, method: method, arguments: arguments)
    }

    /// Loads the extension (if needed) and returns its declared metadata and filters.
    func metadata(for ext: InstalledExtension) async throws -> ExtensionMetadata {
        guard ext.kind == .dalvikAPK else {
            throw ExtensionError.runtime("Seules les extensions au format APK sont prises en charge.")
        }
        return try await jvm.metadata(for: ext)
    }

    /// Validates a freshly downloaded APK before installation. Nothing is cached.
    func validate(apkData: Data, expectedId: String?) async throws -> DalvikValidation {
        try await jvm.validate(apkData: apkData, expectedId: expectedId)
    }

    /// Returns the dynamic preference fields declared by `setupPreferenceScreen`.
    func preferenceFields(extensionId: String) async throws -> [ExtensionPreferenceField] {
        try await jvm.preferenceFields(extensionId: extensionId)
    }

    // MARK: Cache control

    func invalidate(extensionId: String) {
        jvm.invalidate(extensionId: extensionId)
    }

    func prune(keeping extensionIds: Set<String>) {
        jvm.prune(keeping: extensionIds)
    }

    func invalidateAll() {
        jvm.invalidateAll()
    }
}
