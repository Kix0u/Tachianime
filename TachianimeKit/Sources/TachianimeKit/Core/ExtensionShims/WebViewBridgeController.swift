import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Request and result models

/// One URL to open in the interactive WebView sheet.
struct WebViewRequest: Identifiable {
    let id: UUID
    var url: String
    var userAgent: String?
    var headers: [String: String]

    init(id: UUID = UUID(), url: String, userAgent: String? = nil, headers: [String: String] = [:]) {
        self.id = id
        self.url = url
        self.userAgent = userAgent
        self.headers = headers
    }
}

struct WebViewInteractiveCookie: Sendable {
    var name: String
    var value: String
    var domain: String
    var path: String
}

/// Final state of an interactive WebView session (page HTML, URL, cookies and User-Agent).
struct WebViewInteractiveResult: Sendable {
    var url: String
    var html: String
    var cookies: [WebViewInteractiveCookie]
    var userAgent: String

    var cookieHeader: String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func empty(url: String, userAgent: String) -> WebViewInteractiveResult {
        WebViewInteractiveResult(url: url, html: "", cookies: [], userAgent: userAgent)
    }
}

enum ExtensionWebViewBridgeError: LocalizedError {
    case invalidURL
    case noPresenter
    case timedOut
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "URL invalide pour la WebView."
        case .noPresenter: return "Aucune feuille WebView interactive n'est disponible pour résoudre le défi."
        case .timedOut: return "La validation du défi dans la WebView a expiré."
        case .cancelled: return "Validation WebView annulée."
        }
    }
}

// MARK: - Cookie synchronization

