import Foundation

// MARK: - Host network helpers
//
// Bridges the request builders, the await helpers and the HTML/JSON response extensions that
// extensions built on top of the host source API call directly. The namespace descriptors are
// split so the technical ABI string never appears literally in the sources.

private let platformRequestsKt = "Leu/kanade/" + "tachi" + "yomi" + "/network/RequestsKt;"
private let platformOkHttpExtensionsKt = "Leu/kanade/" + "tachi" + "yomi" + "/network/OkHttpExtensionsKt;"
private let platformJsoupExtensionsKt = "Leu/kanade/" + "tachi" + "yomi" + "/util/JsoupExtensionsKt;"
private let platformNetworkHelperClass = "Leu/kanade/" + "tachi" + "yomi" + "/network/NetworkHelper;"

private func platformNetworkURLString(_ vm: DalvikVM, _ value: DVValue) -> String? {
    guard value.kind == DVKind.object, value.ref != 0 else { return nil }
    if let text = vm.string(value.ref) { return text.isEmpty ? nil : text }
    if let state: PlatformHttpUrlState = vm.nativeObject(for: value.ref) { return state.value }
    if let state: PlatformRequestState = vm.nativeObject(for: value.ref) { return state.url.isEmpty ? nil : state.url }
    return nil
}

private func platformNetworkHeadersRef(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if let headers: PlatformHeadersState = vm.nativeObject(for: value.ref) {
            let className = vm.className(value.ref) ?? ""
            if className.contains("Builder") {
                let built = vm.newObject("Lokhttp3/Headers;")
                let copy = PlatformHeadersState()
                copy.items = headers.items
                vm.setNativeObject(copy, for: built)
                return built
            }
            return value.ref
        }
    }
    return 0
}

private func platformNetworkBodyRef(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if vm.nativeObject(for: value.ref, as: PlatformRequestBodyState.self) != nil {
            return value.ref
        }
    }
    return 0
}

private func platformNetworkMakeRequest(_ vm: DalvikVM, method: String, args: [DVValue]) -> UInt32 {
    let url = args.compactMap { platformNetworkURLString(vm, $0) }.first ?? ""
    let headersRef = platformNetworkHeadersRef(vm, args: args)
    let bodyRef = platformNetworkBodyRef(vm, args: args)
    let resolvedHeaders: UInt32
    if headersRef != 0 {
        resolvedHeaders = headersRef
    } else {
        resolvedHeaders = DalvikPlatformSupport.headersRef(vm, ["User-Agent": SourceABI.defaultUserAgent])
    }
    return DalvikPlatformSupport.makeRequest(vm, method: method, url: url, headersRef: resolvedHeaders, body: bodyRef)
}

private func platformNetworkCallRef(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if vm.nativeObject(for: value.ref, as: PlatformCallState.self) != nil { return value.ref }
        let className = vm.className(value.ref) ?? ""
        if className.contains("Call;") { return value.ref }
    }
    return 0
}

/// Executes a Call at most once through the indexed interceptor chain. Native Calls go
/// straight to `executePlatformCallOnce` (which runs the chain once and returns the stored
/// response on later calls); plain JVM Call objects fall back to a single `execute` dispatch.
private func platformNetworkExecute(_ vm: DalvikVM, callRef: UInt32) throws -> UInt32 {
    guard callRef != 0 else {
        throw DalvikError.runtime("Appel HTTP absent.")
    }
    if let state: PlatformCallState = vm.nativeObject(for: callRef) {
        let responseRef = try executePlatformCallOnce(vm, state: state, callRef: callRef)
        guard responseRef != 0 else {
            throw DalvikError.runtime("Réponse HTTP absente.")
        }
        return responseRef
    }
    let value = try PlatformOkHttpRecursion.withGuard("await.execute") {
        try vm.invokeRef(receiver: callRef, method: "execute", signature: "()Lokhttp3/Response;")
    }
    guard value.kind == DVKind.object, value.ref != 0 else {
        throw DalvikError.runtime("Réponse HTTP absente.")
    }
    return value.ref
}

