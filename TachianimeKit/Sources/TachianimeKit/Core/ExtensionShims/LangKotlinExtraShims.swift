import Foundation

// MARK: - Ranges and progressions

final class DVLIntProgressionState: @unchecked Sendable {
    let first: Int32
    let last: Int32
    let step: Int32

    init(first: Int32, last: Int32, step: Int32) {
        self.first = first
        self.last = last
        self.step = step == 0 ? 1 : step
    }

    var isEmpty: Bool {
        step > 0 ? first > last : first < last
    }

    var count: Int64 {
        if isEmpty { return 0 }
        return (Int64(last) - Int64(first)) / Int64(step) + 1
    }

    func contains(_ value: Int32) -> Bool {
        if isEmpty { return false }
        if step > 0 {
            guard value >= first, value <= last else { return false }
        } else {
            guard value <= first, value >= last else { return false }
        }
        return (Int64(value) - Int64(first)) % Int64(step) == 0
    }
}

final class DVLIntIteratorState: @unchecked Sendable {
    var current: Int32
    let last: Int32
    let step: Int32
    var finished: Bool

    init(_ progression: DVLIntProgressionState) {
        self.current = progression.first
        self.last = progression.last
        self.step = progression.step
        self.finished = progression.isEmpty
    }

    var hasNext: Bool { !finished }

    func nextInt() -> Int32 {
        let value = current
        let next = Int64(current) + Int64(step)
        if step > 0 ? next > Int64(last) : next < Int64(last) {
            finished = true
        } else {
            current = Int32(truncatingIfNeeded: next)
        }
        return value
    }
}

func dvlProgressionRef(_ vm: DalvikVM, first: Int32, last: Int32, step: Int32 = 1, classDesc: String = "Lkotlin/ranges/IntRange;") -> UInt32 {
    let ref = vm.newObject(classDesc)
    vm.setNativeObject(DVLIntProgressionState(first: first, last: last, step: step), for: ref)
    return ref
}

private func dvlHandleRangeClass(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if let existing: DVLIntProgressionState = vm.nativeObject(for: receiver) {
        return try dvlProgressionOperation(vm, existing, method, args)
    }
    if method == "<init>" {
        let first = args.first?.intValue ?? 0
        let last = args.count > 1 ? args[1].intValue : first
        let step: Int32 = args.count > 2 ? args[2].intValue : 1
        vm.setNativeObject(DVLIntProgressionState(first: first, last: last, step: step), for: receiver)
        return .void
    }
    let fallback = DVLIntProgressionState(first: 0, last: -1, step: 1)
    vm.setNativeObject(fallback, for: receiver)
    return try dvlProgressionOperation(vm, fallback, method, args)
}

private func dvlProgressionOperation(_ vm: DalvikVM, _ state: DVLIntProgressionState, _ method: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "getFirst", "getStart": return .int32(state.first)
    case "getLast", "getEndInclusive": return .int32(state.last)
    case "getStep": return .int32(state.step)
    case "isEmpty": return .bool(state.isEmpty)
    case "contains":
        return .bool(state.contains(args.first?.intValue ?? 0))
    case "iterator":
        let ref = vm.newObject("Lkotlin/ranges/IntProgressionIterator;")
        vm.setNativeObject(DVLIntIteratorState(state), for: ref)
        return .object(ref)
    case "step":
        let stepValue = args.first?.intValue ?? 1
        let newStep = Int32(truncatingIfNeeded: Int64(state.step) * Int64(stepValue))
        return .object(dvlProgressionRef(vm, first: state.first, last: state.last, step: newStep, classDesc: "Lkotlin/ranges/IntProgression;"))
    case "reversed":
        return .object(dvlProgressionRef(vm, first: state.last, last: state.first, step: -state.step, classDesc: "Lkotlin/ranges/IntProgression;"))
    case "toString":
        if state.step == 1 { return .object(vm.newString("\(state.first)..\(state.last)")) }
        return .object(vm.newString("\(state.first)..\(state.last) step \(state.step)"))
    case "equals":
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        guard other != 0, let otherState: DVLIntProgressionState = vm.nativeObject(for: other) else { return .bool(false) }
        return .bool(state.first == otherState.first && state.last == otherState.last && state.step == otherState.step)
    case "hashCode":
        return .int32(state.first &* 31 &+ state.last &* 17 &+ state.step)
    case "getProgressionForIterator":
        return .object(dvlProgressionRef(vm, first: state.first, last: state.last, step: state.step, classDesc: "Lkotlin/ranges/IntProgression;"))
    default:
        throw DalvikError.methodNotFound("Progression->\(method)")
    }
}

