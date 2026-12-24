import Foundation

// MARK: - Per-VM singleton objects

/// Stores one heap reference per VM for values that must keep their identity (for example
/// `IntrinsicsKt.getCOROUTINE_SUSPENDED()`), so reference comparisons in extension bytecode work.
private enum DVLKotlinStatics {
    private final class Storage: @unchecked Sendable {
        weak var vm: DalvikVM?
        let lock = NSLock()
        var refs: [String: UInt32] = [:]
    }

    private static let lock = NSLock()
    private static var states: [ObjectIdentifier: Storage] = [:]

    static func object(_ vm: DalvikVM, key: String, make: () -> UInt32) -> UInt32 {
        let identifier = ObjectIdentifier(vm)
        lock.lock()
        let store: Storage
        if let existing = states[identifier], existing.vm === vm {
            store = existing
        } else {
            let created = Storage()
            created.vm = vm
            states[identifier] = created
            store = created
        }
        lock.unlock()
        store.lock.lock()
        defer { store.lock.unlock() }
        if let existing = store.refs[key], existing != 0 { return existing }
        let created = make()
        store.refs[key] = created
        return created
    }
}

private func dvlCoroutineSuspendedRef(_ vm: DalvikVM) -> UInt32 {
    DVLKotlinStatics.object(vm, key: "COROUTINE_SUSPENDED") {
        vm.newObject("Ljava/lang/Object;")
    }
}

/// Prevents runaway forwarding when a functional interface has no concrete implementation.
private final class DVLFunctionForwardGuard: @unchecked Sendable {
    static let shared = DVLFunctionForwardGuard()
    private let lock = NSLock()
    private var active: Set<String> = []

    func enter(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active.insert(key).inserted
    }

    func leave(_ key: String) {
        lock.lock()
        active.remove(key)
        lock.unlock()
    }
}

// MARK: - Kotlin functional interfaces and lambda base classes

private func dvlKotlinFunctionArity(_ classDesc: String) -> Int? {
    guard let range = classDesc.range(of: "Lkotlin/jvm/functions/Function") else { return nil }
    let digits = classDesc[range.upperBound...].prefix { $0.isNumber }
    return Int(digits)
}

