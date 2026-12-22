// The live collections of the native form and select bindings.

nonisolated func justFormListedControls(_ form: JustHostNode) -> [JustHostNode] {
    justFormControls(form).filter { justFormTag($0) != "input" || justFormInputType($0) != "image" }
}

nonisolated private func justFormImages(_ form: JustHostNode) -> [JustHostNode] {
    justFormCollect(form, includeRoot: false) { justFormTag($0) == "img" && justFormOwner($0) === form }
}

nonisolated func justFormMatchingControls(_ form: JustHostNode, name: String, includeImages: Bool) -> [JustHostNode] {
    guard !name.isEmpty else { return [] }
    let matches: (JustHostNode) -> Bool = { justFormAttr($0, "id") == name || justFormAttr($0, "name") == name }
    let controls = justFormListedControls(form).filter(matches)
    return controls.isEmpty && includeImages ? justFormImages(form).filter(matches) : controls
}

nonisolated private func justFormCollection(_ h: JustHeapPtr, _ node: JustHostNode, _ kind: JustDOMCollection.Kind,
                                          _ interface: StaticString) -> JustValue {
    guard let id = justIDLInterfaceId(h, interface) else { return .undefined }
    return justDOMNewCollection(h, JustDOMCollection(root: node, kind: kind), interface: id)
}

nonisolated private func justFormNamedItem(_ h: JustHeapPtr, _ form: JustHostNode, _ name: String, includeImages: Bool,
                                          missing: JustValue) -> JustValue {
    let items = justFormMatchingControls(form, name: name, includeImages: includeImages)
    guard let first = items.first else { return missing }
    if items.count == 1 { return justDOMWrap(h, first) }
    return justFormCollection(h, form, .formNamed(name, includeImages: includeImages), "RadioNodeList")
}

nonisolated private func justFormListIndex(_ h: JustHeapPtr, _ list: [JustHostNode], _ index: UInt32, missing: JustValue) -> JustValue {
    guard let i = Int(exactly: index), list.indices.contains(i) else { return missing }
    return justDOMWrap(h, list[i])
}

nonisolated func justImpl_HTMLFormElement_get_elements(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justFormCollection(h, justDOMN(object), .formControls, "HTMLFormControlsCollection")
}

