import Foundation

// MARK: - State types

final class DVLSimpleDateFormatState: @unchecked Sendable {
    var pattern: String
    init(_ pattern: String) { self.pattern = pattern }
}

final class DVLPatternState: @unchecked Sendable {
    let pattern: String
    let regex: NSRegularExpression?
    init(_ pattern: String, flags: Int32 = 0) {
        self.pattern = pattern
        var options: NSRegularExpression.Options = []
        if flags & 0x02 != 0 { options.insert(.caseInsensitive) }
        if flags & 0x08 != 0 { options.insert(.anchorsMatchLines) }
        if flags & 0x10 != 0 { options.insert(.dotMatchesLineSeparators) }
        if flags & 0x04 != 0 { options.insert(.allowCommentsAndWhitespace) }
        self.regex = try? NSRegularExpression(pattern: pattern, options: options)
    }
}

final class DVLMatcherState: @unchecked Sendable {
    let regex: NSRegularExpression?
    var input: String
    var cursor: Int = 0
    var lastMatch: NSTextCheckingResult?
    init(regex: NSRegularExpression?, input: String) {
        self.regex = regex
        self.input = input
    }
}

// MARK: - Installation

func installMiscJavaShims(registry: DalvikShimRegistry) {
    let classes = [
        "Ljava/util/UUID;", "Ljava/util/Locale;", "Ljava/util/TimeZone;", "Ljava/util/Date;",
        "Ljava/text/SimpleDateFormat;", "Ljava/text/DateFormat;",
        "Ljava/net/URI;", "Ljava/net/URL;", "Ljava/net/URLEncoder;", "Ljava/net/URLDecoder;",
        "Ljava/util/regex/Pattern;", "Ljava/util/regex/Matcher;", "Ljava/nio/charset/Charset;"
    ]
    registry.register(classes: classes) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleMiscJava(vm, classDesc, method, signature, receiver, args)
    }
    registry.registerFallback(dvlMiscStaticFieldFallback)
}

