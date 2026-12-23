import CryptoKit
import CryptoSwift
import Foundation

// MARK: - Native crypto state

final class DVLDigestState: @unchecked Sendable {
    var algorithm: String
    var buffer: [UInt8] = []

    init(algorithm: String) {
        self.algorithm = algorithm
    }

    func update(_ bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
    }

    func finalize() throws -> [UInt8] {
        let input = buffer
        buffer.removeAll(keepingCapacity: true)
        let normalized = algorithm.uppercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        switch normalized {
        case "MD5":
            return CryptoSwift.Digest.md5(input)
        case "SHA1":
            return CryptoSwift.Digest.sha1(input)
        case "SHA256":
            return CryptoSwift.Digest.sha256(input)
        case "SHA384":
            return CryptoSwift.Digest.sha384(input)
        case "SHA512":
            return CryptoSwift.Digest.sha512(input)
        default:
            throw DalvikError.runtime("Algorithme de hachage non pris en charge : \(algorithm)")
        }
    }
}

final class DVLKeyState: @unchecked Sendable {
    var algorithm: String
    var key: [UInt8]

    init(algorithm: String, key: [UInt8]) {
        self.algorithm = algorithm
        self.key = key
    }
}

final class DVLIvState: @unchecked Sendable {
    var iv: [UInt8]
    init(iv: [UInt8]) { self.iv = iv }
}

final class DVLGCMParamsState: @unchecked Sendable {
    var tagLength: Int
    var iv: [UInt8]
    init(tagLength: Int, iv: [UInt8]) {
        self.tagLength = tagLength
        self.iv = iv
    }
}

final class DVLCipherState: @unchecked Sendable {
    let transformation: String
    var algorithm: String
    var mode: String
    var padding: String
    var encrypting: Bool = true
    var key: [UInt8] = []
    var iv: [UInt8] = []
    var tagLength: Int = 16
    var pending: [UInt8] = []

    init(transformation: String) {
        self.transformation = transformation
        let parts = transformation.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        self.algorithm = parts.first ?? "AES"
        self.mode = parts.count > 1 ? parts[1] : (parts.first == "AES" ? "ECB" : "NONE")
        self.padding = parts.count > 2 ? parts[2] : "PKCS5PADDING"
    }
}

final class DVLMacState: @unchecked Sendable {
    let algorithm: String
    var key: [UInt8] = []
    var buffer: [UInt8] = []

    init(algorithm: String) {
        self.algorithm = algorithm
    }

    func compute() throws -> [UInt8] {
        let normalized = algorithm.uppercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        let variant: CryptoSwift.HMAC.Variant
        if normalized.contains("SHA256") {
            variant = .sha2(.sha256)
        } else if normalized.contains("SHA384") {
            variant = .sha2(.sha384)
        } else if normalized.contains("SHA512") {
            variant = .sha2(.sha512)
        } else if normalized.contains("SHA1") {
            variant = .sha1
        } else if normalized.contains("MD5") {
            variant = .md5
        } else {
            throw DalvikError.runtime("Algorithme HMAC non pris en charge : \(algorithm)")
        }
        let mac = try CryptoSwift.HMAC(key: key, variant: variant)
        let output = try mac.authenticate(buffer)
        buffer.removeAll(keepingCapacity: true)
        return output
    }
}

final class DVLPbeKeySpecState: @unchecked Sendable {
    var password: [UInt8]
    var salt: [UInt8]
    var iterations: Int
    var keyLength: Int

    init(password: [UInt8], salt: [UInt8], iterations: Int, keyLength: Int) {
        self.password = password
        self.salt = salt
        self.iterations = iterations
        self.keyLength = keyLength
    }
}

final class DVLFactoryState: @unchecked Sendable {
    var algorithm: String
    init(algorithm: String) { self.algorithm = algorithm }
}

final class DVLKeyGeneratorState: @unchecked Sendable {
    var algorithm: String
    var bits: Int = 256
    init(algorithm: String) { self.algorithm = algorithm }
}

final class DVLBase64State: @unchecked Sendable {
    var urlSafe: Bool
    var padding: Bool
    init(urlSafe: Bool, padding: Bool = true) {
        self.urlSafe = urlSafe
        self.padding = padding
    }
}

// MARK: - Helpers