private func dvlHandleIntIterator(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    let state: DVLIntIteratorState
    if let existing: DVLIntIteratorState = vm.nativeObject(for: receiver) {
        state = existing
    } else {
        let created = DVLIntIteratorState(DVLIntProgressionState(first: 0, last: -1, step: 1))
        vm.setNativeObject(created, for: receiver)
        state = created
    }
    switch method {
    case "<init>":
        return .void
    case "hasNext":
        return .bool(state.hasNext)
    case "nextInt", "next":
        guard state.hasNext else { throw DalvikError.runtime("Itération terminée.") }
        let value = state.nextInt()
        return method == "next" ? .object(DVLSupport.boxInt(vm, value)) : .int32(value)
    case "remove":
        return .void
    default:
        throw DalvikError.methodNotFound("IntIterator->\(method)")
    }
}

private func dvlHandleRangesKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "rangeTo":
        let first = a.first?.intValue ?? 0
        let last = a.count > 1 ? a[1].intValue : first
        return .object(dvlProgressionRef(vm, first: first, last: last))
    case "rangeUntil", "until":
        let first = a.first?.intValue ?? 0
        let last = (a.count > 1 ? a[1].intValue : first) &- 1
        return .object(dvlProgressionRef(vm, first: first, last: last))
    case "downTo":
        let first = a.first?.intValue ?? 0
        let last = a.count > 1 ? a[1].intValue : first
        return .object(dvlProgressionRef(vm, first: first, last: last, step: -1, classDesc: "Lkotlin/ranges/IntProgression;"))
    case "step":
        guard let first = a.first else { throw DalvikError.runtime("step attend une progression.") }
        let stepValue = a.count > 1 ? a[1].intValue : 1
        if let state: DVLIntProgressionState = vm.nativeObject(for: DVLSupport.asRef(first)) {
            let newStep = Int32(truncatingIfNeeded: Int64(state.step) * Int64(stepValue))
            let classDesc = state.step == 1 && newStep == 1 ? "Lkotlin/ranges/IntRange;" : "Lkotlin/ranges/IntProgression;"
            return .object(dvlProgressionRef(vm, first: state.first, last: state.last, step: newStep, classDesc: classDesc))
        }
        let firstInt = first.intValue
        return .object(dvlProgressionRef(vm, first: firstInt, last: firstInt, step: stepValue, classDesc: "Lkotlin/ranges/IntProgression;"))
    case "first":
        if let first = a.first, let state: DVLIntProgressionState = vm.nativeObject(for: DVLSupport.asRef(first)) {
            return .int32(state.first)
        }
        throw DalvikError.methodNotFound("RangesKt->\(method)")
    case "last":
        if let first = a.first, let state: DVLIntProgressionState = vm.nativeObject(for: DVLSupport.asRef(first)) {
            return .int32(state.last)
        }
        throw DalvikError.methodNotFound("RangesKt->\(method)")
    case "coerceAtLeast":
        guard a.count >= 2 else { throw DalvikError.runtime("coerceAtLeast attend deux valeurs.") }
        if a[0].kind == DVKind.long || a[1].kind == DVKind.long {
            return .long(max(a[0].longValue, a[1].longValue))
        }
        if a[0].kind == DVKind.double || a[0].kind == DVKind.float || a[1].kind == DVKind.double || a[1].kind == DVKind.float {
            return .double(max(a[0].doubleValue, a[1].doubleValue))
        }
        return .int32(max(a[0].intValue, a[1].intValue))
    case "coerceAtMost":
        guard a.count >= 2 else { throw DalvikError.runtime("coerceAtMost attend deux valeurs.") }
        if a[0].kind == DVKind.long || a[1].kind == DVKind.long {
            return .long(min(a[0].longValue, a[1].longValue))
        }
        if a[0].kind == DVKind.double || a[0].kind == DVKind.float || a[1].kind == DVKind.double || a[1].kind == DVKind.float {
            return .double(min(a[0].doubleValue, a[1].doubleValue))
        }
        return .int32(min(a[0].intValue, a[1].intValue))
    case "coerceIn":
        guard a.count >= 3 else { throw DalvikError.runtime("coerceIn attend trois valeurs.") }
        if a[0].kind == DVKind.long || a[1].kind == DVKind.long || a[2].kind == DVKind.long {
            return .long(min(max(a[0].longValue, a[1].longValue), a[2].longValue))
        }
        if a[0].kind == DVKind.double || a[0].kind == DVKind.float || a[1].kind == DVKind.double || a[2].kind == DVKind.double {
            return .double(min(max(a[0].doubleValue, a[1].doubleValue), a[2].doubleValue))
        }
        return .int32(min(max(a[0].intValue, a[1].intValue), a[2].intValue))
    default:
        throw DalvikError.methodNotFound("RangesKt->\(method)\(signature)")
    }
}

