import Foundation

// MARK: - Shared helpers for the language shims

enum DVLSupport {
    static func string(_ vm: DalvikVM, _ value: DVValue) -> String? {
        guard value.kind == DVKind.object, value.ref != 0 else { return nil }
        return vm.string(value.ref)
    }

    static func stringArg(_ vm: DalvikVM, _ args: [DVValue], _ index: Int, defaultValue: String? = nil) -> String? {
        guard index < args.count else { return defaultValue }
        let value = args[index]
        if value.kind == DVKind.object && value.ref == 0 { return defaultValue }
        if let text = string(vm, value) { return text }
        return defaultValue
    }

    static func requiredString(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) throws -> String {
        guard let text = stringArg(vm, args, index) else {
            throw DalvikError.runtime("Argument texte manquant.")
        }
        return text
    }

    static func int(_ args: [DVValue], _ index: Int, default defaultValue: Int32 = 0) -> Int32 {
        guard index < args.count else { return defaultValue }
        return args[index].intValue
    }

    static func long(_ args: [DVValue], _ index: Int, default defaultValue: Int64 = 0) -> Int64 {
        guard index < args.count else { return defaultValue }
        return args[index].longValue
    }

    static func bool(_ args: [DVValue], _ index: Int, default defaultValue: Bool = false) -> Bool {
        guard index < args.count else { return defaultValue }
        return args[index].boolValue
    }

    static func ref(_ args: [DVValue], _ index: Int) -> UInt32 {
        guard index < args.count else { return 0 }
        let value = args[index]
        return value.kind == DVKind.object ? value.ref : 0
    }

    static func asRef(_ value: DVValue) -> UInt32 {
        value.kind == DVKind.object ? value.ref : 0
    }

    static func resultString(_ vm: DalvikVM, _ text: String?) -> DVValue {
        guard let text else { return .nullObject }
        return .object(vm.newString(text))
    }

    static func resultBool(_ value: Bool) -> DVValue { .bool(value) }
    static func resultInt(_ value: Int) -> DVValue { .int32(Int32(truncatingIfNeeded: value)) }
    static func resultLong(_ value: Int64) -> DVValue { .long(value) }
    static func resultFloat(_ value: Float) -> DVValue { .float(value) }
    static func resultDouble(_ value: Double) -> DVValue { .double(value) }

    static func boxInt(_ vm: DalvikVM, _ value: Int32) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Integer;")
        vm.setFieldInt(ref, "value", value)
        return ref
    }

    static func boxLong(_ vm: DalvikVM, _ value: Int64) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Long;")
        vm.setFieldLong(ref, "value", value)
        return ref
    }

    static func boxFloat(_ vm: DalvikVM, _ value: Float) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Float;")
        vm.setFieldFloat(ref, "value", value)
        return ref
    }

    static func boxDouble(_ vm: DalvikVM, _ value: Double) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Double;")
        vm.setFieldDouble(ref, "value", value)
        return ref
    }

    static func boxBool(_ vm: DalvikVM, _ value: Bool) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Boolean;")
        vm.setFieldBool(ref, "value", value)
        return ref
    }

    static func boxShort(_ vm: DalvikVM, _ value: Int32) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Short;")
        vm.setFieldInt(ref, "value", value)
        return ref
    }

    static func boxByte(_ vm: DalvikVM, _ value: Int32) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Byte;")
        vm.setFieldInt(ref, "value", value)
        return ref
    }

    static func boxChar(_ vm: DalvikVM, _ value: Int32) -> UInt32 {
        let ref = vm.newObject("Ljava/lang/Character;")
        vm.setFieldInt(ref, "value", value)
        return ref
    }

    static func box(_ vm: DalvikVM, _ value: DVValue) -> DVValue {
        if value.kind == DVKind.object { return value }
        switch value.kind {
        case DVKind.long: return .object(boxLong(vm, value.longValue))
        case DVKind.float: return .object(boxFloat(vm, value.floatValue))
        case DVKind.double: return .object(boxDouble(vm, value.doubleValue))
        case DVKind.boolean: return .object(boxBool(vm, value.boolValue))
        default: return .object(boxInt(vm, value.intValue))
        }
    }

    static func isBoxedClass(_ descriptor: String) -> Bool {
        descriptor.hasSuffix("/Integer;") || descriptor.hasSuffix("/Long;") || descriptor.hasSuffix("/Short;")
            || descriptor.hasSuffix("/Byte;") || descriptor.hasSuffix("/Double;") || descriptor.hasSuffix("/Float;")
            || descriptor.hasSuffix("/Boolean;") || descriptor.hasSuffix("/Character;") || descriptor.hasSuffix("/Number;")
    }

    static func unboxInt(_ vm: DalvikVM, _ ref: UInt32) -> Int32 {
        guard ref != 0 else { return 0 }
        if let value = vm.fieldValue(ref, "value") {
            if value.kind == DVKind.object, value.ref != 0, vm.isString(value.ref), let text = vm.string(value.ref) {
                return Int32(text) ?? 0
            }
            return value.intValue
        }
        if let text = vm.string(ref) { return Int32(text) ?? 0 }
        return 0
    }

    static func unboxLong(_ vm: DalvikVM, _ ref: UInt32) -> Int64 {
        guard ref != 0 else { return 0 }
        if let value = vm.fieldValue(ref, "value") {
            if value.kind == DVKind.object, value.ref != 0, vm.isString(value.ref), let text = vm.string(value.ref) {
                return Int64(text) ?? 0
            }
            return value.longValue
        }
        if let text = vm.string(ref) { return Int64(text) ?? 0 }
        return 0
    }

    static func unboxFloat(_ vm: DalvikVM, _ ref: UInt32) -> Float {
        guard ref != 0 else { return 0 }
        if let value = vm.fieldValue(ref, "value") {
            if value.kind == DVKind.object, value.ref != 0, vm.isString(value.ref), let text = vm.string(value.ref) {
                return Float(text) ?? 0
            }
            return value.floatValue
        }
        if let text = vm.string(ref) { return Float(text) ?? 0 }
        return 0
    }

    static func unboxDouble(_ vm: DalvikVM, _ ref: UInt32) -> Double {
        guard ref != 0 else { return 0 }
        if let value = vm.fieldValue(ref, "value") {
            if value.kind == DVKind.object, value.ref != 0, vm.isString(value.ref), let text = vm.string(value.ref) {
                return Double(text) ?? 0
            }
            return value.doubleValue
        }
        if let text = vm.string(ref) { return Double(text) ?? 0 }
        return 0
    }

    static func unboxBool(_ vm: DalvikVM, _ ref: UInt32) -> Bool {
        guard ref != 0 else { return false }
        if let value = vm.fieldValue(ref, "value") { return value.boolValue }
        if let text = vm.string(ref) { return text.lowercased() == "true" }
        return false
    }

    static func truth(_ vm: DalvikVM, _ value: DVValue) -> Bool {
        if value.kind == DVKind.object {
            guard value.ref != 0 else { return false }
            let descriptor = vm.className(value.ref) ?? ""
            if descriptor.hasSuffix("Boolean;") { return unboxBool(vm, value.ref) }
            return true
        }
        return value.boolValue
    }

    static func javaStringHash(_ text: String) -> Int32 {
        var hash: Int32 = 0
        for unit in text.utf16 {
            hash = 31 &* hash &+ Int32(unit)
        }
        return hash
    }

    static func describe(_ vm: DalvikVM, _ value: DVValue) -> String {
        switch value.kind {
        case DVKind.void: return "void"
        case DVKind.int, DVKind.byte, DVKind.short: return String(value.i)
        case DVKind.char: return dvlCharScalar(value.i)
        case DVKind.boolean: return value.i != 0 ? "true" : "false"
        case DVKind.long: return String(value.j)
        case DVKind.float: return String(value.f)
        case DVKind.double: return String(value.d)
        default: break
        }
        let ref = value.ref
        guard ref != 0 else { return "null" }
        if let text = vm.string(ref) { return text }
        if let builder: DVLStringBuilderState = vm.nativeObject(for: ref) { return builder.text }
        if let list: DVLListState = vm.nativeObject(for: ref) {
            return "[" + list.items.map { describe(vm, $0) }.joined(separator: ", ") + "]"
        }
        if let map: DVLMapState = vm.nativeObject(for: ref) {
            return "{" + map.entries.map { "\(describe(vm, $0.key))=\(describe(vm, $0.value))" }.joined(separator: ", ") + "}"
        }
        if let entry: DVLMapEntryState = vm.nativeObject(for: ref) {
            return "\(describe(vm, entry.key))=\(describe(vm, entry.value))"
        }
        let descriptor = vm.className(ref) ?? ""
        if isBoxedClass(descriptor) {
            if let raw = vm.fieldValue(ref, "value") { return describe(vm, raw) }
            return "0"
        }
        if vm.isArray(ref) {
            let count = vm.arrayLength(ref)
            var parts: [String] = []
            for index in 0..<count {
                if let element = vm.arrayValue(ref, index) { parts.append(describe(vm, element)) }
            }
            return "[" + parts.joined(separator: ", ") + "]"
        }
        if let message = vm.fieldString(ref, "message") { return message }
        if let message = vm.fieldString(ref, "detailMessage") { return message }
        if let name = vm.fieldString(ref, "name") { return name }
        if let title = vm.fieldString(ref, "title") { return title }
        if let url = vm.fieldString(ref, "url") { return url }
        if let pattern = vm.fieldString(ref, "pattern") { return pattern }
        if let text = vm.fieldString(ref, "value") { return text }
        return descriptor.isEmpty ? "<objet>" : descriptor
    }

    static func valuesEqual(_ vm: DalvikVM, _ lhs: DVValue, _ rhs: DVValue) -> Bool {
        if lhs.kind == DVKind.object || rhs.kind == DVKind.object {
            if lhs.kind == DVKind.object && rhs.kind == DVKind.object {
                if lhs.ref == rhs.ref { return true }
                if lhs.ref == 0 || rhs.ref == 0 { return false }
                if let left = vm.string(lhs.ref), let right = vm.string(rhs.ref) { return left == right }
                let leftClass = vm.className(lhs.ref) ?? ""
                let rightClass = vm.className(rhs.ref) ?? ""
                if isBoxedClass(leftClass), leftClass == rightClass {
                    if leftClass.hasSuffix("Boolean;") { return unboxBool(vm, lhs.ref) == unboxBool(vm, rhs.ref) }
                    if leftClass.hasSuffix("Long;") { return unboxLong(vm, lhs.ref) == unboxLong(vm, rhs.ref) }
                    if leftClass.hasSuffix("Double;") || leftClass.hasSuffix("Float;") {
                        return unboxDouble(vm, lhs.ref) == unboxDouble(vm, rhs.ref)
                    }
                    return unboxInt(vm, lhs.ref) == unboxInt(vm, rhs.ref)
                }
                if let leftPair = pair(vm, lhs.ref), let rightPair = pair(vm, rhs.ref) {
                    return valuesEqual(vm, leftPair.0, rightPair.0) && valuesEqual(vm, leftPair.1, rightPair.1)
                }
                return false
            }
            let objectValue = lhs.kind == DVKind.object ? lhs : rhs
            let primitive = lhs.kind == DVKind.object ? rhs : lhs
            if let text = vm.string(objectValue.ref) {
                return text == describe(vm, primitive) || text.lowercased() == describe(vm, primitive).lowercased() && primitive.kind == DVKind.boolean
            }
            if let boxed = vm.fieldValue(objectValue.ref, "value") {
                return numericEqual(boxed, primitive)
            }
            return false
        }
        return numericEqual(lhs, rhs)
    }

    static func numericEqual(_ lhs: DVValue, _ rhs: DVValue) -> Bool {
        let leftIsInteger = lhs.kind == DVKind.int || lhs.kind == DVKind.long || lhs.kind == DVKind.byte || lhs.kind == DVKind.short || lhs.kind == DVKind.char
        let rightIsInteger = rhs.kind == DVKind.int || rhs.kind == DVKind.long || rhs.kind == DVKind.byte || rhs.kind == DVKind.short || rhs.kind == DVKind.char
        if lhs.kind == DVKind.boolean || rhs.kind == DVKind.boolean { return lhs.boolValue == rhs.boolValue }
        if leftIsInteger && rightIsInteger {
            let leftLong = lhs.longValue
            let rightLong = rhs.longValue
            if lhs.kind == DVKind.int && rhs.kind == DVKind.int { return lhs.i == rhs.i }
            return leftLong == rightLong
        }
        return lhs.doubleValue == rhs.doubleValue
    }

    static func compareValues(_ vm: DalvikVM, _ lhs: DVValue, _ rhs: DVValue) -> Int {
        if let left = string(vm, lhs), let right = string(vm, rhs) {
            if left == right { return 0 }
            return left < right ? -1 : 1
        }
        if lhs.kind == DVKind.object, lhs.ref != 0, let value = vm.fieldValue(lhs.ref, "value") {
            return compareValues(vm, value, rhs)
        }
        if rhs.kind == DVKind.object, rhs.ref != 0, let value = vm.fieldValue(rhs.ref, "value") {
            return compareValues(vm, lhs, value)
        }
        if lhs.kind == DVKind.boolean || rhs.kind == DVKind.boolean {
            return lhs.boolValue == rhs.boolValue ? 0 : (lhs.boolValue ? 1 : -1)
        }
        let left = lhs.doubleValue
        let right = rhs.doubleValue
        if left == right { return 0 }
        return left < right ? -1 : 1
    }

    static func pair(_ vm: DalvikVM, _ ref: UInt32) -> (DVValue, DVValue)? {
        guard ref != 0 else { return nil }
        let descriptor = vm.className(ref) ?? ""
        guard descriptor == "Lkotlin/Pair;" else { return nil }
        let first = vm.fieldValue(ref, "first") ?? .nullObject
        let second = vm.fieldValue(ref, "second") ?? .nullObject
        return (first, second)
    }

    static func stripDefaultTail(_ method: String, _ args: [DVValue]) -> [DVValue] {
        if method.hasSuffix("$default"), args.count >= 2 {
            return Array(args.dropLast(2))
        }
        return args
    }

    static func baseMethodName(_ method: String) -> String {
        method.hasSuffix("$default") ? String(method.dropLast(8)) : method
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func substring(_ text: String, start: Int, end: Int? = nil) throws -> String {
        let units = Array(text.utf16)
        let startIndex = max(0, start)
        let endIndex = min(units.count, end ?? units.count)
        guard startIndex <= endIndex, start >= 0 else {
            throw DalvikError.runtime("Index de sous-chaîne invalide.")
        }
        return String(decoding: units[startIndex..<endIndex], as: UTF16.self)
    }

    static func asciiLower(_ text: String) -> String { text.lowercased() }
    static func asciiUpper(_ text: String) -> String { text.uppercased() }

    static func utf16Units(_ text: String) -> [UInt16] { Array(text.utf16) }

    static func stringFromUnits(_ units: ArraySlice<UInt16>) -> String {
        String(decoding: units, as: UTF16.self)
    }
}