private func dvlHandleMiscJava(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if method == "<clinit>" { return .void }
    if method == "<sget>" && classDesc != "Ljava/util/Locale;" {
        // Static fields of date/pattern/charset shims: answer with a typed zero
        // (or null object) instead of failing a class initializer.
        let type = signature.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        if type.hasPrefix("L") && type.hasSuffix(";") { return .nullObject }
        if type == "Z" { return .bool(false) }
        if type == "J" { return .long(0) }
        if type == "F" { return .float(0) }
        if type == "D" { return .double(0) }
        return .int32(0)
    }
    if classDesc == "Ljava/util/Locale;" && method == "<sget>" {
        let field = signature.split(separator: ":").first.map(String.init) ?? signature
        let tags: [String: String] = [
            "ROOT": "", "US": "en-US", "UK": "en-GB", "ENGLISH": "en", "FRENCH": "fr",
            "FRANCE": "fr-FR", "GERMAN": "de", "GERMANY": "de-DE", "ITALIAN": "it", "ITALY": "it-IT",
            "JAPANESE": "ja", "JAPAN": "ja-JP", "CHINESE": "zh", "CHINA": "zh-CN",
            "KOREAN": "ko", "KOREA": "ko-KR", "SPANISH": "es", "PORTUGUESE": "pt",
            "RUSSIAN": "ru", "CANADA": "en-CA", "CANADA_FRENCH": "fr-CA"
        ]
        return .object(dvlLocaleRef(vm, tag: tags[field] ?? field.lowercased()))
    }
    switch classDesc {
    case "Ljava/util/UUID;": return try dvlHandleUUID(vm, method, receiver, args)
    case "Ljava/util/Locale;": return try dvlHandleLocale(vm, method, receiver, args)
    case "Ljava/util/TimeZone;": return try dvlHandleTimeZone(vm, method, receiver, args)
    case "Ljava/util/Date;": return try dvlHandleDate(vm, method, receiver, args)
    case "Ljava/text/SimpleDateFormat;", "Ljava/text/DateFormat;": return try dvlHandleSimpleDateFormat(vm, classDesc, method, receiver, args)
    case "Ljava/net/URI;": return try dvlHandleURI(vm, method, receiver, args)
    case "Ljava/net/URL;": return try dvlHandleURL(vm, method, receiver, args)
    case "Ljava/net/URLEncoder;": return try dvlHandleURLEncoder(vm, method, receiver, args)
    case "Ljava/net/URLDecoder;": return try dvlHandleURLDecoder(vm, method, receiver, args)
    case "Ljava/util/regex/Pattern;": return try dvlHandlePattern(vm, method, receiver, args)
    case "Ljava/util/regex/Matcher;": return try dvlHandleMatcher(vm, method, receiver, args)
    case "Ljava/nio/charset/Charset;": return try dvlHandleCharset(vm, method, receiver, args)
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - UUID

private func dvlHandleUUID(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "randomUUID":
        let ref = vm.newObject("Ljava/util/UUID;")
        vm.setFieldString(ref, "value", Foundation.UUID().uuidString.lowercased())
        return .object(ref)
    case "fromString":
        let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
        guard Foundation.UUID(uuidString: raw) != nil else {
            throw DalvikError.runtime("UUID invalide : \(raw)")
        }
        let ref = vm.newObject("Ljava/util/UUID;")
        vm.setFieldString(ref, "value", raw.lowercased())
        return .object(ref)
    case "nameUUIDFromBytes":
        let data = dvlBytes(vm, args.first)
        let ref = vm.newObject("Ljava/util/UUID;")
        vm.setFieldString(ref, "value", dvlHashUUID(data))
        return .object(ref)
    case "<init>":
        if let raw = DVLSupport.stringArg(vm, args, 0) {
            vm.setFieldString(receiver, "value", raw.lowercased())
        } else if args.count >= 2 {
            let high = UInt64(bitPattern: args[0].longValue)
            let low = UInt64(bitPattern: args[1].longValue)
            let text = String(format: "%08x-%04x-%04x-%04x-%012x", UInt32(truncatingIfNeeded: high >> 32), UInt16(truncatingIfNeeded: high >> 16), UInt16(truncatingIfNeeded: high), UInt16(truncatingIfNeeded: low >> 48), low & 0xffffffffffff)
            vm.setFieldString(receiver, "value", text)
        } else {
            vm.setFieldString(receiver, "value", Foundation.UUID().uuidString.lowercased())
        }
        return .void
    case "toString":
        return .object(vm.newString(vm.fieldString(receiver, "value") ?? ""))
    case "equals":
        let left = vm.fieldString(receiver, "value") ?? ""
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        let right = other == 0 ? "" : (vm.fieldString(other, "value") ?? "")
        return .bool(!left.isEmpty && left == right)
    case "hashCode":
        let text = vm.fieldString(receiver, "value") ?? ""
        return .int32(DVLSupport.javaStringHash(text))
    case "getMostSignificantBits", "getLeastSignificantBits":
        let text = vm.fieldString(receiver, "value") ?? ""
        let parts = text.split(separator: "-")
        let half = method == "getMostSignificantBits" ? parts.prefix(2).joined() : parts.suffix(3).joined()
        return .long(Int64(half, radix: 16) ?? 0)
    case "compareTo":
        let left = vm.fieldString(receiver, "value") ?? ""
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        let right = other == 0 ? "" : (vm.fieldString(other, "value") ?? "")
        if left == right { return .int32(0) }
        return .int32(left < right ? -1 : 1)
    default:
        throw DalvikError.methodNotFound("UUID->\(method)")
    }
}

private func dvlHashUUID(_ data: Data) -> String {
    var bytes = [UInt8](repeating: 0, count: 16)
    for (index, byte) in data.enumerated() where index < 16 { bytes[index] = byte }
    bytes[6] = (bytes[6] & 0x0f) | 0x30
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    return String(format: "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
                  bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                  bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])
}

// MARK: - Locale / TimeZone / Charset

