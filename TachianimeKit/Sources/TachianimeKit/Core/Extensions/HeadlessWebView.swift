import Foundation
import UIKit
import WebKit

struct HeadlessWebViewOptions: Sendable {
    var userAgent: String?
    var headers: [String: String] = [:]
    var timeout: TimeInterval = 45
    var waitFor: String?
    var pollInterval: TimeInterval = 1.2
    /// When a browser challenge (Cloudflare, CAPTCHA) persists after `challengeGracePeriod`,
    /// the solver switches to the interactive WebView sheet.
    var interactiveFallback: Bool = true
    var challengeGracePeriod: TimeInterval = 8
}

enum HeadlessWebViewError: LocalizedError, Sendable {
    case invalidURL
    case navigationFailed(String)
    case timedOut(TimeInterval)
    case noWindowScene
    case contentProcessTerminated
    case javascript(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "URL invalide pour la WebView."
        case let .navigationFailed(message): return "Navigation WebView impossible : \(message)"
        case let .timedOut(seconds): return "La WebView n'a pas terminé le chargement après \(Int(seconds)) s (défi ou page trop lente)."
        case .noWindowScene: return "Aucune scène iOS active pour héberger la WebView invisible."
        case .contentProcessTerminated: return "Le processus de contenu WebView s'est arrêté."
        case let .javascript(message): return "Erreur JavaScript dans la WebView : \(message)"
        }
    }
}

/// Off-screen `WKWebView` used by extensions to clear browser challenges (Cloudflare, interstitials)
/// and to read the resulting HTML and cookies entirely on the device.
@MainActor
final class HeadlessWebViewSolver: NSObject {
    static let shared = HeadlessWebViewSolver()

    static let defaultUserAgent = DalvikPlatformSupport.defaultUserAgent

    private var sessions: [UUID: Session] = [:]

    private override init() {
        super.init()
    }

    /// Loads `urlString` in a hidden WebView, waits for challenges to clear and returns
    /// `{ url, html, cookies, userAgent, cookieList }`.
    func solve(urlString: String, options: HeadlessWebViewOptions = HeadlessWebViewOptions()) async throws -> JSONValue {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw HeadlessWebViewError.invalidURL
        }
        guard let scene = Self.activeWindowScene() else {
            throw HeadlessWebViewError.noWindowScene
        }
        let id = UUID()
        let session = Session(id: id, url: url, options: options, scene: scene)
        sessions[id] = session
        session.onFinish = { [weak self, weak session] _ in
            guard let self else { return }
            if let session {
                self.sessions.removeValue(forKey: session.id)
            } else {
                self.sessions.removeValue(forKey: id)
            }
        }
        session.start()
        defer {
            sessions.removeValue(forKey: id)
            session.cleanup()
        }
        return try await withTaskCancellationHandler {
            try await session.waitForResult()
        } onCancel: {
            Task { @MainActor in
                session.cancel()
            }
        }
    }

    /// Returns true when the page looks like an anti-bot interstitial or an interactive challenge.
    static func isChallengePage(title: String, href: String, text: String) -> Bool {
        Session.isChallengePage(title: title, href: href, text: text)
    }

    private static func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
            return active
        }
        if let foreground = scenes.first(where: { $0.activationState == .foregroundInactive }) {
            return foreground
        }
        return scenes.first
    }
}

// MARK: - Session

@MainActor
private final class Session: NSObject, WKNavigationDelegate, WKUIDelegate {
    let id: UUID
    let url: URL
    let options: HeadlessWebViewOptions

    var onFinish: (@MainActor (Result<JSONValue, Error>) -> Void)?

    private weak var scene: UIWindowScene?
    private var window: UIWindow?
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<JSONValue, Error>?
    private var pendingResult: Result<JSONValue, Error>?
    private var finished = false
    private var didFinishNavigation = false
    private var pollTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var pollCount = 0
    private var errorPollCount = 0
    private var isFinalizing = false
    private var navigationError: String?
    private var lastURLString: String = ""
    private var challengeFirstSeen: Date?
    private var switchedToInteractive = false

    init(id: UUID, url: URL, options: HeadlessWebViewOptions, scene: UIWindowScene) {
        self.id = id
        self.url = url
        self.options = options
        self.scene = scene
        super.init()
    }

    // MARK: Lifecycle

