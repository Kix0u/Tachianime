import Foundation

/// Technical descriptors of the extension API consumed by the Dalvik interpreter.
/// The namespace strings are ABI identifiers only; they never appear in the interface.
enum SourceABI {
    static let namespace = "Leu/kanade/" + "tachi" + "yomi" + "/animesource"
    static let model = namespace + "/model"
    static let online = namespace + "/online"
    static let network = "Leu/kanade/" + "tachi" + "yomi" + "/network/"

    static let sAnime = model + "/SAnime;"
    static let sEpisode = model + "/SEpisode;"
    static let video = model + "/Video;"
    static let track = model + "/Track;"
    static let animesPage = model + "/AnimesPage;"
    static let animeFilterList = model + "/AnimeFilterList;"
    static let filterPrefix = model + "/AnimeFilter"
    static let filterHeader = filterPrefix + "$Header;"
    static let filterSeparator = filterPrefix + "$Separator;"
    static let filterText = filterPrefix + "$Text;"
    static let filterCheckBox = filterPrefix + "$CheckBox;"
    static let filterTriState = filterPrefix + "$TriState;"
    static let filterSelect = filterPrefix + "$Select;"
    static let filterSort = filterPrefix + "$Sort;"
    static let filterSortSelection = filterPrefix + "$Sort$Selection;"
    static let filterMultiSelect = filterPrefix + "$MultiSelect;"
    static let filterGroup = filterPrefix + "$Group;"

    static let animeSource = namespace + "/AnimeSource;"
    static let animeCatalogueSource = namespace + "/AnimeCatalogueSource;"
    static let configurableAnimeSource = namespace + "/ConfigurableAnimeSource;"
    static let animeSourceFactory = namespace + "/AnimeSourceFactory;"
    static let sourceFactory = namespace + "/SourceFactory;"
    static let animeHttpSource = online + "/AnimeHttpSource;"
    static let parsedAnimeHttpSource = online + "/ParsedAnimeHttpSource;"
    static let httpAnimeSource = online + "/HttpAnimeSource;"
    static let resolvableAnimeSource = online + "/ResolvableAnimeSource;"
    static let legacyParsedSource = "Lkeiyoushi/utils/ParsedAnimeHttpLegacySource;"
    static let networkHelper = network + "NetworkHelper;"

    static let request = "Lokhttp3/Request;"
    static let response = "Lokhttp3/Response;"
    static let headersBuilder = "Lokhttp3/Headers$Builder;"
    static let headers = "Lokhttp3/Headers;"
    static let okHttpClient = "Lokhttp3/OkHttpClient;"
    static let document = "Lorg/jsoup/nodes/Document;"
    static let element = "Lorg/jsoup/nodes/Element;"
    static let jsoupClass = "Lorg/jsoup/Jsoup;"
    static let list = "Ljava/util/List;"
    static let arrayList = "Ljava/util/ArrayList;"
    static let continuation = "Lkotlin/coroutines/Continuation;"

    static let defaultUserAgent = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"

    static var sAnimeCompanion: String { String(sAnime.dropLast()) + "$Companion;" }
    static var sEpisodeCompanion: String { String(sEpisode.dropLast()) + "$Companion;" }

    static var filterClasses: [String] {
        [filterHeader, filterSeparator, filterText, filterCheckBox, filterTriState, filterSelect, filterSort, filterSortSelection, filterMultiSelect, filterGroup]
    }

    static var baseClasses: [String] {
        [
            animeSource,
            animeCatalogueSource,
            configurableAnimeSource,
            animeSourceFactory,
            sourceFactory,
            animeHttpSource,
            parsedAnimeHttpSource,
            httpAnimeSource,
            resolvableAnimeSource,
            legacyParsedSource
        ]
    }

    static var modelClasses: [String] {
        [sAnime, sEpisode, video, track, animesPage, sAnimeCompanion, sEpisodeCompanion] + filterClasses
    }
}

/// Returns true when an engine diagnostic means that a method has no bytecode and no native
/// shim. Java/Kotlin exceptions raised by extension bytecode (including their stack trace)
/// are real runtime failures and must never be classified as a missing implementation,
/// otherwise callers could silently fall back to a legacy request/parse pair.
func isDalvikMissingImplementation(_ error: Error) -> Bool {
    let message: String
    if let localized = error as? LocalizedError, let description = localized.errorDescription {
        message = description
    } else {
        message = error.localizedDescription
    }
    let lowered = message.lowercased()
    if lowered.contains("exception")
        || lowered.contains("caused by:")
        || lowered.contains("\n\tat ")
        || lowered.contains(" at ")
        || lowered.contains("error:") {
        return false
    }
    return lowered.contains("méthode native non prise en charge")
        || lowered.contains("methode native non prise en charge")
        || lowered.contains("méthode introuvable")
        || lowered.contains("methode introuvable")
        || lowered.contains("unsupported method")
        || lowered.contains("no implementation")
}

/// Registers the standard source API shims (models, filters, HTTP source defaults).
func installSourceShims(registry: DalvikShimRegistry, host: DalvikShimHost) {
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try handleSourceCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.register(classes: SourceABI.baseClasses + SourceABI.modelClasses, handler: handler)
    registry.register(prefix: SourceABI.namespace + "/", handler: handler)
    registry.registerFallback(handler)
}

private enum SourcePageStyle {
    case popular
    case latest
    case search
}

private struct SourcePageHooks {
    let selectorNames: [String]
    let fromElementNames: [String]
    let nextSelectorNames: [String]
    let elementSignature: String
}

private let popularHooks = SourcePageHooks(
    selectorNames: ["popularAnimeSelector"],
    fromElementNames: ["popularAnimeFromElement"],
    nextSelectorNames: ["popularAnimeNextPageSelector"],
    elementSignature: "(\(SourceABI.element))\(SourceABI.sAnime)"
)

private let latestHooks = SourcePageHooks(
    selectorNames: ["latestUpdatesSelector", "latestAnimeSelector"],
    fromElementNames: ["latestUpdatesFromElement", "latestAnimeFromElement"],
    nextSelectorNames: ["latestUpdatesNextPageSelector", "latestAnimeNextPageSelector"],
    elementSignature: "(\(SourceABI.element))\(SourceABI.sAnime)"
)

private let searchHooks = SourcePageHooks(
    selectorNames: ["searchAnimeSelector"],
    fromElementNames: ["searchAnimeFromElement"],
    nextSelectorNames: ["searchAnimeNextPageSelector"],
    elementSignature: "(\(SourceABI.element))\(SourceABI.sAnime)"
)

// MARK: - Enum singletons

/// Keeps reference-identity singletons (for example the `FetchType` enum constants) alive per VM.
/// Extension bytecode compares enum constants with `if-acmp` reference equality.
final class SourceEnumSingletons: @unchecked Sendable {
    private final class Box {
        weak var vm: DalvikVM?
        var values: [String: UInt32] = [:]

        init(_ vm: DalvikVM) {
            self.vm = vm
        }
    }

    static let shared = SourceEnumSingletons()
    private let lock = NSLock()
    private var storage: [ObjectIdentifier: Box] = [:]

    func ref(for vm: DalvikVM, key: String, make: () -> UInt32) -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(vm)
        if let box = storage[id], box.vm === vm {
            if let existing = box.values[key] { return existing }
            let ref = make()
            box.values[key] = ref
            return ref
        }
        let ref = make()
        let box = Box(vm)
        box.values[key] = ref
        storage[id] = box
        return ref
    }
}

// MARK: - Dispatch