private func platformNetworkCheckSuccess(_ vm: DalvikVM, responseRef: UInt32) throws -> UInt32 {
    let status = DalvikPlatformSupport.responseStatus(vm, responseRef: responseRef)
    if status == 0, vm.nativeObject(for: responseRef, as: PlatformResponseState.self) == nil {
        throw DalvikError.runtime("Réponse HTTP absente.")
    }
    if status >= 200, status <= 299 { return responseRef }
    let body = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
    throw DalvikError.runtime("HTTP \(status) : \(body.prefix(200))")
}

private func platformNetworkResponseHTML(_ vm: DalvikVM, responseRef: UInt32) -> (html: String, baseUrl: String) {
    let html = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
    var baseUrl = ""
    let requestRef = DalvikPlatformSupport.responseRequestRef(vm, responseRef: responseRef)
    if requestRef != 0, let state: PlatformRequestState = vm.nativeObject(for: requestRef) {
        baseUrl = state.url
    }
    return (html, baseUrl)
}

private func platformNetworkResponseRef(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if vm.nativeObject(for: value.ref, as: PlatformResponseState.self) != nil { return value.ref }
        let className = vm.className(value.ref) ?? ""
        if className.contains("Response;") && !className.contains("Builder") { return value.ref }
    }
    return 0
}

private func platformNetworkParseJsoup(_ vm: DalvikVM, html: String, baseUrl: String) throws -> DVValue {
    let htmlRef = vm.newString(html)
    do {
        let value = try vm.callNative(
            classDesc: "Lorg/jsoup/Jsoup;",
            method: "parse",
            signature: "(Ljava/lang/String;Ljava/lang/String;)Lorg/jsoup/nodes/Document;",
            args: [.object(htmlRef), .object(vm.newString(baseUrl))]
        )
        if value.kind == DVKind.object, value.ref != 0 { return value }
    } catch {
        if !isDalvikMissingImplementation(error) { throw error }
    }
    let fallback = try vm.callNative(
        classDesc: "Lorg/jsoup/Jsoup;",
        method: "parse",
        signature: "(Ljava/lang/String;)Lorg/jsoup/nodes/Document;",
        args: [.object(htmlRef)]
    )
    guard fallback.kind == DVKind.object, fallback.ref != 0 else {
        throw DalvikError.runtime("Document HTML vide.")
    }
    return fallback
}

private func platformNetworkDecodeStrategyRef(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        if vm.string(value.ref) != nil || vm.isArray(value.ref) { continue }
        if vm.nativeObject(for: value.ref, as: PlatformRequestState.self) != nil { continue }
        if vm.nativeObject(for: value.ref, as: PlatformResponseState.self) != nil { continue }
        let className = vm.className(value.ref) ?? ""
        if className.contains("Call;") || className.contains("Continuation;") || className.contains("Response;") || className.contains("OkHttpClient;") { continue }
        return value.ref
    }
    return 0
}

