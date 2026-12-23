import CDalvikVM
import Foundation

// MARK: - Errors

enum DalvikError: LocalizedError, Sendable {
    case invalidAPK(String)
    case missingDEX(String)
    case invalidDEX(String)
    case classNotFound(String)
    case methodNotFound(String)
    case runtime(String)
    case unsupported(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .invalidAPK(reason): return "Archive APK invalide : \(reason)"
        case let .missingDEX(reason): return "Aucun bytecode DEX trouvé dans l'archive : \(reason)"
        case let .invalidDEX(reason): return "Fichier DEX illisible : \(reason)"
        case let .classNotFound(name): return "Classe d'extension introuvable : \(name)"
        case let .methodNotFound(signature): return "Méthode native non prise en charge : \(signature)"
        case let .runtime(reason): return "Erreur d'exécution du moteur Dalvik : \(reason)"
        case let .unsupported(reason): return "Fonction non prise en charge par le moteur Dalvik : \(reason)"
        case .cancelled: return "Opération annulée"
        }
    }
}

// MARK: - Value kinds

enum DVKind {
    static let void: Int32 = 0
    static let int: Int32 = 1
    static let long: Int32 = 2
    static let float: Int32 = 3
    static let double: Int32 = 4
    static let object: Int32 = 5
    static let boolean: Int32 = 6
    static let byte: Int32 = 7
    static let char: Int32 = 8
    static let short: Int32 = 9
}

/// Swift mirror of the C `dv_value` struct.
struct DVValue: Equatable, Sendable {
    var kind: Int32
    var i: Int32
    var j: Int64
    var f: Float
    var d: Double
    var ref: UInt32

    init(kind: Int32 = 0, i: Int32 = 0, j: Int64 = 0, f: Float = 0, d: Double = 0, ref: UInt32 = 0) {
        self.kind = kind
        self.i = i
        self.j = j
        self.f = f
        self.d = d
        self.ref = ref
    }

    init(_ raw: dv_value) {
        self.init(kind: raw.kind, i: raw.i, j: raw.j, f: raw.f, d: raw.d, ref: raw.ref)
    }

    var cValue: dv_value {
        dv_value(kind: kind, i: i, j: j, f: f, d: d, ref: ref)
    }

    static let void = DVValue(kind: DVKind.void)
    static let nullObject = DVValue(kind: DVKind.object, ref: 0)

    static func int(_ value: Int) -> DVValue {
        DVValue(kind: DVKind.int, i: Int32(truncatingIfNeeded: value), j: Int64(value))
    }

    static func int32(_ value: Int32) -> DVValue {
        DVValue(kind: DVKind.int, i: value, j: Int64(value))
    }

    static func long(_ value: Int64) -> DVValue {
        DVValue(kind: DVKind.long, j: value)
    }

    static func float(_ value: Float) -> DVValue {
        DVValue(kind: DVKind.float, f: value)
    }

    static func double(_ value: Double) -> DVValue {
        DVValue(kind: DVKind.double, d: value)
    }

    static func bool(_ value: Bool) -> DVValue {
        DVValue(kind: DVKind.boolean, i: value ? 1 : 0, j: value ? 1 : 0)
    }

    static func object(_ ref: UInt32) -> DVValue {
        DVValue(kind: DVKind.object, ref: ref)
    }

    var isVoid: Bool { kind == DVKind.void }
    var isNullObject: Bool { kind == DVKind.object && ref == 0 }

    /// Saturating float/double to Int32 conversion (never traps on NaN, infinity or overflow).
    private static func safeInt32(_ value: Double) -> Int32 {
        if value.isNaN { return 0 }
        if value >= Double(Int32.max) { return Int32.max }
        if value <= Double(Int32.min) { return Int32.min }
        return Int32(value)
    }

    /// Saturating float/double to Int64 conversion (never traps on NaN, infinity or overflow).
    private static func safeInt64(_ value: Double) -> Int64 {
        if value.isNaN { return 0 }
        if value >= 9_223_372_036_854_775_808.0 { return Int64.max }
        if value <= -9_223_372_036_854_775_808.0 { return Int64.min }
        return Int64(value)
    }

    var intValue: Int32 {
        switch kind {
        case DVKind.long: return Int32(truncatingIfNeeded: j)
        case DVKind.float: return Self.safeInt32(Double(f))
        case DVKind.double: return Self.safeInt32(d)
        case DVKind.boolean, DVKind.byte, DVKind.char, DVKind.short, DVKind.int: return i
        case DVKind.object: return Int32(truncatingIfNeeded: ref)
        default: return i
        }
    }

    var longValue: Int64 {
        switch kind {
        case DVKind.long: return j
        case DVKind.float: return Self.safeInt64(Double(f))
        case DVKind.double: return Self.safeInt64(d)
        case DVKind.boolean, DVKind.byte, DVKind.char, DVKind.short, DVKind.int: return Int64(i)
        case DVKind.object: return Int64(ref)
        default: return j
        }
    }

    var floatValue: Float {
        switch kind {
        case DVKind.float: return f
        case DVKind.double: return Float(d)
        case DVKind.long: return Float(j)
        default: return Float(i)
        }
    }

    var doubleValue: Double {
        switch kind {
        case DVKind.double: return d
        case DVKind.float: return Double(f)
        case DVKind.long: return Double(j)
        default: return Double(i)
        }
    }

    var boolValue: Bool {
        switch kind {
        case DVKind.long: return j != 0
        case DVKind.float: return f != 0
        case DVKind.double: return d != 0
        case DVKind.object: return ref != 0
        default: return i != 0
        }
    }
}

