import Foundation

// MARK: - Additional Java / Android bridges used by real extension bytecode
//
// Covers the secondary standard-library classes that extensions reach through their bundled
// helper libraries (string tokenizers, logging, streams, concurrent helpers, byte buffers and
// the embedded HTTP server used by stream extractors). None of these classes exist in the
// extension DEX files: they must answer with safe, coherent values so installation and
// catalogue calls never stop on a missing accessory method.

final class PlatformTokenizerState: @unchecked Sendable {
    var tokens: [String]
    var index: Int = 0

    init(tokens: [String]) {
        self.tokens = tokens
    }
}

final class PlatformLoggerState: @unchecked Sendable {
    let name: String

    init(name: String) {
        self.name = name
    }
}

final class PlatformLevelState: @unchecked Sendable {
    let name: String

    init(name: String) {
        self.name = name
    }
}

final class PlatformOutputStreamState: @unchecked Sendable {
    var data = Data()
    var gzip = false
}

final class PlatformCountDownLatchState: @unchecked Sendable {
    var count: Int
    var signalWaiters = false

    init(count: Int) {
        self.count = count
    }
}

final class PlatformFutureState: @unchecked Sendable {
    var taskRef: UInt32 = 0
    var isCallable = false
    var argument: DVValue = .void
    var result: DVValue = .void
    var done = false
    var cancelled = false
}

final class PlatformExecutorState: @unchecked Sendable {
    var poolSize: Int = 1
    var shutdownFlag = false
}

final class PlatformByteBufferState: @unchecked Sendable {
    let bytes: Data
    var position: Int = 0
    var limit: Int

    init(bytes: Data) {
        self.bytes = bytes
        self.limit = bytes.count
    }
}

final class PlatformGzipStreamState: @unchecked Sendable {
    let targetRef: UInt32

    init(targetRef: UInt32) {
        self.targetRef = targetRef
    }
}

final class PlatformTextSinkState: @unchecked Sendable {
    let targetRef: UInt32
    var text: String = ""

    init(targetRef: UInt32) {
        self.targetRef = targetRef
    }
}

final class PlatformParsePositionState: @unchecked Sendable {
    var index: Int

    init(index: Int) {
        self.index = index
    }
}

final class PlatformSocketAddressState: @unchecked Sendable {
    let host: String
    let port: Int

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }
}

final class PlatformServerSocketState: @unchecked Sendable {
    var port: Int = 0
    var closed = false
}

private func platformExtraString(_ vm: DalvikVM, _ args: [DVValue], _ index: Int) -> String? {
    guard index < args.count else { return nil }
    return DVLSupport.string(vm, args[index])
}

private func platformExtraRef(_ args: [DVValue], _ index: Int) -> UInt32 {
    guard index < args.count else { return 0 }
    let value = args[index]
    return value.kind == DVKind.object ? value.ref : 0
}

private func platformAppendOutput(_ vm: DalvikVM, _ ref: UInt32, _ text: String) {
    guard ref != 0 else { return }
    if let sink: PlatformOutputStreamState = vm.nativeObject(for: ref) {
        sink.data.append(Data(text.utf8))
        return
    }
    if let gzip: PlatformGzipStreamState = vm.nativeObject(for: ref) {
        platformAppendOutput(vm, gzip.targetRef, text)
        return
    }
    if let writer: PlatformTextSinkState = vm.nativeObject(for: ref) {
        writer.text += text
        platformAppendOutput(vm, writer.targetRef, text)
        return
    }
}

private func platformReadLine(_ vm: DalvikVM, _ ref: UInt32) -> String? {
    guard ref != 0 else { return nil }
    if let reader: DVLReaderState = vm.nativeObject(for: ref) {
        if reader.position >= reader.units.count { return nil }
        var end = reader.position
        while end < reader.units.count, reader.units[end] != 0x0A, reader.units[end] != 0x0D { end += 1 }
        let line = DVLSupport.stringFromUnits(reader.units[reader.position..<end])
        var next = end
        if next < reader.units.count, reader.units[next] == 0x0D { next += 1 }
        if next < reader.units.count, reader.units[next] == 0x0A { next += 1 }
        reader.position = next
        return line
    }
    if let input: PlatformByteInputState = vm.nativeObject(for: ref) {
        guard input.position < input.data.count else { return nil }
        var end = input.position
        let bytes = [UInt8](input.data)
        while end < bytes.count, bytes[end] != 0x0A, bytes[end] != 0x0D { end += 1 }
        let line = String(decoding: bytes[input.position..<end], as: UTF8.self)
        var next = end
        if next < bytes.count, bytes[next] == 0x0D { next += 1 }
        if next < bytes.count, bytes[next] == 0x0A { next += 1 }
        input.position = next
        return line
    }
    return nil
}