// MARK: - Lazy

final class DVLLazyState: @unchecked Sendable {
    let initializer: UInt32
    var initialized: Bool = false
    var value: DVValue = .void
    init(initializer: UInt32) {
        self.initializer = initializer
    }
}

private func dvlHandleLazy(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if classDesc == "Lkotlin/InitializedLazyImpl;" {
        switch method {
        case "<init>":
            if let first = args.first { vm.setFieldValue(receiver, "value", DVLSupport.box(vm, first)) }
            return .void
        case "getValue":
            return vm.fieldValue(receiver, "value") ?? .nullObject
        case "isInitialized":
            return .bool(true)
        case "toString":
            return .object(vm.newString(DVLSupport.describe(vm, vm.fieldValue(receiver, "value") ?? .nullObject)))
        default:
            throw DalvikError.methodNotFound("InitializedLazyImpl->\(method)\(signature)")
        }
    }
    if method == "<init>" {
        let initializer = DVLSupport.asRef(args.first ?? .nullObject)
        if vm.nativeObject(for: receiver, as: DVLLazyState.self) == nil {
            vm.setNativeObject(DVLLazyState(initializer: initializer), for: receiver)
        }
        return .void
    }
    let state: DVLLazyState
    if let existing: DVLLazyState = vm.nativeObject(for: receiver) {
        state = existing
    } else {
        state = DVLLazyState(initializer: 0)
        vm.setNativeObject(state, for: receiver)
    }
    switch method {
    case "getValue":
        if !state.initialized {
            guard state.initializer != 0 else { throw DalvikError.runtime("Initialiseur paresseux absent.") }
            state.value = try DVLInvoke.callMethod(vm, state.initializer, methods: ["invoke"], args: [])
            state.initialized = true
        }
        return state.value
    case "isInitialized":
        return .bool(state.initialized)
    case "toString":
        return .object(vm.newString(state.initialized ? "Lazy value: \(DVLSupport.describe(vm, state.value))" : "Lazy value not initialized yet."))
    default:
        throw DalvikError.methodNotFound("Lazy->\(method)\(signature)")
    }
}

