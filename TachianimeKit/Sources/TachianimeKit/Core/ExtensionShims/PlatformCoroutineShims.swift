import Foundation

// MARK: - RxJava state

enum DVLRxSource {
    case items([DVValue])
    case callable(UInt32)
    case error(String)
    case empty
}

enum DVLRxOp {
    case map(UInt32)
    case filter(UInt32)
    case flatMap(UInt32)
    case take(Int)
    case skip(Int)
}

final class DVLRxObservableState: @unchecked Sendable {
    var source: DVLRxSource
    var ops: [DVLRxOp]
    var single: Bool
    var onNextRefs: [UInt32] = []
    var onErrorRefs: [UInt32] = []
    var onCompleteRefs: [UInt32] = []
    var evaluated: [DVValue]?

    init(source: DVLRxSource, ops: [DVLRxOp] = [], single: Bool = false) {
        self.source = source
        self.ops = ops
        self.single = single
    }

    func copy(single newValue: Bool? = nil) -> DVLRxObservableState {
        let clone = DVLRxObservableState(source: source, ops: ops, single: newValue ?? single)
        clone.onNextRefs = onNextRefs
        clone.onErrorRefs = onErrorRefs
        clone.onCompleteRefs = onCompleteRefs
        return clone
    }
}

final class DVLRxCompletableState: @unchecked Sendable {
    var actionRef: UInt32
    var errorMessage: String?
    var onCompleteRefs: [UInt32] = []
    var onErrorRefs: [UInt32] = []

    init(actionRef: UInt32 = 0, errorMessage: String? = nil) {
        self.actionRef = actionRef
        self.errorMessage = errorMessage
    }
}

// MARK: - Coroutines state

final class DVLJobState: @unchecked Sendable {
    var result: DVValue
    init(result: DVValue = .void) { self.result = result }
}

final class DVLDispatcherState: @unchecked Sendable {}

final class DVLRxEmitterState: @unchecked Sendable {
    var items: [DVValue] = []
    var errorMessage: String?
    var completed = false
}

final class DVLMutexState: @unchecked Sendable {
    var locked: Bool
    init(locked: Bool = false) { self.locked = locked }
}

// MARK: - Installation

func installCoroutineShims(registry: DalvikShimRegistry) {
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCoroutines(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lrx/") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCoroutines(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(prefix: "Lkotlinx/coroutines/") { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCoroutines(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: [
        "Lkotlin/coroutines/EmptyCoroutineContext;",
        "Lkotlin/coroutines/CoroutineContext;",
        "Lkotlin/coroutines/Continuation;",
        "Lkotlin/coroutines/jvm/internal/ContinuationImpl;",
        "Lkotlin/coroutines/jvm/internal/BaseContinuationImpl;",
        "Lkotlin/coroutines/jvm/internal/SuspendLambda;",
        "Lkotlin/coroutines/jvm/internal/RestrictedSuspendLambda;",
        "Lkotlin/coroutines/jvm/internal/RestrictedContinuationImpl;"
    ], handler: handler)
}

// MARK: - Rx helpers

private func dvlRxObservableRef(_ vm: DalvikVM, source: DVLRxSource, single: Bool = false) -> UInt32 {
    let ref = vm.newObject(single ? "Lrx/Single;" : "Lrx/Observable;")
    vm.setNativeObject(DVLRxObservableState(source: source, single: single), for: ref)
    return ref
}

private func dvlRxExpand(_ vm: DalvikVM, _ value: DVValue) -> [DVValue] {
    guard value.kind == DVKind.object else { return value.kind == DVKind.void ? [] : [value] }
    guard value.ref != 0 else { return [] }
    if let nested: DVLRxObservableState = vm.nativeObject(for: value.ref) {
        if case let .success(items) = dvlRxEvaluate(vm, nested) { return items }
        return []
    }
    if let list: DVLListState = vm.nativeObject(for: value.ref) { return list.items }
    if let buffer: DVLOkioBufferState = vm.nativeObject(for: value.ref) { return [.object(vm.newString(String(data: buffer.remaining, encoding: .utf8) ?? ""))] }
    if let text = vm.string(value.ref) { return [.object(vm.newString(text))] }
    return [value]
}

