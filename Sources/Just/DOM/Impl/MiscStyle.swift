// Native CSSStyleDeclaration / CSSStyleProperties. An inline declaration follows the host's style attribute.
import Foundation

nonisolated private final class JustStyleDeclaration {
    let node: JustHostNode?
    /// CSS-RULES: a rule's declarations (DOM/Impl/CSSRules.swift); edits rewrite the rule.
    let rule: JustInlineCSSRule?
    let computed: [(name: String, value: String)]
    var block = JustCSSBlock()
    var parsedAttribute: String?

    init(node: JustHostNode) { self.node = node; rule = nil; computed = [] }
    init(rule: JustInlineCSSRule) { node = nil; self.rule = rule; computed = [] }
    init(computed: [(name: String, value: String)]) { node = nil; rule = nil; self.computed = computed }

    /// Inline or rule declarations (editable), not a computed style.
    var live: Bool { node != nil || rule != nil }

    func refresh() {
        if let rule {
            let body = justCSSRuleBody(rule) ?? ""
            if parsedAttribute != body { block.parse(body); parsedAttribute = body }
            return
        }
        guard let node else { return }
        let attribute = justDOMAttrByNS(node, nil, "style")?.value
        if parsedAttribute != attribute {
            block.parse(attribute ?? "")
            parsedAttribute = attribute
        }
    }

    func commit(_ h: JustHeapPtr) {
        if let rule {
            let text = block.cssText
            justCSSRuleSetBody(h, rule, text)
            parsedAttribute = justCSSRuleBody(rule)
            return
        }
        if let node { write(h, node) }
    }

    func write(_ h: JustHeapPtr, _ node: JustHostNode) {
        let text = block.cssText
        parsedAttribute = text
        justDOMSetAttr(h, node, JustHostAttribute("style", text))
    }

    func propertyValue(_ property: String) -> String {
        if live {
            refresh()
            return block.value(property)
        }
        if property.hasPrefix("--") { return computed.first { $0.name == property }?.value ?? "" }
        let lower = justCSSASCIILower(property)
        if let item = computed.first(where: { $0.name == lower }) { return item.value }
        guard let id = JustCSSProps.resolve(lower) else { return "" }
        let canonical = JustCSSProps.name(id)
        return computed.first { $0.name == canonical }?.value ?? ""
    }

    var count: Int {
        refresh()
        return live ? block.count : computed.count
    }

    func item(_ index: Int) -> String? {
        refresh()
        if live { return block.item(index) }
        return computed.indices.contains(index) ? computed[index].name : nil
    }
}

nonisolated private func justNewStyleDeclaration(_ h: JustHeapPtr, _ style: JustStyleDeclaration) -> JustValue {
    guard let id = justIDLInterfaceId(h, "CSSStyleProperties") else { return .undefined }
    let cls = justIDLWrapperClass(h, id, finalize: justDOMSwiftPayloadFinalize)
    let payload = Unmanaged.passRetained(style as AnyObject).toOpaque()
    let result = justIDLNewWrapper(h, id, payload: payload, cls: cls)
    if result.isException { Unmanaged<AnyObject>.fromOpaque(payload).release() }
    return result
}

/// CSS-RULES: the CSSStyleProperties of a rule's declaration block.
nonisolated func justCSSRuleStyleValue(_ h: JustHeapPtr, _ rule: JustInlineCSSRule) -> JustValue {
    justNewStyleDeclaration(h, JustStyleDeclaration(rule: rule))
}

nonisolated func justCSSStyleComputed(_ h: JustHeapPtr, _ declarations: [(name: String, value: String)]) -> JustValue {
    justNewStyleDeclaration(h, JustStyleDeclaration(computed: declarations))
}

nonisolated private func justStyleDeclaration(_ o: JustHTMLElementObject) -> JustStyleDeclaration? {
    guard let payload = justHostPayload(o) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(payload).takeUnretainedValue() as? JustStyleDeclaration
}

nonisolated func justImpl_HTMLElement_get_style(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justNewStyleDeclaration(h, JustStyleDeclaration(node: justDOMN(o)))
}

nonisolated func justImpl_SVGElement_get_style(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLElement_get_style(h, o)
}

nonisolated func justImpl_MathMLElement_get_style(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLElement_get_style(h, o)
}

nonisolated private func justStyleReadOnly(_ h: JustHeapPtr) {
    justThrowDOMException(h, "NoModificationAllowedError", "The object can not be modified.")
}

