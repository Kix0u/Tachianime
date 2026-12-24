import Foundation

// MARK: - Native collection state

final class DVLListState: @unchecked Sendable {
    var items: [DVValue] = []
    var isSet: Bool = false
}

final class DVLMapState: @unchecked Sendable {
    var entries: [(key: DVValue, value: DVValue)] = []
}

final class DVLMapEntryState: @unchecked Sendable {
    var key: DVValue
    var value: DVValue
    init(key: DVValue, value: DVValue) {
        self.key = key
        self.value = value
    }
}

final class DVLIteratorState: @unchecked Sendable {
    var items: [DVValue]
    var index: Int = 0
    init(items: [DVValue] = []) {
        self.items = items
    }
}

// MARK: - Helpers

enum DVLCollections {
    static func listState(_ vm: DalvikVM, _ ref: UInt32) -> DVLListState {
        if let state: DVLListState = vm.nativeObject(for: ref) {
            // Real JDK lists created by translated bytecode (or mutated directly
            // by JDK methods) only live in the `elementData`/`size` fields.
            if hasJvmListBacking(vm, ref) {
                let jvmSize = Int(vm.fieldInt(ref, "size"))
                if jvmSize != state.items.count {
                    state.items = readJvmListBacking(vm, ref) ?? state.items
                }
            }
            return state
        }
        let state = DVLListState()
        if let backing = readJvmListBacking(vm, ref) {
            state.items = backing
        }
        vm.setNativeObject(state, for: ref)
        return state
    }

    /// Reads the real `elementData`/`size` fields of an `ArrayList` (or a stub
    /// subclass such as `org.jsoup.select.Elements`). Returns nil when the
    /// object has no such backing fields (host proxies, immutable lists...).
    static func hasJvmListBacking(_ vm: DalvikVM, _ ref: UInt32) -> Bool {
        guard ref != 0 else { return false }
        guard let probe = vm.fieldValue(ref, "elementData") else { return false }
        return probe.kind == DVKind.object
    }

    static func readJvmListBacking(_ vm: DalvikVM, _ ref: UInt32) -> [DVValue]? {
        guard ref != 0, hasJvmListBacking(vm, ref) else { return nil }
        let arrayRef = vm.fieldRef(ref, "elementData")
        guard arrayRef != 0, vm.isArray(arrayRef) else { return [] }
        let capacity = vm.arrayLength(arrayRef)
        let rawSize = Int(vm.fieldInt(ref, "size"))
        let count = max(0, min(rawSize, capacity))
        guard count > 0 else { return [] }
        var items: [DVValue] = []
        items.reserveCapacity(count)
        for index in 0..<count {
            items.append(vm.arrayValue(arrayRef, index) ?? .nullObject)
        }
        return items
    }

    /// Mirrors `items` into the real backing fields of an `ArrayList`-like
    /// object (`elementData` Object[] + `size`) so inherited JDK bytecode
    /// (`size()`, `get(i)`, `iterator()`, ...) never reads a null array.
    /// Returns false for objects that do not have these fields.
    @discardableResult
    static func syncJvmListBacking(_ vm: DalvikVM, _ ref: UInt32, _ items: [DVValue]) -> Bool {
        guard ref != 0, hasJvmListBacking(vm, ref) else { return false }
        let boxed = items.map { DVLSupport.box(vm, $0) }
        let array = vm.newObjectArray(boxed.count)
        guard array != 0 else { return false }
        for (index, item) in boxed.enumerated() {
            vm.setArrayValue(array, index, item)
        }
        vm.setFieldRef(ref, "elementData", array)
        vm.setFieldInt(ref, "size", Int32(boxed.count))
        return vm.fieldRef(ref, "elementData") != 0
    }

    /// Guarantees the `elementData` field is a non-null Object[] on a newly
    /// allocated `ArrayList`/`Elements` instance, even when the runtime guard
    /// did not run.
    @discardableResult
    static func ensureJvmListInitialized(_ vm: DalvikVM, _ ref: UInt32) -> Bool {
        guard ref != 0, hasJvmListBacking(vm, ref) else { return false }
        if vm.fieldRef(ref, "elementData") != 0 { return true }
        let empty = vm.newObjectArray(0)
        guard empty != 0 else { return false }
        vm.setFieldRef(ref, "elementData", empty)
        vm.setFieldInt(ref, "size", 0)
        return vm.fieldRef(ref, "elementData") != 0
    }

    /// Allocates a `java.util.ArrayList` whose backing `elementData` array is
    /// always non-null and matches `items` (initialized without running the
    /// constructor, as host shims require).
    static func makeJvmArrayList(_ vm: DalvikVM, _ items: [DVValue] = []) -> UInt32 {
        let ref = vm.newObject("Ljava/util/ArrayList;")
        guard ref != 0 else { return 0 }
        let state = DVLListState()
        state.items = items.map { DVLSupport.box(vm, $0) }
        vm.setNativeObject(state, for: ref)
        if !syncJvmListBacking(vm, ref, state.items) {
            _ = ensureJvmListInitialized(vm, ref)
        }
        return ref
    }

    static func mapState(_ vm: DalvikVM, _ ref: UInt32) -> DVLMapState {
        if let state: DVLMapState = vm.nativeObject(for: ref) { return state }
        let state = DVLMapState()
        vm.setNativeObject(state, for: ref)
        return state
    }

