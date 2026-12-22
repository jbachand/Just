// DOM-21 live token lists and the HTML/SVG dataset map over the embedder's attributes.

nonisolated final class JustHostTokenList: JustWrapperImpl {
    let node: JustHostNode
    let attribute: String
    private var tokenSource: [UInt16] = []
    private var cachedTokens: [[UInt16]] = []

    init(_ node: JustHostNode, attribute: String) {
        self.node = node
        self.attribute = attribute
    }

    var contentAttribute: JustHostAttribute? { justDOMAttrByNS(node, nil, attribute) }
    var value: String { contentAttribute?.value ?? "" }

    var tokens: [[UInt16]] {
        let source = value.utf16
        if !source.elementsEqual(tokenSource) {
            tokenSource = Array(source)
            var seen: Set<[UInt16]> = []
            cachedTokens = tokenSource.split(whereSeparator: JustTokenList.isWS).compactMap {
                let token = Array($0)
                return seen.insert(token).inserted ? token : nil
            }
        }
        return cachedTokens
    }

    func store(_ h: JustHeapPtr, _ text: String) {
        justDOMSetAttr(h, node, JustHostAttribute(attribute, text))
    }

    func update(_ h: JustHeapPtr, _ tokens: [[UInt16]]) {
        guard !tokens.isEmpty || contentAttribute != nil else { return }
        store(h, tokens.map { String(decoding: $0, as: UTF16.self) }.joined(separator: " "))
    }
}

nonisolated func justImpl_Element_get_classList(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "DOMTokenList", JustHostTokenList(justDOMN(o), attribute: "class"))
}

nonisolated func justImpl_HTMLScriptElement_get_blocking(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "DOMTokenList", JustHostTokenList(justDOMN(o), attribute: "blocking"))
}

nonisolated func justImpl_DOMTokenList_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justImplOf(o, JustHostTokenList.self).tokens.count)
}

nonisolated func justImpl_DOMTokenList_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justImpl_DOMTokenList_get_length(h, o)
}

nonisolated func justImpl_DOMTokenList_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    let tokens = justImplOf(o, JustHostTokenList.self).tokens
    guard Int(index) < tokens.count else { return .uninitialized }
    return justDOMNewStr(h, String(decoding: tokens[Int(index)], as: UTF16.self))
}

nonisolated func justImpl_DOMTokenList_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    let result = justImpl_DOMTokenList_indexedGet(h, o, index)
    return result.isUninitialized ? .null : result
}

nonisolated func justImpl_DOMTokenList_get_value(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justImplOf(o, JustHostTokenList.self).value)
}

nonisolated func justImpl_DOMTokenList_set_value(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justImplOf(o, JustHostTokenList.self).store(h, justDOMStr(h, value))
}

nonisolated func justImpl_DOMTokenList_contains(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) -> Bool {
    justImplOf(o, JustHostTokenList.self).tokens.contains(Array(justDOMStr(h, value).utf16))
}

nonisolated private func justDOMToken(_ h: JustHeapPtr, _ arg: JustValue) -> [UInt16]? {
    let value = justDOMStr(h, arg)
    let token = Array(value.utf16)
    if token.isEmpty {
        justThrowDOMException(h, "SyntaxError", "The token provided must not be empty.")
        return nil
    }
    if token.contains(where: JustTokenList.isWS) {
        justThrowDOMException(h, "InvalidCharacterError",
                             "The token provided ('\(value)') contains HTML space characters, which are not valid in tokens.")
        return nil
    }
    return token
}

nonisolated private func justDOMTokenArguments(_ h: JustHeapPtr, _ args: JustValueList) -> [[UInt16]]? {
    var result: [[UInt16]] = []
    for index in 0..<args.count {
        guard let token = justDOMToken(h, args.ptr.unsafelyUnwrapped[index]) else { return nil }
        result.append(token)
    }
    return result
}

nonisolated func justImpl_DOMTokenList_add(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ args: JustValueList) {
    guard let added = justDOMTokenArguments(h, args) else { return }
    let list = justImplOf(o, JustHostTokenList.self)
    var tokens = list.tokens
    var seen = Set(tokens)
    tokens.append(contentsOf: added.filter { seen.insert($0).inserted })
    list.update(h, tokens)
}

nonisolated func justImpl_DOMTokenList_remove(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ args: JustValueList) {
    guard let removed = justDOMTokenArguments(h, args) else { return }
    let list = justImplOf(o, JustHostTokenList.self)
    let removedSet = Set(removed)
    list.update(h, list.tokens.filter { !removedSet.contains($0) })
}

nonisolated func justImpl_DOMTokenList_toggle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue,
                                             _ force: Bool?) -> Bool {
    guard let token = justDOMToken(h, value) else { return false }
    let list = justImplOf(o, JustHostTokenList.self)
    var tokens = list.tokens
    if let index = tokens.firstIndex(of: token) {
        if force == true { return true }
        tokens.remove(at: index)
        list.update(h, tokens)
        return false
    }
    if force == false { return false }
    tokens.append(token)
    list.update(h, tokens)
    return true
}

