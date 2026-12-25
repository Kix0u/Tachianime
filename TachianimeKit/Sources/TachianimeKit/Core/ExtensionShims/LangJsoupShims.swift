import Foundation
import SwiftSoup

// MARK: - Native state

final class DVLJsoupNodeState: @unchecked Sendable {
    let node: Node
    init(_ node: Node) { self.node = node }
}

final class DVLJsoupElementsState: @unchecked Sendable {
    let elements: Elements
    init(_ elements: Elements) { self.elements = elements }
}

final class DVLJsoupAttributesState: @unchecked Sendable {
    let attributes: Attributes
    init(_ attributes: Attributes) { self.attributes = attributes }
}

final class DVLJsoupAttributeState: @unchecked Sendable {
    let attribute: Attribute
    init(_ attribute: Attribute) { self.attribute = attribute }
}

// MARK: - Wrapping helpers

private func dvlWrapElement(_ vm: DalvikVM, _ element: Element) -> UInt32 {
    let ref = vm.newObject(element is Document ? "Lorg/jsoup/nodes/Document;" : "Lorg/jsoup/nodes/Element;")
    vm.setNativeObject(DVLJsoupNodeState(element), for: ref)
    return ref
}

private func dvlWrapNode(_ vm: DalvikVM, _ node: Node) -> UInt32 {
    if let element = node as? Element {
        return dvlWrapElement(vm, element)
    }
    let ref = vm.newObject("Lorg/jsoup/nodes/Node;")
    vm.setNativeObject(DVLJsoupNodeState(node), for: ref)
    return ref
}

/// Allocates `org.jsoup.select.Elements` (a stub subclass of `java.util.ArrayList`)
/// and mirrors its children into the real `elementData`/`size` backing fields so
/// inherited JDK bytecode (`size()`, `get(i)`, `iterator()`, Kotlin `map` loops...)
/// never observes a null `elementData` array.
private func makeJsoupElements(_ vm: DalvikVM, _ elements: Elements) -> UInt32 {
    let ref = vm.newObject("Lorg/jsoup/select/Elements;")
    guard ref != 0 else { return 0 }
    vm.setNativeObject(DVLJsoupElementsState(elements), for: ref)
    let children = elements.array()
    let array = vm.newObjectArray(children.count)
    if array != 0 {
        for (index, element) in children.enumerated() {
            vm.setArrayRef(array, index, dvlWrapElement(vm, element))
        }
        vm.setFieldRef(ref, "elementData", array)
        vm.setFieldInt(ref, "size", Int32(children.count))
    }
    // Internal assertion: the returned Elements must never carry a null
    // elementData array. Fall back to an explicit empty Object[].
    if vm.fieldRef(ref, "elementData") == 0 {
        let empty = vm.newObjectArray(0)
        if empty != 0 {
            vm.setFieldRef(ref, "elementData", empty)
            vm.setFieldInt(ref, "size", 0)
        }
    }
    return ref
}

private func dvlWrapElements(_ vm: DalvikVM, _ elements: Elements) -> UInt32 {
    makeJsoupElements(vm, elements)
}

private func dvlWrapAttributes(_ vm: DalvikVM, _ attributes: Attributes) -> UInt32 {
    let ref = vm.newObject("Lorg/jsoup/nodes/Attributes;")
    vm.setNativeObject(DVLJsoupAttributesState(attributes), for: ref)
    return ref
}

private func dvlWrapAttribute(_ vm: DalvikVM, _ attribute: Attribute) -> UInt32 {
    let ref = vm.newObject("Lorg/jsoup/nodes/Attribute;")
    vm.setNativeObject(DVLJsoupAttributeState(attribute), for: ref)
    return ref
}

private func dvlJsoupText(_ element: Element) -> String {
    (try? element.text()) ?? ""
}

// MARK: - Installation