// MARK: - Native state types

final class DVLStringBuilderState: @unchecked Sendable {
    var text: String
    init(_ text: String = "") { self.text = text }
}

// MARK: - Installation

func installLanguageShims(registry: DalvikShimRegistry) {
    installCoreJavaShims(registry: registry)
    installMiscJavaShims(registry: registry)
    installCollectionShims(registry: registry)
    installKotlinShims(registry: registry)
    installJsoupShims(registry: registry)
    registry.registerFallback(dvlCoreLanguageFallback)
}

// MARK: - Core Java shims

func installCoreJavaShims(registry: DalvikShimRegistry) {
    let coreClasses = [
        "Ljava/lang/String;", "Ljava/lang/StringBuilder;", "Ljava/lang/StringBuffer;", "Ljava/lang/CharSequence;",
        "Ljava/lang/Integer;", "Ljava/lang/Long;", "Ljava/lang/Short;", "Ljava/lang/Byte;",
        "Ljava/lang/Double;", "Ljava/lang/Float;", "Ljava/lang/Boolean;", "Ljava/lang/Character;", "Ljava/lang/Number;",
        "Ljava/lang/Math;", "Ljava/lang/StrictMath;", "Ljava/lang/System;", "Ljava/lang/Objects;", "Ljava/util/Objects;",
        "Ljava/util/Arrays;", "Ljava/lang/Class;", "Ljava/lang/Enum;", "Ljava/lang/Object;",
        "Ljava/lang/Thread;", "Ljava/lang/Iterable;", "Ljava/lang/Comparable;", "Ljava/lang/Runnable;",
        "Ljava/io/PrintStream;", "Ljava/io/Serializable;",
        "Ljava/lang/Throwable;", "Ljava/lang/Exception;", "Ljava/lang/RuntimeException;", "Ljava/lang/Error;",
        "Ljava/lang/IllegalArgumentException;", "Ljava/lang/IllegalStateException;", "Ljava/lang/NullPointerException;",
        "Ljava/lang/UnsupportedOperationException;", "Ljava/lang/NumberFormatException;", "Ljava/lang/IndexOutOfBoundsException;",
        "Ljava/lang/ArrayIndexOutOfBoundsException;", "Ljava/lang/ClassCastException;", "Ljava/lang/ArithmeticException;",
        "Ljava/lang/AssertionError;", "Ljava/io/IOException;", "Ljava/lang/InterruptedException;",
        "Ljava/lang/SecurityException;", "Ljava/lang/NoSuchElementException;", "Ljava/util/NoSuchElementException;",
        "Lkotlin/NotImplementedError;", "Lkotlin/NoWhenBranchMatchedException;"
    ]
    registry.register(classes: coreClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCore(vm, classDesc, method, signature, receiver, args)
    }
}

