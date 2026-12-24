import Foundation

// MARK: - Native WebView state

final class PlatformWebSettingsState: @unchecked Sendable {
    var javaScriptEnabled = true
    var domStorageEnabled = true
    var userAgent: String?
    var allowFileAccess = true
    var loadWithOverviewMode = false
    var useWideViewPort = false
    var supportZoom = false
    var databaseEnabled = true
    var cacheMode: Int32 = -1
    var mixedContentMode: Int32 = 0
    var javaScriptCanOpenWindowsAutomatically = false
    var textZoom: Int32 = 100
}

final class PlatformWebViewState: @unchecked Sendable {
    let settings = PlatformWebSettingsState()
    var settingsRef: UInt32 = 0
    var clientRef: UInt32 = 0
    var chromeClientRef: UInt32 = 0
    var lastURL: String = ""
    var lastHTML: String = ""
    var cookies: String?
    var title: String = ""
    var contextRef: UInt32 = 0
}

final class PlatformCookieStore: @unchecked Sendable {
    static let shared = PlatformCookieStore()
    private let lock = NSLock()
    private var cookies: [String: [(name: String, value: String)]] = [:]

    func set(url: String, cookie: String) {
        let host = URL(string: url)?.host?.lowercased() ?? url.lowercased()
        let pairs = parse(cookie)
        lock.lock()
        var existing = cookies[host] ?? []
        for pair in pairs {
            existing.removeAll { $0.name == pair.name }
            existing.append(pair)
        }
        cookies[host] = existing
        lock.unlock()
    }