private func platformExtraDivert(_ vm: DalvikVM, classDesc: String, method: String, receiver: UInt32, args: [DVValue], signature: String) throws -> DVValue? {
    if classDesc.contains("StringTokenizer") {
        if method == "<init>" {
            let raw = platformExtraString(vm, args, 0) ?? ""
            let delimiters = platformExtraString(vm, args, 1) ?? " \t\n\r\u{0C}"
            let separators = CharacterSet(charactersIn: delimiters)
            let tokens = raw.components(separatedBy: separators).filter { !$0.isEmpty }
            if receiver != 0 { vm.setNativeObject(PlatformTokenizerState(tokens: tokens), for: receiver) }
            return .void
        }
        guard let state: PlatformTokenizerState = vm.nativeObject(for: receiver) else { return .bool(false) }
        switch method {
        case "hasMoreTokens", "hasMoreElements": return .bool(state.index < state.tokens.count)
        case "nextToken", "nextElement":
            guard state.index < state.tokens.count else { return .object(vm.newString("")) }
            let token = state.tokens[state.index]
            state.index += 1
            return .object(vm.newString(token))
        case "countTokens": return .int32(Int32(max(0, state.tokens.count - state.index)))
        default: return .void
        }
    }

    if classDesc.contains("logging/Level") {
        if method == "<sget>" {
            let field = signature.split(separator: ":").first.map(String.init) ?? "INFO"
            let level = vm.newObject("Ljava/util/logging/Level;")
            vm.setNativeObject(PlatformLevelState(name: field), for: level)
            return .object(level)
        }
        return .void
    }

    if classDesc.contains("logging/Logger") {
        switch method {
        case "getLogger":
            let name = platformExtraString(vm, args, 0) ?? ""
            let ref = vm.newObject("Ljava/util/logging/Logger;")
            vm.setNativeObject(PlatformLoggerState(name: name), for: ref)
            return .object(ref)
        case "log", "severe", "warning", "info", "fine", "finer", "finest", "config", "setLevel", "setUseParentHandlers":
            return .void
        case "isLoggable": return .bool(false)
        case "getName":
            if let state: PlatformLoggerState = vm.nativeObject(for: receiver) { return .object(vm.newString(state.name)) }
            return .object(vm.newString(""))
        default: return .void
        }
    }

    if classDesc.contains("GZIPOutputStream") {
        if method == "<init>" {
            if receiver != 0 { vm.setNativeObject(PlatformGzipStreamState(targetRef: platformExtraRef(args, 0)), for: receiver) }
            return .void
        }
        return platformExtraStreamOperation(vm, classDesc: classDesc, method: method, receiver: receiver, args: args)
    }

    if classDesc.contains("FilterOutputStream") || classDesc.contains("OutputStream;") || classDesc.contains("BufferedOutputStream") {
        if method == "<init>" {
            if receiver != 0 {
                let target = platformExtraRef(args, 0)
                if let existing: PlatformOutputStreamState = vm.nativeObject(for: target) {
                    vm.setNativeObject(existing, for: receiver)
                } else {
                    vm.setNativeObject(PlatformOutputStreamState(), for: receiver)
                }
            }
            return .void
        }
        return platformExtraStreamOperation(vm, classDesc: classDesc, method: method, receiver: receiver, args: args)
    }

    if classDesc.contains("OutputStreamWriter") || classDesc.contains("BufferedWriter") || classDesc.contains("PrintWriter") || classDesc.contains("Writer;") {
        if method == "<init>" {
            if receiver != 0 {
                let target = platformExtraRef(args, 0)
                if let existing: PlatformOutputStreamState = vm.nativeObject(for: target) {
                    vm.setNativeObject(existing, for: receiver)
                } else if let existing: PlatformTextSinkState = vm.nativeObject(for: target) {
                    vm.setNativeObject(existing, for: receiver)
                } else {
                    vm.setNativeObject(PlatformTextSinkState(targetRef: target), for: receiver)
                }
            }
            return .void
        }
        guard let sink: PlatformTextSinkState = vm.nativeObject(for: receiver) else { return .void }
        switch method {
        case "write", "print", "append":
            if let text = platformExtraString(vm, args, 0) {
                sink.text += text
                platformAppendOutput(vm, sink.targetRef, text)
            } else if args.first?.kind == DVKind.int {
                if let scalar = UnicodeScalar(UInt32(clamping: args.first?.intValue ?? 0)) {
                    let text = String(Character(scalar))
                    sink.text += text
                    platformAppendOutput(vm, sink.targetRef, text)
                }
            }
            return method == "append" ? .object(receiver) : .void
        case "println":
            let text = platformExtraString(vm, args, 0) ?? ""
            sink.text += text + "\n"
            platformAppendOutput(vm, sink.targetRef, text + "\n")
            return .void
        case "flush", "close": return .void
        default: return .void
        }
    }

    if classDesc.contains("BufferedReader") || classDesc.contains("BufferedInputStream") || classDesc.contains("Closeable") {
        if method == "<init>" {
            if receiver != 0 {
                let source = platformExtraRef(args, 0)
                if let existing: DVLReaderState = vm.nativeObject(for: source) {
                    vm.setNativeObject(existing, for: receiver)
                } else if let existing: PlatformByteInputState = vm.nativeObject(for: source) {
                    vm.setNativeObject(existing, for: receiver)
                } else if let data = platformReadStreamData(vm, source) {
                    vm.setNativeObject(PlatformByteInputState(data: data), for: receiver)
                } else {
                    vm.setNativeObject(PlatformByteInputState(data: Data()), for: receiver)
                }
            }
            return .void
        }
        switch method {
        case "readLine":
            return platformReadLine(vm, receiver).map { .object(vm.newString($0)) } ?? .nullObject
        case "read":
            if let input: PlatformByteInputState = vm.nativeObject(for: receiver) {
                if args.isEmpty {
                    guard input.position < input.data.count else { return .int32(-1) }
                    let byte = input.data[input.position]
                    input.position += 1
                    return .int32(Int32(byte))
                }
                guard let bufferRef = args.first?.ref, vm.isArray(bufferRef) else { return .int32(-1) }
                let offset = args.count > 1 ? Int(args[1].intValue) : 0
                let length = args.count > 2 ? Int(args[2].intValue) : vm.arrayLength(bufferRef) - offset
                let available = max(0, input.data.count - input.position)
                let count = min(length, available)
                if count <= 0 { return .int32(-1) }
                let slice = [UInt8](input.data[input.position..<(input.position + count)])
                for (index, byte) in slice.enumerated() where offset + index < vm.arrayLength(bufferRef) {
                    vm.setArrayByte(bufferRef, offset + index, byte)
                }
                input.position += count
                return .int32(Int32(count))
            }
            if let reader: DVLReaderState = vm.nativeObject(for: receiver) {
                guard reader.position < reader.units.count else { return .int32(-1) }
                let unit = reader.units[reader.position]
                reader.position += 1
                return .int32(Int32(unit))
            }
            return .int32(-1)
        case "close", "mark", "reset", "markSupported", "skip", "available":
            if method == "available" { return .int32(0) }
            if method == "skip" { return .long(0) }
            return method == "markSupported" ? .bool(false) : .void
        default:
            return .void
        }
    }

    if classDesc.contains("CountDownLatch") {
        if method == "<init>" {
            if receiver != 0 { vm.setNativeObject(PlatformCountDownLatchState(count: Int(args.first?.intValue ?? 0)), for: receiver) }
            return .void
        }
        guard let state: PlatformCountDownLatchState = vm.nativeObject(for: receiver) else { return .void }
        switch method {
        case "countDown":
            state.count = max(0, state.count - 1)
            return .void
        case "await": return .bool(true)
        case "getCount": return .long(Int64(state.count))
        default: return .void
        }
    }

    if classDesc.contains("FutureTask") {
        if method == "<init>" {
            let taskRef = platformExtraRef(args, 0)
            if receiver != 0 {
                let state = PlatformFutureState()
                state.taskRef = taskRef
                state.isCallable = (vm.className(taskRef) ?? "").contains("Callable")
                state.argument = args.count > 1 ? args[1] : .void
                vm.setNativeObject(state, for: receiver)
            }
            return .void
        }
        guard let state: PlatformFutureState = vm.nativeObject(for: receiver) else { return .void }
        switch method {
        case "run":
            if !state.done {
                if state.isCallable {
                    state.result = (try? DVLInvoke.callMethod(vm, state.taskRef, methods: ["call"], args: [])) ?? .nullObject
                } else {
                    _ = try? DVLInvoke.callMethod(vm, state.taskRef, methods: ["run"], args: [])
                    state.result = state.argument
                }
                state.done = true
            }
            return .void
        case "get":
            if !state.done, state.taskRef != 0 {
                if state.isCallable {
                    state.result = (try? DVLInvoke.callMethod(vm, state.taskRef, methods: ["call"], args: [])) ?? .nullObject
                }
                state.done = true
            }
            return state.result
        case "isDone": return .bool(state.done)
        case "isCancelled": return .bool(state.cancelled)
        case "cancel":
            state.cancelled = true
            state.done = true
            return .bool(true)
        default: return .void
        }
    }

    if classDesc.contains("Executors") || classDesc.contains("ExecutorService") || classDesc.contains("Executor;") || classDesc.contains("ThreadFactory") {
        if method == "<init>" || method == "<clinit>" { return .void }
        switch method {
        case "newFixedThreadPool", "newSingleThreadExecutor", "newCachedThreadPool", "newScheduledThreadPool":
            let ref = vm.newObject("Ljava/util/concurrent/ExecutorService;")
            let state = PlatformExecutorState()
            state.poolSize = Int(args.first?.intValue ?? 1)
            vm.setNativeObject(state, for: ref)
            return .object(ref)
        case "defaultThreadFactory":
            return .object(vm.newObject("Ljava/util/concurrent/ThreadFactory;"))
        case "execute", "submit", "schedule":
            let taskRef = platformExtraRef(args, 0)
            let className = vm.className(taskRef) ?? ""
            if let state: PlatformExecutorState = vm.nativeObject(for: receiver), state.shutdownFlag {
                return .nullObject
            }
            if className.contains("Callable") {
                let future = vm.newObject("Ljava/util/concurrent/FutureTask;")
                let futureState = PlatformFutureState()
                futureState.taskRef = taskRef
                futureState.isCallable = true
                vm.setNativeObject(futureState, for: future)
                _ = try? DVLInvoke.callMethod(vm, taskRef, methods: ["call"], args: [])
                futureState.result = (try? DVLInvoke.callMethod(vm, taskRef, methods: ["call"], args: [])) ?? .nullObject
                futureState.done = true
                return .object(future)
            }
            if taskRef != 0 {
                _ = try? DVLInvoke.callMethod(vm, taskRef, methods: ["run"], args: [])
            }
            return .nullObject
        case "shutdown", "shutdownNow", "close":
            if let state: PlatformExecutorState = vm.nativeObject(for: receiver) { state.shutdownFlag = true }
            return .object(DVLCollections.newList(vm, []))
        case "isShutdown", "isTerminated":
            if let state: PlatformExecutorState = vm.nativeObject(for: receiver) { return .bool(state.shutdownFlag) }
            return .bool(false)
        case "awaitTermination": return .bool(true)
        case "newThread":
            return .object(vm.newObject("Ljava/lang/Thread;"))
        default: return .void
        }
    }

    if classDesc.contains("TimeUnit") {
        if method == "<sget>" {
            let field = signature.split(separator: ":").first.map(String.init) ?? "SECONDS"
            let ref = vm.newObject("Ljava/util/concurrent/TimeUnit;")
            vm.setFieldString(ref, "name", field)
            return .object(ref)
        }
        return .void
    }

    if classDesc.contains("ByteBuffer") {
        if method == "wrap" {
            var bytes = Data()
            if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
                bytes = vm.byteArrayData(first.ref)
            }
            let ref = vm.newObject("Ljava/nio/ByteBuffer;")
            vm.setNativeObject(PlatformByteBufferState(bytes: bytes), for: ref)
            return .object(ref)
        }
        if method == "allocate" || method == "allocateDirect" {
            let count = max(0, Int(args.first?.intValue ?? 0))
            let ref = vm.newObject("Ljava/nio/ByteBuffer;")
            vm.setNativeObject(PlatformByteBufferState(bytes: Data(count: count)), for: ref)
            return .object(ref)
        }
        guard let state: PlatformByteBufferState = vm.nativeObject(for: receiver) else { return .nullObject }
        switch method {
        case "getInt", "getInt$default":
            let index = args.isEmpty ? state.position : Int(args[0].intValue)
            guard index >= 0, index + 4 <= state.bytes.count else { return .int32(0) }
            var value: Int32 = 0
            for offset in 0..<4 {
                value = (value << 8) | Int32(state.bytes[index + offset])
            }
            return .int32(value)
        case "getLong", "getLong$default":
            let index = args.isEmpty ? state.position : Int(args[0].intValue)
            guard index >= 0, index + 8 <= state.bytes.count else { return .long(0) }
            var value: Int64 = 0
            for offset in 0..<8 {
                value = (value << 8) | Int64(state.bytes[index + offset])
            }
            return .long(value)
        case "get", "get$default":
            let index = args.isEmpty ? state.position : Int(args[0].intValue)
            guard index >= 0, index < state.bytes.count else { return .int32(0) }
            let byte = state.bytes[index]
            return .int32(Int32(Int8(bitPattern: byte)))
        case "position":
            if let first = args.first { state.position = max(0, min(state.limit, Int(first.intValue))) }
            return .int32(Int32(state.position))
        case "limit":
            if let first = args.first { state.limit = max(0, min(state.bytes.count, Int(first.intValue))) }
            return .int32(Int32(state.limit))
        case "remaining": return .int32(Int32(max(0, state.limit - state.position)))
        case "hasRemaining": return .bool(state.position < state.limit)
        case "array": return .object(vm.newByteArray(from: state.bytes))
        case "order", "flip", "rewind", "clear":
            if method == "flip" { state.limit = state.position; state.position = 0 }
            if method == "rewind" { state.position = 0 }
            if method == "clear" { state.position = 0; state.limit = state.bytes.count }
            return .object(receiver)
        default: return .void
        }
    }

    if classDesc.contains("CharsetEncoder") {
        switch method {
        case "canEncode": return .bool(true)
        case "charset":
            return .object(vm.newObject("Ljava/nio/charset/Charset;"))
        default: return .nullObject
        }
    }

    if classDesc.contains("ParsePosition") {
        if method == "<init>" {
            if receiver != 0 { vm.setNativeObject(PlatformParsePositionState(index: Int(args.first?.intValue ?? 0)), for: receiver) }
            return .void
        }
        guard let state: PlatformParsePositionState = vm.nativeObject(for: receiver) else { return .int32(0) }
        switch method {
        case "getIndex": return .int32(Int32(state.index))
        case "setIndex":
            state.index = Int(args.first?.intValue ?? 0)
            return .void
        case "getErrorIndex": return .int32(-1)
        default: return .void
        }
    }

    if classDesc.contains("NanoHTTPD") {
        return platformNanoHTTPD(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args)
    }

    if classDesc.contains("java/net/InetAddress") {
        switch method {
        case "getByName", "getByAddress":
            let ref = vm.newObject("Ljava/net/InetAddress;")
            let host = platformExtraString(vm, args, 0) ?? "127.0.0.1"
            vm.setFieldString(ref, "host", host)
            vm.setFieldBool(ref, "loopback", host.hasPrefix("127.") || host == "localhost" || host == "::1")
            vm.setFieldBool(ref, "anyLocal", host.isEmpty || host == "0.0.0.0")
            return .object(ref)
        case "getHostAddress", "getHostName", "toString":
            return .object(vm.newString(vm.fieldString(receiver, "host") ?? "127.0.0.1"))
        case "isLoopbackAddress": return .bool(vm.fieldBool(receiver, "loopback"))
        case "isAnyLocalAddress": return .bool(vm.fieldBool(receiver, "anyLocal"))
        default: return .nullObject
        }
    }

    if classDesc.contains("InetSocketAddress") {
        if method == "<init>" {
            let first = args.first
            if first?.kind == DVKind.int {
                if receiver != 0 { vm.setNativeObject(PlatformSocketAddressState(host: "127.0.0.1", port: Int(first?.intValue ?? 0)), for: receiver) }
            } else {
                let host = platformExtraString(vm, args, 0) ?? "127.0.0.1"
                let port = Int(args.count > 1 ? args[1].intValue : 0)
                if receiver != 0 { vm.setNativeObject(PlatformSocketAddressState(host: host, port: port), for: receiver) }
            }
            return .void
        }
        if let state: PlatformSocketAddressState = vm.nativeObject(for: receiver) {
            switch method {
            case "getPort": return .int32(Int32(state.port))
            case "getHostString", "getHostName", "toString": return .object(vm.newString(state.host))
            case "getAddress":
                let ref = vm.newObject("Ljava/net/InetAddress;")
                vm.setFieldString(ref, "host", state.host)
                return .object(ref)
            default: break
            }
        }
        return .void
    }

    if classDesc.contains("ServerSocket") {
        let state: PlatformServerSocketState
        if let existing: PlatformServerSocketState = vm.nativeObject(for: receiver) {
            state = existing
        } else {
            let fresh = PlatformServerSocketState()
            vm.setNativeObject(fresh, for: receiver)
            state = fresh
        }
        switch method {
        case "<init>", "<clinit>": return .void
        case "bind":
            if let first = args.first, let address: PlatformSocketAddressState = vm.nativeObject(for: first.ref) {
                state.port = address.port
            }
            return .void
        case "getLocalPort": return .int32(Int32(state.port))
        case "close": state.closed = true; return .void
        case "isClosed", "isBound": return .bool(method == "isClosed" ? state.closed : !state.closed)
        case "setReuseAddress", "setSoTimeout": return .void
        case "getLocalSocketAddress":
            let ref = vm.newObject("Ljava/net/InetSocketAddress;")
            vm.setNativeObject(PlatformSocketAddressState(host: "127.0.0.1", port: state.port), for: ref)
            return .object(ref)
        case "accept":
            throw DalvikError.runtime("Serveur local indisponible sur cette plateforme.")
        default: return .void
        }
    }

    if classDesc.contains("java/net/Socket;") {
        if method == "<init>" || method == "close" || method == "setSoTimeout" { return .void }
        switch method {
        case "isClosed", "isConnected": return .bool(false)
        case "getInetAddress":
            let ref = vm.newObject("Ljava/net/InetAddress;")
            vm.setFieldString(ref, "host", "127.0.0.1")
            return .object(ref)
        case "getInputStream":
            let ref = vm.newObject("Ljava/io/ByteArrayInputStream;")
            vm.setNativeObject(PlatformByteInputState(data: Data()), for: ref)
            return .object(ref)
        case "getOutputStream":
            return .object(vm.newObject("Ljava/io/OutputStream;"))
        case "getLocalPort", "getPort": return .int32(0)
        default: return .nullObject
        }
    }

    return nil
}

