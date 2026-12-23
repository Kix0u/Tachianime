import CryptoSwift
import Foundation

// MARK: - Okio native state

final class DVLOkioByteStringState: @unchecked Sendable {
    let data: Data
    init(data: Data) { self.data = data }
}

final class DVLOkioBufferState: @unchecked Sendable {
    var data: Data
    var position: Int = 0

    init(data: Data = Data()) {
        self.data = data
    }

    var remaining: Data {
        guard position < data.count else { return Data() }
        return data.subdata(in: position..<data.count)
    }
}

enum PlatformOkio {
    static func makeByteStringRef(_ vm: DalvikVM, data: Data) -> UInt32 {
        let ref = vm.newObject("Lokio/ByteString;")
        vm.setNativeObject(DVLOkioByteStringState(data: data), for: ref)
        return ref
    }

    static func makeBufferRef(_ vm: DalvikVM, data: Data) -> UInt32 {
        let ref = vm.newObject("Lokio/Buffer;")
        vm.setNativeObject(DVLOkioBufferState(data: data), for: ref)
        return ref
    }

    static func byteStringData(_ vm: DalvikVM, _ ref: UInt32) -> Data? {
        guard ref != 0 else { return nil }
        if let state: DVLOkioByteStringState = vm.nativeObject(for: ref) { return state.data }
        if let state: DVLOkioBufferState = vm.nativeObject(for: ref) { return state.remaining }
        if let text = vm.string(ref) { return Data(text.utf8) }
        if vm.isArray(ref) { return vm.byteArrayData(ref) }
        return nil
    }
}

// MARK: - Installation

func installOkioShims(registry: DalvikShimRegistry) {
    let classes = [
        "Lokio/ByteString;",
        "Lokio/ByteString$Companion;",
        "Lokio/Buffer;",
        "Lokio/BufferedSource;",
        "Lokio/BufferedSink;",
        "Lokio/Source;",
        "Lokio/Sink;",
        "Lokio/Okio;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try dvlHandleOkio(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: classes, handler: handler)
    registry.register(prefix: "Lokio/") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleOkio(vm, classDesc, method, signature, receiver, args)
    }
}

// MARK: - Helpers

