import CryptoKit
import Foundation
import JavaScriptCore

// MARK: - Metadata

/// Metadata declared by an extension script through `registerExtension({...})`.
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

/// Hosts the JavaScriptCore runtime of every installed extension.
///
/// Each extension runs on its own serial background queue with a dedicated `JSContext`.
/// Host bridge functions are synchronous from JavaScript's point of view: they block the
/// extension's background thread (never the main thread) until the native work completes.
final class ExtensionRuntime: @unchecked Sendable {
    private let database: AppDatabase
    private let lock = NSLock()
    private var sessions: [String: ExtensionSession] = [:]
    private let dalvik: DalvikRuntime

    init(database: AppDatabase) {
        self.database = database
        self.dalvik = DalvikRuntime(database: database)
    }

    /// Calls an exported function of the extension script (`popular`, `search`, `details`, ...).
    func call(extension ext: InstalledExtension, method: String, arguments: [JSONValue]) async throws -> JSONValue {
        if ext.kind == .dalvikAPK {
            return try await dalvik.call(extension: ext, method: method, arguments: arguments)
        }
        let session = session(for: ext)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            session.queue.async {
                do {
                    let value = try session.invoke(method: method, arguments: arguments)
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Loads the script (if needed) and returns its declared metadata and filters.
    func metadata(for ext: InstalledExtension) async throws -> ExtensionMetadata {
        if ext.kind == .dalvikAPK {
            return try await dalvik.metadata(for: ext)
        }
        let session = session(for: ext)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ExtensionMetadata, Error>) in
            session.queue.async {
                do {
                    let meta = try session.metadata()
                    continuation.resume(returning: meta)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Validates a script before installation. Nothing is cached.
    func validate(code: String, expectedId: String?) async throws -> ExtensionMetadata {
        let scope = "__validation_\(UUID().uuidString)"
        let session = ExtensionSession(
            extensionId: expectedId?.isEmpty == false ? (expectedId ?? "validation") : "validation",
            preferenceScope: scope,
            code: code,
            database: database
        )
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ExtensionMetadata, Error>) in
            let database = self.database
            session.queue.async {
                defer { try? database.deleteExtensionPreferences(extensionId: scope) }
                do {
                    let meta = try session.metadata()
                    if let expectedId, !expectedId.isEmpty {
                        if meta.id.isEmpty {
                            continuation.resume(throwing: ExtensionError.invalidScript("Le script ne déclare pas d'identifiant (id)."))
                            return
                        }
                        if meta.id != expectedId {
                            continuation.resume(throwing: ExtensionError.invalidScript("L'identifiant du script (« \(meta.id) ») ne correspond pas à celui du dépôt (« \(expectedId) »)."))
                            return
                        }
                    }
                    if meta.id.isEmpty {
                        continuation.resume(throwing: ExtensionError.invalidScript("Le script ne déclare pas d'identifiant (id)."))
                        return
                    }
                    continuation.resume(returning: meta)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Validates a downloaded APK before installation. Nothing is cached.
    func validateAPK(apkData: Data, expectedId: String?) async throws -> DalvikValidation {
        try await dalvik.validate(apkData: apkData, expectedId: expectedId)
    }

    /// Dynamic preference form exposed by an extension (`setupPreferenceScreen`).
    func preferenceFields(extensionId ext: InstalledExtension) async throws -> [ExtensionPreferenceField] {
        guard ext.kind == .dalvikAPK else { return [] }
        return try await dalvik.preferenceFields(extensionId: ext.id)
    }

    func invalidate(extensionId: String) {
        lock.lock()
        let removed = sessions.removeValue(forKey: extensionId)
        lock.unlock()
        _ = removed
        dalvik.invalidate(extensionId: extensionId)
    }

    /// Drops cached sessions of extensions that no longer exist (for example after a backup restore).
    func prune(keeping extensionIds: Set<String>) {
        lock.lock()
        sessions = sessions.filter { extensionIds.contains($0.key) }
        lock.unlock()
        dalvik.prune(keeping: extensionIds)
    }

    func invalidateAll() {
        lock.lock()
        sessions.removeAll()
        lock.unlock()
        dalvik.invalidateAll()
    }

    private func session(for ext: InstalledExtension) -> ExtensionSession {
        let hash = ExtensionSession.codeHash(ext.code)
        lock.lock()
        if let existing = sessions[ext.id], existing.codeHash == hash {
            lock.unlock()
            return existing
        }
        let session = ExtensionSession(
            extensionId: ext.id,
            preferenceScope: ext.id,
            code: ext.code,
            codeHash: hash,
            database: database
        )
        sessions[ext.id] = session
        lock.unlock()
        return session
    }

    // MARK: Envelopes

    static func successEnvelope(_ value: JSONValue) -> String {
        JSONValue.encodeToString(.object(["ok": .bool(true), "value": value])) ?? "{\"ok\":true,\"value\":null}"
    }

    static func failureEnvelope(_ message: String) -> String {
        let safe = message.isEmpty ? "Erreur native inconnue" : message
        return JSONValue.encodeToString(.object(["ok": .bool(false), "error": .string(safe)])) ?? "{\"ok\":false,\"error\":\"Erreur native inconnue\"}"
    }
}

// MARK: - Session

/// One `JSContext` bound to one extension. Every method must run on `queue`.
final class ExtensionSession: @unchecked Sendable {
    let extensionId: String
    let preferenceScope: String
    let code: String
    let codeHash: String
    let queue: DispatchQueue

    private let database: AppDatabase
    private let htmlBridge = HTMLBridge()
    private var context: JSContext?
    private var loadedHash: String?
    private var errorBox: JSExceptionBox?
    private var cachedMetadata: ExtensionMetadata?

    init(extensionId: String, preferenceScope: String, code: String, codeHash: String? = nil, database: AppDatabase) {
        self.extensionId = extensionId
        self.preferenceScope = preferenceScope
        self.code = code
        self.codeHash = codeHash ?? ExtensionSession.codeHash(code)
        self.database = database
        let safeLabel = String(extensionId.map { character in
            character.isLetter || character.isNumber ? character : "_"
        })
        self.queue = DispatchQueue(label: "app.tachianime.extension.\(safeLabel)", qos: .userInitiated)
    }

    static func codeHash(_ code: String) -> String {
        let digest = SHA256.hash(data: Data(code.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Loading

    func metadata() throws -> ExtensionMetadata {
        let ctx = try ensureLoaded()
        return try readMetadata(context: ctx)
    }

    func invoke(method: String, arguments: [JSONValue]) throws -> JSONValue {
        let ctx = try ensureLoaded()
        htmlBridge.reset()
        guard let box = errorBox else {
            throw ExtensionError.runtime("Session JavaScript non initialisée.")
        }
        box.reset()

        let argsValue = JSONValue.array(arguments)
        guard let argsData = try? JSONEncoder().encode(argsValue),
              let argsJSON = String(data: argsData, encoding: .utf8) else {
            throw ExtensionError.runtime("Arguments d'extension invalides.")
        }
        ctx.setObject(argsJSON, forKeyedSubscript: "__tachianimeArgs" as NSString)

        let escapedMethod = method
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "__tachianimeInvoke(\"\(escapedMethod)\", __tachianimeArgs)"
        let result = ctx.evaluateScript(script)

        if let message = box.consume() {
            throw ExtensionError.runtime(message)
        }
        guard let result, !result.isUndefined, !result.isNull else {
            return .null
        }
        guard let json: String = result.toString() else {
            throw ExtensionError.runtime("Résultat JavaScript illisible pour « \(method) ».")
        }
        guard let value = JSONValue.decodeFromString(json) else {
            throw ExtensionError.runtime("Résultat JSON invalide pour « \(method) ».")
        }
        return value
    }

    private func ensureLoaded() throws -> JSContext {
        if let context, loadedHash == codeHash {
            return context
        }
        // Rebuild from scratch when the script changed.
        context = nil
        loadedHash = nil
        cachedMetadata = nil
        htmlBridge.reset()

        guard let ctx = JSContext() else {
            throw ExtensionError.runtime("Impossible de créer un contexte JavaScript.")
        }
        let box = JSExceptionBox()
        ctx.exceptionHandler = { _, exception in
            let description: String
            if let exception, let text = exception.toString(), !text.isEmpty {
                description = text
            } else {
                description = "Erreur JavaScript inconnue."
            }
            box.message = description
        }
        errorBox = box

        let block: @convention(block) (String, String) -> String = { [weak self] action, payloadJSON in
            guard let self else {
                return ExtensionRuntime.failureEnvelope("Session d'extension fermée.")
            }
            return self.handleNativeCall(action: action, payloadJSON: payloadJSON)
        }
        ctx.setObject(unsafeBitCast(block, to: AnyObject.self), forKeyedSubscript: "__tachianimeNativeCall" as NSString)

        // 1. Bootstrap: host-facing JS API (http, html, webview, crypto, preferences, utils).
        ctx.evaluateScript(Self.bootstrapScript)
        if let message = box.consume() {
            throw ExtensionError.invalidScript("Initialisation du moteur JavaScript : \(message)")
        }

        // 2. Extension script, wrapped so top-level exceptions are captured cleanly.
        let wrapped = """
        (function () {
          try {
        \(code)
          } catch (e) {
            globalThis.__tachianimeLoadError = String((e && e.stack) || e);
          }
        })();
        if (!globalThis.__tachianimeDefinition && globalThis.extension && typeof globalThis.extension === 'object') {
          globalThis.__tachianimeDefinition = globalThis.extension;
        }
        """
        ctx.evaluateScript(wrapped)
        if let message = box.consume() {
            throw ExtensionError.invalidScript("Exécution du script : \(message)")
        }
        if let value = ctx.evaluateScript("globalThis.__tachianimeLoadError || ''"), let loadError: String = value.toString(), !loadError.isEmpty {
            throw ExtensionError.invalidScript(loadError)
        }
        let hasDefinition = ctx.evaluateScript("!!globalThis.__tachianimeDefinition")?.toBool() ?? false
        guard hasDefinition else {
            throw ExtensionError.invalidScript("Le script n'appelle pas registerExtension({ ... }).")
        }

        // 3. Metadata validation.
        let meta = try readMetadata(context: ctx, box: box)
        guard !meta.id.isEmpty else {
            throw ExtensionError.invalidScript("Le script ne déclare pas d'identifiant (id).")
        }
        cachedMetadata = meta
        self.context = ctx
        loadedHash = codeHash
        return ctx
    }

    private func readMetadata(context ctx: JSContext, box: JSExceptionBox? = nil) throws -> ExtensionMetadata {
        let activeBox = box ?? errorBox
        activeBox?.reset()
        let value = ctx.evaluateScript("__tachianimeMetadata()")
        if let message = activeBox?.consume() {
            throw ExtensionError.runtime(message)
        }
        guard let value, let json: String = value.toString(), let data = json.data(using: .utf8) else {
            throw ExtensionError.invalidScript("Métadonnées d'extension illisibles.")
        }
        do {
            return try JSONDecoder().decode(ExtensionMetadata.self, from: data)
        } catch {
            throw ExtensionError.invalidScript("Métadonnées d'extension invalides : \(error.localizedDescription)")
        }
    }

    // MARK: Native dispatch

    private func handleNativeCall(action: String, payloadJSON: String) -> String {
        let payload = JSONValue.decodeFromString(payloadJSON)?.objectValue ?? [:]
        do {
            let value = try performNative(action: action, payload: payload)
            return ExtensionRuntime.successEnvelope(value)
        } catch let error as ExtensionError {
            return ExtensionRuntime.failureEnvelope(error.localizedDescription)
        } catch {
            return ExtensionRuntime.failureEnvelope(error.localizedDescription)
        }
    }

    private func performNative(action: String, payload: [String: JSONValue]) throws -> JSONValue {
        switch action {
        case "http.request":
            return try performHTTP(payload: payload)
        case "webview.solve":
            return try performWebView(payload: payload)
        case "crypto.hash":
            return try performHash(payload: payload)
        case "crypto.hmacSHA256":
            return try performHMAC(payload: payload)
        case "crypto.base64Encode":
            let input = payload["input"]?.stringValue ?? ""
            return .object(["value": .string(Data(input.utf8).base64EncodedString())])
        case "crypto.base64Decode":
            let input = payload["input"]?.stringValue ?? ""
            let cleaned = input.components(separatedBy: .whitespacesAndNewlines).joined()
            guard let data = Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters]) else {
                throw ExtensionError.runtime("Chaîne Base64 invalide.")
            }
            return .object(["value": .string(String(decoding: data, as: UTF8.self))])
        case "utils.log":
            let message = payload["message"]?.stringValue ?? ""
            print("[Tachianime][extension:\(extensionId)] \(message.prefix(2000))")
            return .null
        case "prefs.get", "prefs.set", "prefs.remove", "prefs.all", "prefs.clear":
            return try performPreferences(action: action, payload: payload)
        case let value where value.hasPrefix("html."):
            return try htmlBridge.handle(action: action, payload: payload)
        default:
            throw ExtensionError.runtime("Action native inconnue : \(action)")
        }
    }

    private func performHTTP(payload: [String: JSONValue]) throws -> JSONValue {
        let method = payload["method"]?.stringValue?.uppercased() ?? "GET"
        let urlString = payload["url"]?.stringValue ?? ""
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ExtensionError.network("URL invalide : \(urlString)")
        }
        var headers: [String: String] = [:]
        if let object = payload["headers"]?.objectValue {
            for (name, value) in object {
                if let string = value.stringValue { headers[name] = string }
            }
        }
        let body = payload["body"]?.stringValue
        let timeout = min(max(payload["timeout"]?.doubleValue ?? 30, 5), 120)
        return try SyncHTTPClient.request(method: method, url: url, headers: headers, body: body, timeout: timeout)
    }

    private func performWebView(payload: [String: JSONValue]) throws -> JSONValue {
        let urlString = payload["url"]?.stringValue ?? ""
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ExtensionError.network("URL invalide pour la WebView : \(urlString)")
        }

        var options = HeadlessWebViewOptions()
        if let object = payload["options"]?.objectValue {
            if let userAgent = object["userAgent"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !userAgent.isEmpty {
                options.userAgent = userAgent
            }
            if let headers = object["headers"]?.objectValue {
                var parsed: [String: String] = [:]
                for (name, value) in headers {
                    if let string = value.stringValue { parsed[name] = string }
                }
                options.headers = parsed
            }
            if let timeout = object["timeout"]?.doubleValue {
                options.timeout = min(max(timeout, 5), 120)
            }
            if let waitFor = object["waitFor"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !waitFor.isEmpty {
                options.waitFor = waitFor
            }
        }

        // The JS thread blocks here while the WKWebView session runs on the main actor.
        // Never call this from the main thread: extension functions always run on their own queue.
        dispatchPrecondition(condition: .notOnQueue(.main))
        let semaphore = DispatchSemaphore(value: 0)
        let box = WebViewOutcomeBox()
        Task { @MainActor in
            do {
                let value = try await HeadlessWebViewSolver.shared.solve(urlString: urlString, options: options)
                box.set(.success(value))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        let waitResult = semaphore.wait(timeout: .now() + options.timeout + 20)
        if waitResult == .timedOut {
            throw ExtensionError.network("La WebView invisible n'a pas répondu à temps.")
        }
        guard let outcome = box.get() else {
            throw ExtensionError.runtime("La WebView invisible n'a renvoyé aucun résultat.")
        }
        switch outcome {
        case let .success(value):
            return value
        case let .failure(error):
            if error is CancellationError {
                throw ExtensionError.cancelled
            }
            if let webError = error as? HeadlessWebViewError {
                throw ExtensionError.network(webError.localizedDescription)
            }
            throw ExtensionError.network(error.localizedDescription)
        }
    }

    private func performHash(payload: [String: JSONValue]) throws -> JSONValue {
        let algorithm = payload["algorithm"]?.stringValue?.lowercased() ?? "sha256"
        let input = payload["input"]?.stringValue ?? ""
        let data = Data(input.utf8)
        let digest: Data
        switch algorithm {
        case "md5":
            digest = Data(Insecure.MD5.hash(data: data))
        case "sha1":
            digest = Data(Insecure.SHA1.hash(data: data))
        case "sha256":
            digest = Data(SHA256.hash(data: data))
        case "sha512":
            digest = Data(SHA512.hash(data: data))
        default:
            throw ExtensionError.runtime("Algorithme de hachage non pris en charge : \(algorithm)")
        }
        return .object(["value": .string(Self.hexString(digest))])
    }

    private func performHMAC(payload: [String: JSONValue]) throws -> JSONValue {
        let input = payload["input"]?.stringValue ?? ""
        let key = payload["key"]?.stringValue ?? ""
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: Data(input.utf8), using: symmetricKey)
        return .object(["value": .string(Self.hexString(Data(code)))])
    }

    private func performPreferences(action: String, payload: [String: JSONValue]) throws -> JSONValue {
        do {
            switch action {
            case "prefs.get":
                let key = payload["key"]?.stringValue ?? ""
                let all = try database.extensionPreferences(extensionId: preferenceScope)
                return .object(["value": all[key] ?? .null])
            case "prefs.set":
                let key = payload["key"]?.stringValue ?? ""
                let value = payload["value"] ?? .null
                if case .null = value {
                    try database.setExtensionPreference(extensionId: preferenceScope, key: key, value: nil)
                } else {
                    try database.setExtensionPreference(extensionId: preferenceScope, key: key, value: value)
                }
                return .null
            case "prefs.remove":
                let key = payload["key"]?.stringValue ?? ""
                try database.setExtensionPreference(extensionId: preferenceScope, key: key, value: nil)
                return .null
            case "prefs.all":
                let all = try database.extensionPreferences(extensionId: preferenceScope)
                return .object(["value": .object(all)])
            case "prefs.clear":
                try database.deleteExtensionPreferences(extensionId: preferenceScope)
                return .null
            default:
                throw ExtensionError.runtime("Action de préférences inconnue : \(action)")
            }
        } catch let error as ExtensionError {
            throw error
        } catch {
            throw ExtensionError.runtime("Stockage des préférences indisponible : \(error.localizedDescription)")
        }
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: JS bootstrap

    static let bootstrapScript: String = #"""
    (function () {
      'use strict';
      var nativeCall = globalThis.__tachianimeNativeCall;
      if (typeof nativeCall !== 'function') {
        throw new Error('Bridge natif indisponible');
      }

      function call(action, payload) {
        var raw;
        try {
          raw = nativeCall(action, JSON.stringify(payload === undefined ? {} : payload));
        } catch (e) {
          throw new Error('Appel natif impossible : ' + String(e));
        }
        var envelope;
        try {
          envelope = JSON.parse(raw);
        } catch (e) {
          throw new Error('Réponse native illisible pour ' + action);
        }
        if (!envelope || envelope.ok !== true) {
          throw new Error((envelope && envelope.error) ? String(envelope.error) : ('Échec de l\'opération native ' + action));
        }
        return envelope.value;
      }

      function jsonSafe(value) {
        if (value === undefined || value === null) return null;
        if (typeof value === 'number' && !isFinite(value)) return null;
        if (typeof value === 'function') return null;
        if (Array.isArray(value)) return value.map(jsonSafe);
        if (typeof value === 'object') {
          var out = {};
          for (var key in value) {
            if (Object.prototype.hasOwnProperty.call(value, key)) {
              out[key] = jsonSafe(value[key]);
            }
          }
          return out;
        }
        return value;
      }

      var http = {
        request: function (method, url, options) {
          options = options || {};
          var body = options.body;
          if (body !== undefined && body !== null && typeof body !== 'string') {
            body = JSON.stringify(body);
          }
          return call('http.request', {
            method: String(method || 'GET').toUpperCase(),
            url: String(url),
            headers: jsonSafe(options.headers || {}),
            body: body === undefined ? null : body,
            timeout: options.timeout
          });
        },
        get: function (url, options) {
          return http.request('GET', url, options);
        },
        post: function (url, body, options) {
          var merged = {};
          if (options) {
            for (var k in options) {
              if (Object.prototype.hasOwnProperty.call(options, k)) merged[k] = options[k];
            }
          }
          merged.body = body;
          return http.request('POST', url, merged);
        },
        getJSON: function (url, options) {
          var response = http.get(url, options);
          try {
            return JSON.parse(response.body);
          } catch (e) {
            throw new Error('Réponse JSON invalide depuis ' + url);
          }
        },
        postJSON: function (url, body, options) {
          var response = http.post(url, body, options);
          try {
            return JSON.parse(response.body);
          } catch (e) {
            throw new Error('Réponse JSON invalide depuis ' + url);
          }
        }
      };

      function Element(handle) {
        this.__handle = handle;
      }
      Element.prototype.select = function (selector) {
        var result = call('html.select', { handle: this.__handle, css: String(selector) });
        return (result && result.handles ? result.handles : []).map(function (handle) {
          return new Element(handle);
        });
      };
      Element.prototype.selectFirst = function (selector) {
        var result = call('html.selectFirst', { handle: this.__handle, css: String(selector) });
        if (!result || result.handle === null || result.handle === undefined) return null;
        return new Element(result.handle);
      };
      Element.prototype.text = function () {
        return call('html.text', { handle: this.__handle }).text;
      };
      Element.prototype.ownText = function () {
        return call('html.ownText', { handle: this.__handle }).text;
      };
      Element.prototype.html = function () {
        return call('html.html', { handle: this.__handle }).html;
      };
      Element.prototype.attr = function (name) {
        var result = call('html.attr', { handle: this.__handle, name: String(name) });
        return result.value === undefined ? null : result.value;
      };
      Element.prototype.hasAttr = function (name) {
        var result = call('html.hasAttr', { handle: this.__handle, name: String(name) });
        return !!(result && result.value);
      };
      Element.prototype.hasClass = function (name) {
        var result = call('html.hasClass', { handle: this.__handle, name: String(name) });
        return !!(result && result.value);
      };

      var html = {
        parse: function (source, baseUrl) {
          var payload = {
            html: String(source === undefined || source === null ? '' : source),
            baseUrl: baseUrl ? String(baseUrl) : ''
          };
          var result = call('html.parse', payload);
          return new Element(result.handle);
        }
      };

      var webview = {
        solve: function (url, options) {
          return call('webview.solve', { url: String(url), options: jsonSafe(options || {}) });
        },
        get: function (url, options) {
          return webview.solve(url, options);
        }
      };

      var crypto = {
        md5: function (input) {
          return call('crypto.hash', { algorithm: 'md5', input: String(input) }).value;
        },
        sha1: function (input) {
          return call('crypto.hash', { algorithm: 'sha1', input: String(input) }).value;
        },
        sha256: function (input) {
          return call('crypto.hash', { algorithm: 'sha256', input: String(input) }).value;
        },
        base64Encode: function (input) {
          return call('crypto.base64Encode', { input: String(input) }).value;
        },
        base64Decode: function (input) {
          return call('crypto.base64Decode', { input: String(input) }).value;
        },
        hmacSHA256: function (input, key) {
          return call('crypto.hmacSHA256', { input: String(input), key: String(key) }).value;
        }
      };

      var preferences = {
        get: function (key, defaultValue) {
          var result = call('prefs.get', { key: String(key) });
          if (result.value === null || result.value === undefined) {
            return defaultValue === undefined ? null : defaultValue;
          }
          return result.value;
        },
        set: function (key, value) {
          call('prefs.set', { key: String(key), value: jsonSafe(value) });
        },
        remove: function (key) {
          call('prefs.remove', { key: String(key) });
        },
        all: function () {
          return call('prefs.all', {}).value || {};
        },
        clear: function () {
          call('prefs.clear', {});
        }
      };

      var utils = {
        log: function () {
          var parts = [];
          for (var i = 0; i < arguments.length; i += 1) {
            var value = arguments[i];
            try {
              parts.push(typeof value === 'string' ? value : JSON.stringify(value));
            } catch (e) {
              parts.push(String(value));
            }
          }
          call('utils.log', { message: parts.join(' ') });
        },
        now: function () {
          return Date.now();
        },
        joinUrl: function (base, part) {
          base = String(base === undefined || base === null ? '' : base);
          part = String(part === undefined || part === null ? '' : part);
          if (/^[a-z][a-z0-9+.-]*:\/\//i.test(part)) return part;
          if (part.indexOf('//') === 0) {
            var schemeMatch = /^([a-z][a-z0-9+.-]*:)/i.exec(base);
            return (schemeMatch ? schemeMatch[1] : 'https:') + part;
          }
          if (!base) return part;
          if (part.charAt(0) === '/') {
            var originMatch = /^([a-z][a-z0-9+.-]*:\/\/[^\/?#]+)/i.exec(base);
            return (originMatch ? originMatch[1] : base.replace(/\/+$/, '')) + part;
          }
          var cleanBase = base.replace(/[?#][\s\S]*$/, '');
          if (cleanBase.charAt(cleanBase.length - 1) === '/') {
            return cleanBase + part.replace(/^\.\//, '');
          }
          var lastSlash = cleanBase.lastIndexOf('/');
          var schemeEnd = cleanBase.indexOf('://');
          if (lastSlash !== -1 && (schemeEnd === -1 || lastSlash > schemeEnd + 2)) {
            return cleanBase.slice(0, lastSlash + 1) + part.replace(/^\.\//, '');
          }
          return cleanBase + '/' + part;
        },
        decodeEntities: function (input) {
          var named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
          return String(input === undefined || input === null ? '' : input).replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z]+);/g, function (match, entity) {
            var lower = entity.toLowerCase();
            if (lower === '#39') return "'";
            if (named[lower] !== undefined) return named[lower];
            if (lower.charAt(0) === '#') {
              var code = lower.charAt(1) === 'x' ? parseInt(lower.slice(2), 16) : parseInt(lower.slice(1), 10);
              if (!isNaN(code) && code > 0) {
                try { return String.fromCodePoint(code); } catch (e) { return match; }
              }
            }
            return match;
          });
        },
        parseM3U8: function (text, baseUrl) {
          var lines = String(text || '').split(/\r?\n/);
          var out = [];
          var pendingDuration = null;
          for (var i = 0; i < lines.length; i += 1) {
            var line = lines[i].trim();
            if (!line) continue;
            if (line.indexOf('#EXTINF:') === 0) {
              var match = /^([0-9.]+)/.exec(line.slice(8));
              pendingDuration = match ? parseFloat(match[1]) : null;
              continue;
            }
            if (line.charAt(0) === '#') continue;
            out.push({ url: utils.joinUrl(baseUrl || '', line), duration: pendingDuration });
            pendingDuration = null;
          }
          return out;
        }
      };

      globalThis.__tachianimeDefinition = null;
      globalThis.registerExtension = function (definition) {
        if (!definition || typeof definition !== 'object') {
          throw new Error('Définition d\'extension invalide');
        }
        globalThis.__tachianimeDefinition = definition;
      };
      globalThis.http = http;
      globalThis.html = html;
      globalThis.webview = webview;
      globalThis.crypto = crypto;
      globalThis.preferences = preferences;
      globalThis.utils = utils;

      globalThis.__tachianimeMetadata = function () {
        var def = globalThis.__tachianimeDefinition;
        if (!def) throw new Error('Aucune extension enregistrée');
        var rawFilters = Array.isArray(def.filters) ? def.filters : [];
        var filters = [];
        for (var i = 0; i < rawFilters.length; i += 1) {
          var f = rawFilters[i];
          if (!f || typeof f !== 'object') continue;
          var options = [];
          var rawOptions = Array.isArray(f.options) ? f.options : [];
          for (var j = 0; j < rawOptions.length; j += 1) {
            var o = rawOptions[j];
            if (o && typeof o === 'object') {
              var value = o.value === undefined || o.value === null ? o.label : o.value;
              var label = o.label === undefined || o.label === null ? o.value : o.label;
              options.push({ value: String(value === undefined ? '' : value), label: String(label === undefined ? value : label) });
            } else if (o !== null && o !== undefined) {
              options.push({ value: String(o), label: String(o) });
            }
          }
          filters.push({
            id: String(f.id === undefined || f.id === null ? ('filter' + i) : f.id),
            name: String(f.name === undefined || f.name === null ? (f.id || ('Filtre ' + (i + 1))) : f.name),
            type: String(f.type === undefined || f.type === null ? 'select' : f.type),
            defaultValue: f.defaultValue === undefined || f.defaultValue === null ? null : String(f.defaultValue),
            placeholder: f.placeholder === undefined || f.placeholder === null ? null : String(f.placeholder),
            options: options
          });
        }
        return JSON.stringify({
          id: typeof def.id === 'string' ? def.id : '',
          name: typeof def.name === 'string' ? def.name : '',
          version: String(def.version === undefined || def.version === null ? '1.0.0' : def.version),
          lang: typeof def.lang === 'string' ? def.lang : 'en',
          baseUrl: typeof def.baseUrl === 'string' ? def.baseUrl : '',
          supportsLatest: typeof def.latest === 'function' && def.supportsLatest !== false,
          filters: filters
        });
      };

      globalThis.__tachianimeInvoke = function (method, argsJSON) {
        var def = globalThis.__tachianimeDefinition;
        if (!def) throw new Error('Aucune extension enregistrée');
        if (method === 'metadata') return globalThis.__tachianimeMetadata();
        var fn = def[method];
        if (typeof fn !== 'function') throw new Error('Fonction non disponible dans l\'extension : ' + method);
        var args = [];
        if (argsJSON) {
          try { args = JSON.parse(argsJSON); } catch (e) { args = []; }
        }
        var result = fn.apply(def, Array.isArray(args) ? args : []);
        if (result && typeof result.then === 'function') {
          throw new Error('Les fonctions d\'extension doivent être synchrones (Promise reçue pour ' + method + ').');
        }
        if (result === undefined) result = null;
        return JSON.stringify(result);
      };
    })();
    """#
}

// MARK: - Helpers

private final class JSExceptionBox: @unchecked Sendable {
    var message: String?

    func reset() {
        message = nil
    }

    func consume() -> String? {
        let current = message
        message = nil
        return current
    }
}

private final class WebViewOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<JSONValue, Error>?

    func set(_ value: Result<JSONValue, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }

    func get() -> Result<JSONValue, Error>? {
        lock.lock()
        let value = result
        lock.unlock()
        return value
    }
}

// MARK: - Synchronous HTTP for the JS bridge

enum SyncHTTPClient {
    static let defaultUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private final class ResponseBox: @unchecked Sendable {
        let lock = NSLock()
        var data: Data?
        var response: URLResponse?
        var error: Error?

        func store(data: Data?, response: URLResponse?, error: Error?) {
            lock.lock()
            self.data = data
            self.response = response
            self.error = error
            lock.unlock()
        }

        func read() -> (Data?, URLResponse?, Error?) {
            lock.lock()
            defer { lock.unlock() }
            return (data, response, error)
        }
    }

    /// Performs a blocking HTTP request. Must never be called on the main thread.
    static func request(method: String, url: URL, headers: [String: String], body: String?, timeout: TimeInterval) throws -> JSONValue {
        dispatchPrecondition(condition: .notOnQueue(.main))

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        for (name, value) in headers where !name.isEmpty {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if request.value(forHTTPHeaderField: "Accept") == nil {
            request.setValue("*/*", forHTTPHeaderField: "Accept")
        }
        if request.value(forHTTPHeaderField: "Accept-Language") == nil {
            request.setValue("fr-FR,fr;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        }
        if let body, !body.isEmpty {
            request.httpBody = Data(body.utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                let looksLikeJSON = trimmed.hasPrefix("{") || trimmed.hasPrefix("[")
                request.setValue(looksLikeJSON ? "application/json; charset=utf-8" : "application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
        }

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 5
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = .shared
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)

        let semaphore = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        let task = session.dataTask(with: request) { data, response, error in
            box.store(data: data, response: response, error: error)
            semaphore.signal()
        }
        task.resume()

        let waitResult = semaphore.wait(timeout: .now() + timeout + 8)
        if waitResult == .timedOut {
            task.cancel()
            session.invalidateAndCancel()
            throw ExtensionError.network("Délai d'attente dépassé (\(Int(timeout)) s) pour \(url.host ?? url.absoluteString).")
        }
        session.finishTasksAndInvalidate()

        let (data, response, error) = box.read()
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                throw ExtensionError.cancelled
            }
            throw ExtensionError.network(nsError.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ExtensionError.network("Réponse HTTP invalide pour \(url.absoluteString).")
        }

        var headerValues: [String: JSONValue] = [:]
        for (key, value) in http.allHeaderFields {
            headerValues[String(describing: key)] = .string(String(describing: value))
        }
        let bodyString = decodeBody(data ?? Data())
        return .object([
            "status": .int(http.statusCode),
            "url": .string(http.url?.absoluteString ?? url.absoluteString),
            "headers": .object(headerValues),
            "body": .string(bodyString)
        ])
    }

    private static func decodeBody(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .windowsCP1252) {
            return text
        }
        if let latin = String(data: data, encoding: .isoLatin1) {
            return latin
        }
        return String(decoding: data, as: UTF8.self)
    }
}