    static func newList(_ vm: DalvikVM, _ items: [DVValue] = []) -> UInt32 {
        makeJvmArrayList(vm, items)
    }

    static func isCollectionRef(_ vm: DalvikVM, _ ref: UInt32) -> Bool {
        guard ref != 0 else { return false }
        if vm.isArray(ref) { return true }
        if vm.nativeObject(for: ref, as: DVLListState.self) != nil { return true }
        if vm.nativeObject(for: ref, as: DVLMapState.self) != nil { return true }
        if vm.nativeObject(for: ref, as: DVLSequenceState.self) != nil { return true }
        let descriptor = vm.className(ref) ?? ""
        return descriptor.contains("List;") || descriptor.contains("Set;") || descriptor.contains("Collection;") || descriptor.contains("Map;") || descriptor.contains("Iterable;") || descriptor.contains("Sequence;") || descriptor.contains("ArrayDeque;")
    }

    static func newSet(_ vm: DalvikVM, _ items: [DVValue] = []) -> UInt32 {
        let ref = vm.newObject("Ljava/util/LinkedHashSet;")
        let state = DVLListState()
        state.isSet = true
        var unique: [DVValue] = []
        for rawItem in items {
            let item = DVLSupport.box(vm, rawItem)
            if !unique.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) {
                unique.append(item)
            }
        }
        state.items = unique
        vm.setNativeObject(state, for: ref)
        return ref
    }

    static func newMap(_ vm: DalvikVM) -> UInt32 {
        let ref = vm.newObject("Ljava/util/LinkedHashMap;")
        vm.setNativeObject(DVLMapState(), for: ref)
        return ref
    }

    static func newIterator(_ vm: DalvikVM, items: [DVValue]) -> UInt32 {
        let ref = vm.newObject("Ljava/util/Iterator;")
        vm.setNativeObject(DVLIteratorState(items: items), for: ref)
        return ref
    }

    static func newEntry(_ vm: DalvikVM, key: DVValue, value: DVValue) -> UInt32 {
        let ref = vm.newObject("Ljava/util/Map$Entry;")
        vm.setNativeObject(DVLMapEntryState(key: DVLSupport.box(vm, key), value: DVLSupport.box(vm, value)), for: ref)
        return ref
    }

    static func setEntry(_ vm: DalvikVM, _ mapRef: UInt32, key: DVValue, value: DVValue) {
        let state = mapState(vm, mapRef)
        let boxedKey = DVLSupport.box(vm, key)
        let boxedValue = DVLSupport.box(vm, value)
        if let index = state.entries.firstIndex(where: { DVLSupport.valuesEqual(vm, $0.key, boxedKey) }) {
            state.entries[index].value = boxedValue
        } else {
            state.entries.append((boxedKey, boxedValue))
        }
    }

    static func lookup(_ vm: DalvikVM, _ mapRef: UInt32, key: DVValue) -> DVValue? {
        let state = mapState(vm, mapRef)
        return state.entries.first(where: { DVLSupport.valuesEqual(vm, $0.key, key) })?.value
    }

    static func drainIterator(_ vm: DalvikVM, _ iteratorRef: UInt32, limit: Int = 200_000) -> [DVValue] {
        if let state: DVLIteratorState = vm.nativeObject(for: iteratorRef) {
            let start = max(0, min(state.index, state.items.count))
            let rest = Array(state.items[start...])
            state.index = state.items.count
            return rest
        }
        var result: [DVValue] = []
        var count = 0
        while count < limit {
            count += 1
            let hasNextValue: DVValue
            do {
                hasNextValue = try vm.invokeRef(receiver: iteratorRef, method: "hasNext", signature: "()Z")
            } catch {
                break
            }
            if !DVLSupport.truth(vm, hasNextValue) { break }
            if let next = try? vm.invokeRef(receiver: iteratorRef, method: "next", signature: "()Ljava/lang/Object;") {
                result.append(next)
            } else if let nextInt = try? vm.invokeRef(receiver: iteratorRef, method: "nextInt", signature: "()I") {
                result.append(nextInt)
            } else if let nextLong = try? vm.invokeRef(receiver: iteratorRef, method: "nextLong", signature: "()J") {
                result.append(nextLong)
            } else {
                break
            }
        }
        return result
    }

    static func elements(_ vm: DalvikVM, _ ref: UInt32) -> [DVValue] {
        guard ref != 0 else { return [] }
        if let state: DVLListState = vm.nativeObject(for: ref) {
            if hasJvmListBacking(vm, ref) {
                let jvmSize = Int(vm.fieldInt(ref, "size"))
                if jvmSize != state.items.count {
                    return readJvmListBacking(vm, ref) ?? state.items
                }
            }
            return state.items
        }
        if let backing = readJvmListBacking(vm, ref) { return backing }
        if let sequence: DVLSequenceState = vm.nativeObject(for: ref) { return sequence.items }
        if let iterator: DVLIteratorState = vm.nativeObject(for: ref) {
            let start = max(0, min(iterator.index, iterator.items.count))
            let rest = Array(iterator.items[start...])
            iterator.index = iterator.items.count
            return rest
        }
        if vm.isArray(ref) {
            let count = vm.arrayLength(ref)
            var result: [DVValue] = []
            result.reserveCapacity(count)
            for index in 0..<count {
                result.append(vm.arrayValue(ref, index) ?? .nullObject)
            }
            return result
        }
        if let text = vm.string(ref) {
            return text.map { DVValue.object(vm.newString(String($0))) }
        }
        if vm.nativeObject(for: ref, as: DVLMapState.self) != nil {
            return mapEntries(vm, ref).map { DVValue.object(newEntry(vm, key: $0.key, value: $0.value)) }
        }
        if let sizeValue = try? vm.invokeRef(receiver: ref, method: "size", signature: "()I") {
            let count = max(0, Int(sizeValue.intValue))
            if count <= 500_000 {
                var result: [DVValue] = []
                result.reserveCapacity(count)
                var succeeded = true
                for index in 0..<count {
                    if let value = try? vm.invokeRef(receiver: ref, method: "get", signature: "(I)Ljava/lang/Object;", args: [.int(index)]) {
                        result.append(value)
                    } else if let value = try? vm.invokeRef(receiver: ref, method: "get", signature: "(I)Ljava/lang/Object;", args: [.int32(Int32(index))]) {
                        result.append(value)
                    } else {
                        succeeded = false
                        break
                    }
                }
                if succeeded { return result }
            }
        }
        if let iteratorValue = try? vm.invokeRef(receiver: ref, method: "iterator", signature: "()Ljava/util/Iterator;"), iteratorValue.kind == DVKind.object, iteratorValue.ref != 0 {
            return drainIterator(vm, iteratorValue.ref)
        }
        return []
    }

    static func mapEntries(_ vm: DalvikVM, _ ref: UInt32) -> [(key: DVValue, value: DVValue)] {
        guard ref != 0 else { return [] }
        if let state: DVLMapState = vm.nativeObject(for: ref) { return state.entries }
        var result: [(key: DVValue, value: DVValue)] = []
        if let setValue = try? vm.invokeRef(receiver: ref, method: "entrySet", signature: "()Ljava/util/Set;"), setValue.kind == DVKind.object, setValue.ref != 0 {
            for entryValue in elements(vm, setValue.ref) {
                let entryRef = DVLSupport.asRef(entryValue)
                guard entryRef != 0 else { continue }
                let key = (try? vm.invokeRef(receiver: entryRef, method: "getKey", signature: "()Ljava/lang/Object;")) ?? .nullObject
                let value = (try? vm.invokeRef(receiver: entryRef, method: "getValue", signature: "()Ljava/lang/Object;")) ?? .nullObject
                result.append((key, value))
            }
        }
        return result
    }

    static func naturalSort(_ vm: DalvikVM, _ items: inout [DVValue]) {
        guard items.count > 1 else { return }
        var sorted = items
        sorted.sort { DVLSupport.compareValues(vm, $0, $1) < 0 }
        items = sorted
    }

    static func comparatorSort(_ vm: DalvikVM, _ items: inout [DVValue], comparator: UInt32) throws {
        var sorted = items
        var index = 1
        while index < sorted.count {
            var current = index
            while current > 0 {
                let result = try DVLInvoke.callMethod(vm, comparator, methods: ["compare", "invoke"], args: [sorted[current - 1], sorted[current]])
                if result.intValue > 0 {
                    sorted.swapAt(current - 1, current)
                    current -= 1
                } else {
                    break
                }
            }
            index += 1
        }
        items = sorted
    }
}