private func dvlHandleCore(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if classDesc == "Ljava/lang/String;" {
        return try dvlHandleString(vm, method, signature, receiver, args)
    }
    if classDesc == "Ljava/lang/StringBuilder;" || classDesc == "Ljava/lang/StringBuffer;" {
        return try dvlHandleStringBuilder(vm, method, signature, receiver, args)
    }
    if classDesc.hasSuffix("Exception;") || classDesc.hasSuffix("Error;") || classDesc.hasSuffix("Throwable;") || classDesc == "Lkotlin/NotImplementedError;" {
        return try dvlHandleThrowable(vm, classDesc, method, receiver, args)
    }
    if classDesc == "Ljava/lang/Math;" || classDesc == "Ljava/lang/StrictMath;" {
        return try dvlHandleMath(method, args)
    }
    if classDesc == "Ljava/lang/System;" {
        return try dvlHandleSystem(vm, method, receiver, args)
    }
    if classDesc == "Ljava/lang/Objects;" || classDesc == "Ljava/util/Objects;" {
        return try dvlHandleObjects(vm, method, args)
    }
    if classDesc == "Ljava/util/Arrays;" {
        return try dvlHandleArrays(vm, method, signature, args)
    }
    if classDesc == "Ljava/io/PrintStream;" {
        return try dvlHandlePrintStream(method, args)
    }
    if classDesc == "Ljava/lang/Thread;" {
        return try dvlHandleThread(vm, method, receiver, args)
    }
    if classDesc == "Ljava/lang/Class;" {
        return try dvlHandleClass(vm, method, receiver, args)
    }
    if classDesc == "Ljava/lang/Enum;" {
        return try dvlHandleEnum(vm, classDesc, method, receiver, args)
    }
    if classDesc == "Ljava/lang/Object;" || classDesc == "Ljava/lang/Iterable;" || classDesc == "Ljava/lang/Comparable;" || classDesc == "Ljava/lang/Runnable;" || classDesc == "Ljava/lang/CharSequence;" || classDesc == "Ljava/io/Serializable;" || classDesc == "Ljava/lang/Number;" {
        return try dvlHandleObjectMethods(vm, method, signature, receiver, args)
    }
    if dvlIsWrapperClass(classDesc) {
        return try dvlHandleWrapper(vm, classDesc, method, signature, receiver, args)
    }
    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

private func dvlIsWrapperClass(_ classDesc: String) -> Bool {
    ["Integer", "Long", "Short", "Byte", "Double", "Float", "Boolean", "Character"].contains { classDesc == "Ljava/lang/\($0);" }
}

// MARK: - Object

func dvlHandleObjectMethods(_ vm: DalvikVM, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        return .void
    case "toString":
        if receiver != 0 { return .object(vm.newString(DVLSupport.describe(vm, .object(receiver)))) }
        return .object(vm.newString(try DVLSupport.requiredString(vm, args, 0)))
    case "equals":
        if receiver == 0, args.count >= 2 { return .bool(DVLSupport.valuesEqual(vm, args[0], args[1])) }
        guard receiver != 0 else { return .bool(false) }
        return .bool(DVLSupport.valuesEqual(vm, .object(receiver), args.first ?? .nullObject))
    case "hashCode":
        if receiver != 0 {
            if let text = vm.string(receiver) { return .int32(DVLSupport.javaStringHash(text)) }
            return .int32(Int32(truncatingIfNeeded: receiver))
        }
        return .int32(args.first?.intValue ?? 0)
    case "getClass":
        let ref = vm.newObject("Ljava/lang/Class;")
        let name = vm.className(receiver) ?? "Ljava/lang/Object;"
        vm.setFieldString(ref, "name", name)
        return .object(ref)
    case "notify", "notifyAll", "wait":
        return .void
    default:
        throw DalvikError.methodNotFound("Object->\(method)\(signature)")
    }
}

// MARK: - String

private func dvlCharScalar(_ code: Int32) -> String {
    guard let scalar = UnicodeScalar(UInt32(clamping: code)) else { return "" }
    return String(Character(scalar))
}