    func cookie(url: String) -> String? {
        let host = URL(string: url)?.host?.lowercased() ?? url.lowercased()
        lock.lock()
        defer { lock.unlock() }
        guard let items = cookies[host], !items.isEmpty else { return nil }
        return items.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func clear() {
        lock.lock()
        cookies.removeAll()
        lock.unlock()
    }

    /// Cookies visible to network requests for `url`: the shared HTTP cookie storage first,
    /// then the cookies captured by WebView sessions.
    func mergedCookie(url: String) -> String? {
        var names = Set<String>()
        var pairs: [String] = []
        if let parsed = URL(string: url) {
            for cookie in HTTPCookieStorage.shared.cookies(for: parsed) ?? [] where names.insert(cookie.name).inserted {
                pairs.append("\(cookie.name)=\(cookie.value)")
            }
        }
        if let stored = cookie(url: url) {
            for piece in stored.split(separator: ";") {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                guard let equals = trimmed.firstIndex(of: "=") else { continue }
                let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
                let value = String(trimmed[trimmed.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, names.insert(name).inserted else { continue }
                pairs.append("\(name)=\(value)")
            }
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    /// Mirrors a `Set-Cookie` header into `HTTPCookieStorage` so `URLSession` shares the session.
    func setHTTPCookie(url: String, header: String) {
        guard let parsed = URL(string: url), let defaultHost = parsed.host else { return }
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, let equals = first.firstIndex(of: "=") else { return }
        let name = String(first[..<equals]).trimmingCharacters(in: .whitespaces)
        let value = String(first[first.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var domain = defaultHost
        var path = "/"
        var expires: Date?
        var secure = false
        for attribute in parts.dropFirst() {
            let pieces = attribute.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let key = pieces.first?.lowercased() else { continue }
            let attrValue = pieces.count > 1 ? pieces[1] : ""
            switch key {
            case "domain":
                if !attrValue.isEmpty { domain = attrValue }
            case "path":
                if !attrValue.isEmpty { path = attrValue }
            case "max-age":
                if let seconds = TimeInterval(attrValue) { expires = Date().addingTimeInterval(seconds) }
            case "expires":
                if let date = Self.httpDateFormatter.date(from: attrValue) { expires = date }
            case "secure":
                secure = true
            default:
                break
            }
        }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
            .version: 0
        ]
        if let expires { properties[.expires] = expires }
        if secure { properties[.secure] = "TRUE" }
        if let cookie = HTTPCookie(properties: properties) {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    private func parse(_ cookie: String) -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        for piece in cookie.split(separator: ";") {
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            guard let equals = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { result.append((name, value)) }
        }
        return result
    }
}

private func webViewState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformWebViewState {
    if let state: PlatformWebViewState = vm.nativeObject(for: ref) { return state }
    let state = PlatformWebViewState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func webSettingsState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformWebSettingsState {
    if let state: PlatformWebSettingsState = vm.nativeObject(for: ref) { return state }
    let state = PlatformWebSettingsState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func wString(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> String? {
    guard index < args.count else { return nil }
    let value = args[index]
    guard value.kind == DVKind.object, value.ref != 0 else { return nil }
    return vm.string(value.ref)
}

private func wRef(_ args: [DVValue], _ index: Int) -> UInt32 {
    guard index < args.count else { return 0 }
    let value = args[index]
    return value.kind == DVKind.object ? value.ref : 0
}

private func webViewStringResult(_ vm: DalvikVM, _ text: String?) -> DVValue {
    guard let text else { return .nullObject }
    return .object(vm.newString(text))
}

// MARK: - WebView dispatch

private func invokeWebViewClient(
    vm: DalvikVM,
    clientRef: UInt32,
    method: String,
    signature: String,
    args: [DVValue]
) {
    guard clientRef != 0 else { return }
    _ = try? vm.invokeRef(receiver: clientRef, method: method, signature: signature, args: args)
}

/// Loads a page through the headless solver (which falls back to the interactive sheet on
/// Cloudflare/CAPTCHA challenges) and notifies the extension's `WebViewClient`.
private func performWebViewNavigation(
    vm: DalvikVM,
    receiver: UInt32,
    state: PlatformWebViewState,
    url: String
) throws {
    let userAgent = state.settings.userAgent ?? DalvikPlatformSupport.defaultUserAgent
    if state.clientRef != 0 {
        invokeWebViewClient(
            vm: vm,
            clientRef: state.clientRef,
            method: "onPageStarted",
            signature: "(Landroid/webkit/WebView;Ljava/lang/String;)V",
            args: [.object(receiver), .object(vm.newString(url))]
        )
    }
    do {
        let solved = try PlatformWebSupport.solve(urlString: url, userAgent: userAgent, timeout: 45)
        state.lastHTML = solved.html
        state.lastURL = solved.url ?? url
        state.cookies = solved.cookies
        state.title = solved.title ?? ""
        if let cookies = solved.cookies, !cookies.isEmpty {
            PlatformCookieStore.shared.set(url: state.lastURL, cookie: cookies)
        }
        if state.clientRef != 0, !state.title.isEmpty {
            invokeWebViewClient(
                vm: vm,
                clientRef: state.clientRef,
                method: "onReceivedTitle",
                signature: "(Landroid/webkit/WebView;Ljava/lang/String;)V",
                args: [.object(receiver), .object(vm.newString(state.title))]
            )
        }
        if state.clientRef != 0 {
            invokeWebViewClient(
                vm: vm,
                clientRef: state.clientRef,
                method: "onPageFinished",
                signature: "(Landroid/webkit/WebView;Ljava/lang/String;)V",
                args: [.object(receiver), .object(vm.newString(state.lastURL))]
            )
        }
    } catch {
        if state.clientRef != 0 {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            invokeWebViewClient(
                vm: vm,
                clientRef: state.clientRef,
                method: "onReceivedError",
                signature: "(Landroid/webkit/WebView;ILjava/lang/String;Ljava/lang/String;)V",
                args: [.object(receiver), .int32(-1), .object(vm.newString(message)), .object(vm.newString(url))]
            )
        }
        throw error
    }
}

private func handleWebViewCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    if classDesc.contains("WebSettings") {
        let state = webSettingsState(vm, receiver)
        switch method {
        case "<init>":
            return .void
        case "setJavaScriptEnabled": state.javaScriptEnabled = args.first?.boolValue ?? false; return .void
        case "getJavaScriptEnabled": return .bool(state.javaScriptEnabled)
        case "setDomStorageEnabled": state.domStorageEnabled = args.first?.boolValue ?? false; return .void
        case "getDomStorageEnabled": return .bool(state.domStorageEnabled)
        case "setUserAgentString": state.userAgent = wString(vm, args, 0); return .void
        case "getUserAgentString": return webViewStringResult(vm, state.userAgent ?? DalvikPlatformSupport.defaultUserAgent)
        case "setAllowFileAccess": state.allowFileAccess = args.first?.boolValue ?? false; return .void
        case "setLoadWithOverviewMode": state.loadWithOverviewMode = args.first?.boolValue ?? false; return .void
        case "setUseWideViewPort": state.useWideViewPort = args.first?.boolValue ?? false; return .void
        case "setSupportZoom": state.supportZoom = args.first?.boolValue ?? false; return .void
        case "setDatabaseEnabled": state.databaseEnabled = args.first?.boolValue ?? false; return .void
        case "setCacheMode": state.cacheMode = args.first?.intValue ?? -1; return .void
        case "setMixedContentMode": state.mixedContentMode = args.first?.intValue ?? 0; return .void
        case "setJavaScriptCanOpenWindowsAutomatically": state.javaScriptCanOpenWindowsAutomatically = args.first?.boolValue ?? false; return .void
        case "setTextZoom": state.textZoom = args.first?.intValue ?? 100; return .void
        case "setAllowContentAccess", "setBuiltInZoomControls", "setDisplayZoomControls", "setMediaPlaybackRequiresUserGesture", "setSupportMultipleWindows", "setDefaultTextEncodingName", "setNeedInitialFocus", "setSaveFormData", "setAppCacheEnabled", "setGeolocationEnabled":
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("WebViewClient") || classDesc.contains("WebChromeClient") || classDesc.contains("ValueCallback") {
        if method == "<init>" { return .void }
        switch method {
        case "shouldOverrideUrlLoading", "shouldOverrideUrlLoading2", "onConsoleMessage", "onJsAlert", "onJsConfirm", "onJsPrompt", "onCreateWindow":
            return .bool(false)
        case "shouldInterceptRequest":
            return .nullObject
        case "onPageStarted", "onPageFinished", "onReceivedError", "onReceivedHttpError", "onReceivedSslError", "onLoadResource", "doUpdateVisitedHistory", "onProgressChanged", "onFormResubmission", "onReceivedTitle", "onReceivedIcon", "onReceivedTouchIconUrl", "onRequestFocus", "onDownloadStart", "onPageCommitVisible":
            return .void
        default:
            if method.hasPrefix("on") {
                return .void
            }
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("WebView") && !classDesc.contains("Client") {
        let state = webViewState(vm, receiver)
        switch method {
        case "<init>":
            return .void
        case "getSettings":
            if state.settingsRef == 0 {
                let ref = vm.newObject("Landroid/webkit/WebSettings;")
                vm.setNativeObject(state.settings, for: ref)
                state.settingsRef = ref
            }
            return .object(state.settingsRef)
        case "setWebViewClient":
            state.clientRef = wRef(args, 0)
            return .void
        case "setWebChromeClient":
            state.chromeClientRef = wRef(args, 0)
            return .void
        case "setDownloadListener", "addJavascriptInterface", "clearHistory", "clearCache", "stopLoading", "requestFocus", "setInitialScale", "setBackgroundColor", "setLayerType", "setOverScrollMode", "setVerticalScrollBarEnabled", "setHorizontalScrollBarEnabled", "setFocusable", "setFocusableInTouchMode", "setOnTouchListener", "setOnKeyListener", "setVisibility", "destroy", "goBack", "goForward", "goBackOrForward", "pauseTimers", "resumeTimers":
            if method == "destroy" {
                vm.removeNativeObject(for: receiver)
            }
            return .void
        case "getVisibility":
            return .int32(0)
        case "reload":
            if !state.lastURL.isEmpty {
                try performWebViewNavigation(vm: vm, receiver: receiver, state: state, url: state.lastURL)
            }
            return .void
        case "loadUrl", "postUrl":
            let url = wString(vm, args, 0) ?? ""
            try performWebViewNavigation(vm: vm, receiver: receiver, state: state, url: url)
            return .void
        case "loadData":
            let data = wString(vm, args, 0) ?? ""
            let base = state.lastURL.isEmpty ? "about:blank" : state.lastURL
            state.lastHTML = data
            state.lastURL = base
            if state.clientRef != 0 {
                invokeWebViewClient(
                    vm: vm,
                    clientRef: state.clientRef,
                    method: "onPageFinished",
                    signature: "(Landroid/webkit/WebView;Ljava/lang/String;)V",
                    args: [.object(receiver), .object(vm.newString(base))]
                )
            }
            return .void
        case "loadDataWithBaseURL":
            let baseURL = args.first?.kind == DVKind.object && args.first?.ref != 0 ? (vm.string(args[0].ref) ?? "") : ""
            let data = wString(vm, args, 1) ?? ""
            state.lastHTML = data
            state.lastURL = baseURL
            if state.clientRef != 0 {
                invokeWebViewClient(
                    vm: vm,
                    clientRef: state.clientRef,
                    method: "onPageFinished",
                    signature: "(Landroid/webkit/WebView;Ljava/lang/String;)V",
                    args: [.object(receiver), .object(vm.newString(baseURL))]
                )
            }
            return .void
        case "evaluateJavascript":
            let script = wString(vm, args, 0) ?? ""
            let callbackRef = wRef(args, 1)
            let html = state.lastHTML
            let urlString = state.lastURL.isEmpty ? nil : state.lastURL
            let result: String
            if html.isEmpty, urlString == nil {
                throw DalvikError.runtime("Aucune page chargée pour evaluateJavascript.")
            }
            result = try PlatformWebSupport.evaluateJavaScript(html: html.isEmpty ? nil : html, urlString: urlString, script: script)
            if callbackRef != 0 {
                _ = try? DVLInvoke.callMethod(vm, callbackRef, methods: ["onReceiveValue"], args: [.object(vm.newString(result))])
            }
            return .void
        case "getUrl":
            return webViewStringResult(vm, state.lastURL)
        case "getOriginalUrl":
            return webViewStringResult(vm, state.lastURL)
        case "getTitle":
            return webViewStringResult(vm, state.title)
        case "getContext":
            if state.contextRef == 0 {
                state.contextRef = vm.newObject("Landroid/content/Context;")
            }
            return .object(state.contextRef)
        case "setWebContentsDebuggingEnabled":
            return .void
        case "getProgress":
            return .int32(100)
        case "canGoBack", "canGoForward":
            return .bool(false)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Looper") {
        switch method {
        case "getMainLooper", "getMyLooper", "myLooper":
            return .object(vm.newObject("Landroid/os/Looper;"))
        case "prepare", "prepareMainLooper", "loop", "quit", "quitSafely":
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Handler") {
        switch method {
        case "<init>":
            return .void
        case "post", "postDelayed", "postAtFrontOfQueue":
            let runnableRef = wRef(args, 0)
            if runnableRef != 0 {
                _ = try? DVLInvoke.callMethod(vm, runnableRef, methods: ["run"], args: [])
            }
            return .bool(true)
        case "removeCallbacks", "removeCallbacksAndMessages", "sendEmptyMessage", "sendEmptyMessageDelayed", "sendMessage", "sendMessageDelayed":
            return .bool(true)
        case "obtainMessage", "obtain":
            return .object(vm.newObject("Landroid/os/Message;"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Message;") {
        if method == "<init>" { return .void }
        let fieldMap: [String: String] = [
            "setWhat": "what", "getWhat": "what",
            "setArg1": "arg1", "getArg1": "arg1",
            "setArg2": "arg2", "getArg2": "arg2",
            "setObj": "obj", "getObj": "obj",
            "setData": "data", "getData": "data"
        ]
        if let field = fieldMap[method] {
            if method.hasPrefix("set") {
                vm.setFieldValue(receiver, field, args.first ?? .nullObject)
                return .void
            }
            return vm.fieldValue(receiver, field) ?? .nullObject
        }
        return .void
    }

    if classDesc.contains("CookieManager") {
        switch method {
        case "getInstance":
            return .object(vm.newObject("Landroid/webkit/CookieManager;"))
        case "setCookie", "setCookie2":
            let url = wString(vm, args, 0) ?? ""
            let cookie = wString(vm, args, 1) ?? ""
            PlatformCookieStore.shared.set(url: url, cookie: cookie)
            PlatformCookieStore.shared.setHTTPCookie(url: url, header: cookie)
            return .void
        case "getCookie":
            let url = wString(vm, args, 0) ?? ""
            return webViewStringResult(vm, PlatformCookieStore.shared.mergedCookie(url: url))
        case "removeAllCookies", "removeSessionCookies":
            PlatformCookieStore.shared.clear()
            HTTPCookieStorage.shared.removeCookies(since: .distantPast)
            let callbackRef = wRef(args, 0)
            if callbackRef != 0 {
                _ = try? DVLInvoke.callMethod(vm, callbackRef, methods: ["onReceiveValue"], args: [.bool(true)])
            }
            return .void
        case "flush", "setAcceptCookie", "setAcceptThirdPartyCookies":
            return .void
        case "acceptCookie":
            return .bool(true)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("URLUtil") {
        let raw = (wString(vm, args, 0) ?? "").lowercased()
        switch method {
        case "isValidUrl", "isHttpUrl", "isHttpsUrl", "isNetworkUrl":
            if method == "isHttpsUrl" { return .bool(raw.hasPrefix("https://")) }
            return .bool(raw.hasPrefix("http://") || raw.hasPrefix("https://"))
        case "guessFileName", "guessUrlFromString":
            return webViewStringResult(vm, raw)
        default:
            return .bool(false)
        }
    }

    if classDesc.contains("WebResourceRequest") {
        switch method {
        case "getUrl":
            let raw = wString(vm, args, 0) ?? vm.fieldString(receiver, "url") ?? ""
            let ref = vm.newObject("Landroid/net/Uri;")
            vm.setNativeObject(PlatformUriState(value: raw), for: ref)
            return .object(ref)
        case "isForMainFrame":
            return .bool(true)
        case "getMethod":
            return .object(vm.newString("GET"))
        case "getRequestHeaders", "isRedirect":
            if method == "isRedirect" { return .bool(false) }
            return .object(DVLCollections.newMap(vm))
        default:
            return .nullObject
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

func installWebViewShims(registry: DalvikShimRegistry) {
    let classes = [
        "Landroid/webkit/WebView;",
        "Landroid/webkit/WebSettings;",
        "Landroid/webkit/WebViewClient;",
        "Landroid/webkit/WebChromeClient;",
        "Landroid/webkit/ValueCallback;",
        "Landroid/webkit/CookieManager;",
        "Landroid/os/Looper;",
        "Landroid/os/Handler;",
        "Landroid/os/Message;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try handleWebViewCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.register(classes: classes, handler: handler)
    registry.register(prefix: "Landroid/webkit/") { vm, classDesc, method, signature, receiver, args in
        try handleWebViewCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
}