private func dvlHandleKotlinFunctionInterface(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    switch method {
    case "invoke", "invokeSuspend":
        guard receiver != 0 else { throw DalvikError.runtime("Fonction Kotlin nulle.") }
        let runtimeClass = vm.className(receiver) ?? ""
        guard runtimeClass != classDesc else {
            // A bare interface instance created natively has no lambda bytecode behind it.
            return .nullObject
        }
        let key = "\(ObjectIdentifier(vm).hashValue)|\(receiver)|\(method)"
        guard DVLFunctionForwardGuard.shared.enter(key) else {
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
        defer { DVLFunctionForwardGuard.shared.leave(key) }
        return try vm.invokeRef(receiver: receiver, method: method, signature: signature, args: args)
    case "getArity":
        return .int32(Int32(dvlKotlinFunctionArity(classDesc) ?? 0))
    case "toString":
        return .object(vm.newString(receiver != 0 ? (vm.className(receiver) ?? classDesc) : classDesc))
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

private func dvlHandleKotlinLambdaBase(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    switch method {
    case "<init>":
        if let arity = args.first(where: { $0.kind == DVKind.int }) {
            vm.setFieldInt(receiver, "arity", arity.intValue)
        }
        return .void
    case "getArity":
        return .int32(vm.fieldInt(receiver, "arity"))
    case "toString":
        return .object(vm.newString(vm.className(receiver) ?? classDesc))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object else { return .bool(false) }
        return .bool(other.ref == receiver)
    case "hashCode":
        return .int32(Int32(bitPattern: receiver))
    case "invoke", "invokeSuspend":
        return try dvlHandleKotlinFunctionInterface(vm, classDesc, method, signature, receiver, args)
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

private func dvlHandleKotlinReference(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    switch method {
    case "<init>":
        if receiver != 0 {
            if signature.hasPrefix("(ILjava/lang/Object;Ljava/lang/Class;Ljava/lang/String;Ljava/lang/String;I)"), args.count >= 6 {
                vm.setFieldInt(receiver, "arity", args[0].intValue)
                if args[1].kind == DVKind.object { vm.setFieldRef(receiver, "receiver", args[1].ref) }
                if args[2].kind == DVKind.object { vm.setFieldRef(receiver, "owner", args[2].ref) }
                vm.setFieldString(receiver, "name", DVLSupport.stringArg(vm, args, 3) ?? "")
                vm.setFieldString(receiver, "signature", DVLSupport.stringArg(vm, args, 4) ?? "")
                vm.setFieldInt(receiver, "flags", args[5].intValue)
            } else if signature.hasPrefix("(ILjava/lang/Class;Ljava/lang/String;Ljava/lang/String;I)"), args.count >= 5 {
                vm.setFieldInt(receiver, "arity", args[0].intValue)
                if args[1].kind == DVKind.object { vm.setFieldRef(receiver, "owner", args[1].ref) }
                vm.setFieldString(receiver, "name", DVLSupport.stringArg(vm, args, 2) ?? "")
                vm.setFieldString(receiver, "signature", DVLSupport.stringArg(vm, args, 3) ?? "")
                vm.setFieldInt(receiver, "flags", args[4].intValue)
            } else if signature.hasPrefix("(Ljava/lang/Class;Ljava/lang/String;Ljava/lang/String;I)"), args.count >= 4 {
                let arity: Int32
                if classDesc.contains("PropertyReference2") {
                    arity = 2
                } else if classDesc.contains("PropertyReference0") {
                    arity = 0
                } else {
                    arity = 1
                }
                vm.setFieldInt(receiver, "arity", arity)
                if args[0].kind == DVKind.object { vm.setFieldRef(receiver, "owner", args[0].ref) }
                vm.setFieldString(receiver, "name", DVLSupport.stringArg(vm, args, 1) ?? "")
                vm.setFieldString(receiver, "signature", DVLSupport.stringArg(vm, args, 2) ?? "")
                vm.setFieldInt(receiver, "flags", args[3].intValue)
            }
        }
        return .void
    case "getArity":
        return .int32(vm.fieldInt(receiver, "arity"))
    case "getName":
        return DVLSupport.resultString(vm, vm.fieldString(receiver, "name"))
    case "getSignature":
        return DVLSupport.resultString(vm, vm.fieldString(receiver, "signature"))
    case "getOwner":
        let owner = vm.fieldRef(receiver, "owner")
        return owner == 0 ? .nullObject : .object(owner)
    case "get":
        let target = vm.fieldRef(receiver, "receiver")
        return target == 0 ? .nullObject : .object(target)
    case "set":
        return .void
    case "toString":
        return .object(vm.newString(vm.fieldString(receiver, "name") ?? classDesc))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object else { return .bool(false) }
        return .bool(other.ref == receiver)
    case "hashCode":
        return .int32(Int32(bitPattern: receiver))
    case "invoke", "invokeSuspend":
        return try dvlHandleKotlinFunctionInterface(vm, classDesc, method, signature, receiver, args)
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Kotlin Result (inline value class)

private let dvlResultFailureClass = "Lkotlin/Result$Failure;"

private func dvlResultFailureRef(_ vm: DalvikVM, _ value: DVValue) -> UInt32? {
    guard value.kind == DVKind.object, value.ref != 0 else { return nil }
    return (vm.className(value.ref) ?? "") == dvlResultFailureClass ? value.ref : nil
}

private func dvlHandleKotlinResult(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let first = args.first ?? .nullObject
    switch method {
    case "<init>":
        if classDesc == dvlResultFailureClass, let value = args.first {
            vm.setFieldValue(receiver, "exception", value)
        }
        return .void
    case "createFailure", "failure":
        let ref = vm.newObject(dvlResultFailureClass)
        vm.setFieldValue(ref, "exception", first)
        return .object(ref)
    case "constructor-impl", "box-impl", "unbox-impl", "success":
        return first
    case "isFailure-impl":
        return .bool(dvlResultFailureRef(vm, first) != nil)
    case "isSuccess-impl":
        return .bool(dvlResultFailureRef(vm, first) == nil)
    case "exceptionOrNull-impl":
        guard let failure = dvlResultFailureRef(vm, first) else { return .nullObject }
        return vm.fieldValue(failure, "exception") ?? .nullObject
    case "getOrNull-impl":
        return dvlResultFailureRef(vm, first) == nil ? first : .nullObject
    case "getOrThrow-impl":
        if let failure = dvlResultFailureRef(vm, first) {
            let exception = vm.fieldValue(failure, "exception") ?? .nullObject
            throw DalvikError.runtime(DVLSupport.describe(vm, exception))
        }
        return first
    case "throwOnFailure":
        if let failure = dvlResultFailureRef(vm, first) {
            let exception = vm.fieldValue(failure, "exception") ?? .nullObject
            throw DalvikError.runtime(DVLSupport.describe(vm, exception))
        }
        return .void
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Coroutines internals (sentinel, boxing, continuation bases)

private func dvlHandleKotlinCoroutinesInternal(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    switch classDesc {
    case "Lkotlin/coroutines/jvm/internal/Boxing;":
        switch method {
        case "boxBoolean": return .object(DVLSupport.boxBool(vm, args.first?.boolValue ?? false))
        case "boxByte": return .object(DVLSupport.boxByte(vm, args.first?.intValue ?? 0))
        case "boxChar": return .object(DVLSupport.boxChar(vm, args.first?.intValue ?? 0))
        case "boxShort": return .object(DVLSupport.boxShort(vm, args.first?.intValue ?? 0))
        case "boxInt": return .object(DVLSupport.boxInt(vm, args.first?.intValue ?? 0))
        case "boxLong": return .object(DVLSupport.boxLong(vm, args.first?.longValue ?? 0))
        case "boxFloat": return .object(DVLSupport.boxFloat(vm, args.first?.floatValue ?? 0))
        case "boxDouble": return .object(DVLSupport.boxDouble(vm, args.first?.doubleValue ?? 0))
        default: throw DalvikError.methodNotFound("Boxing->\(method)\(signature)")
        }
    case "Lkotlin/coroutines/intrinsics/IntrinsicsKt;":
        switch method {
        case "getCOROUTINE_SUSPENDED": return .object(dvlCoroutineSuspendedRef(vm))
        case "interceptContinuation", "getOrCreateCancellableContinuation": return args.first ?? .nullObject
        case "releaseInterceptedContinuation", "releaseIntercepted": return .void
        default: throw DalvikError.methodNotFound("IntrinsicsKt->\(method)\(signature)")
        }
    case "Lkotlin/coroutines/jvm/internal/SpillingKt;":
        if method == "nullOutSpilledVariable" { return .nullObject }
        throw DalvikError.methodNotFound("SpillingKt->\(method)\(signature)")
    default:
        break
    }
    // ContinuationImpl / SuspendLambda bases.
    switch method {
    case "<init>":
        if let arity = args.first(where: { $0.kind == DVKind.int }) {
            vm.setFieldInt(receiver, "arity", arity.intValue)
        }
        if let completion = args.last(where: { $0.kind == DVKind.object && $0.ref != 0 }) {
            vm.setFieldRef(receiver, "completion", completion.ref)
        }
        return .void
    case "getCompletion":
        let completion = vm.fieldRef(receiver, "completion")
        return completion == 0 ? .nullObject : .object(completion)
    case "getContext":
        return .nullObject
    case "getArity":
        return .int32(vm.fieldInt(receiver, "arity"))
    case "invoke", "invokeSuspend":
        return try dvlHandleKotlinFunctionInterface(vm, classDesc, method, signature, receiver, args)
    case "create":
        return args.first ?? .nullObject
    case "toString":
        return .object(vm.newString(vm.className(receiver) ?? classDesc))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object else { return .bool(false) }
        return .bool(other.ref == receiver)
    case "hashCode":
        return .int32(Int32(bitPattern: receiver))
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Kotlin ArrayDeque

private func dvlHandleKotlinArrayDeque(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let state = DVLCollections.listState(vm, receiver)
    switch method {
    case "<init>":
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, first.ref != receiver {
            state.items = DVLCollections.elements(vm, first.ref)
        }
        return .void
    case "addLast", "add", "offerLast", "offer", "push":
        state.items.append(args.first ?? .nullObject)
        return method == "add" || method == "offer" || method == "offerLast" ? .bool(true) : .void
    case "addFirst", "offerFirst":
        state.items.insert(args.first ?? .nullObject, at: 0)
        return method == "offerFirst" ? .bool(true) : .void
    case "get":
        let index = Int(args.first?.intValue ?? 0)
        guard index >= 0, index < state.items.count else { throw DalvikError.runtime("Index hors limites.") }
        return state.items[index]
    case "set":
        let index = Int(args.first?.intValue ?? 0)
        guard index >= 0, index < state.items.count else { throw DalvikError.runtime("Index hors limites.") }
        let previous = state.items[index]
        state.items[index] = args.count > 1 ? args[1] : .nullObject
        return previous
    case "last", "lastOrNull", "peekLast", "peek":
        if let last = state.items.last { return last }
        if method.hasSuffix("OrNull") || method.hasPrefix("peek") { return .nullObject }
        throw DalvikError.runtime("File vide.")
    case "first", "firstOrNull", "peekFirst":
        if let first = state.items.first { return first }
        if method.hasSuffix("OrNull") || method.hasPrefix("peek") { return .nullObject }
        throw DalvikError.runtime("File vide.")
    case "removeLast", "pollLast", "removeLastOrNull", "pop":
        if let last = state.items.popLast() { return last }
        if method.hasSuffix("OrNull") || method.hasPrefix("poll") { return .nullObject }
        throw DalvikError.runtime("File vide.")
    case "removeFirst", "pollFirst", "removeFirstOrNull":
        if !state.items.isEmpty { return state.items.removeFirst() }
        if method.hasSuffix("OrNull") || method.hasPrefix("poll") { return .nullObject }
        throw DalvikError.runtime("File vide.")
    case "remove":
        if args.isEmpty {
            if !state.items.isEmpty { return state.items.removeFirst() }
            throw DalvikError.runtime("File vide.")
        }
        if args.count == 1, args[0].kind == DVKind.int {
            let index = Int(args[0].intValue)
            guard index >= 0, index < state.items.count else { throw DalvikError.runtime("Index hors limites.") }
            return state.items.remove(at: index)
        }
        let wanted = args.first ?? .nullObject
        if let index = state.items.firstIndex(where: { DVLSupport.valuesEqual(vm, $0, wanted) }) {
            state.items.remove(at: index)
            return .bool(true)
        }
        return .bool(false)
    case "removeAt":
        let index = Int(args.first?.intValue ?? 0)
        guard index >= 0, index < state.items.count else { throw DalvikError.runtime("Index hors limites.") }
        return state.items.remove(at: index)
    case "size":
        return .int32(Int32(state.items.count))
    case "isEmpty":
        return .bool(state.items.isEmpty)
    case "isNotEmpty":
        return .bool(!state.items.isEmpty)
    case "contains":
        let wanted = args.first ?? .nullObject
        return .bool(state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, wanted) }))
    case "clear":
        state.items.removeAll()
        return .void
    case "iterator":
        return .object(DVLCollections.newIterator(vm, items: state.items))
    case "addAll":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .bool(false) }
        let additions = DVLCollections.elements(vm, first.ref)
        let before = state.items.count
        state.items.append(contentsOf: additions)
        return .bool(state.items.count != before)
    case "toString":
        return .object(vm.newString("[" + state.items.map { DVLSupport.describe(vm, $0) }.joined(separator: ", ") + "]"))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object, other.ref != 0 else { return .bool(state.items.isEmpty) }
        let items = DVLCollections.elements(vm, other.ref)
        guard items.count == state.items.count else { return .bool(false) }
        for (index, item) in state.items.enumerated() where !DVLSupport.valuesEqual(vm, item, items[index]) {
            return .bool(false)
        }
        return .bool(true)
    case "hashCode":
        return .int32(Int32(bitPattern: receiver))
    default:
        throw DalvikError.methodNotFound("ArrayDeque->\(method)\(signature)")
    }
}

// MARK: - Small stdlib helpers

private func dvlHandleComparisonsKt(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    switch base {
    case "compareValues":
        let left = args.count > 0 ? args[0] : .nullObject
        let right = args.count > 1 ? args[1] : .nullObject
        let leftNull = left.kind == DVKind.object && left.ref == 0
        let rightNull = right.kind == DVKind.object && right.ref == 0
        if leftNull || rightNull {
            return .int32(leftNull && rightNull ? 0 : (leftNull ? -1 : 1))
        }
        return .int32(Int32(DVLSupport.compareValues(vm, left, right)))
    case "compareValuesBy":
        guard args.count >= 2 else { return .int32(0) }
        let left = args[0]
        let right = args[1]
        let selectors = Array(args.dropFirst(2)).compactMap { DVLSupport.asRef($0) }.filter { $0 != 0 }
        for selector in selectors {
            let leftKey = try DVLInvoke.callMethod(vm, selector, methods: ["invoke"], args: [left])
            let rightKey = try DVLInvoke.callMethod(vm, selector, methods: ["invoke"], args: [right])
            let result = try dvlHandleComparisonsKt(vm, classDesc, "compareValues", "(Ljava/lang/Comparable;Ljava/lang/Comparable;)I", 0, [leftKey, rightKey])
            if result.intValue != 0 { return result }
        }
        return .int32(0)
    default:
        throw DalvikError.methodNotFound("ComparisonsKt->\(method)\(signature)")
    }
}

private func dvlHandleEnumEntriesKt(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    guard base == "enumEntries" else {
        throw DalvikError.methodNotFound("EnumEntriesKt->\(method)\(signature)")
    }
    let arrayRef = DVLSupport.asRef(args.first ?? .nullObject)
    let items = arrayRef != 0 ? DVLCollections.elements(vm, arrayRef) : []
    return .object(DVLCollections.newList(vm, items))
}

private func dvlHandleMathKt(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let first = args.first ?? .int32(0)
    switch base {
    case "roundToLong": return .long(Int64(first.doubleValue.rounded()))
    case "roundToInt": return .int32(Int32(truncatingIfNeeded: Int64(first.doubleValue.rounded())))
    case "abs":
        switch first.kind {
        case DVKind.long:
            let value = first.longValue
            return .long(value < 0 ? 0 &- value : value)
        case DVKind.float: return .float(first.floatValue < 0 ? -first.floatValue : first.floatValue)
        case DVKind.double: return .double(first.doubleValue < 0 ? -first.doubleValue : first.doubleValue)
        default:
            let value = first.intValue
            return .int32(value < 0 ? 0 &- value : value)
        }
    case "sqrt": return .double(sqrt(first.doubleValue))
    case "pow": return .double(pow(first.doubleValue, args.count > 1 ? args[1].doubleValue : 0))
    case "floor": return .double(floor(first.doubleValue))
    case "ceil": return .double(ceil(first.doubleValue))
    case "round": return .double(first.doubleValue.rounded())
    case "exp": return .double(exp(first.doubleValue))
    case "ln": return .double(log(first.doubleValue))
    case "log10": return .double(log10(first.doubleValue))
    case "sin": return .double(sin(first.doubleValue))
    case "cos": return .double(cos(first.doubleValue))
    case "tan": return .double(tan(first.doubleValue))
    default:
        throw DalvikError.methodNotFound("MathKt->\(method)\(signature)")
    }
}

private func dvlHandleDurationKt(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    guard base == "toDuration" else {
        throw DalvikError.methodNotFound("DurationKt->\(method)\(signature)")
    }
    let value = Int64(args.first?.intValue ?? 0)
    let unitRef = args.count > 1 ? DVLSupport.asRef(args[1]) : 0
    let unitName = unitRef != 0 ? ((vm.fieldString(unitRef, "name") ?? vm.className(unitRef) ?? "")).uppercased() : ""
    let multiplier: Int64
    switch unitName {
    case "NANOSECONDS": multiplier = 1
    case "MICROSECONDS": multiplier = 1_000
    case "MILLISECONDS": multiplier = 1_000_000
    case "SECONDS": multiplier = 1_000_000_000
    case "MINUTES": multiplier = 60 * 1_000_000_000
    case "HOURS": multiplier = 3_600 * 1_000_000_000
    case "DAYS": multiplier = 86_400 * 1_000_000_000
    default: multiplier = 1_000_000
    }
    return .long(value &* multiplier)
}

private func dvlHandleCloseableKt(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    if base == "closeFinally" {
        if let first = args.first, first.kind == DVKind.object, first.ref != 0 {
            _ = try? vm.invokeRef(receiver: first.ref, method: "close", signature: "()V")
        }
        return .void
    }
    if base == "use" {
        guard let closeable = args.first, closeable.kind == DVKind.object, closeable.ref != 0 else {
            return .nullObject
        }
        let block = DVLSupport.asRef(args.count > 1 ? args[1] : .nullObject)
        defer { _ = try? vm.invokeRef(receiver: closeable.ref, method: "close", signature: "()V") }
        if block != 0 {
            return try DVLInvoke.callMethod(vm, block, methods: ["invoke"], args: [closeable])
        }
        return .nullObject
    }
    throw DalvikError.methodNotFound("CloseableKt->\(method)\(signature)")
}

private func dvlFilesPath(_ vm: DalvikVM, _ value: DVValue) -> String? {
    guard value.kind == DVKind.object, value.ref != 0 else { return nil }
    if let text = vm.string(value.ref) { return text }
    for method in ["getPath", "getAbsolutePath", "toString"] {
        if let path = try? vm.invokeRef(receiver: value.ref, method: method, signature: "()Ljava/lang/String;"),
           let text = vm.stringValue(of: path), !text.isEmpty {
            return text
        }
    }
    return vm.fieldString(value.ref, "path")
}

private func dvlHandleFilesKt(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    let base = DVLSupport.baseMethodName(method)
    let a = DVLSupport.stripDefaultTail(method, args)
    switch base {
    case "writeText", "appendText":
        guard let path = dvlFilesPath(vm, a.first ?? .nullObject) else { throw DalvikError.runtime("Fichier cible absent.") }
        let text = DVLSupport.stringArg(vm, a, 1) ?? ""
        do {
            if base == "appendText", FileManager.default.fileExists(atPath: path) {
                let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                if let data = text.data(using: .utf8) { try handle.write(contentsOf: data) }
            } else {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        } catch {
            throw DalvikError.runtime("Écriture impossible : \(error.localizedDescription)")
        }
        return .void
    case "readText":
        guard let path = dvlFilesPath(vm, a.first ?? .nullObject) else { throw DalvikError.runtime("Fichier cible absent.") }
        do {
            return .object(vm.newString(try String(contentsOfFile: path, encoding: .utf8)))
        } catch {
            throw DalvikError.runtime("Lecture impossible : \(error.localizedDescription)")
        }
    case "readBytes":
        guard let path = dvlFilesPath(vm, a.first ?? .nullObject) else { throw DalvikError.runtime("Fichier cible absent.") }
        guard let data = FileManager.default.contents(atPath: path) else { throw DalvikError.runtime("Lecture impossible.") }
        return .object(vm.newByteArray(from: data))
    case "readLines":
        guard let path = dvlFilesPath(vm, a.first ?? .nullObject) else { throw DalvikError.runtime("Fichier cible absent.") }
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { throw DalvikError.runtime("Lecture impossible.") }
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { DVValue.object(vm.newString(String($0))) }
        return .object(DVLCollections.newList(vm, lines))
    default:
        throw DalvikError.methodNotFound("FilesKt->\(method)\(signature)")
    }
}

// MARK: - Installation

func installKotlinStdlibShims(registry: DalvikShimRegistry) {
    let functionClasses = (0...22).map { "Lkotlin/jvm/functions/Function\($0);" } + ["Lkotlin/jvm/functions/FunctionN;"]
    registry.register(classes: functionClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinFunctionInterface(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/jvm/internal/Lambda;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinLambdaBase(vm, classDesc, method, signature, receiver, args)
    }
    let referenceClasses = [
        "Lkotlin/jvm/internal/CallableReference;", "Lkotlin/jvm/internal/FunctionReference;",
        "Lkotlin/jvm/internal/FunctionReferenceImpl;", "Lkotlin/jvm/internal/PropertyReference;",
        "Lkotlin/jvm/internal/PropertyReference0Impl;", "Lkotlin/jvm/internal/PropertyReference1Impl;",
        "Lkotlin/jvm/internal/PropertyReference2Impl;", "Lkotlin/jvm/internal/MutablePropertyReference;",
        "Lkotlin/jvm/internal/MutablePropertyReference0Impl;", "Lkotlin/jvm/internal/MutablePropertyReference1Impl;",
        "Lkotlin/jvm/internal/MutablePropertyReference2Impl;"
    ]
    registry.register(classes: referenceClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinReference(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/Result;", "Lkotlin/ResultKt;", "Lkotlin/Result$Failure;", "Lkotlin/Result$Companion;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinResult(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: [
        "Lkotlin/coroutines/intrinsics/IntrinsicsKt;", "Lkotlin/coroutines/jvm/internal/Boxing;",
        "Lkotlin/coroutines/jvm/internal/BaseContinuationImpl;", "Lkotlin/coroutines/jvm/internal/ContinuationImpl;",
        "Lkotlin/coroutines/jvm/internal/SuspendLambda;", "Lkotlin/coroutines/jvm/internal/RestrictedContinuationImpl;",
        "Lkotlin/coroutines/jvm/internal/RestrictedSuspendLambda;", "Lkotlin/coroutines/jvm/internal/SpillingKt;"
    ]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinCoroutinesInternal(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/collections/ArrayDeque;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleKotlinArrayDeque(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/comparisons/ComparisonsKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleComparisonsKt(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/enums/EnumEntriesKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleEnumEntriesKt(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/math/MathKt;", "Lkotlin/math/MathKt__MathJVMKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleMathKt(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/time/DurationKt;", "Lkotlin/time/DurationKt__DurationKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleDurationKt(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Lkotlin/io/CloseableKt;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCloseableKt(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlin/io/FilesKt") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleFilesKt(vm, classDesc, method, signature, receiver, args)
    }
}