nonisolated func justImpl_HTMLFormElement_get_length(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> UInt32 {
    UInt32(clamping: justFormListedControls(justDOMN(object)).count)
}

nonisolated func justImpl_HTMLFormElement_indexedGet(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: UInt32) -> JustValue {
    justFormListIndex(h, justFormListedControls(justDOMN(object)), index, missing: .uninitialized)
}

nonisolated func justImpl_HTMLFormElement_indexedLength(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> UInt32 {
    justImpl_HTMLFormElement_get_length(h, object)
}

nonisolated func justImpl_HTMLFormElement_namedGet(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ atom: JustAtom) -> JustValue {
    justFormNamedItem(h, justDOMN(object), justAtomToSwiftString(h, atom), includeImages: true, missing: .uninitialized)
}

nonisolated func justImpl_HTMLFormElement_namedKeys(_ h: JustHeapPtr, _ object: JustHTMLElementObject,
                                                   _ keys: UnsafeMutablePointer<JustValueList>) -> Int32 {
    let form = justDOMN(object)
    var seen = Set<String>()
    for node in justFormListedControls(form) + justFormImages(form) {
        for attribute in ["id", "name"] {
            if let value = justFormAttr(node, attribute), !value.isEmpty, seen.insert(value).inserted {
                justListAppend(h, &keys.pointee, justNewString(h, value))
            }
        }
    }
    return 1
}

nonisolated func justImpl_HTMLFormControlsCollection_namedItem(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: JustValue) -> JustValue {
    guard let c = justDOMCollectionOf(h, object) else { return .null }
    return justFormNamedItem(h, c.root, justDOMStr(h, name), includeImages: false, missing: .null)
}

nonisolated func justImpl_HTMLFormControlsCollection_namedGet(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ atom: JustAtom) -> JustValue {
    guard let c = justDOMCollectionOf(h, object) else { return .uninitialized }
    return justFormNamedItem(h, c.root, justAtomToSwiftString(h, atom), includeImages: false, missing: .uninitialized)
}

nonisolated func justImpl_HTMLFormControlsCollection_namedKeys(_ h: JustHeapPtr, _ object: JustHTMLElementObject,
                                                             _ keys: UnsafeMutablePointer<JustValueList>) -> Int32 {
    justImpl_HTMLCollection_namedKeys(h, object, keys)
}

nonisolated func justImpl_RadioNodeList_get_value(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    let state = justDOMPage(h).forms
    let first = justDOMCollectionOf(h, object)?.items.first { justFormTag($0) == "input" && justFormInputType($0) == "radio" && justFormCheckedness(state, $0) }
    return justDOMNewStr(h, first.map { justFormInputValue(state, $0) } ?? "")
}

nonisolated func justImpl_RadioNodeList_set_value(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ value: JustValue) {
    let target = justDOMStr(h, value)
    let state = justDOMPage(h).forms
    if let first = justDOMCollectionOf(h, object)?.items.first(where: {
        justFormTag($0) == "input" && justFormInputType($0) == "radio" && justFormInputValue(state, $0) == target
    }) { justDOMSetChecked(h, first, true) }
}

nonisolated func justImpl_HTMLFieldSetElement_get_elements(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justFormCollection(h, justDOMN(object), .fieldsetControls, "HTMLCollection")
}

nonisolated func justImpl_HTMLSelectElement_get_options(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justFormCollection(h, justDOMN(object), .selectOptions, "HTMLOptionsCollection")
}

nonisolated func justImpl_HTMLSelectElement_get_selectedOptions(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justFormCollection(h, justDOMN(object), .selectedOptions, "HTMLCollection")
}

nonisolated private func justFormSetOptionCount(_ h: JustHeapPtr, _ select: JustHostNode, _ length: UInt32) {
    let current = justFormOptions(select)
    if length > 100_000 || Int(exactly: length) == nil {
        justThrowDOMException(h, "IndexSizeError", "The requested length is too large.")
        return
    }
    let target = Int(length)
    if target < current.count {
        for option in current[target...].reversed() { justDOMRemove(h, option) }
    } else if target > current.count, let document = select.justOwnerDocument {
        for _ in current.count..<target {
            guard let node = document.justCreateElement(localName: "option", namespaceURI: justHTMLNamespace, prefix: nil) else {
                justThrowDOMException(h, "NotSupportedError", nil)
                return
            }
            justDOMInsert(h, node, into: select, before: nil)
        }
    }
}

nonisolated func justImpl_HTMLSelectElement_get_length(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> UInt32 {
    UInt32(clamping: justFormOptions(justDOMN(object)).count)
}

nonisolated func justImpl_HTMLSelectElement_set_length(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ length: UInt32) {
    justFormSetOptionCount(h, justDOMN(object), length)
}

nonisolated func justImpl_HTMLSelectElement_item(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: UInt32) -> JustValue {
    justFormListIndex(h, justFormOptions(justDOMN(object)), index, missing: .null)
}

nonisolated func justImpl_HTMLSelectElement_namedItem(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ name: JustValue) -> JustValue {
    let query = justDOMStr(h, name)
    guard !query.isEmpty else { return .null }
    return justDOMWrapOrNull(h, justFormOptions(justDOMN(object)).first { justFormAttr($0, "id") == query || justFormAttr($0, "name") == query })
}

nonisolated func justImpl_HTMLSelectElement_indexedGet(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: UInt32) -> JustValue {
    justFormListIndex(h, justFormOptions(justDOMN(object)), index, missing: .uninitialized)
}

nonisolated func justImpl_HTMLSelectElement_indexedLength(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> UInt32 {
    justImpl_HTMLSelectElement_get_length(h, object)
}

nonisolated func justImpl_HTMLOptionsCollection_get_length(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> UInt32 {
    justImpl_HTMLCollection_get_length(h, object)
}

nonisolated func justImpl_HTMLOptionsCollection_set_length(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ length: UInt32) {
    if let c = justDOMCollectionOf(h, object) { justFormSetOptionCount(h, c.root, length) }
}

nonisolated func justImpl_HTMLOptionsCollection_get_selectedIndex(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Int32 {
    guard let c = justDOMCollectionOf(h, object) else { return -1 }
    return justFormSelectionIndex(h, c.root)
}

nonisolated func justImpl_HTMLOptionsCollection_set_selectedIndex(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ index: Int32) {
    if let c = justDOMCollectionOf(h, object) { justFormSetSelectionIndex(h, c.root, index) }
}