private func dvlHandleLazyKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    guard base == "lazy" || base == "synchronizedLazyImpl" else {
        throw DalvikError.methodNotFound("LazyKt->\(method)\(signature)")
    }
    // Overloads: lazy(initializer) and lazy(mode, initializer). The Function0 is always the
    // last non-null object argument, never the LazyThreadSafetyMode enum.
    var initializer: UInt32 = 0
    if a.count >= 2 {
        initializer = DVLSupport.asRef(a.last ?? .nullObject)
    } else {
        initializer = DVLSupport.asRef(a.first ?? .nullObject)
    }
    if initializer == 0 {
        initializer = DVLSupport.asRef(args.last ?? .nullObject)
    }
    guard initializer != 0 else { throw DalvikError.runtime("Initialiseur paresseux absent.") }
    let ref = vm.newObject("Lkotlin/SynchronizedLazyImpl;")
    vm.setNativeObject(DVLLazyState(initializer: initializer), for: ref)
    return .object(ref)
}

// MARK: - Regular expressions

final class DVLRegexState: @unchecked Sendable {
    let pattern: String
    let regex: NSRegularExpression?

    init(pattern: String, flags: Int32 = 0) {
        self.pattern = pattern
        var options: NSRegularExpression.Options = []
        if flags & 0x02 != 0 { options.insert(.caseInsensitive) }
        if flags & 0x08 != 0 { options.insert(.anchorsMatchLines) }
        if flags & 0x10 != 0 { options.insert(.dotMatchesLineSeparators) }
        if flags & 0x04 != 0 { options.insert(.allowCommentsAndWhitespace) }
        self.regex = try? NSRegularExpression(pattern: pattern, options: options)
    }
}

final class DVLMatchResultState: @unchecked Sendable {
    let input: String
    let groups: [String?]
    let ranges: [NSRange]
    init(input: String, groups: [String?], ranges: [NSRange]) {
        self.input = input
        self.groups = groups
        self.ranges = ranges
    }
}

final class DVLMatchGroupState: @unchecked Sendable {
    let value: String?
    let range: NSRange
    init(value: String?, range: NSRange) {
        self.value = value
        self.range = range
    }
}

enum DVLRegexSupport {
    static func makeRegex(_ vm: DalvikVM, pattern: String, flags: Int32 = 0) throws -> DVValue {
        let state = DVLRegexState(pattern: pattern, flags: flags)
        guard state.regex != nil else {
            throw DalvikError.runtime("Expression régulière invalide : \(pattern)")
        }
        let ref = vm.newObject("Lkotlin/text/Regex;")
        vm.setNativeObject(state, for: ref)
        return .object(ref)
    }

    static func matchResultRef(_ vm: DalvikVM, input: String, match: NSTextCheckingResult) -> UInt32 {
        let ns = input as NSString
        var groups: [String?] = []
        var ranges: [NSRange] = []
        for index in 0..<match.numberOfRanges {
            let range = match.range(at: index)
            if range.location == NSNotFound {
                groups.append(nil)
                ranges.append(NSRange(location: NSNotFound, length: 0))
            } else {
                groups.append(ns.substring(with: range))
                ranges.append(range)
            }
        }
        let ref = vm.newObject("Lkotlin/text/MatchResult;")
        vm.setNativeObject(DVLMatchResultState(input: input, groups: groups, ranges: ranges), for: ref)
        return ref
    }

    static func matchGroupRef(_ vm: DalvikVM, value: String?, range: NSRange) -> UInt32 {
        let ref = vm.newObject("Lkotlin/text/MatchGroup;")
        vm.setNativeObject(DVLMatchGroupState(value: value, range: range), for: ref)
        return ref
    }

    static func replace(_ vm: DalvikVM, state: DVLRegexState, input: String, replacement: DVValue, firstOnly: Bool) throws -> DVValue {
        guard let regex = state.regex else { throw DalvikError.runtime("Expression régulière invalide.") }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        let targets = firstOnly ? Array(matches.prefix(1)) : matches
        let replacementRef = DVLSupport.asRef(replacement)
        let replacementText = DVLSupport.string(vm, replacement)
        var output = ""
        var cursor = 0
        for match in targets {
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if let template = replacementText {
                output += dvlExpandReplacement(template: template, input: input, match: match)
            } else if replacementRef != 0 {
                let resultRef = matchResultRef(vm, input: input, match: match)
                let result = try DVLInvoke.callMethod(vm, replacementRef, methods: ["invoke"], args: [.object(resultRef)])
                output += DVLSupport.string(vm, result) ?? DVLSupport.describe(vm, result)
            }
            cursor = match.range.location + match.range.length
        }
        output += ns.substring(from: cursor)
        return .object(vm.newString(output))
    }
}