private func dvlHandleString(_ vm: DalvikVM, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if receiver == 0 {
        return try dvlHandleStaticString(vm, method, signature, args)
    }
    let text = vm.string(receiver) ?? ""
    let units = Array(text.utf16)
    switch method {
    case "length":
        return .int32(Int32(units.count))
    case "isEmpty":
        return .bool(text.isEmpty)
    case "isBlank":
        return .bool(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    case "charAt":
        let index = Int(DVLSupport.int(args, 0))
        guard index >= 0, index < units.count else { throw DalvikError.runtime("Index de caractère invalide.") }
        return .int32(Int32(units[index]))
    case "substring":
        let start = Int(DVLSupport.int(args, 0))
        let end = args.count > 1 ? Int(DVLSupport.int(args, 1)) : nil
        return .object(vm.newString(try DVLSupport.substring(text, start: start, end: end)))
    case "subSequence":
        let start = Int(DVLSupport.int(args, 0))
        let end = Int(DVLSupport.int(args, 1))
        return .object(vm.newString(try DVLSupport.substring(text, start: start, end: end)))
    case "indexOf", "lastIndexOf":
        let forward = method == "indexOf"
        let needleValue: String
        let first = args.first ?? .int32(0)
        if let value = DVLSupport.string(vm, first) {
            needleValue = value
        } else {
            needleValue = dvlCharScalar(first.intValue)
        }
        let fromIndex = args.count > 1 ? Int(DVLSupport.int(args, 1)) : (forward ? 0 : max(0, units.count - 1))
        if needleValue.isEmpty { return .int32(Int32(forward ? min(max(0, fromIndex), units.count) : min(max(0, fromIndex), units.count))) }
        let haystack = String(decoding: units, as: UTF16.self)
        if forward {
            let start = max(0, min(fromIndex, units.count))
            let slice = String(decoding: units[start...], as: UTF16.self)
            guard let range = slice.range(of: needleValue) else { return .int32(-1) }
            let offset = slice.utf16.distance(from: slice.utf16.startIndex, to: range.lowerBound)
            return .int32(Int32(start + offset))
        }
        let limit = max(-1, min(fromIndex, units.count - 1))
        guard limit >= 0 else { return .int32(-1) }
        let slice = String(decoding: units[0...limit], as: UTF16.self)
        guard let range = slice.range(of: needleValue, options: .backwards) else { return .int32(-1) }
        let offset = slice.utf16.distance(from: slice.utf16.startIndex, to: range.lowerBound)
        _ = haystack
        return .int32(Int32(offset))
    case "contains":
        let needle = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .bool(text.contains(needle))
    case "startsWith":
        let prefix = DVLSupport.stringArg(vm, args, 0) ?? ""
        if args.count > 1 {
            let offset = Int(DVLSupport.int(args, 1))
            guard offset >= 0, offset <= units.count else { return .bool(false) }
            let slice = String(decoding: units[offset...], as: UTF16.self)
            return .bool(slice.hasPrefix(prefix))
        }
        return .bool(text.hasPrefix(prefix))
    case "endsWith":
        let suffix = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .bool(text.hasSuffix(suffix))
    case "equals":
        guard let other = DVLSupport.stringArg(vm, args, 0) else { return .bool(args.isEmpty ? false : false) }
        if args.first?.kind == DVKind.object, args.first?.ref == 0 { return .bool(false) }
        return .bool(text == other)
    case "equalsIgnoreCase":
        guard let other = DVLSupport.stringArg(vm, args, 0) else { return .bool(false) }
        return .bool(text.caseInsensitiveCompare(other) == .orderedSame)
    case "compareTo":
        guard let other = DVLSupport.stringArg(vm, args, 0) else { return .int32(1) }
        if text == other { return .int32(0) }
        return .int32(text < other ? -1 : 1)
    case "compareToIgnoreCase":
        guard let other = DVLSupport.stringArg(vm, args, 0) else { return .int32(1) }
        let result = text.caseInsensitiveCompare(other)
        return .int32(result == .orderedSame ? 0 : (result == .orderedAscending ? -1 : 1))
    case "concat":
        let other = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .object(vm.newString(text + other))
    case "trim":
        return .object(vm.newString(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    case "strip", "stripLeading", "stripTrailing":
        var result = text
        if method == "strip" { result = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if method == "stripLeading" { result = text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression) }
        if method == "stripTrailing" { result = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        return .object(vm.newString(result))
    case "toLowerCase":
        return .object(vm.newString(text.lowercased()))
    case "toUpperCase":
        return .object(vm.newString(text.uppercased()))
    case "replace":
        if args.count >= 2, args[0].kind == DVKind.object || args[1].kind == DVKind.object {
            let old = DVLSupport.stringArg(vm, args, 0) ?? ""
            let new = DVLSupport.stringArg(vm, args, 1) ?? ""
            return .object(vm.newString(text.replacingOccurrences(of: old, with: new)))
        }
        let old = dvlCharScalar(DVLSupport.int(args, 0))
        let new = dvlCharScalar(DVLSupport.int(args, 1))
        return .object(vm.newString(text.replacingOccurrences(of: old, with: new)))
    case "replaceAll", "replaceFirst":
        let pattern = DVLSupport.stringArg(vm, args, 0) ?? ""
        let replacement = DVLSupport.stringArg(vm, args, 1) ?? ""
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return .object(vm.newString(text))
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let options: NSRegularExpression.MatchingOptions = []
        let template = replacement.replacingOccurrences(of: "$", with: "\\$").replacingOccurrences(of: "\\$", with: "$")
        let result: String
        if method == "replaceAll" {
            result = regex.stringByReplacingMatches(in: text, options: options, range: range, withTemplate: template)
        } else {
            guard let match = regex.firstMatch(in: text, options: options, range: range) else {
                return .object(vm.newString(text))
            }
            let mutable = NSMutableString(string: text)
            _ = regex.replaceMatches(in: mutable, options: options, range: match.range, withTemplate: template)
            result = mutable as String
        }
        return .object(vm.newString(result))
    case "split":
        let pattern = DVLSupport.stringArg(vm, args, 0) ?? ""
        let limit = args.count > 1 ? Int(DVLSupport.int(args, 1)) : 0
        let parts = dvlRegexSplit(text, pattern: pattern, limit: limit)
        let array = vm.newStringArray(parts)
        return .object(array)
    case "matches":
        let pattern = DVLSupport.stringArg(vm, args, 0) ?? ""
        guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$") else { return .bool(false) }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return .bool(regex.firstMatch(in: text, range: range) != nil)
    case "toCharArray":
        let array = vm.newArray(elementKind: DVKind.char, count: units.count)
        for (index, unit) in units.enumerated() {
            vm.setArrayValue(array, index, .int32(Int32(unit)))
        }
        return .object(array)
    case "getBytes":
        let data = Data(text.utf8)
        return .object(vm.newByteArray(from: data))
    case "hashCode":
        return .int32(DVLSupport.javaStringHash(text))
    case "intern":
        return .object(vm.newString(text))
    case "toString":
        return .object(receiver)
    case "repeat":
        let count = max(0, Int(DVLSupport.int(args, 0)))
        return .object(vm.newString(String(repeating: text, count: min(count, 1_000_000))))
    case "codePointAt":
        let index = Int(DVLSupport.int(args, 0))
        guard index >= 0, index < units.count else { return .int32(0) }
        let scalar = UnicodeScalar(units[index]) ?? " "
        return .int32(Int32(scalar.value))
    case "codePointCount":
        return .int32(Int32(text.unicodeScalars.count))
    case "toUpperCaseEn":
        return .object(vm.newString(text.uppercased()))
    default:
        throw DalvikError.methodNotFound("String->\(method)\(signature)")
    }
}

private func dvlHandleStaticString(_ vm: DalvikVM, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "valueOf":
        guard let first = args.first else { return .object(vm.newString("null")) }
        if first.kind == DVKind.object && first.ref == 0 { return .object(vm.newString("null")) }
        if first.kind == DVKind.object, let text = vm.string(first.ref) { return .object(vm.newString(text)) }
        if first.kind == DVKind.object && vm.isArray(first.ref) {
            return .object(vm.newString(DVLSupport.describe(vm, first)))
        }
        return .object(vm.newString(DVLSupport.describe(vm, first)))
    case "format":
        var formatIndex = 0
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, (vm.className(first.ref) ?? "").contains("Locale") {
            formatIndex = 1
        }
        let format = DVLSupport.stringArg(vm, args, formatIndex) ?? ""
        var values: [DVValue] = []
        if args.count > formatIndex + 1 {
            let second = args[formatIndex + 1]
            if second.kind == DVKind.object, second.ref != 0, vm.isArray(second.ref) {
                let count = vm.arrayLength(second.ref)
                for index in 0..<count {
                    if let value = vm.arrayValue(second.ref, index) { values.append(value) }
                }
            } else {
                values = Array(args.dropFirst(formatIndex + 1))
            }
        }
        return .object(vm.newString(dvlFormat(vm, format, values)))
    case "join":
        let delimiter = DVLSupport.stringArg(vm, args, 0) ?? ""
        var items: [DVValue] = []
        if args.count > 1 {
            let second = args[1]
            if second.kind == DVKind.object, second.ref != 0, vm.isArray(second.ref) {
                let count = vm.arrayLength(second.ref)
                for index in 0..<count { if let value = vm.arrayValue(second.ref, index) { items.append(value) } }
            } else {
                items = DVLCollections.elements(vm, DVLSupport.asRef(second))
            }
        }
        let text = items.map { DVLSupport.describe(vm, $0) }.joined(separator: delimiter)
        return .object(vm.newString(text))
    case "copyValueOf":
        return .object(vm.newString(""))
    default:
        throw DalvikError.methodNotFound("String->\(method)\(signature)")
    }
}

private func dvlRegexSplit(_ text: String, pattern: String, limit: Int) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
        return [text]
    }
    let ns = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
    if matches.isEmpty { return [text] }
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
    if limit == 0 {
        while parts.count > 1, parts.last == "" { parts.removeLast() }
    } else if limit < 0 {
        while parts.last == "" && parts.count > 1 { parts.removeLast() }
    }
    return parts
}

func dvlFormat(_ vm: DalvikVM, _ format: String, _ values: [DVValue]) -> String {
    var output = ""
    var argumentIndex = 0
    let characters = Array(format)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        if character != "%" {
            output.append(character)
            index += 1
            continue
        }
        index += 1
        guard index < characters.count else { break }
        if characters[index] == "%" {
            output.append("%")
            index += 1
            continue
        }
        var flags = ""
        while index < characters.count, "-+ 0,#".contains(characters[index]) {
            flags.append(characters[index])
            index += 1
        }
        var width = ""
        while index < characters.count, characters[index].isNumber {
            width.append(characters[index])
            index += 1
        }
        var precision: Int?
        if index < characters.count, characters[index] == "." {
            index += 1
            var digits = ""
            while index < characters.count, characters[index].isNumber {
                digits.append(characters[index])
                index += 1
            }
            precision = Int(digits)
        }
        guard index < characters.count else { break }
        let conversion = characters[index]
        index += 1
        if conversion == "n" {
            output.append("\n")
            continue
        }
        let value = argumentIndex < values.count ? values[argumentIndex] : .nullObject
        argumentIndex += 1
        var piece: String
        switch conversion {
        case "s", "S":
            piece = DVLSupport.describe(vm, value)
            if conversion == "S" { piece = piece.uppercased() }
            if let precision { piece = String(piece.prefix(precision)) }
        case "d":
            piece = String(value.longValue)
        case "f", "F":
            let digits = precision ?? 6
            piece = String(format: "%.\(digits)f", value.doubleValue)
        case "e", "E":
            let digits = precision ?? 6
            piece = String(format: "%.\(digits)e", value.doubleValue)
            if conversion == "E" { piece = piece.uppercased() }
        case "x", "X":
            piece = String(value.longValue, radix: 16, uppercase: conversion == "X")
        case "c", "C":
            piece = dvlCharScalar(value.intValue)
        case "b", "B":
            piece = DVLSupport.truth(vm, value) ? "true" : "false"
        default:
            piece = DVLSupport.describe(vm, value)
        }
        if let padded = Int(width), piece.count < padded {
            let padCount = padded - piece.count
            let padCharacter: Character = flags.contains("0") && !flags.contains("-") ? "0" : " "
            if flags.contains("-") {
                piece += String(repeating: padCharacter, count: padCount)
            } else if padCharacter == "0" && piece.hasPrefix("-") {
                piece = "-" + String(repeating: "0", count: padCount) + piece.dropFirst()
            } else {
                piece = String(repeating: padCharacter, count: padCount) + piece
            }
        }
        output += piece
    }
    return output
}

// MARK: - StringBuilder

private func dvlStringBuilderState(_ vm: DalvikVM, _ receiver: UInt32) -> DVLStringBuilderState {
    if let state: DVLStringBuilderState = vm.nativeObject(for: receiver) { return state }
    let state = DVLStringBuilderState()
    vm.setNativeObject(state, for: receiver)
    return state
}

