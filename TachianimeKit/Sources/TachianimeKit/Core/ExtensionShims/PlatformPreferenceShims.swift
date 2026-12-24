import Foundation

// MARK: - Native preference state

enum PlatformPreferenceKind {
    case plain
    case list
    case multiSelect
    case editText
    case switchPreference
    case checkBox
    case twoState
    case category
    case screen
}

final class PlatformPreferenceState: @unchecked Sendable {
    var kind: PlatformPreferenceKind = .plain
    var key: String = ""
    var title: String = ""
    var summary: String?
    var defaultValue: String?
    var defaultValues: [String] = []
    var entries: [String] = []
    var entryValues: [String] = []
    var value: String?
    var values: [String] = []
    var checked: Bool = false
    var inputType: Int32 = 0
    var persistent: Bool = true
    var enabled: Bool = true
    var visible: Bool = true
    var order: Int32 = 0
    var children: [UInt32] = []
    var parentRef: UInt32 = 0
    var contextRef: UInt32 = 0
    var host: DalvikShimHost?
    var changeListenerRef: UInt32 = 0
    var clickListenerRef: UInt32 = 0
}

private func preferenceKind(forClassDescriptor descriptor: String) -> PlatformPreferenceKind {
    if descriptor.contains("PreferenceScreen") { return .screen }
    if descriptor.contains("PreferenceCategory") { return .category }
    if descriptor.contains("MultiSelectListPreference") { return .multiSelect }
    if descriptor.contains("ListPreference") { return .list }
    if descriptor.contains("EditTextPreference") { return .editText }
    if descriptor.contains("SwitchPreference") { return .switchPreference }
    if descriptor.contains("CheckBoxPreference") { return .checkBox }
    if descriptor.contains("TwoStatePreference") { return .twoState }
    return .plain
}

private func preferenceState(_ vm: DalvikVM, _ ref: UInt32) -> PlatformPreferenceState {
    if let existing: PlatformPreferenceState = vm.nativeObject(for: ref) { return existing }
    let state = PlatformPreferenceState()
    state.kind = preferenceKind(forClassDescriptor: vm.className(ref) ?? "")
    vm.setNativeObject(state, for: ref)
    return state
}

private func prefText(_ vm: DalvikVM, _ value: DVValue?) -> String? {
    guard let value else { return nil }
    switch value.kind {
    case DVKind.object:
        guard value.ref != 0 else { return nil }
        if let text = vm.string(value.ref) { return text }
        if let field = vm.fieldValue(value.ref, "value") { return prefText(vm, field) }
        if let state: PlatformPreferenceState = vm.nativeObject(for: value.ref) { return state.value ?? state.title }
        return nil
    case DVKind.boolean:
        return value.boolValue ? "true" : "false"
    case DVKind.long:
        return String(value.longValue)
    case DVKind.float:
        return String(value.floatValue)
    case DVKind.double:
        return String(value.doubleValue)
    case DVKind.int, DVKind.byte, DVKind.short, DVKind.char:
        return String(value.intValue)
    default:
        return nil
    }
}