// MARK: - Installation

func installCollectionShims(registry: DalvikShimRegistry) {
    let listClasses = [
        "Ljava/util/ArrayList;", "Ljava/util/LinkedList;", "Ljava/util/List;", "Ljava/util/Collection;",
        "Ljava/util/AbstractList;", "Ljava/util/AbstractCollection;", "Ljava/util/Vector;", "Ljava/util/Stack;",
        "Ljava/util/Collections$EmptyList;", "Ljava/util/Collections$SingletonList;", "Ljava/util/Collections$UnmodifiableRandomAccessList;",
        "Ljava/util/Arrays$ArrayList;", "Ljava/util/concurrent/CopyOnWriteArrayList;",
        "Lkotlin/collections/EmptyList;", "Lkotlin/collections/ArrayDeque;",
        "L" + ["eu/kanade", ["tachi", "yomi"].joined(), "animesource/model/AnimeFilterList;"].joined(separator: "/"),
        "Lkotlin/collections/ArrayAsCollection;", "Lkotlin/collections/CollectionsKt__CollectionsKt$asList$1;"
    ]
    registry.register(classes: listClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleList(vm, classDesc, method, signature, receiver, args, isSet: false)
    }
    let setClasses = [
        "Ljava/util/HashSet;", "Ljava/util/LinkedHashSet;", "Ljava/util/Set;", "Ljava/util/SortedSet;",
        "Ljava/util/TreeSet;", "Ljava/util/Collections$EmptySet;", "Ljava/util/Collections$SingletonSet;",
        "Ljava/util/Collections$UnmodifiableSet;", "Lkotlin/collections/EmptySet;", "Ljava/util/EnumSet;"
    ]
    registry.register(classes: setClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleList(vm, classDesc, method, signature, receiver, args, isSet: true)
    }
    let mapClasses = [
        "Ljava/util/HashMap;", "Ljava/util/LinkedHashMap;", "Ljava/util/Map;", "Ljava/util/SortedMap;",
        "Ljava/util/TreeMap;", "Ljava/util/WeakHashMap;", "Ljava/util/IdentityHashMap;", "Ljava/util/EnumMap;",
        "Ljava/util/concurrent/ConcurrentHashMap;", "Ljava/util/Collections$EmptyMap;", "Ljava/util/Collections$SingletonMap;",
        "Ljava/util/Collections$UnmodifiableMap;", "Lkotlin/collections/EmptyMap;", "Ljava/util/AbstractMap;"
    ]
    registry.register(classes: mapClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleMap(vm, classDesc, method, signature, receiver, args)
    }
    let iteratorClasses = [
        "Ljava/util/Iterator;", "Ljava/util/ListIterator;", "Lkotlin/collections/Iterator;",
        "Ljava/util/Collections$EmptyIterator;", "Ljava/util/Collections$UnmodifiableIterator;"
    ]
    registry.register(classes: iteratorClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleIterator(vm, classDesc, method, signature, receiver, args)
    }
    let entryClasses = ["Ljava/util/Map$Entry;", "Ljava/util/AbstractMap$SimpleEntry;"]
    registry.register(classes: entryClasses) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleMapEntry(vm, classDesc, method, signature, receiver, args)
    }
    registry.register(classes: ["Ljava/util/Collections;"]) { vm, classDesc, method, signature, receiver, args in
        try dvlHandleCollectionsStatic(vm, classDesc, method, signature, args)
    }
}