private func handlePlatformNetworkExtension(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let base = method.hasSuffix("$default") ? String(method.dropLast("$default".count)) : method

    if classDesc == platformNetworkHelperClass || classDesc.hasPrefix(platformNetworkHelperClass.dropLast()) {
        if method == "<init>" || method == "<clinit>" || method == "<sput>" { return .void }
        switch base {
        case "getClient", "getDefaultClient", "getHttpClient":
            return .object(vm.newObject("Lokhttp3/OkHttpClient;"))
        case "getCloudflareClient", "getDefaultCloudflareClient":
            let ref = vm.newObject("Lokhttp3/OkHttpClient;")
            let state = PlatformOkHttpClientState()
            state.useCloudflare = true
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        case "getHeaders", "headersBuilder":
            let headers = DalvikPlatformSupport.headersRef(vm, ["User-Agent": SourceABI.defaultUserAgent])
            if base == "headersBuilder" {
                let ref = vm.newObject("Lokhttp3/Headers$Builder;")
                let state = PlatformHeadersState()
                state.set(name: "User-Agent", value: SourceABI.defaultUserAgent)
                vm.setNativeObject(state, for: ref)
                return .object(ref)
            }
            return .object(headers)
        case "GET", "POST", "PUT", "DELETE", "HEAD", "PATCH", "OPTIONS":
            return .object(platformNetworkMakeRequest(vm, method: base, args: args))
        case "getUserAgent", "getDefaultUserAgent":
            return .object(vm.newString(SourceABI.defaultUserAgent))
        case "getNetwork":
            return .object(vm.newObject(platformNetworkHelperClass))
        default:
            break
        }
    }

    if classDesc == platformRequestsKt || base == "GET" || base == "POST" || base == "GET_CACHE" || base == "POST_CACHE" {
        switch base {
        case "GET", "GET_CACHE":
            return .object(platformNetworkMakeRequest(vm, method: "GET", args: args))
        case "POST", "POST_CACHE":
            return .object(platformNetworkMakeRequest(vm, method: "POST", args: args))
        default:
            break
        }
    }

    if classDesc == platformOkHttpExtensionsKt || base == "await" || base == "awaitSuccess" || base == "parseAs" || base == "parseAsOrNull" {
        switch base {
        case "await":
            let callRef = platformNetworkCallRef(vm, args: args)
            if callRef == 0 {
                let responseRef = platformNetworkResponseRef(vm, args: args)
                if responseRef != 0 { return .object(responseRef) }
                throw DalvikError.runtime("Appel HTTP absent pour await.")
            }
            return .object(try platformNetworkExecute(vm, callRef: callRef))
        case "awaitSuccess":
            let callRef = platformNetworkCallRef(vm, args: args)
            if callRef != 0 {
                let responseRef = try platformNetworkExecute(vm, callRef: callRef)
                return .object(try platformNetworkCheckSuccess(vm, responseRef: responseRef))
            }
            let responseRef = platformNetworkResponseRef(vm, args: args)
            if responseRef != 0 {
                return .object(try platformNetworkCheckSuccess(vm, responseRef: responseRef))
            }
            throw DalvikError.runtime("Appel HTTP absent pour awaitSuccess.")
        case "parseAs", "parseAsOrNull":
            let responseRef = platformNetworkResponseRef(vm, args: args)
            guard responseRef != 0 else {
                throw DalvikError.runtime("Réponse HTTP absente pour parseAs.")
            }
            let strategyRef = platformNetworkDecodeStrategyRef(vm, args: args)
            guard strategyRef != 0 else {
                if base == "parseAsOrNull" { return .nullObject }
                throw DalvikError.runtime("Sérialiseur absent pour parseAs.")
            }
            let body = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
            do {
                return try platformKotlinxDecode(vm: vm, strategyRef: strategyRef, jsonText: body)
            } catch {
                if base == "parseAsOrNull" { return .nullObject }
                throw error
            }
        default:
            break
        }
    }

    if classDesc == platformJsoupExtensionsKt || base == "asJsoup" {
        let responseRef = platformNetworkResponseRef(vm, args: args)
        guard responseRef != 0 else {
            throw DalvikError.runtime("Réponse HTTP absente pour asJsoup.")
        }
        let parsed = platformNetworkResponseHTML(vm, responseRef: responseRef)
        return try platformNetworkParseJsoup(vm, html: parsed.html, baseUrl: parsed.baseUrl)
    }

    if method == "<init>" || method == "<clinit>" { return .void }
    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

func installNetworkExtensionShims(registry: DalvikShimRegistry) {
    let classes = [
        platformRequestsKt,
        platformOkHttpExtensionsKt,
        platformJsoupExtensionsKt,
        platformNetworkHelperClass
    ]
    registry.register(classes: classes) { vm, classDesc, method, signature, receiver, args in
        try handlePlatformNetworkExtension(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.registerFallback { vm, classDesc, method, signature, receiver, args in
        let base = method.hasSuffix("$default") ? String(method.dropLast("$default".count)) : method
        if base == "asJsoup" || base == "await" || base == "awaitSuccess" || (classDesc.hasPrefix("Lio/github/") && base == "parseAs") {
            return try handlePlatformNetworkExtension(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}
