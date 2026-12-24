import Foundation

// MARK: - Sequence state and invocation helpers

final class DVLSequenceState: @unchecked Sendable {
    let items: [DVValue]
    init(items: [DVValue]) { self.items = items }
}

enum DVLInvoke {
    static func descriptor(for value: DVValue) -> String {
        switch value.kind {
        case DVKind.void: return "V"
        case DVKind.int: return "I"
        case DVKind.long: return "J"
        case DVKind.float: return "F"
        case DVKind.double: return "D"
        case DVKind.boolean: return "Z"
        case DVKind.byte: return "B"
        case DVKind.char: return "C"
        case DVKind.short: return "S"
        case DVKind.object:
            return "Ljava/lang/Object;"
        default: return "Ljava/lang/Object;"
        }
    }

    /// Candidate descriptors used only when the engine cannot resolve a concrete signature.
    static func signatures(for args: [DVValue]) -> [String] {
        let count = args.count
        let objects = "(" + String(repeating: "Ljava/lang/Object;", count: count) + ")"
        let typed = "(" + args.map { descriptor(for: $0) }.joined() + ")"
        let boxedReturns: [String] = count == 0
            ? ["Ljava/lang/Object;", "Ljava/lang/Double;", "Ljava/lang/Integer;", "Ljava/lang/Boolean;", "Ljava/lang/Long;", "Ljava/lang/Float;", "Ljava/lang/String;", "Ljava/lang/CharSequence;", "V", "I", "Z", "J", "D"]
            : ["Ljava/lang/Object;", "Ljava/lang/String;", "Ljava/lang/Double;", "Ljava/lang/Integer;", "Ljava/lang/Boolean;", "Ljava/lang/Long;", "Ljava/lang/Float;", "V", "I", "Z", "J", "D"]
        var result: [String] = []
        for returnType in boxedReturns {
            result.append(objects + returnType)
        }
        for returnType in ["Ljava/lang/Object;", "Ljava/lang/String;", "V", "I", "Z", "J", "D"] {
            result.append(typed + returnType)
        }
        return result
    }

    /// Calls `receiver` by resolving the concrete descriptor on its runtime class first.
    /// A method that resolves and then fails at runtime always propagates its own error;
    /// probing other signatures is only allowed while the engine reports "not found".
    static func callMethod(_ vm: DalvikVM, _ receiver: UInt32, methods: [String], args: [DVValue]) throws -> DVValue {
        guard receiver != 0 else { throw DalvikError.runtime("Objet appelable nul.") }
        for method in methods {
            if let signature = vm.resolveMethodSignature(receiver: receiver, method: method, argumentCount: args.count) {
                return try vm.invokeRef(receiver: receiver, method: method, signature: signature, args: args)
            }
        }
        var signatures = signatures(for: args)
        let preferredReturn: String?
        switch methods.first ?? "" {
        case "compare": preferredReturn = "I"
        case "test", "hasNext": preferredReturn = "Z"
        case "accept", "forEach", "onNext", "onComplete", "onError", "onSubscribe": preferredReturn = "V"
        default: preferredReturn = nil
        }
        if let preferredReturn {
            let matching = signatures.filter { $0.hasSuffix(")" + preferredReturn) }
            let others = signatures.filter { !$0.hasSuffix(")" + preferredReturn) }
            signatures = matching + others
        }
        var missingError: Error = DalvikError.methodNotFound("Appel de fonction vide.")
        for method in methods {
            for signature in signatures {
                do {
                    return try vm.invokeRef(receiver: receiver, method: method, signature: signature, args: args)
                } catch {
                    if dvlIsMissingMethodError(error) {
                        missingError = error
                        continue
                    }
                    throw error
                }
            }
        }
        throw missingError
    }
}

/// True only when the failure means that no implementation was found for the call.
private func dvlIsMissingMethodError(_ error: Error) -> Bool {
    let message: String
    if let localized = error as? LocalizedError, let description = localized.errorDescription {
        message = description
    } else {
        message = error.localizedDescription
    }
    let lowered = message.lowercased()
    return lowered.contains("non prise en charge")
        || lowered.contains("introuvable")
        || lowered.contains("not found")
        || lowered.contains("no implementation")
        || lowered.contains("unsupported method")
}

// MARK: - Installation