nonisolated func justImpl_DOMTokenList_replace(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue,
                                              _ newValue: JustValue) -> Bool {
    guard let token = justDOMToken(h, value), let replacement = justDOMToken(h, newValue) else { return false }
    let list = justImplOf(o, JustHostTokenList.self)
    var tokens = list.tokens
    guard let oldIndex = tokens.firstIndex(of: token) else { return false }
    if let newIndex = tokens.firstIndex(of: replacement), newIndex != oldIndex {
        tokens[min(oldIndex, newIndex)] = replacement
        tokens.remove(at: max(oldIndex, newIndex))
    } else {
        tokens[oldIndex] = replacement
    }
    list.update(h, tokens)
    return true
}

nonisolated func justImpl_DOMTokenList_supports(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) -> Bool {
    let list = justImplOf(o, JustHostTokenList.self)
    if list.attribute == "blocking" { return justDOMStr(h, value).lowercased() == "render" }
    guard let tokens = JustTokenList.supportedTokens(element: list.node.justLocalName, attribute: list.attribute) else {
        _ = justThrow(h, .typeError, "DOMTokenList has no supported tokens.")
        return false
    }
    return tokens.contains(justDOMStr(h, value).lowercased())
}

nonisolated final class JustDOMDataset: JustWrapperImpl {
    let node: JustHostNode
    init(_ node: JustHostNode) { self.node = node }
}

nonisolated func justImpl_HTMLElement_get_dataset(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "DOMStringMap", JustDOMDataset(justDOMN(o)))
}

nonisolated func justImpl_SVGElement_get_dataset(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_HTMLElement_get_dataset(h, o)
}

nonisolated private func justDOMDatasetAttr(_ property: String) -> String? {
    let name = Array(property.utf8)
    var attr = Array("data-".utf8)
    for (index, byte) in name.enumerated() {
        if byte == 45, index + 1 < name.count, (97...122).contains(name[index + 1]) { return nil }
        if (65...90).contains(byte) {
            attr.append(45)
            attr.append(byte + 32)
        } else {
            attr.append(byte)
        }
    }
    return String(decoding: attr, as: UTF8.self)
}

nonisolated private func justDOMDatasetKey(_ attribute: JustHostAttribute) -> String? {
    guard attribute.namespaceURI == nil, attribute.localName.utf8.starts(with: "data-".utf8) else { return nil }
    let attr = Array(attribute.localName.utf8.dropFirst(5))
    var name: [UInt8] = []
    var index = 0
    while index < attr.count {
        let byte = attr[index]
        if (65...90).contains(byte) { return nil }
        if byte == 45, index + 1 < attr.count, (97...122).contains(attr[index + 1]) {
            name.append(attr[index + 1] - 32)
            index += 2
        } else {
            name.append(byte)
            index += 1
        }
    }
    return String(decoding: name, as: UTF8.self)
}

nonisolated func justImpl_DOMStringMap_namedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) -> JustValue {
    let node = justImplOf(o, JustDOMDataset.self).node
    guard let name = justDOMDatasetAttr(justAtomToSwiftString(h, atom)),
          let value = justDOMAttrByNS(node, nil, name)?.value else { return .uninitialized }
    return justDOMNewStr(h, value)
}

nonisolated func justImpl_DOMStringMap_namedKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                  _ list: UnsafeMutablePointer<JustValueList>) -> Int32 {
    for attribute in justImplOf(o, JustDOMDataset.self).node.justAttributes {
        if let key = justDOMDatasetKey(attribute) { justListAppend(h, &list.pointee, justDOMNewStr(h, key)) }
    }
    return 0
}

nonisolated func justImpl_DOMStringMap_namedSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                 _ atom: JustAtom, _ value: JustValue) -> Int32 {
    let key = justAtomToSwiftString(h, atom)
    guard let attribute = justDOMDatasetAttr(key) else {
        justThrowDOMException(h, "SyntaxError", nil)
        return -1
    }
    guard justDOMValidName(attribute) else {
        justThrowDOMException(h, "InvalidCharacterError", nil)
        return -1
    }
    let node = justImplOf(o, JustDOMDataset.self).node
    justDOMSetAttr(h, node, JustHostAttribute(attribute, justDOMStr(h, value)))
    return 1
}

nonisolated func justImpl_DOMStringMap_namedDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) -> Int32 {
    let node = justImplOf(o, JustDOMDataset.self).node
    if let name = justDOMDatasetAttr(justAtomToSwiftString(h, atom)), let attribute = justDOMAttrByNS(node, nil, name) {
        justDOMRemoveAttr(h, node, attribute)
    }
    return 1
}