private func dvlOkioBytesArg(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> Data {
    guard index < args.count else { return Data() }
    let value = args[index]
    guard value.kind == DVKind.object, value.ref != 0 else { return Data() }
    if let state: DVLOkioByteStringState = vm.nativeObject(for: value.ref) { return state.data }
    if let state: DVLOkioBufferState = vm.nativeObject(for: value.ref) { return state.remaining }
    if vm.isArray(value.ref) { return vm.byteArrayData(value.ref) }
    if let text = vm.string(value.ref) { return Data(text.utf8) }
    return Data()
}

private func dvlOkioStringArg(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> String? {
    guard index < args.count else { return nil }
    return DVLSupport.stringArg(vm, args, index)
}

private func dvlOkioSizeArg(_ vm: DalvikVM, _ args: [DVValue]) -> Int? {
    for value in args {
        if value.kind == DVKind.long || value.kind == DVKind.int {
            let amount = Int(value.longValue)
            if amount >= 0 { return amount }
        }
    }
    return nil
}

private func dvlOkioDigest(_ algorithm: String, _ data: Data) -> Data {
    let bytes = [UInt8](data)
    switch algorithm {
    case "md5": return Data(Digest.md5(bytes))
    case "sha1": return Data(Digest.sha1(bytes))
    case "sha256": return Data(Digest.sha256(bytes))
    default: return Data(Digest.sha256(bytes))
    }
}

// MARK: - Dispatch

private func dvlHandleOkio(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    if method == "<clinit>" || method == "<init>" && (classDesc.contains("Buffer") || classDesc.contains("ByteString")) {
        if method == "<init>" && classDesc.contains("Buffer") && receiver != 0, vm.nativeObject(for: receiver, as: DVLOkioBufferState.self) == nil {
            vm.setNativeObject(DVLOkioBufferState(), for: receiver)
        }
        return .void
    }
    if method == "<sput>" { return .void }

    if classDesc.contains("Okio") {
        switch method {
        case "buffer":
            let sourceRef = DVLSupport.ref(args, 0)
            if let state: DVLOkioBufferState = vm.nativeObject(for: sourceRef) {
                return .object(sourceRef)
            }
            return .object(PlatformOkio.makeBufferRef(vm, data: Data()))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("ByteString") {
        if receiver == 0 || classDesc.contains("Companion") {
            switch method {
            case "encodeUtf8", "encode":
                let text = dvlOkioStringArg(vm, args, 0) ?? ""
                return .object(PlatformOkio.makeByteStringRef(vm, data: Data(text.utf8)))
            case "decodeBase64", "decodeHex", "of", "encodeString":
                if method == "decodeBase64" {
                    var raw = dvlOkioStringArg(vm, args, 0) ?? ""
                    raw = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                    while raw.count % 4 != 0 { raw += "=" }
                    guard let data = Data(base64Encoded: raw, options: [.ignoreUnknownCharacters]) else {
                        return .nullObject
                    }
                    return .object(PlatformOkio.makeByteStringRef(vm, data: data))
                }
                if method == "decodeHex" {
                    let hex = dvlOkioStringArg(vm, args, 0) ?? ""
                    var data = Data()
                    var index = hex.startIndex
                    while index < hex.endIndex {
                        let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                        if let byte = UInt8(hex[index..<next], radix: 16) { data.append(byte) }
                        index = next
                    }
                    return .object(PlatformOkio.makeByteStringRef(vm, data: data))
                }
                if method == "of" {
                    return .object(PlatformOkio.makeByteStringRef(vm, data: dvlOkioBytesArg(vm, args, 0)))
                }
                let text = dvlOkioStringArg(vm, args, 0) ?? ""
                return .object(PlatformOkio.makeByteStringRef(vm, data: Data(text.utf8)))
            case "<clinit>", "<init>":
                return .void
            default:
                break
            }
        }
        guard let state: DVLOkioByteStringState = vm.nativeObject(for: receiver) else {
            throw DalvikError.runtime("ByteString non initialisé.")
        }
        let data = state.data
        switch method {
        case "utf8", "toString", "string":
            return .object(vm.newString(String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""))
        case "toByteArray", "toByteArray$default":
            return .object(vm.newByteArray(from: data))
        case "hex":
            return .object(vm.newString(data.map { String(format: "%02x", $0) }.joined()))
        case "base64", "base64Url":
            var encoded = data.base64EncodedString()
            if method == "base64Url" {
                encoded = encoded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            }
            return .object(vm.newString(encoded))
        case "md5":
            return .object(PlatformOkio.makeByteStringRef(vm, data: dvlOkioDigest("md5", data)))
        case "sha1":
            return .object(PlatformOkio.makeByteStringRef(vm, data: dvlOkioDigest("sha1", data)))
        case "sha256":
            return .object(PlatformOkio.makeByteStringRef(vm, data: dvlOkioDigest("sha256", data)))
        case "hmacSha256":
            let key = [UInt8](dvlOkioBytesArg(vm, args, 0))
            let mac = try HMAC(key: key, variant: .sha2(.sha256)).authenticate([UInt8](data))
            return .object(PlatformOkio.makeByteStringRef(vm, data: Data(mac)))
        case "size":
            return .int32(Int32(data.count))
        case "get", "getByte":
            let index = Int(DVLSupport.int(args, 0))
            guard index >= 0, index < data.count else { throw DalvikError.runtime("Index ByteString hors limites.") }
            let byte = data[data.startIndex + index]
            return method == "get" ? .int32(Int32(Int8(bitPattern: byte))) : .int32(Int32(byte))
        case "substring":
            let begin = max(0, Int(DVLSupport.int(args, 0)))
            let end = args.count > 1 ? min(data.count, max(begin, Int(DVLSupport.int(args, 1)))) : data.count
            guard begin <= end, end <= data.count else { throw DalvikError.runtime("Découpe ByteString invalide.") }
            let slice = data.subdata(in: data.startIndex + begin..<data.startIndex + end)
            return .object(PlatformOkio.makeByteStringRef(vm, data: slice))
        case "startsWith", "endsWith":
            let prefix = dvlOkioBytesArg(vm, args, 0)
            if method == "startsWith" { return .bool(data.starts(with: prefix)) }
            return .bool(data.suffix(prefix.count) == prefix)
        case "equals":
            let other = DVLSupport.ref(args, 0)
            let otherData: Data? = vm.nativeObject(for: other, as: DVLOkioByteStringState.self)?.data
            return .bool(otherData == data)
        case "hashCode":
            return .int32(Int32(truncatingIfNeeded: data.hashValue))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Buffer") || classDesc.contains("BufferedSource") || classDesc.contains("BufferedSink") || classDesc.contains("Source") || classDesc.contains("Sink") {
        let state: DVLOkioBufferState
        if let existing: DVLOkioBufferState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = DVLOkioBufferState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "write":
            let chunk = dvlOkioBytesArg(vm, args, 0)
            if args.count >= 3, args[0].kind == DVKind.object, args[0].ref != 0, vm.isArray(args[0].ref) {
                let all = [UInt8](vm.byteArrayData(args[0].ref))
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                if offset < end { state.data.append(contentsOf: all[offset..<end]) }
            } else {
                state.data.append(chunk)
            }
            return .object(receiver)
        case "writeUtf8":
            state.data.append(Data((dvlOkioStringArg(vm, args, 0) ?? "").utf8))
            return .object(receiver)
        case "writeByte":
            state.data.append(UInt8(truncatingIfNeeded: DVLSupport.int(args, 0)))
            return .object(receiver)
        case "writeInt":
            var value = UInt32(bitPattern: DVLSupport.int(args, 0)).bigEndian
            withUnsafeBytes(of: &value) { state.data.append(contentsOf: $0) }
            return .object(receiver)
        case "readUtf8", "readString":
            let remaining = [UInt8](state.remaining)
            let requested = dvlOkioSizeArg(vm, args).map { min($0, remaining.count) } ?? remaining.count
            let slice = Array(remaining.prefix(requested))
            state.position += requested
            let text = String(bytes: slice, encoding: .utf8) ?? ""
            if method == "readString" {
                let charset = dvlOkioStringArg(vm, args, args.count - 1)?.lowercased() ?? ""
                if charset.contains("8859") || charset.contains("latin") {
                    return .object(vm.newString(String(bytes: slice, encoding: .isoLatin1) ?? text))
                }
            }
            return .object(vm.newString(text))
        case "readByteString":
            let remaining = state.remaining
            let requested = dvlOkioSizeArg(vm, args).map { min($0, remaining.count) } ?? remaining.count
            let slice = remaining.prefix(requested)
            state.position += requested
            return .object(PlatformOkio.makeByteStringRef(vm, data: Data(slice)))
        case "readByteArray":
            let remaining = state.remaining
            let requested = dvlOkioSizeArg(vm, args).map { min($0, remaining.count) } ?? remaining.count
            let slice = remaining.prefix(requested)
            state.position += requested
            return .object(vm.newByteArray(from: Data(slice)))
        case "readUtf8Line":
            let remaining = state.remaining
            guard !remaining.isEmpty else { return .nullObject }
            let data = Data(remaining)
            if let newline = data.firstIndex(of: 0x0A) {
                let lineData = data.subdata(in: data.startIndex..<newline)
                let consumed = data.distance(from: data.startIndex, to: newline) + 1
                state.position += consumed
                var line = String(data: lineData, encoding: .utf8) ?? ""
                if line.hasSuffix("\r") { line.removeLast() }
                return .object(vm.newString(line))
            }
            state.position += data.count
            return .object(vm.newString(String(data: data, encoding: .utf8) ?? ""))
        case "readByte":
            guard state.position < state.data.count else { throw DalvikError.runtime("Buffer vide.") }
            let byte = state.data[state.data.startIndex + state.position]
            state.position += 1
            return .int32(Int32(Int8(bitPattern: byte)))
        case "readInt":
            let remaining = [UInt8](state.remaining.prefix(4))
            guard remaining.count == 4 else { throw DalvikError.runtime("Buffer trop court.") }
            state.position += 4
            let value = (Int32(remaining[0]) << 24) | (Int32(remaining[1]) << 16) | (Int32(remaining[2]) << 8) | Int32(remaining[3])
            return .int32(value)
        case "size":
            return .long(Int64(state.data.count - state.position))
        case "skip":
            let amount = max(0, Int(args.first?.longValue ?? 0))
            state.position = min(state.data.count, state.position + amount)
            return .void
        case "clear":
            state.data.removeAll()
            state.position = 0
            return .void
        case "exhausted":
            return .bool(state.position >= state.data.count)
        case "close", "flush", "emit", "require", "request":
            if method == "request" { return .bool(state.position < state.data.count) }
            return .void
        case "inputStream", "outputStream":
            let ref = vm.newObject("Ljava/io/ByteArrayInputStream;")
            let remaining = state.remaining
            state.position = state.data.count
            vm.setNativeObject(PlatformByteInputState(data: remaining), for: ref)
            return .object(ref)
        case "buffer":
            return .object(receiver)
        case "toString":
            return .object(vm.newString(String(data: state.remaining, encoding: .utf8) ?? ""))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}