private func platformExtraStreamOperation(_ vm: DalvikVM, classDesc: String, method: String, receiver: UInt32, args: [DVValue]) -> DVValue {
    switch method {
    case "<init>", "<clinit>": return .void
    case "write":
        if let text = platformExtraString(vm, args, 0) {
            platformAppendOutput(vm, receiver, text)
            return .void
        }
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
            let bytes = vm.byteArrayData(first.ref)
            let offset = args.count > 1 ? Int(args[1].intValue) : 0
            let length = args.count > 2 ? Int(args[2].intValue) : bytes.count - offset
            if offset >= 0, length > 0, offset + length <= bytes.count {
                let slice = bytes.subdata(in: offset..<(offset + length))
                if let state: PlatformOutputStreamState = vm.nativeObject(for: receiver) {
                    state.data.append(slice)
                } else {
                    platformAppendOutput(vm, receiver, String(data: slice, encoding: .utf8) ?? "")
                }
            }
            return .void
        }
        if let first = args.first {
            if let scalar = UnicodeScalar(UInt32(clamping: first.intValue)) {
                platformAppendOutput(vm, receiver, String(Character(scalar)))
            }
        }
        return .void
    case "writeBytes":
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
            if let state: PlatformOutputStreamState = vm.nativeObject(for: receiver) {
                state.data.append(vm.byteArrayData(first.ref))
            }
        }
        return .void
    case "flush", "close", "finish": return .void
    case "toByteArray":
        if let state: PlatformOutputStreamState = vm.nativeObject(for: receiver) {
            return .object(vm.newByteArray(from: state.data))
        }
        return .object(vm.newByteArray(0))
    case "getListeningPort":
        if let state: PlatformServerSocketState = vm.nativeObject(for: receiver) { return .int32(Int32(state.port)) }
        return .int32(0)
    default:
        return .void
    }
}

