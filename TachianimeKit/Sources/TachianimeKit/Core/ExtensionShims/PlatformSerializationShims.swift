import Foundation

// MARK: - JSON state

final class PlatformJSONObjectState: @unchecked Sendable {
    var value: [String: JSONValue] = [:]
}

final class PlatformJSONArrayState: @unchecked Sendable {
    var value: [JSONValue] = []
}

final class PlatformJsonElementState: @unchecked Sendable {
    var value: JSONValue
    init(value: JSONValue) { self.value = value }
}

final class PlatformJsonBuilderState: @unchecked Sendable {
    var objectValue: [String: JSONValue]?
    var arrayValue: [JSONValue]?
}

private enum PlatformJsonFamily {
    case orgJSON
    case gson
    case kotlinx
}

private func jsonFamily(_ classDesc: String) -> PlatformJsonFamily {
    if classDesc.hasPrefix("Lcom/google/gson/") { return .gson }
    if classDesc.hasPrefix("Lkotlinx/serialization/json/") { return .kotlinx }
    return .orgJSON
}

private func jsonObjectState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformJSONObjectState {
    if let existing: PlatformJSONObjectState = vm.nativeObject(for: ref) { return existing }
    let state = PlatformJSONObjectState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func jsonArrayState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformJSONArrayState {
    if let existing: PlatformJSONArrayState = vm.nativeObject(for: ref) { return existing }
    let state = PlatformJSONArrayState()
    vm.setNativeObject(state, for: ref)
    return state
}

private func jsonElementState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformJsonElementState? {
    vm.nativeObject(for: ref, as: PlatformJsonElementState.self)
}

private func parseJSONText(_ text: String) throws -> JSONValue {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
        throw DalvikError.runtime("JSON vide ou illisible.")
    }
    do {
        let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSONValue(any: value)
    } catch {
        throw DalvikError.runtime("JSON invalide : \(error.localizedDescription)")
    }
}

private func jsonArgumentValue(_ vm: DalvikVM, _ value: DVValue) -> JSONValue {
    if value.kind == DVKind.object, value.ref != 0 {
        if let state: PlatformJsonElementState = vm.nativeObject(for: value.ref) { return state.value }
    }
    return platformJSONValueFromVM(vm, value)
}

private func jsonInt(_ value: JSONValue) -> Int? { value.intValue }

private func jsonDouble(_ value: JSONValue) -> Double? { value.doubleValue }

private func jsonBool(_ value: JSONValue) -> Bool? { value.boolValue }

private func platformJsonElementRef(_ vm: DalvikVM, value: JSONValue, classDesc: String) -> UInt32 {
    let ref = vm.newObject(classDesc)
    vm.setNativeObject(PlatformJsonElementState(value: value), for: ref)
    return ref
}

private func elementClassFor(_ family: PlatformJsonFamily, value: JSONValue, object: Bool = false, array: Bool = false) -> String {
    switch family {
    case .gson:
        if case .object = value { return "Lcom/google/gson/JsonObject;" }
        if case .array = value { return "Lcom/google/gson/JsonArray;" }
        if case .null = value { return "Lcom/google/gson/JsonNull;" }
        return "Lcom/google/gson/JsonPrimitive;"
    case .kotlinx:
        if case .object = value { return "Lkotlinx/serialization/json/JsonObject;" }
        if case .array = value { return "Lkotlinx/serialization/json/JsonArray;" }
        if case .null = value { return "Lkotlinx/serialization/json/JsonNull;" }
        return "Lkotlinx/serialization/json/JsonPrimitive;"
    case .orgJSON:
        return "Lorg/json/JSONObject;"
    }
}

private func platformJsonValueRef(_ vm: DalvikVM, _ value: JSONValue, family: PlatformJsonFamily) -> DVValue {
    switch value {
    case let .object(dictionary):
        switch family {
        case .orgJSON:
            let ref = vm.newObject("Lorg/json/JSONObject;")
            let state = PlatformJSONObjectState()
            state.value = dictionary
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        case .gson, .kotlinx:
            return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
        }
    case let .array(items):
        switch family {
        case .orgJSON:
            let ref = vm.newObject("Lorg/json/JSONArray;")
            let state = PlatformJSONArrayState()
            state.value = items
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        case .gson, .kotlinx:
            return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
        }
    case let .string(text):
        if family == .orgJSON { return .object(vm.newString(text)) }
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
    case let .int(number):
        if family == .orgJSON { return .object(DVLSupport.boxInt(vm, Int32(truncatingIfNeeded: number))) }
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
    case let .double(number):
        if family == .orgJSON { return .object(DVLSupport.boxDouble(vm, number)) }
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
    case let .bool(flag):
        if family == .orgJSON { return .object(DVLSupport.boxBool(vm, flag)) }
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
    case .null:
        if family == .orgJSON { return .nullObject }
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
    }
}

