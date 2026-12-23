import Foundation

// MARK: - Native preference state

enum PlatformPreferenceKind {
    case plain
    case list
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
    var entries: [String] = []
    var entryValues: [String] = []
    var value: String?
    var checked: Bool = false
    var inputType: Int32 = 0
    var persistent: Bool = true
    var enabled: Bool = true
    var visible: Bool = true
    var order: Int32 = 0
    var children: [UInt32] = []
    var contextRef: UInt32 = 0
    var host: DalvikShimHost?
    var changeListenerRef: UInt32 = 0
    var clickListenerRef: UInt32 = 0
}

private func preferenceKind(forClassDescriptor descriptor: String) -> PlatformPreferenceKind {
    if descriptor.contains("PreferenceScreen") { return .screen }
    if descriptor.contains("PreferenceCategory") { return .category }
    if descriptor.contains("ListPreference") || descriptor.contains("MultiSelectListPreference") { return .list }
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
    default:
        return nil
    }
}

private func prefStoredString(_ host: DalvikShimHost?, key: String) -> String? {
    guard let host, !key.isEmpty, let value = host.preferences.value(forKey: key) else { return nil }
    return value.stringValue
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
            if !state.children.contains(childRef) {
                state.children.append(childRef)
            }
        }
        return .void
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
        return .object(vm.newString(prefResolvedSummary(state: state, summary: summary)))
    case "setDefaultValue":
        state.defaultValue = prefText(vm, args.first)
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
        state.value = prefText(vm, args.first)
        return .void
    case "getValue":
        if let value = state.value { return .object(vm.newString(value)) }
        if let stored = prefStoredString(state.host ?? host, key: state.key) { return .object(vm.newString(stored)) }
        return .nullObject
    case "setChecked":
        state.checked = prefBool(args, 0)
        return .void
    case "getChecked", "isChecked":
        if let stored = (state.host ?? host).preferences.value(forKey: state.key)?.boolValue, !state.key.isEmpty {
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
    case "setSelectable", "setSelectableOnClickListener", "setIconSpaceReserved", "setSingleLineTitle", "setAllowDividerAbove", "setAllowDividerBelow", "setCopyingEnabled", "setDialogMessage", "setNegativeButtonText", "setPositiveButtonText", "setDialogLayoutResource", "setLayoutResource", "setWidgetLayoutResource", "setIcon", "setIconTint", "setOnPreferenceChangeListener", "setOnPreferenceClickListener", "setOnPreferenceButtonClickListener", "setFragment", "setShouldDisableView", "setViewId":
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
    case "callChangeListener", "onClick", "performClick":
        return .bool(true)
    case "notifyChanged", "notifyDependencyChange", "notifyHierarchyChanged":
        return .void
    case "getClass":
        return .nullObject
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

private func prefResolvedSummary(state: PlatformPreferenceState, summary: String) -> String {
    guard summary.contains("%s") else { return summary }
    let value = prefStoredString(state.host, key: state.key) ?? prefDefaultValue(state: state) ?? ""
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
        collect(state: screen, vm: vm, host: screen.host, fields: &fields, counter: &counter, depth: 0)
        return fields
    }

    private static func collect(
        state: PlatformPreferenceState,
        vm: DalvikVM,
        host: DalvikShimHost?,
        fields: inout [ExtensionPreferenceField],
        counter: inout Int,
        depth: Int
    ) {
        guard depth < 8 else { return }
        for childRef in state.children where childRef != 0 {
            guard let child: PlatformPreferenceState = vm.nativeObject(for: childRef) else { continue }
            if child.host == nil { child.host = host }
            if child.kind == .screen || child.kind == .category {
                collect(state: child, vm: vm, host: child.host ?? host, fields: &fields, counter: &counter, depth: depth + 1)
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
            case .list:
                kind = .list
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
            let summary = child.summary.map { prefResolvedSummary(state: child, summary: $0) }
            fields.append(ExtensionPreferenceField(
                key: fieldKey,
                title: resolvedTitle,
                summary: summary,
                kind: kind,
                defaultValue: defaultString,
                options: options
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