private func dvlLocaleRef(_ vm: DalvikVM, tag: String) -> UInt32 {
    let ref = vm.newObject("Ljava/util/Locale;")
    vm.setFieldString(ref, "tag", tag)
    return ref
}

private func dvlHandleLocale(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        if let tag = DVLSupport.stringArg(vm, args, 0) {
            if args.count >= 2, let country = DVLSupport.stringArg(vm, args, 1), !country.isEmpty {
                vm.setFieldString(receiver, "tag", tag + "-" + country)
            } else {
                vm.setFieldString(receiver, "tag", tag)
            }
        }
        return .void
    case "getDefault":
        return .object(dvlLocaleRef(vm, tag: "fr-FR"))
    case "setDefault":
        return .void
    case "forLanguageTag", "forName":
        return .object(dvlLocaleRef(vm, tag: DVLSupport.stringArg(vm, args, 0) ?? ""))
    case "getLanguage":
        let tag = vm.fieldString(receiver, "tag") ?? ""
        let language = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return .object(vm.newString(language.lowercased()))
    case "getCountry", "getVariant", "getScript":
        let tag = vm.fieldString(receiver, "tag") ?? ""
        let parts = tag.split(whereSeparator: { $0 == "-" || $0 == "_" })
        if method == "getCountry" { return .object(vm.newString(parts.count > 1 ? String(parts[1]).uppercased() : "")) }
        if method == "getVariant" { return .object(vm.newString(parts.count > 2 ? String(parts[2]) : "")) }
        return .object(vm.newString(""))
    case "toLanguageTag":
        let tag = vm.fieldString(receiver, "tag") ?? ""
        return .object(vm.newString(tag.replacingOccurrences(of: "_", with: "-")))
    case "toString":
        return .object(vm.newString((vm.fieldString(receiver, "tag") ?? "").replacingOccurrences(of: "-", with: "_")))
    case "getDisplayName", "getDisplayLanguage", "getDisplayCountry":
        let tag = (vm.fieldString(receiver, "tag") ?? "").replacingOccurrences(of: "_", with: "-")
        let current = Locale.current
        if method == "getDisplayLanguage" {
            let code = tag.split(separator: "-").first.map(String.init) ?? tag
            return .object(vm.newString(current.localizedString(forLanguageCode: code) ?? tag))
        }
        return .object(vm.newString(current.localizedString(forIdentifier: tag) ?? tag))
    case "equals":
        let left = vm.fieldString(receiver, "tag") ?? ""
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        let right = other == 0 ? "" : (vm.fieldString(other, "tag") ?? "")
        return .bool(left == right)
    case "hashCode":
        return .int32(DVLSupport.javaStringHash(vm.fieldString(receiver, "tag") ?? ""))
    case "getISOLanguages", "getISOCountries":
        return .object(vm.newObjectArray(0))
    default:
        throw DalvikError.methodNotFound("Locale->\(method)")
    }
}

private func dvlHandleTimeZone(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "getDefault", "getDefaultRef":
        let ref = vm.newObject("Ljava/util/TimeZone;")
        vm.setFieldString(ref, "id", TimeZone.current.identifier)
        return .object(ref)
    case "getTimeZone":
        let ref = vm.newObject("Ljava/util/TimeZone;")
        vm.setFieldString(ref, "id", DVLSupport.stringArg(vm, args, 0) ?? "UTC")
        return .object(ref)
    case "getID":
        return .object(vm.newString(vm.fieldString(receiver, "id") ?? "UTC"))
    case "getRawOffset", "getOffset":
        return .int32(0)
    case "inDaylightTime", "useDaylightTime", "observesDaylightTime":
        return .bool(false)
    case "setDefault", "setID", "setRawOffset":
        return .void
    case "getDisplayName":
        return .object(vm.newString(vm.fieldString(receiver, "id") ?? "UTC"))
    default:
        throw DalvikError.methodNotFound("TimeZone->\(method)")
    }
}

