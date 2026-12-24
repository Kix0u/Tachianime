import Foundation

// MARK: - Shared state

final class PlatformPrefEditorState: @unchecked Sendable {
    enum Operation {
        case put(String, JSONValue)
        case remove(String)
        case clear
    }

    var operations: [Operation] = []
}

final class PlatformUriState: @unchecked Sendable {
    var value: String
    var components: URLComponents?

    init(value: String) {
        self.value = value
        self.components = URLComponents(string: value)
    }

    init(components: URLComponents) {
        self.components = components
        self.value = components.string ?? ""
    }

    func refresh() {
        value = components?.string ?? value
    }
}

final class PlatformByteOutputState: @unchecked Sendable {
    var data = Data()
}

final class PlatformByteInputState: @unchecked Sendable {
    var data: Data
    var position: Int = 0

    init(data: Data) {
        self.data = data
    }
}

final class PlatformFileState: @unchecked Sendable {
    let path: String
    init(path: String) { self.path = path }
}

// MARK: - Shared helpers

func platformSharedPreferencesRef(_ vm: DalvikVM) -> UInt32 {
    vm.newObject("Landroid/content/SharedPreferences;")
}

func platformStringResult(_ vm: DalvikVM, _ text: String?) -> DVValue {
    guard let text else { return .nullObject }
    return .object(vm.newString(text))
}

func platformVMValueFromJSON(_ vm: DalvikVM, _ value: JSONValue) -> DVValue {
    switch value {
    case let .string(text):
        return .object(vm.newString(text))
    case let .int(number):
        return .object(DVLSupport.boxInt(vm, Int32(truncatingIfNeeded: number)))
    case let .double(number):
        return .object(DVLSupport.boxDouble(vm, number))
    case let .bool(flag):
        return .object(DVLSupport.boxBool(vm, flag))
    case let .array(items):
        return .object(DVLCollections.newList(vm, items.map { platformVMValueFromJSON(vm, $0) }))
    case let .object(dictionary):
        let mapRef = DVLCollections.newMap(vm)
        for (key, item) in dictionary {
            DVLCollections.setEntry(vm, mapRef, key: .object(vm.newString(key)), value: platformVMValueFromJSON(vm, item))
        }
        return .object(mapRef)
    case .null:
        return .nullObject
    }
}

func platformJSONValueFromVM(_ vm: DalvikVM, _ value: DVValue) -> JSONValue {
    switch value.kind {
    case DVKind.void:
        return .null
    case DVKind.long:
        return .int(Int(value.longValue))
    case DVKind.float:
        return .double(Double(value.floatValue))
    case DVKind.double:
        return .double(value.doubleValue)
    case DVKind.boolean:
        return .bool(value.boolValue)
    case DVKind.byte, DVKind.char, DVKind.short, DVKind.int:
        return .int(Int(value.intValue))
    case DVKind.object:
        guard value.ref != 0 else { return .null }
        if let text = vm.string(value.ref) { return .string(text) }
        if let state: PlatformJSONObjectState = vm.nativeObject(for: value.ref) { return .object(state.value) }
        if let state: PlatformJSONArrayState = vm.nativeObject(for: value.ref) { return .array(state.value) }
        if let state: PlatformJsonElementState = vm.nativeObject(for: value.ref) { return state.value }
        if DVLSupport.isBoxedClass(vm.className(value.ref) ?? "") {
            if let raw = vm.fieldValue(value.ref, "value") { return platformJSONValueFromVM(vm, raw) }
        }
        if vm.isArray(value.ref) {
            var items: [JSONValue] = []
            for index in 0..<vm.arrayLength(value.ref) {
                items.append(platformJSONValueFromVM(vm, vm.arrayValue(value.ref, index) ?? .nullObject))
            }
            return .array(items)
        }
        if let list: DVLListState = vm.nativeObject(for: value.ref) {
            return .array(list.items.map { platformJSONValueFromVM(vm, $0) })
        }
        if let map: DVLMapState = vm.nativeObject(for: value.ref) {
            var dictionary: [String: JSONValue] = [:]
            for entry in map.entries {
                let key = DVLSupport.string(vm, entry.key) ?? String(DVLSupport.unboxInt(vm, DVLSupport.asRef(entry.key)))
                dictionary[key] = platformJSONValueFromVM(vm, entry.value)
            }
            return .object(dictionary)
        }
        return .string(vm.string(value.ref) ?? "")
    default:
        return .null
    }
}