// MARK: - Display name sanitizing

enum ExtensionNaming {
    /// Removes legacy upstream brand prefixes from names shown in the interface.
    static func sanitizeDisplayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = trimmed.range(of: ":") else { return trimmed }
        let prefix = trimmed[..<separator.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
        let remainder = trimmed[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remainder.isEmpty else { return trimmed }
        let blocked = [
            ["ani", "yomi"].joined(),
            ["tachi", "yomi"].joined(),
            ["tachi", "manga"].joined()
        ]
        if blocked.contains(prefix) {
            return remainder
        }
        return trimmed
    }
}

// MARK: - Host and isolated preferences

/// Shared host state given to native shims for one extension session.
final class DalvikShimHost: @unchecked Sendable {
    let database: AppDatabase
    let extensionId: String
    let preferences: DalvikPreferenceStore
    /// Translations extracted from `assets/i18n/*.properties` (locale -> key -> value).
    let i18n: [String: [String: String]]
    /// Launcher icon bytes extracted from the APK, when present.
    let iconData: Data?

    init(
        database: AppDatabase,
        extensionId: String,
        i18n: [String: [String: String]] = [:],
        iconData: Data? = nil
    ) {
        self.database = database
        self.extensionId = extensionId
        self.preferences = DalvikPreferenceStore(database: database, extensionId: extensionId)
        self.i18n = i18n
        self.iconData = iconData
    }
}

/// SharedPreferences-compatible storage isolated per extension package name.
///
/// Values live in a dedicated `UserDefaults` suite (`app.tachianime.extension.<pkgName>`),
/// encoded as one JSON blob so arrays, booleans and numbers keep their exact types.
/// Existing rows of the `extension_preferences` table seed the suite on first access and
/// writes are mirrored back so database backups keep carrying the preferences.
final class DalvikPreferenceStore: @unchecked Sendable {
    let database: AppDatabase
    let extensionId: String
    let suiteName: String

    private let defaults: UserDefaults
    private let lock = NSLock()
    private static let storageKey = "values"

    init(database: AppDatabase, extensionId: String) {
        self.database = database
        self.extensionId = extensionId
        let safeId = extensionId.isEmpty ? "default" : extensionId
        self.suiteName = "app.tachianime.extension.\(safeId)"
        self.defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    func all() -> [String: JSONValue] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked(seedFromDatabase: true)
    }

    func value(forKey key: String) -> JSONValue? {
        all()[key]
    }

    func setValue(_ value: JSONValue?, forKey key: String) {
        guard !key.isEmpty else { return }
        lock.lock()
        var values = loadLocked(seedFromDatabase: true)
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
        saveLocked(values)
        lock.unlock()
        try? database.setExtensionPreference(extensionId: extensionId, key: key, value: value)
    }

    func removeValue(forKey key: String) {
        setValue(nil, forKey: key)
    }

    func clear() {
        lock.lock()
        defaults.removeObject(forKey: Self.storageKey)
        lock.unlock()
        defaults.removePersistentDomain(forName: suiteName)
        try? database.deleteExtensionPreferences(extensionId: extensionId)
    }

    private func loadLocked(seedFromDatabase: Bool) -> [String: JSONValue] {
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            return decoded
        }
        guard seedFromDatabase,
              let legacy = try? database.extensionPreferences(extensionId: extensionId),
              !legacy.isEmpty else {
            return [:]
        }
        saveLocked(legacy)
        return legacy
    }

    private func saveLocked(_ values: [String: JSONValue]) {
        if let data = try? JSONEncoder().encode(values) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    func string(_ key: String, default defaultValue: String? = nil) -> String? {
        if let value = value(forKey: key)?.stringValue { return value }
        return defaultValue
    }

    func bool(_ key: String, default defaultValue: Bool = false) -> Bool {
        if let value = value(forKey: key), let parsed = value.boolValue { return parsed }
        return defaultValue
    }

    func int(_ key: String, default defaultValue: Int = 0) -> Int {
        value(forKey: key)?.intValue ?? defaultValue
    }

    func long(_ key: String, default defaultValue: Int64 = 0) -> Int64 {
        guard let value = value(forKey: key) else { return defaultValue }
        switch value {
        case let .int(raw):
            return Int64(raw)
        case let .double(raw):
            if raw.isNaN { return defaultValue }
            if raw >= 9_223_372_036_854_775_808.0 { return Int64.max }
            if raw <= -9_223_372_036_854_775_808.0 { return Int64.min }
            return Int64(raw)
        case let .string(raw):
            return Int64(raw) ?? defaultValue
        case let .bool(raw):
            return raw ? 1 : 0
        default:
            return defaultValue
        }
    }

    func float(_ key: String, default defaultValue: Float = 0) -> Float {
        Float(value(forKey: key)?.doubleValue ?? Double(defaultValue))
    }

    func setString(_ value: String, forKey key: String) {
        setValue(.string(value), forKey: key)
    }

    func setBool(_ value: Bool, forKey key: String) {
        setValue(.bool(value), forKey: key)
    }

    func setInt(_ value: Int, forKey key: String) {
        setValue(.int(value), forKey: key)
    }

    func setLong(_ value: Int64, forKey key: String) {
        setValue(.int(Int(value)), forKey: key)
    }

    func setFloat(_ value: Float, forKey key: String) {
        setValue(.double(Double(value)), forKey: key)
    }

    func setStringSet(_ values: [String], forKey key: String) {
        setValue(.array(values.map { .string($0) }), forKey: key)
    }

    func stringSet(_ key: String) -> [String]? {
        value(forKey: key)?.stringArrayValue
    }
}