// MARK: - List / Set handler

private func dvlListIndex(_ args: [DVValue], _ index: Int, count: Int) throws -> Int {
    let position = index < args.count ? Int(args[index].intValue) : 0
    guard position >= 0, position <= count else {
        throw DalvikError.runtime("Index hors limites (\(position) sur \(count)).")
    }
    return position
}

private func dvlHandleList(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue], isSet: Bool) throws -> DVValue {
    let state = DVLCollections.listState(vm, receiver)
    if isSet { state.isSet = true }
    func syncBacking() {
        guard !isSet, receiver != 0 else { return }
        DVLCollections.syncJvmListBacking(vm, receiver, state.items)
    }
    switch method {
    case "<init>":
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, first.ref != receiver {
            let source = DVLCollections.elements(vm, first.ref)
            state.items = []
            for item in source {
                if state.isSet, state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) { continue }
                state.items.append(item)
            }
        }
        syncBacking()
        return .void
    case "add":
        if args.count >= 2 {
            let index = try dvlListIndex(args, 0, count: state.items.count)
            let value = args[1]
            if state.isSet {
                if !state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, value) }) {
                    state.items.insert(value, at: index)
                }
                return .void
            }
            state.items.insert(value, at: index)
            syncBacking()
            return .void
        }
        let value = args.first ?? .nullObject
        if state.isSet, state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, value) }) {
            return .bool(false)
        }
        state.items.append(value)
        syncBacking()
        return .bool(true)
    case "addAll":
        var index: Int?
        var sourceValue: DVValue?
        if args.count >= 2 {
            index = try dvlListIndex(args, 0, count: state.items.count)
            sourceValue = args[1]
        } else {
            sourceValue = args.first
        }
        guard let sourceValue, sourceValue.kind == DVKind.object, sourceValue.ref != 0 else { return .bool(false) }
        let additions = DVLCollections.elements(vm, sourceValue.ref)
        var changed = false
        var insertion = index ?? state.items.count
        for item in additions {
            if state.isSet, state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) { continue }
            state.items.insert(item, at: min(insertion, state.items.count))
            insertion += 1
            changed = true
        }
        if changed { syncBacking() }
        return .bool(changed)
    case "get":
        let index = try dvlListIndex(args, 0, count: state.items.count - 1)
        return state.items[index]
    case "set":
        let index = try dvlListIndex(args, 0, count: state.items.count - 1)
        let previous = state.items[index]
        state.items[index] = args.count > 1 ? args[1] : .nullObject
        syncBacking()
        return previous
    case "remove":
        if signature.hasPrefix("(I)") || (args.count == 1 && args[0].kind == DVKind.int) {
            let index = try dvlListIndex(args, 0, count: state.items.count - 1)
            let removed = state.items.remove(at: index)
            syncBacking()
            return removed
        }
        let value = args.first ?? .nullObject
        if let index = state.items.firstIndex(where: { DVLSupport.valuesEqual(vm, $0, value) }) {
            state.items.remove(at: index)
            syncBacking()
            return .bool(true)
        }
        return .bool(false)
    case "removeAll":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .bool(false) }
        let removals = DVLCollections.elements(vm, first.ref)
        let before = state.items.count
        state.items.removeAll { item in removals.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) }
        if state.items.count != before { syncBacking() }
        return .bool(state.items.count != before)
    case "retainAll":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .bool(false) }
        let keep = DVLCollections.elements(vm, first.ref)
        let before = state.items.count
        state.items.removeAll { item in !keep.contains(where: { DVLSupport.valuesEqual(vm, $0, item) }) }
        if state.items.count != before { syncBacking() }
        return .bool(state.items.count != before)
    case "removeIf":
        guard let predicate = args.first?.ref, args.first?.kind == DVKind.object else { return .bool(false) }
        var kept: [DVValue] = []
        var removed = false
        for item in state.items {
            let result = try DVLInvoke.callMethod(vm, predicate, methods: ["test", "invoke"], args: [item])
            if DVLSupport.truth(vm, result) { removed = true } else { kept.append(item) }
        }
        state.items = kept
        if removed { syncBacking() }
        return .bool(removed)
    case "contains":
        let value = args.first ?? .nullObject
        return .bool(state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, value) }))
    case "containsAll":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .bool(false) }
        let wanted = DVLCollections.elements(vm, first.ref)
        return .bool(wanted.allSatisfy { target in state.items.contains(where: { DVLSupport.valuesEqual(vm, $0, target) }) })
    case "indexOf":
        let value = args.first ?? .nullObject
        return .int32(Int32(state.items.firstIndex(where: { DVLSupport.valuesEqual(vm, $0, value) }) ?? -1))
    case "lastIndexOf":
        let value = args.first ?? .nullObject
        return .int32(Int32(state.items.lastIndex(where: { DVLSupport.valuesEqual(vm, $0, value) }) ?? -1))
    case "size":
        return .int32(Int32(state.items.count))
    case "isEmpty":
        return .bool(state.items.isEmpty)
    case "clear":
        state.items.removeAll()
        syncBacking()
        return .void
    case "toArray":
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, vm.isArray(first.ref) {
            let limit = min(vm.arrayLength(first.ref), state.items.count)
            for index in 0..<limit { vm.setArrayValue(first.ref, index, state.items[index]) }
            if vm.arrayLength(first.ref) > state.items.count {
                vm.setArrayValue(first.ref, state.items.count, .nullObject)
            }
            return .object(first.ref)
        }
        let array = vm.newObjectArray(state.items.count)
        for (index, item) in state.items.enumerated() { vm.setArrayValue(array, index, item) }
        return .object(array)
    case "subList":
        let from = max(0, min(state.items.count, Int(DVLSupport.int(args, 0))))
        let to = max(from, min(state.items.count, Int(DVLSupport.int(args, 1))))
        return .object(DVLCollections.newList(vm, Array(state.items[from..<to])))
    case "iterator", "listIterator":
        return .object(DVLCollections.newIterator(vm, items: state.items))
    case "sort":
        var items = state.items
        if let comparator = args.first, comparator.kind == DVKind.object, comparator.ref != 0 {
            try DVLCollections.comparatorSort(vm, &items, comparator: comparator.ref)
        } else {
            DVLCollections.naturalSort(vm, &items)
        }
        state.items = items
        syncBacking()
        return .void
    case "forEach":
        guard let consumer = args.first, consumer.kind == DVKind.object, consumer.ref != 0 else { return .void }
        for item in state.items {
            _ = try DVLInvoke.callMethod(vm, consumer.ref, methods: ["accept", "invoke"], args: [item])
        }
        return .void
    case "replaceAll":
        guard let operatorRef = args.first, operatorRef.kind == DVKind.object, operatorRef.ref != 0 else { return .void }
        var updated: [DVValue] = []
        for item in state.items {
            updated.append(try DVLInvoke.callMethod(vm, operatorRef.ref, methods: ["apply", "invoke"], args: [item]))
        }
        state.items = updated
        syncBacking()
        return .void
    case "clone":
        return .object(isSet ? DVLCollections.newSet(vm, state.items) : DVLCollections.newList(vm, state.items))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object, other.ref != 0 else { return .bool(state.items.isEmpty) }
        if other.ref == receiver { return .bool(true) }
        let items = DVLCollections.elements(vm, other.ref)
        guard items.count == state.items.count else { return .bool(false) }
        for (index, item) in state.items.enumerated() where !DVLSupport.valuesEqual(vm, item, items[index]) {
            return .bool(false)
        }
        return .bool(true)
    case "hashCode":
        var hash = 1
        for item in state.items {
            if let text = vm.string(DVLSupport.asRef(item)) {
                hash = 31 &* hash &+ Int(DVLSupport.javaStringHash(text))
            } else {
                hash = 31 &* hash &+ Int(item.intValue)
            }
        }
        return .int32(Int32(truncatingIfNeeded: hash))
    case "toString":
        return .object(vm.newString(DVLSupport.describe(vm, .object(receiver))))
    case "stream", "parallelStream":
        let sequence = vm.newObject("Lkotlin/sequences/Sequence;")
        vm.setNativeObject(DVLSequenceState(items: state.items), for: sequence)
        return .object(sequence)
    case "ensureCapacity", "trimToSize", "replaceAll2":
        return .void
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Map handler