private func dvlHandleCharset(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "forName", "defaultCharset":
        if method == "forName" { return .object(vm.newString(DVLSupport.stringArg(vm, args, 0) ?? "UTF-8")) }
        return .object(vm.newString("UTF-8"))
    case "name", "displayName":
        if let text = vm.string(receiver) { return .object(vm.newString(text)) }
        return .object(vm.newString("UTF-8"))
    case "isSupported":
        return .bool(true)
    default:
        throw DalvikError.methodNotFound("Charset->\(method)")
    }
}

// MARK: - Date formatting

private func dvlDateRef(_ vm: DalvikVM, _ millis: Int64) -> UInt32 {
    let ref = vm.newObject("Ljava/util/Date;")
    vm.setFieldLong(ref, "time", millis)
    return ref
}

private func dvlDateMillis(_ vm: DalvikVM, _ value: DVValue?) -> Int64 {
    guard let value else { return Int64(Date().timeIntervalSince1970 * 1000) }
    if value.kind == DVKind.object, value.ref != 0 {
        if let millis = vm.fieldValue(value.ref, "time") { return millis.longValue }
        if vm.isString(value.ref) { return Int64((vm.string(value.ref) ?? "").isEmpty ? 0 : (Int64(vm.string(value.ref) ?? "") ?? 0)) }
        return Int64(Date().timeIntervalSince1970 * 1000)
    }
    return value.longValue
}

private func dvlHandleDate(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        let millis = args.isEmpty ? Int64(Date().timeIntervalSince1970 * 1000) : args[0].longValue
        vm.setFieldLong(receiver, "time", millis)
        return .void
    case "getTime":
        return .long(vm.fieldLong(receiver, "time"))
    case "setTime":
        vm.setFieldLong(receiver, "time", args.first?.longValue ?? 0)
        return .void
    case "before":
        return .bool(vm.fieldLong(receiver, "time") < dvlDateMillis(vm, args.first))
    case "after":
        return .bool(vm.fieldLong(receiver, "time") > dvlDateMillis(vm, args.first))
    case "compareTo":
        let left = vm.fieldLong(receiver, "time")
        let right = dvlDateMillis(vm, args.first)
        return .int32(left == right ? 0 : (left < right ? -1 : 1))
    case "equals":
        let left = vm.fieldLong(receiver, "time")
        let right = dvlDateMillis(vm, args.first)
        return .bool(left == right)
    case "hashCode":
        let value = vm.fieldLong(receiver, "time")
        let shifted = Int64(bitPattern: UInt64(bitPattern: value) >> 32)
        return .int32(Int32(truncatingIfNeeded: value ^ shifted))
    case "toString":
        return .object(vm.newString(dvlISO8601(millis: vm.fieldLong(receiver, "time"))))
    case "toInstant":
        return .object(vm.newString(dvlISO8601(millis: vm.fieldLong(receiver, "time"))))
    default:
        throw DalvikError.methodNotFound("Date->\(method)")
    }
}

private func dvlISO8601(millis: Int64) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: Date(timeIntervalSince1970: Double(millis) / 1000))
}

private func dvlJavaDateFormat(_ pattern: String) -> String {
    var result = pattern
    result = result.replacingOccurrences(of: "XXX", with: "XXXXX")
    result = result.replacingOccurrences(of: "XX", with: "xxxx")
    if result.contains("Z") && !result.contains("'") {
        // DateFormatter handles "Z" as RFC 822 offset.
    }
    return result
}

private func dvlSimpleDateFormatState(_ vm: DalvikVM, _ receiver: UInt32, _ args: [DVValue]) -> DVLSimpleDateFormatState {
    if let state: DVLSimpleDateFormatState = vm.nativeObject(for: receiver) { return state }
    let state = DVLSimpleDateFormatState(DVLSupport.stringArg(vm, args, 0) ?? "yyyy-MM-dd'T'HH:mm:ss.SSSZ")
    vm.setNativeObject(state, for: receiver)
    return state
}