func installKotlinShims(registry: DalvikShimRegistry) {
    registry.register(classes: ["Lkotlin/jvm/internal/Intrinsics;", "Lkotlin/jvm/internal/Reflection;", "Lkotlin/jvm/internal/Ref$IntRef;", "Lkotlin/jvm/internal/Ref$ObjectRef;", "Lkotlin/jvm/internal/Ref$BooleanRef;", "Lkotlin/jvm/internal/Ref$LongRef;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinInternal(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlin/text/StringsKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleStringsKt(vm, classDesc, method, signature, args)
    }
    registry.register(prefix: "Lkotlin/text/CharsKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCharsKt(vm, classDesc, method, signature, args)
    }
    registry.register(prefix: "Lkotlin/collections/CollectionsKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCollectionsKt(vm, classDesc, method, signature, args)
    }
    registry.register(prefix: "Lkotlin/collections/ArraysKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleArraysKt(vm, classDesc, method, signature, args)
    }
    registry.register(prefix: "Lkotlin/collections/MapsKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleMapsKt(vm, classDesc, method, signature, args)
    }
    registry.register(classes: ["Lkotlin/TuplesKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleTuplesKt(vm, classDesc, method, signature, args)
    }
    registry.register(classes: ["Lkotlin/collections/CollectionBuildersKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCollectionBuilders(vm, classDesc, method, signature, args)
    }
    registry.register(classes: ["Lkotlin/Unit;", "Lkotlin/Pair;", "Lkotlin/Triple;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinValueClasses(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlin/collections/SetsKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleSetsKt(vm, classDesc, method, signature, args)
    }
    installKotlinStdlibShims(registry: registry)
    installKotlinExtraShims(registry: registry)
}

// MARK: - Kotlin internal helpers (Intrinsics, Ref)

private func dvlHandleKotlinInternal(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if classDesc != "Lkotlin/jvm/internal/Intrinsics;" && classDesc != "Lkotlin/jvm/internal/Reflection;" {
        switch method {
        case "<init>":
            if classDesc.hasSuffix("Ref;"), let first = args.first { vm.setFieldValue(receiver, "element", first) }
            return .void
        case "getElement": return vm.fieldValue(receiver, "element") ?? .nullObject
        case "setElement": vm.setFieldValue(receiver, "element", args.first ?? .nullObject); return .void
        default: throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }
    switch method {
    case "checkNotNullParameter", "checkParameterIsNotNull", "checkNotNullExpressionValue", "checkExpressionValueIsNotNull", "checkFieldIsNotNull", "checkReturnedValueIsNotNull", "checkNotNull":
        guard let first = args.first, !(first.kind == DVKind.object && first.ref == 0) else {
            throw DalvikError.runtime("Valeur nulle inattendue.")
        }
        return first
    case "areEqual":
        return .bool(DVLSupport.valuesEqual(vm, args.first ?? .nullObject, args.count > 1 ? args[1] : .nullObject))
    case "compare":
        guard args.count >= 2 else { return .int32(0) }
        return .int32(Int32(DVLSupport.compareValues(vm, args[0], args[1])))
    case "compareTo":
        guard args.count >= 2 else { return .int32(0) }
        return .int32(Int32(DVLSupport.compareValues(vm, args[0], args[1])))
    case "stringPlus":
        let left = DVLSupport.stringArg(vm, args, 0) ?? "null"
        let right = args.count > 1 ? DVLSupport.describe(vm, args[1]) : "null"
        return .object(vm.newString(left + right))
    case "throwNpe", "throwJavaNpe":
        throw DalvikError.runtime("NullPointerException")
    case "throwUninitializedPropertyAccessException":
        throw DalvikError.runtime("Propriété non initialisée : \(DVLSupport.stringArg(vm, args, 0) ?? "")")
    case "throwParameterIsNullException", "throwParameterIsNullNPE":
        throw DalvikError.runtime("Paramètre nul : \(DVLSupport.stringArg(vm, args, 0) ?? "")")
    case "checkHasClass":
        return args.first ?? .nullObject
    default:
        throw DalvikError.methodNotFound("Intrinsics->\(method)\(signature)")
    }
}

// MARK: - Kotlin value classes (Unit, Pair, Triple)

private func dvlMakePair(_ vm: DalvikVM, _ first: DVValue, _ second: DVValue) -> UInt32 {
    let ref = vm.newObject("Lkotlin/Pair;")
    vm.setFieldValue(ref, "first", DVLSupport.box(vm, first))
    vm.setFieldValue(ref, "second", DVLSupport.box(vm, second))
    return ref
}

private func dvlMakeTriple(_ vm: DalvikVM, _ first: DVValue, _ second: DVValue, _ third: DVValue) -> UInt32 {
    let ref = vm.newObject("Lkotlin/Triple;")
    vm.setFieldValue(ref, "first", DVLSupport.box(vm, first))
    vm.setFieldValue(ref, "second", DVLSupport.box(vm, second))
    vm.setFieldValue(ref, "third", DVLSupport.box(vm, third))
    return ref
}

private func dvlHandleTuplesKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "to":
        return .object(dvlMakePair(vm, args.first ?? .nullObject, args.count > 1 ? args[1] : .nullObject))
    case "triple":
        return .object(dvlMakeTriple(vm, args.first ?? .nullObject, args.count > 1 ? args[1] : .nullObject, args.count > 2 ? args[2] : .nullObject))
    default:
        throw DalvikError.methodNotFound("TuplesKt->\(method)\(signature)")
    }
}

private func dvlHandleKotlinValueClasses(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if classDesc == "Lkotlin/Unit;" {
        switch method {
        case "<init>": return .void
        case "toString": return .object(vm.newString("kotlin.Unit"))
        case "equals": return .bool(true)
        case "hashCode": return .int32(0)
        default: throw DalvikError.methodNotFound("Unit->\(method)")
        }
    }
    let names: [String] = classDesc == "Lkotlin/Pair;" ? ["first", "second"] : ["first", "second", "third"]
    switch method {
    case "<init>":
        for (index, name) in names.enumerated() where index < args.count {
            vm.setFieldValue(receiver, name, DVLSupport.box(vm, args[index]))
        }
        return .void
    case "getFirst", "component1": return vm.fieldValue(receiver, "first") ?? .nullObject
    case "getSecond", "component2": return vm.fieldValue(receiver, "second") ?? .nullObject
    case "getThird", "component3": return vm.fieldValue(receiver, "third") ?? .nullObject
    case "toList":
        let items = names.map { vm.fieldValue(receiver, $0) ?? .nullObject }
        return .object(DVLCollections.newList(vm, items))
    case "toString":
        let parts = names.map { DVLSupport.describe(vm, vm.fieldValue(receiver, $0) ?? .nullObject) }
        return .object(vm.newString("(" + parts.joined(separator: ", ") + ")"))
    case "equals":
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        guard other != 0 else { return .bool(false) }
        for name in names where !DVLSupport.valuesEqual(vm, vm.fieldValue(receiver, name) ?? .nullObject, vm.fieldValue(other, name) ?? .nullObject) {
            return .bool(false)
        }
        return .bool(true)
    case "hashCode":
        var hash = names.first?.hashValue ?? 0
        for name in names {
            if let text = vm.fieldString(receiver, name) { hash = 31 &* hash &+ Int(DVLSupport.javaStringHash(text)) }
        }
        return .int32(Int32(truncatingIfNeeded: hash))
    case "compareTo":
        let other = DVLSupport.asRef(args.first ?? .nullObject)
        guard other != 0 else { return .int32(1) }
        for name in names {
            let comparison = DVLSupport.compareValues(vm, vm.fieldValue(receiver, name) ?? .nullObject, vm.fieldValue(other, name) ?? .nullObject)
            if comparison != 0 { return .int32(Int32(comparison)) }
        }
        return .int32(0)
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)")
    }
}

    // MARK: - Kotlin text helpers

private func dvlHandleCollectionBuilders(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let action = DVLSupport.asRef(args.last ?? .nullObject)
    let builderRef: UInt32
    switch method {
    case "buildList": builderRef = DVLCollections.newList(vm)
    case "buildSet": builderRef = DVLCollections.newSet(vm)
    case "buildMap": builderRef = DVLCollections.newMap(vm)
    default: throw DalvikError.methodNotFound("CollectionBuildersKt->\(method)\(signature)")
    }
    if action != 0 {
        _ = try DVLInvoke.callMethod(vm, action, methods: ["invoke"], args: [.object(builderRef)])
    }
    return .object(builderRef)
}


func dvlDefaultMask(_ method: String, _ args: [DVValue]) -> Int32? {
    guard method.hasSuffix("$default"), args.count >= 2 else { return nil }
    return args[args.count - 2].intValue
}

private func dvlParamString(_ vm: DalvikVM, _ params: [DVValue], _ index: Int, default defaultValue: String? = nil) -> String? {
    guard index < params.count else { return defaultValue }
    if let text = DVLSupport.string(vm, params[index]) { return text }
    return defaultValue
}

/// Reads a delimiter argument that may be a String, a CharSequence or a Char code.
private func dvlParamStringOrChar(_ vm: DalvikVM, _ params: [DVValue], _ index: Int, default defaultValue: String? = nil) -> String? {
    guard index < params.count else { return defaultValue }
    let value = params[index]
    if let text = DVLSupport.string(vm, value) { return text }
    if value.kind == DVKind.char || value.kind == DVKind.int { return dvlCharacterString(value.intValue) }
    return defaultValue
}

private func dvlParamBool(_ params: [DVValue], _ index: Int, default defaultValue: Bool = false) -> Bool {
    guard index < params.count else { return defaultValue }
    if params[index].kind == DVKind.object && params[index].ref == 0 { return defaultValue }
    return params[index].boolValue
}

private func dvlParamInt(_ params: [DVValue], _ index: Int, default defaultValue: Int = 0) -> Int {
    guard index < params.count else { return defaultValue }
    if params[index].kind == DVKind.object && params[index].ref == 0 { return defaultValue }
    return Int(params[index].intValue)
}

private func dvlHandleCharsKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    let value = a.first ?? .int32(0)
    let code = value.kind == DVKind.object ? DVLSupport.unboxInt(vm, value.ref) : value.intValue
    let characterString = dvlCharacterString(code)
    guard let scalar = characterString.first else {
        switch base {
        case "isDigit", "isLetter", "isLetterOrDigit", "isWhitespace", "isSpaceChar", "isUpperCase", "isLowerCase": return .bool(false)
        case "digitToInt", "digitToIntOrNull":
            if base == "digitToInt" { throw DalvikError.runtime("Caractère non numérique.") }
            return .nullObject
        case "toString", "uppercaseChar", "toUpperCase", "lowercaseChar", "toLowerCase": return .object(vm.newString(""))
        default: return .int32(0)
        }
    }
    switch base {
    case "isDigit": return .bool(scalar.isNumber)
    case "isLetter": return .bool(scalar.isLetter)
    case "isLetterOrDigit": return .bool(scalar.isLetter || scalar.isNumber)
    case "isWhitespace", "isSpaceChar": return .bool(scalar.isWhitespace)
    case "isUpperCase": return .bool(scalar.isUppercase)
    case "isLowerCase": return .bool(scalar.isLowercase)
    case "digitToIntOrNull", "digitToInt":
        guard let digit = Int(String(scalar)), scalar.isNumber else {
            if base == "digitToInt" { throw DalvikError.runtime("Caractère non numérique.") }
            return .nullObject
        }
        return .int32(Int32(digit))
    case "uppercaseChar", "toUpperCase": return .int32(Int32(dvlCharacterString(code).uppercased().utf16.first ?? 0))
    case "lowercaseChar", "toLowerCase": return .int32(Int32(dvlCharacterString(code).lowercased().utf16.first ?? 0))
    case "titlecase":
        let lower = dvlCharacterString(code).lowercased()
        let upper = lower.uppercased()
        return .object(vm.newString(upper.isEmpty ? "" : String(upper.prefix(1)) + lower.dropFirst()))
    case "plus":
        let other = a.count > 1 ? DVLSupport.stringArg(vm, a, 1) : nil
        return .object(vm.newString(dvlCharacterString(code) + (other ?? "")))
    case "toString": return .object(vm.newString(dvlCharacterString(code)))
    case "code": return .int32(code)
    default:
        throw DalvikError.methodNotFound("CharsKt->\(method)\(signature)")
    }
}

func dvlCharacterString(_ code: Int32) -> String {
    guard let scalar = UnicodeScalar(UInt32(clamping: code)) else { return "" }
    return String(Character(scalar))
}

// MARK: - StringsKt

private func dvlStringIndexOf(_ text: String, needle: String, from: Int, backward: Bool, ignoreCase: Bool) -> Int {
    let units = Array(text.utf16)
    if needle.isEmpty { return backward ? min(max(0, from), units.count) : min(max(0, from), units.count) }
    if backward {
        let limit = min(max(0, from), units.count)
        let slice = String(decoding: units[0..<limit], as: UTF16.self)
        guard let range = slice.range(of: needle, options: ignoreCase ? [.backwards, .caseInsensitive] : [.backwards]) else { return -1 }
        return slice.utf16.distance(from: slice.utf16.startIndex, to: range.lowerBound)
    }
    let start = max(0, min(from, units.count))
    let slice = String(decoding: units[start...], as: UTF16.self)
    guard let range = slice.range(of: needle, options: ignoreCase ? .caseInsensitive : []) else { return -1 }
    let offset = slice.utf16.distance(from: slice.utf16.startIndex, to: range.lowerBound)
    return start + offset
}

private func dvlStringTrim(_ text: String, chars: String?, leading: Bool, trailing: Bool) -> String {
    guard let chars, !chars.isEmpty else {
        if leading && trailing { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if leading { return text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression) }
        return text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }
    let set = Set(chars)
    var result = Array(text)
    if leading {
        while let first = result.first, set.contains(first) { result.removeFirst() }
    }
    if trailing {
        while let last = result.last, set.contains(last) { result.removeLast() }
    }
    return String(result)
}

private func dvlSplitDelimiters(_ vm: DalvikVM, _ value: DVValue?) -> [String] {
    guard let value else { return [] }
    let ref = DVLSupport.asRef(value)
    if ref != 0 {
        if let text = vm.string(ref) { return [text] }
        if vm.isArray(ref) {
            var result: [String] = []
            for index in 0..<vm.arrayLength(ref) {
                if let element = vm.arrayValue(ref, index) {
                    if let text = DVLSupport.string(vm, element) { result.append(text) }
                    else if element.kind == DVKind.char || element.kind == DVKind.int { result.append(dvlCharacterString(element.intValue)) }
                }
            }
            return result
        }
    }
    if let text = DVLSupport.string(vm, value) { return [text] }
    if value.kind == DVKind.char || value.kind == DVKind.int { return [dvlCharacterString(value.intValue)] }
    return []
}

private func dvlLiteralSplit(_ text: String, delimiters: [String], ignoreCase: Bool, limit: Int) -> [String] {
    let cleaned = delimiters.filter { !$0.isEmpty }
    if cleaned.isEmpty { return [text] }
    var parts: [String] = []
    let units = Array(text.utf16)
    var cursor = 0
    while cursor <= units.count {
        if limit > 0 && parts.count == limit - 1 { break }
        let remaining = String(decoding: units[cursor...], as: UTF16.self)
        var bestRange: Range<String.Index>?
        for delimiter in cleaned {
            if let range = remaining.range(of: delimiter, options: ignoreCase ? .caseInsensitive : []) {
                if let current = bestRange {
                    if range.lowerBound < current.lowerBound { bestRange = range }
                } else {
                    bestRange = range
                }
            }
        }
        guard let match = bestRange else { break }
        let prefixLength = remaining.utf16.distance(from: remaining.utf16.startIndex, to: match.lowerBound)
        let matchLength = remaining[match].utf16.count
        parts.append(String(decoding: units[cursor..<(cursor + prefixLength)], as: UTF16.self))
        cursor += prefixLength + matchLength
    }
    parts.append(String(decoding: units[cursor...], as: UTF16.self))
    if limit == 0 {
        while parts.count > 1, parts.last == "" { parts.removeLast() }
    }
    return parts
}

func dvlJoinWithMask(_ vm: DalvikVM, _ method: String, _ args: [DVValue]) throws -> DVValue {
    let mask = dvlDefaultMask(method, args)
    let a = DVLSupport.stripDefaultTail(method, args)
    guard let target = a.first else { return .object(vm.newString("")) }
    let params = Array(a.dropFirst())
    let items = DVLCollections.elements(vm, DVLSupport.asRef(target))
    var separator = ", "
    if params.count > 0, mask.map({ $0 & 1 == 0 }) ?? true, let value = DVLSupport.string(vm, params[0]) { separator = value }
    var prefix = ""
    if params.count > 1, mask.map({ $0 & 2 == 0 }) ?? true, let value = DVLSupport.string(vm, params[1]) { prefix = value }
    var postfix = ""
    if params.count > 2, mask.map({ $0 & 4 == 0 }) ?? true, let value = DVLSupport.string(vm, params[2]) { postfix = value }
    var limit = -1
    if params.count > 3, mask.map({ $0 & 8 == 0 }) ?? true { limit = Int(params[3].intValue) }
    var truncated = "..."
    if params.count > 4, mask.map({ $0 & 16 == 0 }) ?? true, let value = DVLSupport.string(vm, params[4]) { truncated = value }
    var transform: UInt32 = 0
    if params.count > 5, mask.map({ $0 & 32 == 0 }) ?? true { transform = DVLSupport.asRef(params[5]) }
    var pieces: [String] = []
    var wasTruncated = false
    for (index, item) in items.enumerated() {
        if limit >= 0 && index >= limit {
            wasTruncated = true
            break
        }
        var value = item
        if transform != 0 {
            value = try DVLInvoke.callMethod(vm, transform, methods: ["invoke"], args: [item])
        }
        pieces.append(DVLSupport.describe(vm, value))
    }
    var body = pieces.joined(separator: separator)
    if wasTruncated { body += truncated }
    return .object(vm.newString(prefix + body + postfix))
}

private func dvlHandleStringsKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "isNullOrBlank":
        let text = DVLSupport.stringArg(vm, a, 0)
        return .bool(text == nil || text!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    case "isNullOrEmpty":
        let text = DVLSupport.stringArg(vm, a, 0)
        return .bool(text == nil || text!.isEmpty)
    case "orEmpty":
        return .object(vm.newString(DVLSupport.stringArg(vm, a, 0) ?? ""))
    case "joinToString":
        return try dvlJoinWithMask(vm, method, args)
    case "joinTo":
        guard a.count >= 2 else { return .nullObject }
        let appendable = DVLSupport.asRef(a[1])
        var synthetic: [DVValue] = [a[0]]
        synthetic.append(contentsOf: Array(a.dropFirst(2)))
        let joined = try dvlJoinWithMask(vm, "joinToString", synthetic)
        if appendable != 0, let text = vm.string(DVLSupport.asRef(joined)) {
            _ = try vm.invokeRef(receiver: appendable, method: "append", signature: "(Ljava/lang/CharSequence;)Ljava/lang/Appendable;", args: [.object(vm.newString(text))])
        }
        return .object(appendable)
    default:
        break
    }
    let text = DVLSupport.stringArg(vm, a, 0) ?? ""
    let params = Array(a.dropFirst())
    switch base {
    case "isBlank": return .bool(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    case "isNotBlank": return .bool(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    case "startsWith":
        let prefix = dvlParamStringOrChar(vm, params, 0) ?? ""
        let ignoreCase = dvlParamBool(params, 1)
        let startIndex = params.count > 2 ? max(0, dvlParamInt(params, 2)) : 0
        let units = Array(text.utf16)
        guard startIndex <= units.count else { return .bool(false) }
        let slice = String(decoding: units[startIndex...], as: UTF16.self)
        let matches = ignoreCase ? slice.lowercased().hasPrefix(prefix.lowercased()) : slice.hasPrefix(prefix)
        return .bool(matches)
    case "endsWith":
        let suffix = dvlParamStringOrChar(vm, params, 0) ?? ""
        let ignoreCase = dvlParamBool(params, 1)
        return .bool(ignoreCase ? text.lowercased().hasSuffix(suffix.lowercased()) : text.hasSuffix(suffix))
    case "contains":
        let other = dvlParamStringOrChar(vm, params, 0) ?? ""
        let ignoreCase = dvlParamBool(params, 1)
        return .bool(ignoreCase ? text.lowercased().contains(other.lowercased()) : text.contains(other))
    case "equals":
        let other = dvlParamString(vm, params, 0)
        let ignoreCase = dvlParamBool(params, 1)
        if params.first?.kind == DVKind.object, params.first?.ref == 0 { return .bool(false) }
        guard let other else { return .bool(false) }
        return .bool(ignoreCase ? text.caseInsensitiveCompare(other) == .orderedSame : text == other)
    case "compareTo":
        let other = dvlParamString(vm, params, 0) ?? ""
        let ignoreCase = dvlParamBool(params, 1)
        if text == other { return .int32(0) }
        if ignoreCase {
            let result = text.caseInsensitiveCompare(other)
            return .int32(result == .orderedAscending ? -1 : (result == .orderedDescending ? 1 : 0))
        }
        return .int32(text < other ? -1 : 1)
    case "substringAfter", "substringBefore", "substringAfterLast", "substringBeforeLast":
        let delimiter = dvlParamStringOrChar(vm, params, 0) ?? ""
        let fallback = dvlParamString(vm, params, 1) ?? text
        let ignoreCase = dvlParamBool(params, 2)
        let options: String.CompareOptions = ignoreCase ? .caseInsensitive : []
        if delimiter.isEmpty {
            switch base {
            case "substringAfter": return .object(vm.newString(text))
            case "substringBefore": return .object(vm.newString(fallback != text ? fallback : text))
            case "substringAfterLast": return .object(vm.newString(text))
            default: return .object(vm.newString(text))
            }
        }
        let searchOptions: String.CompareOptions = base.hasSuffix("Last") ? [options, .backwards] : options
        if let range = text.range(of: delimiter, options: searchOptions) {
            switch base {
            case "substringAfter", "substringAfterLast": return .object(vm.newString(String(text[range.upperBound...])))
            default: return .object(vm.newString(String(text[..<range.lowerBound])))
            }
        }
        return .object(vm.newString(fallback))
    case "removePrefix":
        let prefix = dvlParamString(vm, params, 0) ?? ""
        return .object(vm.newString(text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text))
    case "removeSuffix":
        let suffix = dvlParamString(vm, params, 0) ?? ""
        return .object(vm.newString(text.hasSuffix(suffix) ? String(text.dropLast(suffix.count)) : text))
    case "removeSurrounding":
        let delimiter = dvlParamString(vm, params, 0) ?? ""
        let prefix = dvlParamString(vm, params, 1) ?? delimiter
        let suffix = dvlParamString(vm, params, 2) ?? prefix
        var result = text
        if result.hasPrefix(prefix), result.hasSuffix(suffix), result.count >= prefix.count + suffix.count {
            result = String(result.dropFirst(prefix.count).dropLast(suffix.count))
        }
        return .object(vm.newString(result))
    case "replace":
        guard params.count >= 2 else { return .object(vm.newString(text)) }
        let oldValue = dvlParamStringOrChar(vm, params, 0) ?? ""
        let newValue = dvlParamStringOrChar(vm, params, 1) ?? ""
        let ignoreCase = dvlParamBool(params, 2)
        if let regexState: DVLRegexState = vm.nativeObject(for: DVLSupport.asRef(params[0])) {
            return try DVLRegexSupport.replace(vm, state: regexState, input: text, replacement: params[1], firstOnly: false)
        }
        if oldValue.isEmpty { return .object(vm.newString(text)) }
        if !ignoreCase { return .object(vm.newString(text.replacingOccurrences(of: oldValue, with: newValue))) }
        return .object(vm.newString(text.replacingOccurrences(of: oldValue, with: newValue, options: .caseInsensitive)))
    case "trim", "trimStart", "trimEnd":
        var chars: String?
        if let first = params.first {
            if let string = DVLSupport.string(vm, first) { chars = string }
            else if first.kind == DVKind.object, vm.isArray(first.ref) {
                chars = (0..<vm.arrayLength(first.ref)).compactMap { vm.arrayValue(first.ref, $0) }.map { dvlCharacterString($0.intValue) }.joined()
            } else if first.kind == DVKind.char || first.kind == DVKind.int {
                chars = dvlCharacterString(first.intValue)
            }
        }
        let leading = base != "trimEnd"
        let trailing = base != "trimStart"
        return .object(vm.newString(dvlStringTrim(text, chars: chars, leading: leading, trailing: trailing)))
    case "trimIndent":
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var work = lines
        while work.first?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { work.removeFirst() }
        while work.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { work.removeLast() }
        let indent = work.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { line in line.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        let trimmedLines = work.map { line -> String in
            guard line.count >= indent else { return "" }
            return String(line.dropFirst(indent))
        }
        return .object(vm.newString(trimmedLines.joined(separator: "\n")))
    case "padStart", "padEnd":
        let targetLength = max(0, dvlParamInt(params, 0))
        var pad = " "
        if params.count > 1 {
            if let string = DVLSupport.string(vm, params[1]) { pad = string }
            else if params[1].kind == DVKind.char || params[1].kind == DVKind.int { pad = dvlCharacterString(params[1].intValue) }
        }
        let current = text.utf16.count
        if current >= targetLength || pad.isEmpty { return .object(vm.newString(text)) }
        let needed = targetLength - current
        let repeated = String(repeating: pad, count: (needed / max(1, pad.count)) + 1)
        let filler = String(repeated.prefix(needed))
        return .object(vm.newString(base == "padStart" ? filler + text : text + filler))
    case "lines":
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { DVValue.object(vm.newString(String($0))) }
        return .object(DVLCollections.newList(vm, lines))
    case "lineSequence":
        let parts = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { DVValue.object(vm.newString(String($0))) }
        let sequenceRef = vm.newObject("Lkotlin/sequences/Sequence;")
        vm.setNativeObject(DVLSequenceState(items: parts), for: sequenceRef)
        return .object(sequenceRef)
    case "getIndices":
        return .object(dvlProgressionRef(vm, first: 0, last: Int32(max(-1, text.utf16.count - 1))))
    case "reversed":
        return .object(vm.newString(String(text.reversed())))
    case "first", "last":
        if base == "first" { return .int32(Int32(text.utf16.first ?? 0)) }
        return .int32(Int32(text.utf16.last ?? 0))
    case "lastIndex":
        return .int32(Int32(max(-1, text.utf16.count - 1)))
    case "drop", "dropLast", "take", "takeLast":
        let count = max(0, dvlParamInt(params, 0))
        let units = Array(text.utf16)
        let slice: ArraySlice<UInt16>
        switch base {
        case "drop": slice = units[min(count, units.count)...]
        case "dropLast": slice = units[0..<max(0, units.count - count)]
        case "take": slice = units[0..<min(count, units.count)]
        default: slice = units[max(0, units.count - count)...]
        }
        return .object(vm.newString(String(decoding: slice, as: UTF16.self)))
    case "indexOf", "lastIndexOf":
        let value = params.first ?? .int32(0)
        let needle: String
        if let string = DVLSupport.string(vm, value) { needle = string } else { needle = dvlCharacterString(value.intValue) }
        let startIndex = params.count > 1 ? max(0, dvlParamInt(params, 1, default: base == "lastIndexOf" ? max(0, text.utf16.count - 1) : 0)) : (base == "lastIndexOf" ? max(0, text.utf16.count - 1) : 0)
        let ignoreCase = dvlParamBool(params, 2)
        return .int32(Int32(dvlStringIndexOf(text, needle: needle, from: startIndex, backward: base == "lastIndexOf", ignoreCase: ignoreCase)))
    case "toInt", "toIntOrNull", "toLong", "toLongOrNull", "toShort", "toShortOrNull", "toByte", "toByteOrNull":
        let radix = params.isEmpty ? 10 : max(2, min(36, dvlParamInt(params, 0, default: 10)))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let nullable = base.hasSuffix("OrNull")
        if base.hasPrefix("toInt") || base.hasPrefix("toShort") || base.hasPrefix("toByte") {
            if let value = Int32(trimmed, radix: radix) {
                if base.hasPrefix("toShort") {
                    let narrowed = Int32(Int16(truncatingIfNeeded: value))
                    return nullable ? .object(DVLSupport.boxShort(vm, narrowed)) : .int32(narrowed)
                }
                if base.hasPrefix("toByte") {
                    let narrowed = Int32(Int8(truncatingIfNeeded: value))
                    return nullable ? .object(DVLSupport.boxByte(vm, narrowed)) : .int32(narrowed)
                }
                return nullable ? .object(DVLSupport.boxInt(vm, value)) : .int32(value)
            }
            if nullable { return .nullObject }
            throw DalvikError.runtime("Format numérique invalide : \(text)")
        }
        if let value = Int64(trimmed, radix: radix) {
            return nullable ? .object(DVLSupport.boxLong(vm, value)) : .long(value)
        }
        if nullable { return .nullObject }
        throw DalvikError.runtime("Format numérique invalide : \(text)")
    case "toDouble", "toDoubleOrNull", "toFloat", "toFloatOrNull":
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let nullable = base.hasSuffix("OrNull")
        if base.hasPrefix("toDouble") {
            if let value = Double(trimmed) { return nullable ? .object(DVLSupport.boxDouble(vm, value)) : .double(value) }
        } else {
            if let value = Float(trimmed) { return nullable ? .object(DVLSupport.boxFloat(vm, value)) : .float(value) }
        }
        if nullable { return .nullObject }
        throw DalvikError.runtime("Format numérique invalide : \(text)")
    case "toBoolean":
        return .bool(text.lowercased() == "true")
    case "toBooleanStrict":
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        throw DalvikError.runtime("Booléen strict invalide : \(text)")
    case "toBooleanStrictOrNull":
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        return .nullObject
    case "lowercase", "toLowerCase":
        return .object(vm.newString(text.lowercased()))
    case "uppercase", "toUpperCase":
        return .object(vm.newString(text.uppercased()))
    case "capitalize":
        guard let first = text.first else { return .object(vm.newString(text)) }
        return .object(vm.newString(String(first).uppercased() + text.dropFirst()))
    case "decapitalize":
        guard let first = text.first else { return .object(vm.newString(text)) }
        return .object(vm.newString(String(first).lowercased() + text.dropFirst()))
    case "repeat":
        let count = max(0, min(1_000_000 / max(1, text.count), dvlParamInt(params, 0)))
        return .object(vm.newString(String(repeating: text, count: count)))
    case "split":
        let delimiters = dvlSplitDelimiters(vm, params.first)
        var ignoreCase = false
        var limit = 0
        if params.count > 1 {
            if params[1].kind == DVKind.boolean {
                ignoreCase = dvlParamBool(params, 1)
                limit = params.count > 2 ? dvlParamInt(params, 2) : 0
            } else if let textLimit = DVLSupport.string(vm, params[1]), let parsed = Int(textLimit) {
                limit = parsed
            } else if params[1].kind == DVKind.int || params[1].kind == DVKind.long {
                limit = params[1].intValue == 0 ? 0 : dvlParamInt(params, 1)
            }
        }
        let parts = dvlLiteralSplit(text, delimiters: delimiters, ignoreCase: ignoreCase, limit: limit)
        return .object(DVLCollections.newList(vm, parts.map { .object(vm.newString($0)) }))
    case "toRegex":
        return try DVLRegexSupport.makeRegex(vm, pattern: text)
    case "buildString":
        let action = DVLSupport.asRef(a.last ?? .nullObject)
        let builderRef = vm.newObject("Ljava/lang/StringBuilder;")
        let builderState = DVLStringBuilderState()
        vm.setNativeObject(builderState, for: builderRef)
        if action != 0 {
            _ = try DVLInvoke.callMethod(vm, action, methods: ["invoke"], args: [.object(builderRef)])
        }
        return .object(vm.newString(builderState.text))
    case "matches":
        let pattern = dvlParamString(vm, params, 0) ?? ""
        guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$") else { return .bool(false) }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return .bool(regex.firstMatch(in: text, range: range) != nil)
    default:
        throw DalvikError.methodNotFound("StringsKt->\(method)\(signature)")
    }
}

// MARK: - CollectionsKt

private func dvlSortWithComparator(_ vm: DalvikVM, _ items: [DVValue], _ comparator: UInt32) throws -> [DVValue] {
    var sorted = items
    var index = 1
    while index < sorted.count {
        var current = index
        while current > 0 {
            let result = try DVLInvoke.callMethod(vm, comparator, methods: ["compare", "invoke"], args: [sorted[current - 1], sorted[current]])
            if result.intValue > 0 {
                sorted.swapAt(current - 1, current)
                current -= 1
            } else {
                break
            }
        }
        index += 1
    }
    return sorted
}

func dvlHandleCollectionsKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "emptyList": return .object(DVLCollections.newList(vm))
    case "emptySet": return .object(DVLCollections.newSet(vm))
    case "listOf", "mutableListOf", "arrayListOf":
        guard let first = a.first else { return .object(DVLCollections.newList(vm)) }
        if first.kind == DVKind.object, vm.isArray(first.ref) {
            return .object(DVLCollections.newList(vm, DVLCollections.elements(vm, first.ref)))
        }
        return .object(DVLCollections.newList(vm, a))
    case "listOfNotNull":
        guard let first = a.first else { return .object(DVLCollections.newList(vm)) }
        if first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) || DVLCollections.isCollectionRef(vm, first.ref) {
            let items = DVLCollections.elements(vm, first.ref).filter { !($0.kind == DVKind.object && $0.ref == 0) }
            return .object(DVLCollections.newList(vm, items))
        }
        if first.kind == DVKind.object && first.ref == 0 { return .object(DVLCollections.newList(vm)) }
        return .object(DVLCollections.newList(vm, [first]))
    case "setOf", "mutableSetOf", "hashSetOf", "linkedSetOf":
        guard let first = a.first else { return .object(DVLCollections.newSet(vm)) }
        if first.kind == DVKind.object, vm.isArray(first.ref) {
            return .object(DVLCollections.newSet(vm, DVLCollections.elements(vm, first.ref)))
        }
        return .object(DVLCollections.newSet(vm, a))
    case "singletonList", "singleton":
        return .object(DVLCollections.newList(vm, [a.first ?? .nullObject]))
    case "joinToString":
        return try dvlJoinWithMask(vm, method, args)
        case "orEmpty":
        let isNull = a.first?.kind == DVKind.object && a.first?.ref == 0
        if a.isEmpty || isNull { return .object(DVLCollections.newList(vm)) }
        return a[0]
    case "createListBuilder":
        return .object(DVLCollections.newList(vm))
    case "throwIndexOverflow":
        throw DalvikError.runtime("Index hors limites.")
    case "build":
        guard let first = a.first else { return .object(DVLCollections.newList(vm)) }
        let builderRef = DVLSupport.asRef(first)
        guard builderRef != 0 else { return .object(DVLCollections.newList(vm)) }
        _ = DVLCollections.listState(vm, builderRef)
        return .object(builderRef)
    default:

        break
    }
    guard let receiverValue = a.first else {
        throw DalvikError.methodNotFound("CollectionsKt->\(method)\(signature)")
    }
    let targetRef = DVLSupport.asRef(receiverValue)
    let items = DVLCollections.elements(vm, targetRef)
    let params = Array(a.dropFirst())
    let firstFn = DVLSupport.asRef(params.first ?? .nullObject)
    func call1(_ fn: UInt32, _ value: DVValue) throws -> DVValue {
        try DVLInvoke.callMethod(vm, fn, methods: ["invoke"], args: [value])
    }
    func call2(_ fn: UInt32, _ first: DVValue, _ second: DVValue) throws -> DVValue {
        try DVLInvoke.callMethod(vm, fn, methods: ["invoke"], args: [first, second])
    }
    switch base {
    case "size": return .int32(Int32(items.count))
    case "isEmpty": return .bool(items.isEmpty)
    case "isNotEmpty": return .bool(!items.isEmpty)
    case "isNullOrEmpty":
        return .bool(a.isEmpty || (a[0].kind == DVKind.object && a[0].ref == 0) || items.isEmpty)
    case "first":
        if firstFn != 0 {
            guard let found = try items.first(where: { DVLSupport.truth(vm, try call1(firstFn, $0)) }) else {
                throw DalvikError.runtime("Aucun élément correspondant.")
            }
            return found
        }
        guard let first = items.first else { throw DalvikError.runtime("Collection vide.") }
        return first
    case "firstOrNull":
        if firstFn != 0 {
            for item in items {
                if DVLSupport.truth(vm, try call1(firstFn, item)) { return item }
            }
            return .nullObject
        }
        return items.first ?? .nullObject
    case "last":
        if firstFn != 0 {
            guard let found = try items.reversed().first(where: { DVLSupport.truth(vm, try call1(firstFn, $0)) }) else {
                throw DalvikError.runtime("Aucun élément correspondant.")
            }
            return found
        }
        guard let last = items.last else { throw DalvikError.runtime("Collection vide.") }
        return last
    case "lastOrNull":
        if firstFn != 0 {
            for item in items.reversed() {
                if DVLSupport.truth(vm, try call1(firstFn, item)) { return item }
            }
            return .nullObject
        }
        return items.last ?? .nullObject
    case "find":
        for item in items {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { return item }
        }
        return .nullObject
    case "single", "singleOrNull":
        let matching: [DVValue]
        if firstFn != 0 {
            var result: [DVValue] = []
            for item in items {
                if DVLSupport.truth(vm, try call1(firstFn, item)) { result.append(item) }
            }
            matching = result
        } else {
            matching = items
        }
        if matching.count == 1 { return matching[0] }
        if base == "singleOrNull" { return .nullObject }
        throw DalvikError.runtime(matching.isEmpty ? "Collection vide." : "Plusieurs éléments correspondent.")
    case "any":
        if firstFn == 0 { return .bool(!items.isEmpty) }
        for item in items {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { return .bool(true) }
        }
        return .bool(false)
    case "all":
        for item in items {
            if !DVLSupport.truth(vm, try call1(firstFn, item)) { return .bool(false) }
        }
        return .bool(true)
    case "none":
        if firstFn == 0 { return .bool(items.isEmpty) }
        for item in items {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { return .bool(false) }
        }
        return .bool(true)
    case "count":
        if firstFn == 0 { return .int32(Int32(items.count)) }
        var count = 0
        for item in items {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { count += 1 }
        }
        return .int32(Int32(count))
    case "map", "mapNotNull", "mapIndexed", "mapIndexedNotNull":
        var result: [DVValue] = []
        for (index, item) in items.enumerated() {
            let mapped: DVValue
            if base.hasPrefix("mapIndexed") {
                mapped = try call2(firstFn, .int(index), item)
            } else {
                mapped = try call1(firstFn, item)
            }
            if base.hasSuffix("NotNull"), mapped.kind == DVKind.object, mapped.ref == 0 { continue }
            result.append(mapped)
        }
        return .object(DVLCollections.newList(vm, result))
    case "filter", "filterNot", "filterNotNull", "filterIndexed":
        var result: [DVValue] = []
        for (index, item) in items.enumerated() {
            switch base {
            case "filterNotNull":
                if !(item.kind == DVKind.object && item.ref == 0) { result.append(item) }
            case "filterIndexed":
                if DVLSupport.truth(vm, try DVLInvoke.callMethod(vm, firstFn, methods: ["invoke"], args: [.int(index), item])) { result.append(item) }
            case "filter":
                if DVLSupport.truth(vm, try call1(firstFn, item)) { result.append(item) }
            default:
                if !DVLSupport.truth(vm, try call1(firstFn, item)) { result.append(item) }
            }
        }
        return .object(DVLCollections.newList(vm, result))
    case "flatMap":
        var result: [DVValue] = []
        for item in items {
            let mapped = try call1(firstFn, item)
            let mappedRef = DVLSupport.asRef(mapped)
            if mappedRef != 0 {
                if let sequence: DVLSequenceState = vm.nativeObject(for: mappedRef) {
                    result.append(contentsOf: sequence.items)
                } else {
                    result.append(contentsOf: DVLCollections.elements(vm, mappedRef))
                }
            }
        }
        return .object(DVLCollections.newList(vm, result))
    case "forEach":
        for item in items { _ = try call1(firstFn, item) }
        return .void
    case "forEachIndexed":
        for (index, item) in items.enumerated() { _ = try call2(firstFn, .int(index), item) }
        return .void
    case "onEach":
        for item in items { _ = try call1(firstFn, item) }
        return .object(DVLCollections.newList(vm, items))
    case "reversed":
        return .object(DVLCollections.newList(vm, items.reversed()))
    case "distinct":
        var result: [DVValue] = []
        for item in items where !result.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) { result.append(item) }
        return .object(DVLCollections.newList(vm, result))
    case "distinctBy":
        var keys: [DVValue] = []
        var result: [DVValue] = []
        for item in items {
            let key = try call1(firstFn, item)
            if !keys.contains(where: { DVLSupport.valuesEqual(vm, $0, key) }) {
                keys.append(key)
                result.append(item)
            }
        }
        return .object(DVLCollections.newList(vm, result))
    case "take", "takeLast", "drop", "dropLast":
        let count = max(0, Int(params.first?.intValue ?? 0))
        let result: [DVValue]
        switch base {
        case "take": result = Array(items.prefix(count))
        case "takeLast": result = Array(items.suffix(count))
        case "drop": result = Array(items.dropFirst(count))
        default: result = Array(items.dropLast(count))
        }
        return .object(DVLCollections.newList(vm, result))
    case "sorted":
        var result = items
        DVLCollections.naturalSort(vm, &result)
        return .object(DVLCollections.newList(vm, result))
    case "sortedDescending":
        var result = items
        DVLCollections.naturalSort(vm, &result)
        return .object(DVLCollections.newList(vm, result.reversed()))
    case "sortedBy", "sortedByDescending":
        var keys: [DVValue] = []
        for item in items { keys.append(try call1(firstFn, item)) }
        let descending = base == "sortedByDescending"
        let order = items.indices.sorted { lhs, rhs in
            let comparison = DVLSupport.compareValues(vm, keys[lhs], keys[rhs])
            if comparison == 0 { return lhs < rhs }
            return descending ? comparison > 0 : comparison < 0
        }
        return .object(DVLCollections.newList(vm, order.map { items[$0] }))
    case "sortedWith":
        let result = try dvlSortWithComparator(vm, items, firstFn)
        return .object(DVLCollections.newList(vm, result))
    case "toSet", "toMutableSet":
        return .object(DVLCollections.newSet(vm, items))
    case "toList", "toMutableList":
        return .object(DVLCollections.newList(vm, items))
    case "toTypedArray", "toArray":
        let array = vm.newObjectArray(items.count)
        for (index, item) in items.enumerated() { vm.setArrayValue(array, index, item) }
        return .object(array)
    case "getOrNull", "elementAtOrNull":
        let index = dvlParamInt(params, 0)
        if index >= 0, index < items.count { return items[index] }
        return .nullObject
    case "elementAt":
        let index = dvlParamInt(params, 0)
        guard index >= 0, index < items.count else { throw DalvikError.runtime("Index hors limites.") }
        return items[index]
    case "getOrElse":
        let index = dvlParamInt(params, 0)
        if index >= 0, index < items.count { return items[index] }
        let fallback = DVLSupport.asRef(params.count > 1 ? params[1] : .nullObject)
        if fallback != 0 { return try DVLInvoke.callMethod(vm, fallback, methods: ["invoke"], args: [.int(index)]) }
        throw DalvikError.runtime("Index hors limites.")
    case "indexOf":
        let wanted = params.first ?? .nullObject
        return .int32(Int32(items.firstIndex(where: { DVLSupport.valuesEqual(vm, $0, wanted) }) ?? -1))
    case "lastIndexOf":
        let wanted = params.first ?? .nullObject
        return .int32(Int32(items.lastIndex(where: { DVLSupport.valuesEqual(vm, $0, wanted) }) ?? -1))
    case "indexOfFirst":
        for (index, item) in items.enumerated() {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { return .int32(Int32(index)) }
        }
        return .int32(-1)
    case "indexOfLast":
        for (index, item) in items.enumerated().reversed() {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { return .int32(Int32(index)) }
        }
        return .int32(-1)
    case "contains":
        let wanted = params.first ?? .nullObject
        return .bool(items.contains(where: { DVLSupport.valuesEqual(vm, $0, wanted) }))
    case "associate":
        let mapRef = DVLCollections.newMap(vm)
        for item in items {
            let pair = try call1(firstFn, item)
            if let components = DVLSupport.pair(vm, DVLSupport.asRef(pair)) {
                DVLCollections.setEntry(vm, mapRef, key: components.0, value: components.1)
            }
        }
        return .object(mapRef)
    case "associateBy":
        let valueFn = DVLSupport.asRef(params.count > 1 ? params[1] : .nullObject)
        let mapRef = DVLCollections.newMap(vm)
        for item in items {
            let key = try call1(firstFn, item)
            let value = valueFn != 0 ? try call1(valueFn, item) : item
            DVLCollections.setEntry(vm, mapRef, key: key, value: value)
        }
        return .object(mapRef)
    case "associateWith":
        let mapRef = DVLCollections.newMap(vm)
        for item in items {
            let value = try call1(firstFn, item)
            DVLCollections.setEntry(vm, mapRef, key: item, value: value)
        }
        return .object(mapRef)
    case "groupBy":
        let valueFn = DVLSupport.asRef(params.count > 1 ? params[1] : .nullObject)
        let mapRef = DVLCollections.newMap(vm)
        for item in items {
            let key = try call1(firstFn, item)
            let value = valueFn != 0 ? try call1(valueFn, item) : item
            if let existing = DVLCollections.lookup(vm, mapRef, key: key), DVLSupport.asRef(existing) != 0 {
                let listRef = DVLSupport.asRef(existing)
                let list = DVLCollections.listState(vm, listRef)
                list.items.append(value)
                DVLCollections.syncJvmListBacking(vm, listRef, list.items)
            } else {
                DVLCollections.setEntry(vm, mapRef, key: key, value: .object(DVLCollections.newList(vm, [value])))
            }
        }
        return .object(mapRef)
    case "partition":
        var matching: [DVValue] = []
        var others: [DVValue] = []
        for item in items {
            if DVLSupport.truth(vm, try call1(firstFn, item)) { matching.append(item) } else { others.append(item) }
        }
        let pair = dvlMakePair(vm, .object(DVLCollections.newList(vm, matching)), .object(DVLCollections.newList(vm, others)))
        return .object(pair)
    case "zip":
        guard params.count > 0 else { throw DalvikError.runtime("zip attend une collection.") }
        let otherRef = DVLSupport.asRef(params[0])
        let otherItems = DVLCollections.elements(vm, otherRef)
        let transform = DVLSupport.asRef(params.count > 1 ? params[1] : .nullObject)
        var result: [DVValue] = []
        for index in 0..<min(items.count, otherItems.count) {
            if transform != 0 {
                result.append(try DVLInvoke.callMethod(vm, transform, methods: ["invoke"], args: [items[index], otherItems[index]]))
            } else {
                result.append(.object(dvlMakePair(vm, items[index], otherItems[index])))
            }
        }
        return .object(DVLCollections.newList(vm, result))
    case "fold":
        guard params.count >= 2 else { throw DalvikError.runtime("fold attend une valeur initiale et une fonction.") }
        var accumulator = params[0]
        let operation = DVLSupport.asRef(params[1])
        for item in items { accumulator = try call2(operation, accumulator, item) }
        return accumulator
    case "reduce", "reduceOrNull":
        guard let operation = params.first, operation.kind == DVKind.object, operation.ref != 0 else { throw DalvikError.runtime("reduce attend une fonction.") }
        guard var accumulator = items.first else {
            if base == "reduceOrNull" { return .nullObject }
            throw DalvikError.runtime("Collection vide.")
        }
        for item in items.dropFirst() { accumulator = try call2(operation.ref, accumulator, item) }
        return accumulator
    case "sum":
        var sumLong: Int64 = 0
        var sumDouble: Double = 0
        var isDouble = false
        for item in items {
            if item.kind == DVKind.double || item.kind == DVKind.float { isDouble = true; sumDouble += item.doubleValue }
            else if item.kind == DVKind.object {
                if let raw = vm.fieldValue(DVLSupport.asRef(item), "value") {
                    if raw.kind == DVKind.double || raw.kind == DVKind.float { isDouble = true; sumDouble += raw.doubleValue }
                    else { sumLong += raw.longValue; sumDouble += raw.doubleValue }
                }
            } else { sumLong += item.longValue; sumDouble += item.doubleValue }
        }
        return isDouble ? .double(sumDouble) : (items.contains(where: { $0.kind == DVKind.long || ($0.kind == DVKind.object && (vm.className($0.ref) ?? "").hasSuffix("Long;")) }) ? .long(sumLong) : .int32(Int32(truncatingIfNeeded: sumLong)))
    case "sumOf":
        var sumLong: Int64 = 0
        var sumDouble: Double = 0
        var isDouble = false
        var isLong = false
        for item in items {
            let value = try call1(firstFn, item)
            if value.kind == DVKind.double || value.kind == DVKind.float { isDouble = true; sumDouble += value.doubleValue }
            else if value.kind == DVKind.long { isLong = true; sumLong += value.longValue; sumDouble += value.doubleValue }
            else if value.kind == DVKind.object, let raw = vm.fieldValue(DVLSupport.asRef(value), "value") {
                if raw.kind == DVKind.double || raw.kind == DVKind.float { isDouble = true; sumDouble += raw.doubleValue }
                else { if raw.kind == DVKind.long { isLong = true }; sumLong += raw.longValue; sumDouble += raw.doubleValue }
            } else { sumLong += value.longValue; sumDouble += value.doubleValue }
        }
        if isDouble { return .double(sumDouble) }
        return isLong ? .long(sumLong) : .int32(Int32(truncatingIfNeeded: sumLong))
    case "average":
        guard !items.isEmpty else { return .double(.nan) }
        var total = 0.0
        for item in items {
            if item.kind == DVKind.object, let raw = vm.fieldValue(DVLSupport.asRef(item), "value") { total += raw.doubleValue }
            else { total += item.doubleValue }
        }
        return .double(total / Double(items.count))
    case "maxOrNull", "minOrNull":
        guard let first = items.first else { return .nullObject }
        var best = first
        let findMax = base == "maxOrNull"
        for item in items.dropFirst() {
            let comparison = DVLSupport.compareValues(vm, best, item)
            if findMax ? comparison < 0 : comparison > 0 { best = item }
        }
        return best
    case "maxByOrNull", "minByOrNull", "maxOfOrNull", "minOfOrNull":
        guard !items.isEmpty else { return .nullObject }
        let findMax = base.hasPrefix("max")
        let returnsItem = base.hasSuffix("ByOrNull")
        var bestKey = try call1(firstFn, items[0])
        var bestItem = items[0]
        for item in items.dropFirst() {
            let key = try call1(firstFn, item)
            let comparison = DVLSupport.compareValues(vm, bestKey, key)
            if findMax ? comparison < 0 : comparison > 0 {
                bestKey = key
                bestItem = item
            }
        }
        return returnsItem ? bestItem : bestKey
    case "chunked":
        let size = max(1, dvlParamInt(params, 0))
        let transform = DVLSupport.asRef(params.count > 1 ? params[1] : .nullObject)
        var result: [DVValue] = []
        var index = 0
        while index < items.count {
            let chunk = Array(items[index..<min(index + size, items.count)])
            let chunkRef = DVLCollections.newList(vm, chunk)
            if transform != 0 {
                result.append(try call1(transform, .object(chunkRef)))
            } else {
                result.append(.object(chunkRef))
            }
            index += size
        }
        return .object(DVLCollections.newList(vm, result))
    case "plus":
        var result = items
        if let first = params.first {
            if first.kind == DVKind.object, DVLSupport.asRef(first) != 0, vm.isArray(first.ref) || DVLCollections.isCollectionRef(vm, first.ref) {
                result.append(contentsOf: DVLCollections.elements(vm, first.ref))
            } else {
                result.append(first)
            }
        }
        return .object(DVLCollections.newList(vm, result))
    case "minus":
        if let first = params.first {
            if first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) || DVLCollections.isCollectionRef(vm, first.ref) {
                let removals = DVLCollections.elements(vm, first.ref)
                let result = items.filter { item in !removals.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) }
                return .object(DVLCollections.newList(vm, result))
            }
            return .object(DVLCollections.newList(vm, items.filter { !DVLSupport.valuesEqual(vm, $0, first) }))
        }
        return .object(DVLCollections.newList(vm, items))
    case "ifEmpty":
        if items.isEmpty, firstFn != 0 { return try DVLInvoke.callMethod(vm, firstFn, methods: ["invoke"], args: []) }
        return .object(DVLCollections.newList(vm, items))
    case "asSequence":
        let ref = vm.newObject("Lkotlin/sequences/Sequence;")
        vm.setNativeObject(DVLSequenceState(items: items), for: ref)
        return .object(ref)
    case "addAll":
        guard let first = params.first, first.kind == DVKind.object, first.ref != 0 else { return .bool(false) }
        let state = DVLCollections.listState(vm, targetRef)
        let additions = DVLCollections.elements(vm, first.ref)
        let before = state.items.count
        for item in additions {
            if state.isSet, state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) { continue }
            state.items.append(item)
        }
        if state.items.count != before, !state.isSet {
            DVLCollections.syncJvmListBacking(vm, targetRef, state.items)
        }
        return .bool(state.items.count != before)
    case "collectionSizeOrDefault":
        if let state: DVLListState = vm.nativeObject(for: targetRef) { return .int32(Int32(state.items.count)) }
        if vm.isArray(targetRef) { return .int32(Int32(vm.arrayLength(targetRef))) }
        if vm.nativeObject(for: targetRef, as: DVLMapState.self) != nil {
            return .int32(Int32(DVLCollections.mapEntries(vm, targetRef).count))
        }
        return .int32(Int32(dvlParamInt(params, 0, default: 10)))
    case "flatten":
        var flattened: [DVValue] = []
        for item in items {
            let itemRef = DVLSupport.asRef(item)
            if itemRef != 0 {
                flattened.append(contentsOf: DVLCollections.elements(vm, itemRef))
            } else {
                flattened.append(item)
            }
        }
        return .object(DVLCollections.newList(vm, flattened))
    case "averageOfLong":
        guard !items.isEmpty else { return .double(.nan) }
        var total: Int64 = 0
        for item in items {
            if item.kind == DVKind.object, let raw = vm.fieldValue(DVLSupport.asRef(item), "value") {
                total &+= raw.longValue
            } else {
                total &+= item.longValue
            }
        }
        return .double(Double(total) / Double(items.count))
    case "getIndices":
        return .object(dvlProgressionRef(vm, first: 0, last: Int32(items.count - 1)))
    case "maxOrThrow", "minOrThrow":
        guard let firstItem = items.first else { throw DalvikError.runtime("Collection vide.") }
        var best = firstItem
        let findMax = base == "maxOrThrow"
        for item in items.dropFirst() {
            let comparison = DVLSupport.compareValues(vm, best, item)
            if findMax ? comparison < 0 : comparison > 0 { best = item }
        }
        return best
    case "removeFirstOrNull":
        let state = DVLCollections.listState(vm, targetRef)
        if state.items.isEmpty { return .nullObject }
        let removed = state.items.removeFirst()
        if !state.isSet { DVLCollections.syncJvmListBacking(vm, targetRef, state.items) }
        return removed
    case "removeLastOrNull":
        let state = DVLCollections.listState(vm, targetRef)
        if state.items.isEmpty { return .nullObject }
        let removed = state.items.removeLast()
        if !state.isSet { DVLCollections.syncJvmListBacking(vm, targetRef, state.items) }
        return removed
    case "removeAt":
        let state = DVLCollections.listState(vm, targetRef)
        let index = dvlParamInt(params, 0)
        guard index >= 0, index < state.items.count else { throw DalvikError.runtime("Index hors limites.") }
        let removed = state.items.remove(at: index)
        if !state.isSet { DVLCollections.syncJvmListBacking(vm, targetRef, state.items) }
        return removed
    default:
        throw DalvikError.methodNotFound("CollectionsKt->\(method)\(signature)")
    }
}