private func dvlHandleStringBuilder(_ vm: DalvikVM, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    let state = dvlStringBuilderState(vm, receiver)
    switch method {
    case "<init>":
        if let first = args.first {
            if let text = DVLSupport.string(vm, first) { state.text = text }
            else if first.kind == DVKind.int { state.text = "" }
        }
        return .void
    case "append":
        guard let value = args.first else { return .object(receiver) }
        if value.kind == DVKind.object && value.ref == 0 {
            state.text += "null"
        } else if value.kind == DVKind.char || (signature.contains("(C)") && value.kind == DVKind.int) {
            state.text += dvlCharScalar(value.intValue)
        } else if let text = DVLSupport.string(vm, value) {
            state.text += text
        } else if value.kind == DVKind.object, vm.isArray(value.ref), signature.hasPrefix("([C)") {
            let count = vm.arrayLength(value.ref)
            var chars = ""
            for index in 0..<count { chars += dvlCharScalar(vm.arrayInt(value.ref, index)) }
            state.text += chars
        } else {
            state.text += DVLSupport.describe(vm, value)
        }
        return .object(receiver)
    case "insert":
        let index = max(0, min(state.text.count, Int(DVLSupport.int(args, 0))))
        let value = args.count > 1 ? args[1] : .nullObject
        let piece = value.kind == DVKind.object && value.ref == 0 ? "null" : (DVLSupport.string(vm, value) ?? DVLSupport.describe(vm, value))
        let stringIndex = state.text.index(state.text.startIndex, offsetBy: index)
        state.text.insert(contentsOf: piece, at: stringIndex)
        return .object(receiver)
    case "delete":
        let start = max(0, min(state.text.count, Int(DVLSupport.int(args, 0))))
        let end = max(start, min(state.text.count, Int(DVLSupport.int(args, 1))))
        let lower = state.text.index(state.text.startIndex, offsetBy: start)
        let upper = state.text.index(state.text.startIndex, offsetBy: end)
        state.text.removeSubrange(lower..<upper)
        return .object(receiver)
    case "deleteCharAt":
        let index = Int(DVLSupport.int(args, 0))
        guard index >= 0, index < state.text.count else { throw DalvikError.runtime("Index invalide.") }
        let stringIndex = state.text.index(state.text.startIndex, offsetBy: index)
        state.text.remove(at: stringIndex)
        return .object(receiver)
    case "replace":
        let start = max(0, min(state.text.count, Int(DVLSupport.int(args, 0))))
        let end = max(start, min(state.text.count, Int(DVLSupport.int(args, 1))))
        let piece = DVLSupport.stringArg(vm, args, 2) ?? ""
        let units = Array(state.text.utf16)
        let prefix = String(decoding: units[0..<start], as: UTF16.self)
        let suffix = String(decoding: units[end...], as: UTF16.self)
        state.text = prefix + piece + suffix
        return .object(receiver)
    case "reverse":
        state.text = String(state.text.reversed())
        return .object(receiver)
    case "setLength":
        let length = max(0, Int(DVLSupport.int(args, 0)))
        let units = Array(state.text.utf16)
        if length <= units.count {
            state.text = String(decoding: units[0..<length], as: UTF16.self)
        } else {
            state.text = state.text + String(repeating: "\u{0}", count: length - units.count)
        }
        return .void
    case "length":
        return .int32(Int32(state.text.utf16.count))
    case "charAt":
        let units = Array(state.text.utf16)
        let index = Int(DVLSupport.int(args, 0))
        guard index >= 0, index < units.count else { throw DalvikError.runtime("Index invalide.") }
        return .int32(Int32(units[index]))
    case "substring":
        let start = Int(DVLSupport.int(args, 0))
        let end = args.count > 1 ? Int(DVLSupport.int(args, 1)) : nil
        return .object(vm.newString(try DVLSupport.substring(state.text, start: start, end: end)))
    case "indexOf":
        let needle = DVLSupport.stringArg(vm, args, 0) ?? dvlCharScalar(DVLSupport.int(args, 0))
        let from = args.count > 1 ? Int(DVLSupport.int(args, 1)) : 0
        let units = Array(state.text.utf16)
        let start = max(0, min(from, units.count))
        let slice = String(decoding: units[start...], as: UTF16.self)
        guard let range = slice.range(of: needle) else { return .int32(-1) }
        let offset = slice.utf16.distance(from: slice.utf16.startIndex, to: range.lowerBound)
        return .int32(Int32(start + offset))
    case "toString":
        return .object(vm.newString(state.text))
    case "isEmpty":
        return .bool(state.text.isEmpty)
    default:
        throw DalvikError.methodNotFound("StringBuilder->\(method)\(signature)")
    }
}

// MARK: - Wrappers