    func start() {
        guard let scene else {
            finish(.failure(HeadlessWebViewError.noWindowScene))
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let frame = scene.screen.bounds
        let view = WKWebView(frame: frame, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        let resolvedUserAgent = options.userAgent?.isEmpty == false ? (options.userAgent ?? HeadlessWebViewSolver.defaultUserAgent) : HeadlessWebViewSolver.defaultUserAgent
        view.customUserAgent = resolvedUserAgent
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        // A nearly transparent, non-interactive host window keeps timers and rendering active
        // so browser challenges can complete, while staying invisible to the user.
        let host = UIWindow(windowScene: scene)
        host.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue - 1)
        host.backgroundColor = .clear
        host.isUserInteractionEnabled = false
        host.alpha = 0.02
        let root = UIViewController()
        root.view.backgroundColor = .clear
        root.view.isUserInteractionEnabled = false
        root.view.addSubview(view)
        host.rootViewController = root
        host.isHidden = false
        window = host
        webView = view

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: max(options.timeout, 10))
        request.setValue(resolvedUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("fr-FR,fr;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        for (name, value) in options.headers where !name.isEmpty {
            if name.lowercased() == "user-agent" {
                view.customUserAgent = value
                continue
            }
            request.setValue(value, forHTTPHeaderField: name)
        }

        let timeout = options.timeout
        timeoutTask = Task { [weak self] in
            let nanoseconds = UInt64(max(timeout, 1) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            guard let self, !self.finished else { return }
            if self.options.interactiveFallback, self.challengeFirstSeen != nil, !self.switchedToInteractive {
                self.switchToInteractive()
                return
            }
            if self.didFinishNavigation, self.pollCount > 0 {
                // The page finished loading; return whatever we have instead of failing at the last second.
                await self.finalizeResult()
            } else {
                self.finish(.failure(HeadlessWebViewError.timedOut(timeout)))
            }
        }

        view.load(request)
    }

    func cleanup() {
        pollTask?.cancel()
        timeoutTask?.cancel()
        pollTask = nil
        timeoutTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        onFinish = nil
    }

    func waitForResult() async throws -> JSONValue {
        if let pending = pendingResult {
            pendingResult = nil
            return try pending.get()
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            if let pending = pendingResult {
                pendingResult = nil
                continuation.resume(with: pending)
            } else {
                self.continuation = continuation
            }
        }
    }

    /// Cancels the session when the calling task is cancelled (resumes the continuation exactly once).
    func cancel() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<JSONValue, Error>) {
        if finished { return }
        finished = true
        pollTask?.cancel()
        timeoutTask?.cancel()
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            pendingResult = result
        }
        onFinish?(result)
        onFinish = nil
    }

    // MARK: Polling

