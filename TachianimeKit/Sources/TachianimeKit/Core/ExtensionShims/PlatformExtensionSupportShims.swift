import Foundation

// MARK: - Readers, resource bundles and class loaders

final class DVLReaderState: @unchecked Sendable {
    var units: [UInt16]
    var position: Int = 0
    let text: String

    init(text: String) {
        self.text = text
        self.units = Array(text.utf16)
    }

    var remaining: Int { max(0, units.count - position) }
}

final class DVLResourceEntriesState: @unchecked Sendable {
    let entries: [String: String]
    init(entries: [String: String]) { self.entries = entries }
}

final class DVLCalendarState: @unchecked Sendable {
    var millis: Int64
    var timeZone: TimeZone

    init(millis: Int64, timeZone: TimeZone = .current) {
        self.millis = millis
        self.timeZone = timeZone
    }
}

final class DVLClassLoaderState: @unchecked Sendable {
    let marker = true
}

func platformReadStreamData(_ vm: DalvikVM, _ ref: UInt32) -> Data? {
    guard ref != 0 else { return nil }
    if let state: PlatformByteInputState = vm.nativeObject(for: ref) {
        return state.data.subdata(in: min(state.position, state.data.count)..<state.data.count)
    }
    if let state: DVLReaderState = vm.nativeObject(for: ref) {
        return Data(state.text.utf8)
    }
    if let state: DVLOkioBufferState = vm.nativeObject(for: ref) {
        return state.remaining
    }
    if let text = vm.string(ref) {
        return Data(text.utf8)
    }
    return nil
}

func platformReaderText(_ vm: DalvikVM, _ ref: UInt32) -> String? {
    guard ref != 0 else { return nil }
    if let state: DVLReaderState = vm.nativeObject(for: ref) { return state.text }
    return platformReadStreamData(vm, ref).flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) }
}

private func platformUnescapeProperties(_ raw: String) -> String {
    var output = ""
    var index = raw.startIndex
    while index < raw.endIndex {
        let character = raw[index]
        if character == "\\", raw.index(after: index) < raw.endIndex {
            let next = raw[raw.index(after: index)]
            switch next {
            case "n": output.append("\n")
            case "r": output.append("\r")
            case "t": output.append("\t")
            case "f": output.append("\u{0C}")
            case "u":
                let start = raw.index(after: raw.index(after: index))
                if let end = raw.index(start, offsetBy: 4, limitedBy: raw.endIndex),
                   let scalar = UInt32(raw[start..<end], radix: 16),
                   let unicode = UnicodeScalar(scalar) {
                    output.append(Character(unicode))
                    index = end
                    continue
                }
                output.append("u")
            default:
                output.append(next)
            }
            index = raw.index(index, offsetBy: 2)
        } else {
            output.append(character)
            index = raw.index(after: index)
        }
    }
    return output
}

func platformParseProperties(_ text: String) -> [String: String] {
    var result: [String: String] = [:]
    let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var logicalLines: [String] = []
    var pending = ""
    for line in rawLines {
        let trimmedLeading = line.drop { $0 == " " || $0 == "\t" }
        if pending.isEmpty, trimmedLeading.hasPrefix("#") || trimmedLeading.hasPrefix("!") {
            continue
        }
        var current = pending + line
        var backslashes = 0
        var scan = current.endIndex
        while scan > current.startIndex {
            let previous = current.index(before: scan)
            if current[previous] == "\\" {
                backslashes += 1
                scan = previous
            } else {
                break
            }
        }
        if backslashes % 2 == 1 {
            current.removeLast()
            pending = current
            continue
        }
        pending = ""
        logicalLines.append(current)
    }
    if !pending.isEmpty { logicalLines.append(pending) }
    for rawLine in logicalLines {
        let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("!") else { continue }
        var key = ""
        var value = ""
        var index = line.startIndex
        var escaped = false
        while index < line.endIndex {
            let character = line[index]
            if escaped {
                key.append("\\")
                key.append(character)
                escaped = false
                index = line.index(after: index)
                continue
            }
            if character == "\\" {
                escaped = true
                index = line.index(after: index)
                continue
            }
            if character == "=" || character == ":" || character == " " || character == "\t" {
                break
            }
            key.append(character)
            index = line.index(after: index)
        }
        while index < line.endIndex, line[index] == " " || line[index] == "\t" { index = line.index(after: index) }
        if index < line.endIndex, line[index] == "=" || line[index] == ":" {
            index = line.index(after: index)
            while index < line.endIndex, line[index] == " " || line[index] == "\t" { index = line.index(after: index) }
        }
        value = String(line[index...])
        let cleanKey = platformUnescapeProperties(key).trimmingCharacters(in: .whitespaces)
        let cleanValue = platformUnescapeProperties(value)
        if !cleanKey.isEmpty { result[cleanKey] = cleanValue }
    }
    return result
}

