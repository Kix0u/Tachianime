import CryptoKit
import Foundation

/// Helpers for extension repositories: URL normalization, APK lookup, hashing and downloads.
enum ExtensionRepositoryService {
    // MARK: - URL helpers

    static func normalizeRepositoryURL(_ raw: String) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") {
            value = "https://" + value
        }
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Resolves an APK path from a repository index. Absolute URLs are kept as-is,
    /// relative paths resolve against the index directory and bare file names resolve
    /// inside the `apk/` directory that sits next to `index.min.json`.
    static func resolveAPKURL(apk: String, repositoryURL: String) -> URL? {
        let trimmed = apk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed),
           let scheme = absolute.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return absolute
        }
        guard let base = URL(string: repositoryURL) else { return nil }
        let directory = base.deletingLastPathComponent()
        if trimmed.contains("/") {
            return URL(string: trimmed, relativeTo: directory)?.absoluteURL
        }
        if let inAPKFolder = URL(string: "apk/" + trimmed, relativeTo: directory)?.absoluteURL {
            return inAPKFolder
        }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    // MARK: - Hashing

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    // MARK: - Async download

    static func fetchData(from url: URL, headers: [String: String] = [:], timeout: TimeInterval = 30) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(DalvikPlatformSupport.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("fr-FR,fr;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        for (name, value) in headers where !name.isEmpty {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 10
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = .shared
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ExtensionError.network("Réponse HTTP invalide pour \(url.absoluteString).")
            }
            guard (200...299).contains(http.statusCode) else {
                throw ExtensionError.network("HTTP \(http.statusCode) pour \(url.absoluteString).")
            }
            return data
        } catch let error as ExtensionError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw ExtensionError.cancelled
        } catch {
            throw ExtensionError.network(error.localizedDescription)
        }
    }
}