func installJsoupShims(registry: DalvikShimRegistry) {
    let jsoupClasses = [
        "Lorg/jsoup/Jsoup;",
        "Lorg/jsoup/nodes/Document;", "Lorg/jsoup/nodes/Element;", "Lorg/jsoup/nodes/Node;",
        "Lorg/jsoup/nodes/TextNode;", "Lorg/jsoup/nodes/Comment;", "Lorg/jsoup/nodes/DataNode;",
        "Lorg/jsoup/nodes/Attribute;", "Lorg/jsoup/nodes/Attributes;",
        "Lorg/jsoup/select/Elements;", "Lorg/jsoup/select/Element;"
    ]
    registry.register(classes: jsoupClasses) { vm, classDesc, method, signature, receiver, args in
        switch classDesc {
        case "Lorg/jsoup/Jsoup;", "Lorg/jsoup/select/Element;":
            return try dvlHandleJsoupStatic(vm, classDesc, method, signature, args)
        case "Lorg/jsoup/select/Elements;":
            return try dvlHandleJsoupElements(vm, method, signature, receiver, args)
        case "Lorg/jsoup/nodes/Attributes;":
            return try dvlHandleJsoupAttributes(vm, method, signature, receiver, args)
        case "Lorg/jsoup/nodes/Attribute;":
            return try dvlHandleJsoupAttribute(vm, method, receiver, args)
        default:
            return try dvlHandleJsoupNode(vm, classDesc, method, signature, receiver, args)
        }
    }
    registry.registerFallback(dvlJsoupFallback)
}

// MARK: - Static Jsoup entry points