    private func startPollingIfNeeded() {
        guard pollTask == nil, !finished else { return }
        pollTask = Task { [weak self] in
            // Small grace period so single-page apps settle after DOMContentLoaded.
            try? await Task.sleep(nanoseconds: 500_000_000)
            while !Task.isCancelled {
                guard let self, !self.finished else { return }
                let shouldStop = await self.pollOnce()
                if shouldStop { return }
                let interval = UInt64(max(self.options.pollInterval, 0.4) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    /// Returns true when the session has finished (successfully or not).
    private func pollOnce() async -> Bool {
        guard !finished, let webView else { return true }
        pollCount += 1
        if let navigationError, !didFinishNavigation {
            errorPollCount += 1
            if errorPollCount >= 4 {
                finish(.failure(HeadlessWebViewError.navigationFailed(navigationError)))
                return true
            }
        }

        let probeScript = """
        (function () {
          try {
            var body = document.body;
            var text = body ? String(body.innerText || body.textContent || '') : '';
            return JSON.stringify({
              title: String(document.title || ''),
              href: String(location.href || ''),
              ready: String(document.readyState || ''),
              hasBody: !!body,
              text: text.slice(0, 1200)
            });
          } catch (e) {
            return JSON.stringify({ title: '', href: '', ready: '', hasBody: false, text: '', error: String(e) });
          }
        })()
        """
        var probe: [String: Any] = [:]
        do {
            let raw = try await webView.evaluateJavaScript(probeScript)
            if let string = raw as? String,
               let data = string.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data),
               let object = parsed as? [String: Any] {
                probe = object
            }
        } catch {
            // Transient errors happen while the page navigates or a challenge redirects. Keep polling.
            if pollCount > 3, didFinishNavigation, navigationError != nil {
                finish(.failure(HeadlessWebViewError.navigationFailed(navigationError ?? "erreur inconnue")))
                return true
            }
            return false
        }

        let href = (probe["href"] as? String) ?? webView.url?.absoluteString ?? url.absoluteString
        if !href.isEmpty { lastURLString = href }
        let title = (probe["title"] as? String) ?? ""
        let text = (probe["text"] as? String) ?? ""
        let ready = (probe["ready"] as? String) ?? ""
        let hasBody = (probe["hasBody"] as? Bool) ?? false

        if Self.isChallengePage(title: title, href: href, text: text) {
            if challengeFirstSeen == nil {
                challengeFirstSeen = Date()
            }
            let elapsed = Date().timeIntervalSince(challengeFirstSeen ?? Date())
            if options.interactiveFallback, elapsed >= max(options.challengeGracePeriod, 3) {
                switchToInteractive()
                return true
            }
            return false
        } else {
            challengeFirstSeen = nil
        }

        if let waitFor = options.waitFor?.trimmingCharacters(in: .whitespacesAndNewlines), !waitFor.isEmpty {
            let waitScript = """
            (function () {
              try { return Boolean(\(waitFor)); } catch (e) { return false; }
            })()
            """
            let satisfied = (try? await webView.evaluateJavaScript(waitScript)) as? Bool ?? false
            if !satisfied {
                return false
            }
        }

        let readyEnough = ready == "interactive" || ready == "complete"
        guard hasBody, readyEnough, !href.isEmpty, href != "about:blank" else {
            return false
        }
        // Wait for either the navigation callback or a few stable polls (pages with long-polling requests never fire didFinish).
        if !didFinishNavigation && pollCount < 3 {
            return false
        }

        await finalizeResult()
        return true
    }

    /// Stops the silent attempt and hands the challenge over to the interactive WebView sheet.
    private func switchToInteractive() {
        guard !finished, !switchedToInteractive else { return }
        switchedToInteractive = true
        isFinalizing = true
        pollTask?.cancel()
        timeoutTask?.cancel()
        webView?.stopLoading()
        let target = lastURLString.isEmpty ? url.absoluteString : lastURLString
        let fallbackUA = options.userAgent?.isEmpty == false ? (options.userAgent ?? HeadlessWebViewSolver.defaultUserAgent) : HeadlessWebViewSolver.defaultUserAgent
        let headers = options.headers
        let wait = max(options.timeout, 120)
        Task { @MainActor [weak self] in
            do {
                let result = try await WebViewBridgeController.shared.presentAndWait(
                    url: target,
                    userAgent: fallbackUA,
                    headers: headers,
                    timeout: wait
                )
                self?.finishWithInteractive(result)
            } catch {
                self?.finish(.failure(error))
            }
        }
    }

    private func finishWithInteractive(_ result: WebViewInteractiveResult) {
        guard !finished else { return }
        let cookieList: [JSONValue] = result.cookies.map { cookie in
            .object([
                "name": .string(cookie.name),
                "value": .string(cookie.value),
                "domain": .string(cookie.domain),
                "path": .string(cookie.path)
            ])
        }
        let payload: JSONValue = .object([
            "url": .string(result.url.isEmpty ? (lastURLString.isEmpty ? url.absoluteString : lastURLString) : result.url),
            "html": .string(result.html),
            "cookies": .string(result.cookieHeader),
            "userAgent": .string(result.userAgent),
            "cookieList": .array(cookieList)
        ])
        finish(.success(payload))
    }

    private func finalizeResult() async {
        guard !finished, !isFinalizing, let webView else { return }
        isFinalizing = true
        let htmlScript = "document.documentElement ? document.documentElement.outerHTML : (document.body ? document.body.innerHTML : '')"
        let html = ((try? await webView.evaluateJavaScript(htmlScript)) as? String) ?? ""
        let pageTitle = ((try? await webView.evaluateJavaScript("document.title || ''")) as? String) ?? ""
        let userAgent = ((try? await webView.evaluateJavaScript("navigator.userAgent")) as? String)
            ?? options.userAgent
            ?? HeadlessWebViewSolver.defaultUserAgent
        let finalURL = webView.url?.absoluteString ?? (lastURLString.isEmpty ? url.absoluteString : lastURLString)
        let cookies = await Self.cookies(from: webView.configuration.websiteDataStore.httpCookieStore)

        var cookieList: [JSONValue] = []
        for cookie in cookies {
            cookieList.append(.object([
                "name": .string(cookie.name),
                "value": .string(cookie.value),
                "domain": .string(cookie.domain),
                "path": .string(cookie.path)
            ]))
        }
        let cookieHeader = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if !cookieHeader.isEmpty, !finalURL.isEmpty {
            PlatformCookieStore.shared.set(url: finalURL, cookie: cookieHeader)
        }
        for cookie in cookies {
            let trimmed = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            guard !trimmed.isEmpty else { continue }
            let path = cookie.path.isEmpty ? "/" : cookie.path
            PlatformCookieStore.shared.set(url: "https://\(trimmed)\(path)", cookie: "\(cookie.name)=\(cookie.value)")
        }
        let result: JSONValue = .object([
            "url": .string(finalURL),
            "title": .string(pageTitle),
            "html": .string(html),
            "cookies": .string(cookieHeader),
            "userAgent": .string(userAgent),
            "cookieList": .array(cookieList)
        ])
        finish(.success(result))
    }

    private static func cookies(from store: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { cookies in
                // Mirror cookies into the shared HTTP storage so later URLSession requests reuse the session.
                for cookie in cookies {
                    if let properties = cookie.properties {
                        let copy = HTTPCookie(properties: properties) ?? cookie
                        HTTPCookieStorage.shared.setCookie(copy)
                    } else {
                        HTTPCookieStorage.shared.setCookie(cookie)
                    }
                }
                continuation.resume(returning: cookies)
            }
        }
    }

    /// Returns true when the page looks like an anti-bot interstitial or an interactive challenge.
    static func isChallengePage(title: String, href: String, text: String) -> Bool {
        let haystack = "\(title)\n\(href)\n\(text)".lowercased()
        let markers = [
            "just a moment",
            "checking your browser",
            "attention required",
            "verify you are human",
            "verifying you are human",
            "enable javascript and cookies to continue",
            "checking if the site connection is secure",
            "cf-chl",
            "__cf_chl",
            "cf_chl_opt",
            "cf-turnstile",
            "challenge-platform",
            "challenges.cloudflare.com",
            "un instant",
            "vérification de votre navigateur",
            "verification de votre navigateur",
            "ddos-guard",
            "please stand by, while we are checking your browser",
            "complete the security check",
            "human verification",
            "bot verification",
            "hcaptcha",
            "recaptcha",
            "turnstile",
            "ray id",
            "captcha"
        ]
        for marker in markers where haystack.contains(marker) {
            // "captcha" alone can appear in normal pages (e.g. a login form). Only treat it as a challenge
            // when the page title/href suggests an interstitial.
            if marker == "captcha" {
                let head = "\(title)\n\(href)".lowercased()
                if !head.contains("captcha") && !head.contains("challenge") && !head.contains("verify") {
                    continue
                }
            }
            return true
        }
        return false
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !finished else { return }
        // A retry or challenge redirect gets a fresh navigation state.
        navigationError = nil
        didFinishNavigation = false
        errorPollCount = 0
        if pollTask == nil {
            startPollingIfNeeded()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !finished else { return }
        didFinishNavigation = true
        navigationError = nil
        startPollingIfNeeded()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !finished else { return }
        finish(.failure(HeadlessWebViewError.contentProcessTerminated))
    }

    private func handleNavigationError(_ error: Error) {
        guard !finished else { return }
        let nsError = error as NSError
        // Cancelled navigations and interrupted redirects are normal during challenge flows.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 101) { return }
        if nsError.code == 204 { return }
        let message = nsError.localizedDescription
        navigationError = message
        if !didFinishNavigation {
            // Give a challenge redirect a short chance to recover before giving up.
            errorPollCount += 1
            if errorPollCount >= 4 {
                finish(.failure(HeadlessWebViewError.navigationFailed(message)))
            } else {
                startPollingIfNeeded()
            }
        }
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Block popups: challenges and content must stay in the hidden view.
        return nil
    }
}