private func prefStrings(_ vm: DalvikVM, _ value: DVValue?) -> [String]? {
    guard let value, value.kind == DVKind.object, value.ref != 0 else { return nil }
    if let text = vm.string(value.ref) {
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    if vm.isArray(value.ref) {
        return (0..<vm.arrayLength(value.ref)).compactMap { prefText(vm, vm.arrayValue(value.ref, $0)) }
    }
    if let state: PlatformPreferenceState = vm.nativeObject(for: value.ref) {
        if !state.values.isEmpty { return state.values }
        if let value = state.value { return [value] }
    }
    let items = DVLCollections.elements(vm, value.ref)
    if items.isEmpty, vm.nativeObject(for: value.ref, as: DVLListState.self) == nil, vm.nativeObject(for: value.ref, as: DVLMapState.self) == nil {
        return nil
    }
    return items.compactMap { prefText(vm, $0) }
}

private func prefInt(_ args: [DVValue], _ index: Int) -> Int32 {
    guard index < args.count else { return 0 }
    return args[index].intValue
}

private func prefBool(_ args: [DVValue], _ index: Int) -> Bool {
    guard index < args.count else { return false }
    return args[index].boolValue
}

private func prefRef(_ args: [DVValue], _ index: Int) -> UInt32 {
    guard index < args.count else { return 0 }
    let value = args[index]
    return value.kind == DVKind.object ? value.ref : 0
}

private func prefBoolResult(_ value: Bool) -> DVValue { .bool(value) }

private func prefContextRef(_ vm: DalvikVM, state: PlatformPreferenceState) -> UInt32 {
    if state.contextRef == 0 {
        state.contextRef = vm.newObject("Landroid/content/Context;")
    }
    return state.contextRef
}

private func prefDefaultValue(state: PlatformPreferenceState) -> String? {
    if let defaultValue = state.defaultValue { return defaultValue }
    switch state.kind {
    case .switchPreference, .checkBox, .twoState:
        return state.checked ? "true" : "false"
    case .list, .editText, .plain:
        return state.value
    case .multiSelect:
        let items = state.values.isEmpty ? state.defaultValues : state.values
        return items.isEmpty ? nil : items.joined(separator: ",")
    default:
        return nil
    }
}

private func prefStoredValue(state: PlatformPreferenceState, host: DalvikShimHost) -> JSONValue? {
    guard !state.key.isEmpty else { return nil }
    return (state.host ?? host).preferences.value(forKey: state.key)
}

private func prefStoredString(state: PlatformPreferenceState, host: DalvikShimHost) -> String? {
    guard let value = prefStoredValue(state: state, host: host) else { return nil }
    if let text = value.stringValue { return text }
    if let list = value.stringArrayValue { return list.joined(separator: ",") }
    return nil
}

private func prefStoredBool(state: PlatformPreferenceState, host: DalvikShimHost) -> Bool? {
    prefStoredValue(state: state, host: host)?.boolValue
}

private func prefStoredArray(state: PlatformPreferenceState, host: DalvikShimHost) -> [String]? {
    guard let value = prefStoredValue(state: state, host: host) else { return nil }
    if let list = value.stringArrayValue { return list }
    if let text = value.stringValue {
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    return nil
}

private func prefPersist(_ state: PlatformPreferenceState, host: DalvikShimHost, value: JSONValue?) {
    guard state.persistent, !state.key.isEmpty else { return }
    let effective = state.host ?? host
    if let value {
        effective.preferences.setValue(value, forKey: state.key)
    } else {
        effective.preferences.removeValue(forKey: state.key)
    }
}

// MARK: - Preference dispatch

private func handlePreferenceCall(
    vm: DalvikVM,
    classDesc: String,
    method: String,
    signature: String,
    receiver: UInt32,
    args: [DVValue],
    host: DalvikShimHost
) throws -> DVValue {
    if method == "<init>" {
        if receiver != 0 {
            let state = preferenceState(vm, receiver)
            state.kind = preferenceKind(forClassDescriptor: classDesc)
        }
        return .void
    }

    if classDesc.contains("PreferenceManager") {
        switch method {
        case "getDefaultSharedPreferences":
            return .object(platformSharedPreferencesRef(vm))
        case "getDefaultSharedPreferencesName":
            return .object(vm.newString("app.tachianime.extension.\(host.extensionId)"))
        case "setDefaultValues":
            return .void
        default:
            throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
        }
    }

    guard receiver != 0 else {
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
    let state = preferenceState(vm, receiver)
    if state.kind == .plain {
        let detected = preferenceKind(forClassDescriptor: classDesc)
        if detected != .plain { state.kind = detected }
    }

    switch method {
    case "addPreference":
        let childRef = prefRef(args, 0)
        if childRef != 0 {
            let childState = preferenceState(vm, childRef)
            if childState.host == nil { childState.host = state.host ?? host }
            childState.parentRef = receiver
            if !state.children.contains(childRef) {
                state.children.append(childRef)
            }
        }
        return .bool(true)
    case "removeAll":
        state.children.removeAll()
        return .void
    case "removePreference":
        let childRef = prefRef(args, 0)
        state.children.removeAll { $0 == childRef }
        return .bool(true)
    case "getPreferenceCount":
        return .int32(Int32(state.children.count))
    case "getPreference":
        let index = Int(prefInt(args, 0))
        guard index >= 0, index < state.children.count else { return .nullObject }
        return .object(state.children[index])
    case "findPreference":
        let key = prefText(vm, args.first) ?? ""
        if let match = state.children.first(where: { preferenceState(vm, $0).key == key }) {
            return .object(match)
        }
        return .nullObject
    case "getParent":
        return state.parentRef != 0 ? .object(state.parentRef) : .nullObject
    case "setKey":
        state.key = prefText(vm, args.first) ?? ""
        return .void
    case "getKey":
        return state.key.isEmpty ? .nullObject : .object(vm.newString(state.key))
    case "setTitle":
        state.title = prefText(vm, args.first) ?? ""
        return .void
    case "getTitle":
        return state.title.isEmpty ? .nullObject : .object(vm.newString(state.title))
    case "setSummary":
        state.summary = prefText(vm, args.first)
        return .void
    case "getSummary":
        guard let summary = state.summary else { return .nullObject }
        return .object(vm.newString(prefResolvedSummary(state: state, host: state.host ?? host, summary: summary)))
    case "setDefaultValue":
        let values = prefStrings(vm, args.first)
        if let values, !values.isEmpty {
            state.defaultValues = values
            state.defaultValue = values.joined(separator: ",")
        } else {
            state.defaultValue = prefText(vm, args.first)
        }
        return .void
    case "getDefaultValue":
        guard let value = state.defaultValue else { return .nullObject }
        return .object(vm.newString(value))
    case "setEntries":
        state.entries = prefStrings(vm, args.first) ?? []
        return .void
    case "setEntryValues":
        state.entryValues = prefStrings(vm, args.first) ?? []
        return .void
    case "getEntries":
        return .object(DVLCollections.newList(vm, state.entries.map { DVValue.object(vm.newString($0)) }))
    case "getEntryValues":
        return .object(DVLCollections.newList(vm, state.entryValues.map { DVValue.object(vm.newString($0)) }))
    case "setValue":
        let value = prefText(vm, args.first)
        state.value = value
        prefPersist(state, host: host, value: value.map { .string($0) })
        return .void
    case "getValue":
        if let stored = prefStoredString(state: state, host: host) { return .object(vm.newString(stored)) }
        if let value = state.value { return .object(vm.newString(value)) }
        return .nullObject
    case "persistString":
        let value = prefText(vm, args.first)
        state.value = value
        if state.persistent, !state.key.isEmpty, let value {
            (state.host ?? host).preferences.setValue(.string(value), forKey: state.key)
        }
        return .bool(true)
    case "setValues":
        let values = prefStrings(vm, args.first) ?? []
        state.values = values
        prefPersist(state, host: host, value: .array(values.map { .string($0) }))
        return .void
    case "getValues":
        let values = prefStoredArray(state: state, host: host)
            ?? (state.values.isEmpty ? state.defaultValues : state.values)
        return .object(DVLCollections.newSet(vm, values.map { DVValue.object(vm.newString($0)) }))
    case "persistStringSet":
        let values = prefStrings(vm, args.first) ?? []
        state.values = values
        if state.persistent, !state.key.isEmpty {
            (state.host ?? host).preferences.setValue(.array(values.map { .string($0) }), forKey: state.key)
        }
        return .bool(true)
    case "setChecked":
        state.checked = prefBool(args, 0)
        prefPersist(state, host: host, value: .bool(state.checked))
        return .void
    case "getChecked", "isChecked":
        if let stored = prefStoredBool(state: state, host: host) {
            return prefBoolResult(stored)
        }
        return prefBoolResult(state.checked)
    case "setPersistent":
        state.persistent = prefBool(args, 0)
        return .void
    case "isPersistent":
        return prefBoolResult(state.persistent)
    case "setEnabled":
        state.enabled = prefBool(args, 0)
        return .void
    case "isEnabled":
        return prefBoolResult(state.enabled)
    case "setVisible":
        state.visible = prefBool(args, 0)
        return .void
    case "isVisible":
        return prefBoolResult(state.visible)
    case "setSelectable", "setSelectableOnClickListener", "setIconSpaceReserved", "setSingleLineTitle", "setAllowDividerAbove", "setAllowDividerBelow", "setCopyingEnabled", "setDialogTitle", "setDialogMessage", "setDialogIcon", "setDialogIconResource", "setNegativeButtonText", "setPositiveButtonText", "setDialogLayoutResource", "setLayoutResource", "setWidgetLayoutResource", "setIcon", "setIconTint", "setFragment", "setShouldDisableView", "setViewId", "setDependency", "setOnPreferenceButtonClickListener", "setOnPreferenceClickListener", "setOnPreferenceChangeListener", "setOnBindEditTextListener", "setSummaryFormatter", "setTitleFormatter", "setIconStart", "setIconEnd":
        if method == "setOnPreferenceChangeListener" { state.changeListenerRef = prefRef(args, 0) }
        if method == "setOnPreferenceClickListener" { state.clickListenerRef = prefRef(args, 0) }
        return .void
    case "setOrder":
        state.order = prefInt(args, 0)
        return .void
    case "getOrder":
        return .int32(state.order)
    case "setInputType":
        state.inputType = prefInt(args, 0)
        return .void
    case "getInputType":
        return .int32(state.inputType)
    case "getContext":
        return .object(prefContextRef(vm, state: state))
    case "getSharedPreferences":
        return .object(platformSharedPreferencesRef(vm))
    case "callChangeListener":
        let newValue = args.count > 1 ? args[1] : (args.first ?? .nullObject)
        if state.changeListenerRef != 0 {
            if let result = try? DVLInvoke.callMethod(vm, state.changeListenerRef, methods: ["onPreferenceChange"], args: [.object(receiver), newValue]) {
                return .bool(result.boolValue)
            }
        }
        return .bool(true)
    case "onClick", "performClick":
        if state.clickListenerRef != 0 {
            _ = try? DVLInvoke.callMethod(vm, state.clickListenerRef, methods: ["onPreferenceClick", "onClick"], args: [.object(receiver)])
        }
        return .bool(true)
    case "notifyChanged", "notifyDependencyChange", "notifyHierarchyChanged":
        return .void
    case "getClass":
        return .nullObject
    default:
        // Preference subclasses expose many optional setters/getters; ignore unknown
        // setters and return a typed neutral value for getters so setupPreferenceScreen
        // never aborts because of an unused preference option.
        if method.hasPrefix("set") || method.hasPrefix("add") || method.hasPrefix("remove") || method.hasPrefix("notify") || method.hasPrefix("call") {
            return .void
        }
        if method.hasPrefix("get") || method.hasPrefix("is") || method.hasPrefix("has") {
            return prefNeutralValue(vm, signature: signature)
        }
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

private func prefNeutralValue(_ vm: DalvikVM, signature: String) -> DVValue {
    guard let close = signature.firstIndex(of: ")") else { return .void }
    let ret = String(signature[signature.index(after: close)...])
    guard let first = ret.first else { return .void }
    switch first {
    case "V": return .void
    case "Z": return .bool(false)
    case "I", "B", "S", "C": return .int32(0)
    case "J": return .long(0)
    case "F": return .float(0)
    case "D": return .double(0)
    default:
        if ret == "Ljava/lang/String;" || ret == "Ljava/lang/CharSequence;" {
            return .object(vm.newString(""))
        }
        return .nullObject
    }
}

private func prefResolvedSummary(state: PlatformPreferenceState, host: DalvikShimHost, summary: String) -> String {
    guard summary.contains("%s") else { return summary }
    let value = prefStoredString(state: state, host: host) ?? prefDefaultValue(state: state) ?? ""
    return summary.replacingOccurrences(of: "%s", with: value)
}

// MARK: - Form generation

enum DalvikPreferencesSupport {
    static func makePreferenceScreen(_ vm: DalvikVM, host: DalvikShimHost) -> UInt32 {
        let ref = vm.newObject("Landroidx/preference/PreferenceScreen;")
        let state = PlatformPreferenceState()
        state.kind = .screen
        state.host = host
        vm.setNativeObject(state, for: ref)
        return ref
    }

    static func fields(from screenRef: UInt32, vm: DalvikVM) -> [ExtensionPreferenceField] {
        guard screenRef != 0, let screen: PlatformPreferenceState = vm.nativeObject(for: screenRef) else {
            return []
        }
        var fields: [ExtensionPreferenceField] = []
        var counter = 0
        collect(state: screen, vm: vm, host: screen.host, section: nil, fields: &fields, counter: &counter, depth: 0)
        return fields
    }

    private static func collect(
        state: PlatformPreferenceState,
        vm: DalvikVM,
        host: DalvikShimHost?,
        section: String?,
        fields: inout [ExtensionPreferenceField],
        counter: inout Int,
        depth: Int
    ) {
        guard depth < 8 else { return }
        let ordered = state.children.enumerated().sorted { lhs, rhs in
            let leftOrder = preferenceState(vm, lhs.element).order
            let rightOrder = preferenceState(vm, rhs.element).order
            if leftOrder != rightOrder { return leftOrder < rightOrder }
            return lhs.offset < rhs.offset
        }.map { $0.element }
        for childRef in ordered where childRef != 0 {
            guard let child: PlatformPreferenceState = vm.nativeObject(for: childRef) else { continue }
            if child.host == nil { child.host = host }
            let childHost = child.host ?? host
            if child.kind == .screen || child.kind == .category {
                let title = child.title.trimmingCharacters(in: .whitespacesAndNewlines)
                var nextSection = section
                if child.kind == .category, !title.isEmpty {
                    nextSection = section.map { "\($0) · \(title)" } ?? title
                }
                collect(state: child, vm: vm, host: childHost, section: nextSection, fields: &fields, counter: &counter, depth: depth + 1)
                continue
            }
            let key = child.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = child.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = !title.isEmpty ? title : (key.isEmpty ? "Information" : key)
            let defaultString = prefDefaultValue(state: child)
            if !key.isEmpty, child.persistent, let effectiveHost = child.host ?? host {
                applyDefaultIfNeeded(child, host: effectiveHost, fallback: defaultString)
            }
            let kind: ExtensionPreferenceKind
            var options: [ExtensionPreferenceOption] = []
            switch child.kind {
            case .list, .multiSelect:
                kind = child.kind == .multiSelect ? .multiSelect : .list
                let values = child.entryValues.isEmpty ? child.entries : child.entryValues
                let labels = child.entries.isEmpty ? values : child.entries
                for (index, value) in values.enumerated() {
                    let label = index < labels.count ? labels[index] : value
                    options.append(ExtensionPreferenceOption(value: value, label: label))
                }
            case .editText:
                let isPassword = (child.inputType & 0x80) != 0 || (child.inputType & 0x10) != 0
                kind = isPassword ? .secureText : .text
            case .switchPreference, .checkBox, .twoState:
                kind = .toggle
            case .plain:
                kind = key.isEmpty ? .info : .text
            default:
                kind = .info
            }
            let fieldKey = key.isEmpty ? "info-\(counter)" : key
            counter += 1
            let summary = child.summary.map { raw -> String in
                guard let resolvedHost = childHost ?? host else { return raw }
                return prefResolvedSummary(state: child, host: resolvedHost, summary: raw)
            }
            let trimmedSection = section?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fieldSection = (trimmedSection?.isEmpty == false) ? trimmedSection : nil
            fields.append(ExtensionPreferenceField(
                key: fieldKey,
                title: resolvedTitle,
                summary: summary,
                kind: kind,
                defaultValue: defaultString,
                options: options,
                section: fieldSection
            ))
        }
    }

    private static func applyDefaultIfNeeded(_ state: PlatformPreferenceState, host: DalvikShimHost, fallback: String?) {
        let key = state.key
        guard !key.isEmpty, host.preferences.value(forKey: key) == nil else { return }
        switch state.kind {
        case .switchPreference, .checkBox, .twoState:
            let flag = state.defaultValue.map { $0.lowercased() == "true" } ?? state.checked
            host.preferences.setValue(.bool(flag), forKey: key)
        case .multiSelect:
            let defaults = state.defaultValues.isEmpty ? state.values : state.defaultValues
            if !defaults.isEmpty {
                host.preferences.setValue(.array(defaults.map { .string($0) }), forKey: key)
            }
        case .list, .editText:
            if let value = state.defaultValue ?? state.value {
                host.preferences.setValue(.string(value), forKey: key)
            }
        case .plain:
            if let value = fallback, !value.isEmpty {
                host.preferences.setValue(.string(value), forKey: key)
            }
        default:
            break
        }
    }
}

func installPreferenceShims(registry: DalvikShimRegistry, host: DalvikShimHost) {
    let classes = [
        "Landroidx/preference/Preference;",
        "Landroidx/preference/PreferenceGroup;",
        "Landroidx/preference/PreferenceScreen;",
        "Landroidx/preference/PreferenceCategory;",
        "Landroidx/preference/ListPreference;",
        "Landroidx/preference/MultiSelectListPreference;",
        "Landroidx/preference/EditTextPreference;",
        "Landroidx/preference/SwitchPreferenceCompat;",
        "Landroidx/preference/SwitchPreference;",
        "Landroidx/preference/CheckBoxPreference;",
        "Landroidx/preference/TwoStatePreference;",
        "Landroidx/preference/DialogPreference;",
        "Landroidx/preference/PreferenceManager;"
    ]
    let handler: DalvikShimHandler = { vm, classDesc, method, signature, receiver, args in
        try handlePreferenceCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
    registry.register(classes: classes, handler: handler)
    registry.register(prefix: "Landroidx/preference/") { vm, classDesc, method, signature, receiver, args in
        try handlePreferenceCall(vm: vm, classDesc: classDesc, method: method, signature: signature, receiver: receiver, args: args, host: host)
    }
}
