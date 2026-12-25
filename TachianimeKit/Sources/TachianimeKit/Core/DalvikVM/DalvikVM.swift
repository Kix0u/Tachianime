import CDalvikVM
import Foundation

// MARK: - Recursion guard

/// Bounds nested Swift <-> JVM entries on one thread. Extension bytecode can call a
/// host shim synchronously and that shim can call back into extension bytecode; an
/// unbounded cycle would exhaust the native stack (SIGBUS on iOS). The guard turns
/// any cycle deeper than `maxDepth` into a regular Swift error instead of a crash.
enum DalvikRecursionGuard {
    static let maxDepth = 64
    private static let depthKey = "app.tachianime.bridgeRecursionDepth"

    static var currentDepth: Int {
        guard let stored = Thread.current.threadDictionary[depthKey] else { return 0 }
        if let number = stored as? NSNumber { return number.intValue }
        if let value = stored as? Int { return value }
        return 0
    }

    /// Runs `body` with the per-thread nesting counter incremented. The counter is
    /// always restored, including when `body` throws or the limit is exceeded.
    static func withGuard<T>(_ context: @autoclosure () -> String, _ body: () throws -> T) throws -> T {
        let dictionary = Thread.current.threadDictionary
        let nextDepth = currentDepth + 1
        guard nextDepth <= maxDepth else {
            throw DalvikError.runtime(
                "Récursion Swift/JVM excessive (\(maxDepth) niveaux imbriqués) lors de l'appel \(context())."
            )
        }
        dictionary[depthKey] = NSNumber(value: nextDepth)
        defer {
            if nextDepth <= 1 {
                dictionary.removeObject(forKey: depthKey)
            } else {
                dictionary[depthKey] = NSNumber(value: nextDepth - 1)
            }
        }
        return try body()
    }
}

// MARK: - Native shim registry

