import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Native HTTP state

final class PlatformHeadersState: @unchecked Sendable {
    var items: [(name: String, value: String)] = []

    func values(for name: String) -> [String] {
        items.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map { $0.value }
    }

    func firstValue(for name: String) -> String? {
        values(for: name).first
    }

    func set(name: String, value: String) {
        items.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        items.append((name, value))
    }

    func add(name: String, value: String) {
        items.append((name, value))
    }

    func removeAll(name: String) {
        items.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func dictionary() -> [String: String] {
        var result: [String: String] = [:]
        for item in items {
            if let existing = result[item.name] {
                result[item.name] = existing == item.value ? existing : existing + ", " + item.value
            } else {
                result[item.name] = item.value
            }
        }
        return result
    }
}

final class PlatformMediaTypeState: @unchecked Sendable {
    var value: String
    init(value: String) { self.value = value }
}

final class PlatformRequestBodyState: @unchecked Sendable {
    var contentType: String?
    var data: Data
    var pairs: [(name: String, value: String)]?
    var isForm: Bool

    init(contentType: String? = nil, data: Data = Data(), pairs: [(name: String, value: String)]? = nil, isForm: Bool = false) {
        self.contentType = contentType
        self.data = data
        self.pairs = pairs
        self.isForm = isForm
    }
}

final class PlatformRequestState: @unchecked Sendable {
    var url: String = ""
    var method: String = "GET"
    var headers = PlatformHeadersState()
    var bodyRef: UInt32 = 0
    var body: PlatformRequestBodyState?
}

final class PlatformResponseState: @unchecked Sendable {
    var code: Int = 0
    var message: String = ""
    var headers = PlatformHeadersState()
    var body = PlatformRequestBodyState()
    var requestRef: UInt32 = 0
    var bodyRef: UInt32 = 0
    var protocolName: String = "http/1.1"
    var sentRequestAtMillis: Int64 = 0
    var receivedResponseAtMillis: Int64 = 0
}

final class DVLCookieState: @unchecked Sendable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expiresAt: Int64
    var httpOnly: Bool
    var secure: Bool

    init(name: String, value: String, domain: String = "", path: String = "/", expiresAt: Int64 = -1, httpOnly: Bool = false, secure: Bool = false) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
        self.httpOnly = httpOnly
        self.secure = secure
    }
}

final class PlatformCallState: @unchecked Sendable {
    var requestRef: UInt32 = 0
    var responseRef: UInt32?
    var canceled = false
    var clientRef: UInt32 = 0
    /// Application interceptors registered with `addInterceptor`.
    var interceptors: [UInt32] = []
    /// Network interceptors registered with `addNetworkInterceptor`.
    var networkInterceptors: [UInt32] = []
    var timeout: TimeInterval = 30
    /// Prevents a Call from re-entering its own interceptor chain.
    var isExecuting = false
}

final class PlatformOkHttpClientState: @unchecked Sendable {
    var useCloudflare = false
    var followRedirects = true
    var retryOnConnectionFailure = true
    var timeout: TimeInterval = 30
    /// Application interceptors registered with `addInterceptor`.
    var interceptors: [UInt32] = []
    /// Network interceptors registered with `addNetworkInterceptor`.
    var networkInterceptors: [UInt32] = []
    /// Live lists returned by `interceptors()` / `networkInterceptors()`. Extensions
    /// mutate them through inherited `ArrayList` bytecode, so the JVM backing fields
    /// are re-read before the lists are consumed by `build()` / `newCall()`.
    var interceptorsListRef: UInt32 = 0
    var networkInterceptorsListRef: UInt32 = 0
}

/// Indexed interceptor chain: application interceptors run first, then network interceptors,
/// then the real HTTP transport. Every `proceed` advances `index` by exactly one.
final class PlatformInterceptorChainState: @unchecked Sendable {
    var callRef: UInt32 = 0
    var requestRef: UInt32 = 0
    var clientRef: UInt32 = 0
    var clientState: PlatformOkHttpClientState?
    var applicationInterceptors: [UInt32] = []
    var networkInterceptors: [UInt32] = []
    var index: Int = 0
    var depth: Int = 0
    var timeout: TimeInterval = 30

    var totalInterceptorCount: Int { applicationInterceptors.count + networkInterceptors.count }

    /// Combined order used by the chain: application interceptors before network interceptors.
    var interceptors: [UInt32] { applicationInterceptors + networkInterceptors }

    func interceptor(at position: Int) -> UInt32? {
        guard position >= 0 else { return nil }
        if position < applicationInterceptors.count {
            return applicationInterceptors[position]
        }
        let networkIndex = position - applicationInterceptors.count
        if networkIndex < networkInterceptors.count {
            return networkInterceptors[networkIndex]
        }
        return nil
    }
}

/// Per-thread recursion guard shared by the OkHttp call entry points. It cuts nested calls
/// (`execute -> intercept -> newCall().execute() -> ...`) before the iOS stack overflows.
enum PlatformOkHttpRecursion {
    static let maxChainDepth = 32
    static let threadDepthKey = "app.tachianime.okhttp.chainDepth"

    static func currentDepth() -> Int {
        (Thread.current.threadDictionary[threadDepthKey] as? NSNumber)?.intValue ?? 0
    }

    static func enter(_ context: String) throws {
        let depth = currentDepth()
        guard depth < maxChainDepth else {
            throw DalvikError.runtime("Profondeur d'exécution HTTP excessive (> \(maxChainDepth)) : \(context).")
        }
        Thread.current.threadDictionary[threadDepthKey] = NSNumber(value: depth + 1)
    }

    static func leave() {
        let depth = currentDepth()
        if depth <= 1 {
            Thread.current.threadDictionary.removeObject(forKey: threadDepthKey)
        } else {
            Thread.current.threadDictionary[threadDepthKey] = NSNumber(value: depth - 1)
        }
    }

    static func withGuard<T>(_ context: String, _ body: () throws -> T) throws -> T {
        try enter(context)
        defer { leave() }
        return try body()
    }
}

final class PlatformHttpUrlState: @unchecked Sendable {
    var value: String
    init(value: String) { self.value = value }
}

final class PlatformUrlBuilderState: @unchecked Sendable {
    var scheme: String = "https"
    var host: String = ""
    var port: Int?
    var pathSegments: [String] = []
    var queryItems: [(name: String, value: String?)] = []
    var fragment: String?

    init() {}

    init(urlString: String) {
        if let components = URLComponents(string: urlString) {
            scheme = components.scheme ?? scheme
            host = components.host ?? ""
            port = components.port
            pathSegments = components.path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            queryItems = (components.queryItems ?? []).map { ($0.name, $0.value) }
            fragment = components.fragment
        }
    }

    func buildString() -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if let port { components.port = port }
        var encodedSegments: [String] = []
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        for segment in pathSegments {
            encodedSegments.append(segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment)
        }
        components.percentEncodedPath = "/" + encodedSegments.joined(separator: "/")
        if !queryItems.isEmpty {
            components.queryItems = queryItems.map { URLQueryItem(name: $0.name, value: $0.value) }
        }
        components.fragment = fragment
        return components.string ?? "\(scheme)://\(host)"
    }
}

final class PlatformMultipartBuilderState: @unchecked Sendable {
    var contentType: String = "multipart/form-data"
    var parts: [Data] = []
    var boundary: String = "TachianimeBoundary" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
}

// MARK: - Shared state accessors