private func handleSourceCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let isModel = isModelOrFilterClass(classDesc)

    if classDesc.hasSuffix("/AnimeFilterList;") {
        return try handleAnimeFilterListCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    if classDesc.hasSuffix("/Hoster$Companion;") {
        if method == "<init>" || method == "<clinit>" { return .void }
        if method == "toHosterList" { return args.first ?? .nullObject }
    }

    if method == "<init>" {
        if isModel {
            return try handleModelConstructor(vm: vm, classDesc: classDesc, receiver: receiver, args: args, signature: signature)
        }
        if receiver != 0, vm.fieldRef(receiver, "network") == 0 {
            vm.setFieldRef(receiver, "network", vm.newObject(SourceABI.networkHelper))
        }
        return .void
    }

    if method == "<clinit>" {
        return .void
    }
    if method == "<sget>" {
        let fieldName = signature.split(separator: ":").first.map(String.init) ?? ""
        if fieldName == "Companion" {
            if classDesc == SourceABI.sAnime || classDesc == String(SourceABI.sAnime.dropLast()) + ";" {
                return .object(vm.newObject(SourceABI.sAnimeCompanion))
            }
            if classDesc == SourceABI.sEpisode {
                return .object(vm.newObject(SourceABI.sEpisodeCompanion))
            }
            if classDesc.hasSuffix("/Hoster;") || classDesc.hasSuffix("/SAnime;") || classDesc.hasSuffix("/SEpisode;") {
                let base = classDesc.hasSuffix(";") ? String(classDesc.dropLast()) : classDesc
                return .object(vm.newObject(base + "$Companion;"))
            }
        }
        if classDesc.hasSuffix("/FetchType;") {
            let ref = SourceEnumSingletons.shared.ref(for: vm, key: classDesc + fieldName) {
                let value = vm.newObject(classDesc)
                vm.setFieldString(value, "name", fieldName)
                return value
            }
            return .object(ref)
        }
        throw DalvikError.methodNotFound("\(classDesc)-><sget>\(signature)")
    }
    if method == "<sput>" {
        return .void
    }

    if method == "create" {
        if classDesc == SourceABI.sAnime || classDesc == SourceABI.sAnimeCompanion {
            return .object(makeSAnime(vm))
        }
        if classDesc == SourceABI.sEpisode || classDesc == SourceABI.sEpisodeCompanion {
            return .object(makeSEpisode(vm))
        }
    }

    if method == "setUrlWithoutDomain" {
        if isModel {
            // Model receiver form: setUrlWithoutDomain(url).
            let value = args.first.flatMap { vm.stringValue(of: $0) } ?? ""
            vm.setFieldString(receiver, "url", value)
            return .void
        }
        // Base HTTP source helper invoked through the native source base stub:
        // setUrlWithoutDomain(SAnime/SEpisode, String). The class descriptor is the
        // source base class (R8-minified or not), so the model is the first argument.
        if args.count >= 2, args[0].kind == DVKind.object, args[0].ref != 0 {
            let value = vm.stringValue(of: args[1]) ?? ""
            vm.setFieldString(args[0].ref, "url", value)
        }
        return .void
    }

    if isModel, (method.hasPrefix("get") || method.hasPrefix("set") || method.hasPrefix("is")) {
        return try handlePropertyAccess(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }

    // Strict bytecode-first dispatch: an executable override declared by the concrete
    // extension class (or one of its DEX superclasses) always runs before any native
    // source-base default, even when the receiver is an R8-minified subclass.
    if let forwarded = try forwardToSourceBytecode(vm: vm, method: method, receiver: receiver, args: args) {
        return forwarded
    }

    // Shared HTTP source defaults.
    switch method {
    case "headersBuilder":
        // Native base implementation: build the default builder directly. It never
        // calls getHeaders() or headersBuilder() back on the receiver.
        return .object(makeHeadersBuilder(vm))
    case "getHeaders":
        if receiver != 0, isBuildingSourceHeaders(receiver: receiver) {
            return .object(defaultSourceHeadersRef(vm))
        }
        return .object(try buildHeadersRef(vm, receiver: receiver))
    case "getNetwork":
        let descriptor = returnDescriptor(signature)
        let target = descriptor.hasPrefix("L") && descriptor.hasSuffix(";") ? descriptor : SourceABI.networkHelper
        return .object(vm.newObject(target))
    case "getClient":
        return .object(try makeDefaultClient(vm))
    case "getSupportsLatest":
        return .bool(vm.fieldBool(receiver, "supportsLatest"))
    case "getId":
        return .long(vm.fieldLong(receiver, "id"))
    case "getVersionId":
        let version = vm.fieldValue(receiver, "versionId")?.intValue ?? 0
        return .int32(version > 0 ? version : 1)
    case "getName":
        return .object(vm.newString(vm.fieldString(receiver, "name") ?? ""))
    case "getLang":
        return .object(vm.newString(vm.fieldString(receiver, "lang") ?? ""))
    case "getBaseUrl":
        return .object(vm.newString(vm.fieldString(receiver, "baseUrl") ?? ""))
    case "getFilterList":
        let listRef = try makeEmptyFilterList(vm)
        return .object(listRef)
    case "getUrlWithoutDomain":
        let raw = args.first.flatMap { vm.stringValue(of: $0) } ?? ""
        return .object(vm.newString(urlWithoutDomain(raw)))
    case "getAnimeUrl":
        let base = receiverBaseUrl(vm, receiver: receiver)
        guard let argument = args.first, argument.kind == DVKind.object, argument.ref != 0 else {
            return .object(vm.newString(base))
        }
        let resolved = resolveFromBase(vm.fieldString(argument.ref, "url") ?? "", base: base)
        return .object(vm.newString(resolved))
    case "getEpisodeUrl":
        let base = receiverBaseUrl(vm, receiver: receiver)
        guard let argument = args.first, argument.kind == DVKind.object, argument.ref != 0 else {
            return .object(vm.newString(base))
        }
        let resolved = resolveFromBase(vm.fieldString(argument.ref, "url") ?? "", base: base)
        return .object(vm.newString(resolved))
    default:
        break
    }

    // High-level catalogue / details API (non-Rx Kotlin methods). These shims are only reached
    // when the extension library base classes are absent from the APK bytecode.
    switch method {
    case "getPopularAnime", "fetchPopularAnime":
        let page = DVValue.int(Int(args.first?.intValue ?? 1))
        return try requestAndParse(
            vm: vm,
            receiver: receiver,
            requestMethod: "popularAnimeRequest",
            requestSignature: "(I)\(SourceABI.request)",
            requestArgs: [page],
            fallback: { try makeSourceRequest(vm: vm, receiver: receiver, path: "/popular?page=\(page.intValue)") },
            parseCandidates: [("popularAnimeParse", "(\(SourceABI.response))\(SourceABI.animesPage)")]
        )
    case "getLatestUpdates", "getLatestAnime", "fetchLatestUpdates", "fetchLatestAnime":
        let page = DVValue.int(Int(args.first?.intValue ?? 1))
        return try requestAndParse(
            vm: vm,
            receiver: receiver,
            requestMethod: "latestUpdatesRequest",
            requestSignature: "(I)\(SourceABI.request)",
            requestArgs: [page],
            fallback: { try makeSourceRequest(vm: vm, receiver: receiver, path: "/latest?page=\(page.intValue)") },
            parseCandidates: [
                ("latestUpdatesParse", "(\(SourceABI.response))\(SourceABI.animesPage)"),
                ("latestAnimeParse", "(\(SourceABI.response))\(SourceABI.animesPage)")
            ]
        )
    case "getSearchAnime", "fetchSearchAnime":
        let page = DVValue.int(Int(args.count > 0 ? args[0].intValue : 1))
        let queryRef: UInt32 = args.count > 1 && args[1].kind == DVKind.object ? args[1].ref : 0
        let query = queryRef != 0 ? (vm.string(queryRef) ?? "") : ""
        let filtersRef: UInt32 = args.count > 2 && args[2].kind == DVKind.object ? args[2].ref : 0
        let queryValue: DVValue = queryRef != 0 ? .object(queryRef) : .object(vm.newString(query))
        let filtersValue: DVValue
        if filtersRef != 0 {
            filtersValue = .object(filtersRef)
        } else {
            filtersValue = .object(try makeEmptyFilterList(vm))
        }
        return try requestAndParse(
            vm: vm,
            receiver: receiver,
            requestMethod: "searchAnimeRequest",
            requestSignature: "(ILjava/lang/String;\(SourceABI.animeFilterList))\(SourceABI.request)",
            requestArgs: [page, queryValue, filtersValue],
            fallback: { try makeSourceRequest(vm: vm, receiver: receiver, path: "/search?q=\(encodeQueryValue(query))&page=\(page.intValue)") },
            parseCandidates: [("searchAnimeParse", "(\(SourceABI.response))\(SourceABI.animesPage)")]
        )
    case "getAnimeDetails", "fetchAnimeDetails":
        let animeRef: UInt32 = (args.first?.kind ?? 0) == DVKind.object ? (args.first?.ref ?? 0) : 0
        return try requestAndParse(
            vm: vm,
            receiver: receiver,
            requestMethod: "animeDetailsRequest",
            requestSignature: "(\(SourceABI.sAnime))\(SourceABI.request)",
            requestArgs: [.object(animeRef)],
            fallback: { try makeSourceRequest(vm: vm, receiver: receiver, path: "/anime/\(urlWithoutDomain(vm.fieldString(animeRef, "url") ?? ""))") },
            parseCandidates: [("animeDetailsParse", "(\(SourceABI.response))\(SourceABI.sAnime)")]
        )
    case "getEpisodeList", "fetchEpisodeList":
        let animeRef: UInt32 = (args.first?.kind ?? 0) == DVKind.object ? (args.first?.ref ?? 0) : 0
        return try requestAndParse(
            vm: vm,
            receiver: receiver,
            requestMethod: "episodeListRequest",
            requestSignature: "(\(SourceABI.sAnime))\(SourceABI.request)",
            requestArgs: [.object(animeRef)],
            fallback: { try makeSourceRequest(vm: vm, receiver: receiver, path: "/anime/\(urlWithoutDomain(vm.fieldString(animeRef, "url") ?? ""))") },
            parseCandidates: [("episodeListParse", "(\(SourceABI.response))\(SourceABI.list)")]
        )
    case "getVideoList", "fetchVideoList":
        let episodeRef: UInt32 = (args.first?.kind ?? 0) == DVKind.object ? (args.first?.ref ?? 0) : 0
        return try requestAndParse(
            vm: vm,
            receiver: receiver,
            requestMethod: "videoListRequest",
            requestSignature: "(\(SourceABI.sEpisode))\(SourceABI.request)",
            requestArgs: [.object(episodeRef)],
            fallback: { try makeSourceRequest(vm: vm, receiver: receiver, path: "/episode/\(urlWithoutDomain(vm.fieldString(episodeRef, "url") ?? ""))") },
            parseCandidates: [("videoListParse", "(\(SourceABI.response))\(SourceABI.list)")]
        )
    default:
        break
    }

    // Legacy parsed source defaults.
    switch method {
    case "popularAnimeParse" where signature.contains("Lokhttp3/Response;"):
        return try parsePageDefault(vm: vm, receiver: receiver, responseRef: args.first?.ref ?? 0, hooks: popularHooks)
    case "latestUpdatesParse" where signature.contains("Lokhttp3/Response;"),
         "latestAnimeParse" where signature.contains("Lokhttp3/Response;"):
        return try parsePageDefault(vm: vm, receiver: receiver, responseRef: args.first?.ref ?? 0, hooks: latestHooks)
    case "searchAnimeParse" where signature.contains("Lokhttp3/Response;"):
        return try parsePageDefault(vm: vm, receiver: receiver, responseRef: args.first?.ref ?? 0, hooks: searchHooks)
    case "animeDetailsParse" where signature.contains("Lokhttp3/Response;"):
        return try parseDetailsDefault(vm: vm, receiver: receiver, responseRef: args.first?.ref ?? 0)
    case "episodeListParse" where signature.contains("Lokhttp3/Response;"):
        return try parseEpisodeListDefault(vm: vm, receiver: receiver, responseRef: args.first?.ref ?? 0)
    default:
        break
    }

    // Default request builders.
    switch method {
    case "popularAnimeRequest":
        let page = Int(args.first?.intValue ?? 1)
        return try makeSourceRequest(vm: vm, receiver: receiver, path: "/popular?page=\(page)")
    case "latestUpdatesRequest", "latestAnimeRequest":
        let page = Int(args.first?.intValue ?? 1)
        return try makeSourceRequest(vm: vm, receiver: receiver, path: "/latest?page=\(page)")
    case "searchAnimeRequest":
        let page = Int(args.count > 0 ? args[0].intValue : 1)
        let query = args.count > 1 ? (vm.stringValue(of: args[1]) ?? "") : ""
        let path = "/search?q=\(encodeQueryValue(query))&page=\(page)"
        return try makeSourceRequest(vm: vm, receiver: receiver, path: path)
    case "animeDetailsRequest", "episodeListRequest":
        guard let argument = args.first, argument.kind == DVKind.object, argument.ref != 0 else {
            throw DalvikError.runtime("Argument d'animé absent pour construire la requête.")
        }
        let baseUrl = receiverBaseUrl(vm, receiver: receiver)
        let url = resolveFromBase(vm.fieldString(argument.ref, "url") ?? "", base: baseUrl)
        return try makeSourceRequest(vm: vm, receiver: receiver, absoluteURL: url)
    case "videoListRequest":
        guard let argument = args.first, argument.kind == DVKind.object, argument.ref != 0 else {
            throw DalvikError.runtime("Argument d'épisode absent pour construire la requête.")
        }
        let baseUrl = receiverBaseUrl(vm, receiver: receiver)
        let url = resolveFromBase(vm.fieldString(argument.ref, "url") ?? "", base: baseUrl)
        return try makeSourceRequest(vm: vm, receiver: receiver, absoluteURL: url)
    default:
        break
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

// MARK: - Models and filters

private func isModelOrFilterClass(_ classDesc: String) -> Bool {
    if classDesc.hasPrefix(SourceABI.model + "/") { return true }
    if classDesc.hasPrefix(SourceABI.filterPrefix + "$") { return true }
    switch classDesc {
    case SourceABI.sAnime, SourceABI.sEpisode, SourceABI.video, SourceABI.track, SourceABI.animesPage,
         SourceABI.sAnimeCompanion, SourceABI.sEpisodeCompanion:
        return true
    default:
        return false
    }
}

private func returnDescriptor(_ signature: String) -> String {
    guard let paren = signature.firstIndex(of: ")") else { return "V" }
    return String(signature[signature.index(after: paren)...])
}

private func lowerFirst(_ value: String) -> String {
    guard let first = value.first else { return value }
    return first.lowercased() + value.dropFirst()
}

private func convertValue(_ vm: DalvikVM, _ value: DVValue?, to descriptor: String) -> DVValue {
    guard let first = descriptor.first else { return .void }
    switch first {
    case "V": return .void
    case "Z": return .bool(value?.boolValue ?? false)
    case "I", "B", "S", "C": return .int32(value?.intValue ?? 0)
    case "J": return .long(value?.longValue ?? 0)
    case "F": return .float(value?.floatValue ?? 0)
    case "D": return .double(value?.doubleValue ?? 0)
    default:
        if let value {
            if value.kind == DVKind.object { return .object(value.ref) }
            if value.kind != DVKind.void { return DVLSupport.box(vm, value) }
        }
        return .object(0)
    }
}

private func isIntegerKind(_ kind: Int32) -> Bool {
    kind == DVKind.int || kind == DVKind.byte || kind == DVKind.short || kind == DVKind.char
}

private func handlePropertyAccess(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let field: String
    if method.hasPrefix("get") && method.count > 3 {
        field = lowerFirst(String(method.dropFirst(3)))
    } else if method.hasPrefix("is") && method.count > 2 {
        field = lowerFirst(String(method.dropFirst(2)))
    } else if method.hasPrefix("set") && method.count > 3 {
        field = lowerFirst(String(method.dropFirst(3)))
    } else {
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }

    if method.hasPrefix("set") {
        guard let value = args.first else { return .void }
        vm.setFieldValue(receiver, field, value)
        return .void
    }

    var value = vm.fieldValue(receiver, field)
    if value == nil {
        switch field {
        case "thumbnail_url":
            value = vm.fieldValue(receiver, "thumbnailUrl")
        case "banner_url":
            value = vm.fieldValue(receiver, "bannerUrl")
        default:
            break
        }
    }
    return convertValue(vm, value, to: returnDescriptor(signature))
}

private func makeArrayList(_ vm: DalvikVM) -> UInt32 {
    (try? vm.construct(SourceABI.arrayList)) ?? 0
}

private func initializeSAnime(_ vm: DalvikVM, ref: UInt32) {
    vm.setFieldString(ref, "url", "")
    vm.setFieldString(ref, "title", "")
    vm.setFieldString(ref, "thumbnail_url", nil)
    vm.setFieldString(ref, "banner_url", nil)
    vm.setFieldString(ref, "description", nil)
    vm.setFieldString(ref, "artist", nil)
    vm.setFieldString(ref, "author", nil)
    vm.setFieldString(ref, "genre", "")
    vm.setFieldInt(ref, "status", 0)
    vm.setFieldDouble(ref, "season_number", 0)
    vm.setFieldBool(ref, "initialized", false)
    vm.setFieldBool(ref, "favorite", false)
    vm.setFieldLong(ref, "source", 0)
    vm.setFieldValue(ref, "fetch_type", .nullObject)
}

private func initializeSEpisode(_ vm: DalvikVM, ref: UInt32) {
    vm.setFieldString(ref, "url", "")
    vm.setFieldString(ref, "name", "")
    vm.setFieldString(ref, "scanlator", nil)
    vm.setFieldString(ref, "thumbnail_url", nil)
    vm.setFieldString(ref, "summary", nil)
    vm.setFieldFloat(ref, "episode_number", 0)
    vm.setFieldLong(ref, "date_upload", 0)
    vm.setFieldBool(ref, "filler", false)
    vm.setFieldBool(ref, "locked", false)
    vm.setFieldBool(ref, "initialized", false)
}

private func makeSAnime(_ vm: DalvikVM) -> UInt32 {
    let ref = vm.newObject(SourceABI.sAnime)
    initializeSAnime(vm, ref: ref)
    return ref
}

private func makeSEpisode(_ vm: DalvikVM) -> UInt32 {
    let ref = vm.newObject(SourceABI.sEpisode)
    initializeSEpisode(vm, ref: ref)
    return ref
}

private func makeSelection(_ vm: DalvikVM, index: Int32, ascending: Bool) -> UInt32 {
    let ref = vm.newObject(SourceABI.filterSortSelection)
    vm.setFieldInt(ref, "index", index)
    vm.setFieldBool(ref, "ascending", ascending)
    return ref
}

private func firstValuesRef(_ vm: DalvikVM, args: [DVValue]) -> UInt32 {
    for arg in args where arg.kind == DVKind.object && arg.ref != 0 {
        if vm.isArray(arg.ref) {
            return arg.ref
        }
        let name = vm.className(arg.ref) ?? ""
        if name.contains("List") || name.contains("Collection") || name.contains("Set;") {
            return arg.ref
        }
    }
    return 0
}

private func handleAnimeFilterListCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    if method == "<clinit>" || method == "<sput>" { return .void }
    if method == "<sget>" {
        let fieldName = signature.split(separator: ":").first.map(String.init) ?? ""
        if fieldName == "Companion" { return .object(vm.newObject(String(classDesc.dropLast()) + "$Companion;")) }
        throw DalvikError.methodNotFound("\(classDesc)-><sget>\(signature)")
    }
    if method == "<init>" {
        guard receiver != 0 else { return .void }
        var items: [DVValue] = []
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
            for index in 0..<vm.arrayLength(first.ref) {
                if let value = vm.arrayValue(first.ref, index), value.kind == DVKind.object, value.ref != 0 {
                    items.append(value)
                }
            }
        } else if let first = args.first, first.kind == DVKind.object, first.ref != 0 {
            items = DVLCollections.elements(vm, first.ref)
        }
        vm.setFieldRef(receiver, "items", DVLCollections.newList(vm, items))
        return .void
    }
    guard receiver != 0 else { return .nullObject }
    var listRef = vm.fieldRef(receiver, "items")
    if listRef == 0 {
        listRef = DVLCollections.newList(vm, [])
        vm.setFieldRef(receiver, "items", listRef)
    }
    switch method {
    case "isEmpty":
        return .bool(DVLCollections.elements(vm, listRef).isEmpty)
    case "size":
        return .int32(Int32(DVLCollections.elements(vm, listRef).count))
    case "get":
        let index = Int(args.first?.intValue ?? 0)
        let items = DVLCollections.elements(vm, listRef)
        guard index >= 0, index < items.count else { return .nullObject }
        return items[index]
    case "iterator":
        return .object(DVLCollections.newIterator(vm, items: DVLCollections.elements(vm, listRef)))
    case "toArray":
        let items = DVLCollections.elements(vm, listRef)
        let array = vm.newObjectArray(items.count)
        for (index, item) in items.enumerated() {
            vm.setArrayValue(array, index, item)
        }
        return .object(array)
    case "toString":
        return .object(vm.newString("AnimeFilterList(\(DVLCollections.elements(vm, listRef).count))"))
    case "equals":
        return .bool(receiver == DVLSupport.ref(args, 0))
    case "hashCode":
        return .int32(Int32(bitPattern: receiver))
    default:
        return try vm.invokeRef(receiver: listRef, method: method, signature: signature, args: args)
    }
}

private func handleModelConstructor(
    vm: DalvikVM,
    classDesc: String,
    receiver: UInt32,
    args: [DVValue],
    signature: String
) throws -> DVValue {
    guard receiver != 0 else { return .void }

    if classDesc == SourceABI.sAnime {
        initializeSAnime(vm, ref: receiver)
        if let title = args.first.flatMap({ vm.stringValue(of: $0) }), !title.isEmpty {
            vm.setFieldString(receiver, "title", title)
        }
        return .void
    }
    if classDesc == SourceABI.sEpisode {
        initializeSEpisode(vm, ref: receiver)
        return .void
    }
    if classDesc == SourceABI.animesPage {
        for arg in args where arg.kind == DVKind.object && arg.ref != 0 {
            if vm.isArray(arg.ref) {
                vm.setFieldRef(receiver, "animes", arg.ref)
                break
            }
            let name = vm.className(arg.ref) ?? ""
            if name.contains("List") || name.contains("Collection") {
                vm.setFieldRef(receiver, "animes", arg.ref)
                break
            }
        }
        if let boolArg = args.first(where: { $0.kind == DVKind.boolean }) {
            vm.setFieldBool(receiver, "hasNextPage", boolArg.boolValue)
        }
        return .void
    }
    if classDesc == SourceABI.track {
        let strings = args.compactMap { vm.stringValue(of: $0) }
        let url = strings.count > 0 ? strings[0] : ""
        let lang = strings.count > 1 ? strings[1] : "und"
        let label = strings.count > 2 ? strings[2] : lang
        vm.setFieldString(receiver, "url", url)
        vm.setFieldString(receiver, "lang", lang)
        vm.setFieldString(receiver, "label", label)
        return .void
    }
    if classDesc.hasSuffix("/Hoster;") {
        let strings = args.compactMap { vm.stringValue(of: $0) }
        var listRef: UInt32 = 0
        for arg in args where arg.kind == DVKind.object && arg.ref != 0 {
            if vm.isArray(arg.ref) || DVLCollections.isCollectionRef(vm, arg.ref) {
                listRef = arg.ref
                break
            }
        }
        vm.setFieldString(receiver, "hosterName", strings.count > 0 ? strings[0] : "")
        vm.setFieldString(receiver, "hosterUrl", strings.count > 1 ? strings[1] : (strings.first ?? ""))
        vm.setFieldRef(receiver, "videoList", listRef)
        vm.setFieldString(receiver, "internalData", strings.count > 2 ? strings[2] : nil)
        vm.setFieldBool(receiver, "lazy", args.first(where: { $0.kind == DVKind.boolean })?.boolValue ?? false)
        return .void
    }
    if classDesc.hasSuffix("/HttpServer;") {
        return .void
    }
    if classDesc.hasSuffix("/SAnimeEpisodeUpdate;") || classDesc.hasSuffix("/SAnimeSeasonUpdate;") {
        for arg in args where arg.kind == DVKind.object && arg.ref != 0 {
            if let name = vm.className(arg.ref), name.contains("SAnime;") {
                vm.setFieldRef(receiver, "anime", arg.ref)
            } else if vm.isArray(arg.ref) || DVLCollections.isCollectionRef(vm, arg.ref) {
                vm.setFieldRef(receiver, "episodes", arg.ref)
            }
        }
        return .void
    }
    if classDesc.hasSuffix("/AnimeRelation;") {
        vm.setFieldString(receiver, "name", args.compactMap { vm.stringValue(of: $0) }.first ?? "")
        for arg in args where arg.kind == DVKind.object && arg.ref != 0 {
            if vm.isArray(arg.ref) || DVLCollections.isCollectionRef(vm, arg.ref) {
                vm.setFieldRef(receiver, "relation", arg.ref)
                break
            }
        }
        return .void
    }
    if classDesc == SourceABI.video {
        let strings = args.compactMap { vm.stringValue(of: $0) }.filter { !$0.isEmpty }
        let listCount = signature.components(separatedBy: "Ljava/util/List;").count - 1
        let fullConstructor = listCount >= 6
        let shortConstructor = listCount == 2 && signature.contains("Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Lokhttp3/Headers;")
        if let first = strings.first {
            vm.setFieldString(receiver, "videoUrl", first)
            vm.setFieldString(receiver, "url", first)
        }
        if fullConstructor {
            if strings.count > 1 { vm.setFieldString(receiver, "videoTitle", strings[1]) }
            if strings.count > 2 { vm.setFieldString(receiver, "internalData", strings[strings.count - 1]) }
        } else if shortConstructor {
            if strings.count > 1 { vm.setFieldString(receiver, "videoTitle", strings[1]) }
            if strings.count > 2 { vm.setFieldString(receiver, "quality", strings[2]) }
        } else if strings.count > 1 {
            vm.setFieldString(receiver, "videoTitle", strings[1])
            vm.setFieldString(receiver, "quality", strings[1])
            vm.setFieldString(receiver, "videoResolution", strings[1])
        }
        if let headers = args.first(where: { $0.kind == DVKind.object && $0.ref != 0 && (vm.className($0.ref) ?? "").hasSuffix("Headers;") }) {
            vm.setFieldRef(receiver, "headers", headers.ref)
        }
        let booleans = args.filter { $0.kind == DVKind.boolean }
        if let preferred = booleans.first { vm.setFieldBool(receiver, "preferred", preferred.boolValue) }
        if booleans.count > 1, let initialized = booleans.last { vm.setFieldBool(receiver, "initialized", initialized.boolValue) }
        var lists: [UInt32] = []
        for arg in args where arg.kind == DVKind.object && arg.ref != 0 {
            let name = vm.className(arg.ref) ?? ""
            guard name != "Lokhttp3/Headers;" else { continue }
            if vm.isArray(arg.ref) || DVLCollections.isCollectionRef(vm, arg.ref) {
                lists.append(arg.ref)
            }
        }
        let listFields = ["subtitleTracks", "audioTracks", "timestamps", "mpvArgs", "ffmpegVideoArgs", "ffmpegStreamArgs"]
        for (index, field) in listFields.enumerated() where index < lists.count {
            vm.setFieldRef(receiver, field, lists[index])
        }
        return .void
    }
    if classDesc.hasPrefix(SourceABI.filterPrefix + "$") {
        return try handleFilterConstructor(vm: vm, classDesc: classDesc, receiver: receiver, args: args)
    }
    return .void
}

private func handleFilterConstructor(
    vm: DalvikVM,
    classDesc: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let name = args.compactMap { vm.stringValue(of: $0) }.first ?? ""
    let valuesRef = firstValuesRef(vm, args: args)
    let intValues = args.filter { isIntegerKind($0.kind) }

    if classDesc == SourceABI.filterHeader || classDesc == SourceABI.filterSeparator {
        vm.setFieldString(receiver, "name", name)
        return .void
    }
    if classDesc == SourceABI.filterText {
        vm.setFieldString(receiver, "name", name)
        let strings = args.compactMap { vm.stringValue(of: $0) }
        vm.setFieldString(receiver, "state", strings.count > 1 ? strings[1] : "")
        return .void
    }
    if classDesc == SourceABI.filterCheckBox {
        vm.setFieldString(receiver, "name", name)
        let state = args.first(where: { $0.kind == DVKind.boolean })?.boolValue ?? false
        vm.setFieldBool(receiver, "state", state)
        return .void
    }
    if classDesc == SourceABI.filterTriState {
        vm.setFieldString(receiver, "name", name)
        vm.setFieldInt(receiver, "state", intValues.first?.intValue ?? 0)
        return .void
    }
    if classDesc == SourceABI.filterSortSelection {
        vm.setFieldInt(receiver, "index", intValues.first?.intValue ?? 0)
        vm.setFieldBool(receiver, "ascending", args.first(where: { $0.kind == DVKind.boolean })?.boolValue ?? true)
        return .void
    }
    if classDesc == SourceABI.filterSelect {
        vm.setFieldString(receiver, "name", name)
        vm.setFieldRef(receiver, "values", valuesRef)
        vm.setFieldInt(receiver, "state", intValues.first?.intValue ?? 0)
        return .void
    }
    if classDesc == SourceABI.filterSort {
        vm.setFieldString(receiver, "name", name)
        vm.setFieldRef(receiver, "values", valuesRef)
        if let selection = args.first(where: { $0.kind == DVKind.object && $0.ref != 0 && (vm.className($0.ref) ?? "").contains("Selection") }) {
            vm.setFieldRef(receiver, "state", selection.ref)
        } else {
            vm.setFieldRef(receiver, "state", makeSelection(vm, index: 0, ascending: true))
        }
        return .void
    }
    if classDesc == SourceABI.filterMultiSelect {
        vm.setFieldString(receiver, "name", name)
        vm.setFieldRef(receiver, "values", valuesRef)
        let stateRef = args.first(where: {
            $0.kind == DVKind.object && $0.ref != 0 && $0.ref != valuesRef && (vm.className($0.ref) ?? "").contains("List")
        })?.ref
        vm.setFieldRef(receiver, "state", stateRef ?? makeArrayList(vm))
        return .void
    }
    if classDesc == SourceABI.filterGroup {
        vm.setFieldString(receiver, "name", name)
        let stateRef = args.first(where: {
            $0.kind == DVKind.object && $0.ref != 0 && (vm.className($0.ref) ?? "").contains("List")
        })?.ref
        vm.setFieldRef(receiver, "state", stateRef ?? makeArrayList(vm))
        return .void
    }
    return .void
}

// MARK: - HTTP helpers

private func joinURL(_ base: String, _ path: String) -> String {
    let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
    if path.isEmpty { return trimmedBase }
    if path.hasPrefix("http://") || path.hasPrefix("https://") || path.hasPrefix("//") {
        return path.hasPrefix("//") ? "https:" + path : path
    }
    return path.hasPrefix("/") ? trimmedBase + path : trimmedBase + "/" + path
}

private func resolveFromBase(_ raw: String, base: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return base }
    if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("//") {
        return trimmed.hasPrefix("//") ? "https:" + trimmed : trimmed
    }
    return joinURL(base, trimmed)
}