private func dvlRxEvaluate(_ vm: DalvikVM, _ state: DVLRxObservableState) -> Result<[DVValue], Error> {
    if let cached = state.evaluated { return .success(cached) }
    var items: [DVValue]
    switch state.source {
    case let .items(values):
        items = values
    case .empty:
        items = []
    case let .error(message):
        return .failure(DalvikError.runtime(message))
    case let .callable(ref):
        do {
            let value = try DVLInvoke.callMethod(vm, ref, methods: ["call", "invoke", "get"], args: [])
            items = value.kind == DVKind.void ? [] : [value]
        } catch {
            return .failure(error)
        }
    }
    for op in state.ops {
        switch op {
        case let .map(ref):
            do {
                items = try items.map { try DVLInvoke.callMethod(vm, ref, methods: ["apply", "invoke"], args: [$0]) }
            } catch {
                return .failure(error)
            }
        case let .filter(ref):
            do {
                var kept: [DVValue] = []
                for item in items {
                    let result = try DVLInvoke.callMethod(vm, ref, methods: ["test", "apply", "invoke"], args: [item])
                    if result.boolValue { kept.append(item) }
                }
                items = kept
            } catch {
                return .failure(error)
            }
        case let .flatMap(ref):
            do {
                var flattened: [DVValue] = []
                for item in items {
                    let result = try DVLInvoke.callMethod(vm, ref, methods: ["apply", "invoke"], args: [item])
                    flattened.append(contentsOf: dvlRxExpand(vm, result))
                }
                items = flattened
            } catch {
                return .failure(error)
            }
        case let .take(count):
            items = Array(items.prefix(max(0, count)))
        case let .skip(count):
            items = Array(items.dropFirst(max(0, count)))
        }
    }
    state.evaluated = items
    return .success(items)
}

private func dvlRxCallSink(_ vm: DalvikVM, _ ref: UInt32, methods: [String], args: [DVValue]) {
    guard ref != 0 else { return }
    _ = try? DVLInvoke.callMethod(vm, ref, methods: methods, args: args)
}

private func dvlRxSubscribe(_ vm: DalvikVM, state: DVLRxObservableState, args: [DVValue]) -> DVValue {
    let refs = args.compactMap { value -> UInt32? in
        value.kind == DVKind.object && value.ref != 0 ? value.ref : nil
    }
    for ref in state.onNextRefs { dvlRxCallSink(vm, ref, methods: ["accept", "onNext", "invoke"], args: []) }
    for ref in state.onCompleteRefs { dvlRxCallSink(vm, ref, methods: ["run", "accept", "invoke"], args: []) }
    switch dvlRxEvaluate(vm, state) {
    case let .success(items):
        if let first = refs.first {
            let className = vm.className(first) ?? ""
            if className.contains("Subscriber") || className.contains("Observer") {
                for item in items {
                    _ = try? DVLInvoke.callMethod(vm, first, methods: ["onNext"], args: [item])
                }
                _ = try? DVLInvoke.callMethod(vm, first, methods: ["onCompleted"], args: [])
            } else {
                for item in items {
                    dvlRxCallSink(vm, first, methods: ["accept", "onNext", "invoke"], args: [item])
                }
                for ref in state.onNextRefs { dvlRxCallSink(vm, ref, methods: ["accept", "onNext", "invoke"], args: []) }
                if refs.count >= 3 { dvlRxCallSink(vm, refs[2], methods: ["run", "accept", "invoke"], args: []) }
            }
        }
    case let .failure(error):
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if let first = refs.first {
            let className = vm.className(first) ?? ""
            if className.contains("Subscriber") || className.contains("Observer") {
                _ = try? DVLInvoke.callMethod(vm, first, methods: ["onError"], args: [.object(vm.newString(message))])
            } else if refs.count >= 2 {
                dvlRxCallSink(vm, refs[1], methods: ["accept", "invoke"], args: [.object(vm.newString(message))])
            }
        }
    }
    return .nullObject
}