private func platformNanoHTTPD(vm: DalvikVM, classDesc: String, method: String, signature: String, receiver: UInt32, args: [DVValue]) -> DVValue {
    if classDesc.contains("IHTTPSession") {
        switch method {
        case "getHeaders", "getParameters":
            return .object(DVLCollections.newMap(vm))
        case "getMethod":
            return .object(vm.newObject("Lfi/iki/elonen/NanoHTTPD$Method;"))
        case "getQueryParameterString", "getUri":
            return .object(vm.newString(""))
        default:
            return .nullObject
        }
    }
    if classDesc.contains("Response") {
        switch method {
        case "<init>", "<clinit>": return .void
        case "addHeader", "setGzipEncoding", "setData", "setMimeType", "setStatus", "setChunkedTransfer":
            return .void
        case "getStatus": return .object(vm.newObject("Lfi/iki/elonen/NanoHTTPD$Response$Status;"))
        case "getMimeType": return .object(vm.newString("text/plain"))
        default: return .void
        }
    }
    if classDesc.contains("Method;") || classDesc.contains("Status") {
        if method == "<sget>" {
            let ref = vm.newObject(classDesc)
            let field = signature.split(separator: ":").first.map(String.init) ?? ""
            vm.setFieldString(ref, "name", field)
            return .object(ref)
        }
        return .void
    }
    if method == "<init>" || method == "<clinit>" { return .void }
    switch method {
    case "newFixedLengthResponse", "newChunkedResponse":
        let ref = vm.newObject("Lfi/iki/elonen/NanoHTTPD$Response;")
        return .object(ref)
    case "start", "startServer", "stop", "closeAllConnections", "setAsyncRunner", "setTempDirectory", "setGzipEncoding":
        return .void
    case "getListeningPort":
        return .int32(8080)
    case "isAlive":
        return .bool(true)
    default:
        return .void
    }
}