private func dvlHandleJsoupStatic(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ args: [DVValue]) throws -> DVValue {
    switch method {
    case "parse", "parseHTML":
        let html = DVLSupport.stringArg(vm, args, 0) ?? ""
        let baseUri = DVLSupport.stringArg(vm, args, 1) ?? ""
        let document = try SwiftSoup.parse(html, baseUri)
        return .object(dvlWrapElement(vm, document))
    case "parseBodyFragment":
        let html = DVLSupport.stringArg(vm, args, 0) ?? ""
        let baseUri = DVLSupport.stringArg(vm, args, 1) ?? ""
        let document = try SwiftSoup.parseBodyFragment(html, baseUri)
        return .object(dvlWrapElement(vm, document))
    case "clean":
        let html = DVLSupport.stringArg(vm, args, 0) ?? ""
        let baseUri = DVLSupport.stringArg(vm, args, 1) ?? ""
        let document = try SwiftSoup.parse(html, baseUri)
        let cleaned = (try? document.body()?.html()) ?? ""
        return .object(vm.newString(cleaned))
    case "isValid":
        return .bool(true)
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Nodes and elements

private func dvlHandleJsoupNode(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard receiver != 0, let state: DVLJsoupNodeState = vm.nativeObject(for: receiver) else {
        throw DalvikError.runtime("Élément HTML non initialisé.")
    }
    let node = state.node
    let element = node as? Element

    func requireElement() throws -> Element {
        guard let element else { throw DalvikError.runtime("Opération HTML sur un nœud non-élément.") }
        return element
    }

    switch method {
    case "select":
        guard let element else { return .object(dvlWrapElements(vm, Elements())) }
        let query = DVLSupport.stringArg(vm, args, 0) ?? ""
        let selected = try element.select(query)
        return .object(dvlWrapElements(vm, selected))
    case "selectFirst":
        guard let element else { return .nullObject }
        let query = DVLSupport.stringArg(vm, args, 0) ?? ""
        let selected = try element.select(query)
        guard let first = selected.first() else { return .nullObject }
        return .object(dvlWrapElement(vm, first))
    case "closest":
        guard let element else { return .nullObject }
        let query = DVLSupport.stringArg(vm, args, 0) ?? ""
        if (try? element.iS(query)) == true { return .object(dvlWrapElement(vm, element)) }
        for parent in element.parents().array() where (try? parent.iS(query)) == true {
            return .object(dvlWrapElement(vm, parent))
        }
        return .nullObject
    case "iS":
        guard let element else { throw DalvikError.runtime("iS attend un élément.") }
        let query = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .bool(try element.iS(query))
    case "text":
        if let element {
            if args.count > 0, let text = DVLSupport.stringArg(vm, args, 0) {
                _ = try element.text(text)
                return .object(receiver)
            }
            return .object(vm.newString(dvlJsoupText(element)))
        }
        return .object(vm.newString((try? node.outerHtml()) ?? ""))
    case "ownText":
        guard let element else { return .object(vm.newString("")) }
        return .object(vm.newString(element.ownText()))
    case "wholeText":
        guard let element else { return .object(vm.newString("")) }
        return .object(vm.newString(dvlJsoupText(element)))
    case "hasText":
        guard let element else { return .bool(false) }
        return .bool(element.hasText())
    case "data":
        guard let element else { return .object(vm.newString("")) }
        return .object(vm.newString(element.data()))
    case "attr":
        if args.count >= 2, let name = DVLSupport.stringArg(vm, args, 0), let value = DVLSupport.stringArg(vm, args, 1) {
            _ = try node.attr(name, value)
            return .object(receiver)
        }
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .object(vm.newString(try node.attr(name)))
    case "hasAttr":
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .bool(node.hasAttr(name))
    case "absUrl":
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .object(vm.newString(try node.absUrl(name)))
    case "html":
        guard let element else { return .object(vm.newString("")) }
        if let html = DVLSupport.stringArg(vm, args, 0) {
            _ = try element.html(html)
            return .object(receiver)
        }
        return .object(vm.newString(try element.html()))
    case "outerHtml":
        return .object(vm.newString(try node.outerHtml()))
    case "toString":
        if let html = try? node.outerHtml() { return .object(vm.newString(html)) }
        return .object(vm.newString(""))
    case "val":
        guard let element else { return .object(vm.newString("")) }
        if let value = DVLSupport.stringArg(vm, args, 0) {
            _ = try element.val(value)
            return .object(receiver)
        }
        return .object(vm.newString(try element.val()))
    case "id":
        guard let element else { return .object(vm.newString("")) }
        return .object(vm.newString(element.id()))
    case "className":
        guard let element else { return .object(vm.newString("")) }
        return .object(vm.newString(try element.className()))
    case "hasClass":
        guard let element else { return .bool(false) }
        return .bool(element.hasClass(DVLSupport.stringArg(vm, args, 0) ?? ""))
    case "parent":
        if let parent = node.parent() {
            return .object(dvlWrapNode(vm, parent))
        }
        return .nullObject
    case "parents":
        guard let element else { return .object(dvlWrapElements(vm, Elements())) }
        return .object(dvlWrapElements(vm, element.parents()))
    case "children":
        guard let element else { return .object(dvlWrapElements(vm, Elements())) }
        return .object(dvlWrapElements(vm, element.children()))
    case "child":
        guard let element else { throw DalvikError.runtime("child attend un élément.") }
        let index = Int(DVLSupport.int(args, 0))
        let children = element.children()
        guard index >= 0, index < children.size() else { throw DalvikError.runtime("Index enfant hors limites.") }
        return .object(dvlWrapElement(vm, children.get(index)))
    case "childNode":
        let index = Int(DVLSupport.int(args, 0))
        guard index >= 0, index < node.childNodeSize() else { throw DalvikError.runtime("Index nœud hors limites.") }
        return .object(dvlWrapNode(vm, node.childNode(index)))
    case "childNodeSize":
        return .int32(Int32(node.childNodeSize()))
    case "siblingElements":
        guard let element else { return .object(dvlWrapElements(vm, Elements())) }
        return .object(dvlWrapElements(vm, element.siblingElements()))
    case "nextElementSibling":
        guard let element else { return .nullObject }
        guard let sibling = try element.nextElementSibling() else { return .nullObject }
        return .object(dvlWrapElement(vm, sibling))
    case "previousElementSibling":
        guard let element else { return .nullObject }
        guard let sibling = try element.previousElementSibling() else { return .nullObject }
        return .object(dvlWrapElement(vm, sibling))
    case "firstElementChild":
        guard let element else { return .nullObject }
        guard let first = element.children().first() else { return .nullObject }
        return .object(dvlWrapElement(vm, first))
    case "lastElementChild":
        guard let element else { return .nullObject }
        guard let last = element.children().last() else { return .nullObject }
        return .object(dvlWrapElement(vm, last))
    case "getElementsByTag":
        guard let element else { throw DalvikError.runtime("getElementsByTag attend un élément.") }
        let tag = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .object(dvlWrapElements(vm, try element.getElementsByTag(tag)))
    case "getElementsByClass":
        guard let element else { throw DalvikError.runtime("getElementsByClass attend un élément.") }
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .object(dvlWrapElements(vm, try element.getElementsByClass(name)))
    case "getAllElements":
        guard let element else { throw DalvikError.runtime("getAllElements attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getAllElements()))
    case "tagName":
        guard let element else { return .object(vm.newString(node.nodeName())) }
        return .object(vm.newString(element.tagName()))
    case "nodeName":
        return .object(vm.newString(node.nodeName()))
    case "baseUri":
        let location = node.ownerDocument()?.location() ?? ""
        return .object(vm.newString(location))
    case "location":
        if let document = node as? Document { return .object(vm.newString(document.location())) }
        return .object(vm.newString(""))
    case "title":
        if let document = node as? Document { return .object(vm.newString(try document.title())) }
        if let element = element {
            if let title = try? element.select("title").first() { return .object(vm.newString(dvlJsoupText(title))) }
        }
        return .object(vm.newString(""))
    case "body":
        if let document = node as? Document, let body = document.body() { return .object(dvlWrapElement(vm, body)) }
        return .nullObject
    case "head":
        if let document = node as? Document, let head = document.head() { return .object(dvlWrapElement(vm, head)) }
        return .nullObject
    case "getAttributes", "attributes":
        guard let attributes = node.getAttributes() else { return .nullObject }
        return .object(dvlWrapAttributes(vm, attributes))
    case "remove":
        try node.remove()
        return .void
    case "removeAttr":
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        _ = try node.removeAttr(name)
        return .object(receiver)
    case "append":
        guard let element else { throw DalvikError.runtime("append attend un élément.") }
        _ = try element.append(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "prepend":
        guard let element else { throw DalvikError.runtime("prepend attend un élément.") }
        _ = try element.prepend(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "before":
        guard let element else { throw DalvikError.runtime("before attend un élément.") }
        _ = try element.before(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "after":
        guard let element else { throw DalvikError.runtime("after attend un élément.") }
        _ = try element.after(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "wrap":
        guard let element else { throw DalvikError.runtime("wrap attend un élément.") }
        _ = try element.wrap(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "empty":
        guard let element else { return .object(receiver) }
        _ = element.empty()
        return .object(receiver)
    case "getElementsByAttribute":
        guard let element else { throw DalvikError.runtime("getElementsByAttribute attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsByAttribute(DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "getElementsByAttributeValue":
        guard let element else { throw DalvikError.runtime("getElementsByAttributeValue attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsByAttributeValue(DVLSupport.stringArg(vm, args, 0) ?? "", DVLSupport.stringArg(vm, args, 1) ?? "")))
    case "getElementsByAttributeValueContaining":
        guard let element else { throw DalvikError.runtime("getElementsByAttributeValueContaining attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsByAttributeValueContaining(DVLSupport.stringArg(vm, args, 0) ?? "", DVLSupport.stringArg(vm, args, 1) ?? "")))
    case "getElementsByAttributeStarting":
        guard let element else { throw DalvikError.runtime("getElementsByAttributeStarting attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsByAttributeStarting(DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "getElementsContainingText":
        guard let element else { throw DalvikError.runtime("getElementsContainingText attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsContainingText(DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "getElementsContainingOwnText":
        guard let element else { throw DalvikError.runtime("getElementsContainingOwnText attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsContainingOwnText(DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "getElementsMatchingOwnText":
        guard let element else { throw DalvikError.runtime("getElementsMatchingOwnText attend un élément.") }
        return .object(dvlWrapElements(vm, try element.getElementsMatchingOwnText(DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "nextElementSiblings", "previousElementSiblings":
        guard let element else { return .object(dvlWrapElements(vm, Elements())) }
        let forward = method == "nextElementSiblings"
        var collected: [Element] = []
        var cursor: Element? = element
        var guardCount = 0
        while guardCount < 4096, let current = cursor {
            guardCount += 1
            guard let next = forward ? (try current.nextElementSibling()) : (try current.previousElementSibling()) else { break }
            collected.append(next)
            cursor = next
        }
        return .object(dvlWrapElements(vm, Elements(collected)))
    case "firstElementSibling":
        guard let element else { return .nullObject }
        if let sibling = element.firstElementSibling() { return .object(dvlWrapElement(vm, sibling)) }
        return .nullObject
    case "lastElementSibling":
        guard let element else { return .nullObject }
        if let sibling = element.lastElementSibling() { return .object(dvlWrapElement(vm, sibling)) }
        return .nullObject
    case "elementSiblingIndex":
        guard let element else { return .int32(0) }
        return .int32(Int32((try? element.elementSiblingIndex()) ?? 0))
    case "appendText":
        guard let element else { throw DalvikError.runtime("appendText attend un élément.") }
        _ = try element.appendText(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "prependText":
        guard let element else { throw DalvikError.runtime("prependText attend un élément.") }
        _ = try element.prependText(DVLSupport.stringArg(vm, args, 0) ?? "")
        return .object(receiver)
    case "textNodes":
        guard let element else { return .object(DVLCollections.newList(vm, [])) }
        return .object(DVLCollections.newList(vm, element.textNodes().map { DVValue.object(dvlWrapNode(vm, $0)) }))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object, other.ref != 0, let otherState: DVLJsoupNodeState = vm.nativeObject(for: other.ref) else {
            return .bool(false)
        }
        if otherState.node === node { return .bool(true) }
        return .bool((try? otherState.node.outerHtml()) == (try? node.outerHtml()))
    case "hashCode":
        return .int32(Int32(truncatingIfNeeded: ObjectIdentifier(node).hashValue))
    case "<init>":
        return .void
    default:
        throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
    }
}

// MARK: - Elements

private func dvlHandleJsoupElements(_ vm: DalvikVM, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard receiver != 0, let state: DVLJsoupElementsState = vm.nativeObject(for: receiver) else {
        throw DalvikError.runtime("Liste d'éléments HTML non initialisée.")
    }
    let elements = state.elements
    func requireIndex() throws -> Int {
        let index = Int(DVLSupport.int(args, 0))
        guard index >= 0, index < elements.size() else {
            throw DalvikError.runtime("Index HTML hors limites.")
        }
        return index
    }
    switch method {
    case "first":
        guard let first = elements.first() else { return .nullObject }
        return .object(dvlWrapElement(vm, first))
    case "last":
        guard let last = elements.last() else { return .nullObject }
        return .object(dvlWrapElement(vm, last))
    case "get":
        return .object(dvlWrapElement(vm, elements.get(try requireIndex())))
    case "eq":
        let index = Int(DVLSupport.int(args, 0))
        return .object(dvlWrapElements(vm, elements.eq(index)))
    case "size":
        return .int32(Int32(elements.size()))
    case "isEmpty":
        return .bool(elements.isEmpty())
    case "text":
        return .object(vm.newString(try elements.text()))
    case "hasText":
        return .bool(elements.hasText())
    case "attr":
        if args.count >= 2, let name = DVLSupport.stringArg(vm, args, 0), let value = DVLSupport.stringArg(vm, args, 1) {
            _ = try elements.attr(name, value)
            return .object(receiver)
        }
        return .object(vm.newString(try elements.attr(DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "hasAttr":
        return .bool(elements.hasAttr(DVLSupport.stringArg(vm, args, 0) ?? ""))
    case "eachText":
        let texts = try elements.eachText()
        return .object(DVLCollections.newList(vm, texts.map { .object(vm.newString($0)) }))
    case "eachAttr":
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        let values: [String] = elements.array().compactMap { element in
            guard element.hasAttr(name), let value = try? element.attr(name) else { return nil }
            return value
        }
        return .object(DVLCollections.newList(vm, values.map { .object(vm.newString($0)) }))
    case "select":
        let query = DVLSupport.stringArg(vm, args, 0) ?? ""
        return .object(dvlWrapElements(vm, try elements.select(query)))
    case "selectFirst":
        let query = DVLSupport.stringArg(vm, args, 0) ?? ""
        guard let first = try elements.select(query).first() else { return .nullObject }
        return .object(dvlWrapElement(vm, first))
    case "html":
        return .object(vm.newString(try elements.html()))
    case "outerHtml", "toString":
        return .object(vm.newString(try elements.outerHtml()))
    case "array", "toArray":
        let array = vm.newObjectArray(elements.size())
        for (index, element) in elements.array().enumerated() {
            vm.setArrayValue(array, index, .object(dvlWrapElement(vm, element)))
        }
        return .object(array)
    case "iterator":
        let items = elements.array().map { DVValue.object(dvlWrapElement(vm, $0)) }
        return .object(DVLCollections.newIterator(vm, items: items))
    case "remove":
        _ = try elements.remove()
        return .object(receiver)
    case "val":
        return .object(vm.newString(try elements.val()))
    case "hasClass":
        return .bool(elements.hasClass(DVLSupport.stringArg(vm, args, 0) ?? ""))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object, other.ref != 0, let otherState: DVLJsoupElementsState = vm.nativeObject(for: other.ref) else {
            return .bool(false)
        }
        let left = (try? elements.outerHtml()) ?? ""
        let right = (try? otherState.elements.outerHtml()) ?? ""
        return .bool(left == right)
    case "hashCode":
        return .int32(Int32(truncatingIfNeeded: elements.size()))
    default:
        throw DalvikError.methodNotFound("Elements->\(method)\(signature)")
    }
}

// MARK: - Attributes

private func dvlHandleJsoupAttributes(_ vm: DalvikVM, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard receiver != 0, let state: DVLJsoupAttributesState = vm.nativeObject(for: receiver) else {
        throw DalvikError.runtime("Attributs HTML non initialisés.")
    }
    let attributes = state.attributes
    switch method {
    case "get":
        return .object(vm.newString(attributes.get(key: DVLSupport.stringArg(vm, args, 0) ?? "")))
    case "hasKey":
        return .bool(attributes.hasKey(key: DVLSupport.stringArg(vm, args, 0) ?? ""))
    case "put":
        let name = DVLSupport.stringArg(vm, args, 0) ?? ""
        let value = args.count > 1 ? (DVLSupport.stringArg(vm, args, 1) ?? "") : ""
        try attributes.put(name, value)
        return .void
    case "size":
        return .int32(Int32(attributes.size()))
    case "html":
        return .object(vm.newString(try attributes.html()))
    case "toString":
        return .object(vm.newString(try attributes.toString()))
    case "asList":
        let list = attributes.asList().map { DVValue.object(dvlWrapAttribute(vm, $0)) }
        return .object(DVLCollections.newList(vm, list))
    case "dataset":
        let map = DVLCollections.newMap(vm)
        for (key, value) in attributes.dataset() {
            DVLCollections.setEntry(vm, map, key: .object(vm.newString(key)), value: .object(vm.newString(value)))
        }
        return .object(map)
    case "clone":
        return .object(dvlWrapAttributes(vm, attributes.clone()))
    case "equals":
        guard let other = args.first, other.kind == DVKind.object, let otherRef = Optional(other.ref), otherRef != 0,
              let otherState: DVLJsoupAttributesState = vm.nativeObject(for: otherRef) else {
            return .bool(false)
        }
        return .bool((try? attributes.html()) == (try? otherState.attributes.html()))
    case "hashCode":
        return .int32(Int32(truncatingIfNeeded: attributes.size()))
    default:
        throw DalvikError.methodNotFound("Attributes->\(method)\(signature)")
    }
}

private func dvlHandleJsoupAttribute(_ vm: DalvikVM, _ method: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    guard receiver != 0, let state: DVLJsoupAttributeState = vm.nativeObject(for: receiver) else {
        throw DalvikError.runtime("Attribut HTML non initialisé.")
    }
    switch method {
    case "getKey": return .object(vm.newString(state.attribute.getKey()))
    case "getValue": return .object(vm.newString(state.attribute.getValue()))
    case "html", "toString": return .object(vm.newString(state.attribute.html()))
    default:
        throw DalvikError.methodNotFound("Attribute->\(method)")
    }
}

// MARK: - Fallback for extension helpers

private func dvlJsoupFallback(_ vm: DalvikVM, _ classDesc: String, _ method: String, _ signature: String, _ receiver: UInt32, _ args: [DVValue]) throws -> DVValue {
    if method == "asJsoup" {
        guard let first = args.first, first.kind == DVKind.object, first.ref != 0 else {
            throw DalvikError.runtime("Réponse HTTP absente pour asJsoup.")
        }
        let html = DalvikPlatformSupport.responseBodyString(vm, responseRef: first.ref)
        let document = try SwiftSoup.parse(html, "")
        return .object(dvlWrapElement(vm, document))
    }
    if method == "parse", classDesc.contains("Jsoup") || classDesc.hasPrefix("Lorg/jsoup/") {
        let html = DVLSupport.stringArg(vm, args, 0) ?? ""
        let baseUri = DVLSupport.stringArg(vm, args, 1) ?? ""
        return .object(dvlWrapElement(vm, try SwiftSoup.parse(html, baseUri)))
    }
    throw DalvikError.methodNotFound("\(classDesc)->\(method)\(signature)")
}