private func platformNormalizedLocale(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "-", with: "_")
}

private func platformEscapeProperty(_ value: String) -> String {
    var output = ""
    for character in value {
        switch character {
        case "\\": output += "\\\\"
        case "\n": output += "\\n"
        case "\r": output += "\\r"
        case "\t": output += "\\t"
        default: output.append(character)
        }
    }
    return output
}

/// Rebuilds the raw `.properties` text of an embedded translation bundle from `host.i18n`.
func platformI18nPropertiesText(host: DalvikShimHost, resourceName: String) -> String? {
    let lowered = resourceName.lowercased()
    guard lowered.contains("i18n") || lowered.contains("messages") else { return nil }
    let fileName = (resourceName as NSString).lastPathComponent
    var locale = fileName
    if locale.lowercased().hasSuffix(".properties") {
        locale = String(locale.dropLast(".properties".count))
    }
    if locale.lowercased().hasPrefix("messages") {
        locale = String(locale.dropFirst("messages".count))
    }
    if locale.hasPrefix("_") || locale.hasPrefix("-") { locale = String(locale.dropFirst()) }
    let wanted = platformNormalizedLocale(locale)
    var bundles: [String: [String: String]] = [:]
    for (key, value) in host.i18n {
        bundles[platformNormalizedLocale(key)] = value
    }
    var candidates: [String] = []
    if wanted.isEmpty {
        candidates = ["default", "en"]
    } else {
        candidates.append(wanted)
        if let base = wanted.split(separator: "_").first.map(String.init) { candidates.append(base) }
        candidates.append("default")
        candidates.append("en")
    }
    for candidate in candidates {
        if let entries = bundles[candidate], !entries.isEmpty {
            return entries.map { "\($0.key)=\(platformEscapeProperty($0.value))" }.sorted().joined(separator: "\n") + "\n"
        }
    }
    return ""
}

private func platformMakeInputStreamRef(_ vm: DalvikVM, data: Data) -> UInt32 {
    let ref = vm.newObject("Ljava/io/ByteArrayInputStream;")
    vm.setNativeObject(PlatformByteInputState(data: data), for: ref)
    return ref
}

private func platformMakeStreamRef(_ vm: DalvikVM, text: String) -> UInt32 {
    let ref = vm.newObject("Ljava/io/ByteArrayInputStream;")
    vm.setNativeObject(PlatformByteInputState(data: Data(text.utf8)), for: ref)
    return ref
}

// MARK: - Calendar helpers

private func platformCalendar(_ vm: DalvikVM, _ ref: UInt32) -> DVLCalendarState {
    if let state: DVLCalendarState = vm.nativeObject(for: ref) { return state }
    let state = DVLCalendarState(millis: Int64(Date().timeIntervalSince1970 * 1000))
    vm.setNativeObject(state, for: ref)
    return state
}

private func platformGregorianCalendar(_ state: DVLCalendarState) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = state.timeZone
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}

private func platformCalendarFieldValue(_ calendar: Calendar, _ date: Date, _ field: Int32) -> Int32 {
    let components = calendar.dateComponents([.era, .year, .month, .day, .weekday, .weekOfYear, .weekOfMonth, .weekdayOrdinal, .hour, .minute, .second, .nanosecond, .timeZone], from: date)
    switch field {
    case 0: return Int32(components.era ?? 1)
    case 1: return Int32(components.year ?? 1970)
    case 2: return Int32((components.month ?? 1) - 1)
    case 3: return Int32(components.weekOfYear ?? 1)
    case 4: return Int32(components.weekOfMonth ?? 1)
    case 5: return Int32(components.day ?? 1)
    case 6:
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        return Int32(dayOfYear)
    case 7: return Int32(components.weekday ?? 1)
    case 8: return Int32(components.weekdayOrdinal ?? 1)
    case 9: return (components.hour ?? 0) >= 12 ? 1 : 0
    case 10: return Int32((components.hour ?? 0) % 12)
    case 11: return Int32(components.hour ?? 0)
    case 12: return Int32(components.minute ?? 0)
    case 13: return Int32(components.second ?? 0)
    case 14: return Int32((components.nanosecond ?? 0) / 1_000_000)
    case 15: return Int32(calendar.timeZone.secondsFromGMT(for: date))
    case 16: return 0
    default: return 0
    }
}

