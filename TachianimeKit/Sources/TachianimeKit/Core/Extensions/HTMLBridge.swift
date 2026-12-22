import Foundation
import SwiftSoup

/// SwiftSoup-backed DOM bridge exposed to extensions through `html.parse(...)`.
///
/// Handles are only valid during a single extension call: the runtime resets the registry
/// before every top-level invocation so memory stays bounded.
final class HTMLBridge {
    private var elements: [Int: Element] = [:]
    private var nextHandle: Int = 1

    func reset() {
        elements.removeAll(keepingCapacity: true)
        nextHandle = 1
    }

    /// Dispatches one `html.*` action coming from JavaScript.
    func handle(action: String, payload: [String: JSONValue]) throws -> JSONValue {
        switch action {
        case "html.parse":
            let source = payload["html"]?.stringValue ?? ""
            let baseURL = payload["baseUrl"]?.stringValue ?? ""
            return try parse(html: source, baseURL: baseURL)
        case "html.select":
            return try select(handle: payload["handle"]?.intValue, css: payload["css"]?.stringValue ?? "", first: false)
        case "html.selectFirst":
            return try select(handle: payload["handle"]?.intValue, css: payload["css"]?.stringValue ?? "", first: true)
        case "html.text":
            let node = try lookupElement(payload["handle"]?.intValue)
            let value = try node.text()
            return .object(["text": .string(value)])
        case "html.ownText":
            let node = try lookupElement(payload["handle"]?.intValue)
            return .object(["text": .string(node.ownText())])
        case "html.html":
            let node = try lookupElement(payload["handle"]?.intValue)
            let value = try node.html()
            return .object(["html": .string(value)])
        case "html.attr":
            let node = try lookupElement(payload["handle"]?.intValue)
            let name = payload["name"]?.stringValue ?? ""
            guard node.hasAttr(name) else { return .object(["value": .null]) }
            let value = try node.attr(name)
            return .object(["value": .string(value)])
        case "html.hasAttr":
            let node = try lookupElement(payload["handle"]?.intValue)
            let name = payload["name"]?.stringValue ?? ""
            return .object(["value": .bool(node.hasAttr(name))])
        case "html.hasClass":
            let node = try lookupElement(payload["handle"]?.intValue)
            let name = payload["name"]?.stringValue ?? ""
            return .object(["value": .bool(node.hasClass(name))])
        default:
            throw ExtensionError.runtime("Action HTML inconnue : \(action)")
        }
    }

    // MARK: - Operations

    private func parse(html: String, baseURL: String) throws -> JSONValue {
        let document: Document
        do {
            document = try SwiftSoup.parse(html, baseURL)
        } catch {
            throw ExtensionError.runtime("HTML illisible : \(error.localizedDescription)")
        }
        return .object(["handle": .int(store(document))])
    }

    private func select(handle: Int?, css: String, first: Bool) throws -> JSONValue {
        let node = try lookupElement(handle)
        let selector = css.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selector.isEmpty else {
            throw ExtensionError.runtime("Sélecteur CSS vide.")
        }
        let matches: Elements
        do {
            matches = try node.select(selector)
        } catch {
            throw ExtensionError.runtime("Sélecteur CSS invalide « \(selector) » : \(error.localizedDescription)")
        }
        if first {
            if let match = matches.first() {
                return .object(["handle": .int(store(match))])
            }
            return .object(["handle": .null])
        }
        var handles: [JSONValue] = []
        handles.reserveCapacity(matches.size())
        for match in matches {
            handles.append(.int(store(match)))
        }
        return .object(["handles": .array(handles)])
    }

    // MARK: - Registry

    private func store(_ element: Element) -> Int {
        let handle = nextHandle
        nextHandle += 1
        elements[handle] = element
        return handle
    }

    private func lookupElement(_ handle: Int?) throws -> Element {
        guard let handle, let stored = elements[handle] else {
            throw ExtensionError.runtime("Élément HTML expiré ou invalide (les éléments ne sont valables que pendant un seul appel d'extension).")
        }
        return stored
    }
}