private func dvlExpandReplacement(template: String, input: String, match: NSTextCheckingResult) -> String {
    let ns = input as NSString
    var output = ""
    let characters = Array(template)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        if character == "\\", index + 1 < characters.count {
            output.append(characters[index + 1])
            index += 2
            continue
        }
        if character == "$", index + 1 < characters.count {
            var digits = ""
            var cursor = index + 1
            while cursor < characters.count, characters[cursor].isNumber, digits.count < 2 {
                digits.append(characters[cursor])
                cursor += 1
            }
            if let groupIndex = Int(digits), groupIndex < match.numberOfRanges {
                let range = match.range(at: groupIndex)
                if range.location != NSNotFound {
                    output += ns.substring(with: range)
                }
                index = cursor
                continue
            }
        }
        output.append(character)
        index += 1
    }
    return output
}

private func dvlHandleRegex(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    var method = method
    var receiver = receiver
    var args = args
    if method == "<clinit>" { return .void }
    if method == "<sget>" {
        // Regex.Companion is the only public static field; return a live companion
        // object so `<clinit>` code accessing it never gets a null or an error.
        let type = signature.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        if signature.hasPrefix("Companion:") || type.contains("Regex$Companion") {
            return .object(vm.newObject("Lkotlin/text/Regex$Companion;"))
        }
        return .nullObject
    }
    // Static default-argument bridges (find$default, findAll$default) carry the Regex instance as
    // their first argument and the mask/marker pair at the end.
    if method.hasSuffix("$default"), let first = args.first, first.kind == DVKind.object, first.ref != 0 {
        receiver = first.ref
        method = String(method.dropLast(8))
        var trimmed = Array(args.dropFirst())
        if trimmed.count >= 2 { trimmed = Array(trimmed.dropLast(2)) }
        args = trimmed
    }
    if method == "<init>" {
        let pattern = DVLSupport.stringArg(vm, args, 0) ?? ""
        let state = DVLRegexState(pattern: pattern)
        guard state.regex != nil else {
            throw DalvikError.runtime("Expression régulière invalide : \(pattern)")
        }
        vm.setNativeObject(state, for: receiver)
        return .void
    }
    let state: DVLRegexState
    if let existing: DVLRegexState = vm.nativeObject(for: receiver) {
        state = existing
    } else {
        throw DalvikError.runtime("Expression régulière non initialisée.")
    }
    guard let regex = state.regex else { throw DalvikError.runtime("Expression régulière invalide.") }
    switch method {
    case "getPattern":
        if signature.hasSuffix("Ljava/lang/String;") {
            return .object(vm.newString(state.pattern))
        }
        if signature.hasSuffix("Ljava/util/regex/Pattern;") {
            let ref = vm.newObject("Ljava/util/regex/Pattern;")
            vm.setNativeObject(DVLPatternState(state.pattern), for: ref)
            return .object(ref)
        }
        return .object(vm.newString(state.pattern))
    case "toPattern":
        let ref = vm.newObject("Ljava/util/regex/Pattern;")
        vm.setNativeObject(DVLPatternState(state.pattern), for: ref)
        return .object(ref)
    case "matches":
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let ns = input as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: input, options: [.anchored], range: full) else { return .bool(false) }
        return .bool(match.range.location == 0 && match.range.length == ns.length)
    case "containsMatchIn":
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let ns = input as NSString
        return .bool(regex.firstMatch(in: input, range: NSRange(location: 0, length: ns.length)) != nil)
    case "matchEntire":
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let ns = input as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: input, options: [.anchored], range: full), match.range.location == 0, match.range.length == ns.length else {
            return .nullObject
        }
        return .object(DVLRegexSupport.matchResultRef(vm, input: input, match: match))
    case "find":
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let startIndex = args.count > 1 ? max(0, min((input as NSString).length, Int(args[1].intValue))) : 0
        let ns = input as NSString
        let range = NSRange(location: startIndex, length: ns.length - startIndex)
        guard let match = regex.firstMatch(in: input, range: range) else { return .nullObject }
        return .object(DVLRegexSupport.matchResultRef(vm, input: input, match: match))
    case "findAll":
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let startIndex = args.count > 1 ? max(0, min((input as NSString).length, Int(args[1].intValue))) : 0
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: startIndex, length: ns.length - startIndex))
        let items = matches.map { DVValue.object(DVLRegexSupport.matchResultRef(vm, input: input, match: $0)) }
        let ref = vm.newObject("Lkotlin/sequences/Sequence;")
        vm.setNativeObject(DVLSequenceState(items: items), for: ref)
        return .object(ref)
    case "replace":
        guard args.count >= 2 else { return args.first ?? .nullObject }
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        return try DVLRegexSupport.replace(vm, state: state, input: input, replacement: args[1], firstOnly: false)
    case "replaceFirst":
        guard args.count >= 2 else { return args.first ?? .nullObject }
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        return try DVLRegexSupport.replace(vm, state: state, input: input, replacement: args[1], firstOnly: true)
    case "split":
        let input = DVLSupport.stringArg(vm, args, 0) ?? ""
        let limit = args.count > 1 ? Int(args[1].intValue) : 0
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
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
        return .object(DVLCollections.newList(vm, parts.map { .object(vm.newString($0)) }))
    case "toString":
        return .object(vm.newString("Regex(\(state.pattern))"))
    case "equals":
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        guard other != 0, let otherState: DVLRegexState = vm.nativeObject(for: other) else { return .bool(false) }
        return .bool(state.pattern == otherState.pattern)
    case "hashCode":
        return .int32(DVLSupport.javaStringHash(state.pattern))
    default:
        throw DalvikError.methodNotFound("Regex->\(method)\(signature)")
    }
}