private func dvlHandleSimpleDateFormat(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        let state = DVLSimpleDateFormatState(DVLSupport.stringArg(vm, args, 0) ?? "yyyy-MM-dd'T'HH:mm:ss.SSSZ")
        vm.setNativeObject(state, for: receiver)
        return .void
    case "format":
        let state = dvlSimpleDateFormatState(vm, receiver, args)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = dvlJavaDateFormat(state.pattern)
        if state.pattern.contains("XXX") || state.pattern.hasSuffix("Z") {
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        }
        let date = Date(timeIntervalSince1970: Double(dvlDateMillis(vm, args.first)) / 1000)
        return .object(vm.newString(formatter.string(from: date)))
    case "parse":
        let state = dvlSimpleDateFormatState(vm, receiver, args)
        let text = DVLSupport.stringArg(vm, args, 0) ?? ""
        if let date = dvlParseDate(text, pattern: state.pattern) {
            return .object(dvlDateRef(vm, Int64(date.timeIntervalSince1970 * 1000)))
        }
        throw DalvikError.runtime("Date illisible : \(text)")
    case "applyPattern":
        let state = dvlSimpleDateFormatState(vm, receiver, args)
        state.pattern = DVLSupport.stringArg(vm, args, 0) ?? state.pattern
        return .void
    case "toPattern", "toLocalizedPattern":
        let state = dvlSimpleDateFormatState(vm, receiver, args)
        return .object(vm.newString(state.pattern))
    case "setTimeZone", "setLenient", "setCalendar", "setNumberFormat":
        return .void
    case "getTimeZone":
        let ref = vm.newObject("Ljava/util/TimeZone;")
        vm.setFieldString(ref, "id", "UTC")
        return .object(ref)
    case "getCalendar":
        return .object(vm.newObject("Ljava/util/Calendar;"))
    case "clone":
        return .object(receiver)
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)")
    }
}

private func dvlParseDate(_ text: String, pattern: String) -> Date? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    let candidates = [dvlJavaDateFormat(pattern), "yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "yyyy-MM", "yyyy", "dd/MM/yyyy HH:mm", "dd/MM/yyyy", "EEE, dd MMM yyyy HH:mm:ss Z"]
    for candidate in candidates {
        formatter.dateFormat = candidate
        if let date = formatter.date(from: trimmed) { return date }
    }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = iso.date(from: trimmed) { return date }
    iso.formatOptions = [.withInternetDateTime]
    if let date = iso.date(from: trimmed) { return date }
    if let millis = Int64(trimmed) { return Date(timeIntervalSince1970: Double(millis) / 1000) }
    return nil
}

// MARK: - URI / URL / encoders

private func dvlMakeURLObject(_ vm: DalvikVM, _ classDesc: String, _ value: String) -> UInt32 {
    let ref = vm.newObject(classDesc)
    vm.setFieldString(ref, "value", value)
    return ref
}