func platformJSONString(_ value: JSONValue) -> String {
    if case let .string(text) = value {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(text), let encoded = String(data: data, encoding: .utf8) {
            return encoded
        }
        return "\"\(text)\""
    }
    if let data = try? JSONSerialization.data(withJSONObject: value.anyValue, options: [.fragmentsAllowed]),
       let text = String(data: data, encoding: .utf8) {
        return text
    }
    return "null"
}

// MARK: - String array helper

private func platformStringsFromVM(_ vm: DalvikVM, _ value: DVValue) -> [String] {
    guard value.kind == DVKind.object, value.ref != 0 else { return [] }
    if let text = vm.string(value.ref) { return [text] }
    if vm.isArray(value.ref) {
        return (0..<vm.arrayLength(value.ref)).compactMap { vm.arrayString(value.ref, $0) }
    }
    return DVLCollections.elements(vm, value.ref).compactMap { DVLSupport.string(vm, $0) }
}

// MARK: - Android dispatch

private func handleAndroidCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue],
    host: DalvikShimHost
) throws -> DVValue {
    if classDesc.contains("SharedPreferences$Editor") || classDesc.contains("SharedPreferencesEditor") {
        let state: PlatformPrefEditorState
        if let existing: PlatformPrefEditorState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformPrefEditorState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "<init>":
            return .void
        case "putString":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let value = DVLSupport.stringArg(vm, args, 1) ?? ""
            state.operations.append(.put(key, .string(value)))
            return .object(receiver)
        case "putInt":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            state.operations.append(.put(key, .int(Int(DVLSupport.int(args, 1)))))
            return .object(receiver)
        case "putLong":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            state.operations.append(.put(key, .int(Int(DVLSupport.long(args, 1)))))
            return .object(receiver)
        case "putFloat":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let raw = args.count > 1 ? args[1].floatValue : 0
            state.operations.append(.put(key, .double(Double(raw))))
            return .object(receiver)
        case "putBoolean":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            state.operations.append(.put(key, .bool(DVLSupport.bool(args, 1))))
            return .object(receiver)
        case "putStringSet":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let strings = args.count > 1 ? platformStringsFromVM(vm, args[1]) : []
            state.operations.append(.put(key, .array(strings.map { .string($0) })))
            return .object(receiver)
        case "remove":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            state.operations.append(.remove(key))
            return .object(receiver)
        case "clear":
            state.operations.append(.clear)
            return .object(receiver)
        case "apply":
            for operation in state.operations { apply(operation, host: host) }
            state.operations.removeAll()
            return .void
        case "commit":
            for operation in state.operations { apply(operation, host: host) }
            state.operations.removeAll()
            return .bool(true)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("SharedPreferences") {
        let prefs = host.preferences
        switch method {
        case "<init>":
            return .void
        case "getString":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            if let value = prefs.value(forKey: key) {
                return platformStringResult(vm, value.stringValue)
            }
            return args.count > 1 ? args[1] : .nullObject
        case "getInt":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let fallback = args.count > 1 ? args[1].intValue : 0
            if let value = prefs.value(forKey: key), let parsed = value.intValue { return .int32(Int32(parsed)) }
            return .int32(fallback)
        case "getLong":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let fallback = args.count > 1 ? args[1].longValue : 0
            if let value = prefs.value(forKey: key) {
                if let parsed = value.intValue { return .long(Int64(parsed)) }
                if let parsed = value.doubleValue { return .long(Int64(parsed)) }
                if let text = value.stringValue, let parsed = Int64(text) { return .long(parsed) }
            }
            return .long(fallback)
        case "getFloat":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let fallback = args.count > 1 ? args[1].floatValue : 0
            if let value = prefs.value(forKey: key), let parsed = value.doubleValue { return .float(Float(parsed)) }
            return .float(fallback)
        case "getBoolean":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let fallback = args.count > 1 ? args[1].boolValue : false
            if let value = prefs.value(forKey: key), let parsed = value.boolValue { return .bool(parsed) }
            return .bool(fallback)
        case "getStringSet":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            if let value = prefs.value(forKey: key), let strings = value.stringArrayValue {
                return .object(DVLCollections.newSet(vm, strings.map { DVValue.object(vm.newString($0)) }))
            }
            return args.count > 1 ? args[1] : .nullObject
        case "contains":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            return .bool(prefs.value(forKey: key) != nil)
        case "getAll":
            let mapRef = DVLCollections.newMap(vm)
            for (key, value) in prefs.all() {
                DVLCollections.setEntry(vm, mapRef, key: .object(vm.newString(key)), value: platformVMValueFromJSON(vm, value))
            }
            return .object(mapRef)
        case "edit":
            return .object(vm.newObject("Landroid/content/SharedPreferences$Editor;"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("PreferenceManager") {
        switch method {
        case "<init>":
            return .void
        case "getDefaultSharedPreferences":
            return .object(platformSharedPreferencesRef(vm))
        case "getDefaultSharedPreferencesName":
            return .object(vm.newString("app.tachianime.extension.\(host.extensionId)"))
        case "setDefaultValues", "setSharedPreferencesName", "setSharedPreferencesMode", "setStorageDefault":
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Activity;") {
        switch method {
        case "<init>":
            return .void
        case "finish", "onCreate", "onStart", "onResume", "onPause", "onStop", "onDestroy", "setContentView", "runOnUiThread":
            return .void
        case "getIntent":
            return .object(vm.newObject("Landroid/content/Intent;"))
        default:
            break
        }
    }

    if classDesc.contains("Toast;") {
        switch method {
        case "makeText":
            return .object(vm.newObject("Landroid/widget/Toast;"))
        case "show", "cancel", "setGravity", "setMargin", "setView", "setDuration", "<init>":
            return .void
        case "getView":
            return .object(vm.newObject("Landroid/view/View;"))
        default:
            return .void
        }
    }

    if classDesc.contains("android/view/View;") || classDesc.contains("android/widget/TextView;") {
        switch method {
        case "<init>":
            return .void
        case "findViewById", "getRootView":
            return receiver != 0 ? .object(receiver) : .nullObject
        case "getError":
            return vm.fieldString(receiver, "error").map { .object(vm.newString($0)) } ?? .nullObject
        case "setError":
            vm.setFieldString(receiver, "error", DVLSupport.stringArg(vm, args, 0))
            return .void
        case "setEnabled", "setText", "setHint", "setInputType", "setVisibility", "setBackgroundColor", "setPadding", "setTextSize", "setSingleLine", "addTextChangedListener", "setOnClickListener", "setOnFocusChangeListener", "setImeOptions", "setMaxLines", "setGravity", "requestFocus", "setTextColor":
            return .void
        case "getText":
            return vm.fieldString(receiver, "text").map { .object(vm.newString($0)) } ?? .object(vm.newString(""))
        case "getVisibility":
            return .int32(0)
        case "isEnabled":
            return .bool(true)
        default:
            return .void
        }
    }

    if classDesc.contains("BitmapFactory") {
        if method == "decodeStream" || method == "decodeByteArray" || method == "decodeFile" || method == "decodeResource" {
            return .nullObject
        }
        return .nullObject
    }

    if classDesc.contains("MediaMetadataRetriever") {
        switch method {
        case "<init>":
            return .void
        case "extractMetadata":
            return .nullObject
        case "release", "setDataSource":
            return .void
        default:
            return .nullObject
        }
    }

    if classDesc.contains("Context;") || classDesc.contains("ContextWrapper;") || classDesc.contains("Application;") {
        switch method {
        case "<init>":
            return .void
        case "getSharedPreferences":
            return .object(platformSharedPreferencesRef(vm))
        case "getApplicationContext":
            return receiver == 0 ? .object(vm.newObject(classDesc)) : .object(receiver)
        case "getPackageName":
            return .object(vm.newString("app.tachianime.ios"))
        case "getFilesDir", "getCacheDir", "getExternalFilesDir":
            return .object(vm.newString(NSTemporaryDirectory()))
        case "getResources", "getPackageManager", "getAssets":
            return .nullObject
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Landroid/net/Uri$Builder;") {
        let state: PlatformUriState
        if let existing: PlatformUriState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformUriState(components: URLComponents())
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        var components = state.components ?? URLComponents()
        switch method {
        case "<init>":
            return .void
        case "scheme":
            components.scheme = DVLSupport.stringArg(vm, args, 0)
            state.components = components
            return .object(receiver)
        case "authority":
            let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
            components.host = raw.split(separator: ":", maxSplits: 1).first.map(String.init)
            if let portPart = raw.split(separator: ":", maxSplits: 1).dropFirst().first, let port = Int(portPart) { components.port = port }
            state.components = components
            return .object(receiver)
        case "host":
            let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
            components.host = raw
            state.components = components
            return .object(receiver)
        case "port":
            let port = Int(DVLSupport.int(args, 0))
            if port > 0 { components.port = port }
            state.components = components
            return .object(receiver)
        case "path":
            components.path = DVLSupport.stringArg(vm, args, 0) ?? ""
            state.components = components
            return .object(receiver)
        case "appendPath", "appendEncodedPath":
            let segment = DVLSupport.stringArg(vm, args, 0) ?? ""
            let current = components.path
            let trimmed = current.hasSuffix("/") ? String(current.dropLast()) : current
            let sanitized = method == "appendEncodedPath" ? (segment.removingPercentEncoding ?? segment) : segment
            components.path = trimmed + "/" + sanitized
            state.components = components
            return .object(receiver)
        case "query", "encodedQuery":
            components.query = DVLSupport.stringArg(vm, args, 0)
            state.components = components
            return .object(receiver)
        case "appendQueryParameter", "appendEncodedQueryParameter":
            let name = DVLSupport.stringArg(vm, args, 0) ?? ""
            let value = DVLSupport.stringArg(vm, args, 1)
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: name, value: value))
            components.queryItems = items
            state.components = components
            return .object(receiver)
        case "clearQuery":
            components.queryItems = nil
            components.percentEncodedQuery = nil
            state.components = components
            return .object(receiver)
        case "fragment", "encodedFragment":
            components.fragment = DVLSupport.stringArg(vm, args, 0)
            state.components = components
            return .object(receiver)
        case "opaquePart":
            components.percentEncodedPath = DVLSupport.stringArg(vm, args, 0) ?? ""
            state.components = components
            return .object(receiver)
        case "build":
            state.refresh()
            let resultRef = vm.newObject("Landroid/net/Uri;")
            vm.setNativeObject(PlatformUriState(components: state.components ?? URLComponents()), for: resultRef)
            return .object(resultRef)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Landroid/net/Uri;") {
        if method == "parse" || method == "fromParts" {
            let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
            let ref = vm.newObject("Landroid/net/Uri;")
            vm.setNativeObject(PlatformUriState(value: raw), for: ref)
            return .object(ref)
        }
        if method == "fromFile" {
            let fileRef = DVLSupport.ref(args, 0)
            let path = vm.nativeObject(for: fileRef, as: PlatformFileState.self)?.path ?? ""
            let ref = vm.newObject("Landroid/net/Uri;")
            vm.setNativeObject(PlatformUriState(value: path.isEmpty ? "" : "file://" + path), for: ref)
            return .object(ref)
        }
        if method == "withAppendedPath" {
            let base = vm.nativeObject(for: DVLSupport.ref(args, 0), as: PlatformUriState.self)?.value ?? ""
            let segment = DVLSupport.stringArg(vm, args, 1) ?? ""
            let combined = base.hasSuffix("/") ? base + segment : base + "/" + segment
            let ref = vm.newObject("Landroid/net/Uri;")
            vm.setNativeObject(PlatformUriState(value: combined), for: ref)
            return .object(ref)
        }
        let state: PlatformUriState
        if let existing: PlatformUriState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformUriState(value: "")
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        let components = state.components
        switch method {
        case "<init>":
            return .void
        case "toString":
            return .object(vm.newString(state.components?.string ?? state.value))
        case "getScheme":
            return platformStringResult(vm, components?.scheme)
        case "getHost":
            return platformStringResult(vm, components?.host)
        case "getAuthority":
            return platformStringResult(vm, components?.host)
        case "getPort":
            return .int32(Int32(components?.port ?? -1))
        case "getPath", "getEncodedPath":
            return platformStringResult(vm, components?.path)
        case "getQuery", "getEncodedQuery":
            return platformStringResult(vm, components?.query)
        case "getFragment", "getEncodedFragment":
            return platformStringResult(vm, components?.fragment)
        case "getLastPathSegment":
            let segments = (components?.path ?? "").split(separator: "/")
            return platformStringResult(vm, segments.last.map(String.init))
        case "getPathSegments":
            let segments = (components?.path ?? "").split(separator: "/").map { DVValue.object(vm.newString(String($0))) }
            return .object(DVLCollections.newList(vm, segments))
        case "getQueryParameter":
            let name = DVLSupport.stringArg(vm, args, 0) ?? ""
            return platformStringResult(vm, (components?.queryItems ?? []).first(where: { $0.name == name })?.value)
        case "getQueryParameterNames":
            let names = (components?.queryItems ?? []).map { DVValue.object(vm.newString($0.name)) }
            return .object(DVLCollections.newSet(vm, names))
        case "getBooleanQueryParameter":
            let name = DVLSupport.stringArg(vm, args, 0) ?? ""
            let fallback = DVLSupport.bool(args, 1)
            guard let raw = (components?.queryItems ?? []).first(where: { $0.name == name })?.value?.lowercased() else { return .bool(fallback) }
            if raw == "true" || raw == "1" { return .bool(true) }
            if raw == "false" || raw == "0" { return .bool(false) }
            return .bool(fallback)
        case "buildUpon":
            let ref = vm.newObject("Landroid/net/Uri$Builder;")
            var copy = components ?? URLComponents()
            if copy.scheme == nil, let scheme = components?.scheme { copy.scheme = scheme }
            vm.setNativeObject(PlatformUriState(components: copy), for: ref)
            return .object(ref)
        case "isHierarchical", "isRelative":
            return .bool(true)
        case "equals":
            let otherRef = DVLSupport.ref(args, 0)
            let other = vm.nativeObject(for: otherRef, as: PlatformUriState.self)?.value ?? ""
            return .bool((state.components?.string ?? state.value) == other)
        case "hashCode":
            return .int32(Int32(truncatingIfNeeded: (state.components?.string ?? state.value).hashValue))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("android/util/Base64") {
        switch method {
        case "encodeToString", "encode":
            let target = args.first.flatMap { $0.kind == DVKind.object && $0.ref != 0 ? $0.ref : nil } ?? receiver
            let bytes = vm.isArray(target) ? vm.byteArrayData(target) : Data()
            let flags = args.count > 1 ? args[1].intValue : 0
            var encoded = bytes.base64EncodedString()
            if flags & 8 != 0 {
                encoded = encoded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            }
            if flags & 1 != 0 {
                encoded = encoded.replacingOccurrences(of: "=", with: "")
            }
            if flags & 2 == 0 {
                var lines: [String] = []
                var index = encoded.startIndex
                while index < encoded.endIndex {
                    let end = encoded.index(index, offsetBy: 76, limitedBy: encoded.endIndex) ?? encoded.endIndex
                    lines.append(String(encoded[index..<end]))
                    index = end
                }
                encoded = lines.joined(separator: "\n") + "\n"
            }
            return .object(vm.newString(encoded))
        case "decode":
            let rawValue = DVLSupport.ref(args, 0)
            let raw: String
            if rawValue != 0, let text = vm.string(rawValue) {
                raw = text
            } else if rawValue != 0, vm.isArray(rawValue) {
                raw = String(data: vm.byteArrayData(rawValue), encoding: .utf8) ?? ""
            } else {
                raw = ""
            }
            let flags = args.count > 1 ? args[1].intValue : 0
            var cleaned = raw.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: " ", with: "")
            if flags & 8 != 0 {
                cleaned = cleaned.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            }
            while cleaned.count % 4 != 0 { cleaned += "=" }
            guard let data = Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters]) else {
                throw DalvikError.runtime("Chaîne Base64 invalide.")
            }
            return .object(vm.newByteArray(from: data))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("android/util/Log") {
        switch method {
        case "d", "e", "i", "w", "v", "wtf":
            let tag = DVLSupport.stringArg(vm, args, 0) ?? "Tachianime"
            let message = DVLSupport.stringArg(vm, args, 1) ?? ""
            print("[Tachianime][\(tag)] \(message)")
            return .int32(Int32(message.count))
        case "isLoggable":
            return .bool(true)
        case "getStackTraceString":
            return platformStringResult(vm, DVLSupport.stringArg(vm, args, 0) ?? "")
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("android/text/TextUtils") {
        switch method {
        case "isEmpty":
            let ref = DVLSupport.ref(args, 0)
            if ref == 0 { return .bool(true) }
            if let text = vm.string(ref) { return .bool(text.isEmpty) }
            return .bool(false)
        case "equals":
            return .bool(DVLSupport.stringArg(vm, args, 0) == DVLSupport.stringArg(vm, args, 1))
        case "join":
            let delimiter = DVLSupport.stringArg(vm, args, 0) ?? ""
            let parts = platformStringsFromVM(vm, args.count > 1 ? args[1] : .nullObject)
            return .object(vm.newString(parts.joined(separator: delimiter)))
        case "htmlEncode":
            let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
            let encoded = raw.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
            return .object(vm.newString(encoded))
        case "concat":
            let first = DVLSupport.stringArg(vm, args, 0)
            let second = DVLSupport.stringArg(vm, args, 1)
            if first == nil && second == nil { return .nullObject }
            return .object(vm.newString((first ?? "") + (second ?? "")))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("android/util/Pair") {
        switch method {
        case "<init>":
            if args.count >= 2 {
                vm.setFieldValue(receiver, "first", args[0])
                vm.setFieldValue(receiver, "second", args[1])
            }
            return .void
        case "create":
            let ref = vm.newObject("Landroid/util/Pair;")
            if args.count >= 2 {
                vm.setFieldValue(ref, "first", args[0])
                vm.setFieldValue(ref, "second", args[1])
            }
            return .object(ref)
        case "toString":
            let first = vm.fieldValue(receiver, "first").map { DVLSupport.describe(vm, $0) } ?? "null"
            let second = vm.fieldValue(receiver, "second").map { DVLSupport.describe(vm, $0) } ?? "null"
            return .object(vm.newString("Pair{\(first) \(second)}"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("android/content/Intent") {
        switch method {
        case "<sget>":
            return .object(vm.newString("android.intent.action.VIEW"))
        case "<init>":
            if let action = DVLSupport.stringArg(vm, args, 0) { vm.setFieldString(receiver, "action", action) }
            if args.count > 1, args[1].kind == DVKind.object, args[1].ref != 0, let uri = vm.fieldString(args[1].ref, "value") {
                vm.setFieldString(receiver, "data", uri)
            }
            return .void
        case "setAction", "setPackage", "setClassName", "addFlags", "setFlags":
            if method == "setAction" { vm.setFieldString(receiver, "action", DVLSupport.stringArg(vm, args, 0) ?? "") }
            if method == "setPackage" { vm.setFieldString(receiver, "package", DVLSupport.stringArg(vm, args, 0) ?? "") }
            return .object(receiver)
        case "getAction":
            return platformStringResult(vm, vm.fieldString(receiver, "action"))
        case "setData":
            let uriRef = DVLSupport.ref(args, 0)
            if uriRef != 0, let value = vm.fieldString(uriRef, "value") { vm.setFieldString(receiver, "data", value) }
            return .object(receiver)
        case "getData":
            let ref = vm.newObject("Landroid/net/Uri;")
            vm.setFieldString(ref, "value", vm.fieldString(receiver, "data") ?? "")
            return .object(ref)
        case "putExtra":
            if let key = DVLSupport.stringArg(vm, args, 0), args.count > 1 {
                vm.setFieldValue(receiver, "extra:\(key)", args[1])
            }
            return .object(receiver)
        case "getStringExtra":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            let value = vm.fieldValue(receiver, "extra:\(key)") ?? .nullObject
            if let text = DVLSupport.string(vm, value) { return .object(vm.newString(text)) }
            return args.count > 1 ? args[1] : .nullObject
        case "getBooleanExtra":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            if let value = vm.fieldValue(receiver, "extra:\(key)") { return .bool(value.boolValue) }
            return args.count > 1 ? args[1] : .bool(false)
        case "getIntExtra":
            let key = DVLSupport.stringArg(vm, args, 0) ?? ""
            if let value = vm.fieldValue(receiver, "extra:\(key)") { return .int32(value.intValue) }
            return args.count > 1 ? args[1] : .int32(0)
        case "parseUri":
            let ref = vm.newObject("Landroid/net/Uri;")
            vm.setFieldString(ref, "value", DVLSupport.stringArg(vm, args, 0) ?? "")
            return .object(ref)
        case "toString":
            return .object(vm.newString("Intent(\(vm.fieldString(receiver, "action") ?? ""))"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("android/text/Html") {
        if method == "fromHtml" {
            let raw = DVLSupport.stringArg(vm, args, 0) ?? ""
            var text = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "&nbsp;", with: " ")
            text = text.replacingOccurrences(of: "&amp;", with: "&")
            text = text.replacingOccurrences(of: "&lt;", with: "<")
            text = text.replacingOccurrences(of: "&gt;", with: ">")
            text = text.replacingOccurrences(of: "&quot;", with: "\"")
            text = text.replacingOccurrences(of: "&#39;", with: "'")
            return .object(vm.newString(text))
        }
        if method == "toHtml" {
            return platformStringResult(vm, DVLSupport.stringArg(vm, args, 0) ?? "")
        }
    }

    if classDesc.contains("android/os/Build") {
        if method == "<sget>" {
            let field = signature.split(separator: ":").first.map(String.init) ?? ""
            switch field {
            case "SDK_INT": return .int32(33)
            case "RELEASE", "RELEASE_OR_CODENAME": return .object(vm.newString("13"))
            case "CODENAME": return .object(vm.newString("REL"))
            case "MODEL": return .object(vm.newString("iPhone"))
            case "MANUFACTURER", "BRAND": return .object(vm.newString("Apple"))
            case "DEVICE", "PRODUCT", "HARDWARE", "BOARD": return .object(vm.newString("iPhone"))
            case "ID", "DISPLAY", "FINGERPRINT": return .object(vm.newString("TQ3A.230805.001"))
            case "USER", "HOST": return .object(vm.newString("Tachianime"))
            default: return .object(vm.newString(""))
            }
        }
        if method == "<sput>" { return .void }
        if method == "<init>" { return .void }
    }

    if classDesc.contains("java/io/ByteArrayOutputStream") {
        let state: PlatformByteOutputState
        if let existing: PlatformByteOutputState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformByteOutputState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "<init>":
            return .void
        case "write":
            if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                let bytes = vm.byteArrayData(first.ref)
                if args.count >= 3 {
                    let offset = max(0, Int(args[1].intValue))
                    let length = max(0, Int(args[2].intValue))
                    if offset < bytes.count {
                        state.data.append(bytes.subdata(in: offset..<min(bytes.count, offset + length)))
                    }
                } else {
                    state.data.append(bytes)
                }
            } else if let first = args.first {
                state.data.append(UInt8(truncatingIfNeeded: first.intValue))
            }
            return .void
        case "writeBytes":
            if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                state.data.append(vm.byteArrayData(first.ref))
            }
            return .void
        case "toByteArray":
            return .object(vm.newByteArray(from: state.data))
        case "toString":
            let charset = args.first.flatMap { DVLSupport.string(vm, $0) } ?? "UTF-8"
            let encoding: String.Encoding = charset.lowercased().contains("iso") ? .isoLatin1 : .utf8
            return .object(vm.newString(String(data: state.data, encoding: encoding) ?? ""))
        case "size":
            return .int32(Int32(state.data.count))
        case "reset":
            state.data.removeAll()
            return .void
        case "close", "flush":
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("java/io/ByteArrayInputStream") {
        let state: PlatformByteInputState
        if let existing: PlatformByteInputState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let bytesRef = DVLSupport.ref(args, 0)
            let data = bytesRef != 0 && vm.isArray(bytesRef) ? vm.byteArrayData(bytesRef) : Data()
            let fresh = PlatformByteInputState(data: data)
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "<init>":
            return .void
        case "read":
            if args.isEmpty {
                guard state.position < state.data.count else { return .int32(-1) }
                let byte = state.data[state.position]
                state.position += 1
                return .int32(Int32(byte))
            }
            let bufferRef = DVLSupport.ref(args, 0)
            guard bufferRef != 0, vm.isArray(bufferRef) else { return .int32(-1) }
            let offset = args.count >= 3 ? max(0, Int(args[1].intValue)) : 0
            let requested = args.count >= 3 ? max(0, Int(args[2].intValue)) : max(0, vm.arrayLength(bufferRef) - offset)
            let available = max(0, state.data.count - state.position)
            let count = min(requested, available)
            if count == 0 { return .int32(-1) }
            for index in 0..<count {
                _ = vm.setArrayByte(bufferRef, offset + index, state.data[state.position + index])
            }
            state.position += count
            return .int32(Int32(count))
        case "available":
            return .int32(Int32(max(0, state.data.count - state.position)))
        case "close":
            return .void
        case "skip":
            let amount = max(0, Int(args.first?.longValue ?? 0))
            let skipped = min(amount, max(0, state.data.count - state.position))
            state.position += skipped
            return .long(Int64(skipped))
        case "reset":
            state.position = 0
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("java/io/File;") {
        let state: PlatformFileState
        if let existing: PlatformFileState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let first = DVLSupport.stringArg(vm, args, 0) ?? ""
            let path: String
            if args.count > 1, let child = DVLSupport.stringArg(vm, args, 1), !child.isEmpty {
                path = (first as NSString).appendingPathComponent(child)
            } else {
                path = first
            }
            let fresh = PlatformFileState(path: path)
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        let manager = FileManager.default
        switch method {
        case "<init>":
            return .void
        case "exists":
            return .bool(manager.fileExists(atPath: state.path))
        case "isFile":
            var isDirectory: ObjCBool = false
            let exists = manager.fileExists(atPath: state.path, isDirectory: &isDirectory)
            return .bool(exists && !isDirectory.boolValue)
        case "isDirectory":
            var isDirectory: ObjCBool = false
            let exists = manager.fileExists(atPath: state.path, isDirectory: &isDirectory)
            return .bool(exists && isDirectory.boolValue)
        case "length":
            let attributes = try? manager.attributesOfItem(atPath: state.path)
            return .long((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        case "getName":
            return .object(vm.newString((state.path as NSString).lastPathComponent))
        case "getAbsolutePath", "getPath", "toString":
            return .object(vm.newString(state.path))
        case "getParent":
            let parent = (state.path as NSString).deletingLastPathComponent
            return parent.isEmpty ? .nullObject : .object(vm.newString(parent))
        case "delete":
            do {
                try manager.removeItem(atPath: state.path)
                return .bool(true)
            } catch {
                return .bool(false)
            }
        case "mkdir", "mkdirs":
            do {
                try manager.createDirectory(atPath: state.path, withIntermediateDirectories: true)
                return .bool(true)
            } catch {
                return .bool(false)
            }
        case "createTempFile":
            let prefix = DVLSupport.stringArg(vm, args, 0) ?? "tachianime"
            let suffix = DVLSupport.stringArg(vm, args, 1) ?? ".tmp"
            let directory = FileManager.default.temporaryDirectory
            let url = directory.appendingPathComponent(prefix + UUID().uuidString + suffix)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            let ref = vm.newObject("Ljava/io/File;")
            vm.setNativeObject(PlatformFileState(path: url.path), for: ref)
            return .object(ref)
        case "createTempFile2":
            return .object(receiver)
        case "deleteOnExit":
            return .void
        case "isAbsolute":
            return .bool(state.path.hasPrefix("/"))
        case "getCanonicalPath", "getAbsoluteFile":
            if method == "getAbsoluteFile" { return .object(receiver) }
            return .object(vm.newString(state.path))
        case "canRead", "canWrite":
            return .bool(manager.fileExists(atPath: state.path))
        case "setLastModified", "setReadable", "setWritable", "setExecutable":
            return .bool(true)
        case "toURI", "toURL":
            return .object(vm.newString("file://" + state.path))
        case "hashCode":
            return .int32(DVLSupport.javaStringHash(state.path))
        case "equals":
            let other = DVLSupport.asRef(args.first ?? .nullObject)
            let otherPath = other == 0 ? "" : (vm.nativeObject(for: other, as: PlatformFileState.self)?.path ?? "")
            return .bool(!otherPath.isEmpty && otherPath == state.path)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}

private func apply(_ operation: PlatformPrefEditorState.Operation, host: DalvikShimHost) {
    switch operation {
    case let .put(key, value):
        host.preferences.setValue(value, forKey: key)
    case let .remove(key):
        host.preferences.removeValue(forKey: key)
    case .clear:
        host.preferences.clear()
    }
}

func installAndroidShims(registry: DalvikShimRegistry, host: DalvikShimHost) {
    let classes = [
        "Landroid/content/SharedPreferences;",
        "Landroid/content/SharedPreferences$Editor;",
        "Landroid/content/Context;",
        "Landroid/content/ContextWrapper;",
        "Landroid/app/Application;",
        "Landroidx/preference/PreferenceManager;",
        "Landroid/content/Intent;",
        "Landroid/net/Uri;",
        "Landroid/net/Uri$Builder;",
        "Landroid/util/Base64;",
        "Landroid/util/Log;",
        "Landroid/util/Pair;",
        "Landroid/text/Html;",
        "Landroid/text/TextUtils;",
        "Landroid/os/Build;",
        "Landroid/os/Build$VERSION;",
        "Ljava/io/ByteArrayOutputStream;",
        "Ljava/io/ByteArrayInputStream;",
        "Ljava/io/File;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try handleAndroidCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
    registry.register(classes: classes, handler: handler)
    registry.register(prefix: "Landroid/content/") { vm, classDesc, method, signature, receiver, args in
        try handleAndroidCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
    registry.register(prefix: "Landroid/net/") { vm, classDesc, method, signature, receiver, args in
        try handleAndroidCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
    registry.register(prefix: "Landroid/util/") { vm, classDesc, method, signature, receiver, args in
        try handleAndroidCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
    registry.register(prefix: "Landroid/text/") { vm, classDesc, method, signature, receiver, args in
        try handleAndroidCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
    registry.register(prefix: "Landroid/os/") { vm, classDesc, method, signature, receiver, args in
        try handleAndroidCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
}