private func dvlHandleMatchResult(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard let state: DVLMatchResultState = vm.nativeObject(for: receiver) else {
        throw DalvikError.runtime("Résultat de correspondance non initialisé.")
    }
    switch method {
    case "getValue":
        return .object(vm.newString(state.groups.first.flatMap { $0 } ?? ""))
    case "getGroupValues":
        return .object(DVLCollections.newList(vm, state.groups.map { .object(vm.newString($0 ?? "")) }))
    case "getGroups":
        let groups = state.groups.enumerated().map { index, value in
            DVValue.object(DVLRegexSupport.matchGroupRef(vm, value: value, range: state.ranges[index]))
        }
        return .object(DVLCollections.newList(vm, groups))
    case "getRange":
        let range = state.ranges.first ?? NSRange(location: 0, length: 0)
        if range.location == NSNotFound { return .nullObject }
        return .object(dvlProgressionRef(vm, first: Int32(range.location), last: Int32(range.location + range.length - 1)))
    case "getDestructured":
        let ref = vm.newObject("Lkotlin/text/MatchResult$Destructured;")
        vm.setNativeObject(DVLMatchDestructuredState(matchRef: receiver), for: ref)
        return .object(ref)
    case "component1", "component2", "component3", "component4", "component5", "component6", "component7", "component8", "component9", "component10":
        let suffix = method.dropFirst("component".count)
        let index = Int(suffix) ?? 0
        guard index > 0, index < state.groups.count else { return .nullObject }
        return .object(DVLRegexSupport.matchGroupRef(vm, value: state.groups[index], range: state.ranges[index]))
    case "toString":
        return .object(vm.newString(state.groups.first.flatMap { $0 } ?? ""))
    case "next":
        return .nullObject
    default:
        throw DalvikError.methodNotFound("MatchResult->\(method)\(signature)")
    }
}

final class DVLMatchDestructuredState: @unchecked Sendable {
    let matchRef: UInt32
    init(matchRef: UInt32) { self.matchRef = matchRef }
}