private func encodeQueryValue(_ value: String) -> String {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=+?#")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

/// Equivalent of `AnimeHttpSource.getUrlWithoutDomain(url)`: path + query + fragment.
private func urlWithoutDomain(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let components = URLComponents(string: trimmed),
          components.scheme != nil || components.host != nil else {
        return trimmed
    }
    var out = components.percentEncodedPath
    if out.isEmpty, components.path != "/" { out = components.path }
    if let query = components.percentEncodedQuery, !query.isEmpty { out += "?" + query }
    if let fragment = components.percentEncodedFragment, !fragment.isEmpty { out += "#" + fragment }
    return out
}

private func receiverBaseUrl(_ vm: DalvikVM, receiver: UInt32) -> String {
    if let value = try? vm.invokeRef(receiver: receiver, method: "getBaseUrl", signature: "()Ljava/lang/String;"),
       let text = vm.stringValue(of: value), !text.isEmpty {
        return text
    }
    return vm.fieldString(receiver, "baseUrl") ?? ""
}

/// High-level source API methods whose native defaults must never hide an executable
/// bytecode override declared by the extension (including R8-minified subclasses).
private let sourceBytecodeFirstMethods: Set<String> = [
    "getPopularAnime", "fetchPopularAnime",
    "getLatestUpdates", "getLatestAnime", "fetchLatestUpdates", "fetchLatestAnime",
    "getSearchAnime", "fetchSearchAnime",
    "getAnimeDetails", "fetchAnimeDetails",
    "getEpisodeList", "fetchEpisodeList",
    "getVideoList", "fetchVideoList",
    "getFilterList", "setupPreferenceScreen"
]

private let sourceBytecodeForwardKey = "app.tachianime.sourceBytecodeForwarding"

private func sourceBytecodeForwardSet() -> NSMutableSet {
    let dictionary = Thread.current.threadDictionary
    if let existing = dictionary[sourceBytecodeForwardKey] as? NSMutableSet {
        return existing
    }
    let set = NSMutableSet()
    dictionary[sourceBytecodeForwardKey] = set
    return set
}

/// Returns false when the same receiver/method/signature call is already being forwarded
/// on this thread: the nested call is a legitimate `super` invocation from the override and
/// must run the native base default instead of re-entering the bytecode override.
private func enterSourceBytecodeForward(key: String) -> Bool {
    let set = sourceBytecodeForwardSet()
    let boxed = key as NSString
    if set.contains(boxed) { return false }
    set.add(boxed)
    return true
}

private func leaveSourceBytecodeForward(key: String) {
    guard let set = Thread.current.threadDictionary[sourceBytecodeForwardKey] as? NSMutableSet else { return }
    set.remove(key as NSString)
    if set.count == 0 {
        Thread.current.threadDictionary.removeObject(forKey: sourceBytecodeForwardKey)
    }
}

/// Runs an executable bytecode method on the receiver's concrete class (or a translated
/// superclass) before any native source-base default. Returns nil when no executable
/// DEX/JAR method exists, or when this is the nested `super` call of an active forward.
/// Errors thrown by the bytecode override propagate unchanged.
private func forwardToSourceBytecode(
    vm: DalvikVM,
    method: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue? {
    guard receiver != 0, sourceBytecodeFirstMethods.contains(method) else { return nil }
    guard let resolved = vm.resolveMethodSignature(receiver: receiver, method: method, argumentCount: args.count) else {
        return nil
    }
    let key = "\(receiver)|\(method)|\(resolved)"
    guard enterSourceBytecodeForward(key: key) else { return nil }
    defer { leaveSourceBytecodeForward(key: key) }
    return try vm.invokeRef(receiver: receiver, method: method, signature: resolved, args: args)
}

private let sourceHeadersRecursionKey = "app.tachianime.sourceHeadersBuilding"

private func headersGuardSet() -> NSMutableSet {
    let dictionary = Thread.current.threadDictionary
    if let existing = dictionary[sourceHeadersRecursionKey] as? NSMutableSet {
        return existing
    }
    let set = NSMutableSet()
    dictionary[sourceHeadersRecursionKey] = set
    return set
}

private func isBuildingSourceHeaders(receiver: UInt32) -> Bool {
    guard receiver != 0 else { return false }
    let dictionary = Thread.current.threadDictionary
    guard let set = dictionary[sourceHeadersRecursionKey] as? NSMutableSet else { return false }
    return set.contains(NSNumber(value: receiver))
}

/// Returns false when the same receiver already entered header construction on this
/// thread. Nested calls then use the native default headers instead of re-entering
/// an extension override that delegates to `super` or `headers`, which would loop.
private func enterSourceHeadersGuard(receiver: UInt32) -> Bool {
    guard receiver != 0 else { return true }
    let set = headersGuardSet()
    let key = NSNumber(value: receiver)
    if set.contains(key) { return false }
    set.add(key)
    return true
}

private func leaveSourceHeadersGuard(receiver: UInt32) {
    guard receiver != 0 else { return }
    guard let set = Thread.current.threadDictionary[sourceHeadersRecursionKey] as? NSMutableSet else { return }
    set.remove(NSNumber(value: receiver))
    if set.count == 0 {
        Thread.current.threadDictionary.removeObject(forKey: sourceHeadersRecursionKey)
    }
}

private func defaultSourceHeadersRef(_ vm: DalvikVM) -> UInt32 {
    DalvikPlatformSupport.headersRef(vm, ["User-Agent": SourceABI.defaultUserAgent])
}

/// True for the native library base classes whose defaults are hosted by this shim.
/// Extension subclasses are not matched: their bytecode overrides must still run once.
private func isNativeSourceBaseClass(_ descriptor: String) -> Bool {
    guard !descriptor.isEmpty else { return false }
    if SourceABI.baseClasses.contains(descriptor) { return true }
    let simple = descriptor.split(separator: "/").last.map(String.init) ?? descriptor
    switch simple {
    case "HttpSource;", "AnimeHttpSource;", "ParsedAnimeHttpSource;", "HttpAnimeSource;",
         "ParsedAnimeHttpLegacySource;", "ResolvableAnimeSource;", "AnimeCatalogueSource;":
        return true
    default:
        return false
    }
}

private func isRecursionFailure(_ error: Error) -> Bool {
    let message: String
    if let localized = error as? LocalizedError, let description = localized.errorDescription {
        message = description
    } else {
        message = error.localizedDescription
    }
    let lowered = message.lowercased()
    return lowered.contains("récursion") || lowered.contains("recursion")
        || lowered.contains("profondeur d'appel") || lowered.contains("niveaux imbriqués")
}

private func makeHeadersBuilder(_ vm: DalvikVM) -> UInt32 {
    let builder = vm.newObject(SourceABI.headersBuilder)
    _ = try? vm.callNative(classDesc: SourceABI.headersBuilder, method: "<init>", signature: "()V", receiver: builder)
    _ = try? vm.callNative(
        classDesc: SourceABI.headersBuilder,
        method: "add",
        signature: "(Ljava/lang/String;Ljava/lang/String;)\(SourceABI.headersBuilder)",
        receiver: builder,
        args: [.object(vm.newString("User-Agent")), .object(vm.newString(SourceABI.defaultUserAgent))]
    )
    return builder
}

private func buildHeadersRef(_ vm: DalvikVM, receiver: UInt32) throws -> UInt32 {
    guard receiver != 0 else { return defaultSourceHeadersRef(vm) }
    let descriptor = vm.className(receiver) ?? ""
    // Base library classes use the native default builder with the default User-Agent;
    // no getHeaders()/headersBuilder() round-trip is needed for them.
    if isNativeSourceBaseClass(descriptor) {
        return defaultSourceHeadersRef(vm)
    }
    // A nested getHeaders()/headersBuilder() call on the same receiver (override
    // delegating to super or `headers`) returns the default headers instead of looping.
    guard enterSourceHeadersGuard(receiver: receiver) else {
        return defaultSourceHeadersRef(vm)
    }
    defer { leaveSourceHeadersGuard(receiver: receiver) }
    do {
        let builderValue = try vm.invokeRef(receiver: receiver, method: "headersBuilder", signature: "()\(SourceABI.headersBuilder)")
        guard builderValue.kind == DVKind.object, builderValue.ref != 0 else {
            return defaultSourceHeadersRef(vm)
        }
        let built = try vm.invokeRef(receiver: builderValue.ref, method: "build", signature: "()\(SourceABI.headers)")
        guard built.kind == DVKind.object, built.ref != 0 else {
            return defaultSourceHeadersRef(vm)
        }
        return built.ref
    } catch {
        // Recursion guards must surface a readable error instead of being swallowed.
        if isRecursionFailure(error) { throw error }
        // Missing/unsupported overrides keep the historical default-header fallback.
        if isDalvikMissingImplementation(error) { return defaultSourceHeadersRef(vm) }
        return defaultSourceHeadersRef(vm)
    }
}

private func makeDefaultClient(_ vm: DalvikVM) throws -> UInt32 {
    let helper = vm.newObject(SourceABI.networkHelper)
    if let value = try? vm.invokeRef(receiver: helper, method: "getCloudflareClient", signature: "()\(SourceABI.okHttpClient)"),
       value.kind == DVKind.object, value.ref != 0 {
        return value.ref
    }
    if let value = try? vm.invokeRef(receiver: helper, method: "getClient", signature: "()\(SourceABI.okHttpClient)"),
       value.kind == DVKind.object, value.ref != 0 {
        return value.ref
    }
    if let client = try? vm.construct(SourceABI.okHttpClient), client != 0 {
        return client
    }
    throw DalvikError.runtime("Client HTTP indisponible pour cette source.")
}

private func makeSourceRequest(vm: DalvikVM, receiver: UInt32, path: String) throws -> DVValue {
    let baseUrl = receiverBaseUrl(vm, receiver: receiver)
    guard !baseUrl.isEmpty else {
        throw DalvikError.runtime("URL de base absente pour cette source.")
    }
    return try makeSourceRequest(vm: vm, receiver: receiver, absoluteURL: joinURL(baseUrl, path))
}

private func makeSourceRequest(vm: DalvikVM, receiver: UInt32, absoluteURL: String) throws -> DVValue {
    let headers = try buildHeadersRef(vm, receiver: receiver)
    let requestRef = DalvikPlatformSupport.makeRequest(vm, method: "GET", url: absoluteURL, headersRef: headers, body: 0)
    guard requestRef != 0 else {
        throw DalvikError.runtime("Construction de la requête HTTP impossible.")
    }
    return .object(requestRef)
}

private func makeEmptyFilterList(_ vm: DalvikVM) throws -> UInt32 {
    if let list = try? vm.construct(SourceABI.animeFilterList), list != 0 {
        return list
    }
    if let list = try? vm.construct(SourceABI.arrayList), list != 0 {
        return list
    }
    throw DalvikError.runtime("Liste de filtres indisponible.")
}

// MARK: - High-level request/parse helper

private func requestAndParse(
    vm: DalvikVM,
    receiver: UInt32,
    requestMethod: String,
    requestSignature: String,
    requestArgs: [DVValue],
    fallback: () throws -> DVValue,
    parseCandidates: [(String, String)]
) throws -> DVValue {
    var requestRef: UInt32 = 0
    do {
        let value = try vm.invokeRef(
            receiver: receiver,
            method: requestMethod,
            signature: requestSignature,
            args: requestArgs
        )
        requestRef = value.kind == DVKind.object ? value.ref : 0
    } catch {
        if isDalvikMissingImplementation(error) {
            let value = try fallback()
            requestRef = value.kind == DVKind.object ? value.ref : 0
        } else {
            throw error
        }
    }
    guard requestRef != 0 else {
        throw DalvikError.runtime("Requête HTTP absente pour cette source.")
    }
    let responseRef = try DalvikPlatformSupport.executeRequest(vm, requestRef: requestRef)
    var lastError: Error?
    for candidate in parseCandidates {
        do {
            return try vm.invokeRef(
                receiver: receiver,
                method: candidate.0,
                signature: candidate.1,
                args: [.object(responseRef)]
            )
        } catch {
            lastError = error
            if isDalvikMissingImplementation(error) { continue }
            throw error
        }
    }
    if let lastError { throw lastError }
    throw DalvikError.methodNotFound("\(SourceABI.animeHttpSource)->parse")
}

// MARK: - Legacy parsed source defaults

private func invokeHookString(
    vm: DalvikVM,
    receiver: UInt32,
    names: [String],
    required: Bool
) throws -> String? {
    var lastError: Error?
    for name in names {
        do {
            let value = try vm.invokeRef(receiver: receiver, method: name, signature: "()Ljava/lang/String;")
            if value.kind == DVKind.object, value.ref != 0, let text = vm.string(value.ref) {
                return text
            }
            return nil
        } catch {
            lastError = error
            if isDalvikMissingImplementation(error) { continue }
            throw error
        }
    }
    if required, let lastError {
        throw lastError
    }
    return nil
}

private func invokeHookElement(
    vm: DalvikVM,
    receiver: UInt32,
    names: [String],
    signature: String,
    element: UInt32
) throws -> DVValue? {
    var lastError: Error?
    for name in names {
        do {
            return try vm.invokeRef(receiver: receiver, method: name, signature: signature, args: [.object(element)])
        } catch {
            lastError = error
            if isDalvikMissingImplementation(error) { continue }
            throw error
        }
    }
    if let lastError { throw lastError }
    return nil
}

private func parseDocument(_ vm: DalvikVM, html: String, baseUrl: String) throws -> UInt32 {
    let htmlRef = vm.newString(html)
    let baseRef = vm.newString(baseUrl)
    do {
        let value = try vm.callNative(
            classDesc: SourceABI.jsoupClass,
            method: "parse",
            signature: "(Ljava/lang/String;Ljava/lang/String;)\(SourceABI.document)",
            args: [.object(htmlRef), .object(baseRef)]
        )
        guard value.kind == DVKind.object, value.ref != 0 else {
            throw DalvikError.runtime("Analyse HTML vide.")
        }
        return value.ref
    } catch {
        if isDalvikMissingImplementation(error) {
            let value = try vm.callNative(
                classDesc: SourceABI.jsoupClass,
                method: "parse",
                signature: "(Ljava/lang/String;)\(SourceABI.document)",
                args: [.object(htmlRef)]
            )
            guard value.kind == DVKind.object, value.ref != 0 else {
                throw DalvikError.runtime("Analyse HTML vide.")
            }
            return value.ref
        }
        throw error
    }
}

private func enumerateRefs(_ vm: DalvikVM, container ref: UInt32) -> [UInt32] {
    guard ref != 0 else { return [] }
    if vm.isArray(ref) {
        var result: [UInt32] = []
        for index in 0..<vm.arrayLength(ref) {
            let item = vm.arrayRef(ref, index)
            if item != 0 { result.append(item) }
        }
        return result
    }
    guard let sizeValue = try? vm.invokeRef(receiver: ref, method: "size", signature: "()I") else { return [] }
    let count = max(0, Int(sizeValue.intValue))
    var result: [UInt32] = []
    for index in 0..<count {
        var itemValue: DVValue?
        for signature in ["(I)Ljava/lang/Object;", "(I)\(SourceABI.element)"] {
            if let value = try? vm.invokeRef(receiver: ref, method: "get", signature: signature, args: [.int(index)]) {
                itemValue = value
                break
            }
        }
        if let itemValue, itemValue.kind == DVKind.object, itemValue.ref != 0 {
            result.append(itemValue.ref)
        }
    }
    return result
}

private func selectElements(_ vm: DalvikVM, document: UInt32, selector: String) throws -> [UInt32] {
    guard !selector.isEmpty else { return [] }
    let selectorRef = vm.newString(selector)
    let value = try vm.invokeRef(
        receiver: document,
        method: "select",
        signature: "(Ljava/lang/String;)Lorg/jsoup/select/Elements;",
        args: [.object(selectorRef)]
    )
    guard value.kind == DVKind.object, value.ref != 0 else { return [] }
    return enumerateRefs(vm, container: value.ref)
}

private func makeRefList(_ vm: DalvikVM, refs: [UInt32]) -> UInt32 {
    let listRef = DVLCollections.newList(vm, refs.map { .object($0) })
    if listRef != 0, DVLCollections.ensureJvmListInitialized(vm, listRef) {
        return listRef
    }
    let array = vm.newObjectArray(refs.count)
    for (index, ref) in refs.enumerated() {
        vm.setArrayRef(array, index, ref)
    }
    return array
}

private func parsePageDefault(
    vm: DalvikVM,
    receiver: UInt32,
    responseRef: UInt32,
    hooks: SourcePageHooks
) throws -> DVValue {
    guard responseRef != 0 else {
        throw DalvikError.runtime("Réponse HTTP absente pour l'analyse de la page.")
    }
    let baseUrl = receiverBaseUrl(vm, receiver: receiver)
    let html = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
    let document = try parseDocument(vm, html: html, baseUrl: baseUrl)
    guard let selector = try invokeHookString(vm: vm, receiver: receiver, names: hooks.selectorNames, required: true) else {
        throw DalvikError.runtime("Sélecteur de page absent pour cette source.")
    }
    let elements = try selectElements(vm, document: document, selector: selector)
    var animeRefs: [UInt32] = []
    for element in elements {
        if let value = try invokeHookElement(vm: vm, receiver: receiver, names: hooks.fromElementNames, signature: hooks.elementSignature, element: element),
           value.kind == DVKind.object, value.ref != 0 {
            animeRefs.append(value.ref)
        }
    }
    let listRef = makeRefList(vm, refs: animeRefs)
    var hasNext = false
    let nextSelector = (try? invokeHookString(vm: vm, receiver: receiver, names: hooks.nextSelectorNames, required: false)) ?? nil
    if let nextSelector, !nextSelector.isEmpty {
        let selectorRef = vm.newString(nextSelector)
        if let value = try? vm.invokeRef(
            receiver: document,
            method: "selectFirst",
            signature: "(Ljava/lang/String;)\(SourceABI.element)",
            args: [.object(selectorRef)]
        ), value.kind == DVKind.object, value.ref != 0 {
            hasNext = true
        }
    }
    let page = vm.newObject(SourceABI.animesPage)
    vm.setFieldRef(page, "animes", listRef)
    vm.setFieldBool(page, "hasNextPage", hasNext)
    return .object(page)
}

private func parseDetailsDefault(vm: DalvikVM, receiver: UInt32, responseRef: UInt32) throws -> DVValue {
    guard responseRef != 0 else {
        throw DalvikError.runtime("Réponse HTTP absente pour l'analyse de la fiche.")
    }
    let baseUrl = receiverBaseUrl(vm, receiver: receiver)
    let html = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
    let document = try parseDocument(vm, html: html, baseUrl: baseUrl)
    return try vm.invokeRef(
        receiver: receiver,
        method: "animeDetailsParse",
        signature: "(\(SourceABI.document))\(SourceABI.sAnime)",
        args: [.object(document)]
    )
}

private func parseEpisodeListDefault(vm: DalvikVM, receiver: UInt32, responseRef: UInt32) throws -> DVValue {
    guard responseRef != 0 else {
        throw DalvikError.runtime("Réponse HTTP absente pour l'analyse des épisodes.")
    }
    let baseUrl = receiverBaseUrl(vm, receiver: receiver)
    let html = DalvikPlatformSupport.responseBodyString(vm, responseRef: responseRef)
    let document = try parseDocument(vm, html: html, baseUrl: baseUrl)
    guard let selector = try invokeHookString(vm: vm, receiver: receiver, names: ["episodeListSelector"], required: true) else {
        throw DalvikError.runtime("Sélecteur d'épisodes absent pour cette source.")
    }
    let elements = try selectElements(vm, document: document, selector: selector)
    var episodeRefs: [UInt32] = []
    for element in elements {
        if let value = try invokeHookElement(
            vm: vm,
            receiver: receiver,
            names: ["episodeFromElement"],
            signature: "(\(SourceABI.element))\(SourceABI.sEpisode)",
            element: element
        ), value.kind == DVKind.object, value.ref != 0 {
            episodeRefs.append(value.ref)
        }
    }
    return .object(makeRefList(vm, refs: episodeRefs))
}