typealias DalvikShimHandler = (_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue

/// Routes calls to native classes, interfaces and helpers to Swift shims.
final class DalvikShimRegistry: @unchecked Sendable {
    weak var vm: DalvikVM?

    private let lock = NSRecursiveLock()
    private var exactHandlers: [String: DalvikShimHandler] = [:]
    private var prefixHandlers: [(prefix: String, handler: DalvikShimHandler)] = []
    private var fallbackHandlers: [DalvikShimHandler] = []
    private var descriptors: Set<String> = []

    func attach(vm: DalvikVM) {
        lock.lock()
        self.vm = vm
        lock.unlock()
    }

    var registeredClassNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(descriptors)
    }

    func register(classes: [String], handler: @escaping DalvikShimHandler) {
        var newDescriptors: [String] = []
        lock.lock()
        for descriptor in classes {
            exactHandlers[descriptor] = handler
            if descriptors.insert(descriptor).inserted {
                newDescriptors.append(descriptor)
            }
        }
        let currentVM = vm
        lock.unlock()
        for descriptor in newDescriptors {
            currentVM?.registerNativeDescriptor(descriptor)
        }
    }

    func register(prefix: String, handler: @escaping DalvikShimHandler) {
        lock.lock()
        prefixHandlers.removeAll { $0.prefix == prefix }
        prefixHandlers.append((prefix, handler))
        prefixHandlers.sort { $0.prefix.count > $1.prefix.count }
        lock.unlock()
    }

    /// Adds a fallback handler. Fallbacks are tried in registration order when no exact
    /// class or prefix handler matches; a handler opts out by throwing `DalvikError.methodNotFound`.
    func registerFallback(_ handler: @escaping DalvikShimHandler) {
        lock.lock()
        fallbackHandlers.append(handler)
        lock.unlock()
    }

    func dispatch(_ vm: DalvikVM, classDesc: String, method: String, signature: String, receiver: UInt32, args: [DVValue]) throws -> DVValue {
        var handler: DalvikShimHandler?
        var fallbacks: [DalvikShimHandler] = []
        lock.lock()
        if let exact = exactHandlers[classDesc] {
            handler = exact
        } else if let prefix = prefixHandlers.first(where: { classDesc.hasPrefix($0.prefix) }) {
            handler = prefix.handler
        } else {
            fallbacks = fallbackHandlers
        }
        lock.unlock()
        if let handler {
            return try handler(vm, classDesc, method, signature, receiver, args)
        }
        for fallback in fallbacks {
            do {
                return try fallback(vm, classDesc, method, signature, receiver, args)
            } catch DalvikError.methodNotFound {
                continue
            }
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - C callback trampoline

private func dalvikCString(_ pointer: UnsafePointer<CChar>?) -> String {
    guard let pointer else { return "" }
    return String(cString: pointer)
}

let dalvikNativeTrampoline: @convention(c) (
    UnsafeMutableRawPointer?,
    OpaquePointer?,
    UnsafePointer<CChar>?,
    UnsafePointer<CChar>?,
    UnsafePointer<CChar>?,
    UInt32,
    UnsafePointer<dv_value>?,
    Int32,
    UnsafeMutablePointer<dv_value>?
) -> Int32 = { context, vmPointer, classPointer, methodPointer, signaturePointer, receiver, rawArgs, argc, outPointer in
    guard let context, let vmPointer else { return -1 }
    let registry = Unmanaged<DalvikShimRegistry>.fromOpaque(context).takeUnretainedValue()
    guard let vm = registry.vm, vm.handle == vmPointer else {
        dv_vm_raise_message(vmPointer, "Session JVM inactive.")
        return -1
    }
    let classDesc = dalvikCString(classPointer)
    let method = dalvikCString(methodPointer)
    let signature = dalvikCString(signaturePointer)
    var args: [DVValue] = []
    if let rawArgs, argc > 0 {
        args.reserveCapacity(Int(argc))
        for index in 0..<Int(argc) {
            args.append(DVValue(rawArgs[index]))
        }
    }
    do {
        let result = try DalvikRecursionGuard.withGuard("\(classDesc)->\(method)\(signature)") {
            try registry.dispatch(vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
        if let outPointer {
            outPointer.pointee = result.cValue
        }
        return 0
    } catch {
        let message: String
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            message = description
        } else {
            message = error.localizedDescription
        }
        dv_vm_raise_message(vmPointer, message.isEmpty ? "Erreur native inconnue." : message)
        return -1
    }
}

// MARK: - VM wrapper

/// Swift owner of one C virtual machine. Every VM instance is used from a single serial queue.
final class DalvikVM: @unchecked Sendable {
    let handle: OpaquePointer
    let registry: DalvikShimRegistry
    private let lock = NSRecursiveLock()
    /// The C parser keeps raw pointers into the DEX image, so every image lives in an
    /// owned buffer that stays at a fixed address until the VM and the parser release it.
    private var dexHandles: [(dex: OpaquePointer, buffer: UnsafeMutableRawPointer)] = []
    private var nativeObjects: [UInt32: AnyObject] = [:]

    init(registry: DalvikShimRegistry = DalvikShimRegistry()) throws {
        guard let runtimeDirectory = DexToClassConverter.runtimeDirectory() else {
            throw DalvikError.runtime(Self.missingRuntimeMessage())
        }
        self.registry = registry
        var config = dv_vm_config(
            ctx: Unmanaged.passUnretained(registry).toOpaque(),
            handler: dalvikNativeTrampoline
        )
        var created: OpaquePointer?
        var errorBuffer = [CChar](repeating: 0, count: 16384)
        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer in
            dv_vm_create(&config, &created, buffer.baseAddress, buffer.count)
        }
        guard status == 0, let created else {
            throw DalvikError.runtime(Self.errorMessage(errorBuffer))
        }
        self.handle = created
        _ = runtimeDirectory.path.withCString { dv_vm_set_runtime_dir(self.handle, $0) }
        registry.attach(vm: self)
        for descriptor in registry.registeredClassNames {
            registerNativeDescriptor(descriptor)
        }
    }

    deinit {
        dv_vm_destroy(handle)
        for item in dexHandles {
            dv_dex_free(item.dex)
            item.buffer.deallocate()
        }
    }

    private static func errorMessage(_ buffer: [CChar]) -> String {
        let text = buffer.withUnsafeBufferPointer { pointer -> String in
            guard let base = pointer.baseAddress else { return "" }
            return String(cString: base)
        }
        return text.isEmpty ? "Erreur JVM inconnue." : text
    }

    /// Candidate locations of the bundled `JvmRuntime` folder inside `Tachianime.app`.
    static func bundledRuntimeCandidates() -> [URL] {
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "JvmRuntime", withExtension: nil) {
            candidates.append(bundled)
        }
        if let resources = Bundle.main.resourceURL {
            let url = resources.appendingPathComponent("JvmRuntime", isDirectory: true)
            if !candidates.contains(url) { candidates.append(url) }
        }
        let root = Bundle.main.bundleURL.appendingPathComponent("JvmRuntime", isDirectory: true)
        if !candidates.contains(root) { candidates.append(root) }
        return candidates
    }

    /// Error shown when the app bundle does not embed the JVM runtime JARs fetched by
    /// `scripts/fetch_jvm_runtime.sh` (jdk23.jar, kotlin-stdlib, kotlinx-serialization and
    /// kotlinx-coroutines). A missing `kotlin-stdlib` makes extension class initialization
    /// fail with a generic allocation error, so the cause is reported explicitly here.
    static func missingRuntimeMessage() -> String {
        let candidates = bundledRuntimeCandidates()
        var bestMissing: [String] = [
            "jdk23.jar",
            "kotlin-stdlib-*.jar",
            "kotlinx-serialization-json-jvm-*.jar",
            "kotlinx-coroutines-core-jvm-*.jar"
        ]
        var location = candidates.first?.path ?? "Bundle.main/JvmRuntime"
        for candidate in candidates {
            let missing = DexToClassConverter.missingRuntimeArtifacts(in: candidate)
            if missing.count < bestMissing.count {
                bestMissing = missing
                location = candidate.path
            }
            if missing.isEmpty {
                break
            }
        }
        let listing = bestMissing.isEmpty
            ? "jdk23.jar, kotlin-stdlib-*.jar, kotlinx-serialization-json-jvm-*.jar, kotlinx-coroutines-core-jvm-*.jar"
            : bestMissing.joined(separator: ", ")
        return "Runtime JVM embarqué incomplet dans \(location) : \(listing). "
            + "Exécutez scripts/fetch_jvm_runtime.sh avant de générer le projet Xcode."
    }

    func registerNativeDescriptor(_ descriptor: String) {
        let context = Unmanaged.passUnretained(registry).toOpaque()
        _ = descriptor.withCString { value in
            dv_vm_register_native_class(handle, value, dalvikNativeTrampoline, context)
        }
    }

    /// Uses the JAR translated at installation time as the JVM class source.
    func setCachedJar(_ path: String) {
        path.withCString { dv_vm_set_cached_jar(handle, $0) }
    }

    // MARK: DEX loading

    func addDEX(_ data: Data) throws {
        let size = data.count
        let byteCount = max(size, 1)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<UInt8>.alignment)
        let bytes = buffer.bindMemory(to: UInt8.self, capacity: byteCount)
        if size > 0 {
            data.copyBytes(to: bytes, count: size)
        }
        var dex: OpaquePointer?
        var errorBuffer = [CChar](repeating: 0, count: 16384)
        let status = errorBuffer.withUnsafeMutableBufferPointer { errorPointer -> Int32 in
            dv_dex_load(UnsafePointer(bytes), size, &dex, errorPointer.baseAddress, errorPointer.count)
        }
        guard status == 0, let dex else {
            buffer.deallocate()
            throw DalvikError.invalidDEX(Self.errorMessage(errorBuffer))
        }
        var addError = [CChar](repeating: 0, count: 16384)
        let addStatus = addError.withUnsafeMutableBufferPointer { errorPointer in
            dv_vm_add_dex(handle, dex, errorPointer.baseAddress, errorPointer.count)
        }
        guard addStatus == 0 else {
            dv_dex_free(dex)
            buffer.deallocate()
            throw DalvikError.invalidDEX(Self.errorMessage(addError))
        }
        lock.lock()
        dexHandles.append((dex, buffer))
        lock.unlock()
    }

    // MARK: Invocation

    func callNative(
        classDesc: String,
        method: String,
        signature: String,
        receiver: UInt32 = 0,
        args: [DVValue] = []
    ) throws -> DVValue {
        return try DalvikRecursionGuard.withGuard("\(classDesc)->\(method)\(signature)") {
            try registry.dispatch(self, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
        }
    }

    func invokeRef(
        receiver: UInt32,
        method: String,
        signature: String,
        args: [DVValue] = []
    ) throws -> DVValue {
        return try DalvikRecursionGuard.withGuard("\(method)\(signature)") {
            var out = dv_value()
            var errorBuffer = [CChar](repeating: 0, count: 16384)
            let rawArgs = args.map { $0.cValue }
            let status = errorBuffer.withUnsafeMutableBufferPointer { buffer -> Int32 in
                method.withCString { methodPtr in
                    signature.withCString { signaturePtr in
                        rawArgs.withUnsafeBufferPointer { argsBuffer in
                            dv_vm_invoke_ref(
                                handle,
                                receiver,
                                methodPtr,
                                signaturePtr,
                                argsBuffer.baseAddress,
                                Int32(rawArgs.count),
                                &out,
                                buffer.baseAddress,
                                buffer.count
                            )
                        }
                    }
                }
            }
            guard status == 0 else {
                throw DalvikError.runtime(Self.errorMessage(errorBuffer))
            }
            return DVValue(out)
        }
    }

    /// Asks the engine for the concrete descriptor of `method` with `argumentCount` parameters
    /// on the runtime class of `receiver` (superclass chain, interfaces and bridge methods).
    /// Returns nil when no executable or native method matches.
    func resolveMethodSignature(receiver: UInt32, method: String, argumentCount: Int) -> String? {
        guard receiver != 0, !method.isEmpty, argumentCount >= 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 512)
        let status = method.withCString { methodPtr -> Int32 in
            buffer.withUnsafeMutableBufferPointer { outBuffer -> Int32 in
                guard let base = outBuffer.baseAddress else { return 1 }
                return dv_vm_resolve_signature(handle, receiver, methodPtr, Int32(argumentCount), base, outBuffer.count)
            }
        }
        guard status == 0 else { return nil }
        let signature = buffer.withUnsafeBufferPointer { pointer -> String in
            guard let base = pointer.baseAddress else { return "" }
            return String(cString: base)
        }
        return signature.isEmpty ? nil : signature
    }

    func invokeStatic(
        classDesc: String,
        method: String,
        signature: String,
        args: [DVValue] = []
    ) throws -> DVValue {
        return try DalvikRecursionGuard.withGuard("\(classDesc)->\(method)\(signature)") {
            var out = dv_value()
            var errorBuffer = [CChar](repeating: 0, count: 16384)
            let rawArgs = args.map { $0.cValue }
            let status = errorBuffer.withUnsafeMutableBufferPointer { buffer -> Int32 in
                classDesc.withCString { classPtr in
                    method.withCString { methodPtr in
                        signature.withCString { signaturePtr in
                            rawArgs.withUnsafeBufferPointer { argsBuffer in
                                dv_vm_static_invoke(
                                    handle,
                                    classPtr,
                                    methodPtr,
                                    signaturePtr,
                                    argsBuffer.baseAddress,
                                    Int32(rawArgs.count),
                                    &out,
                                    buffer.baseAddress,
                                    buffer.count
                                )
                            }
                        }
                    }
                }
            }
            guard status == 0 else {
                throw DalvikError.runtime(Self.errorMessage(errorBuffer))
            }
            return DVValue(out)
        }
    }

    func invoke(
        classDesc: String = "",
        method: String,
        signature: String,
        receiver: UInt32 = 0,
        args: [DVValue] = []
    ) throws -> DVValue {
        return try DalvikRecursionGuard.withGuard("invoke \(method)\(signature)") {
            var out = dv_value()
            var errorBuffer = [CChar](repeating: 0, count: 16384)
            let rawArgs = args.map { $0.cValue }
            let status = errorBuffer.withUnsafeMutableBufferPointer { buffer -> Int32 in
                classDesc.withCString { classPtr in
                    method.withCString { methodPtr in
                        signature.withCString { signaturePtr in
                            rawArgs.withUnsafeBufferPointer { argsBuffer in
                                dv_vm_invoke(
                                    handle,
                                    classPtr,
                                    methodPtr,
                                    signaturePtr,
                                    receiver,
                                    argsBuffer.baseAddress,
                                    Int32(rawArgs.count),
                                    &out,
                                    buffer.baseAddress,
                                    buffer.count
                                )
                            }
                        }
                    }
                }
            }
            guard status == 0 else {
                throw DalvikError.runtime(Self.errorMessage(errorBuffer))
            }
            return DVValue(out)
        }
    }

    func newInstance(_ classDesc: String) throws -> UInt32 {
        var ref: UInt32 = 0
        var errorBuffer = [CChar](repeating: 0, count: 16384)
        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer -> Int32 in
            classDesc.withCString { classPtr in
                dv_vm_new_instance(handle, classPtr, &ref, buffer.baseAddress, buffer.count)
            }
        }
        guard status == 0, ref != 0 else {
            throw DalvikError.runtime(Self.errorMessage(errorBuffer))
        }
        return ref
    }

    /// Allocates an instance without running a constructor.
    func newObject(_ classDesc: String, native: AnyObject? = nil) -> UInt32 {
        let ref = classDesc.withCString { dv_new_object(handle, $0) }
        if let native, ref != 0 {
            setNativeObject(native, for: ref)
        }
        return ref
    }

    /// Allocates an instance and reports the detailed failure reason (class declared in
    /// the DEX but absent from the translated JAR, missing Kotlin runtime, exception in
    /// `<clinit>`, ...). Unlike `newObject`, this preserves the C error message.
    func newObjectChecked(_ classDesc: String) throws -> UInt32 {
        var ref: UInt32 = 0
        var errorBuffer = [CChar](repeating: 0, count: 16384)
        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer -> Int32 in
            classDesc.withCString { classPtr in
                dv_vm_new_object_checked(handle, classPtr, &ref, buffer.baseAddress, buffer.count)
            }
        }
        guard status == 0, ref != 0 else {
            throw DalvikError.runtime(Self.errorMessage(errorBuffer))
        }
        return ref
    }

    /// Allocates an instance and runs a constructor on it.
    func construct(
        _ classDesc: String,
        signature: String = "()V",
        args: [DVValue] = [],
        native: AnyObject? = nil
    ) throws -> UInt32 {
        return try DalvikRecursionGuard.withGuard("construct \(classDesc)\(signature)") {
            let ref = try newObjectChecked(classDesc)
            if let native {
                setNativeObject(native, for: ref)
            }
            _ = try invoke(classDesc: classDesc, method: "<init>", signature: signature, receiver: ref, args: args)
            return ref
        }
    }

    // MARK: Heap helpers

    func newString(_ value: String) -> UInt32 {
        value.withCString { dv_new_string(handle, $0) }
    }

    func string(_ ref: UInt32) -> String? {
        guard ref != 0, let pointer = dv_string_cstr(handle, ref) else { return nil }
        return String(cString: pointer)
    }

    func stringValue(of value: DVValue) -> String? {
        guard value.kind == DVKind.object, value.ref != 0 else { return nil }
        return string(value.ref)
    }

    func className(_ ref: UInt32) -> String? {
        guard ref != 0, let pointer = dv_ref_class(handle, ref) else { return nil }
        return String(cString: pointer)
    }

    func isString(_ ref: UInt32) -> Bool {
        dv_ref_is_string(handle, ref) != 0
    }

    func isArray(_ ref: UInt32) -> Bool {
        dv_ref_is_array(handle, ref) != 0
    }

    // MARK: Dynamic fields

    func fieldValue(_ ref: UInt32, _ name: String) -> DVValue? {
        guard ref != 0 else { return nil }
        var out = dv_value()
        let status = name.withCString { dv_field_get(handle, ref, $0, &out) }
        guard status == 0 else { return nil }
        let value = DVValue(out)
        return value.isVoid ? nil : value
    }

    func fieldString(_ ref: UInt32, _ name: String) -> String? {
        guard ref != 0 else { return nil }
        return name.withCString { pointer in
            guard let value = dv_field_get_string(handle, ref, pointer) else { return nil }
            return String(cString: value)
        }
    }

    func fieldBool(_ ref: UInt32, _ name: String) -> Bool {
        fieldValue(ref, name)?.boolValue ?? false
    }

    func fieldInt(_ ref: UInt32, _ name: String) -> Int32 {
        guard ref != 0 else { return 0 }
        var out: Int32 = 0
        let status = name.withCString { dv_field_get_int(handle, ref, $0, &out) }
        if status == 0 { return out }
        return fieldValue(ref, name)?.intValue ?? 0
    }

    func fieldLong(_ ref: UInt32, _ name: String) -> Int64 {
        guard ref != 0 else { return 0 }
        var out: Int64 = 0
        let status = name.withCString { dv_field_get_long(handle, ref, $0, &out) }
        if status == 0 { return out }
        return fieldValue(ref, name)?.longValue ?? 0
    }

    func fieldFloat(_ ref: UInt32, _ name: String) -> Float {
        guard ref != 0 else { return 0 }
        var out: Float = 0
        let status = name.withCString { dv_field_get_float(handle, ref, $0, &out) }
        if status == 0 { return out }
        return fieldValue(ref, name)?.floatValue ?? 0
    }

    func fieldDouble(_ ref: UInt32, _ name: String) -> Double {
        guard ref != 0 else { return 0 }
        var out: Double = 0
        let status = name.withCString { dv_field_get_double(handle, ref, $0, &out) }
        if status == 0 { return out }
        return fieldValue(ref, name)?.doubleValue ?? 0
    }

    func fieldRef(_ ref: UInt32, _ name: String) -> UInt32 {
        guard ref != 0 else { return 0 }
        var out: UInt32 = 0
        _ = name.withCString { dv_field_get_ref(handle, ref, $0, &out) }
        if out != 0 { return out }
        if let value = fieldValue(ref, name), value.kind == DVKind.object { return value.ref }
        return 0
    }

    func setFieldValue(_ ref: UInt32, _ name: String, _ value: DVValue) {
        guard ref != 0 else { return }
        let raw = value.cValue
        _ = name.withCString { dv_field_set(handle, ref, $0, raw) }
    }

    func setFieldString(_ ref: UInt32, _ name: String, _ value: String?) {
        guard ref != 0 else { return }
        if let value {
            _ = name.withCString { fieldPointer in
                value.withCString { valuePointer in
                    dv_field_set_string(handle, ref, fieldPointer, valuePointer)
                }
            }
        } else {
            _ = name.withCString { fieldPointer in
                dv_field_set(handle, ref, fieldPointer, DVValue.nullObject.cValue)
            }
        }
    }

    func setFieldBool(_ ref: UInt32, _ name: String, _ value: Bool) {
        setFieldValue(ref, name, .bool(value))
    }

    func setFieldInt(_ ref: UInt32, _ name: String, _ value: Int32) {
        guard ref != 0 else { return }
        _ = name.withCString { dv_field_set_int(handle, ref, $0, value) }
    }

    func setFieldLong(_ ref: UInt32, _ name: String, _ value: Int64) {
        guard ref != 0 else { return }
        _ = name.withCString { dv_field_set_long(handle, ref, $0, value) }
    }

    func setFieldFloat(_ ref: UInt32, _ name: String, _ value: Float) {
        guard ref != 0 else { return }
        _ = name.withCString { dv_field_set_float(handle, ref, $0, value) }
    }

    func setFieldDouble(_ ref: UInt32, _ name: String, _ value: Double) {
        guard ref != 0 else { return }
        _ = name.withCString { dv_field_set_double(handle, ref, $0, value) }
    }

    func setFieldRef(_ ref: UInt32, _ name: String, _ value: UInt32) {
        guard ref != 0 else { return }
        _ = name.withCString { dv_field_set_ref(handle, ref, $0, value) }
    }

    // MARK: Arrays

    func newArray(elementKind: Int32, count: Int) -> UInt32 {
        dv_new_array(handle, elementKind, UInt32(max(0, count)))
    }

    func newObjectArray(_ count: Int) -> UInt32 {
        newArray(elementKind: DVKind.object, count: count)
    }

    func newIntArray(_ count: Int) -> UInt32 {
        newArray(elementKind: DVKind.int, count: count)
    }

    func newByteArray(_ count: Int) -> UInt32 {
        newArray(elementKind: DVKind.byte, count: count)
    }

    func newStringArray(_ values: [String]) -> UInt32 {
        let array = newObjectArray(values.count)
        for (index, value) in values.enumerated() {
            setArrayRef(array, index, newString(value))
        }
        return array
    }

    func newByteArray(from data: Data) -> UInt32 {
        let array = newByteArray(data.count)
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for index in 0..<data.count {
                _ = dv_array_set_byte(handle, array, Int32(index), base[index])
            }
        }
        return array
    }

    func arrayLength(_ ref: UInt32) -> Int {
        Int(dv_array_length(handle, ref))
    }

    func arrayValue(_ ref: UInt32, _ index: Int) -> DVValue? {
        guard ref != 0 else { return nil }
        var out = dv_value()
        let status = dv_array_get(handle, ref, Int32(index), &out)
        guard status == 0 else { return nil }
        return DVValue(out)
    }

    func arrayRef(_ ref: UInt32, _ index: Int) -> UInt32 {
        guard let value = arrayValue(ref, index), value.kind == DVKind.object else { return 0 }
        return value.ref
    }

    func arrayString(_ ref: UInt32, _ index: Int) -> String? {
        let element = arrayRef(ref, index)
        return element == 0 ? nil : string(element)
    }

    func arrayInt(_ ref: UInt32, _ index: Int) -> Int32 {
        guard ref != 0 else { return 0 }
        var out: Int32 = 0
        let status = dv_array_get_int(handle, ref, Int32(index), &out)
        return status == 0 ? out : 0
    }

    func setArrayValue(_ ref: UInt32, _ index: Int, _ value: DVValue) {
        guard ref != 0 else { return }
        let raw = value.cValue
        _ = dv_array_set(handle, ref, Int32(index), raw)
    }

    func setArrayRef(_ ref: UInt32, _ index: Int, _ target: UInt32) {
        setArrayValue(ref, index, .object(target))
    }

    func setArrayInt(_ ref: UInt32, _ index: Int, _ value: Int32) {
        guard ref != 0 else { return }
        _ = dv_array_set_int(handle, ref, Int32(index), value)
    }

    func byteArrayData(_ ref: UInt32) -> Data {
        var length: UInt32 = 0
        guard ref != 0, let pointer = dv_array_byte_data(handle, ref, &length), length > 0 else {
            return Data()
        }
        return Data(bytes: pointer, count: Int(length))
    }

    func setArrayByte(_ ref: UInt32, _ index: Int, _ value: UInt8) {
        guard ref != 0 else { return }
        _ = dv_array_set_byte(handle, ref, Int32(index), value)
    }

    // MARK: Native object association

    func setNativeObject(_ object: AnyObject, for ref: UInt32) {
        guard ref != 0 else { return }
        lock.lock()
        nativeObjects[ref] = object
        lock.unlock()
    }

    func nativeObject<T>(for ref: UInt32, as type: T.Type = T.self) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return nativeObjects[ref] as? T
    }

    func removeNativeObject(for ref: UInt32) {
        lock.lock()
        nativeObjects.removeValue(forKey: ref)
        lock.unlock()
    }
}