private func dvlHandleMatchDestructured(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard let state: DVLMatchDestructuredState = vm.nativeObject(for: receiver),
          let match: DVLMatchResultState = vm.nativeObject(for: state.matchRef) else {
        throw DalvikError.runtime("Résultat de correspondance non initialisé.")
    }
    switch method {
    case "getMatch":
        return .object(state.matchRef)
    case "component1", "component2", "component3", "component4", "component5", "component6", "component7", "component8", "component9", "component10":
        let index = Int(method.dropFirst("component".count)) ?? 0
        guard index > 0, index < match.groups.count else { return .nullObject }
        return .object(DVLRegexSupport.matchGroupRef(vm, value: match.groups[index], range: match.ranges[index]))
    case "toString":
        return .object(vm.newString("MatchResult.Destructured(\(match.groups.first.flatMap { $0 } ?? ""))"))
    default:
        throw DalvikError.methodNotFound("Destructured->\(method)\(signature)")
    }
}

private func dvlHandleMatchGroup(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard let state: DVLMatchGroupState = vm.nativeObject(for: receiver) else {
        return .nullObject
    }
    switch method {
    case "getValue":
        return .object(vm.newString(state.value ?? ""))
    case "getRange":
        if state.range.location == NSNotFound { return .nullObject }
        return .object(dvlProgressionRef(vm, first: Int32(state.range.location), last: Int32(state.range.location + state.range.length - 1)))
    case "toString":
        return .object(vm.newString(state.value ?? ""))
    default:
        throw DalvikError.methodNotFound("MatchGroup->\(method)\(signature)")
    }
}

// MARK: - Sequences

private func dvlSequenceFromItems(_ vm: DalvikVM, _ items: [DVValue]) -> UInt32 {
    let ref = vm.newObject("Lkotlin/sequences/Sequence;")
    vm.setNativeObject(DVLSequenceState(items: items), for: ref)
    return ref
}

private func dvlHandleSequence(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if method == "iterator" {
        return .object(DVLCollections.newIterator(vm, items: DVLCollections.elements(vm, receiver)))
    }
    if method == "constrainOnce" {
        return .object(receiver)
    }
    if let state: DVLSequenceState = vm.nativeObject(for: receiver) {
        if method == "toString" {
            return .object(vm.newString("Sequence(" + state.items.map { DVLSupport.describe(vm, $0) }.joined(separator: ", ") + ")"))
        }
    }
    return try dvlHandleObjectMethods(vm, method, signature, receiver, args)
}

private func dvlHandleSequencesKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "emptySequence":
        return .object(dvlSequenceFromItems(vm, []))
    case "sequenceOf":
        guard let first = a.first else { return .object(dvlSequenceFromItems(vm, [])) }
        return .object(dvlSequenceFromItems(vm, DVLCollections.elements(vm, DVLSupport.asRef(first))))
    case "asSequence":
        guard let first = a.first else { return .object(dvlSequenceFromItems(vm, [])) }
        if let existing: DVLSequenceState = vm.nativeObject(for: DVLSupport.asRef(first)) {
            return .object(dvlSequenceFromItems(vm, existing.items))
        }
        return .object(dvlSequenceFromItems(vm, DVLCollections.elements(vm, DVLSupport.asRef(first))))
    default:
        break
    }
    if base == "joinToString" {
        return try dvlJoinWithMask(vm, method, args)
    }
    guard let first = a.first else {
        throw DalvikError.methodNotFound("SequencesKt->\(method)\(signature)")
    }
    let items = DVLCollections.elements(vm, DVLSupport.asRef(first))
    let listRef = DVLCollections.newList(vm, items)
    var synthetic: [DVValue] = [.object(listRef)]
    synthetic.append(contentsOf: Array(a.dropFirst()))
    do {
        let result = try dvlHandleCollectionsKt(vm, classDesc, base, signature, synthetic)
        if result.kind == DVKind.object, DVLSupport.asRef(result) != 0,
           let returnedState: DVLListState = vm.nativeObject(for: DVLSupport.asRef(result)),
           ["map", "mapNotNull", "filter", "filterNot", "filterNotNull", "take", "drop", "distinct", "distinctBy", "onEach", "sorted", "sortedBy", "sortedWith", "reversed", "plus", "minus"].contains(base) {
            return .object(dvlSequenceFromItems(vm, returnedState.items))
        }
        return result
    } catch DalvikError.methodNotFound {
        throw DalvikError.methodNotFound("SequencesKt->\(method)\(signature)")
    }
}