private func dvlRxStaticSource(_ vm: DalvikVM, method: String, args: [DVValue]) -> DVLRxSource? {
    function:
    switch method {
    case "just", "fromArray", "fromIterable", "from":
        if let first = args.first {
            if first.kind == DVKind.object, first.ref != 0 {
                if let list: DVLListState = vm.nativeObject(for: first.ref) { return .items(list.items) }
                if vm.isArray(first.ref) {
                    var values: [DVValue] = []
                    for index in 0..<vm.arrayLength(first.ref) {
                        if let item = vm.arrayValue(first.ref, index) { values.append(item) }
                    }
                    return .items(values)
                }
                if vm.string(first.ref) != nil {
                    return .items([first])
                }
            }
            return .items([first])
        }
        return .items([])
    case "fromCallable":
        guard let ref = args.first.map({ $0.kind == DVKind.object ? $0.ref : 0 }), ref != 0 else { return .empty }
        return .callable(ref)
    case "empty", "never":
        return .empty
    case "error":
        let message = args.first.flatMap { $0.kind == DVKind.object && $0.ref != 0 ? (vm.string($0.ref) ?? "Erreur Observable.") : "Erreur Observable." } ?? "Erreur Observable."
        return .error(message)
    default:
        break function
    }
    return nil
}

private func dvlRxCompletableRef(_ vm: DalvikVM, actionRef: UInt32 = 0, errorMessage: String? = nil) -> UInt32 {
    let ref = vm.newObject("Lrx/Completable;")
    vm.setNativeObject(DVLRxCompletableState(actionRef: actionRef, errorMessage: errorMessage), for: ref)
    return ref
}

