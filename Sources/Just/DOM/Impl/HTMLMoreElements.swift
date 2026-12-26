// DOM/Impl/HTMLMoreElements.swift — HTML-MORE-ELEMENTS: the HTML element interfaces WebKit exposes that Just wrapped
// as plain HTMLElement / HTMLUnknownElement (object, embed, meter, progress, output, datalist, map, menu, dir, param,
// frame, frameset, marquee, font), with WebKit's members (Tools/just-idl/Overlay/dom-html-more.idl), and the `Option`
// legacy factory (HTML §4.10.10). Meter and progress follow the HTML value algorithms (§4.10.13 / §4.10.14); output keeps
// a default value override (§4.10.12); object and output are listed but never candidates for constraint validation;
// object / frame have no nested browsing context here (contentDocument / contentWindow null, as WebKit for a plug-in
// object). `JUST_HTML_MORE_ELEMENTS_LEGACY=1` = these tags wrap as before and the interfaces and `Option` are hidden.

import Foundation

nonisolated let justHTMLMoreElementsLegacy = ProcessInfo.processInfo.environment["JUST_HTML_MORE_ELEMENTS_LEGACY"] == "1"

/// Tag -> interface for the tags this file adds (consulted by `justHTMLElementInterfaceFor` before the generic set).
nonisolated let justHTMLMoreTagInterfaces: [String: StaticString] = [
    "object": "HTMLObjectElement", "embed": "HTMLEmbedElement", "meter": "HTMLMeterElement",
    "progress": "HTMLProgressElement", "output": "HTMLOutputElement", "datalist": "HTMLDataListElement",
    "map": "HTMLMapElement", "menu": "HTMLMenuElement", "dir": "HTMLDirectoryElement", "param": "HTMLParamElement",
    "frame": "HTMLFrameElement", "frameset": "HTMLFrameSetElement", "marquee": "HTMLMarqueeElement",
    "font": "HTMLFontElement",
]

/// The interface names the legacy switch hides.
nonisolated let justHTMLMoreInterfaceNames: [String] = [
    "HTMLObjectElement", "HTMLEmbedElement", "HTMLMeterElement", "HTMLProgressElement", "HTMLOutputElement",
    "HTMLDataListElement", "HTMLMapElement", "HTMLMenuElement", "HTMLDirectoryElement", "HTMLParamElement",
    "HTMLFrameElement", "HTMLFrameSetElement", "HTMLMarqueeElement", "HTMLFontElement",
]

// MARK: - Shared helpers

/// HTML "rules for parsing floating-point number values" (§2.3.4.3): leading ASCII whitespace skipped, then the
/// longest number prefix; nil when there is none.
nonisolated func justHTMLParseFloatPrefix(_ s: String) -> Double? {
    let u = Array(s.utf8)
    var i = 0
    while i < u.count, u[i] == 32 || u[i] == 9 || u[i] == 10 || u[i] == 12 || u[i] == 13 { i += 1 }
    let start = i
    if i < u.count, u[i] == 45 || u[i] == 43 { i += 1 }
    let digits0 = i
    while i < u.count, (48...57).contains(u[i]) { i += 1 }
    var hasDigits = i > digits0
    if i < u.count, u[i] == 46 {
        let f0 = i + 1
        var j = f0
        while j < u.count, (48...57).contains(u[j]) { j += 1 }
        if j > f0 { hasDigits = true; i = j } else if hasDigits { i = f0 - 1 }
    }
    guard hasDigits else { return nil }
    if i < u.count, u[i] == 101 || u[i] == 69 {
        var j = i + 1
        if j < u.count, u[j] == 45 || u[j] == 43 { j += 1 }
        let e0 = j
        while j < u.count, (48...57).contains(u[j]) { j += 1 }
        if j > e0 { i = j }
    }
    var text = String(decoding: u[start..<i], as: UTF8.self)
    if text.hasPrefix("+") { text.removeFirst() }
    guard let d = Double(text), d.isFinite else { return nil }
    return d == 0 ? 0 : d
}