private func dvlHandleURI(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "create":
        let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
        guard URL(string: raw) != nil else { throw DalvikError.runtime("URI invalide : \(raw)") }
        return .object(dvlMakeURLObject(vm, "Ljava/net/URI;", raw))
    case "<init>":
        vm.setFieldString(receiver, "value", DVLSupport.stringArg(vm, args, 0) ?? "")
        return .void
    case "toString", "toASCIIString":
        return .object(vm.newString(vm.fieldString(receiver, "value") ?? ""))
    case "getScheme", "getHost", "getPath", "getQuery", "getAuthority", "getFragment", "getRawPath", "getRawQuery", "getRawFragment", "getRawAuthority", "getUserInfo":
        let raw = vm.fieldString(receiver, "value") ?? ""
        let components = URLComponents(string: raw)
        let result: String?
        switch method {
        case "getScheme": result = components?.scheme
        case "getHost": result = components?.host
        case "getPath", "getRawPath": result = components?.path
        case "getQuery", "getRawQuery": result = components?.query
        case "getAuthority", "getRawAuthority": result = components?.host.map { host in components?.port.map { "\(host):\($0)" } ?? host }
        case "getFragment", "getRawFragment": result = components?.fragment
        default: result = components?.user
        }
        return .object(vm.newString(result ?? ""))
    case "getPort":
        let raw = vm.fieldString(receiver, "value") ?? ""
        return .int32(Int32(URLComponents(string: raw)?.port ?? -1))
    case "resolve":
        let raw = vm.fieldString(receiver, "value") ?? ""
        let relative = DVLSupport.stringArg(vm, args, 0) ?? ""
        let resolved = URL(string: relative, relativeTo: URL(string: raw))?.absoluteURL.absoluteString ?? relative
        return .object(dvlMakeURLObject(vm, "Ljava/net/URI;", resolved))
    case "normalize":
        return .object(receiver)
    case "isAbsolute":
        let raw = vm.fieldString(receiver, "value") ?? ""
        return .bool(raw.contains("://"))
    case "equals":
        let left = vm.fieldString(receiver, "value") ?? ""
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        let right = other == 0 ? "" : (vm.fieldString(other, "value") ?? "")
        return .bool(left == right)
    case "hashCode":
        return .int32(DVLSupport.javaStringHash(vm.fieldString(receiver, "value") ?? ""))
    case "getLastPathSegment":
        let raw = vm.fieldString(receiver, "value") ?? ""
        return .object(vm.newString(URLComponents(string: raw)?.path.split(separator: "/").last.map(String.init) ?? ""))
    case "getPathSegments":
        let raw = vm.fieldString(receiver, "value") ?? ""
        let segments = (URLComponents(string: raw)?.path ?? "").split(separator: "/").map { DVValue.object(vm.newString(String($0))) }
        return .object(DVLCollections.newList(vm, segments))
    default:
        throw DalvikError.methodNotFound("URI->\(method)")
    }
}

private func dvlHandleURL(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        let raw: String
        if args.count >= 3, let protocolPart = DVLSupport.stringArg(vm, args, 0), let host = DVLSupport.stringArg(vm, args, 1), let file = DVLSupport.stringArg(vm, args, 2) {
            let path = file.hasPrefix("/") ? file : "/" + file
            raw = protocolPart + "://" + host + path
        } else if let first = DVLSupport.stringArg(vm, args, 0) {
            if args.count >= 2, let spec = DVLSupport.stringArg(vm, args, 1), let base = DVLSupport.stringArg(vm, args, 0) {
                raw = URL(string: spec, relativeTo: URL(string: base))?.absoluteURL.absoluteString ?? spec
            } else {
                raw = first
            }
        } else {
            raw = ""
        }
        vm.setFieldString(receiver, "value", raw)
        return .void
    case "toString", "toExternalForm":
        return .object(vm.newString(vm.fieldString(receiver, "value") ?? ""))
    case "getProtocol", "getHost", "getPath", "getQuery", "getRef", "getFile", "getAuthority", "getUserInfo":
        let raw = vm.fieldString(receiver, "value") ?? ""
        let components = URLComponents(string: raw)
        let result: String?
        switch method {
        case "getProtocol": result = components?.scheme
        case "getHost": result = components?.host
        case "getPath": result = components?.path
        case "getQuery": result = components?.query
        case "getRef": result = components?.fragment
        case "getFile": result = (components?.path ?? "") + (components?.query.map { "?" + $0 } ?? "")
        case "getAuthority": result = components?.host.map { host in components?.port.map { "\(host):\($0)" } ?? host }
        default: result = components?.user
        }
        return .object(vm.newString(result ?? ""))
    case "getPort", "getDefaultPort":
        let raw = vm.fieldString(receiver, "value") ?? ""
        if method == "getDefaultPort" {
            let scheme = URLComponents(string: raw)?.scheme?.lowercased() ?? ""
            if scheme == "http" { return .int32(80) }
            if scheme == "https" { return .int32(443) }
            return .int32(-1)
        }
        return .int32(Int32(URLComponents(string: raw)?.port ?? -1))
    case "openConnection", "openStream":
        throw DalvikError.unsupported("Les connexions java.net.URL ne sont pas disponibles ; utilisez OkHttp.")
    case "equals":
        let left = vm.fieldString(receiver, "value") ?? ""
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        let right = other == 0 ? "" : (vm.fieldString(other, "value") ?? "")
        return .bool(left == right)
    case "hashCode":
        return .int32(DVLSupport.javaStringHash(vm.fieldString(receiver, "value") ?? ""))
    default:
        throw DalvikError.methodNotFound("URL->\(method)")
    }
}

