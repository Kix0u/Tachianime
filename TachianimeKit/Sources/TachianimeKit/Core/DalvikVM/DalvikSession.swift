import CDalvikVM
import CryptoKit
import Foundation

struct DalvikValidation: Sendable {
    var metadata: ExtensionMetadata
    var packageName: String
    var sourceName: String
    var sources: [RepositorySource]
    var versionName: String?
    var versionCode: Int?
}

private struct DalvikMethodInfo {
    let name: String
    let signature: String
    let flags: Int32

    /// True when the method carries executable bytecode in the extension DEX
    /// (neither abstract nor native).
    var isExecutable: Bool {
        (flags & 0x0400) == 0 && (flags & 0x0100) == 0
    }
}

private struct DalvikClassInfo {
    let dex: OpaquePointer
    let index: Int32
    let descriptor: String
    let superDescriptor: String?
    let flags: Int32
    let interfaces: [String]
    let methods: [DalvikMethodInfo]

    var isAbstract: Bool { (flags & 0x0400) != 0 }
    var isInterface: Bool { (flags & 0x0200) != 0 }
}

private struct DalvikSourceSummary {
    let descriptor: String
    let name: String
    let lang: String
    let baseUrl: String
    let supportsLatest: Bool
    let sourceId: String
}

private enum DalvikFilterKind {
    case header
    case separator
    case group
    case text
    case checkBox
    case triState
    case select
    case sort
    case multiSelect
}

private struct DalvikFilterHandle {
    let id: String
    let ref: UInt32
    let kind: DalvikFilterKind
    let name: String
    let definition: FilterDefinition
}

private enum DalvikPageKind {
    case popular
    case latest
    case search
}

/// Serial executor used by one extension session. Work runs on a dedicated Foundation
/// thread whose stack is explicitly raised to 4 MiB: GCD worker threads on iOS default to
/// about 512 KiB, which is too small for deep Kotlin coroutine state machines crossed with
/// the Swift <-> JVM shim bridge and causes a stack overflow (SIGBUS).
final class ExtensionSerialQueue: @unchecked Sendable {
    static let workerStackSize = 4 * 1024 * 1024

    private let condition = NSCondition()
    private var pending: [() -> Void] = []
    private var head = 0
    private var stopped = false

    init(label: String) {
        let worker = Thread { [weak self] in
            self?.run()
        }
        worker.name = label
        worker.qualityOfService = .userInitiated
        worker.stackSize = Self.workerStackSize
        worker.start()
    }

    deinit {
        shutdown()
    }

    /// Stops the worker after its current job. Does not join, so it is safe to call from
    /// any thread (including the worker itself) and never blocks teardown.
    func shutdown() {
        condition.lock()
        stopped = true
        pending.removeAll()
        head = 0
        condition.broadcast()
        condition.unlock()
    }

    /// Enqueues a job in FIFO order. The job runs later on the dedicated worker thread.
    func submit(_ work: @escaping () -> Void) {
        condition.lock()
        if stopped {
            condition.unlock()
            return
        }
        pending.append(work)
        condition.signal()
        condition.unlock()
    }

    private func run() {
        while true {
            condition.lock()
            while head >= pending.count && !stopped {
                condition.wait()
            }
            if stopped {
                condition.unlock()
                return
            }
            let work = pending[head]
            head += 1
            if head > 64 && head * 2 >= pending.count {
                pending.removeFirst(head)
                head = 0
            }
            condition.unlock()
            work()
        }
    }
}

/// One isolated bjvm VM session bound to one installed APK extension. All work runs on `queue`.
final class DalvikSession: @unchecked Sendable {
    let extensionId: String
    let signature: String
    let queue: ExtensionSerialQueue

    private let database: AppDatabase
    private let expectedPackage: String?
    private let apkData: Data?
    private let apkRelativePath: String?

    private var registry: DalvikShimRegistry?
    private var host: DalvikShimHost?
    private var vm: DalvikVM?
    private var extractedAPK: ExtractedAPK?
    /// The C inspection parser keeps raw pointers into the DEX image, so each inspected
    /// image lives in an owned buffer that is released with its parser handle.
    private var inspectDexes: [(dex: OpaquePointer, buffer: UnsafeMutableRawPointer)] = []
    private var classes: [String: DalvikClassInfo] = [:]
    private var sourceRefs: [UInt32] = []
    private var sourceRef: UInt32 = 0
    private var sourceSummary: DalvikSourceSummary?
    private var filterHandles: [DalvikFilterHandle] = []
    private var topLevelFilterRefs: [UInt32] = []
    private var filtersLoaded = false
    private var cachedMetadata: ExtensionMetadata?
    private var cachedSourceHeaders: [String: String]?
    private var ready = false

    init(
        extensionId: String,
        packageHint: String?,
        apkData: Data?,
        apkRelativePath: String?,
        signature: String,
        database: AppDatabase
    ) {
        self.extensionId = extensionId
        self.expectedPackage = packageHint
        self.apkData = apkData
        self.apkRelativePath = apkRelativePath
        self.signature = signature
        self.database = database
        let safeLabel = String(extensionId.map { character in
            character.isLetter || character.isNumber ? character : "_"
        })
        self.queue = ExtensionSerialQueue(label: "app.tachianime.dalvik.\(safeLabel)")
    }

    deinit {
        queue.shutdown()
        for item in inspectDexes {
            dv_dex_free(item.dex)
            item.buffer.deallocate()
        }
    }

    // MARK: Engine lifecycle

    private func ensureReady() throws {
        if ready { return }
        do {
            try buildEngine()
            ready = true
        } catch {
            resetEngine()
            throw error
        }
    }

    private func resetEngine() {
        sourceRef = 0
        sourceRefs = []
        sourceSummary = nil
        filterHandles = []
        topLevelFilterRefs = []
        filtersLoaded = false
        cachedMetadata = nil
        cachedSourceHeaders = nil
        extractedAPK = nil
        classes.removeAll()
        for item in inspectDexes {
            dv_dex_free(item.dex)
            item.buffer.deallocate()
        }
        inspectDexes.removeAll()
        vm = nil
        registry = nil
        host = nil
        ready = false
    }

    private func requireVM() throws -> DalvikVM {
        guard let vm else {
            throw DalvikError.runtime("Moteur JVM bjvm non initialisé.")
        }
        return vm
    }

    private func requireHost() throws -> DalvikShimHost {
        guard let host else {
            throw DalvikError.runtime("Hôte JVM non initialisé.")
        }
        return host
    }

    private func loadAPKData() throws -> Data {
        if let apkData { return apkData }
        guard let apkRelativePath, let url = DalvikExtensionStorage.apkURL(relativePath: apkRelativePath) else {
            throw DalvikError.invalidAPK("archive APK introuvable pour \(extensionId).")
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw DalvikError.invalidAPK("lecture de l'archive impossible (\(error.localizedDescription)).")
        }
    }

    private func buildEngine() throws {
        let data = try loadAPKData()
        let extracted = try ApkExtractor.extract(from: data)
        let registry = DalvikShimRegistry()
        let host = DalvikShimHost(
            database: database,
            extensionId: extensionId,
            i18n: extracted.i18n,
            iconData: extracted.iconData
        )
        let vm = try DalvikVM(registry: registry)
        self.registry = registry
        self.host = host
        self.vm = vm
        self.extractedAPK = extracted
        installPlatformShims(registry: registry, host: host)
        installLanguageShims(registry: registry)
        installSourceShims(registry: registry, host: host)
        let dexImages = extracted.dexFiles.map { $0.data }
        // Inspect every classes*.dex image before translating so the main extension class
        // (ExtensionGenerated / SourceFactory) can be verified in the unified JAR.
        for file in extracted.dexFiles {
            let inspect = try Self.loadInspectDEX(file.data)
            inspectDexes.append((inspect.dex, inspect.buffer))
        }
        indexClasses()
        var mainDescriptors: [String] = []
        for descriptor in [findFactoryClass(), findSourceClass()].compactMap({ $0 }) where !mainDescriptors.contains(descriptor) {
            mainDescriptors.append(descriptor)
        }
        let cachedJar = try DexToClassConverter.ensureCachedJar(
            extensionId: extensionId,
            dexFiles: dexImages,
            requiredDescriptors: mainDescriptors
        )
        vm.setCachedJar(cachedJar.path)
        for file in extracted.dexFiles {
            try vm.addDEX(file.data)
        }
        let report = try DexToClassConverter.verifyTranslatedJar(
            jarURL: cachedJar,
            dexFiles: dexImages,
            requiredDescriptors: mainDescriptors
        )
        print("[Tachianime][jvm] \(extensionId) : \(report.classNames.count) classes, principale=\(report.resolvedMainClass ?? "?")")
        if !report.missingDeclaredClasses.isEmpty {
            throw DalvikError.invalidDEX(
                "classes DEX absentes du JAR traduit : \(report.missingDeclaredClasses.joined(separator: ", "))"
            )
        }
        if !report.missingSuperChain.isEmpty {
            throw DalvikError.invalidDEX(
                "superclasses DEX absentes du JAR traduit : \(report.missingSuperChain.joined(separator: ", "))"
            )
        }
        try prepareSource()
    }