nonisolated private func justMoreAttrDouble(_ o: JustHTMLElementObject, _ name: String) -> Double? {
    justDOMAttrByNS(justDOMN(o), nil, name).flatMap { justHTMLParseFloatPrefix($0.value) }
}

nonisolated private func justMoreSetDouble(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ name: String, _ v: Double) {
    justDOMSetAttr(h, justDOMN(o), JustHostAttribute(name, justNumberToString(v)))
}

/// The labels of a labelable element (`label` elements whose labeled control is `node`), in tree order.
nonisolated func justHTMLLabelsList(_ h: JustHeapPtr, _ node: JustHostNode) -> JustValue {
    let root = justDOMRoot(node, composed: false)
    var labels: [JustHostNode] = []
    justDOMForEachDescendant(root) { n in
        if n.justKind == .element, n.justLocalName == "label", justDOMIsHTML(n), justDOMLabeledControl(n) === node {
            labels.append(n)
        }
    }
    return justDOMNewCollection(h, JustDOMCollection(root: node, kind: .snapshot, items: labels), list: true)
}

// MARK: - Option factory (HTML §4.10.10)

nonisolated func justImpl_HTMLOptionElement_factory_Option(_ h: JustHeapPtr, _ newTarget: JustValue, _ text: JustValue,
                                                          _ value: JustValue, _ defaultSelected: Bool,
                                                          _ selected: Bool) -> JustValue {
    guard let doc = justDOMCurrentDocument(h),
          let node = doc.justCreateElement(localName: "option", namespaceURI: justHTMLNamespace, prefix: nil) else {
        justThrowDOMException(h, "NotSupportedError", nil)
        return .exception
    }
    let label = justDOMStr(h, text)
    if !label.isEmpty, let t = doc.justCreateText(label) { justDOMReplaceAll(h, t, in: node) }
    if !value.isUndefined { justDOMSetAttrQName(h, node, "value", justDOMStr(h, value)) }
    if defaultSelected { justDOMSetAttrQName(h, node, "selected", "") }
    let wrapper = justDOMWrap(h, node, newTarget: newTarget)
    guard wrapper.isObj else { return wrapper }
    if selected || defaultSelected { justImpl_HTMLOptionElement_set_selected(h, wrapper.objPtr, selected) }
    return wrapper
}

// MARK: - HTMLObjectElement / HTMLEmbedElement / HTMLFrameElement

nonisolated func justImpl_HTMLObjectElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}
nonisolated func justImpl_HTMLObjectElement_get_contentDocument(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue { .null }
nonisolated func justImpl_HTMLObjectElement_get_contentWindow(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue { .null }
nonisolated func justImpl_HTMLObjectElement_getSVGDocument(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue { .null }
nonisolated func justImpl_HTMLObjectElement_get_willValidate(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { false }
nonisolated func justImpl_HTMLObjectElement_get_validity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, o)
}
nonisolated func justImpl_HTMLObjectElement_get_validationMessage(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, "")
}
nonisolated func justImpl_HTMLObjectElement_setCustomValidity(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, o, error)
}
nonisolated func justImpl_HTMLObjectElement_checkValidity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { true }
nonisolated func justImpl_HTMLObjectElement_reportValidity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { true }