// MARK: - SetsKt

private func dvlHandleSetsKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "emptySet":
        return .object(DVLCollections.newSet(vm))
    case "setOf", "mutableSetOf", "hashSetOf", "linkedSetOf", "setOfNotNull":
        guard let first = a.first else { return .object(DVLCollections.newSet(vm)) }
        if first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) || DVLCollections.isCollectionRef(vm, first.ref) {
            return .object(DVLCollections.newSet(vm, DVLCollections.elements(vm, first.ref)))
        }
        if first.kind == DVKind.object && first.ref == 0 { return .object(DVLCollections.newSet(vm)) }
        return .object(DVLCollections.newSet(vm, [first]))
    default:
        throw DalvikError.methodNotFound("SetsKt->\(method)\(signature)")
    }
}

// MARK: - ArraysKt

private func dvlHandleArraysKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    switch base {
    case "joinToString":
        return try dvlJoinWithMask(vm, method, args)
    case "contentToString":
        let a = DVLSupport.stripDefaultTail(method, args)
        guard let first = a.first else { return .object(vm.newString("")) }
        let items = DVLCollections.elements(vm, DVLSupport.asRef(first))
        return .object(vm.newString("[" + items.map { DVLSupport.describe(vm, $0) }.joined(separator: ", ") + "]"))
    case "contentEquals", "contentDeepEquals":
        let a = DVLSupport.stripDefaultTail(method, args)
        guard a.count >= 2 else { return .bool(false) }
        return .bool(DVLSupport.valuesEqual(vm, a[0], a[1]))
    case "toList", "toMutableList", "toSet", "filter", "filterNot", "map", "mapNotNull", "forEach", "forEachIndexed", "sorted", "sortedBy", "first", "firstOrNull", "last", "lastOrNull", "any", "all", "none", "count", "find", "indexOfFirst", "indexOfLast", "distinct", "take", "drop", "flatMap", "associate", "associateBy", "groupBy", "partition", "sumOf", "maxOrNull", "minOrNull", "maxByOrNull", "minByOrNull", "zip", "fold", "reduce", "reversed", "contains", "getOrNull", "elementAt", "elementAtOrNull", "isEmpty", "isNotEmpty":
        return try dvlHandleCollectionsKt(vm, classDesc, method, signature, args)
    case "plus":
        let a = DVLSupport.stripDefaultTail(method, args)
        guard a.count >= 2 else { throw DalvikError.runtime("plus attend un tableau.") }
        let left = DVLCollections.elements(vm, DVLSupport.asRef(a[0]))
        let right = DVLCollections.elements(vm, DVLSupport.asRef(a[1]))
        let array = vm.newObjectArray(left.count + right.count)
        for (index, item) in (left + right).enumerated() { vm.setArrayValue(array, index, item) }
        return .object(array)
    case "copyInto":
        let a = DVLSupport.stripDefaultTail(method, args)
        guard a.count >= 2 else { throw DalvikError.runtime("copyInto attend deux tableaux.") }
        let sourceRef = DVLSupport.asRef(a[0])
        let destinationRef = DVLSupport.asRef(a[1])
        guard sourceRef != 0, destinationRef != 0 else { throw DalvikError.runtime("Tableau absent pour copyInto.") }
        let destinationOffset = a.count > 2 ? max(0, Int(a[2].intValue)) : 0
        let sourceLength = vm.arrayLength(sourceRef)
        let destinationLength = vm.arrayLength(destinationRef)
        let startIndex = a.count > 3 ? max(0, Int(a[3].intValue)) : 0
        let endIndex = a.count > 4 ? min(sourceLength, Int(a[4].intValue)) : sourceLength
        let length = max(0, min(endIndex - startIndex, destinationLength - destinationOffset))
        for offset in 0..<max(0, length) {
            if let value = vm.arrayValue(sourceRef, startIndex + offset) {
                vm.setArrayValue(destinationRef, destinationOffset + offset, value)
            }
        }
        return .object(destinationRef)
    case "copyOfRange":
        let a = DVLSupport.stripDefaultTail(method, args)
        guard let first = a.first else { throw DalvikError.runtime("copyOfRange attend un tableau.") }
        let sourceRef = DVLSupport.asRef(first)
        guard sourceRef != 0 else { throw DalvikError.runtime("Tableau absent pour copyOfRange.") }
        let sourceLength = vm.arrayLength(sourceRef)
        let from = a.count > 1 ? max(0, Int(a[1].intValue)) : 0
        let to = a.count > 2 ? min(sourceLength, Int(a[2].intValue)) : sourceLength
        let count = max(0, to - from)
        let classDesc = vm.className(sourceRef) ?? "[Ljava/lang/Object;"
        let output: UInt32
        if classDesc == "[B" {
            var data = Data(count: count)
            for offset in 0..<count where from + offset < sourceLength {
                if let value = vm.arrayValue(sourceRef, from + offset) {
                    data[offset] = UInt8(truncatingIfNeeded: value.intValue)
                }
            }
            output = vm.newByteArray(from: data)
        } else {
            output = vm.newObjectArray(count)
            for offset in 0..<count where from + offset < sourceLength {
                if let value = vm.arrayValue(sourceRef, from + offset) {
                    vm.setArrayValue(output, offset, value)
                }
            }
        }
        return .object(output)
    default:
        throw DalvikError.methodNotFound("ArraysKt->\(method)\(signature)")
    }
}