private func dvlHandleURLEncoder(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard method == "encode" else { throw DalvikError.methodNotFound("URLEncoder->\(method)") }
    let text = DVLSupport.stringArg(vm, args, 0) ?? ""
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.*")
    let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? text
    return .object(vm.newString(encoded))
}

private func dvlHandleURLDecoder(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard method == "decode" else { throw DalvikError.methodNotFound("URLDecoder->\(method)") }
    let text = DVLSupport.stringArg(vm, args, 0) ?? ""
    let decoded = text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
    return .object(vm.newString(decoded))
}

// MARK: - Pattern / Matcher

private func dvlPatternState(_ vm: DalvikVM, _ receiver: UInt32) -> DVLPatternState? {
    vm.nativeObject(for: receiver, as: DVLPatternState.self)
}

private func dvlHandlePattern(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "compile":
        let pattern = DVLSupport.stringArg(vm, args, 0) ?? ""
        let flags = args.count > 1 ? DVLSupport.int(args, 1) : 0
        let state = DVLPatternState(pattern, flags: flags)
        guard state.regex != nil else { throw DalvikError.runtime("Expression régulière invalide : \(pattern)") }
        let ref = vm.newObject("Ljava/util/regex/Pattern;")
        vm.setNativeObject(state, for: ref)
        return .object(ref)
    case "matcher":
        let state = dvlPatternState(vm, receiver)
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let ref = vm.newObject("Ljava/util/regex/Matcher;")
        vm.setNativeObject(DVLMatcherState(regex: state?.regex, input: input), for: ref)
        return .object(ref)
    case "quote":
        let text = DVLSupport.stringArg(vm, args, 0) ?? ""
        let quoted = NSRegularExpression.escapedPattern(for: text)
        return .object(vm.newString(quoted))
    case "pattern":
        return .object(vm.newString(dvlPatternState(vm, receiver)?.pattern ?? ""))
    case "toString":
        return .object(vm.newString(dvlPatternState(vm, receiver)?.pattern ?? ""))
    case "split":
        let state = dvlPatternState(vm, receiver)
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let parts = dvlRegexSplitWithRegex(state?.regex, input: input, limit: args.count > 1 ? Int(DVLSupport.int(args, 1)) : 0)
        return .object(vm.newStringArray(parts))
    default:
        throw DalvikError.methodNotFound("Pattern->\(method)")
    }
}

private func dvlRegexSplitWithRegex(_ regex: NSRegularExpression?, input: String, limit: Int) -> [String] {
    guard let regex else { return [input] }
    let ns = input as NSString
    let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
    if matches.isEmpty { return [input] }
    var parts: [String] = []
    var cursor = 0
    for match in matches {
        if limit > 0 && parts.count == limit - 1 { break }
        if match.range.location >= cursor {
            parts.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
        }
        cursor = match.range.location + match.range.length
    }
    parts.append(ns.substring(from: cursor))
    if limit == 0 || limit < 0 {
        while parts.count > 1, parts.last == "" { parts.removeLast() }
    }
    return parts
}

private func dvlMatcherState(_ vm: DalvikVM, _ receiver: UInt32) -> DVLMatcherState? {
    vm.nativeObject(for: receiver, as: DVLMatcherState.self)
}