nonisolated func justImpl_HTMLEmbedElement_getSVGDocument(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue { .null }
nonisolated func justImpl_HTMLFrameElement_get_contentDocument(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue { .null }
nonisolated func justImpl_HTMLFrameElement_get_contentWindow(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue { .null }

// MARK: - HTMLMeterElement (§4.10.14)

nonisolated private func justMeterBounds(_ o: JustHTMLElementObject) -> (min: Double, max: Double) {
    let mn = justMoreAttrDouble(o, "min") ?? 0
    let mx = Swift.max(justMoreAttrDouble(o, "max") ?? 1, mn)
    return (mn, mx)
}
nonisolated func justImpl_HTMLMeterElement_get_min(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double { justMeterBounds(o).min }
nonisolated func justImpl_HTMLMeterElement_get_max(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double { justMeterBounds(o).max }
nonisolated func justImpl_HTMLMeterElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let b = justMeterBounds(o)
    return Swift.min(Swift.max(justMoreAttrDouble(o, "value") ?? 0, b.min), b.max)
}
nonisolated func justImpl_HTMLMeterElement_get_low(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let b = justMeterBounds(o)
    return Swift.min(Swift.max(justMoreAttrDouble(o, "low") ?? b.min, b.min), b.max)
}
nonisolated func justImpl_HTMLMeterElement_get_high(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let b = justMeterBounds(o), low = justImpl_HTMLMeterElement_get_low(h, o)
    return Swift.min(Swift.max(justMoreAttrDouble(o, "high") ?? b.max, low), b.max)
}
nonisolated func justImpl_HTMLMeterElement_get_optimum(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let b = justMeterBounds(o)
    return Swift.min(Swift.max(justMoreAttrDouble(o, "optimum") ?? (b.min + b.max) / 2, b.min), b.max)
}
nonisolated func justImpl_HTMLMeterElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) { justMoreSetDouble(h, o, "value", v) }
nonisolated func justImpl_HTMLMeterElement_set_min(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) { justMoreSetDouble(h, o, "min", v) }
nonisolated func justImpl_HTMLMeterElement_set_max(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) { justMoreSetDouble(h, o, "max", v) }
nonisolated func justImpl_HTMLMeterElement_set_low(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) { justMoreSetDouble(h, o, "low", v) }
nonisolated func justImpl_HTMLMeterElement_set_high(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) { justMoreSetDouble(h, o, "high", v) }
nonisolated func justImpl_HTMLMeterElement_set_optimum(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) { justMoreSetDouble(h, o, "optimum", v) }
nonisolated func justImpl_HTMLMeterElement_get_labels(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justHTMLLabelsList(h, justDOMN(o))
}

// MARK: - HTMLProgressElement (§4.10.13)

nonisolated private func justProgressMax(_ o: JustHTMLElementObject) -> Double {
    if let m = justMoreAttrDouble(o, "max"), m > 0 { return m }
    return 1
}
nonisolated func justImpl_HTMLProgressElement_get_max(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double { justProgressMax(o) }
nonisolated func justImpl_HTMLProgressElement_set_max(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) {
    if v > 0 { justMoreSetDouble(h, o, "max", v) }
}
nonisolated func justImpl_HTMLProgressElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    guard let v = justMoreAttrDouble(o, "value") else { return 0 }
    return Swift.min(Swift.max(v, 0), justProgressMax(o))
}
nonisolated func justImpl_HTMLProgressElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Double) {
    justMoreSetDouble(h, o, "value", v)
}
nonisolated func justImpl_HTMLProgressElement_get_position(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    guard justMoreAttrDouble(o, "value") != nil else { return -1 }
    return justImpl_HTMLProgressElement_get_value(h, o) / justProgressMax(o)
}
nonisolated func justImpl_HTMLProgressElement_get_labels(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justHTMLLabelsList(h, justDOMN(o))
}

// MARK: - HTMLOutputElement (§4.10.12)

nonisolated func justImpl_HTMLOutputElement_get_htmlFor(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImplNewWrapper(h, "DOMTokenList", JustHostTokenList(justDOMN(o), attribute: "for"))
}
nonisolated func justImpl_HTMLOutputElement_get_form(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justFormOwner(justDOMN(o)))
}
nonisolated func justImpl_HTMLOutputElement_get_type(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, "output")
}
nonisolated func justImpl_HTMLOutputElement_get_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justDOMTextContent(justDOMN(o)) ?? "")
}
nonisolated func justImpl_HTMLOutputElement_set_value(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: JustValue) {
    let node = justDOMN(o)
    let entry = justFormsState(h).make(node)
    if entry.outputDefaultOverride == nil { entry.outputDefaultOverride = justDOMTextContent(node) ?? "" }
    justDOMSetTextContent(h, node, justDOMStr(h, v))
}
nonisolated func justImpl_HTMLOutputElement_get_defaultValue(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let node = justDOMN(o)
    if let override = justDOMPage(h).forms?.entry(node)?.outputDefaultOverride { return justDOMNewStr(h, override) }
    return justDOMNewStr(h, justDOMTextContent(node) ?? "")
}
nonisolated func justImpl_HTMLOutputElement_set_defaultValue(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: JustValue) {
    let node = justDOMN(o), s = justDOMStr(h, v)
    if let entry = justDOMPage(h).forms?.entry(node), entry.outputDefaultOverride != nil {
        entry.outputDefaultOverride = s
    } else {
        justDOMSetTextContent(h, node, s)
    }
}
nonisolated func justImpl_HTMLOutputElement_get_labels(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justHTMLLabelsList(h, justDOMN(o))
}
nonisolated func justImpl_HTMLOutputElement_get_willValidate(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { false }
nonisolated func justImpl_HTMLOutputElement_get_validity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, o)
}
nonisolated func justImpl_HTMLOutputElement_get_validationMessage(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, "")
}
nonisolated func justImpl_HTMLOutputElement_setCustomValidity(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, o, error)
}
nonisolated func justImpl_HTMLOutputElement_checkValidity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { true }
nonisolated func justImpl_HTMLOutputElement_reportValidity(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool { true }

/// Form reset for an output (§4.10.12): the children become the default value and the override is cleared.
nonisolated func justHTMLOutputReset(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard let entry = justDOMPage(h).forms?.entry(node), let override = entry.outputDefaultOverride else { return }
    justDOMSetTextContent(h, node, override)
    entry.outputDefaultOverride = nil
}

// MARK: - HTMLDataListElement / HTMLMapElement

nonisolated func justImpl_HTMLDataListElement_get_options(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(o), kind: .htmlElements(["option"], requiring: nil)), list: false)
}
nonisolated func justImpl_HTMLMapElement_get_areas(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(o), kind: .htmlElements(["area"], requiring: nil)), list: false)
}