nonisolated func justImpl_CSSStyleDeclaration_get_cssText(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    guard let style = justStyleDeclaration(o), style.live else { return justDOMNewStr(h, "") }
    style.refresh()
    return justDOMNewStr(h, style.block.cssText)
}

nonisolated func justImpl_CSSStyleDeclaration_set_cssText(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    guard let style = justStyleDeclaration(o), style.live else { justStyleReadOnly(h); return }
    style.block.parse(justDOMStr(h, value))
    style.commit(h)
}

nonisolated func justImpl_CSSStyleDeclaration_get_length(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    UInt32(clamping: justStyleDeclaration(o)?.count ?? 0)
}

nonisolated func justImpl_CSSStyleDeclaration_get_parentRule(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    guard let rule = justStyleDeclaration(o)?.rule else { return .null }
    return justCSSRuleValue(h, rule)
}

nonisolated func justImpl_CSSStyleDeclaration_item(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ index: UInt32) -> JustValue {
    justDOMNewStr(h, Int(exactly: index).flatMap { justStyleDeclaration(o)?.item($0) } ?? "")
}

nonisolated func justImpl_CSSStyleDeclaration_getPropertyValue(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ property: JustValue
) -> JustValue {
    justDOMNewStr(h, justStyleDeclaration(o)?.propertyValue(justDOMStr(h, property)) ?? "")
}

nonisolated func justImpl_CSSStyleDeclaration_getPropertyPriority(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ property: JustValue
) -> JustValue {
    guard let style = justStyleDeclaration(o), style.live else { return justDOMNewStr(h, "") }
    style.refresh()
    return justDOMNewStr(h, style.block.priority(justDOMStr(h, property)))
}

nonisolated private func justStyleSetProperty(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ property: String, _ value: String, _ priority: String
) {
    guard let style = justStyleDeclaration(o), style.live else { justStyleReadOnly(h); return }
    style.refresh()
    if style.block.setProperty(property, value, priority) { style.commit(h) }
}

nonisolated func justImpl_CSSStyleDeclaration_setProperty(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ property: JustValue, _ value: JustValue, _ priority: JustValue
) {
    justStyleSetProperty(h, o, justDOMStr(h, property), justDOMStr(h, value), justDOMStr(h, priority))
}

nonisolated func justImpl_CSSStyleDeclaration_removeProperty(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ property: JustValue
) -> JustValue {
    guard let style = justStyleDeclaration(o), style.live else {
        justStyleReadOnly(h)
        return .exception
    }
    style.refresh()
    guard let removed = style.block.removeProperty(justDOMStr(h, property)) else { return justDOMNewStr(h, "") }
    style.commit(h)
    return justDOMNewStr(h, removed)
}

nonisolated let justCSSPropGet: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let index = Int(justMagic(callee))
    let v = JustValue(bits: this)
    guard v.isObj, let id = justIDLInterfaceId(h, "CSSStyleProperties"), justIDLImplements(h, v, id),
          let style = justStyleDeclaration(v.objPtr) else {
        return justIDLThrowGetter(h, "CSSStyleProperties", justCSSAccessorNames[index])
    }
    return justDOMNewStr(h, style.propertyValue(JustCSSProps.name(Int(justCSSAccessorProp[index])))).bits
}

nonisolated let justCSSPropSet: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let index = Int(justMagic(callee))
    let v = JustValue(bits: this)
    guard v.isObj, let id = justIDLInterfaceId(h, "CSSStyleProperties"), justIDLImplements(h, v, id) else {
        return justIDLThrowSetter(h, "CSSStyleProperties", justCSSAccessorNames[index])
    }
    let input = justArg(argv, argc, 0)
    let value = input.isNull ? justDOMNewStr(h, "") : justToString(h, justDupped(input))
    guard !value.isException else { return value.bits }
    defer { justFree(h, value) }
    justStyleSetProperty(h, v.objPtr, JustCSSProps.name(Int(justCSSAccessorProp[index])), justDOMStr(h, value), "")
    return justIDLChecked(h, JustValue.undefined.bits)
}

nonisolated func justImpl_CSSStyleDeclaration_indexedGet(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ index: UInt32
) -> JustValue {
    guard let offset = Int(exactly: index), let name = justStyleDeclaration(o)?.item(offset) else { return .undefined }
    return justDOMNewStr(h, name)
}

nonisolated func justImpl_CSSStyleDeclaration_indexedLength(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justImpl_CSSStyleDeclaration_get_length(h, o)
}