private func dvlHandleMap(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    let state = DVLCollections.mapState(vm, receiver)
    switch method {
    case "<init>":
        if let first = args.first, first.kind == DVKind.object, first.ref != 0, first.ref != receiver {
            state.entries = DVLCollections.mapEntries(vm, first.ref)
        }
        return .void
    case "put":
        let key = args.first ?? .nullObject
        let value = args.count > 1 ? args[1] : .nullObject
        let previous = DVLCollections.lookup(vm, receiver, key: key)
        DVLCollections.setEntry(vm, receiver, key: key, value: value)
        return previous ?? .nullObject
    case "putIfAbsent":
        let key = args.first ?? .nullObject
        let value = args.count > 1 ? args[1] : .nullObject
        if let existing = DVLCollections.lookup(vm, receiver, key: key), !(existing.kind == DVKind.object && existing.ref == 0) {
            return existing
        }
        DVLCollections.setEntry(vm, receiver, key: key, value: value)
        return .nullObject
    case "putAll":
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else { return .void }
        for entry in DVLCollections.mapEntries(vm, first.ref) {
            DVLCollections.setEntry(vm, receiver, key: entry.key, value: entry.value)
        }
        return .void
    case "get":
        let key = args.first ?? .nullObject
        return DVLCollections.lookup(vm, receiver, key: key) ?? .nullObject
    case "getOrDefault":
        let key = args.first ?? .nullObject
        if let value = DVLCollections.lookup(vm, receiver, key: key) { return value }
        return args.count > 1 ? args[1] : .nullObject
    case "containsKey":
        let key = args.first ?? .nullObject
        return .bool(DVLCollections.lookup(vm, receiver, key: key) != nil)
    case "containsValue":
        let wanted = args.first ?? .nullObject
        return .bool(state.entries.contains(where: { DVLSupport.valuesEqual(vm, $0.value, wanted) }))
    case "remove":
        let key = args.first ?? .nullObject
        if let index = state.entries.firstIndex(where: { DVLSupport.valuesEqual(vm, $0.key, key) }) {
            let removed = state.entries.remove(at: index).value
            return removed
        }
        return .nullObject
    case "clear":
        state.entries.removeAll()
        return .void
    case "size":
        return .int32(Int32(state.entries.count))
    case "isEmpty":
        return .bool(state.entries.isEmpty)
    case "keySet":
        return .object(DVLCollections.newSet(vm, state.entries.map { $0.key }))
    case "values":
        return .object(DVLCollections.newList(vm, state.entries.map { $0.value }))
    case "entrySet":
        let entries = state.entries.map { DVValue.object(DVLCollections.newEntry(vm, key: $0.key, value: $0.value)) }
        return .object(DVLCollections.newSet(vm, entries))
    case "forEach":
        guard let consumer = args.first, consumer.kind == DVKind.object, consumer.ref != 0 else { return .void }
        for entry in state.entries {
            _ = try DVLInvoke.callMethod(vm, consumer.ref, methods: ["accept", "invoke"], args: [entry.key, entry.value])
        }
        return .void
    case "computeIfAbsent":
        let key = args.first ?? .nullObject
        let mapper = args.count > 1 ? args[1] : .nullObject
        if let existing = DVLCollections.lookup(vm, receiver, key: key) { return existing }
        guard mapper.kind == DVKind.object, mapper.ref != 0 else { return .nullObject }
        let computed = try DVLInvoke.callMethod(vm, mapper.ref, methods: ["apply", "invoke"], args: [key])
        if computed.kind == DVKind.object && computed.ref == 0 { return .nullObject }
        DVLCollections.setEntry(vm, receiver, key: key, value: computed)
        return computed
    case "computeIfPresent":
        let key = args.first ?? .nullObject
        let mapper = args.count > 1 ? args[1] : .nullObject
        guard let existing = DVLCollections.lookup(vm, receiver, key: key) else { return .nullObject }
        guard mapper.kind == DVKind.object, mapper.ref != 0 else { return existing }
        let computed = try DVLInvoke.callMethod(vm, mapper.ref, methods: ["apply", "invoke"], args: [key, existing])
        if computed.kind == DVKind.object && computed.ref == 0 {
            if let index = state.entries.firstIndex(where: { DVLSupport.valuesEqual(vm, $0.key, key) }) { state.entries.remove(at: index) }
            return .nullObject
        }
        DVLCollections.setEntry(vm, receiver, key: key, value: computed)
        return computed
    case "compute":
        let key = args.first ?? .nullObject
        let mapper = args.count > 1 ? args[1] : .nullObject
        let existing = DVLCollections.lookup(vm, receiver, key: key) ?? .nullObject
        guard mapper.kind == DVKind.object, mapper.ref != 0 else { return existing }
        let computed = try DVLInvoke.callMethod(vm, mapper.ref, methods: ["apply", "invoke"], args: [key, existing])
        if computed.kind == DVKind.object && computed.ref == 0 {
            if let index = state.entries.firstIndex(where: { DVLSupport.valuesEqual(vm, $0.key, key) }) { state.entries.remove(at: index) }
            return .nullObject
        }
        DVLCollections.setEntry(vm, receiver, key: key, value: computed)
        return computed
    case "merge":
        let key = args.first ?? .nullObject
        let value = args.count > 1 ? args[1] : .nullObject
        let remapper = args.count > 2 ? args[2] : .nullObject
        if let existing = DVLCollections.lookup(vm, receiver, key: key), remapper.kind == DVKind.object, remapper.ref != 0 {
            let merged = try DVLInvoke.callMethod(vm, remapper.ref, methods: ["apply", "invoke"], args: [existing, value])
            DVLCollections.setEntry(vm, receiver, key: key, value: merged)
            return merged
        }
        if value.kind == DVKind.object && value.ref == 0 { return .nullObject }
        DVLCollections.setEntry(vm, receiver, key: key, value: value)
        return value
    case "replace":
        if args.count >= 2 {
            let key = args[0]
            if DVLCollections.lookup(vm, receiver, key: key) == nil { return .nullObject }
            DVLCollections.setEntry(vm, receiver, key: key, value: args[1])
            return DVLCollections.lookup(vm, receiver, key: key) ?? .nullObject
        }
        let key = args.first ?? .nullObject
        guard let existing = DVLCollections.lookup(vm, receiver, key: key) else { return .nullObject }
        DVLCollections.setEntry(vm, receiver, key: key, value: args.count > 1 ? args[1] : .nullObject)
        return existing
    case "children":
        return .object(0)
    case "clone":
        let copy = DVLCollections.newMap(vm)
        DVLCollections.attachEntries(vm, copy, entries: state.entries)
        return .object(copy)
    case "equals":
        guard let other = args.first, other.kind == DVKind.object, other.ref != 0 else { return .bool(state.entries.isEmpty) }
        let otherEntries = DVLCollections.mapEntries(vm, other.ref)
        guard otherEntries.count == state.entries.count else { return .bool(false) }
        for entry in state.entries {
            guard let otherValue = otherEntries.first(where: { DVLSupport.valuesEqual(vm, $0.key, entry.key) })?.value else { return .bool(false) }
            if !DVLSupport.valuesEqual(vm, entry.value, otherValue) { return .bool(false) }
        }
        return .bool(true)
    case "hashCode":
        var hash = 0
        for entry in state.entries {
            hash = hash &+ Int(entry.key.intValue) ^ Int(entry.value.intValue)
        }
        return .int32(Int32(truncatingIfNeeded: hash))
    case "toString":
        return .object(vm.newString(DVLSupport.describe(vm, .object(receiver))))
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Iterator / Entry

private func dvlHandleIterator(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if let existing: DVLIteratorState = vm.nativeObject(for: receiver) {
        return try dvlIteratorOperation(vm, existing, method, args)
    }
    let state = DVLIteratorState()
    if method == "<init>" {
        if let first = args.first, first.kind == DVKind.object, first.ref != 0 {
            state.items = DVLCollections.elements(vm, first.ref)
        }
        vm.setNativeObject(state, for: receiver)
        return .void
    }
    vm.setNativeObject(state, for: receiver)
    return try dvlIteratorOperation(vm, state, method, args)
}

private func dvlIteratorOperation(_ vm: DalvikVM, _ state: DVLIteratorState, _ method: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "hasNext":
        return .bool(state.index < state.items.count)
    case "next":
        guard state.index < state.items.count else { throw DalvikError.runtime("Itération terminée.") }
        let value = state.items[state.index]
        state.index += 1
        return value
    case "nextInt":
        guard state.index < state.items.count else { throw DalvikError.runtime("Itération terminée.") }
        let value = state.items[state.index]
        state.index += 1
        return .int32(value.intValue)
    case "nextLong":
        guard state.index < state.items.count else { throw DalvikError.runtime("Itération terminée.") }
        let value = state.items[state.index]
        state.index += 1
        return .long(value.longValue)
    case "remove":
        if state.index > 0, state.index <= state.items.count {
            state.index -= 1
            state.items.remove(at: state.index)
        }
        return .void
    case "hasPrevious":
        return .bool(state.index > 0)
    case "previous":
        guard state.index > 0 else { throw DalvikError.runtime("Itération terminée.") }
        state.index -= 1
        return state.items[state.index]
    case "nextIndex":
        return .int32(Int32(state.index))
    case "previousIndex":
        return .int32(Int32(state.index - 1))
    case "set":
        guard state.index > 0, state.index <= state.items.count else { return .void }
        state.items[state.index - 1] = args.first ?? .nullObject
        return .void
    case "add":
        state.items.insert(args.first ?? .nullObject, at: min(state.index, state.items.count))
        state.index += 1
        return .void
    case "forEachRemaining":
        guard let consumer = args.first, consumer.kind == DVKind.object, consumer.ref != 0 else { return .void }
        while state.index < state.items.count {
            let item = state.items[state.index]
            state.index += 1
            _ = try DVLInvoke.callMethod(vm, consumer.ref, methods: ["accept", "invoke"], args: [item])
        }
        return .void
    default:
        throw DalvikError.methodNotFound("Iterator->\(method)")
    }
}

private func dvlHandleMapEntry(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if let existing: DVLMapEntryState = vm.nativeObject(for: receiver) {
        switch method {
        case "getKey": return existing.key
        case "getValue": return existing.value
        case "setValue":
            let previous = existing.value
            existing.value = args.first ?? .nullObject
            return previous
        case "toString":
            return .object(vm.newString("\(DVLSupport.describe(vm, existing.key))=\(DVLSupport.describe(vm, existing.value))"))
        case "equals":
            guard let other = args.first, DVLSupport.asRef(other) != 0, let otherState: DVLMapEntryState = vm.nativeObject(for: DVLSupport.asRef(other)) else { return .bool(false) }
            return .bool(DVLSupport.valuesEqual(vm, existing.key, otherState.key) && DVLSupport.valuesEqual(vm, existing.value, otherState.value))
        case "hashCode":
            return .int32(Int32(truncatingIfNeeded: Int(existing.key.intValue) ^ Int(existing.value.intValue)))
        default:
            throw DalvikError.methodNotFound("Map.Entry->\(method)")
        }
    }
    return try dvlHandleObjectMethods(vm, method, signature, receiver, args)
}

// MARK: - java.util.Collections static helpers

private func dvlHandleCollectionsStatic(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "emptyList":
        return .object(DVLCollections.newList(vm))
    case "emptySet":
        return .object(DVLCollections.newSet(vm))
    case "emptyMap":
        return .object(DVLCollections.newMap(vm))
    case "emptyIterator", "emptyEnumeration":
        return .object(DVLCollections.newIterator(vm, items: []))
    case "singletonList", "singleton":
        return .object(DVLCollections.newList(vm, [args.first ?? .nullObject]))
    case "singletonMap":
        let mapRef = DVLCollections.newMap(vm)
        DVLCollections.setEntry(vm, mapRef, key: args.first ?? .nullObject, value: args.count > 1 ? args[1] : .nullObject)
        return .object(mapRef)
    case "nCopies":
        let count = max(0, Int(DVLSupport.int(args, 0)))
        let value = args.count > 1 ? args[1] : .nullObject
        return .object(DVLCollections.newList(vm, Array(repeating: value, count: min(count, 1_000_000))))
    case "unmodifiableList", "unmodifiableSet", "unmodifiableMap", "unmodifiableCollection", "synchronizedList", "synchronizedSet", "synchronizedMap", "synchronizedCollection", "checkedList", "checkedSet", "checkedMap", "checkedCollection":
        return args.first ?? .nullObject
    case "sort":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .void }
        let state = DVLCollections.listState(vm, listValue.ref)
        var items = state.items
        if args.count > 1, args[1].kind == DVKind.object, args[1].ref != 0 {
            try DVLCollections.comparatorSort(vm, &items, comparator: args[1].ref)
        } else {
            DVLCollections.naturalSort(vm, &items)
        }
        state.items = items
        DVLCollections.syncJvmListBacking(vm, listValue.ref, state.items)
        return .void
    case "reverse":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .void }
        let state = DVLCollections.listState(vm, listValue.ref)
        state.items.reverse()
        DVLCollections.syncJvmListBacking(vm, listValue.ref, state.items)
        return .void
    case "swap":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .void }
        let state = DVLCollections.listState(vm, listValue.ref)
        let first = Int(DVLSupport.int(args, 1))
        let second = Int(DVLSupport.int(args, 2))
        guard first >= 0, second >= 0, first < state.items.count, second < state.items.count else {
            throw DalvikError.runtime("Index de permutation invalide.")
        }
        state.items.swapAt(first, second)
        DVLCollections.syncJvmListBacking(vm, listValue.ref, state.items)
        return .void
    case "shuffle":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .void }
        let state = DVLCollections.listState(vm, listValue.ref)
        state.items.shuffle()
        DVLCollections.syncJvmListBacking(vm, listValue.ref, state.items)
        return .void
    case "frequency":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .int32(0) }
        let items = DVLCollections.elements(vm, listValue.ref)
        let wanted = args.count > 1 ? args[1] : .nullObject
        return .int32(Int32(items.filter { DVLSupport.valuesEqual(vm, $0, wanted) }.count))
    case "fill":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .void }
        let state = DVLCollections.listState(vm, listValue.ref)
        let value = args.count > 1 ? args[1] : .nullObject
        state.items = Array(repeating: value, count: state.items.count)
        DVLCollections.syncJvmListBacking(vm, listValue.ref, state.items)
        return .void
    case "copy":
        guard args.count >= 2, args[0].kind == DVKind.object, args[0].ref != 0, args[1].kind == DVKind.object, args[1].ref != 0 else { return .void }
        let destination = DVLCollections.listState(vm, args[1].ref)
        let source = DVLCollections.elements(vm, args[0].ref)
        if destination.items.count >= source.count {
            for (index, item) in source.enumerated() { destination.items[index] = item }
        }
        DVLCollections.syncJvmListBacking(vm, args[1].ref, destination.items)
        return .void
    case "addAll":
        guard let target = args.first, target.kind == DVKind.object, target.ref != 0 else { return .bool(false) }
        let state = DVLCollections.listState(vm, target.ref)
        var changed = false
        for value in args.dropFirst() {
            if value.kind == DVKind.object, value.ref != 0, vm.isArray(value.ref) {
                for item in DVLCollections.elements(vm, value.ref) {
                    state.items.append(item)
                    changed = true
                }
            } else {
                state.items.append(value)
                changed = true
            }
        }
        if changed { DVLCollections.syncJvmListBacking(vm, target.ref, state.items) }
        return .bool(changed)
    case "min", "max":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else {
            throw DalvikError.runtime("Collection vide.")
        }
        let items = DVLCollections.elements(vm, listValue.ref)
        guard let first = items.first else { throw DalvikError.runtime("Collection vide.") }
        var best = first
        let findMax = method == "max"
        for item in items.dropFirst() {
            if args.count > 1, args[1].kind == DVKind.object, args[1].ref != 0 {
                let result = try DVLInvoke.callMethod(vm, args[1].ref, methods: ["compare", "invoke"], args: [best, item])
                if findMax ? result.intValue < 0 : result.intValue > 0 { best = item }
            } else {
                let comparison = DVLSupport.compareValues(vm, best, item)
                if findMax ? comparison < 0 : comparison > 0 { best = item }
            }
        }
        return best
    case "binarySearch":
        guard let listValue = args.first, listValue.kind == DVKind.object, listValue.ref != 0 else { return .int32(-1) }
        let items = DVLCollections.elements(vm, listValue.ref)
        let wanted = args.count > 1 ? args[1] : .nullObject
        let index = items.firstIndex(where: { DVLSupport.valuesEqual(vm, $0, wanted) }) ?? -1
        return .int32(Int32(index))
    case "list":
        let count = max(0, Int(DVLSupport.int(args, 0)))
        let value = args.count > 1 ? args[1] : .nullObject
        return .object(DVLCollections.newList(vm, Array(repeating: value, count: min(count, 1_000_000))))
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

extension DVLCollections {
    static func attachEntries(_ vm: DalvikVM, _ mapRef: UInt32, entries: [(key: DVValue, value: DVValue)]) {
        let state = mapState(vm, mapRef)
        state.entries = entries
    }
}