private func dvlHandleWrapper(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    let short = classDesc.replacingOccurrences(of: "Ljava/lang/", with: "").replacingOccurrences(of: ";", with: "")
    if method == "<init>" {
        if classDesc == "Ljava/lang/Boolean;", let flag = args.first {
            vm.setFieldBool(receiver, "value", flag.boolValue)
        } else if classDesc == "Ljava/lang/Long;" {
            vm.setFieldLong(receiver, "value", args.first?.longValue ?? 0)
        } else if classDesc == "Ljava/lang/Double;" {
            vm.setFieldDouble(receiver, "value", args.first?.doubleValue ?? 0)
        } else if classDesc == "Ljava/lang/Float;" {
            vm.setFieldFloat(receiver, "value", args.first?.floatValue ?? 0)
        } else {
            vm.setFieldInt(receiver, "value", args.first?.intValue ?? 0)
        }
        return .void
    }
    if receiver == 0 {
        switch method {
        case "valueOf":
            guard let first = args.first else { return .nullObject }
            if first.kind == DVKind.object {
                if first.ref == 0 { return .nullObject }
                if vm.isString(first.ref) {
                    let text = vm.string(first.ref) ?? ""
                    switch short {
                    case "Integer": return .object(DVLSupport.boxInt(vm, Int32(text) ?? 0))
                    case "Long": return .object(DVLSupport.boxLong(vm, Int64(text) ?? 0))
                    case "Short": return .object(DVLSupport.boxShort(vm, Int32(text) ?? 0))
                    case "Byte": return .object(DVLSupport.boxByte(vm, Int32(text) ?? 0))
                    case "Double": return .object(DVLSupport.boxDouble(vm, Double(text) ?? 0))
                    case "Float": return .object(DVLSupport.boxFloat(vm, Float(text) ?? 0))
                    case "Boolean": return .object(DVLSupport.boxBool(vm, text.lowercased() == "true"))
                    default: return .nullObject
                    }
                }
                if DVLSupport.isBoxedClass(vm.className(first.ref) ?? "") { return first }
                return .nullObject
            }
            switch short {
            case "Integer": return .object(DVLSupport.boxInt(vm, first.intValue))
            case "Long": return .object(DVLSupport.boxLong(vm, first.longValue))
            case "Short": return .object(DVLSupport.boxShort(vm, first.intValue))
            case "Byte": return .object(DVLSupport.boxByte(vm, first.intValue))
            case "Double": return .object(DVLSupport.boxDouble(vm, first.doubleValue))
            case "Float": return .object(DVLSupport.boxFloat(vm, first.floatValue))
            case "Boolean": return .object(DVLSupport.boxBool(vm, first.boolValue))
            case "Character": return .object(DVLSupport.boxChar(vm, first.intValue))
            default: return .nullObject
            }
        case "parseInt", "parseLong", "parseShort", "parseByte", "parseDouble", "parseFloat", "parseBoolean":
            let text = DVLSupport.stringArg(vm, args, 0) ?? ""
            let radix = args.count > 1 ? Int(DVLSupport.int(args, 1)) : 10
            switch method {
            case "parseInt": guard let value = Int32(text, radix: radix) else { throw DalvikError.runtime("Format numérique invalide : \(text)") }; return .int32(value)
            case "parseLong": guard let value = Int64(text, radix: radix) else { throw DalvikError.runtime("Format numérique invalide : \(text)") }; return .long(value)
            case "parseShort": guard let value = Int32(text, radix: radix) else { throw DalvikError.runtime("Format numérique invalide : \(text)") }; return .int32(value)
            case "parseByte": guard let value = Int32(text, radix: radix) else { throw DalvikError.runtime("Format numérique invalide : \(text)") }; return .int32(value)
            case "parseDouble": guard let value = Double(text) else { throw DalvikError.runtime("Format numérique invalide : \(text)") }; return .double(value)
            case "parseFloat": guard let value = Float(text) else { throw DalvikError.runtime("Format numérique invalide : \(text)") }; return .float(value)
            default: return .bool(text.lowercased() == "true")
            }
        case "toString":
            let value = args.first ?? .int32(0)
            switch short {
            case "Integer", "Short", "Byte": return .object(vm.newString(String(value.intValue)))
            case "Long": return .object(vm.newString(String(value.longValue)))
            case "Double": return .object(vm.newString(String(value.doubleValue)))
            case "Float": return .object(vm.newString(String(value.floatValue)))
            case "Boolean": return .object(vm.newString(value.boolValue ? "true" : "false"))
            case "Character": return .object(vm.newString(dvlCharScalar(value.intValue)))
            default: return .object(vm.newString(DVLSupport.describe(vm, value)))
            }
        case "compare":
            let left = args.first ?? .int32(0)
            let right = args.count > 1 ? args[1] : .int32(0)
            let comparison: Int
            if short == "Long" { comparison = left.longValue == right.longValue ? 0 : (left.longValue < right.longValue ? -1 : 1) }
            else if short == "Double" || short == "Float" { comparison = left.doubleValue == right.doubleValue ? 0 : (left.doubleValue < right.doubleValue ? -1 : 1) }
            else if short == "Boolean" { comparison = left.boolValue == right.boolValue ? 0 : (left.boolValue ? 1 : -1) }
            else { comparison = left.intValue == right.intValue ? 0 : (left.intValue < right.intValue ? -1 : 1) }
            return .int32(Int32(comparison))
        case "compareTo":
            return try dvlHandleWrapper(vm, classDesc, "compare", signature, 0, args)
        case "toHexString":
            return .object(vm.newString(String(UInt32(bitPattern: args.first?.intValue ?? 0), radix: 16)))
        case "toBinaryString":
            return .object(vm.newString(String(UInt32(bitPattern: args.first?.intValue ?? 0), radix: 2)))
        case "toOctalString":
            return .object(vm.newString(String(UInt32(bitPattern: args.first?.intValue ?? 0), radix: 8)))
        case "hashCode":
            return .int32(args.first?.intValue ?? 0)
        case "isNaN":
            let value = args.first?.doubleValue ?? 0
            return .bool(value.isNaN)
        case "isInfinite":
            let value = args.first?.doubleValue ?? 0
            return .bool(value.isInfinite)
        case "isFinite":
            let value = args.first?.doubleValue ?? 0
            return .bool(value.isFinite)
        case "sum", "max", "min":
            let left = args.first?.intValue ?? 0
            let right = args.count > 1 ? args[1].intValue : 0
            if method == "sum" { return .int32(left &+ right) }
            return .int32(method == "max" ? Swift.max(left, right) : Swift.min(left, right))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }
    switch method {
    case "intValue": return .int32(DVLSupport.unboxInt(vm, receiver))
    case "longValue": return .long(DVLSupport.unboxLong(vm, receiver))
    case "shortValue": return .int32(Int32(truncatingIfNeeded: DVLSupport.unboxInt(vm, receiver)))
    case "byteValue": return .int32(Int32(truncatingIfNeeded: DVLSupport.unboxInt(vm, receiver)))
    case "doubleValue": return .double(DVLSupport.unboxDouble(vm, receiver))
    case "floatValue": return .float(DVLSupport.unboxFloat(vm, receiver))
    case "booleanValue": return .bool(DVLSupport.unboxBool(vm, receiver))
    case "charValue": return .int32(DVLSupport.unboxInt(vm, receiver))
    case "toString": return .object(vm.newString(DVLSupport.describe(vm, .object(receiver))))
    case "equals":
        return .bool(DVLSupport.valuesEqual(vm, .object(receiver), args.first ?? .nullObject))
    case "hashCode":
        if classDesc == "Ljava/lang/Boolean;" { return .int32(DVLSupport.unboxBool(vm, receiver) ? 1231 : 1237) }
        if classDesc == "Ljava/lang/Long;" {
            let value = DVLSupport.unboxLong(vm, receiver)
            let shifted = Int64(bitPattern: UInt64(bitPattern: value) >> 32)
            return .int32(Int32(truncatingIfNeeded: value ^ shifted))
        }
        if classDesc == "Ljava/lang/Double;" || classDesc == "Ljava/lang/Float;" {
            let bits = Double(DVLSupport.unboxDouble(vm, receiver)).bitPattern
            let shifted = bits >> 32
            return .int32(Int32(truncatingIfNeeded: bits ^ shifted))
        }
        return .int32(DVLSupport.unboxInt(vm, receiver))
    case "compareTo":
        let left = DVValue.object(receiver)
        let right = args.first ?? .nullObject
        return .int32(Int32(DVLSupport.compareValues(vm, left, right)))
    case "isDigit", "isLetter", "isLetterOrDigit", "isWhitespace", "isSpace", "isUpperCase", "isLowerCase":
        guard args.count >= 1 else { return .bool(false) }
        let scalarValue = args[0].kind == DVKind.object ? DVLSupport.unboxInt(vm, args[0].ref) : args[0].intValue
        let string = dvlCharScalar(scalarValue)
        guard let character = string.first else { return .bool(false) }
        if character.isWhitespace && method == "isSpace" { return .bool(true) }
        if character.unicodeScalars.count != 1 { return .bool(false) }
        guard let scalar = character.unicodeScalars.first else { return .bool(false) }
        switch method {
        case "isDigit": return .bool(CharacterSet.decimalDigits.contains(scalar))
        case "isLetter": return .bool(character.isLetter)
        case "isLetterOrDigit": return .bool(character.isLetter || CharacterSet.decimalDigits.contains(scalar))
        case "isWhitespace": return .bool(character.isWhitespace)
        case "isSpace": return .bool(character == " ")
        case "isUpperCase": return .bool(character.isUppercase)
        default: return .bool(character.isLowercase)
        }
    case "toUpperCase":
        let scalarValue = DVLSupport.unboxInt(vm, receiver)
        return .int32(Int32(dvlCharScalar(scalarValue).uppercased().utf16.first ?? 0))
    case "toLowerCase":
        let scalarValue = DVLSupport.unboxInt(vm, receiver)
        return .int32(Int32(dvlCharScalar(scalarValue).lowercased().utf16.first ?? 0))
    case "getNumericValue":
        let scalarValue = args.first?.intValue ?? 0
        let digit = dvlCharScalar(scalarValue).unicodeScalars.first.flatMap { Int(String($0)) }
        return .int32(Int32(digit ?? -1))
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Throwable

private func dvlHandleThrowable(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        if let first = args.first {
            if first.kind == DVKind.object && first.ref != 0, let text = vm.string(first.ref) {
                vm.setFieldString(receiver, "message", text)
                vm.setFieldString(receiver, "detailMessage", text)
            } else if first.kind == DVKind.object && first.ref != 0 {
                vm.setFieldRef(receiver, "cause", first.ref)
                if let inner = vm.fieldString(first.ref, "message") {
                    vm.setFieldString(receiver, "message", inner)
                    vm.setFieldString(receiver, "detailMessage", inner)
                }
            }
        }
        return .void
    case "getMessage", "getLocalizedMessage":
        if let text = vm.fieldString(receiver, "message") ?? vm.fieldString(receiver, "detailMessage") {
            return .object(vm.newString(text))
        }
        return .nullObject
    case "getCause":
        let cause = vm.fieldRef(receiver, "cause")
        return cause == 0 ? .nullObject : .object(cause)
    case "initCause":
        if let cause = args.first, cause.kind == DVKind.object, cause.ref != 0 {
            vm.setFieldRef(receiver, "cause", cause.ref)
        }
        return .object(receiver)
    case "toString":
        let name = classDesc.replacingOccurrences(of: "L", with: "").replacingOccurrences(of: ";", with: "").replacingOccurrences(of: "/", with: ".")
        if let message = vm.fieldString(receiver, "message") ?? vm.fieldString(receiver, "detailMessage"), !message.isEmpty {
            return .object(vm.newString(name + ": " + message))
        }
        return .object(vm.newString(name))
    case "printStackTrace", "addSuppressed", "fillInStackTrace":
        return method == "fillInStackTrace" ? .object(receiver) : .void
    case "getStackTrace":
        return .object(vm.newObjectArray(0))
    case "getSuppressed":
        return .object(vm.newObjectArray(0))
    default:
        return try dvlHandleObjectMethods(vm, method, "()V", receiver, args)
    }
}

// MARK: - Math

private func dvlHandleMath(_ method: String, _ args: [DVValue]) throws -> DVValue {
    let first = args.first ?? .int32(0)
    let second = args.count > 1 ? args[1] : .int32(0)
    switch method {
    case "abs":
        if first.kind == DVKind.long { return .long(Swift.abs(first.longValue)) }
        if first.kind == DVKind.float { return .float(Swift.abs(first.floatValue)) }
        if first.kind == DVKind.double { return .double(Swift.abs(first.doubleValue)) }
        return .int32(Swift.abs(first.intValue))
    case "max", "min":
        let pickMax = method == "max"
        if first.kind == DVKind.long || second.kind == DVKind.long {
            return .long(pickMax ? Swift.max(first.longValue, second.longValue) : Swift.min(first.longValue, second.longValue))
        }
        if first.kind == DVKind.float && second.kind == DVKind.float {
            return .float(pickMax ? Swift.max(first.floatValue, second.floatValue) : Swift.min(first.floatValue, second.floatValue))
        }
        if first.kind == DVKind.double || second.kind == DVKind.double {
            return .double(pickMax ? Swift.max(first.doubleValue, second.doubleValue) : Swift.min(first.doubleValue, second.doubleValue))
        }
        return .int32(pickMax ? Swift.max(first.intValue, second.intValue) : Swift.min(first.intValue, second.intValue))
    case "pow": return .double(Foundation.pow(first.doubleValue, second.doubleValue))
    case "sqrt": return .double(first.doubleValue.squareRoot())
    case "cbrt": return .double(Foundation.cbrt(first.doubleValue))
    case "floor": return .double(Foundation.floor(first.doubleValue))
    case "ceil": return .double(Foundation.ceil(first.doubleValue))
    case "round":
        if first.kind == DVKind.float { return .int32(Int32(Foundation.round(first.floatValue))) }
        return .long(Int64(Foundation.round(first.doubleValue)))
    case "sin": return .double(Foundation.sin(first.doubleValue))
    case "cos": return .double(Foundation.cos(first.doubleValue))
    case "tan": return .double(Foundation.tan(first.doubleValue))
    case "asin": return .double(Foundation.asin(first.doubleValue))
    case "acos": return .double(Foundation.acos(first.doubleValue))
    case "atan": return .double(Foundation.atan(first.doubleValue))
    case "atan2": return .double(Foundation.atan2(first.doubleValue, second.doubleValue))
    case "log": return .double(Foundation.log(first.doubleValue))
    case "log10": return .double(Foundation.log10(first.doubleValue))
    case "exp": return .double(Foundation.exp(first.doubleValue))
    case "random": return .double(Double.random(in: 0..<1))
    case "toIntExact": return .int32(Int32(truncatingIfNeeded: first.longValue))
    case "floorDiv":
        let left = first.longValue
        let right = second.longValue
        guard right != 0 else { throw DalvikError.runtime("Division par zéro.") }
        return first.kind == DVKind.long ? .long(left / right) : .int32(Int32(left / right))
    case "floorMod":
        let left = first.longValue
        let right = second.longValue
        guard right != 0 else { throw DalvikError.runtime("Division par zéro.") }
        let result = ((left % right) + right) % right
        return first.kind == DVKind.long ? .long(result) : .int32(Int32(result))
    case "signum":
        if first.kind == DVKind.double || first.kind == DVKind.float {
            let value = first.doubleValue
            return first.kind == DVKind.float ? .float(value == 0 ? 0 : (value > 0 ? 1 : -1)) : .double(value == 0 ? 0 : (value > 0 ? 1 : -1))
        }
        return .int32(first.intValue == 0 ? 0 : (first.intValue > 0 ? 1 : -1))
    case "hypot": return .double(Foundation.hypot(first.doubleValue, second.doubleValue))
    case "IEEEremainder": return .double(Foundation.remainder(first.doubleValue, second.doubleValue))
    case "copySign":
        if first.kind == DVKind.float {
            return .float(Float(signOf: second.floatValue, magnitudeOf: first.floatValue))
        }
        return .double(Double(signOf: second.doubleValue, magnitudeOf: first.doubleValue))
    default:
        throw DalvikError.methodNotFound("Math->\(method)")
    }
}

// MARK: - System

private func dvlHandleSystem(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "currentTimeMillis":
        return .long(Int64(Date().timeIntervalSince1970 * 1000))
    case "nanoTime":
        return .long(Int64(DispatchTime.now().uptimeNanoseconds))
    case "arraycopy":
        guard args.count >= 5 else { throw DalvikError.runtime("Arguments arraycopy invalides.") }
        let source = DVLSupport.asRef(args[0])
        let sourcePos = Int(args[1].intValue)
        let destination = DVLSupport.asRef(args[2])
        let destinationPos = Int(args[3].intValue)
        let length = Int(args[4].intValue)
        guard source != 0, destination != 0, vm.isArray(source), vm.isArray(destination) else {
            throw DalvikError.runtime("Arraycopy attend deux tableaux.")
        }
        guard sourcePos >= 0, destinationPos >= 0, length >= 0,
              sourcePos + length <= vm.arrayLength(source), destinationPos + length <= vm.arrayLength(destination) else {
            throw DalvikError.runtime("Dépassement de tableau dans arraycopy.")
        }
        var values: [DVValue] = []
        values.reserveCapacity(length)
        for offset in 0..<length {
            values.append(vm.arrayValue(source, sourcePos + offset) ?? .nullObject)
        }
        for offset in 0..<length {
            vm.setArrayValue(destination, destinationPos + offset, values[offset])
        }
        return .void
    case "getProperty":
        let key = DVLSupport.stringArg(vm, args, 0) ?? ""
        switch key {
        case "os.name": return .object(vm.newString("iOS"))
        case "os.version": return .object(vm.newString(ProcessInfo.processInfo.operatingSystemVersionString))
        case "file.separator": return .object(vm.newString("/"))
        case "path.separator": return .object(vm.newString(":"))
        case "line.separator": return .object(vm.newString("\n"))
        case "user.language": return .object(vm.newString("fr"))
        case "user.country": return .object(vm.newString("FR"))
        default: return args.count > 1 ? args[1] : .nullObject
        }
    case "getenv":
        let key = DVLSupport.stringArg(vm, args, 0) ?? ""
        if let value = ProcessInfo.processInfo.environment[key] { return .object(vm.newString(value)) }
        return .nullObject
    case "lineSeparator":
        return .object(vm.newString("\n"))
    case "identityHashCode":
        return .int32(args.first.map { DVLSupport.asRef($0) != 0 ? Int32(bitPattern: DVLSupport.asRef($0)) : $0.intValue } ?? 0)
    case "gc", "runFinalization", "exit", "setProperty", "setProperty0":
        return .void
    case "getSecurityManager":
        return .nullObject
    case "mapLibraryName":
        return args.first ?? .nullObject
    default:
        throw DalvikError.methodNotFound("System->\(method)")
    }
}

// MARK: - Objects

private func dvlHandleObjects(_ vm: DalvikVM, _ method: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "equals":
        guard args.count >= 2 else { return .bool(false) }
        return .bool(DVLSupport.valuesEqual(vm, args[0], args[1]))
    case "hashCode":
        guard let first = args.first else { return .int32(0) }
        if first.kind == DVKind.object {
            if first.ref == 0 { return .int32(0) }
            if let text = vm.string(first.ref) { return .int32(DVLSupport.javaStringHash(text)) }
            return .int32(Int32(bitPattern: first.ref))
        }
        return .int32(first.intValue)
    case "toString":
        guard let first = args.first else { return .object(vm.newString("null")) }
        if first.kind == DVKind.object && first.ref == 0 {
            return .object(vm.newString(args.count > 1 ? (DVLSupport.stringArg(vm, args, 1) ?? "null") : "null"))
        }
        return .object(vm.newString(DVLSupport.describe(vm, first)))
    case "requireNonNull":
        guard let first = args.first else { return .object(vm.newObject("Ljava/lang/Object;")) }
        if first.kind == DVKind.object && first.ref == 0 {
            let message = DVLSupport.stringArg(vm, args, 1) ?? "Objet nul"
            throw DalvikError.runtime(message)
        }
        return first
    case "isNull":
        return .bool(args.first?.isNullObject ?? true)
    case "nonNull":
        return .bool(!(args.first?.isNullObject ?? true))
    case "checkIndex", "checkFromToIndex", "checkFromIndexSize":
        return .int32(args.first?.intValue ?? 0)
    case "requireNonNullElse", "requireNonNullElseGet":
        if let first = args.first, !(first.kind == DVKind.object && first.ref == 0) { return first }
        if args.count > 1 { return args[1] }
        return .nullObject
    default:
        throw DalvikError.methodNotFound("Objects->\(method)")
    }
}