private func dvlCryptoBytes(_ vm: DalvikVM, _ value: DVValue?) -> [UInt8] {
    guard let value, value.kind == DVKind.object, value.ref != 0 else { return [] }
    if vm.isArray(value.ref) { return [UInt8](vm.byteArrayData(value.ref)) }
    if let state: DVLKeyState = vm.nativeObject(for: value.ref) { return state.key }
    if let text = vm.string(value.ref) { return Array(text.utf8) }
    return []
}

private func dvlCryptoBytesArg(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> [UInt8] {
    guard index < args.count else { return [] }
    return dvlCryptoBytes(vm, args[index])
}

private func dvlCryptoStringArg(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> String? {
    guard index < args.count else { return nil }
    return DVLSupport.stringArg(vm, args, index)
}

private func dvlCryptoKeyRef(_ vm: DalvikVM, _ key: [UInt8], algorithm: String = "RAW") -> UInt32 {
    let ref = vm.newObject("Ljavax/crypto/spec/SecretKeySpec;")
    vm.setNativeObject(DVLKeyState(algorithm: algorithm, key: key), for: ref)
    return ref
}

private func dvlCryptoKeyBytes(_ vm: DalvikVM, _ ref: UInt32) -> [UInt8] {
    guard ref != 0 else { return [] }
    if let state: DVLKeyState = vm.nativeObject(for: ref) { return state.key }
    if vm.isArray(ref) { return [UInt8](vm.byteArrayData(ref)) }
    if let value = try? vm.invokeRef(receiver: ref, method: "getEncoded", signature: "()[B") {
        return dvlCryptoBytes(vm, value)
    }
    return []
}

private func dvlCryptoChars(_ vm: DalvikVM, _ value: DVValue?) -> [UInt8] {
    guard let value, value.kind == DVKind.object, value.ref != 0 else { return [] }
    if let text = vm.string(value.ref) { return Array(text.utf8) }
    if vm.isArray(value.ref) {
        let count = vm.arrayLength(value.ref)
        var units: [UInt16] = []
        for index in 0..<count {
            guard let item = vm.arrayValue(value.ref, index) else { continue }
            units.append(UInt16(truncatingIfNeeded: item.intValue))
        }
        return Array(String(decoding: units, as: UTF16.self).utf8)
    }
    return []
}

private func dvlCryptoArray(_ vm: DalvikVM, _ bytes: [UInt8]) -> DVValue {
    .object(vm.newByteArray(from: Data(bytes)))
}

private func dvlAESCrypt(state: DVLCipherState, input: [UInt8], encrypt: Bool) throws -> [UInt8] {
    let padding: CryptoSwift.Padding = state.padding.contains("NOPADDING") ? .noPadding : .pkcs7
    switch state.mode {
    case "CBC":
        guard state.iv.count == 16 else { throw DalvikError.runtime("Vecteur d'initialisation AES/CBC invalide.") }
        let aes = try CryptoSwift.AES(key: state.key, blockMode: CBC(iv: state.iv), padding: padding)
        return encrypt ? try aes.encrypt(input) : try aes.decrypt(input)
    case "ECB":
        let aes = try CryptoSwift.AES(key: state.key, blockMode: ECB(), padding: padding)
        return encrypt ? try aes.encrypt(input) : try aes.decrypt(input)
    case "CTR":
        guard state.iv.count == 16 else { throw DalvikError.runtime("Vecteur d'initialisation AES/CTR invalide.") }
        let aes = try CryptoSwift.AES(key: state.key, blockMode: CTR(iv: state.iv), padding: .noPadding)
        return encrypt ? try aes.encrypt(input) : try aes.decrypt(input)
    case "GCM":
        guard state.key.count == 16 || state.key.count == 24 || state.key.count == 32 else {
            throw DalvikError.runtime("Taille de clé AES/GCM invalide.")
        }
        let key = SymmetricKey(data: Data(state.key))
        let nonce = try CryptoKit.AES.GCM.Nonce(data: Data(state.iv))
        if encrypt {
            let sealed = try CryptoKit.AES.GCM.seal(Data(input), using: key, nonce: nonce)
            return Array(sealed.ciphertext) + Array(sealed.tag)
        }
        let tagLength = max(0, min(state.tagLength, input.count))
        guard tagLength >= 12 else { throw DalvikError.runtime("Tag GCM invalide.") }
        let ciphertext = Array(input.prefix(input.count - tagLength))
        let tag = Array(input.suffix(tagLength))
        let box = try CryptoKit.AES.GCM.SealedBox(nonce: nonce, ciphertext: Data(ciphertext), tag: Data(tag))
        return Array(try CryptoKit.AES.GCM.open(box, using: key))
    default:
        throw DalvikError.runtime("Mode de chiffrement non pris en charge : \(state.transformation)")
    }
}

private func dvlRC4(key: [UInt8], data: [UInt8]) throws -> [UInt8] {
    guard !key.isEmpty else { throw DalvikError.runtime("Clé RC4 vide.") }
    var s = (0..<256).map { UInt8($0) }
    var j = 0
    for i in 0..<256 {
        j = (j + Int(s[i]) + Int(key[i % key.count])) & 0xFF
        s.swapAt(i, j)
    }
    var i = 0
    j = 0
    var output = [UInt8]()
    output.reserveCapacity(data.count)
    for byte in data {
        i = (i + 1) & 0xFF
        j = (j + Int(s[i])) & 0xFF
        s.swapAt(i, j)
        let k = s[(Int(s[i]) + Int(s[j])) & 0xFF]
        output.append(byte ^ k)
    }
    return output
}

private func dvlCipherApply(_ state: DVLCipherState, input: [UInt8]) throws -> [UInt8] {
    let algorithm = state.algorithm.uppercased()
    if algorithm == "AES" || algorithm == "AESWRAP" {
        return try dvlAESCrypt(state: state, input: input, encrypt: state.encrypting)
    }
    if algorithm == "ARC4" || algorithm == "RC4" {
        return try dvlRC4(key: state.key, data: input)
    }
    throw DalvikError.runtime("Algorithme de chiffrement non pris en charge : \(state.transformation)")
}

// MARK: - Installation

func installCryptoShims(registry: DalvikShimRegistry) {
    let classes = [
        "Ljava/security/MessageDigest;",
        "Ljava/security/SecureRandom;",
        "Ljava/util/Base64;",
        "Ljava/util/Base64$Encoder;",
        "Ljava/util/Base64$Decoder;",
        "Ljavax/crypto/Cipher;",
        "Ljavax/crypto/Mac;",
        "Ljavax/crypto/KeyGenerator;",
        "Ljavax/crypto/SecretKeyFactory;",
        "Ljavax/crypto/spec/SecretKeySpec;",
        "Ljavax/crypto/spec/IvParameterSpec;",
        "Ljavax/crypto/spec/GCMParameterSpec;",
        "Ljavax/crypto/spec/PBEKeySpec;",
        "Ljava/text/Collator;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCrypto(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: classes, handler: handler)
    registry.register(prefix: "Ljavax/crypto/") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCrypto(vm, classDesc, method, signature, receiver, args)
    }
}

// MARK: - Dispatch

private func dvlHandleCrypto(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    if method == "<clinit>" || method == "<init>" && (classDesc.contains("SecureRandom") || classDesc.contains("Collator")) {
        return .void
    }
    if method == "<sput>" { return .void }

    if classDesc.contains("MessageDigest") {
        switch method {
        case "<init>":
            return .void
        case "getInstance":
            let algorithm = dvlCryptoStringArg(vm, args, 0) ?? "SHA-256"
            let ref = vm.newObject("Ljava/security/MessageDigest;")
            vm.setNativeObject(DVLDigestState(algorithm: algorithm), for: ref)
            return .object(ref)
        case "update":
            guard let state: DVLDigestState = vm.nativeObject(for: receiver) else {
                throw DalvikError.runtime("MessageDigest non initialisé.")
            }
            if args.count >= 3, args[0].kind == DVKind.object, args[0].ref != 0, vm.isArray(args[0].ref) {
                let all = [UInt8](vm.byteArrayData(args[0].ref))
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                if offset < end { state.update(Array(all[offset..<end])) }
            } else {
                state.update(dvlCryptoBytesArg(vm, args, 0))
            }
            return .void
        case "digest":
            guard let state: DVLDigestState = vm.nativeObject(for: receiver) else {
                throw DalvikError.runtime("MessageDigest non initialisé.")
            }
            if args.count >= 3, args[0].kind == DVKind.object, args[0].ref != 0, vm.isArray(args[0].ref) {
                let all = [UInt8](vm.byteArrayData(args[0].ref))
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                if offset < end { state.update(Array(all[offset..<end])) }
            } else if let first = args.first {
                state.update(dvlCryptoBytes(vm, first))
            }
            let output = try state.finalize()
            if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                let target = first.ref
                if !output.isEmpty, vm.arrayLength(target) >= output.count {
                    for (index, byte) in output.enumerated() {
                        _ = vm.setArrayByte(target, index, byte)
                    }
                }
                return .int32(Int32(output.count))
            }
            return dvlCryptoArray(vm, output)
        case "reset":
            if let state: DVLDigestState = vm.nativeObject(for: receiver) { state.buffer.removeAll() }
            return .void
        case "getAlgorithm":
            let state: DVLDigestState? = vm.nativeObject(for: receiver)
            return .object(vm.newString(state?.algorithm ?? "SHA-256"))
        case "getDigestLength":
            return .int32(32)
        case "isEqual":
            return .bool(dvlCryptoBytesArg(vm, args, 0) == dvlCryptoBytesArg(vm, args, 1))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("SecureRandom") {
        switch method {
        case "nextBytes":
            let ref = DVLSupport.ref(args, 0)
            if ref != 0, vm.isArray(ref) {
                let count = vm.arrayLength(ref)
                for index in 0..<count {
                    _ = vm.setArrayByte(ref, index, UInt8.random(in: 0...255))
                }
            }
            return .void
        case "nextInt":
            if args.isEmpty { return .int32(Int32.random(in: Int32.min...Int32.max)) }
            let bound = Int(args[0].intValue)
            guard bound > 0 else { throw DalvikError.runtime("Borne aléatoire invalide.") }
            return .int32(Int32.random(in: 0..<Int32(bound)))
        case "nextLong", "nextDouble", "nextFloat", "nextBoolean", "setSeed":
            if method == "nextLong" { return .long(Int64.random(in: Int64.min...Int64.max)) }
            if method == "nextBoolean" { return .bool(Bool.random()) }
            if method == "nextFloat" { return .float(Float.random(in: 0..<1)) }
            if method == "nextDouble" { return .double(Double.random(in: 0..<1)) }
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("SecretKeySpec") || classDesc.contains("IvParameterSpec") || classDesc.contains("GCMParameterSpec") {
        if method == "<init>" {
            if classDesc.contains("GCMParameterSpec") {
                let tagLength = Int(args.count > 0 ? args[0].intValue : 128)
                let iv = dvlCryptoBytesArg(vm, args, 1)
                vm.setNativeObject(DVLGCMParamsState(tagLength: max(12, tagLength / 8), iv: iv), for: receiver)
                return .void
            }
            if classDesc.contains("IvParameterSpec") {
                let iv: [UInt8]
                if args.count >= 3 {
                    let all = dvlCryptoBytesArg(vm, args, 0)
                    let offset = max(0, Int(args[1].intValue))
                    let length = max(0, Int(args[2].intValue))
                    let end = min(all.count, offset + length)
                    iv = offset < end ? Array(all[offset..<end]) : []
                } else {
                    iv = dvlCryptoBytesArg(vm, args, 0)
                }
                vm.setNativeObject(DVLIvState(iv: iv), for: receiver)
                return .void
            }
            let key: [UInt8]
            if args.count >= 4 {
                let all = dvlCryptoBytesArg(vm, args, 0)
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                key = offset < end ? Array(all[offset..<end]) : []
            } else {
                key = dvlCryptoBytesArg(vm, args, 0)
            }
            let algorithm = dvlCryptoStringArg(vm, args, args.count > 1 ? 1 : 0) ?? "RAW"
            vm.setNativeObject(DVLKeyState(algorithm: algorithm, key: key), for: receiver)
            return .void
        }
        switch method {
        case "getEncoded":
            if let state: DVLKeyState = vm.nativeObject(for: receiver) { return dvlCryptoArray(vm, state.key) }
            if let state: DVLIvState = vm.nativeObject(for: receiver) { return dvlCryptoArray(vm, state.iv) }
            if let state: DVLGCMParamsState = vm.nativeObject(for: receiver) { return dvlCryptoArray(vm, state.iv) }
            return .nullObject
        case "getAlgorithm":
            let state: DVLKeyState? = vm.nativeObject(for: receiver)
            return .object(vm.newString(state?.algorithm ?? "RAW"))
        case "getFormat":
            return .object(vm.newString("RAW"))
        case "getIV":
            if let state: DVLGCMParamsState = vm.nativeObject(for: receiver) { return dvlCryptoArray(vm, state.iv) }
            if let state: DVLIvState = vm.nativeObject(for: receiver) { return dvlCryptoArray(vm, state.iv) }
            return .nullObject
        case "getTLen":
            let state: DVLGCMParamsState? = vm.nativeObject(for: receiver)
            return .int32(Int32((state?.tagLength ?? 16) * 8))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Cipher") {
        if method == "getInstance" {
            let transformation = dvlCryptoStringArg(vm, args, 0) ?? "AES/ECB/PKCS5Padding"
            let ref = vm.newObject("Ljavax/crypto/Cipher;")
            vm.setNativeObject(DVLCipherState(transformation: transformation), for: ref)
            return .object(ref)
        }
        guard let state: DVLCipherState = vm.nativeObject(for: receiver) else {
            throw DalvikError.runtime("Chiffreur non initialisé.")
        }
        switch method {
        case "<init>", "reset":
            return .void
        case "init":
            let mode = args.count > 0 ? args[0].intValue : 1
            state.encrypting = mode != 2
            let keyRef = DVLSupport.ref(args, 1)
            state.key = dvlCryptoKeyBytes(vm, keyRef)
            state.iv = []
            state.tagLength = 16
            state.pending = []
            if args.count > 2 {
                let paramRef = DVLSupport.ref(args, 2)
                if let iv: DVLIvState = vm.nativeObject(for: paramRef) {
                    state.iv = iv.iv
                } else if let gcm: DVLGCMParamsState = vm.nativeObject(for: paramRef) {
                    state.iv = gcm.iv
                    state.tagLength = gcm.tagLength
                }
            }
            return .void
        case "update":
            let input: [UInt8]
            if args.count >= 3 {
                let all = dvlCryptoBytesArg(vm, args, 0)
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                input = offset < end ? Array(all[offset..<end]) : []
            } else {
                input = dvlCryptoBytesArg(vm, args, 0)
            }
            state.pending.append(contentsOf: input)
            return dvlCryptoArray(vm, [])
        case "doFinal":
            var input: [UInt8] = []
            if args.count >= 3 {
                let all = dvlCryptoBytesArg(vm, args, 0)
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                input = offset < end ? Array(all[offset..<end]) : []
            } else if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                input = dvlCryptoBytes(vm, first)
            }
            if !state.pending.isEmpty {
                input = state.pending + input
                state.pending = []
            }
            let output = try dvlCipherApply(state, input: input)
            if signature.hasSuffix(")I"), let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                let target = first.ref
                for (index, byte) in output.enumerated() where index < vm.arrayLength(target) {
                    _ = vm.setArrayByte(target, index, byte)
                }
                return .int32(Int32(output.count))
            }
            return dvlCryptoArray(vm, output)
        case "getIV":
            return state.iv.isEmpty ? .nullObject : dvlCryptoArray(vm, state.iv)
        case "getBlockSize":
            return .int32(state.algorithm.uppercased().contains("AES") ? 16 : 0)
        case "getOutputSize":
            let size = Int(args.first?.intValue ?? 0)
            if state.algorithm.uppercased().contains("AES") && !state.mode.contains("GCM") {
                let block = 16
                return .int32(Int32(((size / block) + 1) * block))
            }
            return .int32(Int32(size + 16))
        case "getAlgorithm", "getProvider":
            return .object(vm.newString(state.transformation))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Mac") {
        if method == "getInstance" {
            let algorithm = dvlCryptoStringArg(vm, args, 0) ?? "HmacSHA256"
            let ref = vm.newObject("Ljavax/crypto/Mac;")
            vm.setNativeObject(DVLMacState(algorithm: algorithm), for: ref)
            return .object(ref)
        }
        guard let state: DVLMacState = vm.nativeObject(for: receiver) else {
            throw DalvikError.runtime("Mac non initialisé.")
        }
        switch method {
        case "<init>", "reset":
            state.buffer.removeAll()
            return .void
        case "init":
            state.key = dvlCryptoKeyBytes(vm, DVLSupport.ref(args, 0))
            state.buffer.removeAll()
            return .void
        case "update":
            if args.count >= 3 {
                let all = dvlCryptoBytesArg(vm, args, 0)
                let offset = max(0, Int(args[1].intValue))
                let length = max(0, Int(args[2].intValue))
                let end = min(all.count, offset + length)
                if offset < end { state.buffer.append(contentsOf: all[offset..<end]) }
            } else if let first = args.first, first.kind == DVKind.int || first.kind == DVKind.byte {
                state.buffer.append(UInt8(truncatingIfNeeded: first.intValue))
            } else {
                state.buffer.append(contentsOf: dvlCryptoBytesArg(vm, args, 0))
            }
            return .void
        case "doFinal":
            let output = try state.compute()
            if signature.hasSuffix(")I"), let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                let target = first.ref
                let offset = args.count > 1 ? max(0, Int(args[1].intValue)) : 0
                let limit = min(output.count, max(0, vm.arrayLength(target) - offset))
                for index in 0..<limit {
                    _ = vm.setArrayByte(target, offset + index, output[index])
                }
                return .int32(Int32(output.count))
            }
            return dvlCryptoArray(vm, output)
        case "getMacLength":
            return .int32(32)
        case "getAlgorithm":
            return .object(vm.newString(state.algorithm))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("PBEKeySpec") {
        switch method {
        case "<init>":
            let password = dvlCryptoChars(vm, args.first)
            let salt = args.count > 1 ? dvlCryptoChars(vm, args[1]) : []
            let iterations = args.count > 2 ? Int(args[2].intValue) : 0
            let keyLength = args.count > 3 ? Int(args[3].intValue) : 0
            vm.setNativeObject(DVLPbeKeySpecState(password: password, salt: salt, iterations: iterations, keyLength: keyLength), for: receiver)
            return .void
        case "getPassword", "getSalt":
            guard let state: DVLPbeKeySpecState = vm.nativeObject(for: receiver) else { return .nullObject }
            return dvlCryptoArray(vm, method == "getPassword" ? state.password : state.salt)
        case "getIterationCount":
            let state: DVLPbeKeySpecState? = vm.nativeObject(for: receiver)
            return .int32(Int32(state?.iterations ?? 0))
        case "getKeyLength":
            let state: DVLPbeKeySpecState? = vm.nativeObject(for: receiver)
            return .int32(Int32(state?.keyLength ?? 0))
        case "clearPassword":
            if let state: DVLPbeKeySpecState = vm.nativeObject(for: receiver) { state.password = [] }
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("SecretKeyFactory") {
        if method == "getInstance" {
            let algorithm = dvlCryptoStringArg(vm, args, 0) ?? "PBKDF2WithHmacSHA1"
            let ref = vm.newObject("Ljavax/crypto/SecretKeyFactory;")
            vm.setNativeObject(DVLFactoryState(algorithm: algorithm), for: ref)
            return .object(ref)
        }
        if method == "generateSecret" {
            guard let factory: DVLFactoryState = vm.nativeObject(for: receiver), let spec: DVLPbeKeySpecState = vm.nativeObject(for: DVLSupport.ref(args, 0)) else {
                throw DalvikError.runtime("Spécification de clé non prise en charge.")
            }
            let upper = factory.algorithm.uppercased()
            let variant: CryptoSwift.HMAC.Variant
            if upper.contains("SHA256") {
                variant = .sha2(.sha256)
            } else if upper.contains("SHA512") {
                variant = .sha2(.sha512)
            } else {
                variant = .sha1
            }
            let length = max(1, spec.keyLength > 0 ? spec.keyLength / 8 : 16)
            let derived = try PKCS5.PBKDF2(
                password: spec.password,
                salt: spec.salt,
                iterations: max(1, spec.iterations),
                keyLength: length,
                variant: variant
            ).calculate()
            return .object(dvlCryptoKeyRef(vm, derived, algorithm: "PBKDF2"))
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }

    if classDesc.contains("KeyGenerator") {
        if method == "getInstance" {
            let algorithm = dvlCryptoStringArg(vm, args, 0) ?? "AES"
            let ref = vm.newObject("Ljavax/crypto/KeyGenerator;")
            vm.setNativeObject(DVLKeyGeneratorState(algorithm: algorithm), for: ref)
            return .object(ref)
        }
        guard let state: DVLKeyGeneratorState = vm.nativeObject(for: receiver) else {
            throw DalvikError.runtime("Générateur de clé non initialisé.")
        }
        switch method {
        case "<init>", "init":
            if args.count == 1 || (args.count == 2 && args[0].kind != DVKind.object) {
                let bits = Int(args[0].intValue)
                if bits > 0 { state.bits = bits }
            } else if let first = args.first, first.kind == DVKind.int {
                state.bits = Int(first.intValue)
            }
            return .void
        case "generateKey":
            let upper = state.algorithm.uppercased()
            let defaultBits = upper.contains("AES") ? 256 : 256
            let requested = state.bits > 0 ? state.bits : defaultBits
            let count = max(16, min(64, requested / 8))
            let bytes = (0..<count).map { _ in UInt8.random(in: 0...255) }
            return .object(dvlCryptoKeyRef(vm, bytes, algorithm: state.algorithm))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Base64") {
        switch method {
        case "getEncoder":
            let ref = vm.newObject("Ljava/util/Base64$Encoder;")
            vm.setNativeObject(DVLBase64State(urlSafe: false), for: ref)
            return .object(ref)
        case "getUrlEncoder":
            let ref = vm.newObject("Ljava/util/Base64$Encoder;")
            vm.setNativeObject(DVLBase64State(urlSafe: true), for: ref)
            return .object(ref)
        case "getDecoder":
            let ref = vm.newObject("Ljava/util/Base64$Decoder;")
            vm.setNativeObject(DVLBase64State(urlSafe: false), for: ref)
            return .object(ref)
        case "getUrlDecoder":
            let ref = vm.newObject("Ljava/util/Base64$Decoder;")
            vm.setNativeObject(DVLBase64State(urlSafe: true), for: ref)
            return .object(ref)
        case "getMimeEncoder", "getMimeDecoder":
            let ref = vm.newObject(classDesc.contains("Decoder") ? "Ljava/util/Base64$Decoder;" : "Ljava/util/Base64$Encoder;")
            vm.setNativeObject(DVLBase64State(urlSafe: false), for: ref)
            return .object(ref)
        default:
            break
        }
        if classDesc.contains("Encoder") {
            let state: DVLBase64State = vm.nativeObject(for: receiver) ?? DVLBase64State(urlSafe: false)
            switch method {
            case "withoutPadding":
                state.padding = false
                return .object(receiver)
            case "withPadding":
                state.padding = true
                return .object(receiver)
            case "encode", "encodeToString":
                let bytes = dvlCryptoBytesArg(vm, args, 0)
                var encoded = Data(bytes).base64EncodedString()
                if state.urlSafe {
                    encoded = encoded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                }
                if !state.padding {
                    encoded = encoded.replacingOccurrences(of: "=", with: "")
                }
                if method == "encodeToString" { return .object(vm.newString(encoded)) }
                return dvlCryptoArray(vm, Array(encoded.utf8))
            default:
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }
        if classDesc.contains("Decoder") {
            let state: DVLBase64State = vm.nativeObject(for: receiver) ?? DVLBase64State(urlSafe: false)
            guard method == "decode" else {
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
            var raw: String
            if let text = dvlCryptoStringArg(vm, args, 0) {
                raw = text
            } else {
                raw = String(data: Data(dvlCryptoBytesArg(vm, args, 0)), encoding: .utf8) ?? ""
            }
            raw = raw.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: " ", with: "")
            if state.urlSafe {
                raw = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            }
            while raw.count % 4 != 0 { raw += "=" }
            guard let decoded = Data(base64Encoded: raw, options: [.ignoreUnknownCharacters]) else {
                throw DalvikError.runtime("Chaîne Base64 invalide.")
            }
            return .object(vm.newByteArray(from: decoded))
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }

    if classDesc.contains("Collator") {
        switch method {
        case "getInstance":
            let ref = vm.newObject("Ljava/text/Collator;")
            vm.setNativeObject(DVLFactoryState(algorithm: "collator"), for: ref)
            return .object(ref)
        case "compare":
            let left = dvlCryptoStringArg(vm, args, 0) ?? ""
            let right = dvlCryptoStringArg(vm, args, 1) ?? ""
            return .int32(Int32(left.compare(right, options: [.caseInsensitive, .diacriticInsensitive]).rawValue))
        case "equals":
            return .bool((dvlCryptoStringArg(vm, args, 0) ?? "") == (dvlCryptoStringArg(vm, args, 1) ?? ""))
        case "setStrength", "setDecomposition":
            return .void
        case "getStrength", "getDecomposition":
            return .int32(0)
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}
