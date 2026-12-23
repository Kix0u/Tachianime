import Foundation
import SwiftSoup

// MARK: - Base64 data:image decoding

/// Decodes inline `data:image/...` payloads and the loopback helper URLs built by
/// image interceptor libraries (`https://127.0.0.1/?image/...`) into a synthetic HTTP response.
enum PlatformDataImage {
    static func decode(urlString: String) -> (contentType: String, data: Data)? {
        var payload: String
        let loweredURL = urlString.lowercased()
        if loweredURL.hasPrefix("data:") {
            payload = String(urlString.dropFirst("data:".count))
            if let decoded = payload.removingPercentEncoding, decoded.lowercased().contains(";base64") {
                payload = decoded
            }
        } else if loweredURL.hasPrefix("https://127.0.0.1/?") || loweredURL.hasPrefix("http://127.0.0.1/?") {
            guard let query = urlString.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).last else {
                return nil
            }
            payload = String(query)
            if let decoded = payload.removingPercentEncoding { payload = decoded }
        } else {
            return nil
        }
        let lowered = payload.lowercased()
        guard lowered.hasPrefix("image") || lowered.hasPrefix(";base64") || lowered.hasPrefix("application/octet-stream") || lowered.hasPrefix("text/") else {
            return nil
        }
        let segments = payload.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        let metadata = segments.first.map(String.init) ?? payload
        let body = segments.count > 1 ? String(segments[1]) : ""
        let isBase64 = metadata.lowercased().contains(";base64")
        let decodedData: Data?
        if isBase64 {
            if metadata.lowercased().contains("charset=") {
                decodedData = Data(body.utf8)
            } else {
                var cleaned = body.removingPercentEncoding ?? body
                cleaned = cleaned.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
                cleaned = cleaned.replacingOccurrences(of: " ", with: "+")
                while cleaned.count % 4 != 0 { cleaned += "=" }
                decodedData = Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters])
            }
        } else {
            decodedData = (body.removingPercentEncoding ?? body).data(using: .utf8)
        }
        guard let data = decodedData else { return nil }
        let declaredType = metadata.split(separator: ";").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let contentType = declaredType.contains("/") ? declaredType : "image/jpeg"
        if contentType.lowercased().hasPrefix("image/svg") {
            return (contentType, data)
        }
        return (contentType, data)
    }
}

// MARK: - Jsoup helpers and interceptor shims

private func dvlDataImageElement(_ vm: DalvikVM, _ ref: UInt32) -> Element? {
    guard ref != 0, let state: DVLJsoupNodeState = vm.nativeObject(for: ref) else { return nil }
    return state.node as? Element
}

private func dvlDataImageAttrValue(_ vm: DalvikVM, element: Element, attr: String) -> String {
    if attr.lowercased().hasPrefix("abs:") {
        let name = String(attr.dropFirst(4))
        return (try? element.absUrl(name)) ?? (try? element.attr(attr)) ?? ""
    }
    return (try? element.attr(attr)) ?? ""
}

func installDataImageShims(registry: DalvikShimRegistry) {
    registry.registerFallback { vm, classDesc, method, signature, receiver, args in
        guard classDesc.contains("/lib/dataimage/") else {
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
        if classDesc.contains("DataImageInterceptorKt") || classDesc.contains("DataImageKt") || method == "dataImageAsUrl" || method == "dataImageAsUrlOrNull" {
            let elementRef = DVLSupport.ref(args, 0)
            let attr = DVLSupport.stringArg(vm, args, 1) ?? "src"
            guard let element = dvlDataImageElement(vm, elementRef) else {
                return method == "dataImageAsUrl" ? .object(vm.newString("")) : .nullObject
            }
            let raw = dvlDataImageAttrValue(vm, element: element, attr: attr)
            if raw.lowercased().hasPrefix("data") {
                let suffix = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).last.map(String.init) ?? ""
                return .object(vm.newString("https://127.0.0.1/?" + suffix))
            }
            return method == "dataImageAsUrl" ? .object(vm.newString(raw)) : .nullObject
        }
        if method == "<init>" || method == "<clinit>" {
            return .void
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}