private func platformHeadersState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformHeadersState {
    if let state: PlatformHeadersState = vm.nativeObject(for: ref) { return state }
    let state = PlatformHeadersState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func platformRequestState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformRequestState {
    if let state: PlatformRequestState = vm.nativeObject(for: ref) { return state }
    let state = PlatformRequestState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func platformResponseState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformResponseState {
    if let state: PlatformResponseState = vm.nativeObject(for: ref) { return state }
    let state = PlatformResponseState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func platformBodyState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformRequestBodyState {
    if let state: PlatformRequestBodyState = vm.nativeObject(for: ref) { return state }
    let state = PlatformRequestBodyState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func platformUrlBuilderState(_ vm: DalvikVM, _ ref: UInt32, seed: String? = nil) -> PlatformUrlBuilderState {
    if let state: PlatformUrlBuilderState = vm.nativeObject(for: ref) { return state }
    let state = seed.map { PlatformUrlBuilderState(urlString: $0) } ?? PlatformUrlBuilderState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func platformClientState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformOkHttpClientState {
    if let state: PlatformOkHttpClientState = vm.nativeObject(for: ref) { return state }
    let state = PlatformOkHttpClientState()
    vm.setNativeObject(state, for: ref)
    return state
}

/// Reads the object references of a live interceptor list from its JVM backing fields
/// (`elementData` / `size`) so mutations made by inherited `ArrayList` bytecode are kept.
private func platformListRefs(_ vm: DalvikVM, _ ref: UInt32) -> [UInt32] {
    guard ref != 0 else { return [] }
    let items = DVLCollections.readJvmListBacking(vm, ref) ?? DVLCollections.elements(vm, ref)
    return items.compactMap { value -> UInt32? in
        value.kind == DVKind.object && value.ref != 0 ? value.ref : nil
    }
}

private func platformRefreshInterceptorList(_ vm: DalvikVM, _ ref: UInt32, _ refs: [UInt32]) {
    guard ref != 0 else { return }
    let values = refs.map { DVValue.object($0) }
    if let listState: DVLListState = vm.nativeObject(for: ref) {
        listState.items = values
    }
    DVLCollections.syncJvmListBacking(vm, ref, values)
}

private func platformConsumeInterceptors(_ vm: DalvikVM, _ state: PlatformOkHttpClientState) {
    if state.interceptorsListRef != 0 {
        state.interceptors = platformListRefs(vm, state.interceptorsListRef)
    }
    if state.networkInterceptorsListRef != 0 {
        state.networkInterceptors = platformListRefs(vm, state.networkInterceptorsListRef)
    }
}

private func platformClientInterceptorList(_ vm: DalvikVM, _ state: PlatformOkHttpClientState, network: Bool) -> UInt32 {
    let existing = network ? state.networkInterceptorsListRef : state.interceptorsListRef
    if existing != 0 { return existing }
    let refs = network ? state.networkInterceptors : state.interceptors
    let list = DVLCollections.newList(vm, refs.map { DVValue.object($0) })
    if network {
        state.networkInterceptorsListRef = list
    } else {
        state.interceptorsListRef = list
    }
    return list
}

// MARK: - Argument helpers

private func pString(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> String? {
    guard index < args.count else { return nil }
    let value = args[index]
    guard value.kind == DVKind.object, value.ref != 0 else { return nil }
    return vm.string(value.ref)
}

private func pRef(_ args: [DVValue], _ index: Int) -> UInt32 {
    guard index < args.count else { return 0 }
    let value = args[index]
    return value.kind == DVKind.object ? value.ref : 0
}

private func pStringValue(_ vm: DalvikVM, _ text: String?) -> DVValue {
    guard let text else { return .nullObject }
    return .object(vm.newString(text))
}

private func pInt(_ args: [DVValue], _ index: Int, defaultValue: Int32 = 0) -> Int32 {
    guard index < args.count else { return defaultValue }
    return args[index].intValue
}

private func mediaTypeString(_ vm: DalvikVM, _ ref: UInt32) -> String? {
    guard ref != 0 else { return nil }
    if let state: PlatformMediaTypeState = vm.nativeObject(for: ref) { return state.value }
    return vm.string(ref)
}

private func makeMediaTypeRef(_ vm: DalvikVM, _ value: String?) -> UInt32 {
    guard let value, !value.isEmpty else { return 0 }
    let ref = vm.newObject("Lokhttp3/MediaType;")
    vm.setNativeObject(PlatformMediaTypeState(value: value), for: ref)
    return ref
}

private func makeHttpUrlRef(_ vm: DalvikVM, _ value: String) -> UInt32 {
    let ref = vm.newObject("Lokhttp3/HttpUrl;")
    vm.setNativeObject(PlatformHttpUrlState(value: value), for: ref)
    return ref
}

private func httpUrlString(_ vm: DalvikVM, _ ref: UInt32) -> String? {
    guard ref != 0 else { return nil }
    if let state: PlatformHttpUrlState = vm.nativeObject(for: ref) { return state.value }
    return vm.string(ref)
}

private func makeHeadersCopyRef(_ vm: DalvikVM, _ state: PlatformHeadersState) -> UInt32 {
    let ref = vm.newObject("Lokhttp3/Headers;")
    let copy = PlatformHeadersState()
    copy.items = state.items
    vm.setNativeObject(copy, for: ref)
    return ref
}

private func makeRequestBodyRef(_ vm: DalvikVM, _ state: PlatformRequestBodyState) -> UInt32 {
    let ref = vm.newObject("Lokhttp3/RequestBody;")
    vm.setNativeObject(state, for: ref)
    return ref
}

// MARK: - Platform support API used by the bridge and shims

enum DalvikPlatformSupport {
    static let defaultUserAgent = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"

    static func headersRef(_ vm: DalvikVM, _ headers: [String: String]) -> UInt32 {
        let state = PlatformHeadersState()
        for (name, value) in headers where !name.isEmpty {
            state.set(name: name, value: value)
        }
        return makeHeadersCopyRef(vm, state)
    }

    static func headersDictionary(_ vm: DalvikVM, _ ref: UInt32) -> [String: String] {
        guard ref != 0 else { return [:] }
        if let state: PlatformHeadersState = vm.nativeObject(for: ref) {
            return state.dictionary()
        }
        if let state: PlatformRequestState = vm.nativeObject(for: ref) {
            return state.headers.dictionary()
        }
        if vm.nativeObject(for: ref, as: DVLMapState.self) != nil {
            var result: [String: String] = [:]
            for entry in DVLCollections.mapEntries(vm, ref) {
                if let key = DVLSupport.string(vm, entry.key), !key.isEmpty {
                    result[key] = DVLSupport.string(vm, entry.value) ?? ""
                }
            }
            return result
        }
        if let listRefs = vm.nativeObject(for: ref, as: DVLListState.self) {
            var result: [String: String] = [:]
            for item in listRefs.items {
                let entryRef = DVLSupport.asRef(item)
                guard entryRef != 0 else { continue }
                let entry = DVLCollections.mapEntries(vm, entryRef)
                if let first = entry.first, let key = DVLSupport.string(vm, first.key) {
                    result[key] = DVLSupport.string(vm, first.value) ?? ""
                }
            }
            return result
        }
        return [:]
    }

    static func makeRequest(_ vm: DalvikVM, method: String, url: String, headersRef: UInt32, body: UInt32) -> UInt32 {
        let ref = vm.newObject("Lokhttp3/Request;")
        let state = platformRequestState(vm, ref)
        state.method = method.uppercased()
        state.url = url
        if headersRef != 0, let headers: PlatformHeadersState = vm.nativeObject(for: headersRef) {
            state.headers.items = headers.items
        }
        state.bodyRef = body
        state.body = resolveBody(vm, body)
        return ref
    }

    static func executeRequest(_ vm: DalvikVM, requestRef: UInt32) throws -> UInt32 {
        guard requestRef != 0, let state: PlatformRequestState = vm.nativeObject(for: requestRef) else {
            throw DalvikError.runtime("Requête HTTP non initialisée.")
        }
        let response = try PlatformHTTP.perform(request: state)
        let ref = vm.newObject("Lokhttp3/Response;")
        let responseState = PlatformResponseState()
        responseState.code = response.code
        responseState.message = response.message
        responseState.headers.items = response.headers.items
        responseState.body = response.body
        responseState.requestRef = requestRef
        vm.setNativeObject(responseState, for: ref)
        return ref
    }

    static func responseBodyString(_ vm: DalvikVM, responseRef: UInt32) -> String {
        guard responseRef != 0, let state: PlatformResponseState = vm.nativeObject(for: responseRef) else {
            return ""
        }
        if state.body.pairs != nil, let pairs = state.body.pairs, state.body.data.isEmpty {
            return pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
        }
        return String(data: state.body.data, encoding: .utf8)
            ?? String(data: state.body.data, encoding: .isoLatin1)
            ?? ""
    }

    static func responseStatus(_ vm: DalvikVM, responseRef: UInt32) -> Int {
        guard responseRef != 0, let state: PlatformResponseState = vm.nativeObject(for: responseRef) else {
            return 0
        }
        return state.code
    }

    static func responseHeaders(_ vm: DalvikVM, responseRef: UInt32) -> [String: String] {
        guard responseRef != 0, let state: PlatformResponseState = vm.nativeObject(for: responseRef) else {
            return [:]
        }
        return state.headers.dictionary()
    }

    static func responseRequestRef(_ vm: DalvikVM, responseRef: UInt32) -> UInt32 {
        guard responseRef != 0, let state: PlatformResponseState = vm.nativeObject(for: responseRef) else {
            return 0
        }
        return state.requestRef
    }

    static func resolveBody(_ vm: DalvikVM, _ ref: UInt32) -> PlatformRequestBodyState? {
        guard ref != 0 else { return nil }
        if let state: PlatformRequestBodyState = vm.nativeObject(for: ref) { return state }
        if let text = vm.string(ref) {
            return PlatformRequestBodyState(contentType: "text/plain; charset=utf-8", data: Data(text.utf8))
        }
        return nil
    }
}

// MARK: - Synchronous HTTP engine

/// Thread-safe hand-off between the URLSession completion handler and the waiting extension queue.
private final class HTTPOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Result<(Data, URLResponse), Error>?

    var value: Result<(Data, URLResponse), Error>? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

enum PlatformHTTP {
    struct Outcome {
        var code: Int
        var message: String
        var headers: PlatformHeadersState
        var body: PlatformRequestBodyState
    }

    static func perform(request: PlatformRequestState) throws -> Outcome {
        let raw = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let image = PlatformDataImage.decode(urlString: raw) {
            let imageHeaders = PlatformHeadersState()
            imageHeaders.set(name: "Content-Type", value: image.contentType)
            imageHeaders.set(name: "Content-Length", value: String(image.data.count))
            imageHeaders.set(name: "Cache-Control", value: "max-age=86400")
            return Outcome(code: 200, message: "OK", headers: imageHeaders, body: PlatformRequestBodyState(contentType: image.contentType, data: image.data))
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            throw DalvikError.runtime("URL HTTP invalide : \(raw)")
        }
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        urlRequest.httpMethod = request.method.isEmpty ? "GET" : request.method
        var hasUserAgent = false
        for item in request.headers.items where !item.name.isEmpty {
            if item.name.caseInsensitiveCompare("User-Agent") == .orderedSame { hasUserAgent = true }
            urlRequest.setValue(item.value, forHTTPHeaderField: item.name)
        }
        if !hasUserAgent {
            urlRequest.setValue(DalvikPlatformSupport.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if urlRequest.value(forHTTPHeaderField: "Accept-Language") == nil {
            urlRequest.setValue("fr-FR,fr;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        }
        if let body = request.body {
            if !body.data.isEmpty || request.method.uppercased() == "POST" || request.method.uppercased() == "PUT" || request.method.uppercased() == "PATCH" {
                urlRequest.httpBody = body.data
            }
            if let contentType = body.contentType, urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
                urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }

        let storedCookies = cookieHeader(for: url)
        if !storedCookies.isEmpty {
            let existing = urlRequest.value(forHTTPHeaderField: "Cookie")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if existing.isEmpty {
                urlRequest.setValue(storedCookies, forHTTPHeaderField: "Cookie")
            } else {
                var seen = Set(existing.split(separator: ";").compactMap { $0.split(separator: "=", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces) } })
                var merged = existing
                for piece in storedCookies.split(separator: ";") {
                    let trimmed = piece.trimmingCharacters(in: .whitespaces)
                    if let name = trimmed.split(separator: "=", maxSplits: 1).first.map(String.init), !name.isEmpty, !seen.contains(name) {
                        seen.insert(name)
                        merged += "; " + trimmed
                    }
                }
                urlRequest.setValue(merged, forHTTPHeaderField: "Cookie")
            }
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = .shared
        configuration.httpCookieAcceptPolicy = .always
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 40
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let box = HTTPOutcomeBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: urlRequest) { data, response, error in
            if let error {
                box.value = .failure(error)
            } else if let response {
                box.value = .success((data ?? Data(), response))
            } else {
                box.value = .failure(DalvikError.runtime("Réponse HTTP vide."))
            }
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 45) == .timedOut {
            task.cancel()
            throw DalvikError.runtime("Délai HTTP dépassé pour \(url.absoluteString).")
        }
        guard let outcome = box.value else {
            throw DalvikError.runtime("Échec HTTP inconnu.")
        }
        let data: Data
        let response: URLResponse
        switch outcome {
        case let .success(value):
            (data, response) = value
        case let .failure(error):
            let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw DalvikError.runtime("Requête HTTP impossible : \(description)")
        }

        let http = response as? HTTPURLResponse
        if let http, let finalURL = http.url {
            storeCookies(from: http, url: finalURL)
        }
        let headers = PlatformHeadersState()
        if let http {
            for (rawName, rawValue) in http.allHeaderFields {
                let name = String(describing: rawName)
                let value = String(describing: rawValue)
                if !name.isEmpty { headers.add(name: name, value: value) }
            }
        }
        var code = http?.statusCode ?? 0
        var message = HTTPURLResponse.localizedString(forStatusCode: code)
        var bodyData = data
        var bodyContentType = headers.firstValue(for: "Content-Type") ?? "application/octet-stream"

        if isChallenge(status: code, headers: headers, data: data) {
            let userAgent = request.headers.firstValue(for: "User-Agent") ?? DalvikPlatformSupport.defaultUserAgent
            if let solved = try? PlatformWebSupport.solve(urlString: url.absoluteString, userAgent: userAgent, timeout: 45),
               !solved.html.isEmpty {
                code = 200
                message = "OK"
                bodyData = Data(solved.html.utf8)
                bodyContentType = "text/html; charset=utf-8"
                headers.set(name: "Content-Type", value: bodyContentType)
                if let cookies = solved.cookies, !cookies.isEmpty {
                    headers.set(name: "Set-Cookie", value: cookies)
                }
                if let finalURL = solved.url, !finalURL.isEmpty {
                    headers.set(name: "X-Tachianime-Final-URL", value: finalURL)
                }
            }
        }

        let body = PlatformRequestBodyState(contentType: bodyContentType, data: bodyData)
        return Outcome(code: code, message: message, headers: headers, body: body)
    }

    static func cookieHeader(for url: URL) -> String {
        var pairs: [String: String] = [:]
        var order: [String] = []
        if let cookies = HTTPCookieStorage.shared.cookies(for: url) {
            for cookie in cookies where pairs[cookie.name] == nil {
                pairs[cookie.name] = cookie.value
                order.append(cookie.name)
            }
        }
        if let raw = PlatformCookieStore.shared.cookie(url: url.absoluteString) {
            for piece in raw.split(separator: ";") {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                guard let equals = trimmed.firstIndex(of: "=") else { continue }
                let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
                let value = String(trimmed[trimmed.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, pairs[name] == nil {
                    pairs[name] = value
                    order.append(name)
                }
            }
        }
        return order.compactMap { name in pairs[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
    }

    static func storeCookies(from response: HTTPURLResponse, url: URL) {
        var setCookieHeaders: [String] = []
        for (rawName, rawValue) in response.allHeaderFields {
            if String(describing: rawName).caseInsensitiveCompare("Set-Cookie") == .orderedSame {
                let combined = String(describing: rawValue)
                let split = combined.replacingOccurrences(of: ",(?=\\s*[A-Za-z0-9_\\-]+=)", with: "\n", options: .regularExpression)
                for line in split.split(separator: "\n") {
                    let cookieLine = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cookieLine.isEmpty { setCookieHeaders.append(cookieLine) }
                }
            }
        }
        for header in setCookieHeaders {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
            if let pair = header.split(separator: ";").first.map(String.init) {
                PlatformCookieStore.shared.set(url: url.absoluteString, cookie: pair)
            }
        }
    }

    private static func isChallenge(status: Int, headers: PlatformHeadersState, data: Data) -> Bool {
        if let mitigated = headers.firstValue(for: "cf-mitigated"), mitigated.lowercased().contains("challenge") {
            return true
        }
        guard status == 403 || status == 429 || status == 503 || status == 520 || status == 521 else {
            return false
        }
        if let server = headers.firstValue(for: "Server")?.lowercased(), server.contains("cloudflare") {
            let text = String(data: data.prefix(65_536), encoding: .utf8)?.lowercased() ?? ""
            if text.contains("just a moment") || text.contains("cf-challenge") || text.contains("challenge-platform") || text.contains("attention required") || text.contains("cf-chl") {
                return true
            }
        }
        let text = String(data: data.prefix(65_536), encoding: .utf8)?.lowercased() ?? ""
        return text.contains("just a moment") || text.contains("challenge-platform") || text.contains("cf-challenge") || text.contains("cf-browser-verification")
    }
}

// MARK: - OkHttp handlers

private func handleOkHttpCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    if method == "<clinit>" || method == "<sput>" {
        return .void
    }
    if method == "<sget>" {
        let field = signature.split(separator: ":").first.map(String.init) ?? ""
        let fieldType = signature.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        if classDesc.contains("MultipartBody") && field.uppercased() == "FORM" {
            return .object(makeMediaTypeRef(vm, "multipart/form-data"))
        }
        if classDesc.contains("HttpUrl") && field.uppercased().contains("DEFAULT") {
            return .object(makeMediaTypeRef(vm, "application/x-www-form-urlencoded"))
        }
        if classDesc.contains("Protocol") {
            let ref = vm.newObject("Lokhttp3/Protocol;")
            vm.setFieldString(ref, "protocol", field)
            return .object(ref)
        }
        if field == "Companion" {
            let base = classDesc.hasSuffix(";") ? String(classDesc.dropLast()) : classDesc
            return .object(vm.newObject(base + "$Companion;"))
        }
        // Unknown static field: return a non-null value of the declared type so
        // class initializers never fail or store null over an object field.
        if fieldType.hasPrefix("L"), fieldType.hasSuffix(";") {
            if fieldType == "Ljava/lang/String;" { return .object(vm.newString("")) }
            return .object(vm.newObject(fieldType))
        }
        if fieldType == "Z" { return .bool(false) }
        if fieldType == "J" { return .long(0) }
        if fieldType == "F" { return .float(0) }
        if fieldType == "D" { return .double(0) }
        return .int32(0)
    }
    if method == "<sput>" {
        return .void
    }
    if method == "<init>" {
        if classDesc.contains("Request$Builder") {
            _ = platformRequestState(vm, receiver)
        } else if classDesc.contains("Headers$Builder") {
            _ = platformHeadersState(vm, receiver)
        } else if classDesc.contains("OkHttpClient") {
            _ = platformClientState(vm, receiver)
        } else if classDesc.contains("FormBody$Builder") || classDesc.contains("MultipartBody$Builder") {
            _ = platformBodyState(vm, receiver)
        } else if classDesc.contains("HttpUrl$Builder") {
            _ = platformUrlBuilderState(vm, receiver)
        } else if classDesc.contains("Response$Builder") {
            _ = platformResponseState(vm, receiver)
        }
        return .void
    }

    // Shared builder / value methods.
    if method == "build" {
        if classDesc.contains("Headers$Builder") {
            return .object(makeHeadersCopyRef(vm, platformHeadersState(vm, receiver)))
        }
        if classDesc.contains("Request$Builder") {
            let source = platformRequestState(vm, receiver)
            let ref = vm.newObject("Lokhttp3/Request;")
            let copy = PlatformRequestState()
            copy.url = source.url
            copy.method = source.method
            copy.headers.items = source.headers.items
            copy.bodyRef = source.bodyRef
            copy.body = source.body ?? DalvikPlatformSupport.resolveBody(vm, source.bodyRef)
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
        if classDesc.contains("OkHttpClient$Builder") || classDesc.contains("OkHttpClient;") {
            let source = platformClientState(vm, receiver)
            platformConsumeInterceptors(vm, source)
            let ref = vm.newObject("Lokhttp3/OkHttpClient;")
            let copy = PlatformOkHttpClientState()
            copy.useCloudflare = source.useCloudflare
            copy.followRedirects = source.followRedirects
            copy.retryOnConnectionFailure = source.retryOnConnectionFailure
            copy.timeout = source.timeout
            copy.interceptors = source.interceptors
            copy.networkInterceptors = source.networkInterceptors
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
        if classDesc.contains("FormBody$Builder") {
            let state = platformBodyState(vm, receiver)
            let pairs = state.pairs ?? []
            let encoded = pairs.map { pair -> String in
                let name = pair.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? pair.name
                let value = pair.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? pair.value
                return name + "=" + value
            }.joined(separator: "&")
            let body = PlatformRequestBodyState(
                contentType: "application/x-www-form-urlencoded; charset=utf-8",
                data: Data(encoded.utf8),
                pairs: pairs,
                isForm: true
            )
            let ref = vm.newObject("Lokhttp3/FormBody;")
            vm.setNativeObject(body, for: ref)
            return .object(ref)
        }
        if classDesc.contains("MultipartBody$Builder") {
            let builder: PlatformMultipartBuilderState
            if let existing: PlatformMultipartBuilderState = vm.nativeObject(for: receiver) {
                builder = existing
            } else {
                builder = PlatformMultipartBuilderState()
                vm.setNativeObject(builder, for: receiver)
            }
            let boundary = builder.boundary
            var data = Data()
            for part in builder.parts {
                data.append(Data("--\(boundary)\r\n".utf8))
                data.append(part)
                data.append(Data("\r\n".utf8))
            }
            data.append(Data("--\(boundary)--\r\n".utf8))
            let body = PlatformRequestBodyState(contentType: "multipart/form-data; boundary=\(boundary)", data: data)
            let ref = vm.newObject("Lokhttp3/MultipartBody;")
            vm.setNativeObject(body, for: ref)
            return .object(ref)
        }
        if classDesc.contains("HttpUrl$Builder") {
            let state = platformUrlBuilderState(vm, receiver)
            return .object(makeHttpUrlRef(vm, state.buildString()))
        }
        if classDesc.contains("Response$Builder") {
            let source = platformResponseState(vm, receiver)
            let ref = vm.newObject("Lokhttp3/Response;")
            let copy = PlatformResponseState()
            copy.code = source.code
            copy.message = source.message
            copy.headers.items = source.headers.items
            copy.body = source.body
            copy.requestRef = source.requestRef
            copy.protocolName = source.protocolName
            copy.sentRequestAtMillis = source.sentRequestAtMillis
            copy.receivedResponseAtMillis = source.receivedResponseAtMillis
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
        if classDesc.contains("MediaType") {
            return .object(receiver)
        }
        throw DalvikError.methodNotFound("\(classDesc)->build\(signature)")
    }

    if method == "newBuilder" {
        if classDesc.contains("Headers") {
            let state = platformHeadersState(vm, receiver)
            let ref = vm.newObject("Lokhttp3/Headers$Builder;")
            let copy = PlatformHeadersState()
            copy.items = state.items
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
        if classDesc.contains("Request;") || classDesc.contains("Request$Builder") {
            let source = classDesc.contains("Request$Builder") ? platformRequestState(vm, receiver) : platformRequestState(vm, receiver)
            let ref = vm.newObject("Lokhttp3/Request$Builder;")
            let copy = PlatformRequestState()
            copy.url = source.url
            copy.method = source.method
            copy.headers.items = source.headers.items
            copy.bodyRef = source.bodyRef
            copy.body = source.body
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
        if classDesc.contains("Response") {
            let source = platformResponseState(vm, receiver)
            let ref = vm.newObject("Lokhttp3/Response$Builder;")
            let copy = PlatformResponseState()
            copy.code = source.code
            copy.message = source.message
            copy.headers.items = source.headers.items
            copy.body = source.body
            copy.requestRef = source.requestRef
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
        if classDesc.contains("HttpUrl") {
            let ref = vm.newObject("Lokhttp3/HttpUrl$Builder;")
            let builder = PlatformUrlBuilderState(urlString: httpUrlString(vm, receiver) ?? "")
            vm.setNativeObject(builder, for: ref)
            return .object(ref)
        }
        if classDesc.contains("OkHttpClient") {
            let source = platformClientState(vm, receiver)
            platformConsumeInterceptors(vm, source)
            let ref = vm.newObject("Lokhttp3/OkHttpClient$Builder;")
            let copy = PlatformOkHttpClientState()
            copy.useCloudflare = source.useCloudflare
            copy.followRedirects = source.followRedirects
            copy.retryOnConnectionFailure = source.retryOnConnectionFailure
            copy.timeout = source.timeout
            copy.interceptors = source.interceptors
            copy.networkInterceptors = source.networkInterceptors
            vm.setNativeObject(copy, for: ref)
            return .object(ref)
        }
    }

    if method == "headersOf" || (method == "headers" && receiver == 0 && classDesc.contains("Headers")) {
        let state = PlatformHeadersState()
        var pendingName: String?
        for value in args {
            if value.kind == DVKind.object, value.ref != 0 {
                let className = vm.className(value.ref) ?? ""
                if className.contains("Pair"), let pair: DVLListState = vm.nativeObject(for: value.ref) {
                    let items = pair.items
                    if items.count >= 2, let name = DVLSupport.string(vm, items[0]), let content = DVLSupport.string(vm, items[1]) {
                        state.add(name: name, value: content)
                    }
                    continue
                }
                if let text = vm.string(value.ref) {
                    if let name = pendingName {
                        state.add(name: name, value: text)
                        pendingName = nil
                    } else {
                        pendingName = text
                    }
                    continue
                }
                if let text = vm.fieldString(value.ref, "first") {
                    let second = vm.fieldValue(value.ref, "second").flatMap { DVLSupport.string(vm, $0) } ?? ""
                    state.add(name: text, value: second)
                }
            } else if value.kind != DVKind.object {
                if let name = pendingName {
                    state.add(name: name, value: String(describing: value))
                    pendingName = nil
                }
            }
        }
        return .object(makeHeadersCopyRef(vm, state))
    }

    if classDesc.contains("Headers$Builder") {
        let state = platformHeadersState(vm, receiver)
        switch method {
        case "add":
            state.add(name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? "")
            return .object(receiver)
        case "set":
            state.set(name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? "")
            return .object(receiver)
        case "removeAll":
            state.removeAll(name: pString(vm, args, 0) ?? "")
            return .object(receiver)
        case "get":
            return pStringValue(vm, state.firstValue(for: pString(vm, args, 0) ?? ""))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Headers$Companion") {
        if method == "of" {
            let state = PlatformHeadersState()
            var pendingName: String?
            for value in args {
                guard value.kind == DVKind.object, value.ref != 0 else { continue }
                let className = vm.className(value.ref) ?? ""
                if className.hasPrefix("[") {
                    for index in 0..<vm.arrayLength(value.ref) {
                        guard let text = vm.arrayString(value.ref, index) else { continue }
                        if let name = pendingName {
                            state.add(name: name, value: text)
                            pendingName = nil
                        } else {
                            pendingName = text
                        }
                    }
                } else if let text = vm.string(value.ref) {
                    if let name = pendingName {
                        state.add(name: name, value: text)
                        pendingName = nil
                    } else {
                        pendingName = text
                    }
                }
            }
            let ref = vm.newObject("Lokhttp3/Headers;")
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        }
    }

    if classDesc.contains("Headers;") {
        let state = platformHeadersState(vm, receiver)
        switch method {
        case "get", "getFirst":
            return pStringValue(vm, state.firstValue(for: pString(vm, args, 0) ?? ""))
        case "values":
            let values = state.values(for: pString(vm, args, 0) ?? "").map { DVValue.object(vm.newString($0)) }
            return .object(DVLCollections.newList(vm, values))
        case "names":
            var seen = Set<String>()
            var names: [DVValue] = []
            for item in state.items {
                let lowered = item.name.lowercased()
                if seen.insert(lowered).inserted {
                    names.append(.object(vm.newString(item.name)))
                }
            }
            return .object(DVLCollections.newSet(vm, names))
        case "size":
            return .int32(Int32(state.items.count))
        case "name", "value":
            let index = Int(pInt(args, 0))
            guard index >= 0, index < state.items.count else {
                throw DalvikError.runtime("Index d'en-tête hors limites.")
            }
            return .object(vm.newString(method == "name" ? state.items[index].name : state.items[index].value))
        case "toMultimap":
            let mapRef = DVLCollections.newMap(vm)
            var grouped: [String: [String]] = [:]
            var order: [String] = []
            for item in state.items {
                let key = item.name.lowercased()
                if grouped[key] == nil { order.append(item.name) }
                grouped[item.name.lowercased(), default: []].append(item.value)
            }
            for name in order {
                let values = (grouped[name.lowercased()] ?? []).map { DVValue.object(vm.newString($0)) }
                DVLCollections.setEntry(vm, mapRef, key: .object(vm.newString(name)), value: .object(DVLCollections.newList(vm, values)))
            }
            return .object(mapRef)
        case "iterator":
            let items: [DVValue] = state.items.map { item in
                let single = PlatformHeadersState()
                single.items = [item]
                return DVValue.object(makeHeadersCopyRef(vm, single))
            }
            return .object(DVLCollections.newIterator(vm, items: items))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Request$Builder") {
        let state = platformRequestState(vm, receiver)
        switch method {
        case "url":
            if let text = pString(vm, args, 0) {
                state.url = text
            } else if let urlRef = args.first?.ref, let text = httpUrlString(vm, urlRef) {
                state.url = text
            }
            return .object(receiver)
        case "header":
            state.headers.set(name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? "")
            return .object(receiver)
        case "addHeader":
            state.headers.add(name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? "")
            return .object(receiver)
        case "removeHeader":
            state.headers.removeAll(name: pString(vm, args, 0) ?? "")
            return .object(receiver)
        case "headers":
            if let headersRef = args.first?.ref, let headers: PlatformHeadersState = vm.nativeObject(for: headersRef) {
                state.headers.items = headers.items
            }
            return .object(receiver)
        case "method":
            state.method = (pString(vm, args, 0) ?? "GET").uppercased()
            state.bodyRef = pRef(args, 1)
            state.body = DalvikPlatformSupport.resolveBody(vm, state.bodyRef)
            return .object(receiver)
        case "get":
            state.method = "GET"
            state.body = nil
            state.bodyRef = 0
            return .object(receiver)
        case "head":
            state.method = "HEAD"
            state.body = nil
            state.bodyRef = 0
            return .object(receiver)
        case "delete":
            state.method = "DELETE"
            state.bodyRef = pRef(args, 0)
            state.body = DalvikPlatformSupport.resolveBody(vm, state.bodyRef)
            return .object(receiver)
        case "post", "put", "patch":
            state.method = method.uppercased()
            state.bodyRef = pRef(args, 0)
            state.body = DalvikPlatformSupport.resolveBody(vm, state.bodyRef)
            return .object(receiver)
        case "body":
            state.bodyRef = pRef(args, 0)
            state.body = DalvikPlatformSupport.resolveBody(vm, state.bodyRef)
            return .object(receiver)
        case "tag":
            return .object(receiver)
        case "cacheControl":
            return .object(receiver)
        case "build":
            // Handled above.
            break
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Request;") {
        let state = platformRequestState(vm, receiver)
        switch method {
        case "url":
            return .object(makeHttpUrlRef(vm, state.url))
        case "method":
            return .object(vm.newString(state.method))
        case "headers":
            return .object(makeHeadersCopyRef(vm, state.headers))
        case "header":
            let name = pString(vm, args, 0) ?? ""
            if let value = state.headers.firstValue(for: name) {
                return .object(vm.newString(value))
            }
            return pStringValue(vm, pString(vm, args, 1))
        case "body":
            return state.bodyRef == 0 ? .nullObject : .object(state.bodyRef)
        case "isHttps":
            return .bool(state.url.lowercased().hasPrefix("https://"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Response$Builder") {
        let state = platformResponseState(vm, receiver)
        switch method {
        case "code":
            state.code = Int(pInt(args, 0))
            return .object(receiver)
        case "message":
            state.message = pString(vm, args, 0) ?? ""
            return .object(receiver)
        case "body":
            let bodyRef = pRef(args, 0)
            state.bodyRef = bodyRef
            state.body = DalvikPlatformSupport.resolveBody(vm, bodyRef) ?? PlatformRequestBodyState()
            return .object(receiver)
        case "request":
            let requestRef = pRef(args, 0)
            state.requestRef = requestRef
            return .object(receiver)
        case "headers":
            if let headersRef = args.first?.ref, let headers: PlatformHeadersState = vm.nativeObject(for: headersRef) {
                state.headers.items = headers.items
            }
            return .object(receiver)
        case "header":
            state.headers.set(name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? "")
            return .object(receiver)
        case "addHeader":
            state.headers.add(name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? "")
            return .object(receiver)
        case "removeHeader":
            state.headers.removeAll(name: pString(vm, args, 0) ?? "")
            return .object(receiver)
        case "protocol":
            let protocolRef = pRef(args, 0)
            if protocolRef != 0 {
                state.protocolName = vm.fieldString(protocolRef, "protocol") ?? "http/1.1"
            }
            return .object(receiver)
        case "sentRequestAtMillis":
            state.sentRequestAtMillis = args.first?.longValue ?? 0
            return .object(receiver)
        case "receivedResponseAtMillis":
            state.receivedResponseAtMillis = args.first?.longValue ?? 0
            return .object(receiver)
        case "priorResponse", "cacheResponse", "networkResponse", "handshake", "trailers":
            return .object(receiver)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Cookie$Builder") {
        let ref = receiver != 0 ? receiver : vm.newObject("Lokhttp3/Cookie$Builder;")
        let cookie: DVLCookieState
        if let existing: DVLCookieState = vm.nativeObject(for: ref) {
            cookie = existing
        } else {
            cookie = DVLCookieState(name: "", value: "")
            vm.setNativeObject(cookie, for: ref)
        }
        switch method {
        case "<init>":
            return .void
        case "name":
            cookie.name = pString(vm, args, 0) ?? ""
            return .object(ref)
        case "value":
            cookie.value = pString(vm, args, 0) ?? ""
            return .object(ref)
        case "domain":
            cookie.domain = pString(vm, args, 0) ?? ""
            return .object(ref)
        case "path":
            cookie.path = pString(vm, args, 0) ?? "/"
            return .object(ref)
        case "expiresAt":
            cookie.expiresAt = args.first?.longValue ?? -1
            return .object(ref)
        case "httpOnly":
            cookie.httpOnly = true
            return .object(ref)
        case "secure":
            cookie.secure = true
            return .object(ref)
        case "hostOnlyDomain", "sameSite":
            return .object(ref)
        case "build":
            let out = vm.newObject("Lokhttp3/Cookie;")
            vm.setNativeObject(cookie, for: out)
            return .object(out)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Cookie;") || (classDesc.contains("Cookie$Companion") && (method == "parse" || method == "get")) {
        if method == "parse" || method == "parseAll" {
            let raw = pString(vm, args, 1) ?? pString(vm, args, 0) ?? ""
            let pieces = raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let first = pieces.first, let equals = first.firstIndex(of: "=") else { return .nullObject }
            let cookie = DVLCookieState(name: String(first[..<equals]), value: String(first[first.index(after: equals)...]))
            for piece in pieces.dropFirst() {
                let lowered = piece.lowercased()
                if lowered.hasPrefix("domain=") { cookie.domain = String(piece.dropFirst("domain=".count)) }
                else if lowered.hasPrefix("path=") { cookie.path = String(piece.dropFirst("path=".count)) }
                else if lowered == "httponly" { cookie.httpOnly = true }
                else if lowered == "secure" { cookie.secure = true }
            }
            if method == "parseAll" {
                return .object(DVLCollections.newList(vm, [.object(makeCookieRef(vm, cookie))]))
            }
            return .object(makeCookieRef(vm, cookie))
        }
        if let state: DVLCookieState = vm.nativeObject(for: receiver) {
            switch method {
            case "name": return .object(vm.newString(state.name))
            case "value": return .object(vm.newString(state.value))
            case "domain": return .object(vm.newString(state.domain))
            case "path": return .object(vm.newString(state.path))
            case "expiresAt": return .long(state.expiresAt)
            case "httpOnly": return .bool(state.httpOnly)
            case "secure": return .bool(state.secure)
            case "hostOnly": return .bool(state.domain.isEmpty)
            case "persistent": return .bool(state.expiresAt > 0)
            case "matches":
                return .bool(true)
            case "toString":
                return .object(vm.newString("\(state.name)=\(state.value)"))
            default:
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }
    }

    if classDesc.contains("Response;") {
        let state = platformResponseState(vm, receiver)
        switch method {
        case "code":
            return .int32(Int32(state.code))
        case "message":
            return .object(vm.newString(state.message))
        case "isSuccessful":
            return .bool((200...299).contains(state.code))
        case "isRedirect":
            return .bool((300...399).contains(state.code))
        case "headers":
            return .object(makeHeadersCopyRef(vm, state.headers))
        case "header", "header$default":
            let name = pString(vm, args, 0) ?? ""
            if let value = state.headers.firstValue(for: name) {
                return .object(vm.newString(value))
            }
            return pStringValue(vm, pString(vm, args, 1))
        case "body":
            return .object(platformResponseBodyRef(vm, state))
        case "request":
            return state.requestRef == 0 ? .nullObject : .object(state.requestRef)
        case "close":
            return .void
        case "peekBody":
            let bodyRef = platformResponseBodyRef(vm, state)
            return .object(bodyRef)
        case "cacheResponse", "networkResponse", "priorResponse", "handshake":
            return .nullObject
        case "protocol":
            let protocolRef = vm.newObject("Lokhttp3/Protocol;")
            vm.setFieldString(protocolRef, "protocol", state.protocolName)
            return .object(protocolRef)
        case "sentRequestAtMillis":
            return .long(state.sentRequestAtMillis > 0 ? state.sentRequestAtMillis : Int64(Date().timeIntervalSince1970 * 1000))
        case "receivedResponseAtMillis":
            return .long(state.receivedResponseAtMillis > 0 ? state.receivedResponseAtMillis : Int64(Date().timeIntervalSince1970 * 1000))
        case "trailers":
            return .object(makeHeadersCopyRef(vm, PlatformHeadersState()))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("ResponseBody") && !classDesc.contains("Companion") {
        if method == "create" {
            return .object(platformResponseBodyFromArgs(vm, args))
        }
        let state = platformBodyState(vm, receiver)
        switch method {
        case "string":
            let text = String(data: state.data, encoding: .utf8) ?? String(data: state.data, encoding: .isoLatin1) ?? ""
            return .object(vm.newString(text))
        case "bytes":
            return .object(vm.newByteArray(from: state.data))
        case "contentType":
            return state.contentType.map { DVValue.object(makeMediaTypeRef(vm, $0)) } ?? .nullObject
        case "contentLength":
            return .long(Int64(state.data.count))
        case "close":
            return .void
        case "source":
            return .object(PlatformOkio.makeBufferRef(vm, data: state.data))
        case "byteStream", "charStream":
            let ref = vm.newObject("Ljava/io/ByteArrayInputStream;")
            vm.setNativeObject(PlatformByteInputState(data: state.data), for: ref)
            return .object(ref)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("ResponseBody$Companion") {
        if method.hasPrefix("toResponseBody") || method.hasPrefix("create") || method.hasPrefix("asResponseBody") {
            return .object(platformResponseBodyFromArgs(vm, args))
        }
    }

    if classDesc.contains("CacheControl") && !classDesc.contains("Builder") {
        if method == "<init>" || method == "<clinit>" { return .void }
        if method == "toString" { return .object(vm.newString("CacheControl")) }
    }

    if classDesc.contains("CacheControl$Builder") {
        switch method {
        case "<init>", "maxAge-LRDsOJo", "maxAge", "noCache", "noStore", "cachePublic", "cachePrivate", "immutable":
            return .object(receiver)
        case "build":
            return .object(vm.newObject("Lokhttp3/CacheControl;"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if (classDesc.contains("RequestBody") || classDesc.contains("FormBody") || classDesc.contains("MultipartBody")) && !classDesc.contains("Builder") {
        if method == "create" {
            return .object(createRequestBody(vm, args: args))
        }
        if classDesc.contains("FormBody") && !classDesc.contains("Builder") {
            let state = platformBodyState(vm, receiver)
            let pairs = state.pairs ?? []
            switch method {
            case "size":
                return .int32(Int32(pairs.count))
            case "name", "encodedName":
                let index = Int(pInt(args, 0))
                guard index >= 0, index < pairs.count else { throw DalvikError.runtime("Index de formulaire hors limites.") }
                return .object(vm.newString(pairs[index].name))
            case "value", "encodedValue":
                let index = Int(pInt(args, 0))
                guard index >= 0, index < pairs.count else { throw DalvikError.runtime("Index de formulaire hors limites.") }
                return .object(vm.newString(pairs[index].value))
            default:
                break
            }
        }
        let state = platformBodyState(vm, receiver)
        switch method {
        case "contentType":
            return state.contentType.map { DVValue.object(makeMediaTypeRef(vm, $0)) } ?? .nullObject
        case "contentLength":
            return .long(Int64(state.data.count))
        case "writeTo":
            return .void
        case "toString":
            return .object(vm.newString("RequestBody(\(state.data.count) octets)"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("FormBody$Builder") {
        let state = platformBodyState(vm, receiver)
        state.isForm = true
        var pairs = state.pairs ?? []
        switch method {
        case "add", "addEncoded":
            pairs.append((name: pString(vm, args, 0) ?? "", value: pString(vm, args, 1) ?? ""))
            state.pairs = pairs
            return .object(receiver)
        case "build":
            state.pairs = pairs
            return .object(receiver)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("MultipartBody") {
        if method == "setType" || method == "type" {
            let builder: PlatformMultipartBuilderState
            if let existing: PlatformMultipartBuilderState = vm.nativeObject(for: receiver) {
                builder = existing
            } else {
                builder = PlatformMultipartBuilderState()
                vm.setNativeObject(builder, for: receiver)
            }
            if let media = mediaTypeString(vm, pRef(args, 0)) {
                builder.contentType = media
            }
            return .object(receiver)
        }
        if method == "addFormDataPart" || method == "addPart" || method == "addUnencodedFormDataPart" {
            let builder: PlatformMultipartBuilderState
            if let existing: PlatformMultipartBuilderState = vm.nativeObject(for: receiver) {
                builder = existing
            } else {
                builder = PlatformMultipartBuilderState()
                vm.setNativeObject(builder, for: receiver)
            }
            let name = pString(vm, args, 0) ?? "field"
            let isFile = args.contains { value in
                guard value.kind == DVKind.object, value.ref != 0 else { return false }
                return vm.nativeObject(for: value.ref, as: PlatformRequestBodyState.self) != nil
            }
            var part = "Content-Disposition: form-data; name=\"\(name)\""
            var payload = Data()
            if method == "addPart" {
                // addPart(headers, body): the request body is the last argument, not the headers.
                for value in args.reversed() where value.kind == DVKind.object && value.ref != 0 {
                    if vm.nativeObject(for: value.ref, as: PlatformRequestBodyState.self) != nil,
                       let body = DalvikPlatformSupport.resolveBody(vm, value.ref) {
                        payload = body.data
                        break
                    }
                }
            } else if isFile, let bodyRef = args.last?.ref, let body = DalvikPlatformSupport.resolveBody(vm, bodyRef) {
                let filename = pString(vm, args, 1) ?? "file"
                part += "; filename=\"\(filename)\""
                if let contentType = body.contentType { part += "\r\nContent-Type: \(contentType)" }
                payload = body.data
            } else {
                payload = Data((pString(vm, args, 1) ?? "").utf8)
            }
            var partData = Data((part + "\r\n\r\n").utf8)
            partData.append(payload)
            builder.parts.append(partData)
            return .object(receiver)
        }
        if method == "size" {
            let body = platformBodyState(vm, receiver)
            return .int32(Int32(body.data.count))
        }
    }

    if classDesc.contains("MediaType") {
        if method == "parse" || method == "get" || method == "toMediaType" || method == "toMediaTypeOrNull" || method == "get$default" {
            guard let raw = pString(vm, args, 0), raw.contains("/") else {
                if method == "toMediaType" { throw DalvikError.runtime("Type MIME invalide.") }
                return .nullObject
            }
            return .object(makeMediaTypeRef(vm, raw))
        }
        let value = mediaTypeString(vm, receiver) ?? ""
        let parts = value.split(separator: ";", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let main = (parts.first ?? value).split(separator: "/", maxSplits: 1).map(String.init)
        switch method {
        case "type", "getType":
            return .object(vm.newString(main.first ?? ""))
        case "subtype", "getSubtype":
            return .object(vm.newString(main.count > 1 ? main[1] : ""))
        case "charset":
            let lowered = value.lowercased()
            if let range = lowered.range(of: "charset=") {
                let charset = lowered[range.upperBound...].prefix { $0 != ";" && $0 != " " }
                return .object(vm.newString(String(charset)))
            }
            return pStringValue(vm, pString(vm, args, 0))
        case "toString":
            return .object(vm.newString(value))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("HttpUrl$Builder") {
        let state = platformUrlBuilderState(vm, receiver)
        switch method {
        case "scheme":
            state.scheme = pString(vm, args, 0) ?? state.scheme
            return .object(receiver)
        case "host":
            state.host = pString(vm, args, 0) ?? state.host
            return .object(receiver)
        case "port":
            state.port = Int(pInt(args, 0))
            return .object(receiver)
        case "encodedPath":
            let raw = pString(vm, args, 0) ?? "/"
            state.pathSegments = raw.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            return .object(receiver)
        case "addPathSegment", "addEncodedPathSegment":
            let segment = pString(vm, args, 0) ?? ""
            var decoded = segment
            if method == "addEncodedPathSegment" {
                decoded = segment.removingPercentEncoding ?? segment
            }
            state.pathSegments.append(decoded)
            return .object(receiver)
        case "addPathSegments", "addEncodedPathSegments":
            let raw = pString(vm, args, 0) ?? ""
            for piece in raw.split(separator: "/") {
                let text = String(piece)
                state.pathSegments.append(method == "addEncodedPathSegments" ? (text.removingPercentEncoding ?? text) : text)
            }
            return .object(receiver)
        case "removePathSegment":
            let index = Int(pInt(args, 0))
            if index >= 0, index < state.pathSegments.count {
                state.pathSegments.remove(at: index)
            }
            return .object(receiver)
        case "encodedFragment":
            state.fragment = pString(vm, args, 0)?.removingPercentEncoding ?? pString(vm, args, 0)
            return .object(receiver)
        case "addQueryParameter", "addEncodedQueryParameter", "setQueryParameter":
            let name = pString(vm, args, 0) ?? ""
            let value = pString(vm, args, 1)
            if method == "setQueryParameter" {
                state.queryItems.removeAll { $0.name == name }
            }
            state.queryItems.append((name, value))
            return .object(receiver)
        case "removeAllQueryParameters":
            let name = pString(vm, args, 0) ?? ""
            state.queryItems.removeAll { $0.name == name }
            return .object(receiver)
        case "encodedQuery", "query":
            let raw = pString(vm, args, 0) ?? ""
            state.queryItems = raw.split(separator: "&").map { piece in
                let parts = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts.first ?? "").removingPercentEncoding ?? String(parts.first ?? "")
                let value = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : nil
                return (name, value)
            }
            return .object(receiver)
        case "fragment":
            state.fragment = pString(vm, args, 0)
            return .object(receiver)
        case "build":
            return .object(makeHttpUrlRef(vm, state.buildString()))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("HttpUrl") && !classDesc.contains("Builder") && !classDesc.contains("Companion") && !classDesc.contains("Kt") {
        let raw = httpUrlString(vm, receiver) ?? ""
        let components = URLComponents(string: raw)
        switch method {
        case "toString":
            return .object(vm.newString(raw))
        case "host", "getHost":
            return .object(vm.newString(components?.host ?? ""))
        case "scheme", "getScheme":
            return .object(vm.newString(components?.scheme ?? ""))
        case "port", "getPort":
            return .int32(Int32(components?.port ?? (components?.scheme?.lowercased() == "https" ? 443 : 80)))
        case "encodedPath":
            return .object(vm.newString(components?.percentEncodedPath ?? "/"))
        case "encodedQuery":
            return pStringValue(vm, components?.percentEncodedQuery)
        case "query":
            return pStringValue(vm, components?.query)
        case "fragment":
            return pStringValue(vm, components?.fragment)
        case "encodedFragment":
            return pStringValue(vm, components?.percentEncodedFragment)
        case "encodedPathSegments":
            let pieces = (components?.percentEncodedPath ?? "/").split(separator: "/").map { DVValue.object(vm.newString(String($0))) }
            return .object(DVLCollections.newList(vm, pieces))
        case "isHttps":
            return .bool(raw.lowercased().hasPrefix("https://"))
        case "queryParameter":
            let name = pString(vm, args, 0) ?? ""
            return pStringValue(vm, (components?.queryItems ?? []).first(where: { $0.name == name })?.value)
        case "queryParameterValues":
            let name = pString(vm, args, 0) ?? ""
            let values = (components?.queryItems ?? []).filter { $0.name == name }.map { DVValue.object(vm.newString($0.value ?? "")) }
            return .object(DVLCollections.newList(vm, values))
        case "querySize":
            return .int32(Int32((components?.queryItems ?? []).count))
        case "pathSegments", "pathSize":
            let segments = (components?.path ?? "/").split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            if method == "pathSize" { return .int32(Int32(segments.count)) }
            return .object(DVLCollections.newList(vm, segments.map { DVValue.object(vm.newString($0)) }))
        case "pathSegment":
            let index = Int(pInt(args, 0))
            let segments = (components?.path ?? "/").split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            guard index >= 0, index < segments.count else { return .nullObject }
            return .object(vm.newString(segments[index]))
        case "resolve":
            let relative = pString(vm, args, 0) ?? ""
            if let base = URL(string: raw), let resolved = URL(string: relative, relativeTo: base)?.absoluteURL {
                return .object(makeHttpUrlRef(vm, resolved.absoluteString))
            }
            return .nullObject
        case "toHttpUrl":
            return .object(makeHttpUrlRef(vm, raw))
        case "toHttpUrlOrNull":
            return .object(makeHttpUrlRef(vm, raw))
        case "url", "toUrl":
            let urlRef = vm.newObject("Ljava/net/URL;")
            vm.setFieldString(urlRef, "value", raw)
            return .object(urlRef)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if method == "parse" || method == "get" || method == "toHttpUrl" || method == "toHttpUrlOrNull" {
        if classDesc.contains("HttpUrl") || classDesc.contains("OkHttp") {
            guard let raw = pString(vm, args, 0) ?? (pString(vm, args, 1)) else { return .nullObject }
            guard let url = URL(string: raw), url.scheme != nil, url.host != nil else {
                if method == "toHttpUrlOrNull" { return .nullObject }
                throw DalvikError.runtime("URL invalide : \(raw)")
            }
            return .object(makeHttpUrlRef(vm, raw))
        }
    }

    if classDesc.contains("OkHttpClient") && !classDesc.contains("Builder") {
        let state = platformClientState(vm, receiver)
        switch method {
        case "newCall":
            platformConsumeInterceptors(vm, state)
            let callRef = vm.newObject("Lokhttp3/Call;")
            let callState = PlatformCallState()
            callState.requestRef = pRef(args, 0)
            callState.clientRef = receiver
            callState.interceptors = state.interceptors
            callState.networkInterceptors = state.networkInterceptors
            callState.timeout = state.timeout
            vm.setNativeObject(callState, for: callRef)
            return .object(callRef)
        case "interceptors":
            return .object(platformClientInterceptorList(vm, state, network: false))
        case "networkInterceptors":
            return .object(platformClientInterceptorList(vm, state, network: true))
        case "cookieJar":
            return .nullObject
        case "dispatcher", "connectionPool", "cache":
            return .nullObject
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("OkHttpClient$Builder") {
        let state = platformClientState(vm, receiver)
        switch method {
        case "addInterceptor":
            let ref = pRef(args, 0)
            if ref != 0 { state.interceptors.append(ref) }
            if state.interceptorsListRef != 0 {
                platformRefreshInterceptorList(vm, state.interceptorsListRef, state.interceptors)
            }
            return .object(receiver)
        case "addNetworkInterceptor":
            let ref = pRef(args, 0)
            if ref != 0 { state.networkInterceptors.append(ref) }
            if state.networkInterceptorsListRef != 0 {
                platformRefreshInterceptorList(vm, state.networkInterceptorsListRef, state.networkInterceptors)
            }
            return .object(receiver)
        case "cookieJar":
            return .object(receiver)
        case "followRedirects":
            state.followRedirects = args.first?.boolValue ?? true
            return .object(receiver)
        case "retryOnConnectionFailure":
            state.retryOnConnectionFailure = args.first?.boolValue ?? true
            return .object(receiver)
        case "connectTimeout", "readTimeout", "writeTimeout", "callTimeout":
            if let first = args.first {
                let value = Double(first.longValue)
                state.timeout = max(5, value > 1_000_000 ? value : value / 1000.0)
            }
            return .object(receiver)
        case "interceptors":
            return .object(platformClientInterceptorList(vm, state, network: false))
        case "networkInterceptors":
            return .object(platformClientInterceptorList(vm, state, network: true))
        case "cache", "proxy", "sslSocketFactory", "hostnameVerifier", "authenticator", "proxyAuthenticator", "connectionSpecs", "protocols", "eventListener", "dns", "connectionPool", "dispatcher", "certificatePinner":
            return .object(receiver)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Interceptor$Chain") || classDesc.contains("RealInterceptorChain") {
        guard receiver != 0, let chain: PlatformInterceptorChainState = vm.nativeObject(for: receiver) else {
            throw DalvikError.runtime("Chaîne d'intercepteurs HTTP non initialisée.")
        }
        switch method {
        case "request":
            return chain.requestRef == 0 ? .nullObject : .object(chain.requestRef)
        case "proceed":
            let nextRequest = pRef(args, 0)
            if nextRequest != 0 { chain.requestRef = nextRequest }
            return try .object(runInterceptorChain(vm, chainRef: receiver, chain: chain))
        case "call":
            return chain.callRef == 0 ? .nullObject : .object(chain.callRef)
        case "connection":
            return .nullObject
        case "withConnectTimeout", "withReadTimeout", "withWriteTimeout", "withWriteTimeoutMillis", "withReadTimeoutMillis", "withConnectTimeoutMillis":
            return .object(receiver)
        case "connectTimeoutMillis", "readTimeoutMillis", "writeTimeoutMillis":
            return .int32(Int32(chain.timeout * 1000))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Call;") {
        let state: PlatformCallState
        if let existing: PlatformCallState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformCallState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "execute":
            return .object(try executePlatformCallOnce(vm, state: state, callRef: receiver))
        case "cancel":
            state.canceled = true
            return .void
        case "isExecuted":
            return .bool(state.responseRef != nil)
        case "isCanceled":
            return .bool(state.canceled)
        case "request":
            return state.requestRef == 0 ? .nullObject : .object(state.requestRef)
        case "enqueue":
            let callbackRef = pRef(args, 0)
            do {
                let responseRef = try executePlatformCallOnce(vm, state: state, callRef: receiver)
                if callbackRef != 0 {
                    _ = try? invokeCallback(vm, callbackRef, method: "onResponse", signatures: ["(Lokhttp3/Call;Lokhttp3/Response;)V", "(Ljava/lang/Object;Ljava/lang/Object;)V"], args: [.object(receiver), .object(responseRef)])
                }
            } catch {
                if callbackRef != 0 {
                    _ = try? invokeCallback(vm, callbackRef, method: "onFailure", signatures: ["(Lokhttp3/Call;Ljava/io/IOException;)V", "(Ljava/lang/Object;Ljava/lang/Object;)V"], args: [.object(receiver), .object(vm.newObject("Ljava/io/IOException;"))])
                }
            }
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("HttpUrl$Companion") || classDesc.contains("HttpUrlKt") {
        if method == "defaultPort" {
            let scheme = (pString(vm, args, 0) ?? "").lowercased()
            if scheme == "http" { return .int32(80) }
            if scheme == "https" { return .int32(443) }
            return .int32(-1)
        }
        if method == "get" || method == "parse" || method == "toHttpUrl" || method == "toHttpUrlOrNull" {
            guard let raw = pString(vm, args, 0) else { return .nullObject }
            if method == "toHttpUrlOrNull", URL(string: raw)?.host == nil { return .nullObject }
            return .object(makeHttpUrlRef(vm, raw))
        }
        if method == "get" && receiver != 0 {
            return .object(vm.newString(httpUrlString(vm, receiver) ?? ""))
        }
    }

    if classDesc.contains("FormBody$Companion") || classDesc.contains("RequestBody$Companion") {
        if method == "create" || method == "create$default" {
            return .object(createRequestBody(vm, args: args))
        }
    }

    if method == "equals" {
        let a = vm.className(receiver) ?? classDesc
        let b = pRef(args, 0)
        if let value = vm.nativeObject(for: receiver, as: PlatformHttpUrlState.self), let other: PlatformHttpUrlState = vm.nativeObject(for: b) {
            return .bool(value.value == other.value)
        }
        return .bool(a == classDesc && b == receiver)
    }
    if method == "hashCode" {
        if let value: PlatformHttpUrlState = vm.nativeObject(for: receiver) {
            return .int32(Int32(truncatingIfNeeded: value.value.hashValue))
        }
        return .int32(Int32(truncatingIfNeeded: receiver))
    }
    if method == "toString" {
        if let state: PlatformRequestState = vm.nativeObject(for: receiver) {
            return .object(vm.newString("Request{method=\(state.method), url=\(state.url)}"))
        }
        if let state: PlatformResponseState = vm.nativeObject(for: receiver) {
            return .object(vm.newString("Response{code=\(state.code), message=\(state.message)}"))
        }
        if let state: PlatformHttpUrlState = vm.nativeObject(for: receiver) {
            return .object(vm.newString(state.value))
        }
        if let state: PlatformMediaTypeState = vm.nativeObject(for: receiver) {
            return .object(vm.newString(state.value))
        }
        if let state: PlatformHeadersState = vm.nativeObject(for: receiver) {
            return .object(vm.newString(state.items.map { "\($0.name): \($0.value)" }.joined(separator: "\n")))
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

/// Executes one OkHttp `Call` exactly once. Reuses the stored response, rejects cancellation
/// and re-entrance from inside the same call, and applies the per-thread recursion guard.
func executePlatformCallOnce(_ vm: DalvikVM, state: PlatformCallState, callRef: UInt32) throws -> UInt32 {
    if let responseRef = state.responseRef { return responseRef }
    if state.canceled { throw DalvikError.runtime("Appel HTTP annulé.") }
    guard !state.isExecuting else {
        throw DalvikError.runtime("Réentrance de l'appel HTTP interdite : l'appel est déjà en cours d'exécution.")
    }
    return try PlatformOkHttpRecursion.withGuard("execute") {
        state.isExecuting = true
        defer { state.isExecuting = false }
        let responseRef = try executeCall(vm, state: state, callRef: callRef)
        guard responseRef != 0 else {
            throw DalvikError.runtime("Réponse HTTP absente.")
        }
        state.responseRef = responseRef
        return responseRef
    }
}

private func executeCall(_ vm: DalvikVM, state: PlatformCallState, callRef: UInt32) throws -> UInt32 {
    let applicationInterceptors = state.interceptors
    let networkInterceptors = state.networkInterceptors
    if applicationInterceptors.isEmpty && networkInterceptors.isEmpty {
        return try DalvikPlatformSupport.executeRequest(vm, requestRef: state.requestRef)
    }
    let chainRef = vm.newObject("Lokhttp3/Interceptor$Chain;")
    let chain = PlatformInterceptorChainState()
    chain.callRef = callRef
    chain.requestRef = state.requestRef
    chain.clientRef = state.clientRef
    chain.clientState = vm.nativeObject(for: state.clientRef, as: PlatformOkHttpClientState.self)
    chain.applicationInterceptors = applicationInterceptors
    chain.networkInterceptors = networkInterceptors
    chain.timeout = state.timeout
    vm.setNativeObject(chain, for: chainRef)
    let responseRef = try runInterceptorChain(vm, chainRef: chainRef, chain: chain)
    state.requestRef = chain.requestRef
    return responseRef
}

/// Runs the next step of the indexed chain. Application interceptors run first, then network
/// interceptors. Once every interceptor has run, the real HTTP transport is called directly:
/// `executeCall` and `platformNetworkExecute` are never re-entered from inside the chain.
private func runInterceptorChain(_ vm: DalvikVM, chainRef: UInt32, chain: PlatformInterceptorChainState) throws -> UInt32 {
    chain.depth += 1
    defer { chain.depth -= 1 }
    guard chain.depth <= PlatformOkHttpRecursion.maxChainDepth else {
        throw DalvikError.runtime("Profondeur de chaîne d'intercepteurs HTTP excessive (> \(PlatformOkHttpRecursion.maxChainDepth)).")
    }
    while chain.index < chain.totalInterceptorCount {
        guard chain.index < PlatformOkHttpRecursion.maxChainDepth else {
            throw DalvikError.runtime("Chaîne d'intercepteurs HTTP trop longue (> \(PlatformOkHttpRecursion.maxChainDepth)).")
        }
        let interceptorRef = chain.interceptor(at: chain.index) ?? 0
        chain.index += 1
        if interceptorRef == 0 { continue }
        let result = try invokeCallback(
            vm,
            interceptorRef,
            method: "intercept",
            signatures: ["(Lokhttp3/Interceptor$Chain;)Lokhttp3/Response;", "(Ljava/lang/Object;)Ljava/lang/Object;"],
            args: [.object(chainRef)]
        )
        guard result.kind == DVKind.object, result.ref != 0 else {
            throw DalvikError.runtime("Intercepteur HTTP sans réponse.")
        }
        return result.ref
    }
    return try DalvikPlatformSupport.executeRequest(vm, requestRef: chain.requestRef)
}

/// True when the VM reported an absent method/signature (as opposed to a runtime failure).
private func okHttpMissingImplementation(_ error: Error) -> Bool {
    let message: String
    if let localized = error as? LocalizedError, let description = localized.errorDescription {
        message = description
    } else {
        message = error.localizedDescription
    }
    let lowered = message.lowercased()
    return lowered.contains("non prise en charge")
        || lowered.contains("introuvable")
        || lowered.contains("not found")
        || lowered.contains("no implementation")
        || lowered.contains("unsupported method")
}

private func invokeCallback(_ vm: DalvikVM, _ receiver: UInt32, method: String, signatures: [String], args: [DVValue]) throws -> DVValue {
    var lastError: Error = DalvikError.methodNotFound("\(method)")
    for signature in signatures {
        do {
            return try vm.invokeRef(receiver: receiver, method: method, signature: signature, args: args)
        } catch {
            lastError = error
            // Only retry the alternate descriptor when the method signature is absent. A runtime
            // error (HTTP failure, recursion guard, ...) must propagate without invoking the
            // interceptor a second time.
            if !okHttpMissingImplementation(error) { throw error }
        }
    }
    throw lastError
}

private func makeCookieRef(_ vm: DalvikVM, _ cookie: DVLCookieState) -> UInt32 {
    let ref = vm.newObject("Lokhttp3/Cookie;")
    vm.setNativeObject(cookie, for: ref)
    return ref
}

private func platformResponseBodyRef(_ vm: DalvikVM, _ state: PlatformResponseState) -> UInt32 {
    if state.bodyRef != 0 { return state.bodyRef }
    let ref = vm.newObject("Lokhttp3/ResponseBody;")
    let copy = PlatformRequestBodyState(contentType: state.body.contentType, data: state.body.data)
    vm.setNativeObject(copy, for: ref)
    state.bodyRef = ref
    return ref
}

private func platformResponseBodyFromArgs(_ vm: DalvikVM, _ args: [DVValue]) -> UInt32 {
    var media: String?
    var data = Data()
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if let mediaState: PlatformMediaTypeState = vm.nativeObject(for: value.ref) {
            media = mediaState.value
            continue
        }
        if let text = vm.string(value.ref) {
            data = Data(text.utf8)
            continue
        }
        if vm.isArray(value.ref) {
            data = vm.byteArrayData(value.ref)
            continue
        }
        if let byteString: DVLOkioByteStringState = vm.nativeObject(for: value.ref) {
            data = byteString.data
            continue
        }
        if let buffer: DVLOkioBufferState = vm.nativeObject(for: value.ref) {
            data = buffer.remaining
            continue
        }
    }
    let ref = vm.newObject("Lokhttp3/ResponseBody;")
    let copy = PlatformRequestBodyState(contentType: media, data: data)
    vm.setNativeObject(copy, for: ref)
    return ref
}

private func createRequestBody(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    var media: String?
    var data = Data()
    var pairs: [(name: String, value: String)]?
    var isForm = false
    for (index, arg) in args.enumerated() {
        if arg.kind == DVKind.object, arg.ref != 0 {
            if let state: PlatformMediaTypeState = vm.nativeObject(for: arg.ref) {
                media = state.value
                continue
            }
            if let text = vm.string(arg.ref), index > 0 || args.count == 1 {
                data = Data(text.utf8)
                continue
            }
            if vm.isArray(arg.ref) {
                let bytes = vm.byteArrayData(arg.ref)
                if !bytes.isEmpty { data = bytes }
                continue
            }
            if let state: PlatformRequestBodyState = vm.nativeObject(for: arg.ref), state.isForm {
                pairs = state.pairs
                isForm = true
                data = state.data
                media = state.contentType ?? media
                continue
            }
        }
    }
    let body = PlatformRequestBodyState(contentType: media, data: data, pairs: pairs, isForm: isForm)
    return makeRequestBodyRef(vm, body)
}

// MARK: - Extension network helpers

private let platformNetworkPrefix = "Leu/kanade/" + "tachi" + "yomi" + "/network/"

private func makeDefaultHeadersRef(_ vm: DalvikVM) -> UInt32 {
    DalvikPlatformSupport.headersRef(vm, ["User-Agent": DalvikPlatformSupport.defaultUserAgent])
}

private func networkRequestRef(vm: DalvikVM, method: String, args: [DVValue]) -> UInt32 {
    let url = args.compactMap { value -> String? in
        guard value.kind == DVKind.object, value.ref != 0 else { return nil }
        if let text = vm.string(value.ref), text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") {
            return text
        }
        if let httpUrl: PlatformHttpUrlState = vm.nativeObject(for: value.ref), !httpUrl.value.isEmpty {
            return httpUrl.value
        }
        if let request: PlatformRequestState = vm.nativeObject(for: value.ref), !request.url.isEmpty {
            return request.url
        }
        return nil
    }.first ?? args.compactMap { value -> String? in
        value.kind == DVKind.object && value.ref != 0 ? vm.string(value.ref) : nil
    }.first ?? ""
    var headersRef: UInt32 = 0
    var bodyRef: UInt32 = 0
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if headersRef == 0, vm.nativeObject(for: value.ref, as: PlatformHeadersState.self) != nil {
            let className = vm.className(value.ref) ?? ""
            if className.contains("Headers$Builder") {
                let built = vm.newObject("Lokhttp3/Headers;")
                let source = platformHeadersState(vm, value.ref)
                let copy = PlatformHeadersState()
                copy.items = source.items
                vm.setNativeObject(copy, for: built)
                headersRef = built
            } else {
                headersRef = value.ref
            }
        } else if bodyRef == 0, vm.nativeObject(for: value.ref, as: PlatformRequestBodyState.self) != nil {
            bodyRef = value.ref
        } else if bodyRef == 0, let text = vm.string(value.ref), value.ref != headersRef, !text.lowercased().hasPrefix("http://"), !text.lowercased().hasPrefix("https://") {
            let textBody = PlatformRequestBodyState(contentType: "text/plain; charset=utf-8", data: Data(text.utf8))
            let ref = vm.newObject("Lokhttp3/RequestBody;")
            vm.setNativeObject(textBody, for: ref)
            bodyRef = ref
        }
    }
    if headersRef == 0 { headersRef = makeDefaultHeadersRef(vm) }
    return DalvikPlatformSupport.makeRequest(vm, method: method, url: url, headersRef: headersRef, body: bodyRef)
}

/// Resolves a Call receiver/argument through the single indexed execution path. Returns nil
/// when the reference is not a Call (for example an already-built Response).
private func platformResolveCallResponseRef(_ vm: DalvikVM, ref: UInt32) throws -> UInt32? {
    guard ref != 0 else { return nil }
    if let state: PlatformCallState = vm.nativeObject(for: ref) {
        return try executePlatformCallOnce(vm, state: state, callRef: ref)
    }
    guard (vm.className(ref) ?? "").contains("Call;") else { return nil }
    let response = try PlatformOkHttpRecursion.withGuard("await") {
        try vm.invokeRef(receiver: ref, method: "execute", signature: "()Lokhttp3/Response;")
    }
    guard response.kind == DVKind.object, response.ref != 0 else {
        throw DalvikError.runtime("Réponse HTTP absente.")
    }
    return response.ref
}

private func handleNetworkCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let base = method.hasSuffix("$default") ? String(method.dropLast("$default".count)) : method
    if method == "<init>" || method == "<clinit>" {
        return .void
    }
    if method == "<sput>" {
        return .void
    }
    if method == "<sget>" {
        let field = signature.split(separator: ":").first.map(String.init) ?? ""
        let fieldType = signature.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        if field.lowercased().contains("useragent") {
            return .object(vm.newString(DalvikPlatformSupport.defaultUserAgent))
        }
        if field.lowercased().contains("client") {
            let ref = vm.newObject("Lokhttp3/OkHttpClient;")
            let state = PlatformOkHttpClientState()
            state.useCloudflare = field.lowercased().contains("cloudflare")
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        }
        if fieldType.hasPrefix("L"), fieldType.hasSuffix(";") {
            return .object(vm.newObject(fieldType))
        }
        if fieldType == "Z" { return .bool(false) }
        if fieldType == "J" { return .long(0) }
        if fieldType == "F" { return .float(0) }
        if fieldType == "D" { return .double(0) }
        return .int32(0)
    }
    switch base {
    case "GET", "POST", "PUT", "DELETE", "HEAD", "PATCH", "OPTIONS":
        let requestRef = networkRequestRef(vm: vm, method: base, args: args)
        return .object(requestRef)
    case "await":
        for value in args where value.kind == DVKind.object && value.ref != 0 {
            if vm.nativeObject(for: value.ref, as: PlatformResponseState.self) != nil { return .object(value.ref) }
            if let responseRef = try platformResolveCallResponseRef(vm, ref: value.ref) {
                return .object(responseRef)
            }
        }
        throw DalvikError.runtime("Appel HTTP absent pour await.")
    case "awaitSuccess":
        let candidateRef = pRef(args, 0) != 0 ? pRef(args, 0) : receiver
        var responseRef = candidateRef
        if vm.nativeObject(for: candidateRef, as: PlatformResponseState.self) == nil {
            if let executed = try platformResolveCallResponseRef(vm, ref: candidateRef) {
                responseRef = executed
            }
        }
        let status = DalvikPlatformSupport.responseStatus(vm, responseRef: responseRef)
        if status >= 200 && status <= 299 {
            return .object(responseRef)
        }
        if status == 0, vm.nativeObject(for: responseRef, as: PlatformResponseState.self) == nil {
            throw DalvikError.runtime("Réponse HTTP absente pour awaitSuccess.")
        }
        let body = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
        throw DalvikError.runtime("HTTP \(status) : \(body.prefix(200))")
    case "getCloudflareClient", "getDefaultCloudflareClient":
        let ref = vm.newObject("Lokhttp3/OkHttpClient;")
        let state = PlatformOkHttpClientState()
        state.useCloudflare = true
        vm.setNativeObject(state, for: ref)
        return .object(ref)
    case "getClient", "getDefaultClient", "getHttpClient":
        let ref = vm.newObject("Lokhttp3/OkHttpClient;")
        vm.setNativeObject(PlatformOkHttpClientState(), for: ref)
        return .object(ref)
    case "getUserAgent", "getDefaultUserAgent":
        return .object(vm.newString(DalvikPlatformSupport.defaultUserAgent))
    case "getNetwork":
        return .object(vm.newObject(classDesc))
    case "parseAs", "parseAsOrNull":
        throw DalvikError.unsupported("désérialisation générique \(base) sans descripteur JsonElement")
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Installation

func installPlatformShims(registry: DalvikShimRegistry, host: DalvikShimHost) {
    installOkHttpShims(registry: registry)
    installNetworkExtensionShims(registry: registry)
    installInjektShims(registry: registry)
    installAndroidShims(registry: registry, host: host)
    installPreferenceShims(registry: registry, host: host)
    installSerializationShims(registry: registry)
    installWebViewShims(registry: registry)
    installCryptoShims(registry: registry)
    installOkioShims(registry: registry)
    installCoroutineShims(registry: registry)
    installDataImageShims(registry: registry)
    installExtensionSupportShims(registry: registry, host: host)
    installPlatformExtraShims(registry: registry)
}

func installOkHttpShims(registry: DalvikShimRegistry) {
    registry.register(prefix: "Lokhttp3/") { vm, classDesc, method, signature, receiver, args in
        try handleOkHttpCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.register(classes: ["Lokhttp3/Request$Builder;", "Lokhttp3/Headers$Builder;", "Lokhttp3/OkHttpClient$Builder;", "Lokhttp3/HttpUrl$Builder;", "Lokhttp3/FormBody$Builder;", "Lokhttp3/MultipartBody$Builder;", "Lokhttp3/Response$Builder;"]) { vm, classDesc, method, signature, receiver, args in
        try handleOkHttpCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.register(prefix: platformNetworkPrefix) { vm, classDesc, method, signature, receiver, args in
        try handleNetworkCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.registerFallback { vm, classDesc, method, signature, receiver, args in
        if classDesc.hasPrefix("Lokhttp3/") {
            return try handleOkHttpCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
        if method == "toHttpUrl" || method == "toHttpUrlOrNull" {
            guard let raw = pString(vm, args, 0), let url = URL(string: raw), url.scheme != nil, url.host != nil else {
                if method == "toHttpUrlOrNull" { return .nullObject }
                throw DalvikError.runtime("URL invalide.")
            }
            return .object(makeHttpUrlRef(vm, raw))
        }
        if method == "awaitSuccess" {
            return try handleNetworkCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}
