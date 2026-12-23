import CryptoKit
import Foundation

/// Helpers for extension repositories: URL normalization, resource lookup, hashing and downloads.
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

    /// Resolves an extension `script` value against the repository index URL.
    static func resolveScriptURL(script: String, repositoryURL: String) -> URL? {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return absolute
        }
        guard let base = URL(string: repositoryURL) else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    static func resolveScriptURLString(script: String, repositoryURL: String) -> String? {
        if script.hasPrefix("bundled://") { return script }
        return resolveScriptURL(script: script, repositoryURL: repositoryURL)?.absoluteString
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
        request.setValue(SyncHTTPClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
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

    static func fetchText(from url: URL, headers: [String: String] = [:], timeout: TimeInterval = 30) async throws -> String {
        let data = try await fetchData(from: url, headers: headers, timeout: timeout)
        guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtensionError.invalidScript("Le fichier téléchargé est vide ou illisible.")
        }
        return text
    }

    // MARK: - Bundled resources

    /// Locates a file bundled in `Resources/ExtensionRepo` regardless of how SwiftPM flattened it.
    static func bundledResourceURL(named fileName: String) -> URL? {
        let safeName = (fileName as NSString).lastPathComponent
        guard !safeName.isEmpty else { return nil }

        if let resourceRoot = Bundle.module.resourceURL {
            let candidates = [
                resourceRoot.appendingPathComponent("ExtensionRepo").appendingPathComponent(safeName),
                resourceRoot.appendingPathComponent(safeName),
                resourceRoot.appendingPathComponent("Resources/ExtensionRepo").appendingPathComponent(safeName)
            ]
            for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        let nsName = safeName as NSString
        let base = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        if let url = Bundle.module.url(forResource: base, withExtension: ext, subdirectory: "ExtensionRepo") {
            return url
        }
        if let url = Bundle.module.url(forResource: base, withExtension: ext) {
            return url
        }
        return nil
    }

    static func loadBundledIndex() throws -> RepositoryIndex {
        guard let url = bundledResourceURL(named: "index.min.json") else {
            throw ExtensionError.notFound("index du dépôt de démonstration")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ExtensionError.decoding("Index du dépôt de démonstration illisible : \(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(RepositoryIndex.self, from: data)
        } catch {
            throw ExtensionError.decoding("Index du dépôt de démonstration invalide : \(error.localizedDescription)")
        }
    }

    static func loadBundledCode(fileName: String) throws -> String {
        let safeName = (fileName as NSString).lastPathComponent
        guard let url = bundledResourceURL(named: safeName) else {
            throw ExtensionError.notFound("script embarqué \(safeName)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ExtensionError.invalidScript("Script embarqué illisible : \(safeName)")
        }
        guard let code = String(data: data, encoding: .utf8), !code.isEmpty else {
            throw ExtensionError.invalidScript("Script embarqué vide : \(safeName)")
        }
        return code
    }
}