// MARK: - Arrays

private func dvlArrayCopy(_ vm: DalvikVM, _ source: UInt32, sourceStart: Int, count: Int) -> UInt32? {
    guard source != 0, vm.isArray(source) else { return nil }
    let array = vm.newArray(elementKind: DVKind.object, count: count)
    for offset in 0..<count {
        vm.setArrayValue(array, offset, vm.arrayValue(source, sourceStart + offset) ?? .nullObject)
    }
    return array
}

private func dvlArrayElementKind(_ vm: DalvikVM, _ ref: UInt32) -> Int32 {
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[I") { return DVKind.int }
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[J") { return DVKind.long }
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[F") { return DVKind.float }
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[D") { return DVKind.double }
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[Z") { return DVKind.boolean }
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[B") { return DVKind.byte }
    if let descriptor = vm.className(ref), descriptor.hasPrefix("[C") { return DVKind.char }
    return DVKind.object
}

private func dvlHandleArrays(_ vm: DalvikVM, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "asList":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .object(DVLCollections.newList(vm)) }
        if vm.isArray(first.ref) {
            return .object(DVLCollections.newList(vm, DVLCollections.elements(vm, first.ref)))
        }
        return .object(DVLCollections.newList(vm, args))
    case "toString":
        guard let first = args.first else { return .object(vm.newString("null")) }
        if first.kind == DVKind.object && first.ref == 0 { return .object(vm.newString("null")) }
        return .object(vm.newString(DVLSupport.describe(vm, first)))
    case "equals":
        guard args.count >= 2 else { return .bool(false) }
        let left = DVLSupport.describe(vm, args[0])
        let right = DVLSupport.describe(vm, args[1])
        return .bool(left == right)
    case "hashCode":
        guard let first = args.first else { return .int32(0) }
        return .int32(DVLSupport.javaStringHash(DVLSupport.describe(vm, first)))
    case "copyOf":
        guard args.count >= 2 else { throw DalvikError.runtime("copyOf attend un tableau et une longueur.") }
        let source = DVLSupport.asRef(args[0])
        let newLength = max(0, Int(args[1].intValue))
        guard let array = dvlArrayCopy(vm, source, sourceStart: 0, count: min(newLength, vm.arrayLength(source))) else {
            throw DalvikError.runtime("copyOf attend un tableau.")
        }
        return .object(array)
    case "copyOfRange":
        guard args.count >= 3 else { throw DalvikError.runtime("copyOfRange attend un tableau et deux indices.") }
        let source = DVLSupport.asRef(args[0])
        let from = Int(args[1].intValue)
        let to = Int(args[2].intValue)
        let total = vm.arrayLength(source)
        let count = max(0, to - from)
        let array = vm.newArray(elementKind: dvlArrayElementKind(vm, source), count: count)
        for offset in 0..<count {
            let index = from + offset
            if index >= 0, index < total, let value = vm.arrayValue(source, index) {
                vm.setArrayValue(array, offset, value)
            }
        }
        return .object(array)
    case "sort":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) else { return .void }
        let array = first.ref
        let count = vm.arrayLength(array)
        var items: [DVValue] = []
        for index in 0..<count { items.append(vm.arrayValue(array, index) ?? .nullObject) }
        items.sort { DVLSupport.compareValues(vm, $0, $1) < 0 }
        for (index, value) in items.enumerated() { vm.setArrayValue(array, index, value) }
        return .void
    case "fill":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) else { return .void }
        let array = first.ref
        let value = args.count > 1 ? args[1] : .int32(0)
        let count = vm.arrayLength(array)
        for index in 0..<count { vm.setArrayValue(array, index, value) }
        return .void
    case "stream":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .object(0) }
        let sequence = vm.newObject("Lkotlin/sequences/Sequence;")
        let state = DVLSequenceState(items: DVLCollections.elements(vm, first.ref))
        vm.setNativeObject(state, for: sequence)
        return .object(sequence)
    default:
        throw DalvikError.methodNotFound("Arrays->\(method)\(signature)")
    }
}

// MARK: - PrintStream / Thread / Class / Enum

private func dvlHandlePrintStream(_ method: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "println", "print", "printf", "format":
        return .void
    case "flush", "close":
        return .void
    default:
        throw DalvikError.methodNotFound("PrintStream->\(method)")
    }
}