// MARK: - HTMLMarqueeElement (§16.3.2; WebKit's defaults)

nonisolated private func justMarqueeUInt(_ o: JustHTMLElementObject, _ name: String, _ fallback: UInt32) -> UInt32 {
    guard let raw = justDOMAttrByNS(justDOMN(o), nil, name)?.value, let d = justHTMLParseFloatPrefix(raw),
          d >= 0, d <= 2_147_483_647 else { return fallback }
    return UInt32(d)
}
nonisolated func justImpl_HTMLMarqueeElement_get_loop(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Int32 {
    guard let raw = justDOMAttrByNS(justDOMN(o), nil, "loop")?.value, let d = justHTMLParseFloatPrefix(raw),
          d > 0 || d == -1, d <= 2_147_483_647 else { return -1 }
    return Int32(d)
}
nonisolated func justImpl_HTMLMarqueeElement_set_loop(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: Int32) {
    if v > 0 || v == -1 { justDOMSetAttr(h, justDOMN(o), JustHostAttribute("loop", String(v))) }
    else { justThrowDOMException(h, "IndexSizeError", nil) }
}
nonisolated func justImpl_HTMLMarqueeElement_get_scrollAmount(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justMarqueeUInt(o, "scrollamount", 6)
}
nonisolated func justImpl_HTMLMarqueeElement_set_scrollAmount(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: UInt32) {
    justDOMSetAttr(h, justDOMN(o), JustHostAttribute("scrollamount", String(v > 2_147_483_647 ? 6 : v)))
}
nonisolated func justImpl_HTMLMarqueeElement_get_scrollDelay(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justMarqueeUInt(o, "scrolldelay", 85)
}
nonisolated func justImpl_HTMLMarqueeElement_set_scrollDelay(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ v: UInt32) {
    justDOMSetAttr(h, justDOMN(o), JustHostAttribute("scrolldelay", String(v > 2_147_483_647 ? 85 : v)))
}
/// No marquee animation runs here (the renderer draws marquee content statically), so start / stop have nothing to do.
nonisolated func justImpl_HTMLMarqueeElement_start(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {}
nonisolated func justImpl_HTMLMarqueeElement_stop(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {}
