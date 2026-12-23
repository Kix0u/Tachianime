import CoreFoundation
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Internal error thrown by tracker clients. TrackerManager maps it to `TrackerError`.
struct TrackerAPIFailure: Error, Sendable {
    let statusCode: Int
    let message: String
}

struct TrackerCredentials: Codable, Hashable, Sendable {
    var clientId: String
    var clientSecret: String?

    init(clientId: String = "", clientSecret: String? = nil) {
        self.clientId = clientId
        self.clientSecret = clientSecret
    }
}

struct TrackerOAuthRequest: Sendable {
    var url: URL
    var codeVerifier: String?
    var state: String?
}

enum TrackerHTTP {
    static let userAgent = "Tachianime/1.0 (iOS)"

    static func request(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 25
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    static func bearerHeaders(_ token: String, extra: [String: String] = [:]) -> [String: String] {
        var headers = extra
        headers["Authorization"] = "Bearer \(token)"
        return headers
    }

    /// Sends a request and throws `TrackerAPIFailure` for non-2xx responses or `TrackerError.network` for transport errors.
    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let failure as TrackerAPIFailure {
            throw failure
        } catch let error as TrackerError {
            throw error
        } catch {
            throw TrackerError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw TrackerError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw TrackerAPIFailure(
                statusCode: http.statusCode,
                message: errorMessage(from: data, status: http.statusCode)
            )
        }
        return (data, http)
    }

    static func jsonObject(from data: Data) throws -> [String: Any] {
        if data.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw TrackerError.invalidResponse
        }
        return dictionary
    }

    static func jsonArray(from data: Data) throws -> [Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [Any] else {
            throw TrackerError.invalidResponse
        }
        return array
    }

    static func jsonData(_ object: Any) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: object)
        } catch {
            throw TrackerError.invalidResponse
        }
    }

    static func formEncoded(_ params: [String: String]) -> Data {
        // Strict RFC 3986 unreserved ASCII characters: safe for application/x-www-form-urlencoded values.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = params.map { pair -> String in
            let key = pair.key
            let value = pair.value
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    static func errorMessage(from data: Data, status: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errors = object.trArray("errors"), !errors.isEmpty {
                let messages: [String] = errors.compactMap { item in
                    if let dictionary = item as? [String: Any] {
                        return dictionary.trString("message") ?? dictionary.trString("detail") ?? dictionary.trString("title")
                    }
                    if let text = item as? String { return text }
                    return nil
                }
                if !messages.isEmpty {
                    return "HTTP \(status) : " + messages.joined(separator: " · ")
                }
            }
            let base = object.trString("error") ?? object.trString("error_code")
            let description = object.trString("error_description") ?? object.trString("message") ?? object.trString("hint")
            if let base, !base.isEmpty {
                if let description, !description.isEmpty, description != base {
                    return "HTTP \(status) : \(base) — \(description)"
                }
                return "HTTP \(status) : \(base)"
            }
            if let description, !description.isEmpty {
                return "HTTP \(status) : \(description)"
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            let stripped = text
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                return "HTTP \(status) : \(String(stripped.prefix(200)))"
            }
        }
        return "HTTP \(status)"
    }
}

extension URL {
    /// Appends query items while keeping existing ones.
    func appendingTrackerQuery(_ items: [URLQueryItem]) -> URL {
        guard !items.isEmpty, var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        var existing = components.queryItems ?? []
        existing.append(contentsOf: items)
        components.queryItems = existing
        return components.url ?? self
    }
}

extension Dictionary where Key == String, Value == Any {
    func trString(_ key: String) -> String? {
        guard let value = self[key] else { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        return nil
    }

    func trInt(_ key: String) -> Int? {
        guard let value = self[key], !(value is NSNull) else { return nil }
        if let int = value as? Int { return int }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? 1 : 0 }
            return number.intValue
        }
        if let string = value as? String {
            if let int = Int(string) { return int }
            if let double = Double(string) { return Int(double) }
        }
        return nil
    }

    func trDouble(_ key: String) -> Double? {
        guard let value = self[key], !(value is NSNull) else { return nil }
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    func trBool(_ key: String) -> Bool? {
        guard let value = self[key], !(value is NSNull) else { return nil }
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    func trDict(_ key: String) -> [String: Any]? {
        self[key] as? [String: Any]
    }

    func trArray(_ key: String) -> [Any]? {
        self[key] as? [Any]
    }
}

enum TrackerDate {
    static func parseDay(_ raw: String?) -> Date? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.count > 10 { value = String(value.prefix(10)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: value) { return date }
        formatter.dateFormat = "yyyy-MM"
        if let date = formatter.date(from: value) { return date }
        formatter.dateFormat = "yyyy"
        return formatter.date(from: value)
    }

    static func dayString(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func isoString(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func year(from raw: String?) -> Int? {
        guard let raw, raw.count >= 4 else { return nil }
        return Int(raw.prefix(4))
    }
}

enum TrackerPKCE {
    static func randomString(length: Int = 64) -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var generator = SystemRandomNumberGenerator()
        var result = ""
        result.reserveCapacity(length)
        for _ in 0..<length {
            let index = Int.random(in: 0..<characters.count, using: &generator)
            result.append(characters[index])
        }
        return result
    }

    static func challengeS256(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).trackerBase64URLEncoded()
    }
}

extension Data {
    func trackerBase64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum TrackerCallback {
    /// Reads parameters from both the query string and the fragment of an OAuth callback URL.
    static func parameters(from url: URL) -> [String: String] {
        var result: [String: String] = [:]
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return result }
        for item in components.queryItems ?? [] {
            if let value = item.value { result[item.name] = value }
        }
        if let fragment = components.fragment, !fragment.isEmpty {
            var fragmentComponents = URLComponents()
            fragmentComponents.query = fragment
            for item in fragmentComponents.queryItems ?? [] {
                if let value = item.value { result[item.name] = value }
            }
        }
        return result
    }
}

enum TrackerJSON {
    static func parseDateValue(_ any: Any?) -> Date? {
        guard let any else { return nil }
        if let number = any as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        if let string = any as? String {
            if let day = TrackerDate.parseDay(string) { return day }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: string) { return date }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: string)
        }
        return nil
    }

    static func numericId(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String { return string.isEmpty ? nil : string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}