    private static func loadInspectDEX(_ data: Data) throws -> (dex: OpaquePointer, buffer: UnsafeMutableRawPointer) {
        let size = data.count
        let byteCount = max(size, 1)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<UInt8>.alignment)
        let bytes = buffer.bindMemory(to: UInt8.self, capacity: byteCount)
        if size > 0 {
            data.copyBytes(to: bytes, count: size)
        }
        var dex: OpaquePointer?
        var errorBuffer = [CChar](repeating: 0, count: 4096)
        let status = errorBuffer.withUnsafeMutableBufferPointer { errorPointer -> Int32 in
            dv_dex_load(UnsafePointer(bytes), size, &dex, errorPointer.baseAddress, errorPointer.count)
        }
        guard status == 0, let dex else {
            buffer.deallocate()
            let text = errorBuffer.withUnsafeBufferPointer { pointer -> String in
                guard let base = pointer.baseAddress else { return "" }
                return String(cString: base)
            }
            throw DalvikError.invalidDEX(text.isEmpty ? "fichier DEX illisible." : text)
        }
        return (dex, buffer)
    }

    // MARK: DEX inspection

    private func indexClasses() {
        classes.removeAll()
        for item in inspectDexes {
            let count = Int(dv_dex_class_count(item.dex))
            for index in 0..<count {
                let classIndex = Int32(index)
                guard let descriptorPointer = dv_dex_class_descriptor(item.dex, classIndex) else { continue }
                let descriptor = String(cString: descriptorPointer)
                if classes[descriptor] != nil { continue }
                let superDescriptor: String?
                if let pointer = dv_dex_class_super(item.dex, classIndex) {
                    superDescriptor = String(cString: pointer)
                } else {
                    superDescriptor = nil
                }
                let flags = dv_dex_class_flags(item.dex, classIndex)
                var interfaces: [String] = []
                let interfaceCount = Int(dv_dex_class_interface_count(item.dex, classIndex))
                for interfaceIndex in 0..<interfaceCount {
                    if let pointer = dv_dex_class_interface(item.dex, classIndex, Int32(interfaceIndex)) {
                        interfaces.append(String(cString: pointer))
                    }
                }
                var methods: [DalvikMethodInfo] = []
                let methodCount = Int(dv_dex_class_method_count(item.dex, classIndex))
                for methodIndex in 0..<methodCount {
                    let name = dv_dex_class_method_name(item.dex, classIndex, Int32(methodIndex)).map { String(cString: $0) } ?? ""
                    let signature = dv_dex_class_method_sig(item.dex, classIndex, Int32(methodIndex)).map { String(cString: $0) } ?? ""
                    let methodFlags = dv_dex_class_method_flags(item.dex, classIndex, Int32(methodIndex))
                    methods.append(DalvikMethodInfo(name: name, signature: signature, flags: methodFlags))
                }
                classes[descriptor] = DalvikClassInfo(
                    dex: item.dex,
                    index: classIndex,
                    descriptor: descriptor,
                    superDescriptor: superDescriptor,
                    flags: flags,
                    interfaces: interfaces,
                    methods: methods
                )
            }
        }
    }

    private func superChain(of descriptor: String) -> [String] {
        var result: [String] = []
        var current: String? = descriptor
        var visited = Set<String>()
        while let name = current, visited.insert(name).inserted, result.count < 64 {
            result.append(name)
            if let info = classes[name], let parent = info.superDescriptor, !parent.isEmpty {
                current = parent
            } else {
                current = nil
            }
        }
        return result
    }

    private func interfaceClosure(of descriptor: String, into set: inout Set<String>) {
        var visited = Set<String>()
        var stack: [String] = [descriptor]
        while let name = stack.popLast() {
            guard visited.insert(name).inserted else { continue }
            guard let info = classes[name] else { continue }
            for interfaceName in info.interfaces where set.insert(interfaceName).inserted {
                stack.append(interfaceName)
            }
            if let parent = info.superDescriptor, !parent.isEmpty {
                stack.append(parent)
            }
        }
    }

    private func allDescriptors(of descriptor: String) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for name in superChain(of: descriptor) where seen.insert(name).inserted {
            ordered.append(name)
        }
        var interfaces = Set<String>()
        interfaceClosure(of: descriptor, into: &interfaces)
        for name in interfaces.sorted() where seen.insert(name).inserted {
            ordered.append(name)
        }
        return ordered
    }

    private func dexMethod(classDesc: String, name: String, signature: String?) -> DalvikMethodInfo? {
        for descriptor in allDescriptors(of: classDesc) {
            guard let info = classes[descriptor] else { continue }
            for method in info.methods where method.name == name {
                if let signature, method.signature != signature { continue }
                return method
            }
        }
        return nil
    }

    private func classDeclaresAny(_ descriptor: String, names: [String]) -> Bool {
        for name in allDescriptors(of: descriptor) {
            guard let info = classes[name] else { continue }
            if info.methods.contains(where: { names.contains($0.name) }) {
                return true
            }
        }
        return false
    }

    private func packageClassPrefix(_ package: String?) -> String {
        guard let package, !package.isEmpty else { return "" }
        return "L" + package.replacingOccurrences(of: ".", with: "/") + "/"
    }

    // MARK: Source discovery

    /// Public SDK interfaces that identify a source or a factory independently of
    /// any R8 class renaming.
    private static let sdkSourceInterfaces: [String] = [
        SourceABI.animeSource,
        SourceABI.animeCatalogueSource,
        SourceABI.configurableAnimeSource
    ]

    private static let sdkFactoryInterfaces: [String] = [
        SourceABI.animeSourceFactory,
        SourceABI.sourceFactory
    ]

    /// Public SDK base classes supplied by the host. Their implemented interfaces
    /// are not present in the DEX metadata, so reaching one of these descriptors
    /// is equivalent to implementing the public SDK source interfaces.
    private static let sdkBaseSourceClasses: [String] = [
        SourceABI.animeHttpSource,
        SourceABI.parsedAnimeHttpSource,
        SourceABI.httpAnimeSource,
        SourceABI.resolvableAnimeSource,
        SourceABI.legacyParsedSource
    ]

    private func sdkConforms(_ descriptor: String, interfaces: [String], baseClasses: [String]) -> Bool {
        let all = allDescriptors(of: descriptor)
        return all.contains { candidate in
            interfaces.contains(candidate) || baseClasses.contains(candidate)
        }
    }

    private func findFactoryClass() -> String? {
        let packagePrefix = packageClassPrefix(expectedPackage)
        var scored: [(score: Int, descriptor: String)] = []
        for info in classes.values {
            guard !info.isAbstract, !info.isInterface, !info.descriptor.hasPrefix("[") else { continue }
            let all = allDescriptors(of: info.descriptor)
            let creates = info.methods.contains { $0.name == "createSources" && $0.isExecutable }
            let implementsFactory = all.contains { Self.sdkFactoryInterfaces.contains($0) }
            guard creates || implementsFactory else { continue }
            var score = 0
            if creates { score += 4 }
            if all.contains(SourceABI.animeSourceFactory) {
                score += 5
            } else if all.contains(SourceABI.sourceFactory) {
                score += 3
            }
            if !packagePrefix.isEmpty, info.descriptor.hasPrefix(packagePrefix) { score += 8 }
            if info.descriptor.contains("$") { score -= 2 }
            scored.append((score, info.descriptor))
        }
        return scored.sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.descriptor < rhs.descriptor
        }.first?.descriptor
    }

    private func findSourceClass() -> String? {
        let packagePrefix = packageClassPrefix(expectedPackage)
        let highLevelNames: Set<String> = [
            "getPopularAnime", "fetchPopularAnime", "getLatestUpdates", "getLatestAnime",
            "fetchLatestUpdates", "fetchLatestAnime", "getSearchAnime", "fetchSearchAnime",
            "getAnimeDetails", "fetchAnimeDetails", "getEpisodeList", "fetchEpisodeList",
            "getVideoList", "fetchVideoList"
        ]
        let metadataGetterNames: Set<String> = ["getName", "getLang", "getBaseUrl", "getId", "getVersionId"]
        let legacyRequestNames: Set<String> = [
            "popularAnimeRequest", "popularAnimeParse", "latestUpdatesRequest", "latestUpdatesParse",
            "latestAnimeRequest", "latestAnimeParse", "searchAnimeRequest", "searchAnimeParse"
        ]
        var scored: [(score: Int, descriptor: String)] = []
        for info in classes.values {
            guard !info.isAbstract, !info.isInterface, !info.descriptor.hasPrefix("[") else { continue }
            let all = allDescriptors(of: info.descriptor)
            if all.contains(where: { Self.sdkFactoryInterfaces.contains($0) }) { continue }
            if info.methods.contains(where: { $0.name == "createSources" && $0.isExecutable }) { continue }
            guard sdkConforms(info.descriptor, interfaces: Self.sdkSourceInterfaces, baseClasses: Self.sdkBaseSourceClasses) else { continue }
            var score = 0
            if !packagePrefix.isEmpty, info.descriptor.hasPrefix(packagePrefix) { score += 8 }
            if info.descriptor.contains("$") { score -= 3 }
            let ownNames = Set(info.methods.filter { $0.isExecutable }.map { $0.name })
            let declaresHighLevel = !ownNames.isDisjoint(with: highLevelNames)
            let declaresMetadata = !ownNames.isDisjoint(with: metadataGetterNames)
            let declaresLegacyRequest = !ownNames.isDisjoint(with: legacyRequestNames)
            if declaresHighLevel { score += 6 }
            if declaresMetadata { score += 3 }
            if declaresLegacyRequest && !declaresHighLevel && !declaresMetadata { score -= 2 }
            scored.append((score, info.descriptor))
        }
        return scored.sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.descriptor < rhs.descriptor
        }.first?.descriptor
    }

    private func prepareSource() throws {
        let vm = try requireVM()
        if let factoryDescriptor = findFactoryClass() {
            do {
                let factoryRef = try vm.newInstance(factoryDescriptor)
                let signature = dexMethod(classDesc: factoryDescriptor, name: "createSources", signature: nil)?.signature ?? "()Ljava/util/List;"
                let result = try vm.invokeRef(receiver: factoryRef, method: "createSources", signature: signature)
                if result.kind == DVKind.object, result.ref != 0 {
                    let refs = try objectRefs(from: result.ref).filter { $0 != 0 }
                    if let first = refs.first {
                        sourceRefs = refs
                        sourceRef = first
                        return
                    }
                }
            } catch {
                // Fall through to direct source discovery when a concrete source exists.
                if findSourceClass() == nil {
                    throw DalvikError.runtime("instanciation de \(factoryDescriptor) impossible (\(Self.reason(of: error)))")
                }
            }
        }
        if let sourceDescriptor = findSourceClass() {
            do {
                let ref = try vm.newInstance(sourceDescriptor)
                sourceRefs = [ref]
                sourceRef = ref
                return
            } catch {
                throw DalvikError.runtime("instanciation de \(sourceDescriptor) impossible (\(Self.reason(of: error)))")
            }
        }
        throw DalvikError.classNotFound("aucune source d'animés instanciable dans le bytecode")
    }

    /// Human-readable cause of an engine error, without adding a second error prefix.
    private static func reason(of error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }

    // MARK: Source metadata

    private func readStringProperty(_ vm: DalvikVM, ref: UInt32, getter: String, field: String) -> String? {
        if let value = try? vm.invokeRef(receiver: ref, method: getter, signature: "()Ljava/lang/String;"),
           value.kind == DVKind.object, value.ref != 0, let text = vm.string(value.ref), !text.isEmpty {
            return text
        }
        if let text = vm.fieldString(ref, field), !text.isEmpty {
            return text
        }
        return nil
    }

    private func readSupportsLatest(_ vm: DalvikVM, ref: UInt32, descriptor: String) -> Bool {
        if dexMethod(classDesc: descriptor, name: "getSupportsLatest", signature: nil) != nil {
            if let value = try? vm.invokeRef(receiver: ref, method: "getSupportsLatest", signature: "()Z") {
                return value.boolValue
            }
        }
        if let value = vm.fieldValue(ref, "supportsLatest") {
            return value.boolValue
        }
        return classDeclaresAny(descriptor, names: [
            "latestUpdatesRequest", "latestAnimeRequest", "getLatestUpdates", "getLatestAnime",
            "fetchLatestAnime", "fetchLatestUpdates", "latestUpdatesSelector", "latestAnimeSelector",
            "latestUpdatesParse", "latestAnimeParse"
        ])
    }

    /// Deterministic 64-bit source identifier of `AnimeHttpSource`:
    /// first 8 bytes (big-endian) of MD5(`"${name.lowercase()}/$lang/$versionId"`), sign bit cleared.
    static func generatedSourceId(name: String, lang: String, versionId: Int) -> Int64 {
        let key = "\(name.lowercased())/\(lang)/\(versionId)"
        let digest = Array(Insecure.MD5.hash(data: Data(key.utf8)))
        var value: UInt64 = 0
        for byte in digest.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        return Int64(value & 0x7FFF_FFFF_FFFF_FFFF)
    }

    private func readVersionId(_ vm: DalvikVM, ref: UInt32) -> Int {
        if let value = try? vm.invokeRef(receiver: ref, method: "getVersionId", signature: "()I"), value.intValue > 0 {
            return Int(value.intValue)
        }
        if let value = vm.fieldValue(ref, "versionId"), value.intValue > 0 {
            return Int(value.intValue)
        }
        return 1
    }

    private func describeSource(_ ref: UInt32) throws -> DalvikSourceSummary {
        let vm = try requireVM()
        let descriptor = vm.className(ref) ?? ""
        let rawName = readStringProperty(vm, ref: ref, getter: "getName", field: "name") ?? ""
        let name = ExtensionNaming.sanitizeDisplayName(rawName)
        let lang = readStringProperty(vm, ref: ref, getter: "getLang", field: "lang") ?? ""
        let baseUrl = readStringProperty(vm, ref: ref, getter: "getBaseUrl", field: "baseUrl") ?? ""
        var sourceId = ""
        var resolvedId: Int64 = 0
        for signature in ["()J", "()I"] {
            if let value = try? vm.invokeRef(receiver: ref, method: "getId", signature: signature), value.longValue > 0 {
                resolvedId = value.longValue
                break
            }
        }
        if resolvedId == 0, !rawName.isEmpty {
            let versionId = readVersionId(vm, ref: ref)
            resolvedId = Self.generatedSourceId(name: rawName, lang: lang, versionId: versionId)
        }
        if resolvedId > 0 {
            sourceId = String(resolvedId)
        }
        let supports = readSupportsLatest(vm, ref: ref, descriptor: descriptor)
        return DalvikSourceSummary(
            descriptor: descriptor,
            name: name,
            lang: lang,
            baseUrl: baseUrl,
            supportsLatest: supports,
            sourceId: sourceId
        )
    }

    private func sourceMetadata() throws -> DalvikSourceSummary {
        if let sourceSummary { return sourceSummary }
        let summary = try describeSource(sourceRef)
        sourceSummary = summary
        return summary
    }

    // MARK: Public session operations

    func metadata() throws -> ExtensionMetadata {
        try ensureReady()
        if let cachedMetadata { return cachedMetadata }
        let info = try sourceMetadata()
        try ensureFiltersLoaded()
        let meta = ExtensionMetadata(
            id: extensionId,
            name: info.name,
            version: "1.0.0",
            lang: info.lang.isEmpty ? "all" : info.lang,
            baseUrl: info.baseUrl.isEmpty ? nil : info.baseUrl,
            supportsLatest: info.supportsLatest,
            filters: filterHandles.map { $0.definition }
        )
        cachedMetadata = meta
        return meta
    }

    func preferenceFields() throws -> [ExtensionPreferenceField] {
        try ensureReady()
        let vm = try requireVM()
        let host = try requireHost()
        let runtimeClass = vm.className(sourceRef) ?? ""
        guard hasExecutableMethod(classDesc: runtimeClass, name: "setupPreferenceScreen") else {
            return []
        }
        let screen = DalvikPreferencesSupport.makePreferenceScreen(vm, host: host)
        _ = try vm.invokeRef(
            receiver: sourceRef,
            method: "setupPreferenceScreen",
            signature: "(Landroidx/preference/PreferenceScreen;)V",
            args: [.object(screen)]
        )
        return DalvikPreferencesSupport.fields(from: screen, vm: vm)
    }

    func validate(expectedId: String?) throws -> DalvikValidation {
        try ensureReady()
        let refs = sourceRefs.filter { $0 != 0 }
        var summaries: [DalvikSourceSummary] = []
        for ref in refs {
            if let summary = try? describeSource(ref) {
                summaries.append(summary)
            }
        }
        guard let first = summaries.first else {
            throw DalvikError.classNotFound("aucune source instanciable dans l'archive")
        }
        let manifest = extractedAPK
        let manifestPackage = manifest?.packageName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manifestLabel = manifest?.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manifestVersionName = manifest?.versionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hintPackage = expectedPackage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackName = expectedId ?? extensionId
        let defaultName = !first.name.isEmpty ? first.name : (!manifestLabel.isEmpty ? manifestLabel : fallbackName)
        let name = defaultName
        do {
            try ensureFiltersLoaded()
        } catch {
            // Filters stay empty when the source does not expose them.
        }
        let meta = ExtensionMetadata(
            id: expectedId ?? name,
            name: name,
            version: manifestVersionName.isEmpty ? "1.0.0" : manifestVersionName,
            lang: first.lang.isEmpty ? "all" : first.lang,
            baseUrl: first.baseUrl.isEmpty ? nil : first.baseUrl,
            supportsLatest: first.supportsLatest,
            filters: filterHandles.map { $0.definition }
        )
        let repositorySources: [RepositorySource] = summaries.map { summary in
            RepositorySource(
                id: summary.sourceId,
                name: summary.name.isEmpty ? name : summary.name,
                lang: summary.lang.isEmpty ? nil : summary.lang,
                baseUrl: summary.baseUrl.isEmpty ? nil : summary.baseUrl
            )
        }
        let resolvedPackage: String
        if !manifestPackage.isEmpty {
            resolvedPackage = manifestPackage
        } else if !hintPackage.isEmpty {
            resolvedPackage = hintPackage
        } else {
            resolvedPackage = expectedId ?? meta.id
        }
        return DalvikValidation(
            metadata: meta,
            packageName: resolvedPackage,
            sourceName: name,
            sources: repositorySources,
            versionName: manifest?.versionName,
            versionCode: manifest?.versionCode
        )
    }

    func call(method: String, arguments: [JSONValue]) throws -> JSONValue {
        try ensureReady()
        switch method {
        case "popular":
            return try fetchAnimePage(kind: .popular, page: intArgument(arguments, 0) ?? 1)
        case "latest":
            return try fetchAnimePage(kind: .latest, page: intArgument(arguments, 0) ?? 1)
        case "search":
            let query = arguments.first?.stringValue ?? ""
            var filters: [String: String] = [:]
            if arguments.count > 1, let object = arguments[1].objectValue {
                for (key, value) in object {
                    if let text = value.stringValue {
                        filters[key] = text
                    }
                }
            }
            return try fetchAnimePage(kind: .search, page: intArgument(arguments, 2) ?? 1, query: query, filters: filters)
        case "details":
            return try fetchDetails(arguments.first?.objectValue ?? [:])
        case "episodes":
            return try fetchEpisodes(arguments.first?.objectValue ?? [:])
        case "videos":
            return try fetchVideos(argument: arguments.first?.objectValue ?? [:])
        case "recommendations":
            return .array([])
        default:
            throw DalvikError.unsupported("méthode \(method)")
        }
    }

    func fetchPopularAnime(page: Int) throws -> JSONValue {
        try ensureReady()
        return try fetchAnimePage(kind: .popular, page: page)
    }

    func fetchLatestUpdates(page: Int) throws -> JSONValue {
        try ensureReady()
        return try fetchAnimePage(kind: .latest, page: page)
    }

    func fetchSearchAnime(page: Int, query: String, filters: [String: String]) throws -> JSONValue {
        try ensureReady()
        return try fetchAnimePage(kind: .search, page: page, query: query, filters: filters)
    }

    func fetchAnimeDetails(argument: [String: JSONValue]) throws -> JSONValue {
        try ensureReady()
        return try fetchDetails(argument)
    }

    func fetchEpisodeList(argument: [String: JSONValue]) throws -> JSONValue {
        try ensureReady()
        return try fetchEpisodes(argument)
    }

    func fetchVideoList(argument: [String: JSONValue]) throws -> JSONValue {
        try ensureReady()
        return try fetchVideos(argument: argument)
    }

    private func intArgument(_ arguments: [JSONValue], _ index: Int) -> Int? {
        guard index < arguments.count else { return nil }
        if let value = arguments[index].intValue { return value }
        if let value = arguments[index].doubleValue { return Int(value) }
        return nil
    }

    // MARK: URL helpers

    private func absoluteURL(_ raw: String, baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return trimmed }
        if trimmed.hasPrefix("//") { return "https:" + trimmed }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return url.absoluteString
        }
        if baseUrl.isEmpty { return trimmed }
        let base = baseUrl.hasSuffix("/") ? baseUrl : baseUrl + "/"
        if trimmed.hasPrefix("/") {
            return baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + trimmed
        }
        if let baseURL = URL(string: base) {
            return URL(string: trimmed, relativeTo: baseURL)?.absoluteURL.absoluteString ?? trimmed
        }
        return trimmed
    }

    private func relativeURL(_ raw: String, baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return trimmed
        }
        if let base = URL(string: baseUrl), let baseHost = base.host?.lowercased(), url.host?.lowercased() == baseHost {
            var path = url.path
            if path.isEmpty { path = "/" }
            if let query = url.query { path += "?" + query }
            if let fragment = url.fragment { path += "#" + fragment }
            return path
        }
        return trimmed
    }

    // MARK: Collection helpers

    private func objectRefs(from ref: UInt32) throws -> [UInt32] {
        guard ref != 0 else { return [] }
        let vm = try requireVM()
        if vm.isArray(ref) {
            var result: [UInt32] = []
            for index in 0..<vm.arrayLength(ref) {
                let item = vm.arrayRef(ref, index)
                if item != 0 { result.append(item) }
            }
            return result
        }
        var primaryError: Error?
        do {
            let sizeValue = try vm.invokeRef(receiver: ref, method: "size", signature: "()I")
            let count = max(0, Int(sizeValue.intValue))
            var result: [UInt32] = []
            for index in 0..<count {
                var itemValue: DVValue?
                var getError: Error?
                for signature in ["(I)Ljava/lang/Object;", "(I)\(SourceABI.element)"] {
                    do {
                        itemValue = try vm.invokeRef(receiver: ref, method: "get", signature: signature, args: [.int(index)])
                        getError = nil
                        break
                    } catch {
                        getError = error
                    }
                }
                if let getError { throw getError }
                if let itemValue, itemValue.kind == DVKind.object, itemValue.ref != 0 {
                    result.append(itemValue.ref)
                }
            }
            return result
        } catch {
            primaryError = error
        }
        if let arrayValue = try? vm.invokeRef(receiver: ref, method: "toArray", signature: "()[Ljava/lang/Object;"),
           arrayValue.kind == DVKind.object, arrayValue.ref != 0 {
            return try objectRefs(from: arrayValue.ref)
        }
        if let iteratorValue = try? vm.invokeRef(receiver: ref, method: "iterator", signature: "()Ljava/util/Iterator;"),
           iteratorValue.kind == DVKind.object, iteratorValue.ref != 0 {
            var result: [UInt32] = []
            let iterator = iteratorValue.ref
            var guardCount = 0
            while guardCount < 50_000 {
                guardCount += 1
                guard let hasNext = try? vm.invokeRef(receiver: iterator, method: "hasNext", signature: "()Z"), hasNext.boolValue else { break }
                guard let next = try? vm.invokeRef(receiver: iterator, method: "next", signature: "()Ljava/lang/Object;"), next.kind == DVKind.object else { break }
                if next.ref != 0 { result.append(next.ref) }
            }
            return result
        }
        if let primaryError { throw primaryError }
        return []
    }

    // MARK: Anime pages

    private func fetchAnimePage(kind: DalvikPageKind, page: Int, query: String = "", filters: [String: String] = [:]) throws -> JSONValue {
        let vm = try requireVM()
        let baseUrl = try sourceMetadata().baseUrl
        let runtimeClass = vm.className(sourceRef) ?? ""
        let parseMethod: String
        switch kind {
        case .popular: parseMethod = "popularAnimeParse"
        case .latest: parseMethod = "latestUpdatesParse"
        case .search: parseMethod = "searchAnimeParse"
        }
        // High-level entry points first: Kotlin suspend method, then rx.Observable/Single.
        // The legacy request/parse pair is only used when neither high-level form exists
        // in the extension bytecode. Any error raised by an existing high-level method
        // propagates unchanged (no silent fallback capable of masking the real cause).
        if let direct = try fetchAnimePageHighLevel(kind: kind, page: page, query: query, filters: filters, runtimeClass: runtimeClass) {
            guard direct.kind == DVKind.object, direct.ref != 0 else {
                throw DalvikError.runtime("La source n'a pas renvoyé de page pour \(page).")
            }
            return try animePageJSON(from: direct.ref, baseUrl: baseUrl)
        }
        var requestRef: UInt32 = 0
        do {
            switch kind {
            case .popular:
                let value = try vm.invokeRef(receiver: sourceRef, method: "popularAnimeRequest", signature: "(I)\(SourceABI.request)", args: [.int(page)])
                requestRef = value.kind == DVKind.object ? value.ref : 0
            case .latest:
                let requestName: String
                if dexMethod(classDesc: runtimeClass, name: "latestUpdatesRequest", signature: nil) == nil,
                   dexMethod(classDesc: runtimeClass, name: "latestAnimeRequest", signature: nil) != nil {
                    requestName = "latestAnimeRequest"
                } else {
                    requestName = "latestUpdatesRequest"
                }
                let value = try vm.invokeRef(receiver: sourceRef, method: requestName, signature: "(I)\(SourceABI.request)", args: [.int(page)])
                requestRef = value.kind == DVKind.object ? value.ref : 0
            case .search:
                let filterList = try makeFilterList(with: filters)
                let value = try vm.invokeRef(
                    receiver: sourceRef,
                    method: "searchAnimeRequest",
                    signature: "(ILjava/lang/String;\(SourceABI.animeFilterList))\(SourceABI.request)",
                    args: [.int(page), .object(vm.newString(query)), .object(filterList)]
                )
                requestRef = value.kind == DVKind.object ? value.ref : 0
            }
        }
        guard requestRef != 0 else {
            throw DalvikError.runtime("La source n'a pas fourni de requête pour la page \(page).")
        }
        let responseRef = try DalvikPlatformSupport.executeRequest(vm, requestRef: requestRef)
        let parseSignature = "(\(SourceABI.response))\(SourceABI.animesPage)"
        var actualParseMethod = parseMethod
        if kind == .latest,
           dexMethod(classDesc: runtimeClass, name: "latestUpdatesParse", signature: nil) == nil,
           dexMethod(classDesc: runtimeClass, name: "latestAnimeParse", signature: nil) != nil {
            actualParseMethod = "latestAnimeParse"
        }
        let pageValue = try vm.invokeRef(receiver: sourceRef, method: actualParseMethod, signature: parseSignature, args: [.object(responseRef)])
        return try animePageJSON(from: pageValue.ref, baseUrl: baseUrl)
    }

    private func fetchAnimePageHighLevel(kind: DalvikPageKind, page: Int, query: String, filters: [String: String], runtimeClass: String) throws -> DVValue? {
        let vm = try requireVM()
        let suspendNames: [String]
        let observableNames: [String]
        var baseArgs: [DVValue]
        switch kind {
        case .popular:
            suspendNames = ["getPopularAnime"]
            observableNames = ["fetchPopularAnime"]
            baseArgs = [.int(page)]
        case .latest:
            suspendNames = ["getLatestUpdates", "getLatestAnime"]
            observableNames = ["fetchLatestUpdates", "fetchLatestAnime"]
            baseArgs = [.int(page)]
        case .search:
            suspendNames = ["getSearchAnime"]
            observableNames = ["fetchSearchAnime"]
            let filterList = try makeFilterList(with: filters)
            baseArgs = [.int(page), .object(vm.newString(query)), .object(filterList)]
        }
        return try invokeHighLevel(
            suspendNames: suspendNames,
            observableNames: observableNames,
            baseArgs: baseArgs,
            runtimeClass: runtimeClass
        )
    }

    /// Invokes a high-level source entry point with strict priority:
    /// 1. Kotlin `suspend` method (Continuation as last parameter),
    /// 2. `rx.Observable` / `rx.Single` `fetch*` method,
    /// 3. direct high-level method returning the value,
    /// 4. legacy request/parse (handled by callers when this returns nil).
    private func invokeHighLevel(
        suspendNames: [String],
        observableNames: [String],
        baseArgs: [DVValue],
        runtimeClass: String,
        argumentProvider: ((DalvikMethodInfo) -> [DVValue]?)? = nil
    ) throws -> DVValue? {
        let vm = try requireVM()

        // Phase 1: Kotlin suspend methods.
        for name in suspendNames {
            for method in dexMethods(classDesc: runtimeClass, name: name) {
                let params = parameterDescriptors(method.signature)
                guard params.count == baseArgs.count + 1, let last = params.last, last.contains("Continuation") else { continue }
                let args: [DVValue]
                if let argumentProvider {
                    guard let provided = argumentProvider(method), provided.count == baseArgs.count else { continue }
                    args = provided
                } else {
                    args = baseArgs
                }
                return try invokeSuspendHighLevel(name: name, method: method, baseArgs: args)
            }
        }

        // Phase 2: rx.Observable / rx.Single fetch methods.
        for name in observableNames {
            for method in dexMethods(classDesc: runtimeClass, name: name) {
                let params = parameterDescriptors(method.signature)
                guard params.count == baseArgs.count else { continue }
                let ret = returnDescriptor(of: method.signature)
                guard ret.hasPrefix("Lrx/Observable;") || ret.hasPrefix("Lrx/Single;") ||
                      ret.hasPrefix("Lrx/Maybe;") || ret.hasPrefix("Lrx/Flowable;") else { continue }
                let args: [DVValue]
                if let argumentProvider {
                    guard let provided = argumentProvider(method), provided.count == baseArgs.count else { continue }
                    args = provided
                } else {
                    args = baseArgs
                }
                return try invokeObservableHighLevel(name: name, method: method, baseArgs: args)
            }
        }

        // Phase 2b: direct high-level methods returning the result without a Continuation.
        for name in suspendNames + observableNames {
            for method in dexMethods(classDesc: runtimeClass, name: name) {
                let params = parameterDescriptors(method.signature)
                guard params.count == baseArgs.count else { continue }
                let ret = returnDescriptor(of: method.signature)
                guard !ret.hasPrefix("Lrx/") else { continue }
                let args: [DVValue]
                if let argumentProvider {
                    guard let provided = argumentProvider(method), provided.count == baseArgs.count else { continue }
                    args = provided
                } else {
                    args = baseArgs
                }
                let value = try vm.invokeRef(receiver: sourceRef, method: name, signature: method.signature, args: args)
                return try TachianimeContinuation.resolveDirect(vm: vm, value: value)
            }
        }

        // A high-level entry point is present in extension bytecode but none of its
        // signatures matched a supported form: never fall back silently to the legacy
        // request/parse pair when the extension provides its own override.
        for name in suspendNames + observableNames where !dexMethods(classDesc: runtimeClass, name: name).isEmpty {
            throw DalvikError.runtime("Surcharge \(name) de l'extension non prise en charge (signature incompatible).")
        }

        return nil
    }

    private func invokeSuspendHighLevel(name: String, method: DalvikMethodInfo, baseArgs: [DVValue]) throws -> DVValue {
        let vm = try requireVM()
        let continuation = TachianimeContinuation()
        let continuationRef = vm.newObject(SourceABI.continuation, native: continuation)
        guard continuationRef != 0 else {
            throw DalvikError.runtime("Impossible de créer la continuation pour \(name).")
        }
        var args = baseArgs
        args.append(.object(continuationRef))
        let raw = try vm.invokeRef(receiver: sourceRef, method: name, signature: method.signature, args: args)
        if TachianimeContinuation.isSuspendedSentinel(vm: vm, value: raw) {
            guard continuation.isResumed else {
                throw DalvikError.unsupported("la méthode suspendue \(name) n'a pas fourni de résultat.")
            }
            return try continuation.takeResult()
        }
        return try TachianimeContinuation.resolveDirect(vm: vm, value: raw)
    }

    private func invokeObservableHighLevel(name: String, method: DalvikMethodInfo, baseArgs: [DVValue]) throws -> DVValue {
        let vm = try requireVM()
        let raw = try vm.invokeRef(receiver: sourceRef, method: name, signature: method.signature, args: baseArgs)
        let normalized = try TachianimeContinuation.resolveDirect(vm: vm, value: raw)
        guard normalized.kind == DVKind.object, normalized.ref != 0 else {
            throw DalvikError.runtime("La source n'a pas renvoyé d'Observable pour \(name).")
        }
        let className = vm.className(normalized.ref) ?? ""
        if className.contains("Observable") || className.contains("Single") || className.contains("Maybe") || className.contains("Flowable") {
            return try extractRxValue(vm: vm, ref: normalized.ref, name: name)
        }
        return normalized
    }

    private func extractRxValue(vm: DalvikVM, ref: UInt32, name: String) throws -> DVValue {
        let className = vm.className(ref) ?? ""
        if className.contains("BlockingObservable") {
            for (extractName, signature) in [
                ("single", "()Ljava/lang/Object;"),
                ("first", "()Ljava/lang/Object;"),
                ("last", "()Ljava/lang/Object;")
            ] {
                if let value = try? vm.invokeRef(receiver: ref, method: extractName, signature: signature) {
                    return value
                }
            }
        }
        var lastError: Error?
        for (extractName, signature) in [
            ("blockingFirst", "()Ljava/lang/Object;"),
            ("blockingGet", "()Ljava/lang/Object;"),
            ("blockingSingle", "()Ljava/lang/Object;"),
            ("blockingLast", "()Ljava/lang/Object;")
        ] {
            do {
                return try vm.invokeRef(receiver: ref, method: extractName, signature: signature)
            } catch {
                lastError = error
            }
        }
        if let blocking = try? vm.invokeRef(receiver: ref, method: "toBlocking", signature: "()Lrx/observers/BlockingObservable;"),
           blocking.kind == DVKind.object, blocking.ref != 0 {
            for (extractName, signature) in [
                ("single", "()Ljava/lang/Object;"),
                ("first", "()Ljava/lang/Object;"),
                ("last", "()Ljava/lang/Object;")
            ] {
                if let value = try? vm.invokeRef(receiver: blocking.ref, method: extractName, signature: signature) {
                    return value
                }
            }
        }
        if let lastError { throw lastError }
        throw DalvikError.runtime("Impossible d'extraire la valeur de \(name).")
    }

    private func dexMethods(classDesc: String, name: String) -> [DalvikMethodInfo] {
        var result: [DalvikMethodInfo] = []
        var seen = Set<String>()
        for descriptor in allDescriptors(of: classDesc) {
            guard let info = classes[descriptor] else { continue }
            for method in info.methods where method.name == name && method.isExecutable {
                let key = descriptor + "|" + method.name + "|" + method.signature
                if seen.insert(key).inserted {
                    result.append(method)
                }
            }
        }
        return result
    }

    /// True when the extension DEX hierarchy declares executable bytecode for `name`.
    private func hasExecutableMethod(classDesc: String, name: String) -> Bool {
        !dexMethods(classDesc: classDesc, name: name).isEmpty
    }

    private func parameterDescriptors(_ signature: String) -> [String] {
        guard let open = signature.firstIndex(of: "("), let close = signature.firstIndex(of: ")"), open < close else { return [] }
        var result: [String] = []
        var index = signature.index(after: open)
        while index < close {
            let start = index
            while index < close, signature[index] == "[" {
                index = signature.index(after: index)
            }
            if index < close, signature[index] == "L" {
                guard let end = signature[index...].firstIndex(of: ";") else { break }
                index = signature.index(after: end)
            } else if index < close {
                index = signature.index(after: index)
            }
            result.append(String(signature[start..<index]))
        }
        return result
    }

    private func returnDescriptor(of signature: String) -> String {
        guard let close = signature.firstIndex(of: ")") else { return "V" }
        return String(signature[signature.index(after: close)...])
    }

    private func animePageJSON(from pageRef: UInt32, baseUrl: String) throws -> JSONValue {
        guard pageRef != 0 else {
            return .object(["anime": .array([]), "hasNextPage": .bool(false)])
        }
        let vm = try requireVM()
        var listRef = vm.fieldRef(pageRef, "animes")
        if listRef == 0,
           let value = try? vm.invokeRef(receiver: pageRef, method: "getAnimes", signature: "()Ljava/util/List;"),
           value.kind == DVKind.object {
            listRef = value.ref
        }
        var hasNext = false
        if let value = vm.fieldValue(pageRef, "hasNextPage") {
            hasNext = value.boolValue
        } else if let value = try? vm.invokeRef(receiver: pageRef, method: "getHasNextPage", signature: "()Z") {
            hasNext = value.boolValue
        }
        let refs = try objectRefs(from: listRef)
        var items: [JSONValue] = []
        for ref in refs {
            if let dto = animeJSON(from: ref, baseUrl: baseUrl, fallbackURL: nil, fallbackTitle: nil) {
                items.append(dto)
            }
        }
        return .object(["anime": .array(items), "hasNextPage": .bool(hasNext)])
    }

    // MARK: Details

    private func makeSAnimeRef(url: String, title: String, baseUrl: String) -> UInt32 {
        guard let vm else { return 0 }
        let ref = vm.newObject(SourceABI.sAnime)
        guard ref != 0 else { return 0 }
        vm.setFieldString(ref, "url", relativeURL(url, baseUrl: baseUrl))
        vm.setFieldString(ref, "title", title)
        vm.setFieldBool(ref, "initialized", true)
        return ref
    }

    private func fetchDetails(_ argument: [String: JSONValue]) throws -> JSONValue {
        let vm = try requireVM()
        let baseUrl = try sourceMetadata().baseUrl
        let url = argument["url"]?.stringValue ?? ""
        let title = argument["title"]?.stringValue ?? ""
        let animeRef = makeSAnimeRef(url: url, title: title, baseUrl: baseUrl)
        let runtimeClass = vm.className(sourceRef) ?? ""
        if let direct = try invokeHighLevel(
            suspendNames: ["getAnimeDetails"],
            observableNames: ["fetchAnimeDetails"],
            baseArgs: [.object(animeRef)],
            runtimeClass: runtimeClass
        ) {
            let value = resolvedDetailsValue(vm: vm, direct: direct, fallbackRef: animeRef)
            return try animeDetailsJSON(value, baseUrl: baseUrl, fallbackURL: url, fallbackTitle: title)
        }
        let requestValue = try vm.invokeRef(
            receiver: sourceRef,
            method: "animeDetailsRequest",
            signature: "(\(SourceABI.sAnime))\(SourceABI.request)",
            args: [.object(animeRef)]
        )
        guard requestValue.kind == DVKind.object, requestValue.ref != 0 else {
            throw DalvikError.runtime("La source n'a pas fourni de requête pour la fiche.")
        }
        let responseRef = try DalvikPlatformSupport.executeRequest(vm, requestRef: requestValue.ref)
        let parsed = try vm.invokeRef(
            receiver: sourceRef,
            method: "animeDetailsParse",
            signature: "(\(SourceABI.response))\(SourceABI.sAnime)",
            args: [.object(responseRef)]
        )
        return try animeDetailsJSON(parsed, baseUrl: baseUrl, fallbackURL: url, fallbackTitle: title)
    }

    private func resolvedDetailsValue(vm: DalvikVM, direct: DVValue, fallbackRef: UInt32) -> DVValue {
        if direct.kind == DVKind.object, direct.ref != 0 {
            let className = vm.className(direct.ref) ?? ""
            if className == "Lkotlin/Unit;" || className == "Ljava/lang/Void;" {
                return .object(fallbackRef)
            }
            return direct
        }
        return .object(fallbackRef)
    }

    private func animeDetailsJSON(_ value: DVValue, baseUrl: String, fallbackURL: String, fallbackTitle: String) throws -> JSONValue {
        if value.kind == DVKind.object, value.ref != 0,
           let dto = animeJSON(from: value.ref, baseUrl: baseUrl, fallbackURL: fallbackURL, fallbackTitle: fallbackTitle) {
            return dto
        }
        return .object([
            "url": .string(fallbackURL),
            "title": .string(fallbackTitle.isEmpty ? "Sans titre" : fallbackTitle)
        ])
    }

    // MARK: Episodes

    private func makeSEpisodeRef(url: String, title: String, number: Double, baseUrl: String) -> UInt32 {
        guard let vm else { return 0 }
        let ref = vm.newObject(SourceABI.sEpisode)
        guard ref != 0 else { return 0 }
        vm.setFieldString(ref, "url", relativeURL(url, baseUrl: baseUrl))
        vm.setFieldString(ref, "name", title)
        vm.setFieldFloat(ref, "episode_number", Float(number))
        return ref
    }

    private func fetchEpisodes(_ argument: [String: JSONValue]) throws -> JSONValue {
        let vm = try requireVM()
        let baseUrl = try sourceMetadata().baseUrl
        let url = argument["url"]?.stringValue ?? ""
        let title = argument["title"]?.stringValue ?? ""
        let animeRef = makeSAnimeRef(url: url, title: title, baseUrl: baseUrl)
        let runtimeClass = vm.className(sourceRef) ?? ""
        var listValue: DVValue?
        if let direct = try invokeHighLevel(
            suspendNames: ["getEpisodeList"],
            observableNames: ["fetchEpisodeList"],
            baseArgs: [.object(animeRef)],
            runtimeClass: runtimeClass
        ) {
            listValue = direct
        }
        if listValue == nil {
            let requestValue = try vm.invokeRef(
                receiver: sourceRef,
                method: "episodeListRequest",
                signature: "(\(SourceABI.sAnime))\(SourceABI.request)",
                args: [.object(animeRef)]
            )
            guard requestValue.kind == DVKind.object, requestValue.ref != 0 else {
                throw DalvikError.runtime("La source n'a pas fourni de requête pour les épisodes.")
            }
            let responseRef = try DalvikPlatformSupport.executeRequest(vm, requestRef: requestValue.ref)
            listValue = try vm.invokeRef(
                receiver: sourceRef,
                method: "episodeListParse",
                signature: "(\(SourceABI.response))\(SourceABI.list)",
                args: [.object(responseRef)]
            )
        }
        guard let listValue, listValue.kind == DVKind.object, listValue.ref != 0 else {
            return .array([])
        }
        let refs = try objectRefs(from: listValue.ref)
        var items: [JSONValue] = []
        for (index, ref) in refs.enumerated() {
            if let dto = episodeJSON(from: ref, fallbackNumber: Double(index + 1), baseUrl: baseUrl) {
                items.append(dto)
            }
        }
        return .array(items)
    }

    // MARK: Videos

    private func fetchVideos(argument: [String: JSONValue]) throws -> JSONValue {
        let vm = try requireVM()
        let baseUrl = try sourceMetadata().baseUrl
        let url = argument["url"]?.stringValue ?? ""
        let title = argument["title"]?.stringValue ?? ""
        let number = argument["number"]?.doubleValue ?? 0
        let episodeRef = makeSEpisodeRef(url: url, title: title, number: number, baseUrl: baseUrl)
        let hosterRef = makeHosterRef(url: url, title: title, baseUrl: baseUrl)
        let runtimeClass = vm.className(sourceRef) ?? ""
        if let direct = try invokeHighLevel(
            suspendNames: ["getVideoList"],
            observableNames: ["fetchVideoList"],
            baseArgs: [.object(episodeRef)],
            runtimeClass: runtimeClass,
            argumentProvider: { method in
                let params = self.parameterDescriptors(method.signature)
                guard let first = params.first else { return nil }
                if first.hasSuffix("/Hoster;") {
                    if hosterRef == 0 { return nil }
                    return [.object(hosterRef)]
                }
                if first.hasSuffix("/SEpisode;") {
                    return [.object(episodeRef)]
                }
                return nil
            }
        ) {
            return try videosJSON(direct, baseUrl: baseUrl)
        }
        let requestValue = try vm.invokeRef(
            receiver: sourceRef,
            method: "videoListRequest",
            signature: "(\(SourceABI.sEpisode))\(SourceABI.request)",
            args: [.object(episodeRef)]
        )
        guard requestValue.kind == DVKind.object, requestValue.ref != 0 else {
            throw DalvikError.runtime("La source n'a pas fourni de requête pour les vidéos.")
        }
        let responseRef = try DalvikPlatformSupport.executeRequest(vm, requestRef: requestValue.ref)
        let parsed = try vm.invokeRef(
            receiver: sourceRef,
            method: "videoListParse",
            signature: "(\(SourceABI.response))\(SourceABI.list)",
            args: [.object(responseRef)]
        )
        return try videosJSON(parsed, baseUrl: baseUrl)
    }

    private func makeHosterRef(url: String, title: String, baseUrl: String) -> UInt32 {
        guard let vm else { return 0 }
        let ref = vm.newObject(SourceABI.model + "/Hoster;")
        guard ref != 0 else { return 0 }
        let resolved = absoluteURL(url, baseUrl: baseUrl)
        vm.setFieldString(ref, "url", resolved)
        vm.setFieldString(ref, "hosterUrl", resolved)
        vm.setFieldString(ref, "hosterName", title)
        vm.setFieldString(ref, "name", title)
        vm.setFieldBool(ref, "lazy", false)
        return ref
    }

    private func videosJSON(_ value: DVValue, baseUrl: String) throws -> JSONValue {
        guard value.kind == DVKind.object, value.ref != 0 else {
            return .array([])
        }
        let refs = try objectRefs(from: value.ref)
        let headers = sourceHeadersDictionary()
        var items: [JSONValue] = []
        for ref in refs {
            if let dto = videoJSON(from: ref, baseUrl: baseUrl, sourceHeaders: headers) {
                items.append(dto)
            }
        }
        return .array(items)
    }

    private func sourceHeadersDictionary() -> [String: String] {
        if let cachedSourceHeaders { return cachedSourceHeaders }
        guard let vm else { return [:] }
        var result: [String: String] = [:]
        if let value = try? vm.invokeRef(receiver: sourceRef, method: "getHeaders", signature: "()\(SourceABI.headers)"),
           value.kind == DVKind.object, value.ref != 0 {
            result = DalvikPlatformSupport.headersDictionary(vm, value.ref)
        }
        cachedSourceHeaders = result
        return result
    }

    // MARK: DTO conversion

    private func stringField(_ ref: UInt32, _ names: String...) -> String? {
        guard let vm, ref != 0 else { return nil }
        for name in names {
            if let value = vm.fieldString(ref, name), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func intField(_ ref: UInt32, _ names: String...) -> Int? {
        guard let vm, ref != 0 else { return nil }
        for name in names {
            if let value = vm.fieldValue(ref, name) {
                return Int(value.longValue)
            }
        }
        return nil
    }

    private func readStringList(_ ref: UInt32) -> [String]? {
        guard let vm, ref != 0 else { return nil }
        if vm.isArray(ref) {
            var values: [String] = []
            for index in 0..<vm.arrayLength(ref) {
                if let text = vm.arrayString(ref, index) {
                    values.append(text)
                }
            }
            return values
        }
        if let refs = try? objectRefs(from: ref) {
            return refs.compactMap { vm.string($0) }
        }
        return nil
    }

    private func mapAnimeStatus(_ code: Int) -> String {
        switch code {
        case 1: return "ongoing"
        case 2, 4: return "completed"
        case 5: return "cancelled"
        case 6: return "hiatus"
        default: return "unknown"
        }
    }

    private func animeJSON(from ref: UInt32, baseUrl: String, fallbackURL: String?, fallbackTitle: String?) -> JSONValue? {
        guard let vm, ref != 0 else { return nil }
        let rawURL = stringField(ref, "url") ?? fallbackURL ?? ""
        let url = absoluteURL(rawURL, baseUrl: baseUrl)
        let rawTitle = (stringField(ref, "title") ?? fallbackTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty || !rawTitle.isEmpty else { return nil }
        let thumbnail = stringField(ref, "thumbnail_url", "thumbnailUrl", "thumbnail").map { absoluteURL($0, baseUrl: baseUrl) }
        let banner = stringField(ref, "banner_url", "bannerUrl", "banner").map { absoluteURL($0, baseUrl: baseUrl) }
        let description = stringField(ref, "description")
        let genres = readStringList(vm.fieldRef(ref, "genre")) ?? readStringList(vm.fieldRef(ref, "genres")) ?? []
        let status = mapAnimeStatus(intField(ref, "status") ?? 0)
        let studio = stringField(ref, "studio") ?? stringField(ref, "author") ?? stringField(ref, "artist")
        let year = intField(ref, "year").flatMap { $0 > 0 ? $0 : nil }
        let alternativeTitles = readStringList(vm.fieldRef(ref, "alternative_titles")) ?? readStringList(vm.fieldRef(ref, "alternativeTitles")) ?? []
        let malId = intField(ref, "mal_id", "malId").flatMap { $0 > 0 ? $0 : nil }
        let anilistId = intField(ref, "anilist_id", "anilistId").flatMap { $0 > 0 ? $0 : nil }

        var object: [String: JSONValue] = [
            "url": .string(url),
            "title": .string(rawTitle.isEmpty ? "Sans titre" : rawTitle),
            "genres": .array(genres.map { .string($0) }),
            "status": .string(status),
            "alternativeTitles": .array(alternativeTitles.map { .string($0) })
        ]
        if let thumbnail { object["thumbnail"] = .string(thumbnail) }
        if let banner { object["banner"] = .string(banner) }
        if let description, !description.isEmpty { object["description"] = .string(description) }
        if let studio, !studio.isEmpty { object["studio"] = .string(studio) }
        if let year { object["year"] = .int(year) }
        if let malId { object["malId"] = .int(malId) }
        if let anilistId { object["anilistId"] = .int(anilistId) }
        return .object(object)
    }

    private func episodeJSON(from ref: UInt32, fallbackNumber: Double, baseUrl: String) -> JSONValue? {
        guard let vm, ref != 0 else { return nil }
        let rawURL = stringField(ref, "url") ?? ""
        let url = absoluteURL(rawURL, baseUrl: baseUrl)
        let title = stringField(ref, "name", "title")
        guard !url.isEmpty || title != nil else { return nil }

        var number = fallbackNumber
        if let value = vm.fieldValue(ref, "episode_number") ?? vm.fieldValue(ref, "number") ?? vm.fieldValue(ref, "episodeNumber") {
            number = Double(value.floatValue)
        }
        var object: [String: JSONValue] = [
            "url": .string(url),
            "number": .double(number)
        ]
        if let title, !title.isEmpty { object["title"] = .string(title) }
        if let scanlator = stringField(ref, "scanlator") { object["scanlator"] = .string(scanlator) }
        let uploaded = vm.fieldValue(ref, "date_upload")?.longValue ?? vm.fieldValue(ref, "dateUpload")?.longValue ?? 0
        if uploaded > 0 {
            let seconds = uploaded > 100_000_000_000 ? Double(uploaded) / 1000.0 : Double(uploaded)
            object["dateUpload"] = .string(Self.iso8601(seconds))
        }
        if let thumbnail = stringField(ref, "thumbnail_url", "thumbnailUrl", "thumbnail") {
            object["thumbnail"] = .string(absoluteURL(thumbnail, baseUrl: baseUrl))
        }
        if let filler = vm.fieldValue(ref, "filler") {
            object["filler"] = .bool(filler.boolValue)
        }
        return .object(object)
    }

    private static func iso8601(_ seconds: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: seconds))
    }

    private func videoJSON(from ref: UInt32, baseUrl: String, sourceHeaders: [String: String]) -> JSONValue? {
        guard let vm, ref != 0 else { return nil }
        let rawURL = stringField(ref, "videoUrl", "url") ?? ""
        let url = absoluteURL(rawURL, baseUrl: baseUrl)
        guard !url.isEmpty else { return nil }
        let quality = stringField(ref, "quality", "videoTitle", "videoResolution") ?? "Auto"
        var headers = sourceHeaders
        let headerRef = vm.fieldRef(ref, "headers")
        if headerRef != 0 {
            let dictionary = DalvikPlatformSupport.headersDictionary(vm, headerRef)
            for (name, value) in dictionary where !name.isEmpty && !value.isEmpty {
                headers[name] = value
            }
        }
        var subtitles: [JSONValue] = []
        let tracksRef = vm.fieldRef(ref, "subtitleTracks")
        if tracksRef != 0, let tracks = try? objectRefs(from: tracksRef) {
            for track in tracks {
                let raw = stringField(track, "url") ?? ""
                let trackURL = absoluteURL(raw, baseUrl: baseUrl)
                guard !trackURL.isEmpty else { continue }
                let language = stringField(track, "lang") ?? "und"
                let label = stringField(track, "label") ?? language
                subtitles.append(.object([
                    "url": .string(trackURL),
                    "lang": .string(language.isEmpty ? "und" : language),
                    "label": .string(label)
                ]))
            }
        }
        var object: [String: JSONValue] = [
            "url": .string(url),
            "quality": .string(quality),
            "headers": .object(headers.mapValues { .string($0) }),
            "subtitles": .array(subtitles)
        ]
        if url.lowercased().contains(".m3u8") {
            object["type"] = .string("hls")
        }
        return .object(object)
    }

    // MARK: Filters

    private func ensureFiltersLoaded() throws {
        if filtersLoaded { return }
        let vm = try requireVM()
        var refs: [UInt32] = []
        let runtimeClass = vm.className(sourceRef) ?? ""
        if hasExecutableMethod(classDesc: runtimeClass, name: "getFilterList") {
            let value = try vm.invokeRef(
                receiver: sourceRef,
                method: "getFilterList",
                signature: "()\(SourceABI.animeFilterList)"
            )
            if value.kind == DVKind.object, value.ref != 0 {
                refs = try objectRefs(from: value.ref)
            }
        }
        var collected: [DalvikFilterHandle] = []
        collectFilters(from: refs, into: &collected)
        topLevelFilterRefs = refs
        filterHandles = collected
        filtersLoaded = true
    }

    private func filterKind(for descriptor: String) -> DalvikFilterKind {
        if descriptor.contains("$Header;") { return .header }
        if descriptor.contains("$Separator;") { return .separator }
        if descriptor.contains("$MultiSelect;") { return .multiSelect }
        if descriptor.contains("$TriState;") { return .triState }
        if descriptor.contains("$CheckBox;") || descriptor.contains("$Checkbox;") { return .checkBox }
        if descriptor.contains("$Sort;") { return .sort }
        if descriptor.contains("$Select;") { return .select }
        if descriptor.contains("$Text;") { return .text }
        if descriptor.contains("$Group;") { return .group }
        return .select
    }

    private func collectFilters(from refs: [UInt32], into result: inout [DalvikFilterHandle]) {
        guard let vm else { return }
        for ref in refs where ref != 0 {
            let descriptor = vm.className(ref) ?? ""
            let rawName = vm.fieldString(ref, "name") ?? ""
            let name = ExtensionNaming.sanitizeDisplayName(rawName)
            let kind = filterKind(for: descriptor)
            let id = "f\(result.count)"
            if kind == .group {
                let definition = FilterDefinition(id: id, name: name.isEmpty ? "Filtres" : name, type: .header)
                result.append(DalvikFilterHandle(id: id, ref: ref, kind: .group, name: name, definition: definition))
                let stateRef = vm.fieldRef(ref, "state")
                if let children = try? objectRefs(from: stateRef) {
                    collectFilters(from: children, into: &result)
                }
                continue
            }
            let definition: FilterDefinition
            switch kind {
            case .header:
                definition = FilterDefinition(id: id, name: name, type: .header)
            case .separator:
                definition = FilterDefinition(id: id, name: name, type: .separator)
            case .text:
                definition = FilterDefinition(id: id, name: name, type: .text, defaultValue: vm.fieldString(ref, "state"))
            case .checkBox:
                definition = FilterDefinition(
                    id: id,
                    name: name,
                    type: .checkbox,
                    defaultValue: vm.fieldBool(ref, "state") ? "true" : nil
                )
            case .triState:
                let state = Int(vm.fieldInt(ref, "state"))
                let defaultValue: String? = state == 1 ? "include" : (state == 2 ? "exclude" : nil)
                definition = FilterDefinition(id: id, name: name, type: .triState, defaultValue: defaultValue)
            case .select:
                let values = readStringList(vm.fieldRef(ref, "values")) ?? []
                let options = values.enumerated().map { FilterOption(value: String($0.offset), label: $0.element) }
                let state = Int(vm.fieldInt(ref, "state"))
                let defaultValue = (state >= 0 && state < options.count) ? String(state) : nil
                definition = FilterDefinition(id: id, name: name, type: .select, options: options, defaultValue: defaultValue)
            case .sort:
                let values = readStringList(vm.fieldRef(ref, "values")) ?? []
                let options = values.enumerated().map { FilterOption(value: String($0.offset), label: $0.element) }
                let selectionRef = vm.fieldRef(ref, "state")
                var defaultValue: String?
                if selectionRef != 0 {
                    let index = Int(vm.fieldInt(selectionRef, "index"))
                    let ascending = vm.fieldBool(selectionRef, "ascending")
                    defaultValue = "\(index):\(ascending ? "asc" : "desc")"
                }
                definition = FilterDefinition(id: id, name: name, type: .sort, options: options, defaultValue: defaultValue)
            case .multiSelect:
                let values = readStringList(vm.fieldRef(ref, "values")) ?? []
                let options = values.enumerated().map { FilterOption(value: String($0.offset), label: $0.element) }
                let selected = multiSelectState(vm, ref: ref)
                let defaultValue = selected.isEmpty ? nil : selected.map(String.init).joined(separator: ",")
                definition = FilterDefinition(id: id, name: name, type: .multiSelect, options: options, defaultValue: defaultValue)
            case .group:
                definition = FilterDefinition(id: id, name: name, type: .group)
            }
            result.append(DalvikFilterHandle(id: id, ref: ref, kind: kind, name: name, definition: definition))
        }
    }

    private func boxedInt(_ vm: DalvikVM, _ ref: UInt32) -> Int? {
        if let value = vm.fieldValue(ref, "value") {
            return Int(value.longValue)
        }
        if let value = try? vm.invokeRef(receiver: ref, method: "intValue", signature: "()I") {
            return Int(value.intValue)
        }
        return nil
    }

    private func makeBoxedInt(_ vm: DalvikVM, _ value: Int) -> UInt32 {
        if let boxed = try? vm.callNative(
            classDesc: "Ljava/lang/Integer;",
            method: "valueOf",
            signature: "(I)Ljava/lang/Integer;",
            args: [.int(value)]
        ), boxed.kind == DVKind.object, boxed.ref != 0 {
            return boxed.ref
        }
        let ref = vm.newObject("Ljava/lang/Integer;")
        vm.setFieldInt(ref, "value", Int32(value))
        return ref
    }

    private func multiSelectState(_ vm: DalvikVM, ref: UInt32) -> [Int] {
        guard let state = vm.fieldValue(ref, "state"), state.kind == DVKind.object, state.ref != 0 else {
            return []
        }
        let stateRef = state.ref
        if vm.isArray(stateRef) {
            var selected: [Int] = []
            let length = vm.arrayLength(stateRef)
            for index in 0..<length {
                guard let element = vm.arrayValue(stateRef, index) else { continue }
                if element.kind == DVKind.boolean || element.kind == DVKind.byte {
                    if element.boolValue { selected.append(index) }
                } else if element.kind == DVKind.int || element.kind == DVKind.short {
                    selected.append(Int(element.intValue))
                }
            }
            return selected
        }
        if let elements = try? objectRefs(from: stateRef) {
            return elements.compactMap { boxedInt(vm, $0) }
        }
        return []
    }

    private func makeFilterList(with filters: [String: String]) throws -> UInt32 {
        try ensureFiltersLoaded()
        let vm = try requireVM()
        let listRef = try vm.construct(SourceABI.animeFilterList)
        for ref in topLevelFilterRefs where ref != 0 {
            _ = try vm.invokeRef(receiver: listRef, method: "add", signature: "(Ljava/lang/Object;)Z", args: [.object(ref)])
        }
        applyFilterValues(filters)
        return listRef
    }

    private func applyFilterValues(_ filters: [String: String]) {
        guard let vm else { return }
        for handle in filterHandles {
            guard let raw = filters[handle.id] else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            switch handle.kind {
            case .text:
                vm.setFieldString(handle.ref, "state", raw)
            case .checkBox:
                let enabled = trimmed == "true" || trimmed == "1" || trimmed.lowercased() == "yes"
                vm.setFieldBool(handle.ref, "state", enabled)
            case .triState:
                let state: Int32
                switch trimmed.lowercased() {
                case "include", "1": state = 1
                case "exclude", "2": state = 2
                default: state = 0
                }
                vm.setFieldInt(handle.ref, "state", state)
            case .select:
                if let index = Int(trimmed) {
                    vm.setFieldInt(handle.ref, "state", Int32(index))
                }
            case .sort:
                let parts = trimmed.split(separator: ":").map(String.init)
                guard let first = parts.first, let index = Int(first) else { continue }
                var selectionRef = vm.fieldRef(handle.ref, "state")
                if selectionRef == 0 {
                    selectionRef = vm.newObject(SourceABI.filterSortSelection)
                    vm.setFieldRef(handle.ref, "state", selectionRef)
                }
                let ascending = parts.count > 1 ? parts[1].lowercased() != "desc" : true
                vm.setFieldInt(selectionRef, "index", Int32(index))
                vm.setFieldBool(selectionRef, "ascending", ascending)
            case .multiSelect:
                let selected = trimmed.split(separator: ",").compactMap { part -> Int? in
                    Int(part.trimmingCharacters(in: .whitespaces))
                }
                var stateRef = vm.fieldRef(handle.ref, "state")
                if stateRef == 0, let list = try? vm.construct(SourceABI.arrayList) {
                    vm.setFieldRef(handle.ref, "state", list)
                    stateRef = list
                }
                guard stateRef != 0 else { continue }
                _ = try? vm.invokeRef(receiver: stateRef, method: "clear", signature: "()V")
                for index in selected {
                    let boxed = makeBoxedInt(vm, index)
                    if boxed != 0 {
                        _ = try? vm.invokeRef(receiver: stateRef, method: "add", signature: "(Ljava/lang/Object;)Z", args: [.object(boxed)])
                    }
                }
            case .header, .separator, .group:
                break
            }
        }
    }
}