/// Copies WebKit cookies into the shared stores used by `URLSession` and the OkHttp shim.
enum ExtensionWebViewCookieSync {
    static func header(for cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func records(from cookies: [HTTPCookie]) -> [WebViewInteractiveCookie] {
        cookies.map { WebViewInteractiveCookie(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path) }
    }

    @MainActor
    static func allCookies(from store: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    @MainActor
    static func sync(cookies: [HTTPCookie], pageURL: String) {
        for cookie in cookies {
            if let properties = cookie.properties {
                let copy = HTTPCookie(properties: properties) ?? cookie
                HTTPCookieStorage.shared.setCookie(copy)
            } else {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
        }
        let header = header(for: cookies)
        if !header.isEmpty, !pageURL.isEmpty {
            PlatformCookieStore.shared.set(url: pageURL, cookie: header)
        }
        for cookie in cookies {
            let trimmed = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            guard !trimmed.isEmpty else { continue }
            let path = cookie.path.isEmpty ? "/" : cookie.path
            PlatformCookieStore.shared.set(url: "https://\(trimmed)\(path)", cookie: "\(cookie.name)=\(cookie.value)")
        }
    }

    /// Builds a Cookie header combining the WebView cookie jar and the shared HTTP cookie storage.
    @MainActor
    static func cookieHeader(for urlString: String) -> String? {
        var names = Set<String>()
        var pairs: [String] = []
        func append(name: String, value: String) {
            guard !name.isEmpty, names.insert(name).inserted else { return }
            pairs.append("\(name)=\(value)")
        }
        if let url = URL(string: urlString) {
            for cookie in HTTPCookieStorage.shared.cookies(for: url) ?? [] {
                append(name: cookie.name, value: cookie.value)
            }
        }
        if let stored = PlatformCookieStore.shared.cookie(url: urlString) {
            for piece in stored.split(separator: ";") {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                guard let equals = trimmed.firstIndex(of: "=") else { continue }
                let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
                let value = String(trimmed[trimmed.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
                append(name: name, value: value)
            }
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }
}

// MARK: - Controller

/// Presents the interactive WebView sheet, both from extension buttons and from the automatic
/// Cloudflare/CAPTCHA fallback of the headless solver.
@MainActor
final class WebViewBridgeController: ObservableObject {
    static let shared = WebViewBridgeController()

    @Published var request: WebViewRequest?
    @Published var isPresented: Bool = false

    private var waiters: [(id: UUID, continuation: CheckedContinuation<WebViewInteractiveResult, Error>)] = []
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    private var presentedIDs = Set<UUID>()

    private init() {}

    /// Opens the sheet without waiting for its result (manual WebView buttons).
    func present(url: String, userAgent: String? = nil, headers: [String: String] = [:]) {
        guard let normalized = Self.normalize(url) else { return }
        if let current = request {
            resolve(id: current.id, with: .failure(ExtensionWebViewBridgeError.cancelled))
        }
        request = WebViewRequest(url: normalized, userAgent: userAgent, headers: headers)
        isPresented = true
    }

    /// Opens the sheet and suspends until the user taps « Terminé » (or dismisses it).
    func presentAndWait(
        url: String,
        userAgent: String? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval = 180
    ) async throws -> WebViewInteractiveResult {
        guard let normalized = Self.normalize(url) else {
            throw ExtensionWebViewBridgeError.invalidURL
        }
        if let current = request {
            resolve(id: current.id, with: .failure(ExtensionWebViewBridgeError.cancelled))
        }
        let item = WebViewRequest(url: normalized, userAgent: userAgent, headers: headers)
        request = item
        isPresented = true
        let waitSeconds = max(timeout, 30)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WebViewInteractiveResult, Error>) in
            waiters.append((item.id, continuation))
            timeoutTasks[item.id] = Task { @MainActor [weak self] in
                let nanoseconds = UInt64(waitSeconds * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                self?.resolve(id: item.id, with: .failure(ExtensionWebViewBridgeError.timedOut))
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.waiters.contains(where: { $0.id == item.id }) else { return }
                if !self.presentedIDs.contains(item.id) {
                    self.resolve(id: item.id, with: .failure(ExtensionWebViewBridgeError.noPresenter))
                }
            }
        }
    }

    func sheetDidAppear(_ id: UUID) {
        presentedIDs.insert(id)
    }

    func sheetDidDisappear(_ id: UUID) {
        presentedIDs.remove(id)
        if request?.id == id {
            resolve(id: id, with: .failure(ExtensionWebViewBridgeError.cancelled))
        }
    }

    func sheetDidFinish(_ id: UUID, result: WebViewInteractiveResult) {
        resolve(id: id, with: .success(result))
    }

    func sheetDidFail(_ id: UUID, error: Error) {
        resolve(id: id, with: .failure(error))
    }

    /// Dismisses the sheet and cancels a pending wait, if any.
    func dismiss() {
        if let current = request {
            resolve(id: current.id, with: .failure(ExtensionWebViewBridgeError.cancelled))
        } else {
            isPresented = false
        }
    }

    private func resolve(id: UUID, with result: Result<WebViewInteractiveResult, Error>) {
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(with: result)
        }
        if request?.id == id {
            request = nil
            isPresented = false
        }
    }

    private static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url.absoluteString
    }
}

// MARK: - Interactive model

@MainActor
final class ExtensionWebViewModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var addressText: String = ""
    @Published var isLoading: Bool = false
    @Published var progress: Double = 0
    @Published var pageTitle: String = ""
    @Published var isChallenge: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var lastError: String?

    private weak var webView: WKWebView?
    private var request: WebViewRequest?
    private var attached = false

    func attach(_ view: WKWebView, request: WebViewRequest) {
        let isNewView = self.webView !== view
        self.webView = view
        self.request = request
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsLinkPreview = false
        let userAgent = request.userAgent?.isEmpty == false ? (request.userAgent ?? "") : DalvikPlatformSupport.defaultUserAgent
        view.customUserAgent = userAgent
        guard !attached || isNewView else { return }
        attached = true
        addressText = request.url
        load(request.url)
    }

    func load(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            lastError = "URL invalide."
            return
        }
        lastError = nil
        isChallenge = false
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let userAgent = request?.userAgent?.isEmpty == false ? (request?.userAgent ?? "") : DalvikPlatformSupport.defaultUserAgent
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.setValue("fr-FR,fr;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        for (name, value) in request?.headers ?? [:] where !name.isEmpty && name.lowercased() != "user-agent" {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        addressText = url.absoluteString
        isLoading = true
        progress = 0.08
        webView?.load(urlRequest)
    }

    func reload() {
        lastError = nil
        isChallenge = false
        isLoading = true
        progress = 0.08
        if let url = webView?.url ?? URL(string: addressText) {
            var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            let userAgent = request?.userAgent?.isEmpty == false ? (request?.userAgent ?? "") : DalvikPlatformSupport.defaultUserAgent
            urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            for (name, value) in request?.headers ?? [:] where !name.isEmpty && name.lowercased() != "user-agent" {
                urlRequest.setValue(value, forHTTPHeaderField: name)
            }
            webView?.load(urlRequest)
        } else {
            webView?.reload()
        }
    }

    func goBack() {
        if webView?.canGoBack == true { webView?.goBack() }
    }

    func goForward() {
        if webView?.canGoForward == true { webView?.goForward() }
    }

    /// Collects the final HTML, URL, cookies and User-Agent, then syncs cookies to the network stores.
    func finish() async -> WebViewInteractiveResult {
        guard let webView else {
            let userAgent = request?.userAgent?.isEmpty == false ? (request?.userAgent ?? "") : DalvikPlatformSupport.defaultUserAgent
            return .empty(url: request?.url ?? addressText, userAgent: userAgent)
        }
        let htmlScript = "document.documentElement ? document.documentElement.outerHTML : (document.body ? document.body.innerHTML : '')"
        let html = ((try? await webView.evaluateJavaScript(htmlScript)) as? String) ?? ""
        let userAgent = ((try? await webView.evaluateJavaScript("navigator.userAgent")) as? String)
            ?? webView.customUserAgent
            ?? DalvikPlatformSupport.defaultUserAgent
        let finalURL = webView.url?.absoluteString ?? addressText
        let cookies = await ExtensionWebViewCookieSync.allCookies(from: webView.configuration.websiteDataStore.httpCookieStore)
        ExtensionWebViewCookieSync.sync(cookies: cookies, pageURL: finalURL)
        return WebViewInteractiveResult(
            url: finalURL,
            html: html,
            cookies: ExtensionWebViewCookieSync.records(from: cookies),
            userAgent: userAgent
        )
    }

    // MARK: Navigation delegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        progress = max(progress, 0.2)
        lastError = nil
        isChallenge = false
        if let raw = webView.url?.absoluteString, !raw.isEmpty, !raw.hasPrefix("about:") {
            addressText = raw
        }
        refreshNavigationState(webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        progress = max(progress, 0.65)
        if let raw = webView.url?.absoluteString, !raw.isEmpty, !raw.hasPrefix("about:") {
            addressText = raw
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        progress = 1
        if let raw = webView.url?.absoluteString, !raw.isEmpty, !raw.hasPrefix("about:") {
            addressText = raw
        }
        if let title = webView.title, !title.isEmpty {
            pageTitle = title
        }
        refreshNavigationState(webView)
        detectChallenge(in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoading = false
        progress = 0
        lastError = "Le processus de contenu WebView s'est arrêté."
    }

    private func handleFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 101) { return }
        isLoading = false
        progress = 0
        lastError = nsError.localizedDescription
    }

    private func refreshNavigationState(_ webView: WKWebView) {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    private func detectChallenge(in webView: WKWebView) {
        let probe = """
        (function () {
          try {
            var body = document.body;
            var text = body ? String(body.innerText || body.textContent || '') : '';
            return JSON.stringify({
              title: String(document.title || ''),
              href: String(location.href || ''),
              text: text.slice(0, 1200)
            });
          } catch (e) {
            return JSON.stringify({ title: '', href: '', text: '' });
          }
        })()
        """
        Task { @MainActor [weak self, weak webView] in
            guard let webView else { return }
            let raw = try? await webView.evaluateJavaScript(probe)
            guard let self else { return }
            var title = webView.title ?? ""
            var href = webView.url?.absoluteString ?? ""
            var text = ""
            if let string = raw as? String,
               let data = string.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                title = (object["title"] as? String) ?? title
                href = (object["href"] as? String) ?? href
                text = (object["text"] as? String) ?? ""
            }
            self.isChallenge = HeadlessWebViewSolver.isChallengePage(title: title, href: href, text: text)
        }
    }

    // MARK: UI delegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            let userAgent = request?.userAgent?.isEmpty == false ? (request?.userAgent ?? "") : DalvikPlatformSupport.defaultUserAgent
            urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            webView.load(urlRequest)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        completionHandler(defaultText)
    }
}

// MARK: - SwiftUI sheet

@MainActor
struct ExtensionWebViewSheet: View {
    let request: WebViewRequest
    @ObservedObject private var controller = WebViewBridgeController.shared
    @StateObject private var model = ExtensionWebViewModel()
    @State private var isFinishing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                addressBar
                if model.isLoading {
                    ProgressView(value: min(max(model.progress, 0.05), 1))
                        .tint(Color.accentColor)
                }
                if model.isChallenge {
                    challengeBanner
                }
                if let lastError = model.lastError, !lastError.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(lastError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                }
                ExtensionWebViewRepresentable(model: model, request: request)
                    .ignoresSafeArea(edges: .bottom)
            }
            .background(Color(.systemBackground))
            .navigationTitle(model.pageTitle.isEmpty ? "WebView" : model.pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!model.canGoBack)
                    .accessibilityLabel("Précédent")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Terminé") {
                        finish()
                    }
                    .fontWeight(.semibold)
                    .disabled(isFinishing)
                }
            }
        }
        .onAppear {
            controller.sheetDidAppear(request.id)
        }
        .onDisappear {
            controller.sheetDidDisappear(request.id)
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Adresse", text: $model.addressText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .lineLimit(1)
                    .onSubmit {
                        model.load(model.addressText)
                    }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button {
                model.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .padding(8)
            }
            .accessibilityLabel("Rafraîchir")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var challengeBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .foregroundStyle(.blue)
            Text("Un défi de vérification est en cours. Terminez-le puis touchez « Terminé ».")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func finish() {
        guard !isFinishing else { return }
        isFinishing = true
        Task { @MainActor in
            let result = await model.finish()
            isFinishing = false
            controller.sheetDidFinish(request.id, result: result)
        }
    }
}

@MainActor
struct ExtensionWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var model: ExtensionWebViewModel
    let request: WebViewRequest

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.allowsLinkPreview = false
        model.attach(view, request: request)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
private struct ExtensionWebViewSheetModifier: ViewModifier {
    @ObservedObject private var controller = WebViewBridgeController.shared

    func body(content: Content) -> some View {
        content.sheet(
            item: Binding(
                get: { controller.request },
                set: { newValue in
                    if newValue == nil {
                        controller.dismiss()
                    }
                }
            )
        ) { request in
            ExtensionWebViewSheet(request: request)
                .id(request.id)
        }
    }
}

extension View {
    /// Attaches the interactive WebView sheet used by extensions to clear browser challenges.
    @MainActor
    func presentsExtensionWebView() -> some View {
        modifier(ExtensionWebViewSheetModifier())
    }
}