private func jsonStringArg(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> String? {
    guard index < args.count else { return nil }
    let value = args[index]
    guard value.kind == DVKind.object, value.ref != 0 else { return nil }
    return vm.string(value.ref)
}

private func jsonRefArg(_ args: [DVValue], _ index: Int) -> UInt32 {
    guard index < args.count else { return 0 }
    let value = args[index]
    return value.kind == DVKind.object ? value.ref : 0
}

// MARK: - org.json

private func handleOrgJsonCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    if classDesc.contains("JSONObject") {
        let state: PlatformJSONObjectState
        if let existing: PlatformJSONObjectState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformJSONObjectState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "<init>":
            if let raw = jsonStringArg(vm, args, 0) {
                let parsed = try parseJSONText(raw)
                guard case let .object(dictionary) = parsed else {
                    throw DalvikError.runtime("JSONObject attend un objet JSON.")
                }
                state.value = dictionary
            } else {
                let mapRef = jsonRefArg(args, 0)
                if mapRef != 0, vm.nativeObject(for: mapRef, as: DVLMapState.self) != nil {
                    var dictionary: [String: JSONValue] = [:]
                    for entry in DVLCollections.mapEntries(vm, mapRef) {
                        let key = DVLSupport.string(vm, entry.key) ?? String(DVLSupport.unboxInt(vm, DVLSupport.asRef(entry.key)))
                        dictionary[key] = platformJSONValueFromVM(vm, entry.value)
                    }
                    state.value = dictionary
                }
            }
            return .void
        case "put", "putOpt", "accumulate":
            let key = jsonStringArg(vm, args, 0) ?? ""
            if args.count > 1, args[1].kind == DVKind.object, args[1].ref == 0 {
                if method == "putOpt" { return .object(receiver) }
                state.value.removeValue(forKey: key)
            } else {
                state.value[key] = args.count > 1 ? jsonArgumentValue(vm, args[1]) : .null
            }
            return .object(receiver)
        case "get", "getJSONObject", "getJSONArray", "getString", "getInt", "getLong", "getDouble", "getBoolean", "opt", "optString", "optJSONObject", "optJSONArray", "optInt", "optLong", "optDouble", "optBoolean":
            let key = jsonStringArg(vm, args, 0) ?? ""
            guard let raw = state.value[key], !isJSONNull(raw) else {
                if method.hasPrefix("opt") {
                    return args.count > 1 ? args[1] : .nullObject
                }
                throw DalvikError.runtime("Clé JSON absente : \(key)")
            }
            return try orgJsonValue(vm, raw, method: method, fallback: args.count > 1 ? args[1] : nil)
        case "has":
            let key = jsonStringArg(vm, args, 0) ?? ""
            return .bool(state.value[key] != nil)
        case "isNull":
            let key = jsonStringArg(vm, args, 0) ?? ""
            if let raw = state.value[key] { return .bool(isJSONNull(raw)) }
            return .bool(true)
        case "remove":
            let key = jsonStringArg(vm, args, 0) ?? ""
            let removed = state.value.removeValue(forKey: key)
            if let removed { return orgJsonValue(vm, removed) }
            return .nullObject
        case "keys":
            let keys = state.value.keys.sorted().map { DVValue.object(vm.newString($0)) }
            return .object(DVLCollections.newIterator(vm, items: keys))
        case "names":
            let keys = state.value.keys.sorted().map { DVValue.object(vm.newString($0)) }
            return .object(DVLCollections.newList(vm, keys))
        case "length", "size":
            return .int32(Int32(state.value.count))
        case "toString":
            return .object(vm.newString(platformJSONString(.object(state.value))))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("JSONArray") {
        let state: PlatformJSONArrayState
        if let existing: PlatformJSONArrayState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformJSONArrayState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "<init>":
            if let raw = jsonStringArg(vm, args, 0) {
                let parsed = try parseJSONText(raw)
                guard case let .array(items) = parsed else {
                    throw DalvikError.runtime("JSONArray attend un tableau JSON.")
                }
                state.value = items
            } else {
                let collectionRef = jsonRefArg(args, 0)
                if collectionRef != 0 {
                    let items = DVLCollections.elements(vm, collectionRef)
                    state.value = items.map { jsonArgumentValue(vm, $0) }
                }
            }
            return .void
        case "put":
            if args.count >= 2, args[0].kind == DVKind.int || args[0].kind == DVKind.short || args[0].kind == DVKind.byte {
                let index = Int(args[0].intValue)
                let value = jsonArgumentValue(vm, args[1])
                if index >= 0, index <= state.value.count {
                    state.value.insert(value, at: index)
                } else {
                    state.value.append(value)
                }
            } else if let first = args.first {
                state.value.append(jsonArgumentValue(vm, first))
            }
            return .object(receiver)
        case "get", "opt", "getString", "optString", "getInt", "optInt", "getLong", "optLong", "getDouble", "optDouble", "getBoolean", "optBoolean", "getJSONObject", "optJSONObject", "getJSONArray", "optJSONArray":
            let index = Int(args.first?.intValue ?? -1)
            guard index >= 0, index < state.value.count else {
                if method.hasPrefix("opt") {
                    return args.count > 1 ? args[1] : .nullObject
                }
                throw DalvikError.runtime("Index JSON hors limites : \(index)")
            }
            let raw = state.value[index]
            if method.hasPrefix("opt"), isJSONNull(raw) {
                return args.count > 1 ? args[1] : .nullObject
            }
            return try orgJsonValue(vm, raw, method: method, fallback: args.count > 1 ? args[1] : nil)
        case "length", "size":
            return .int32(Int32(state.value.count))
        case "isNull":
            let index = Int(args.first?.intValue ?? -1)
            guard index >= 0, index < state.value.count else { return .bool(true) }
            return .bool(isJSONNull(state.value[index]))
        case "remove":
            let index = Int(args.first?.intValue ?? -1)
            guard index >= 0, index < state.value.count else { return .nullObject }
            let removed = state.value.remove(at: index)
            return orgJsonValue(vm, removed)
        case "toString":
            return .object(vm.newString(platformJSONString(.array(state.value))))
        case "iterator":
            let items = state.value.map { orgJsonValue(vm, $0) }
            return .object(DVLCollections.newIterator(vm, items: items))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

private func isJSONNull(_ value: JSONValue) -> Bool {
    if case .null = value { return true }
    return false
}

private func orgJsonValue(_ vm: DalvikVM, _ value: JSONValue, method: String = "get", fallback: DVValue? = nil) -> DVValue {
    switch method {
    case "getString", "optString":
        if case .null = value { return fallback ?? .nullObject }
        if let text = value.stringValue { return .object(vm.newString(text)) }
        return fallback ?? .object(vm.newString(platformJSONString(value)))
    case "getInt", "optInt":
        if let number = jsonInt(value) { return .int32(Int32(truncatingIfNeeded: number)) }
        return fallback ?? .int32(0)
    case "getLong", "optLong":
        if let number = value.longFromJSON { return .long(number) }
        return fallback ?? .long(0)
    case "getDouble", "optDouble":
        if let number = jsonDouble(value) { return .double(number) }
        return fallback ?? .double(0)
    case "getBoolean", "optBoolean":
        if let flag = jsonBool(value) { return .bool(flag) }
        return fallback ?? .bool(false)
    case "getJSONObject", "optJSONObject":
        if case let .object(dictionary) = value {
            let ref = vm.newObject("Lorg/json/JSONObject;")
            let state = PlatformJSONObjectState()
            state.value = dictionary
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        }
        return fallback ?? .nullObject
    case "getJSONArray", "optJSONArray":
        if case let .array(items) = value {
            let ref = vm.newObject("Lorg/json/JSONArray;")
            let state = PlatformJSONArrayState()
            state.value = items
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        }
        return fallback ?? .nullObject
    default:
        return platformVMValueFromJSON(vm, value)
    }
}

private extension JSONValue {
    var longFromJSON: Int64? {
        switch self {
        case let .int(number): return Int64(number)
        case let .double(number): return Int64(number)
        case let .string(text): return Int64(text)
        case let .bool(flag): return flag ? 1 : 0
        default: return nil
        }
    }
}

// MARK: - Gson / kotlinx element accessors

private func handleJsonElementAccess(
    vm: DalvikVM,
    family: PlatformJsonFamily,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let state: PlatformJsonElementState
    if let existing = jsonElementState(vm, receiver) {
        state = existing
    } else if receiver == 0, jsonRefArg(args, 0) != 0, let existing = jsonElementState(vm, jsonRefArg(args, 0)) {
        state = existing
    } else {
        throw DalvikError.runtime("Élément JSON non initialisé.")
    }
    let value = state.value
    switch method {
    case "getAsString", "content", "contentOrNull", "getString":
        if let text = value.stringValue { return .object(vm.newString(text)) }
        if case .null = value {
            if method == "contentOrNull" { return .nullObject }
            if method == "content" { throw DalvikError.runtime("Élément JSON absent.") }
            return .nullObject
        }
        return .object(vm.newString(platformJSONString(value)))
    case "getAsInt", "int":
        if let number = jsonInt(value) { return .int32(Int32(truncatingIfNeeded: number)) }
        throw DalvikError.runtime("La valeur JSON n'est pas un entier.")
    case "intOrNull":
        if let number = jsonInt(value) { return .object(DVLSupport.boxInt(vm, Int32(truncatingIfNeeded: number))) }
        return .nullObject
    case "getAsLong", "long":
        if let number = value.longFromJSON { return .long(number) }
        throw DalvikError.runtime("La valeur JSON n'est pas un entier long.")
    case "longOrNull":
        if let number = value.longFromJSON { return .object(DVLSupport.boxLong(vm, number)) }
        return .nullObject
    case "getAsDouble", "double", "getAsFloat", "float":
        if let number = jsonDouble(value) {
            if method == "getAsFloat" || method == "float" { return .float(Float(number)) }
            return .double(number)
        }
        throw DalvikError.runtime("La valeur JSON n'est pas un nombre.")
    case "doubleOrNull", "floatOrNull":
        if let number = jsonDouble(value) {
            if method == "floatOrNull" { return .object(DVLSupport.boxFloat(vm, Float(number))) }
            return .object(DVLSupport.boxDouble(vm, number))
        }
        return .nullObject
    case "getAsBoolean", "boolean":
        if let flag = jsonBool(value) { return .bool(flag) }
        throw DalvikError.runtime("La valeur JSON n'est pas un booléen.")
    case "booleanOrNull":
        if let flag = jsonBool(value) { return .object(DVLSupport.boxBool(vm, flag)) }
        return .nullObject
    case "isString":
        if case .string = value { return .bool(true) }
        return .bool(false)
    case "isJsonObject", "isObject":
        if case .object = value { return .bool(true) }
        return .bool(false)
    case "isJsonArray", "isArray":
        if case .array = value { return .bool(true) }
        return .bool(false)
    case "isJsonPrimitive", "isPrimitive":
        switch value {
        case .string, .int, .double, .bool: return .bool(true)
        default: return .bool(false)
        }
    case "isJsonNull", "isNull":
        if case .null = value { return .bool(true) }
        return .bool(false)
    case "getAsJsonObject", "jsonObject", "getAsJsonArray", "jsonArray", "getAsJsonPrimitive", "jsonPrimitive", "getAsJsonNull":
        let wantsObject = method.contains("Object")
        let wantsArray = method.contains("Array")
        let wantsPrimitive = method.contains("Primitive")
        let wantsNull = method.contains("Null")
        if wantsObject, case .object = value {} else if wantsObject { throw DalvikError.runtime("La valeur JSON n'est pas un objet.") }
        if wantsArray, case .array = value {} else if wantsArray { throw DalvikError.runtime("La valeur JSON n'est pas un tableau.") }
        if wantsPrimitive, case .object = value { throw DalvikError.runtime("La valeur JSON n'est pas une primitive.") }
        if wantsPrimitive, case .array = value { throw DalvikError.runtime("La valeur JSON n'est pas une primitive.") }
        if wantsNull, case .null = value {} else if wantsNull { throw DalvikError.runtime("La valeur JSON n'est pas nulle.") }
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(family, value: value)))
    case "getAsNumber", "number":
        switch value {
        case let .int(number): return .object(DVLSupport.boxInt(vm, Int32(truncatingIfNeeded: number)))
        case let .double(number): return .object(DVLSupport.boxDouble(vm, number))
        case let .string(text): return .object(DVLSupport.boxDouble(vm, Double(text) ?? 0))
        default: return .object(DVLSupport.boxInt(vm, 0))
        }
    case "toString":
        if case let .string(text) = value, classDesc.contains("Primitive") {
            return .object(vm.newString(text))
        }
        return .object(vm.newString(platformJSONString(value)))
    case "size":
        switch value {
        case let .object(dictionary): return .int32(Int32(dictionary.count))
        case let .array(items): return .int32(Int32(items.count))
        default: return .int32(0)
        }
    case "has", "containsKey":
        let key = jsonStringArg(vm, args, 0) ?? ""
        if case let .object(dictionary) = value { return .bool(dictionary[key] != nil) }
        return .bool(false)
            case "get", "getOrNull":
        if case let .object(dictionary) = value {
            let key = jsonStringArg(vm, args, 0) ?? ""
            guard let item = dictionary[key] else { return .nullObject }
            return platformJsonValueRef(vm, item, family: family)
        }
        if case let .array(items) = value {
            let index = Int(args.first?.intValue ?? -1)
            guard index >= 0, index < items.count else { return .nullObject }
            return platformJsonValueRef(vm, items[index], family: family)
        }
        return .nullObject
    case "keys", "keySet":
        guard case let .object(dictionary) = value else { return .object(DVLCollections.newSet(vm, [])) }
        return .object(DVLCollections.newSet(vm, dictionary.keys.map { DVValue.object(vm.newString($0)) }))
    case "entries", "entrySet":
        guard case let .object(dictionary) = value else { return .object(DVLCollections.newSet(vm, [])) }
        var entries: [DVValue] = []
        for (key, item) in dictionary {
            let valueRef = platformJsonValueRef(vm, item, family: family)
            if valueRef.kind == DVKind.object, valueRef.ref != 0 {
                let entry = DVLCollections.newEntry(vm, key: .object(vm.newString(key)), value: .object(valueRef.ref))
                entries.append(.object(entry))
            }
        }
        return .object(DVLCollections.newSet(vm, entries))
    case "iterator", "toList":
        if case let .array(items) = value {
            let refs = items.map { platformJsonValueRef(vm, $0, family: family) }
            if method == "toList" { return .object(DVLCollections.newList(vm, refs)) }
            return .object(DVLCollections.newIterator(vm, items: refs))
        }
        if case let .object(dictionary) = value {
            let refs = dictionary.map { key, item -> DVValue in
                let valueRef = platformJsonValueRef(vm, item, family: family)
                if valueRef.kind == DVKind.object, valueRef.ref != 0 {
                    return .object(DVLCollections.newEntry(vm, key: .object(vm.newString(key)), value: .object(valueRef.ref)))
                }
                return .nullObject
            }
            return .object(DVLCollections.newIterator(vm, items: refs))
        }
        return .object(DVLCollections.newIterator(vm, items: []))
    case "add":
        return .object(receiver)
    case "remove":
        return .nullObject
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - kotlinx builders

private func handleKotlinxBuilder(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let state: PlatformJsonBuilderState
    if let existing: PlatformJsonBuilderState = vm.nativeObject(for: receiver) {
        state = existing
    } else {
        let fresh = PlatformJsonBuilderState()
        if classDesc.contains("Array") { fresh.arrayValue = [] } else { fresh.objectValue = [:] }
        vm.setNativeObject(fresh, for: receiver)
        state = fresh
    }
    switch method {
    case "<init>":
        return .void
    case "put", "putJsonObject", "putJsonArray":
        let key = jsonStringArg(vm, args, 0) ?? ""
        var objectValue = state.objectValue ?? [:]
        if method == "putJsonObject" || method == "putJsonArray" {
            let lambdaRef = jsonRefArg(args, 1)
            let isArray = method == "putJsonArray"
            let nested = try runJsonBuilder(vm: vm, lambdaRef: lambdaRef, isArray: isArray)
            objectValue[key] = nested
        } else {
            objectValue[key] = args.count > 1 ? jsonArgumentValue(vm, args[1]) : .null
        }
        state.objectValue = objectValue
        return .object(receiver)
    case "add", "addJsonObject", "addJsonArray":
        var items = state.arrayValue ?? []
        if method == "addJsonObject" || method == "addJsonArray" {
            let lambdaRef = jsonRefArg(args, 0)
            items.append(try runJsonBuilder(vm: vm, lambdaRef: lambdaRef, isArray: method == "addJsonArray"))
        } else if let first = args.first {
            items.append(jsonArgumentValue(vm, first))
        }
        state.arrayValue = items
        return .object(receiver)
    case "remove":
        let key = jsonStringArg(vm, args, 0) ?? ""
        state.objectValue?.removeValue(forKey: key)
        return .void
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)")
    }
}

private func runJsonBuilder(vm: DalvikVM, lambdaRef: UInt32, isArray: Bool) throws -> JSONValue {
    let builderClass = isArray ? "Lkotlinx/serialization/json/JsonArrayBuilder;" : "Lkotlinx/serialization/json/JsonObjectBuilder;"
    let builderRef = vm.newObject(builderClass)
    let builderState = PlatformJsonBuilderState()
    if isArray { builderState.arrayValue = [] } else { builderState.objectValue = [:] }
    vm.setNativeObject(builderState, for: builderRef)
    if lambdaRef != 0 {
        _ = try DVLInvoke.callMethod(vm, lambdaRef, methods: ["invoke"], args: [.object(builderRef)])
    }
    if isArray {
        return .array(builderState.arrayValue ?? [])
    }
    return .object(builderState.objectValue ?? [:])
}

// MARK: - Gson DTO mapping

private func gsonTargetDescriptor(_ vm: DalvikVM, _ args: [DVValue]) -> String? {
    for value in args {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        let className = vm.className(value.ref) ?? ""
        if className.contains("Class;") {
            if let name = vm.fieldString(value.ref, "name"), !name.isEmpty {
                if name.hasPrefix("L") || name.hasPrefix("[") { return name }
                return "L" + name.replacingOccurrences(of: ".", with: "/") + ";"
            }
        }
    }
    return nil
}

private func gsonNaturalValue(_ vm: DalvikVM, _ value: JSONValue) -> DVValue {
    switch value {
    case let .string(text):
        return .object(vm.newString(text))
    case let .int(number):
        if number >= Int(Int32.min), number <= Int(Int32.max) { return .int32(Int32(number)) }
        return .long(Int64(number))
    case let .double(number):
        return .double(number)
    case let .bool(flag):
        return .bool(flag)
    case .null:
        return .nullObject
    case let .array(items):
        return .object(DVLCollections.newList(vm, items.map { gsonNaturalValue(vm, $0) }))
    case let .object(dictionary):
        let mapRef = DVLCollections.newMap(vm)
        for (key, item) in dictionary {
            DVLCollections.setEntry(vm, mapRef, key: .object(vm.newString(key)), value: gsonNaturalValue(vm, item))
        }
        return .object(mapRef)
    }
}

private func gsonMapValue(_ vm: DalvikVM, _ value: JSONValue, descriptor: String) -> DVValue {
    var desc = descriptor
    if !desc.hasPrefix("L") && !desc.hasPrefix("[") && desc.contains(".") {
        desc = "L" + desc.replacingOccurrences(of: ".", with: "/") + ";"
    }
    if desc == "Ljava/lang/String;" {
        if case let .string(text) = value { return .object(vm.newString(text)) }
        return .object(vm.newString(platformJSONString(value)))
    }
    if desc == "Ljava/lang/Integer;" || desc == "I" {
        return .int32(Int32(truncatingIfNeeded: value.intValue ?? 0))
    }
    if desc == "Ljava/lang/Long;" || desc == "J" {
        return .long(value.intValue.map { Int64($0) } ?? Int64(value.doubleValue ?? 0))
    }
    if desc == "Ljava/lang/Boolean;" || desc == "Z" {
        return .bool(value.boolValue ?? false)
    }
    if desc == "Ljava/lang/Double;" || desc == "D" {
        return .double(value.doubleValue ?? 0)
    }
    if desc.contains("List;") || desc.contains("ArrayList;") || desc.contains("Collection;") || desc.contains("Set;") {
        if case let .array(items) = value {
            let mapped = items.map { gsonNaturalValue(vm, $0) }
            return .object(desc.contains("Set") ? DVLCollections.newSet(vm, mapped) : DVLCollections.newList(vm, mapped))
        }
        return .nullObject
    }
    if desc.hasPrefix("[") {
        if case let .array(items) = value {
            let ref = vm.newObjectArray(items.count)
            for (index, item) in items.enumerated() {
                _ = vm.setArrayValue(ref, index, gsonNaturalValue(vm, item))
            }
            return .object(ref)
        }
        return .nullObject
    }
    if desc.contains("Map;") {
        if case let .object(dictionary) = value {
            let mapRef = DVLCollections.newMap(vm)
            for (key, item) in dictionary {
                DVLCollections.setEntry(vm, mapRef, key: .object(vm.newString(key)), value: gsonNaturalValue(vm, item))
            }
            return .object(mapRef)
        }
        return .nullObject
    }
    if desc.hasPrefix("Ljava/") || desc.hasPrefix("Lkotlin/") || desc.hasPrefix("Landroid/") {
        return gsonNaturalValue(vm, value)
    }
    if desc.hasPrefix("L") && desc.hasSuffix(";") {
        let ref = vm.newObject(desc)
        if case let .object(dictionary) = value {
            for (key, item) in dictionary {
                vm.setFieldValue(ref, key, gsonNaturalValue(vm, item))
            }
        }
        return .object(ref)
    }
    return gsonNaturalValue(vm, value)
}

// MARK: - Gson / kotlinx dispatch

private func handleSerializationCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue]
) throws -> DVValue {
    let family = jsonFamily(classDesc)

    if family == .gson {
        if classDesc.contains("JsonParser") {
            if method == "parseString" || method == "parse" {
                let raw = jsonStringArg(vm, args, 0) ?? ""
                let parsed = try parseJSONText(raw)
                return .object(platformJsonElementRef(vm, value: parsed, classDesc: elementClassFor(.gson, value: parsed)))
            }
            if method == "<init>" { return .void }
        }
        if classDesc.contains("GsonBuilder") {
            if method == "create" {
                return .object(vm.newObject("Lcom/google/gson/Gson;"))
            }
            return receiver != 0 ? .object(receiver) : .void
        }
        if classDesc.contains("Gson;") {
            switch method {
            case "<init>":
                return .void
            case "fromJson":
                let raw = jsonStringArg(vm, args, 0)
                    ?? args.compactMap { value -> String? in
                        guard value.kind == DVKind.object, value.ref != 0 else { return nil }
                        if let text = vm.string(value.ref) { return text }
                        if let element = jsonElementState(vm, value.ref) { return platformJSONString(element.value) }
                        return nil
                    }.first ?? ""
                let parsed = try parseJSONText(raw)
                let targetRef = jsonRefArg(args, 0)
                if targetRef != 0, family == .gson, let element = jsonElementState(vm, targetRef) {
                    element.value = parsed
                    return .void
                }
                if let descriptor = gsonTargetDescriptor(vm, args), descriptor != "Ljava/lang/String;", !descriptor.contains("JsonElement"), !descriptor.contains("JsonObject"), !descriptor.contains("JsonArray") {
                    return gsonMapValue(vm, parsed, descriptor: descriptor)
                }
                return .object(platformJsonElementRef(vm, value: parsed, classDesc: elementClassFor(.gson, value: parsed)))
            case "toJson":
                if let elementRef = args.compactMap({ value -> UInt32? in
                    value.kind == DVKind.object ? value.ref : nil
                }).compactMap({ jsonElementState(vm, $0) }).first {
                    return .object(vm.newString(platformJSONString(elementRef.value)))
                }
                if let first = args.first {
                    return .object(vm.newString(platformJSONString(jsonArgumentValue(vm, first))))
                }
                return .object(vm.newString("null"))
            default:
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }
        if classDesc.contains("JsonObject") || classDesc.contains("JsonArray") || classDesc.contains("JsonElement") || classDesc.contains("JsonPrimitive") || classDesc.contains("JsonNull") {
            if method == "<init>" {
                if receiver != 0, jsonElementState(vm, receiver) == nil {
                    let value: JSONValue
                    if classDesc.contains("JsonObject") || classDesc.contains("JsonArray") {
                        let valueArg = args.first.flatMap { arg -> JSONValue? in
                            if let elementRef = arg.kind == DVKind.object ? Optional(arg.ref) : nil, let element = jsonElementState(vm, elementRef) {
                                return element.value
                            }
                            return nil
                        }
                        value = valueArg ?? (classDesc.contains("JsonArray") ? .array([]) : .object([:]))
                    } else if classDesc.contains("JsonPrimitive") {
                        value = args.first.map { jsonArgumentValue(vm, $0) } ?? .null
                    } else {
                        value = .null
                    }
                    vm.setNativeObject(PlatformJsonElementState(value: value), for: receiver)
                }
                return .void
            }
            return try handleJsonElementAccess(vm: vm, family: .gson, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }

    // kotlinx.serialization.json
    if classDesc.contains("Builder") {
        return try handleKotlinxBuilder(vm: vm, classDesc: classDesc, method: method, receiver: receiver, args: args)
    }
    if classDesc.contains("JsonElementBuildersKt") || classDesc.contains("JsonElementBuilders") {
        let base = method.hasSuffix("$default") ? String(method.dropLast("$default".count)) : method
        if base == "buildJsonObject" || base == "buildJsonArray" {
            var lambdaRef = jsonRefArg(args, 0)
            if let candidate = args.first(where: { value in
                value.kind == DVKind.object && value.ref != 0 && vm.className(value.ref) != nil && vm.string(value.ref) == nil
            }) {
                lambdaRef = candidate.ref
            }
            let value = try runJsonBuilder(vm: vm, lambdaRef: lambdaRef, isArray: base == "buildJsonArray")
            return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(.kotlinx, value: value)))
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
    if method == "<sget>" {
        if classDesc.contains("Json") {
            return .object(vm.newObject("Lkotlinx/serialization/json/Json;"))
        }
        throw DalvikError.methodNotFound("\(classDesc)-><sget>(\(signature))")
    }
    if receiver != 0, jsonElementState(vm, receiver) != nil {
        return try handleJsonElementAccess(vm: vm, family: .kotlinx, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    if receiver == 0, jsonRefArg(args, 0) != 0, jsonElementState(vm, jsonRefArg(args, 0)) != nil {
        return try handleJsonElementAccess(vm: vm, family: .kotlinx, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    if classDesc.contains("Json;") || classDesc.contains("Json$Default") || classDesc.contains("JsonKt") || classDesc.contains("JsonImpl") {
        switch method {
        case "<init>", "<clinit>":
            return .void
        case "parseToJsonElement":
            let raw = jsonStringArg(vm, args, 0) ?? ""
            let parsed = try parseJSONText(raw)
            return .object(platformJsonElementRef(vm, value: parsed, classDesc: elementClassFor(.kotlinx, value: parsed)))
        case "encodeToString":
            if let elementRef = args.compactMap({ value -> UInt32? in value.kind == DVKind.object ? value.ref : nil }).compactMap({ jsonElementState(vm, $0) }).first {
                return .object(vm.newString(platformJSONString(elementRef.value)))
            }
            if args.count == 1, let first = args.first, let element = jsonElementState(vm, first.ref) {
                return .object(vm.newString(platformJSONString(element.value)))
            }
            throw DalvikError.unsupported("encodage kotlinx.serialization avec sérialiseur généré")
        case "encodeToJsonElement":
            if let elementRef = args.compactMap({ value -> UInt32? in value.kind == DVKind.object ? value.ref : nil }).compactMap({ jsonElementState(vm, $0) }).first {
                return .object(platformJsonElementRef(vm, value: elementRef.value, classDesc: elementClassFor(.kotlinx, value: elementRef.value)))
            }
            throw DalvikError.unsupported("encodage kotlinx.serialization avec sérialiseur généré")
        case "decodeFromString":
            throw DalvikError.unsupported("désérialisation kotlinx.serialization vers une classe générée")
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }
    if method == "JsonPrimitive" || (classDesc.contains("JsonPrimitive") && (method == "<init>" || method == "jsonPrimitive")) {
        let value: JSONValue
        if method == "<init>" {
            if receiver == 0 { return .void }
            value = args.first.map { jsonArgumentValue(vm, $0) } ?? .null
            vm.setNativeObject(PlatformJsonElementState(value: value), for: receiver)
            return .void
        }
        if let existing = jsonElementState(vm, receiver), receiver != 0, method == "jsonPrimitive" {
            return .object(platformJsonElementRef(vm, value: existing.value, classDesc: elementClassFor(.kotlinx, value: existing.value)))
        }
        value = args.first.map { jsonArgumentValue(vm, $0) } ?? .null
        return .object(platformJsonElementRef(vm, value: value, classDesc: elementClassFor(.kotlinx, value: value)))
    }
    if classDesc.contains("JsonObject") || classDesc.contains("JsonArray") || classDesc.contains("JsonElement") || classDesc.contains("JsonPrimitive") || classDesc.contains("JsonNull") || method == "jsonObject" || method == "jsonArray" || method == "jsonPrimitive" {
        if method == "<init>" {
            if receiver != 0, jsonElementState(vm, receiver) == nil {
                let value: JSONValue = classDesc.contains("JsonArray") ? .array([]) : (classDesc.contains("JsonObject") ? .object([:]) : .null)
                vm.setNativeObject(PlatformJsonElementState(value: value), for: receiver)
            }
            return .void
        }
        return try handleJsonElementAccess(vm: vm, family: .kotlinx, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

func installSerializationShims(registry: DalvikShimRegistry) {
    registry.register(prefix: "Lorg/json/") { vm, classDesc, method, signature, receiver, args in
        try handleOrgJsonCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.register(prefix: "Lcom/google/gson/") { vm, classDesc, method, signature, receiver, args in
        try handleSerializationCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.register(prefix: "Lkotlinx/serialization/json/") { vm, classDesc, method, signature, receiver, args in
        try handleSerializationCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }
    registry.registerFallback { vm, classDesc, method, signature, receiver, args in
        if method == "JsonPrimitive" || method == "buildJsonObject" || method == "buildJsonArray" || method == "jsonObject" || method == "jsonArray" || method == "jsonPrimitive" {
            return try handleSerializationCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}
