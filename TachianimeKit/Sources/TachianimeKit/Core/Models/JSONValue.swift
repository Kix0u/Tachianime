import CoreFoundation
import Foundation

/// A type-safe, Sendable JSON value used for settings, extension payloads and backups.
enum JSONValue: Codable, Hashable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// Converts a Foundation/JSONSerialization object into a JSONValue.
    init(any: Any) {
        guard let value = JSONValue.from(any: any) else {
            self = .null
            return
        }
        self = value
    }

    private static func from(any: Any) -> JSONValue? {
        if any is NSNull { return .null }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let doubleValue = number.doubleValue
            if doubleValue.isFinite, doubleValue == doubleValue.rounded(), abs(doubleValue) < 9_000_000_000_000_000 {
                return .int(number.intValue)
            }
            return .double(doubleValue)
        }
        if let string = any as? String { return .string(string) }
        if let array = any as? [Any] {
            return .array(array.compactMap { JSONValue.from(any: $0) })
        }
        if let dictionary = any as? [String: Any] {
            var result: [String: JSONValue] = [:]
            for (key, value) in dictionary {
                result[key] = JSONValue.from(any: value) ?? .null
            }
            return .object(result)
        }
        if let value = any as? JSONValue { return value }
        return .string(String(describing: any))
    }

    /// Converts to a Foundation object usable with JSONSerialization.
    var anyValue: Any {
        switch self {
        case let .string(value): return value
        case let .int(value): return value
        case let .double(value): return value
        case let .bool(value): return value
        case let .array(value): return value.map(\.anyValue)
        case let .object(value): return value.mapValues(\.anyValue)
        case .null: return NSNull()
        }
    }

    var stringValue: String? {
        switch self {
        case let .string(value): return value
        case let .int(value): return String(value)
        case let .double(value): return String(value)
        case let .bool(value): return value ? "true" : "false"
        default: return nil
        }
    }

    /// Converts a Double to Int without trapping on NaN, infinity or out-of-range values.
    static func safeInt(_ value: Double) -> Int? {
        guard value.isFinite,
              value >= -9_223_372_036_854_775_808.0,
              value < 9_223_372_036_854_775_808.0 else { return nil }
        return Int(value)
    }

    /// Parses an integer from a string, accepting decimal strings when they fit in Int.
    private static func safeInt(_ string: String) -> Int? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed) { return value }
        guard let doubleValue = Double(trimmed) else { return nil }
        return safeInt(doubleValue)
    }

    var intValue: Int? {
        switch self {
        case let .int(value): return value
        case let .double(value): return JSONValue.safeInt(value)
        case let .bool(value): return value ? 1 : 0
        case let .string(value): return JSONValue.safeInt(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .double(value): return value
        case let .int(value): return Double(value)
        case let .bool(value): return value ? 1 : 0
        case let .string(value): return Double(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case let .bool(value): return value
        case let .int(value): return value != 0
        case let .double(value): return value != 0
        case let .string(value):
            switch value.lowercased() {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: return nil
            }
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case let .object(value) = self { return value }
        return nil
    }

    var stringArrayValue: [String]? {
        switch self {
        case let .array(values):
            return values.compactMap { $0.stringValue }
        case let .string(value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return [] }
            return trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        default:
            return nil
        }
    }

    static func encodeToString(_ value: JSONValue) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeFromString(_ string: String?) -> JSONValue? {
        guard let string, let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}

// MARK: - Flexible decoding helpers

extension KeyedDecodingContainer {
    func flexibleString(_ key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value ? "true" : "false" }
        return nil
    }

    func flexibleNonEmptyString(_ key: Key) -> String? {
        guard let value = flexibleString(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    func flexibleInt(_ key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return JSONValue.safeInt(value) }
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value ? 1 : 0 }
        if let string = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            if let intValue = Int(trimmed) { return intValue }
            if let doubleValue = Double(trimmed) { return JSONValue.safeInt(doubleValue) }
        }
        return nil
    }

    func flexibleDouble(_ key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        if let string = try? decodeIfPresent(String.self, forKey: key) {
            let cleaned = string.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            if let doubleValue = Double(cleaned) { return doubleValue }
        }
        return nil
    }

    func flexibleBool(_ key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        if let string = try? decodeIfPresent(String.self, forKey: key) {
            switch string.lowercased() {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: return nil
            }
        }
        return nil
    }

    func flexibleStringArray(_ key: Key) -> [String]? {
        if let values = try? decodeIfPresent([String].self, forKey: key) { return values }
        if let value = try? decodeIfPresent(JSONValue.self, forKey: key) {
            if case .null = value { return nil }
            return value.stringArrayValue ?? []
        }
        return nil
    }

    func flexibleStringDictionary(_ key: Key) -> [String: String]? {
        if let values = try? decodeIfPresent([String: String].self, forKey: key) { return values }
        if let value = try? decodeIfPresent(JSONValue.self, forKey: key), let object = value.objectValue {
            var result: [String: String] = [:]
            for (name, item) in object {
                if let string = item.stringValue { result[name] = string }
            }
            return result
        }
        return nil
    }

    func flexibleDate(_ key: Key) -> Date? {
        if let string = flexibleString(key) { return DateParser.parse(string) }
        if let double = try? decodeIfPresent(Double.self, forKey: key) { return Date(timeIntervalSince1970: double) }
        return nil
    }
}

// MARK: - Date parsing

enum DateParser {
    static func parse(_ raw: String?) -> Date? {
        guard var string = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }

        if let numeric = Double(string) {
            if numeric > 10_000_000_000 { return Date(timeIntervalSince1970: numeric / 1000) }
            if numeric > 1_000_000_000 { return Date(timeIntervalSince1970: numeric) }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: string) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) { return date }

        if string.hasSuffix("Z"), !string.contains("T") {
            string.removeLast()
        }

        let formats = [
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd",
            "dd/MM/yyyy HH:mm",
            "dd/MM/yyyy",
            "dd MMM yyyy",
            "d MMMM yyyy",
            "MMMM d, yyyy",
            "EEE, dd MMM yyyy HH:mm:ss Z"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }

        // Relative dates such as "2 days ago", "il y a 3 heures" or "5 min ago".
        let lowered = string.lowercased()
        let patterns: [(keys: [String], seconds: Double)] = [
            (["second", "sec", "seconde"], 1),
            (["minute", "min"], 60),
            (["hour", "heure"], 3_600),
            (["day", "jour", "journée"], 86_400),
            (["week", "semaine"], 604_800),
            (["month", "mois"], 2_592_000),
            (["year", "an", "année"], 31_536_000)
        ]
        let number = lowered.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first ?? 1
        if lowered.contains("ago") || lowered.contains("il y a") || lowered.contains("hier") || lowered.contains("yesterday") {
            for pattern in patterns where pattern.keys.contains(where: { lowered.contains($0) }) {
                return Date().addingTimeInterval(-Double(number) * pattern.seconds)
            }
            if lowered.contains("yesterday") || lowered.contains("hier") {
                return Calendar.current.date(byAdding: .day, value: -1, to: Date())
            }
        }
        return nil
    }
}

// MARK: - JS output helpers

enum JSONCoding {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        // A fresh decoder per call keeps this helper safe to call from any concurrency domain.
        try JSONDecoder().decode(type, from: data)
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    static func string<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "null" }
        return String(data: data, encoding: .utf8) ?? "null"
    }
}
