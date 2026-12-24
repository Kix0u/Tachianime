import Foundation

/// Host-side implementation of `kotlin.coroutines.Continuation` used when the
/// extension runtime invokes Kotlin `suspend` entry points directly.
///
/// The state is attached to the JVM continuation object through
/// `DalvikVM.setNativeObject`; the `Lkotlin/coroutines/Continuation;` shim
/// routes `getContext` and `resumeWith` to this class so the value resumed by
/// the coroutine (or its `kotlin.Result$Failure` exception) can be recovered
/// synchronously by `DalvikSession`.
final class TachianimeContinuation: @unchecked Sendable {
    enum Outcome {
        case success(DVValue)
        case failure(String)
    }

    private(set) var isResumed = false
    private(set) var result: DVValue = .void
    private(set) var failureMessage: String?

    /// Creates a continuation object wired to a fresh `TachianimeContinuation` state.
    static func make(vm: DalvikVM) -> (ref: UInt32, state: TachianimeContinuation) {
        let state = TachianimeContinuation()
        let ref = vm.newObject(SourceABI.continuation, native: state)
        return (ref, state)
    }

    /// Captures the value passed to `Continuation.resumeWith(Object)`.
    func resume(vm: DalvikVM, value: DVValue) {
        isResumed = true
        switch Self.unwrap(vm: vm, value: value) {
        case let .success(resolved):
            result = resolved
            failureMessage = nil
        case let .failure(message):
            result = .nullObject
            failureMessage = message
        }
    }

    /// Captures an exception passed to `Continuation.resumeWithException(Throwable)`.
    func resumeFailure(vm: DalvikVM, exceptionRef: UInt32) {
        isResumed = true
        result = .nullObject
        failureMessage = Self.describeException(vm: vm, exceptionRef: exceptionRef)
    }

    /// Returns the captured value or throws the resumed exception.
    func takeResult() throws -> DVValue {
        if let failureMessage {
            throw DalvikError.runtime("Échec de la source : \(failureMessage)")
        }
        return result
    }

    /// Unwraps Kotlin `Result` / `Result$Failure` values. Kotlin `Result` is an inline
    /// value class: on success the raw value is passed directly, on failure the
    /// argument is a `kotlin.Result$Failure` wrapping the exception. A boxed
    /// `kotlin.Result` exposes the underlying value through its `value` field.
    static func unwrap(vm: DalvikVM, value: DVValue) -> Outcome {
        guard value.kind == DVKind.object, value.ref != 0 else {
            return .success(value)
        }
        var current = value
        var depth = 0
        while depth < 4, current.kind == DVKind.object, current.ref != 0 {
            depth += 1
            let name = vm.className(current.ref) ?? ""
            if name == "Lkotlin/Result;" {
                if let inner = vm.fieldValue(current.ref, "value") {
                    current = inner
                    continue
                }
                if let unboxed = try? vm.invokeRef(receiver: current.ref, method: "unbox-impl", signature: "()Ljava/lang/Object;"),
                   unboxed.kind != DVKind.void, unboxed.ref != current.ref {
                    current = unboxed
                    continue
                }
                break
            }
            if name == "Lkotlin/Result$Failure;" {
                let exceptionRef: UInt32
                if let exception = vm.fieldValue(current.ref, "exception"), exception.kind == DVKind.object {
                    exceptionRef = exception.ref
                } else {
                    exceptionRef = 0
                }
                return .failure(describeException(vm: vm, exceptionRef: exceptionRef, fallback: current.ref))
            }
            break
        }
        return .success(current)
    }

    /// Normalizes a direct return value: failures become runtime errors and
    /// boxed `Result` values are unboxed.
    static func resolveDirect(vm: DalvikVM, value: DVValue) throws -> DVValue {
        switch unwrap(vm: vm, value: value) {
        case let .success(resolved):
            return resolved
        case let .failure(message):
            throw DalvikError.runtime("Échec de la source : \(message)")
        }
    }

    /// Returns true when `value` is the JVM `COROUTINE_SUSPENDED` sentinel.
    static func isSuspendedSentinel(vm: DalvikVM, value: DVValue) -> Bool {
        guard value.kind == DVKind.object, value.ref != 0 else { return false }
        if let name = vm.className(value.ref) {
            if name.contains("CoroutineSingletons") || name.contains("CoroutineSuspended") {
                return true
            }
        }
        if let sentinel = try? vm.invokeStatic(
            classDesc: "Lkotlin/coroutines/intrinsics/IntrinsicsKt;",
            method: "getCOROUTINE_SUSPENDED",
            signature: "()Ljava/lang/Object;"
        ), sentinel.kind == DVKind.object, sentinel.ref == value.ref {
            return true
        }
        return false
    }

    /// Produces a readable message for a Throwable reference.
    static func describeException(vm: DalvikVM, exceptionRef: UInt32, fallback: UInt32 = 0) -> String {
        let ref = exceptionRef != 0 ? exceptionRef : fallback
        guard ref != 0 else { return "exception inconnue" }
        let className = vm.className(ref) ?? "java.lang.Throwable"
        if let message = try? vm.invokeRef(receiver: ref, method: "getMessage", signature: "()Ljava/lang/String;"),
           message.kind == DVKind.object, message.ref != 0,
           let text = vm.string(message.ref), !text.isEmpty {
            return "\(className) : \(text)"
        }
        if let message = vm.fieldString(ref, "message"), !message.isEmpty {
            return "\(className) : \(message)"
        }
        if let message = vm.fieldString(ref, "detailMessage"), !message.isEmpty {
            return "\(className) : \(message)"
        }
        if let text = try? vm.invokeRef(receiver: ref, method: "toString", signature: "()Ljava/lang/String;"),
           text.kind == DVKind.object, text.ref != 0,
           let value = vm.string(text.ref), !value.isEmpty {
            return value
        }
        let described = DVLSupport.describe(vm, .object(ref))
        if !described.isEmpty, described != "null" {
            return described
        }
        return className
    }
}