// MARK: - Installation

func installKotlinExtraShims(registry: DalvikShimRegistry) {
    let rangeClasses = ["Lkotlin/ranges/IntRange;", "Lkotlin/ranges/IntProgression;", "Lkotlin/ranges/LongRange;", "Lkotlin/ranges/CharRange;", "Lkotlin/ranges/ClosedRange;"]
    registry.register(classes: rangeClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleRangeClass(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/ranges/IntProgressionIterator;", "Lkotlin/collections/IntIterator;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleIntIterator(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlin/ranges/RangesKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleRangesKt(vm, classDesc, method, signature, args)
    }
    let lazyClasses = ["Lkotlin/SynchronizedLazyImpl;", "Lkotlin/SafePublicationLazyImpl;", "Lkotlin/UnsafeLazyImpl;", "Lkotlin/Lazy;", "Lkotlin/InitializedLazyImpl;"]
    registry.register(classes: lazyClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleLazy(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlin/LazyKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleLazyKt(vm, classDesc, method, signature, args)
    }
    let regexClasses = ["Lkotlin/text/Regex;", "Lkotlin/text/MatchResult;", "Lkotlin/text/MatchGroup;", "Lkotlin/text/MatchResult$Destructured;"]
    registry.register(classes: regexClasses) { vm, classDesc, method, signature, receiver, args in
        if method == "<clinit>" { return .void }
        switch classDesc {
        case "Lkotlin/text/Regex;": return try dvlHandleRegex(vm, classDesc, method, signature, receiver, args)
        case "Lkotlin/text/MatchResult;": return try dvlHandleMatchResult(vm, classDesc, method, signature, receiver, args)
        case "Lkotlin/text/MatchResult$Destructured;": return try dvlHandleMatchDestructured(vm, classDesc, method, signature, receiver, args)
        default: return try dvlHandleMatchGroup(vm, classDesc, method, signature, receiver, args)
        }
    }
    registry.register(classes: ["Lkotlin/sequences/Sequence;", "Lkotlin/sequences/Sequence$Iterator;", "Lkotlin/sequences/TransformingSequence;", "Lkotlin/sequences/FilteringSequence;", "Lkotlin/sequences/TakeSequence;", "Lkotlin/sequences/DropSequence;", "Lkotlin/sequences/FlatteningSequence;", "Lkotlin/sequences/DistinctSequence;", "Lkotlin/sequences/GeneratorSequence;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleSequence(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlin/sequences/SequencesKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleSequencesKt(vm, classDesc, method, signature, args)
    }
    registry.register(classes: ["Lkotlin/text/Regex$Companion;", "Lkotlin/text/RegexKt;"]) { vm, classDesc, method, signature, receiver, args in
        switch method {
        case "<init>", "<clinit>":
            return .void
        case "<sget>":
            return .nullObject
        case "escape", "escapeLiteral":
            let text = DVLSupport.stringArg(vm, args, 0) ?? ""
            return .object(vm.newString(NSRegularExpression.escapedPattern(for: text)))
        case "escapeReplacement":
            let text = DVLSupport.stringArg(vm, args, 0) ?? ""
            return .object(vm.newString(text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "$", with: "\\$")))
        case "fromLiteral":
            let text = DVLSupport.stringArg(vm, args, 0) ?? ""
            return try DVLRegexSupport.makeRegex(vm, pattern: NSRegularExpression.escapedPattern(for: text))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }
}