func installPlatformExtraShims(registry: DalvikShimRegistry) {
    let classes = [
        "Ljava/util/StringTokenizer;",
        "Ljava/util/logging/Logger;",
        "Ljava/util/logging/Level;",
        "Ljava/util/zip/GZIPOutputStream;",
        "Ljava/io/FilterOutputStream;",
        "Ljava/io/OutputStream;",
        "Ljava/io/BufferedOutputStream;",
        "Ljava/io/OutputStreamWriter;",
        "Ljava/io/BufferedWriter;",
        "Ljava/io/PrintWriter;",
        "Ljava/io/Writer;",
        "Ljava/io/BufferedReader;",
        "Ljava/io/BufferedInputStream;",
        "Ljava/io/Closeable;",
        "Ljava/util/concurrent/CountDownLatch;",
        "Ljava/util/concurrent/FutureTask;",
        "Ljava/util/concurrent/Executors;",
        "Ljava/util/concurrent/Executor;",
        "Ljava/util/concurrent/ExecutorService;",
        "Ljava/util/concurrent/TimeUnit;",
        "Ljava/nio/ByteBuffer;",
        "Ljava/nio/charset/CharsetEncoder;",
        "Ljava/text/ParsePosition;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        if let handled = try platformExtraDivert(vm, classDesc: classDesc, method: method, receiver: receiver, args: args, signature: signature) {
            return handled
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
    registry.register(classes: classes, handler: handler)
    let prefixes = [
        "Ljava/util/logging/",
        "Ljava/util/zip/",
        "Ljava/util/concurrent/",
        "Ljava/nio/",
        "Ljava/text/ParsePosition",
        "Ljava/net/",
        "Lfi/iki/elonen/NanoHTTPD"
    ]
    for prefix in prefixes {
        registry.register(prefix: prefix, handler: handler)
    }
}