// MARK: - MapsKt

private func dvlHandleMapsKt(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "emptyMap":
        return .object(DVLCollections.newMap(vm))
    case "createMapBuilder":
        return .object(DVLCollections.newMap(vm))
    case "mapCapacity":
        return .int32(args.first?.intValue ?? 0)
    case "build":
        guard let first = a.first, first.kind == DVKind.object, first.ref != 0 else { return .object(DVLCollections.newMap(vm)) }
        _ = DVLCollections.mapState(vm, first.ref)
        return first
    case "mapOf", "mutableMapOf", "hashMapOf", "linkedMapOf":
        let mapRef = DVLCollections.newMap(vm)
        guard let first = a.first else { return .object(mapRef) }
        if first.kind == DVKind.object, vm.isArray(first.ref) {
            for entry in DVLCollections.elements(vm, first.ref) {
                if let pair = DVLSupport.pair(vm, DVLSupport.asRef(entry)) {
                    DVLCollections.setEntry(vm, mapRef, key: pair.0, value: pair.1)
                }
            }
        } else if a.count >= 2 {
            DVLCollections.setEntry(vm, mapRef, key: a[0], value: a[1])
        }
        return .object(mapRef)
    case "toMap", "toMutableMap", "toSortedMap":
        guard let first = a.first else { return .object(DVLCollections.newMap(vm)) }
        let sourceRef = DVLSupport.asRef(first)
        if vm.nativeObject(for: sourceRef, as: DVLMapState.self) != nil {
            let copy = DVLCollections.newMap(vm)
            DVLCollections.attachEntries(vm, copy, entries: DVLCollections.mapEntries(vm, sourceRef))
            return .object(copy)
        }
        let mapRef = DVLCollections.newMap(vm)
        for entry in DVLCollections.elements(vm, sourceRef) {
            if let pair = DVLSupport.pair(vm, DVLSupport.asRef(entry)) {
                DVLCollections.setEntry(vm, mapRef, key: pair.0, value: pair.1)
            }
        }
        return .object(mapRef)
    case "getOrElse", "getValue", "getOrNull":
        guard let first = a.first else { return .nullObject }
        let mapRef = DVLSupport.asRef(first)
        let key = a.count > 1 ? a[1] : .nullObject
        if let value = DVLCollections.lookup(vm, mapRef, key: key) { return value }
        if base == "getOrElse", a.count > 2 {
            let fallback = DVLSupport.asRef(a[2])
            if fallback != 0 { return try DVLInvoke.callMethod(vm, fallback, methods: ["invoke"], args: []) }
            return a[2]
        }
        if base == "getOrNull" { return .nullObject }
        throw DalvikError.runtime("Clé absente de la table.")
    case "mapValues", "mapKeys":
        guard let first = a.first, a.count > 1 else { return a.first ?? .nullObject }
        let sourceRef = DVLSupport.asRef(first)
        let transform = DVLSupport.asRef(a[1])
        let result = DVLCollections.newMap(vm)
        for entry in DVLCollections.mapEntries(vm, sourceRef) {
            if base == "mapValues" {
                let entryRef = DVLCollections.newEntry(vm, key: entry.key, value: entry.value)
                let value = try DVLInvoke.callMethod(vm, transform, methods: ["invoke"], args: [.object(entryRef)])
                DVLCollections.setEntry(vm, result, key: entry.key, value: value)
            } else {
                let key = try DVLInvoke.callMethod(vm, transform, methods: ["invoke"], args: [.object(DVLCollections.newEntry(vm, key: entry.key, value: entry.value))])
                DVLCollections.setEntry(vm, result, key: key, value: entry.value)
            }
        }
        return .object(result)
    case "filterKeys", "filterValues":
        guard let first = a.first, a.count > 1 else { return a.first ?? .nullObject }
        let sourceRef = DVLSupport.asRef(first)
        let predicate = DVLSupport.asRef(a[1])
        let result = DVLCollections.newMap(vm)
        for entry in DVLCollections.mapEntries(vm, sourceRef) {
            let subject = base == "filterKeys" ? entry.key : entry.value
            let keep = try DVLInvoke.callMethod(vm, predicate, methods: ["invoke"], args: [subject])
            if DVLSupport.truth(vm, keep) { DVLCollections.setEntry(vm, result, key: entry.key, value: entry.value) }
        }
        return .object(result)
    case "plus":
        guard let first = a.first else { return .nullObject }
        let result = DVLCollections.newMap(vm)
        DVLCollections.attachEntries(vm, result, entries: DVLCollections.mapEntries(vm, DVLSupport.asRef(first)))
        if a.count > 1 {
            let second = a[1]
            if let pair = DVLSupport.pair(vm, DVLSupport.asRef(second)) {
                DVLCollections.setEntry(vm, result, key: pair.0, value: pair.1)
            } else if DVLSupport.asRef(second) != 0 {
                for entry in DVLCollections.mapEntries(vm, DVLSupport.asRef(second)) {
                    DVLCollections.setEntry(vm, result, key: entry.key, value: entry.value)
                }
            }
        }
        return .object(result)
    case "minus":
        guard let first = a.first else { return .nullObject }
        let result = DVLCollections.newMap(vm)
        DVLCollections.attachEntries(vm, result, entries: DVLCollections.mapEntries(vm, DVLSupport.asRef(first)))
        guard a.count > 1 else { return .object(result) }
        let key = a[1]
        let state = DVLCollections.mapState(vm, result)
        if DVLSupport.asRef(key) != 0, DVLCollections.isCollectionRef(vm, DVLSupport.asRef(key)) {
            let removals = DVLCollections.elements(vm, DVLSupport.asRef(key))
            state.entries.removeAll { entry in removals.contains(where: { DVLSupport.valuesEqual(vm, $0, entry.key) }) }
        } else {
            state.entries.removeAll { DVLSupport.valuesEqual(vm, $0.key, key) }
        }
        return .object(result)
    default:
        throw DalvikError.methodNotFound("MapsKt->\(method)\(signature)")
    }
}