// MARK: - Installation

func installExtensionSupportShims(registry: DalvikShimRegistry, host: DalvikShimHost) {
    let classes = [
        "Ljava/lang/ClassLoader;",
        "Ljava/io/InputStreamReader;",
        "Ljava/io/Reader;",
        "Ljava/io/InputStream;",
        "Ljava/util/PropertyResourceBundle;",
        "Ljava/util/ResourceBundle;",
        "Ljava/util/Calendar;",
        "Ljava/util/GregorianCalendar;",
        "Ljava/util/Properties;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try dvlHandleSupport(vm, classDesc, method, signature, receiver, args, host: host)
    }
    registry.register(classes: classes, handler: handler)
}

// MARK: - Dispatch

private func dvlHandleSupport(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue],
    host: DalvikShimHost
) throws -> DVValue {
    if method == "<clinit>" { return .void }

    if classDesc.contains("ClassLoader") {
        switch method {
        case "<init>":
            return .void
        case "getSystemClassLoader":
            let ref = vm.newObject("Ljava/lang/ClassLoader;")
            vm.setNativeObject(DVLClassLoaderState(), for: ref)
            return .object(ref)
        case "getResourceAsStream", "getSystemResourceAsStream":
            let name = DVLSupport.stringArg(vm, args, 0) ?? ""
            guard let text = platformI18nPropertiesText(host: host, resourceName: name) else { return .nullObject }
            if text.isEmpty && !name.lowercased().hasSuffix(".properties") { return .nullObject }
            return .object(platformMakeStreamRef(vm, text: text))
        case "getResource", "getSystemResource":
            return .nullObject
        case "getResources", "getSystemResources":
            return .object(vm.newObject("Ljava/util/Enumeration;"))
        case "loadClass":
            let name = DVLSupport.stringArg(vm, args, 0) ?? ""
            let ref = vm.newObject("Ljava/lang/Class;")
            vm.setFieldString(ref, "name", name)
            return .object(ref)
        case "getParent":
            return .nullObject
        case "toString":
            return .object(vm.newString("TachianimeClassLoader"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Properties") {
        switch method {
        case "<init>":
            vm.setNativeObject(DVLResourceEntriesState(entries: [:]), for: receiver)
            return .void
        case "load":
            let text = platformReaderText(vm, DVLSupport.ref(args, 0)) ?? ""
            let entries = platformParseProperties(text)
            vm.setNativeObject(DVLResourceEntriesState(entries: entries), for: receiver)
            return .void
        case "getProperty":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            if let value = entries?.entries[key] { return .object(vm.newString(value)) }
            return args.count > 1 ? args[1] : .nullObject
        case "setProperty":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let value = DVLSupport.stringArg(vm, args, 1) ?? ""
            if let entries {
                var updated = entries.entries
                updated[key] = value
                vm.setNativeObject(DVLResourceEntriesState(entries: updated), for: receiver)
            }
            return .nullObject
        case "containsKey", "contains":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            return .bool(entries?.entries[DVLSupport.stringArg(vm, args, 0) ?? ""] != nil)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("PropertyResourceBundle") || classDesc.contains("ResourceBundle") {
        switch method {
        case "<init>":
            let sourceRef = DVLSupport.ref(args, 0)
            let text = platformReaderText(vm, sourceRef) ?? ""
            vm.setNativeObject(DVLResourceEntriesState(entries: platformParseProperties(text)), for: receiver)
            return .void
        case "containsKey":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            return .bool(entries?.entries[key] != nil)
        case "getString", "getObject", "handleGetObject":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            if let value = entries?.entries[key] {
                return .object(vm.newString(value))
            }
            if method == "handleGetObject" { return .nullObject }
            throw DalvikError.runtime("Clé de traduction introuvable : \(key)")
        case "keySet", "handleKeySet":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            let keys = (entries?.entries.keys.sorted() ?? []).map { DVValue.object(vm.newString($0)) }
            return .object(DVLCollections.newSet(vm, keys))
        case "getKeys":
            let entries: DVLResourceEntriesState? = vm.nativeObject(for: receiver)
            let keys = (entries?.entries.keys.sorted() ?? []).map { DVValue.object(vm.newString($0)) }
            return .object(DVLCollections.newIterator(vm, items: keys))
        case "toString":
            return .object(vm.newString("PropertyResourceBundle"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("InputStreamReader") || classDesc.contains("Reader;") || classDesc.contains("InputStream;") {
        let state: DVLReaderState
        if let existing: DVLReaderState = vm.nativeObject(for: receiver) {
            state = existing
        } else if method == "<init>" {
            let sourceRef = DVLSupport.ref(args, 0)
            let data = platformReadStreamData(vm, sourceRef) ?? Data()
            let encoding = DVLSupport.stringArg(vm, args, 1)?.lowercased() ?? "utf-8"
            var text = String(data: data, encoding: .utf8)
            if text == nil || encoding.contains("8859") || encoding.contains("latin") {
                text = String(data: data, encoding: .isoLatin1)
            }
            let fresh = DVLReaderState(text: text ?? "")
            vm.setNativeObject(fresh, for: receiver)
            return .void
        } else {
            state = DVLReaderState(text: "")
            vm.setNativeObject(state, for: receiver)
        }
        switch method {
        case "<init>":
            return .void
        case "read":
            if args.isEmpty {
                guard state.position < state.units.count else { return .int32(-1) }
                let unit = state.units[state.position]
                state.position += 1
                return .int32(Int32(unit))
            }
            let bufferRef = DVLSupport.ref(args, 0)
            guard bufferRef != 0, vm.isArray(bufferRef) else { return .int32(-1) }
            let offset = args.count >= 3 ? max(0, Int(args[1].intValue)) : 0
            let requested = args.count >= 3 ? max(0, Int(args[2].intValue)) : max(0, vm.arrayLength(bufferRef) - offset)
            let count = min(requested, state.remaining)
            if count == 0 { return .int32(-1) }
            for index in 0..<count {
                let unit = state.units[state.position + index]
                _ = vm.setArrayValue(bufferRef, offset + index, DVValue(kind: DVKind.char, i: Int32(unit)))
            }
            state.position += count
            return .int32(Int32(count))
        case "ready":
            return .bool(state.position < state.units.count)
        case "skip":
            let amount = max(0, Int(args.first?.longValue ?? 0))
            let skipped = min(amount, state.remaining)
            state.position += skipped
            return .long(Int64(skipped))
        case "close", "mark", "reset", "markSupported":
            if method == "markSupported" { return .bool(false) }
            if method == "reset" {
                state.position = 0
                return .void
            }
            return .void
        case "getEncoding":
            return .object(vm.newString("UTF-8"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Calendar") {
        if method == "<sget>" {
            let field = signature.split(separator: ":").first.map(String.init) ?? signature
            let constants: [String: Int32] = [
                "ERA": 0, "YEAR": 1, "MONTH": 2, "WEEK_OF_YEAR": 3, "WEEK_OF_MONTH": 4,
                "DATE": 5, "DAY_OF_MONTH": 5, "DAY_OF_YEAR": 6, "DAY_OF_WEEK": 7,
                "DAY_OF_WEEK_IN_MONTH": 8, "AM_PM": 9, "HOUR": 10, "HOUR_OF_DAY": 11,
                "MINUTE": 12, "SECOND": 13, "MILLISECOND": 14, "ZONE_OFFSET": 15, "DST_OFFSET": 16,
                "JANUARY": 0, "FEBRUARY": 1, "MARCH": 2, "APRIL": 3, "MAY": 4, "JUNE": 5,
                "JULY": 6, "AUGUST": 7, "SEPTEMBER": 8, "OCTOBER": 9, "NOVEMBER": 10, "DECEMBER": 11,
                "SUNDAY": 1, "MONDAY": 2, "TUESDAY": 3, "WEDNESDAY": 4, "THURSDAY": 5, "FRIDAY": 6, "SATURDAY": 7
            ]
            if let value = constants[field] { return .int32(value) }
            if field == "Default" || field.uppercased().contains("ALL_STYLES") { return .int32(0) }
            return .int32(0)
        }
        if method == "<sput>" { return .void }
        if method == "getInstance" {
            let ref = vm.newObject("Ljava/util/Calendar;")
            var zone = TimeZone.current
            for value in args where value.kind == DVKind.object && value.ref != 0 {
                if let id = vm.fieldString(value.ref, "id"), let parsed = TimeZone(identifier: id) { zone = parsed }
            }
            vm.setNativeObject(DVLCalendarState(millis: Int64(Date().timeIntervalSince1970 * 1000), timeZone: zone), for: ref)
            return .object(ref)
        }
        let state = platformCalendar(vm, receiver)
        switch method {
        case "<init>":
            return .void
        case "getTimeInMillis", "getTimeInMillis$default":
            return .long(state.millis)
        case "setTimeInMillis":
            state.millis = args.first?.longValue ?? state.millis
            return .void
        case "getTime":
            let ref = vm.newObject("Ljava/util/Date;")
            vm.setFieldLong(ref, "time", state.millis)
            return .object(ref)
        case "setTime":
            if let first = args.first, first.kind == DVKind.object, first.ref != 0 {
                if let millis = vm.fieldValue(first.ref, "time") {
                    state.millis = millis.longValue
                } else if let text = vm.string(first.ref), let millis = Int64(text) {
                    state.millis = millis
                }
            }
            return .void
        case "get":
            let field = args.first?.intValue ?? 0
            let calendar = platformGregorianCalendar(state)
            let date = Date(timeIntervalSince1970: Double(state.millis) / 1000)
            return .int32(platformCalendarFieldValue(calendar, date, field))
        case "set":
            let calendar = platformGregorianCalendar(state)
            var components = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute, .second, .nanosecond], from: Date(timeIntervalSince1970: Double(state.millis) / 1000))
            if args.count >= 6 {
                components.year = Int(args[0].intValue)
                components.month = Int(args[1].intValue) + 1
                components.day = Int(args[2].intValue)
                components.hour = Int(args[3].intValue)
                components.minute = Int(args[4].intValue)
                components.second = Int(args[5].intValue)
                components.nanosecond = 0
            } else if args.count == 5 {
                components.year = Int(args[0].intValue)
                components.month = Int(args[1].intValue) + 1
                components.day = Int(args[2].intValue)
                components.hour = Int(args[3].intValue)
                components.minute = Int(args[4].intValue)
                components.second = 0
                components.nanosecond = 0
            } else if args.count == 3 {
                components.year = Int(args[0].intValue)
                components.month = Int(args[1].intValue) + 1
                components.day = Int(args[2].intValue)
            } else if args.count == 2 {
                let field = args[0].intValue
                let value = Int(args[1].intValue)
                switch field {
                case 1: components.year = value
                case 2: components.month = value + 1
                case 5: components.day = value
                case 10, 11: components.hour = value
                case 12: components.minute = value
                case 13: components.second = value
                case 14: components.nanosecond = value * 1_000_000
                default: break
                }
            }
            if let date = calendar.date(from: components) {
                state.millis = Int64(date.timeIntervalSince1970 * 1000)
            }
            return .void
        case "add":
            let field = args.first?.intValue ?? 0
            let amount = args.count > 1 ? Int(args[1].intValue) : 0
            let calendar = platformGregorianCalendar(state)
            let date = Date(timeIntervalSince1970: Double(state.millis) / 1000)
            let component: Calendar.Component
            switch field {
            case 1: component = .year
            case 2: component = .month
            case 3: component = .weekOfYear
            case 5: component = .day
            case 11, 10: component = .hour
            case 12: component = .minute
            case 13: component = .second
            case 14: component = .nanosecond
            default: component = .day
            }
            let value = component == .nanosecond ? amount * 1_000_000 : amount
            if let updated = calendar.date(byAdding: component, value: value, to: date) {
                state.millis = Int64(updated.timeIntervalSince1970 * 1000)
            }
            return .void
        case "getTimeZone":
            let ref = vm.newObject("Ljava/util/TimeZone;")
            vm.setFieldString(ref, "id", state.timeZone.identifier)
            return .object(ref)
        case "setTimeZone":
            if let first = args.first, first.kind == DVKind.object, first.ref != 0, let id = vm.fieldString(first.ref, "id"), let zone = TimeZone(identifier: id) {
                state.timeZone = zone
            }
            return .void
        case "clear":
            state.millis = 0
            return .void
        case "clone":
            let ref = vm.newObject("Ljava/util/Calendar;")
            vm.setNativeObject(DVLCalendarState(millis: state.millis, timeZone: state.timeZone), for: ref)
            return .object(ref)
        case "compareTo":
            let otherRef = DVLSupport.ref(args, 0)
            let other = platformCalendar(vm, otherRef)
            return .int32(state.millis == other.millis ? 0 : (state.millis < other.millis ? -1 : 1))
        case "before":
            return .bool(state.millis < platformCalendar(vm, DVLSupport.ref(args, 0)).millis)
        case "after":
            return .bool(state.millis > platformCalendar(vm, DVLSupport.ref(args, 0)).millis)
        case "equals":
            let other = platformCalendar(vm, DVLSupport.ref(args, 0))
            return .bool(state.millis == other.millis)
        case "hashCode":
            return .int32(Int32(truncatingIfNeeded: state.millis))
        case "toString":
            return .object(vm.newString("Calendar(\(state.millis))"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}