private func dvlHandleThread(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "sleep":
        let millis = args.first?.longValue ?? 0
        Thread.sleep(forTimeInterval: Double(max(0, millis)) / 1000)
        return .void
    case "currentThread":
        let ref = vm.newObject("Ljava/lang/Thread;")
        vm.setFieldString(ref, "name", "main")
        return .object(ref)
    case "getName":
        return .object(vm.newString(vm.fieldString(receiver, "name") ?? "main"))
    case "setName":
        if let name = DVLSupport.stringArg(vm, args, 0) { vm.setFieldString(receiver, "name", name) }
        return .void
    case "interrupt", "start", "join", "run":
        return .void
    case "isInterrupted":
        return .bool(false)
    case "yield":
        return .void
    default:
        throw DalvikError.methodNotFound("Thread->\(method)")
    }
}

private func dvlHandleClass(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "getName":
        let name = vm.fieldString(receiver, "name") ?? "java.lang.Object"
        return .object(vm.newString(name))
    case "getSimpleName", "getCanonicalName":
        let name = vm.fieldString(receiver, "name") ?? "Object"
        let cleaned = name.replacingOccurrences(of: "L", with: "").replacingOccurrences(of: ";", with: "")
        let parts = cleaned.split(separator: "/")
        return .object(vm.newString(parts.last.map(String.init) ?? cleaned))
    case "toString":
        let name = vm.fieldString(receiver, "name") ?? "java.lang.Object"
        return .object(vm.newString("class " + name))
    case "isInstance", "isAssignableFrom", "cast":
        guard let first = args.first else { return .bool(false) }
        if method == "cast" { return first }
        let target = vm.fieldString(receiver, "name") ?? ""
        let actual = first.kind == DVKind.object ? (vm.className(first.ref) ?? "") : ""
        return .bool(target == actual || target == "Ljava/lang/Object;")
    case "forName":
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        let ref = vm.newObject("Ljava/lang/Class;")
        vm.setFieldString(ref, "name", name)
        return .object(ref)
    case "getClassLoader", "getClassLoader$default":
        return .object(vm.newObject("Ljava/lang/ClassLoader;"))
    default:
        throw DalvikError.methodNotFound("Class->\(method)")
    }
}

private func dvlHandleEnum(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "<init>":
        if let name = DVLSupport.stringArg(vm, args, 0) { vm.setFieldString(receiver, "name", name) }
        if args.count > 1 { vm.setFieldInt(receiver, "ordinal", args[1].intValue) }
        return .void
    case "name":
        return .object(vm.newString(vm.fieldString(receiver, "name") ?? ""))
    case "ordinal":
        return .int32(vm.fieldInt(receiver, "ordinal"))
    case "toString":
        return .object(vm.newString(vm.fieldString(receiver, "name") ?? classDesc))
    case "equals":
        guard let other = args.first else { return .bool(false) }
        return .bool(DVLSupport.valuesEqual(vm, .object(receiver), other))
    case "hashCode":
        return .int32(Int32(bitPattern: receiver))
    case "compareTo":
        let otherOrdinal = args.first.map { vm.fieldInt(DVLSupport.asRef($0), "ordinal") } ?? 0
        return .int32(vm.fieldInt(receiver, "ordinal") - otherOrdinal)
    default:
        throw DalvikError.methodNotFound("Enum->\(method)")
    }
}

// MARK: - Fallback: static fields and generic object methods

func dvlCoreLanguageFallback(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if method == "<clinit>" { return .void }
    if method == "<sget>" {
        return dvlStaticFieldValue(vm, classDesc, signature)
    }
    if method == "hasMoreElements" { return .bool(false) }
    if method == "nextElement" { return .nullObject }
    if method == "<sput>" {
        return .void
    }
    if receiver != 0 {
        switch method {
        case "toString":
            if signature == "()Ljava/lang/String;" { return .object(vm.newString(DVLSupport.describe(vm, .object(receiver)))) }
        case "equals":
            if signature == "(Ljava/lang/Object;)Z" { return .bool(DVLSupport.valuesEqual(vm, .object(receiver), args.first ?? .nullObject)) }
        case "hashCode":
            if signature == "()I" { return .int32(Int32(bitPattern: receiver)) }
        default:
            break
        }
    }
    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

private func dvlStaticFieldValue(_ vm: DalvikVM, _ classDesc: String, _ signature: String) -> DVValue {
    let field: String
    if let separator = signature.firstIndex(of: ":") {
        field = String(signature[..<separator])
    } else if let separator = signature.firstIndex(of: " ") {
        field = String(signature[..<separator])
    } else {
        field = signature
    }
    switch classDesc {
    case "Lkotlin/Unit;":
        return .object(vm.newObject("Lkotlin/Unit;"))
    case "Ljava/nio/charset/StandardCharsets;":
        switch field {
        case "UTF_8": return .object(vm.newString("UTF-8"))
        case "ISO_8859_1": return .object(vm.newString("ISO-8859-1"))
        case "US_ASCII": return .object(vm.newString("US-ASCII"))
        case "UTF_16": return .object(vm.newString("UTF-16"))
        case "UTF_16BE": return .object(vm.newString("UTF-16BE"))
        case "UTF_16LE": return .object(vm.newString("UTF-16LE"))
        default: return .nullObject
        }
    case "Lkotlin/text/Charsets;":
        return .object(vm.newString("UTF-8"))
    case "Ljava/lang/Boolean;":
        if field == "TRUE" { return .object(DVLSupport.boxBool(vm, true)) }
        if field == "FALSE" { return .object(DVLSupport.boxBool(vm, false)) }
        return .nullObject
    case "Ljava/lang/Integer;":
        switch field {
        case "MAX_VALUE": return .int32(Int32.max)
        case "MIN_VALUE": return .int32(Int32.min)
        case "SIZE", "BYTES": return .int32(32)
        default: return .int32(0)
        }
    case "Ljava/lang/Long;":
        switch field {
        case "MAX_VALUE": return .long(Int64.max)
        case "MIN_VALUE": return .long(Int64.min)
        case "SIZE", "BYTES": return .int32(64)
        default: return .long(0)
        }
    case "Ljava/lang/Double;":
        switch field {
        case "NaN": return .double(.nan)
        case "POSITIVE_INFINITY": return .double(.infinity)
        case "NEGATIVE_INFINITY": return .double(-.infinity)
        case "MAX_VALUE": return .double(.greatestFiniteMagnitude)
        case "MIN_VALUE": return .double(.leastNonzeroMagnitude)
        default: return .double(0)
        }
    case "Ljava/lang/Float;":
        switch field {
        case "NaN": return .float(.nan)
        case "POSITIVE_INFINITY": return .float(.infinity)
        case "NEGATIVE_INFINITY": return .float(-.infinity)
        case "MAX_VALUE": return .float(.greatestFiniteMagnitude)
        case "MIN_VALUE": return .float(.leastNonzeroMagnitude)
        default: return .float(0)
        }
    case "Ljava/lang/Math;":
        if field == "PI" { return .double(Double.pi) }
        if field == "E" { return .double(2.718281828459045) }
        return .double(0)
    case "Ljava/lang/Character;":
        switch field {
        case "MAX_VALUE": return .int32(65535)
        case "MIN_VALUE": return .int32(0)
        default: return .int32(0)
        }
    case "Ljava/lang/System;":
        switch field {
        case "out", "err":
            return .object(vm.newObject("Ljava/io/PrintStream;"))
        default: return .nullObject
        }
    case "Ljava/io/File;":
        if field == "separator" { return .object(vm.newString("/")) }
        if field == "pathSeparator" { return .object(vm.newString(":")) }
        return .nullObject
    case "Ljava/util/Locale;":
        let tag: String
        switch field {
        case "US": tag = "en-US"
        case "UK": tag = "en-GB"
        case "ROOT": tag = ""
        case "ENGLISH": tag = "en"
        case "FRENCH": tag = "fr"
        case "FRANCE": tag = "fr-FR"
        case "GERMAN": tag = "de"
        case "JAPANESE": tag = "ja"
        case "CHINESE": tag = "zh"
        default: tag = field.lowercased()
        }
        let ref = vm.newObject("Ljava/util/Locale;")
        vm.setFieldString(ref, "tag", tag)
        return .object(ref)
    case "Ljava/util/Collections;":
        switch field {
        case "EMPTY_LIST": return .object(DVLCollections.newList(vm))
        case "EMPTY_SET": return .object(DVLCollections.newSet(vm))
        case "EMPTY_MAP": return .object(DVLCollections.newMap(vm))
        default: return .nullObject
        }
    case "Lkotlin/text/Regex;":
        if field == "Companion" { return .object(vm.newObject("Lkotlin/text/Regex$Companion;")) }
        return .nullObject
    default:
        if field == "Companion" || field == "INSTANCE" {
            let type = signature.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            if type.hasPrefix("L"), type.hasSuffix(";") {
                return .object(vm.newObject(type))
            }
        }
        return .nullObject
    }
}