private func dvlHandleMatcher(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard let state = dvlMatcherState(vm, receiver), let regex = state.regex else {
        throw DalvikError.runtime("Matcher non initialisé.")
    }
    let ns = state.input as NSString
    let fullRange = NSRange(location: 0, length: ns.length)
    switch method {
    case "matches":
        let match = regex.firstMatch(in: state.input, range: fullRange)
        state.lastMatch = match
        return .bool(match != nil && match?.range.location == 0 && match?.range.length == ns.length)
    case "lookingAt":
        let match = regex.firstMatch(in: state.input, options: [.anchored], range: fullRange)
        state.lastMatch = match
        return .bool(match != nil)
    case "find":
        var start = state.cursor
        if args.count > 0 { start = max(0, min(ns.length, Int(DVLSupport.int(args, 0)))) }
        guard start <= ns.length else { state.lastMatch = nil; return .bool(false) }
        let searchRange = NSRange(location: start, length: ns.length - start)
        let match = regex.firstMatch(in: state.input, range: searchRange)
        state.lastMatch = match
        if let match {
            let end = match.range.location + match.range.length
            state.cursor = match.range.length == 0 ? end + 1 : end
            return .bool(true)
        }
        state.cursor = ns.length + 1
        return .bool(false)
    case "group", "groupCount":
        if method == "groupCount" { return .int32(Int32(regex.numberOfCaptureGroups)) }
        let groupIndex = args.count > 0 ? Int(DVLSupport.int(args, 0)) : 0
        guard let match = state.lastMatch, groupIndex >= 0, groupIndex < match.numberOfRanges else { return .nullObject }
        let range = match.range(at: groupIndex)
        if range.location == NSNotFound || range.location == NSNotFound { return .nullObject }
        return .object(vm.newString(ns.substring(with: range)))
    case "start", "end":
        let groupIndex = args.count > 0 ? Int(DVLSupport.int(args, 0)) : 0
        guard let match = state.lastMatch, groupIndex >= 0, groupIndex < match.numberOfRanges else { return .int32(-1) }
        let range = match.range(at: groupIndex)
        if range.location == NSNotFound { return .int32(-1) }
        return .int32(Int32(method == "start" ? range.location : range.location + range.length))
    case "replaceAll":
        let replacement = DVLSupport.stringArg(vm, args, 0) ?? ""
        let result = regex.stringByReplacingMatches(in: state.input, range: fullRange, withTemplate: replacement)
        return .object(vm.newString(result))
    case "replaceFirst":
        let replacement = DVLSupport.stringArg(vm, args, 0) ?? ""
        guard let match = regex.firstMatch(in: state.input, range: fullRange) else {
            return .object(vm.newString(state.input))
        }
        let mutable = NSMutableString(string: state.input)
        _ = regex.replaceMatches(in: mutable, range: match.range, withTemplate: replacement)
        return .object(vm.newString(mutable as String))
    case "reset":
        state.cursor = 0
        state.lastMatch = nil
        if let input = DVLSupport.stringArg(vm, args, 0) { state.input = input }
        return .object(receiver)
    case "pattern":
        let patternRef = vm.newObject("Ljava/util/regex/Pattern;")
        vm.setNativeObject(DVLPatternState(regex.pattern), for: patternRef)
        return .object(patternRef)
    case "hitEnd", "requireEnd":
        return .bool(false)
    case "usePattern":
        return .object(receiver)
    default:
        throw DalvikError.methodNotFound("Matcher->\(method)")
    }
}

// MARK: - Helpers

func dvlBytes(_ vm: DalvikVM, _ value: DVValue?) -> Data {
    guard let value, value.kind == DVKind.object, value.ref != 0 else { return Data() }
    if vm.isArray(value.ref) { return vm.byteArrayData(value.ref) }
    if let text = vm.string(value.ref) { return Data(text.utf8) }
    return Data()
}

private func dvlMiscStaticFieldFallback(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if method == "<sget>" {
        if classDesc == "Ljava/util/regex/Pattern;" {
            let field = signature.split(separator: ":").first.map(String.init) ?? signature
            switch field {
            case "CASE_INSENSITIVE": return .int32(0x02)
            case "MULTILINE": return .int32(0x08)
            case "DOTALL": return .int32(0x10)
            case "COMMENTS": return .int32(0x04)
            case "UNICODE_CASE": return .int32(0x40)
            case "UNIX_LINES": return .int32(0x01)
            default: return .int32(0)
            }
        }
        if classDesc == "Ljava/util/Locale;" || classDesc == "Ljava/util/TimeZone;" || classDesc == "Ljava/util/Locale$Category;" {
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}