private func dvlRxCompleteExecute(_ vm: DalvikVM, state: DVLRxCompletableState) -> String? {
    if let message = state.errorMessage { return message }
    if state.actionRef != 0 {
        do {
            _ = try DVLInvoke.callMethod(vm, state.actionRef, methods: ["run", "call", "accept", "invoke"], args: [])
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
    return nil
}

// MARK: - Coroutine helpers

private func dvlCoroutineFindBlock(_ vm: DalvikVM, _ args: [DVValue]) -> UInt32 {
    var fallback: UInt32 = 0
    for value in args.reversed() {
        guard value.kind == DVKind.object, value.ref != 0 else { continue }
        let className = vm.className(value.ref) ?? ""
        guard !className.isEmpty else { continue }
        if className.contains("CoroutineDispatcher") || className.contains("CoroutineStart") || className.contains("CoroutineContext") || className.contains("Continuation") || className.contains("Job") || className.contains("Dispatchers") {
            continue
        }
        if fallback == 0 { fallback = value.ref }
        if className.contains("Function") || className.contains("$") || className.contains("Lambda") {
            return value.ref
        }
    }
    return fallback
}

private func dvlCoroutineInvokeBlock(_ vm: DalvikVM, _ blockRef: UInt32) throws -> DVValue {
    guard blockRef != 0 else { throw DalvikError.runtime("Bloc de coroutine introuvable.") }
    let scopeRef = vm.newObject("Lkotlinx/coroutines/CoroutineScope;")
    let created = TachianimeContinuation.make(vm: vm)
    let continuation = created.state
    let continuationRef = created.ref
    var value = DVValue.void
    do {
        value = try DVLInvoke.callMethod(vm, blockRef, methods: ["invoke"], args: [.object(scopeRef), .object(continuationRef)])
    } catch {
        value = try DVLInvoke.callMethod(vm, blockRef, methods: ["invoke"], args: [.object(continuationRef)])
    }
    if TachianimeContinuation.isSuspendedSentinel(vm: vm, value: value) {
        guard continuation.isResumed else {
            throw DalvikError.unsupported("suspension de coroutine native")
        }
        return try continuation.takeResult()
    }
    return try TachianimeContinuation.resolveDirect(vm: vm, value: value)
}

private func dvlCoroutineJobRef(_ vm: DalvikVM, className: String, result: DVValue) -> UInt32 {
    let ref = vm.newObject(className)
    vm.setNativeObject(DVLJobState(result: result), for: ref)
    return ref
}

// MARK: - Dispatch

private func dvlHandleCoroutines(
    _ vm: DalvikVM,
    _ classDesc: String,
    _ method: String,
    _ signature: String,
    _ receiver: UInt32,
    _ args: [DVValue]
) throws -> DVValue {
    if method == "<clinit>" || method == "<init>" { return .void }
    if method == "<sput>" { return .void }
    if method == "<sget>" {
        let field = signature.split(separator: ":").first.map(String.init) ?? signature
        if field == "Companion" {
            let base = classDesc.hasSuffix(";") ? String(classDesc.dropLast()) : classDesc
            return .object(vm.newObject(base + "$Companion;"))
        }
    }

    // MARK: RxJava

    if classDesc.hasPrefix("Lrx/") {
        if classDesc.contains("Scheduler") || classDesc.contains("Disposable") || classDesc.contains("Subscription") || classDesc.contains("plugins.") {
            switch method {
            case "io", "computation", "newThread", "single", "trampoline", "mainThread", "from":
                return .object(vm.newObject("Lrx/Scheduler;"))
            case "unsubscribe", "dispose", "setCancellable":
                return .void
            case "isUnsubscribed", "isDisposed":
                return .bool(true)
            case "create":
                return .nullObject
            default:
                if method == "<sget>" { return .object(vm.newObject("Lrx/Scheduler;")) }
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }

        if classDesc.contains("Emitter") {
            let state: DVLRxEmitterState
            if let existing: DVLRxEmitterState = vm.nativeObject(for: receiver) {
                state = existing
            } else {
                let fresh = DVLRxEmitterState()
                vm.setNativeObject(fresh, for: receiver)
                state = fresh
            }
            switch method {
            case "onNext":
                if let first = args.first { state.items.append(first) }
                return .void
            case "onSuccess":
                if let first = args.first { state.items.append(first) }
                state.completed = true
                return .void
            case "onComplete":
                state.completed = true
                return .void
            case "onError":
                let message = args.first.flatMap { $0.kind == DVKind.object && $0.ref != 0 ? vm.string($0.ref) : nil } ?? "Erreur Observable."
                state.errorMessage = message
                return .void
            case "isDisposed", "isCancelled":
                return .bool(false)
            case "setCancellable", "setDisposable", "tryOnError":
                return .void
            default:
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }

        if classDesc.contains("Observable") || classDesc.contains("Single") {
            if receiver == 0 || classDesc.contains("Companion") {
                if method == "create" {
                    let single = classDesc.contains("Single")
                    let sourceRef = args.first.flatMap { $0.kind == DVKind.object && $0.ref != 0 ? $0.ref : nil } ?? 0
                    if sourceRef != 0 {
                        let emitterClass = single ? "Lrx/SingleEmitter;" : "Lrx/ObservableEmitter;"
                        let emitterRef = vm.newObject(emitterClass)
                        let emitter = DVLRxEmitterState()
                        vm.setNativeObject(emitter, for: emitterRef)
                        var subscribed = false
                        for candidate in ["(\(emitterClass))V", "(Lrx/ObservableEmitter;)V", "(Lrx/SingleEmitter;)V", "(Lrx/MaybeEmitter;)V", "(Ljava/lang/Object;)V"] {
                            if (try? vm.invokeRef(receiver: sourceRef, method: "subscribe", signature: candidate, args: [.object(emitterRef)])) != nil {
                                subscribed = true
                                break
                            }
                        }
                        if !subscribed {
                            _ = try? DVLInvoke.callMethod(vm, sourceRef, methods: ["subscribe", "accept", "invoke"], args: [.object(emitterRef)])
                        }
                        if let message = emitter.errorMessage {
                            return .object(dvlRxObservableRef(vm, source: .error(message), single: single))
                        }
                        return .object(dvlRxObservableRef(vm, source: .items(emitter.items), single: single))
                    }
                    return .object(dvlRxObservableRef(vm, source: .empty, single: single))
                }
                if let source = dvlRxStaticSource(vm, method: method, args: args) {
                    return .object(dvlRxObservableRef(vm, source: source, single: classDesc.contains("Single")))
                }
                if method == "defer" || method == "fromFuture" {
                    let ref = args.first.map { $0.kind == DVKind.object ? $0.ref : 0 } ?? 0
                    let single = classDesc.contains("Single")
                    let observable = dvlRxObservableRef(vm, source: .callable(ref), single: single)
                    return .object(observable)
                }
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
            guard let state: DVLRxObservableState = vm.nativeObject(for: receiver) else {
                throw DalvikError.runtime("Observable non initialisé.")
            }
            let firstRef = args.first.flatMap { $0.kind == DVKind.object && $0.ref != 0 ? $0.ref : nil } ?? 0
            switch method {
            case "map", "flatMap", "concatMap", "switchMap", "filter", "doOnNext", "doOnSuccess", "doOnError", "doOnComplete", "doOnSubscribe", "doOnDispose", "doFinally":
                let clone = state.copy()
                switch method {
                case "map": clone.ops.append(.map(firstRef))
                case "doOnNext", "doOnSuccess", "doOnComplete", "doOnSubscribe", "doOnDispose", "doFinally":
                    if firstRef != 0 { clone.onNextRefs.append(firstRef) }
                case "doOnError":
                    if firstRef != 0 { clone.onErrorRefs.append(firstRef) }
                case "filter": clone.ops.append(.filter(firstRef))
                default: clone.ops.append(.flatMap(firstRef))
                }
                let ref = vm.newObject(state.single ? "Lrx/Single;" : "Lrx/Observable;")
                vm.setNativeObject(clone, for: ref)
                return .object(ref)
            case "take", "skip":
                let clone = state.copy()
                let count = Int(args.first?.intValue ?? 0)
                clone.ops.append(method == "take" ? .take(count) : .skip(count))
                let ref = vm.newObject(state.single ? "Lrx/Single;" : "Lrx/Observable;")
                vm.setNativeObject(clone, for: ref)
                return .object(ref)
            case "subscribeOn", "observeOn", "unsubscribeOn", "delay", "timeout", "retry", "cache", "share", "replay", "serialize", "subscribe":
                if method != "subscribe" {
                    if method == "delay" || method == "timeout" {
                        let clone = state.copy()
                        let ref = vm.newObject(state.single ? "Lrx/Single;" : "Lrx/Observable;")
                        vm.setNativeObject(clone, for: ref)
                        return .object(ref)
                    }
                    return .object(receiver)
                }
                let result = dvlRxSubscribe(vm, state: state, args: args)
                return signature.hasSuffix(")V") ? result : .nullObject
            case "blockingFirst", "blockingSingle", "blockingLast", "blockingGet":
                switch dvlRxEvaluate(vm, state) {
                case let .success(items):
                    let item: DVValue?
                    if method == "blockingLast" { item = items.last } else { item = items.first }
                    return item ?? .nullObject
                case let .failure(error):
                    throw error
                }
            case "singleOrError", "firstOrError", "lastOrError", "toSingle", "single", "first", "last":
                let clone = state.copy(single: true)
                if method == "last" || method == "lastOrError" {
                    clone.ops.append(.take(Int.max))
                }
                let ref = vm.newObject("Lrx/Single;")
                vm.setNativeObject(clone, for: ref)
                return .object(ref)
            case "toList":
                switch dvlRxEvaluate(vm, state) {
                case let .success(items):
                    return .object(dvlRxObservableRef(vm, source: .items([.object(DVLCollections.newList(vm, items))]), single: true))
                case let .failure(error):
                    throw error
                }
            case "toObservable":
                let clone = state.copy(single: false)
                let ref = vm.newObject("Lrx/Observable;")
                vm.setNativeObject(clone, for: ref)
                return .object(ref)
            case "toCompletable", "ignoreElements":
                return .object(dvlRxCompletableRef(vm))
            case "asObservable":
                return .object(receiver)
            case "subscribeWith", "unsafeSubscribe":
                _ = dvlRxSubscribe(vm, state: state, args: args)
                return firstRef != 0 ? .object(firstRef) : .nullObject
            case "blockingSubscribe":
                _ = dvlRxSubscribe(vm, state: state, args: args)
                return .void
            case "awaitSingle", "awaitSuccess", "awaitFirst", "await":
                switch dvlRxEvaluate(vm, state) {
                case let .success(items):
                    return items.first ?? .nullObject
                case let .failure(error):
                    throw error
                }
            case "equals":
                return .bool(receiver == firstRef)
            case "hashCode":
                return .int32(Int32(bitPattern: receiver))
            case "toString":
                return .object(vm.newString(state.single ? "Single" : "Observable"))
            default:
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }

        if classDesc.contains("Completable") {
            if receiver == 0 || classDesc.contains("Companion") {
                switch method {
                case "complete":
                    return .object(dvlRxCompletableRef(vm))
                case "error":
                    let message = args.first.flatMap { $0.kind == DVKind.object && $0.ref != 0 ? vm.string($0.ref) : nil } ?? "Erreur Complable."
                    return .object(dvlRxCompletableRef(vm, errorMessage: message))
                case "fromAction", "fromRunnable":
                    let ref = args.first.map { $0.kind == DVKind.object ? $0.ref : 0 } ?? 0
                    return .object(dvlRxCompletableRef(vm, actionRef: ref))
                default:
                    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
                }
            }
            guard let state: DVLRxCompletableState = vm.nativeObject(for: receiver) else {
                throw DalvikError.runtime("Completable non initialisé.")
            }
            switch method {
            case "subscribe", "blockingAwait", "blockingGet":
                let outcome = dvlRxCompleteExecute(vm, state: state)
                if method == "subscribe" {
                    let refs = args.compactMap { $0.kind == DVKind.object && $0.ref != 0 ? $0.ref : nil }
                    if let message = outcome {
                        if refs.count >= 2 { dvlRxCallSink(vm, refs[1], methods: ["accept", "invoke"], args: [.object(vm.newString(message))]) }
                    } else if let first = refs.first {
                        dvlRxCallSink(vm, first, methods: ["run", "accept", "onComplete", "invoke"], args: [])
                    }
                }
                if let message = outcome, method != "subscribe" { throw DalvikError.runtime(message) }
                return signature.hasSuffix(")V") ? .void : .nullObject
            case "andThen":
                let nextRef = args.first.flatMap { $0.kind == DVKind.object ? $0.ref : nil } ?? 0
                let combined = DVLRxCompletableState(actionRef: state.actionRef, errorMessage: state.errorMessage)
                _ = nextRef
                let ref = vm.newObject("Lrx/Completable;")
                vm.setNativeObject(combined, for: ref)
                return .object(ref)
            case "doOnComplete", "doOnError", "doOnSubscribe", "doFinally", "doOnDispose", "subscribeOn", "observeOn", "cache":
                return .object(receiver)
            default:
                throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
            }
        }

        if classDesc.contains("Maybe") {
            if receiver == 0 {
                if let source = dvlRxStaticSource(vm, method: method, args: args) {
                    let state = DVLRxObservableState(source: source, single: true)
                    let ref = vm.newObject("Lrx/Maybe;")
                    vm.setNativeObject(state, for: ref)
                    return .object(ref)
                }
            }
            if let state: DVLRxObservableState = vm.nativeObject(for: receiver) {
                if method == "blockingGet" {
                    switch dvlRxEvaluate(vm, state) {
                    case let .success(items): return items.first ?? .nullObject
                    case let .failure(error): throw error
                    }
                }
                _ = dvlRxSubscribe(vm, state: state, args: args)
                return .nullObject
            }
        }

        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }

    // MARK: kotlinx.coroutines

    // Host bridge implementing kotlin.coroutines.Continuation. The native state
    // captures the resumed value or the Result$Failure exception.
    if classDesc == "Lkotlin/coroutines/Continuation;" {
        if method == "<sget>" {
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        }
        switch method {
        case "getContext":
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        case "resumeWith":
            if receiver != 0, let state: TachianimeContinuation = vm.nativeObject(for: receiver) {
                state.resume(vm: vm, value: args.first ?? .nullObject)
            }
            return .void
        case "resumeWithException":
            if receiver != 0, let state: TachianimeContinuation = vm.nativeObject(for: receiver) {
                let exceptionRef: UInt32
                if let first = args.first, first.kind == DVKind.object {
                    exceptionRef = first.ref
                } else {
                    exceptionRef = 0
                }
                state.resumeFailure(vm: vm, exceptionRef: exceptionRef)
            }
            return .void
        case "intercepted":
            if receiver != 0 { return .object(receiver) }
            return .object(vm.newObject(SourceABI.continuation))
        case "plus":
            return args.count > 1 ? args[1] : .object(receiver)
        case "get":
            return .nullObject
        case "minusKey", "fold":
            if method == "fold", args.count > 1 { return args[1] }
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        case "toString":
            return .object(vm.newString("TachianimeContinuation"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("EmptyCoroutineContext") || classDesc == "Lkotlin/coroutines/CoroutineContext;" {
        if method == "<sget>" {
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        }
        switch method {
        case "plus":
            return args.count > 1 ? args[1] : .object(receiver)
        case "get":
            return .nullObject
        case "minusKey", "fold":
            if method == "fold", args.count > 1 { return args[1] }
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        case "getContext":
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        case "toString":
            return .object(vm.newString("EmptyCoroutineContext"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Dispatchers") || classDesc.contains("CoroutineDispatcher") || classDesc.contains("CoroutineStart") || classDesc.contains("MainCoroutineDispatcher") || classDesc.contains("MainDispatcherFactory") || classDesc.contains("MainDispatcherLoader") {
        let base = method.hasSuffix("$default") ? String(method.dropLast("$default".count)) : method
        switch base {
        case "<sget>", "getDefault", "getIO", "getMain", "getMainImmediate", "getImmediate", "getUnconfined", "getDefaultDelay":
            if classDesc.contains("CoroutineStart") {
                return .object(vm.newObject("Lkotlinx/coroutines/CoroutineStart;"))
            }
            if classDesc.contains("Main") || base == "getMain" || base == "getMainImmediate" || base == "getImmediate" {
                return .object(vm.newObject("Lkotlinx/coroutines/MainCoroutineDispatcher;"))
            }
            return .object(vm.newObject("Lkotlinx/coroutines/CoroutineDispatcher;"))
        case "isDispatchNeeded":
            return .bool(false)
        case "dispatch", "releaseInterceptedContinuation", "plus", "minusKey", "fold", "shutdown":
            return base == "plus" && args.count > 1 ? args[1] : .void
        case "get":
            return .nullObject
        case "getKey":
            return .nullObject
        case "equals":
            return .bool(receiver == DVLSupport.asRef(args.first ?? .nullObject))
        case "hashCode":
            return .int32(Int32(bitPattern: receiver))
        case "toString":
            return .object(vm.newString("CoroutineDispatcher"))
        case "createDispatcher", "getPriority":
            return .object(vm.newObject("Lkotlinx/coroutines/MainCoroutineDispatcher;"))
        default:
            if method == "<init>" { return .void }
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("BuildersKt") || classDesc.contains("CoroutineScopeKt") || classDesc.contains("TimeoutKt") || classDesc.contains("DelayKt") || classDesc.contains("AwaitKt") {
        let base = method.hasSuffix("$default") ? String(method.dropLast("$default".count)) : method
        switch base {
        case "awaitAll":
            let collection = args.compactMap { value -> UInt32? in value.kind == DVKind.object && value.ref != 0 ? value.ref : nil }.first ?? 0
            let items = DVLCollections.elements(vm, collection)
            var results: [DVValue] = []
            for item in items {
                let ref = DVLSupport.asRef(item)
                if ref != 0, let state: DVLJobState = vm.nativeObject(for: ref) {
                    results.append(state.result.kind == DVKind.void ? .object(vm.newObject("Lkotlin/Unit;")) : state.result)
                } else if ref != 0, let value = try? DVLInvoke.callMethod(vm, ref, methods: ["await"], args: []) {
                    results.append(value)
                } else {
                    results.append(item)
                }
            }
            return .object(DVLCollections.newList(vm, results))
        case "runBlocking":
            let blockRef = dvlCoroutineFindBlock(vm, args)
            let value = try dvlCoroutineInvokeBlock(vm, blockRef)
            return value.kind == DVKind.void ? .object(vm.newObject("Lkotlin/Unit;")) : value
        case "launch":
            let blockRef = dvlCoroutineFindBlock(vm, args)
            let value = try dvlCoroutineInvokeBlock(vm, blockRef)
            return .object(dvlCoroutineJobRef(vm, className: "Lkotlinx/coroutines/StandaloneCoroutine;", result: value))
        case "async":
            let blockRef = dvlCoroutineFindBlock(vm, args)
            let value = try dvlCoroutineInvokeBlock(vm, blockRef)
            return .object(dvlCoroutineJobRef(vm, className: "Lkotlinx/coroutines/DeferredCoroutine;", result: value))
        case "withContext", "coroutineScope", "supervisorScope", "withTimeout", "withTimeoutOrNull", "flow":
            let blockRef = dvlCoroutineFindBlock(vm, args)
            let value = try dvlCoroutineInvokeBlock(vm, blockRef)
            return value.kind == DVKind.void ? .object(vm.newObject("Lkotlin/Unit;")) : value
        case "delay", "yield", "awaitCancellation":
            if base == "awaitCancellation" { throw DalvikError.unsupported("awaitCancellation") }
            return .void
        case "cancel":
            return .void
        case "isActive":
            return .bool(true)
        case "getCoroutineContext":
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Mutex") {
        if classDesc.contains("MutexKt") || receiver == 0 {
            let locked = args.first?.boolValue ?? false
            let ref = vm.newObject("Lkotlinx/coroutines/sync/Mutex;")
            vm.setNativeObject(DVLMutexState(locked: locked), for: ref)
            return .object(ref)
        }
        let state: DVLMutexState
        if let existing: DVLMutexState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = DVLMutexState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "lock", "lock$default":
            state.locked = true
            return signature.hasSuffix(")Ljava/lang/Object;") ? .object(vm.newObject("Lkotlin/Unit;")) : .void
        case "unlock":
            state.locked = false
            return .void
        case "tryLock":
            state.locked = true
            return .bool(true)
        case "isLocked":
            return .bool(state.locked)
        case "toString":
            return .object(vm.newString("Mutex(locked=\(state.locked))"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("Job") || classDesc.contains("DeferredCoroutine") || classDesc.contains("StandaloneCoroutine") || classDesc.contains("BlockingCoroutine") || classDesc.contains("CoroutineScope") {
        let state: DVLJobState
        if let existing: DVLJobState = vm.nativeObject(for: receiver) {
            state = existing
        } else if receiver != 0 {
            let fresh = DVLJobState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        } else {
            state = DVLJobState()
        }
        switch method {
        case "await", "getCompleted":
            return state.result.kind == DVKind.void ? .object(vm.newObject("Lkotlin/Unit;")) : state.result
        case "join", "cancel", "cancelAndJoin", "start", "attachChild", "invokeOnCompletion", "dispose", "disposeOnCompletion", "resume":
            if method == "start" { return .bool(false) }
            if method == "invokeOnCompletion" { return .nullObject }
            if method == "resume" { return .void }
            return .void
        case "isActive", "isCompleted", "isCancelled":
            return .bool(true)
        case "getCancellationException", "getChildren", "getOnJoin":
            if method == "getChildren" { return .object(DVLCollections.newList(vm, [])) }
            return .nullObject
        case "plus", "getCoroutineContext":
            if method == "plus", args.count > 1 { return .object(receiver) }
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        case "get":
            return .nullObject
        case "toString":
            return .object(vm.newString("CoroutineJob(completed=true)"))
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    if classDesc.contains("ContinuationImpl") || classDesc.contains("SuspendLambda") || classDesc.contains("BaseContinuationImpl") || classDesc.contains("RestrictedContinuationImpl") {
        switch method {
        case "<init>", "<clinit>", "releaseIntercepted":
            return .void
        case "create", "createWithContext":
            return receiver != 0 ? .object(receiver) : .nullObject
        case "getContext", "getCoroutineContext":
            return .object(vm.newObject("Lkotlin/coroutines/EmptyCoroutineContext;"))
        case "getCompletion":
            return .object(vm.newObject("Lkotlin/coroutines/Continuation;"))
        case "invoke":
            let unit = vm.newObject("Lkotlin/Unit;")
            if receiver != 0, let value = try? vm.invokeRef(receiver: receiver, method: "invokeSuspend", signature: "(Ljava/lang/Object;)Ljava/lang/Object;", args: [.object(unit)]) {
                return value
            }
            return .object(unit)
        case "resumeWith":
            let result = args.first ?? .nullObject
            if receiver != 0, let value = try? vm.invokeRef(receiver: receiver, method: "invokeSuspend", signature: "(Ljava/lang/Object;)Ljava/lang/Object;", args: [result]) {
                return value
            }
            return .void
        case "resumeWithException":
            throw DalvikError.runtime("Exception dans une coroutine.")
        default:
            return .void
        }
    }

    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}
