import CoreFoundation
import Foundation
import UIKit
import WebKit

struct PlatformWebSolution {
    var url: String?
    var title: String?
    var html: String
    var cookies: String?
    var userAgent: String?
}

private final class PlatformWebResultBox<T>: @unchecked Sendable {
    var value: Result<T, Error>?
}

/// Bridges synchronous shims running on an extension queue to main-actor WebKit work.
enum PlatformWebSupport {
    static func runOnMain<T>(timeout: TimeInterval = 90, _ operation: @escaping @MainActor () async throws -> T) throws -> T {
        if Thread.isMainThread {
            throw DalvikError.runtime("Opération WebView demandée depuis le fil principal.")
        }
        let box = PlatformWebResultBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            do {
                box.value = .success(try await operation())
            } catch {
                box.value = .failure(error)
            }
            semaphore.signal()
        }
        let waitResult = semaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            throw DalvikError.runtime("Délai WebView dépassé.")
        }
        guard let value = box.value else {
            throw DalvikError.runtime("Résultat WebView indisponible.")
        }
        return try value.get()
    }

    /// Silent headless attempt first; if a Cloudflare/CAPTCHA challenge persists, the solver
    /// automatically switches to the interactive WebView sheet and returns its final state.
    static func solve(urlString: String, userAgent: String?, timeout: TimeInterval) throws -> PlatformWebSolution {
        let value = try runOnMain(timeout: timeout + 140) {
            var options = HeadlessWebViewOptions()
            options.timeout = timeout
            options.interactiveFallback = true
            options.challengeGracePeriod = min(max(timeout * 0.25, 5), 12)
            options.userAgent = (userAgent?.isEmpty == false) ? userAgent : DalvikPlatformSupport.defaultUserAgent
            return try await HeadlessWebViewSolver.shared.solve(urlString: urlString, options: options)
        }
        let object = value.objectValue
        let html = object?["html"]?.stringValue ?? ""
        let finalURL = object?["url"]?.stringValue
        let title = object?["title"]?.stringValue
        var cookies = object?["cookies"]?.stringValue
        if cookies == nil, let list = object?["cookieList"]?.arrayValue {
            let pairs = list.compactMap { item -> String? in
                guard let dict = item.objectValue, let name = dict["name"]?.stringValue else { return nil }
                let cookieValue = dict["value"]?.stringValue ?? ""
                return "\(name)=\(cookieValue)"
            }
            cookies = pairs.isEmpty ? nil : pairs.joined(separator: "; ")
        }
        let ua = object?["userAgent"]?.stringValue
        if let cookies, !cookies.isEmpty, let finalURL, !finalURL.isEmpty {
            PlatformCookieStore.shared.set(url: finalURL, cookie: cookies)
        }
        if let list = object?["cookieList"]?.arrayValue {
            for item in list {
                guard let dict = item.objectValue, let name = dict["name"]?.stringValue else { continue }
                let cookieValue = dict["value"]?.stringValue ?? ""
                let domain = (dict["domain"]?.stringValue ?? "").hasPrefix(".") ? String((dict["domain"]?.stringValue ?? "").dropFirst()) : (dict["domain"]?.stringValue ?? "")
                let path = dict["path"]?.stringValue ?? "/"
                guard !domain.isEmpty else { continue }
                PlatformCookieStore.shared.set(url: "https://\(domain)\(path.isEmpty ? "/" : path)", cookie: "\(name)=\(cookieValue)")
            }
        }
        return PlatformWebSolution(url: finalURL, title: title, html: html, cookies: cookies, userAgent: ua)
    }

    static func evaluateJavaScript(html: String?, urlString: String?, script: String, timeout: TimeInterval = 30) throws -> String {
        let baseURL = urlString.flatMap { URL(string: $0) }
        return try runOnMain(timeout: timeout + 10) {
            let evaluator = PlatformWebEvaluator()
            return try await evaluator.run(html: html, baseURL: baseURL, script: script, timeout: timeout)
        }
    }
}

@MainActor
private final class PlatformWebEvaluator: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<String, Error>?
    private var webView: WKWebView?
    private var timeoutTask: Task<Void, Never>?
    private var script = ""
    private var finished = false

    func run(html: String?, baseURL: URL?, script: String, timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            self.continuation = continuation
            self.script = script
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .default()
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
            view.navigationDelegate = self
            view.customUserAgent = DalvikPlatformSupport.defaultUserAgent
            self.webView = view
            if let html {
                view.loadHTMLString(html, baseURL: baseURL)
            } else if let baseURL {
                view.load(URLRequest(url: baseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: max(5, timeout)))
            } else {
                self.finish(.failure(DalvikError.runtime("Page WebView absente pour le script JavaScript.")))
                return
            }
            self.timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(1, timeout) * 1_000_000_000))
                await MainActor.run {
                    self?.finish(.failure(DalvikError.runtime("Délai d'exécution JavaScript dépassé.")))
                }
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        let pending = continuation
        continuation = nil
        webView?.navigationDelegate = nil
        webView = nil
        pending?.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let script = self.script
        webView.evaluateJavaScript(script) { [weak self] value, error in
            let result: Result<String, Error>
            if let error {
                result = .failure(DalvikError.runtime("JavaScript WebView : \(error.localizedDescription)"))
            } else if value == nil || value is NSNull {
                result = .success("null")
            } else if let text = value as? String {
                if let data = try? JSONSerialization.data(withJSONObject: [text]),
                   let encoded = String(data: data, encoding: .utf8),
                   encoded.count >= 2 {
                    result = .success(String(encoded.dropFirst().dropLast()))
                } else {
                    result = .success("\"\(text)\"")
                }
            } else if let object = value, JSONSerialization.isValidJSONObject(object),
                      let data = try? JSONSerialization.data(withJSONObject: object),
                      let encoded = String(data: data, encoding: .utf8) {
                result = .success(encoded)
            } else if let number = value as? NSNumber {
                result = .success(number.boolValue && CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue)
            } else {
                result = .success(String(describing: value!))
            }
            Task { @MainActor [weak self] in
                self?.finish(result)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(DalvikError.runtime("Navigation WebView : \(error.localizedDescription)")))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(DalvikError.runtime("Navigation WebView : \(error.localizedDescription)")))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(DalvikError.runtime("Processus WebView interrompu.")))
    }
}
