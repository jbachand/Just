// DOM-20: host-tree HTML element wrapper selection and non-trivial IDL attributes.
import Foundation

nonisolated private let justHTMLTagInterfaces: [String: StaticString] = [
    "a": "HTMLAnchorElement", "area": "HTMLAreaElement", "audio": "HTMLAudioElement",
    "base": "HTMLBaseElement", "blockquote": "HTMLQuoteElement", "body": "HTMLBodyElement", "br": "HTMLBRElement",
    "button": "HTMLButtonElement", "canvas": "HTMLCanvasElement", "caption": "HTMLTableCaptionElement",
    "col": "HTMLTableColElement",
    "colgroup": "HTMLTableColElement", "data": "HTMLDataElement", "del": "HTMLModElement",
    "details": "HTMLDetailsElement", "dialog": "HTMLDialogElement", "div": "HTMLDivElement", "dl": "HTMLDListElement",
    "fieldset": "HTMLFieldSetElement", "form": "HTMLFormElement", "h1": "HTMLHeadingElement",
    "h2": "HTMLHeadingElement", "h3": "HTMLHeadingElement", "h4": "HTMLHeadingElement",
    "h5": "HTMLHeadingElement", "h6": "HTMLHeadingElement", "head": "HTMLHeadElement", "hr": "HTMLHRElement",
    "html": "HTMLHtmlElement", "iframe": "HTMLIFrameElement", "img": "HTMLImageElement", "input": "HTMLInputElement",
    "ins": "HTMLModElement", "label": "HTMLLabelElement", "legend": "HTMLLegendElement", "li": "HTMLLIElement",
    "link": "HTMLLinkElement", "listing": "HTMLPreElement", "meta": "HTMLMetaElement", "ol": "HTMLOListElement",
    "optgroup": "HTMLOptGroupElement", "option": "HTMLOptionElement", "p": "HTMLParagraphElement",
    "picture": "HTMLPictureElement", "pre": "HTMLPreElement", "q": "HTMLQuoteElement", "script": "HTMLScriptElement",
    "select": "HTMLSelectElement", "slot": "HTMLSlotElement", "source": "HTMLSourceElement", "span": "HTMLSpanElement", "style": "HTMLStyleElement",
    "table": "HTMLTableElement", "tbody": "HTMLTableSectionElement", "td": "HTMLTableCellElement",
    "template": "HTMLTemplateElement", "textarea": "HTMLTextAreaElement", "tfoot": "HTMLTableSectionElement", "th": "HTMLTableCellElement",
    "thead": "HTMLTableSectionElement", "time": "HTMLTimeElement", "title": "HTMLTitleElement",
    "tr": "HTMLTableRowElement", "ul": "HTMLUListElement", "video": "HTMLVideoElement", "xmp": "HTMLPreElement"
]

nonisolated private let justGenericHTMLTags: Set<String> = [
    "abbr", "acronym", "address", "article", "aside", "b", "basefont", "bdi", "bdo", "big",
    "center", "cite", "code", "datalist", "dd", "dfn", "dt", "em", "embed", "figcaption", "figure", "font",
    "footer", "frame", "frameset", "header", "hgroup", "i", "kbd", "main", "map", "mark", "menu", "meter",
    "nav", "nobr", "noembed", "noframes", "noscript", "object", "output", "param", "plaintext", "progress",
    "rb", "rp", "rt", "rtc", "ruby", "s", "samp", "search", "section", "small", "strike",
    "strong", "sub", "summary", "sup", "track", "tt", "u", "var", "wbr"
]

nonisolated func justHTMLElementInterfaceFor(_ h: JustHeapPtr, _ node: JustHostNode) -> Int? {
    let interface: StaticString
    switch node.justNamespaceURI {
    case justHTMLNamespace:
        let tag = node.justLocalName
        if let specific = justHTMLTagInterfaces[tag] { interface = specific }
        else if !justHTMLMoreElementsLegacy, let more = justHTMLMoreTagInterfaces[tag] { interface = more }
        else if tag == "track", !justTextTracksLegacy { interface = "HTMLTrackElement" }   // DOM/TextTracks.swift
        else if justGenericHTMLTags.contains(tag) || justPotentialCustomElementName(tag) { interface = "HTMLElement" }
        else { interface = "HTMLUnknownElement" }
    case "http://www.w3.org/2000/svg":
        let tag = node.justLocalName
        if tag == "script" { interface = "SVGScriptElement" }
        else if !justSVGInterfacesLegacy, let specific = justSVGTagInterfaces[tag] { interface = specific }
        else if !justSVGMoreElementsLegacy, let more = justSVGMoreTagInterfaces[tag] { interface = more }   // SVGMoreElements.swift
        else { interface = "SVGElement" }
    case "http://www.w3.org/1998/Math/MathML": interface = "MathMLElement"
    default: return nil
    }
    let page = justDOMPage(h)
    let name = interface.description
    if let id = page.elementInterfaces[name] { return id >= 0 ? id : nil }
    let id = justIDLInterfaceId(h, interface) ?? -1
    page.elementInterfaces[name] = id
    return id >= 0 ? id : nil
}

/// A potential custom element name (HTML's PCENChar production).
nonisolated func justPotentialCustomElementName(_ name: String) -> Bool {
    guard name.contains("-"), let initial = name.utf8.first, initial >= 97 && initial <= 122,
          !["annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri",
            "font-face-format", "font-face-name", "missing-glyph"].contains(name) else { return false }
    return name.unicodeScalars.allSatisfy {
        switch $0.value {
        case 45, 46, 48...57, 95, 97...122, 0xB7, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x37D,
             0x37F...0x1FFF, 0x200C...0x200D, 0x203F...0x2040, 0x2070...0x218F,
             0x2C00...0x2FEF, 0x3001...0xD7FF, 0xF900...0xFDCF, 0xFDF0...0xFFFD, 0x10000...0xEFFFF:
            return true
        default:
            return false
        }
    }
}

// MARK: - Legacy HTML factories

nonisolated private func justHTMLFactoryNode(_ h: JustHeapPtr, _ tag: String) -> JustHostNode? {
    guard let doc = justDOMCurrentDocument(h),
          let node = doc.justCreateElement(localName: tag, namespaceURI: justHTMLNamespace, prefix: nil) else {
        justThrowDOMException(h, "NotSupportedError", nil)
        return nil
    }
    return node
}

nonisolated func justImpl_HTMLAudioElement_factory_Audio(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                        _ src: JustValue) -> JustValue {
    guard let node = justHTMLFactoryNode(h, "audio") else { return .exception }
    let wrapper = justDOMWrap(h, node, newTarget: newTarget)
    guard wrapper.isObj else { return wrapper }
    justDOMSetAttrQName(h, node, "preload", "auto")
    if !src.isUndefined { justDOMSetAttrQName(h, node, "src", justDOMStr(h, src)) }
    return wrapper
}

nonisolated func justImpl_HTMLImageElement_factory_Image(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                        _ width: UInt32?, _ height: UInt32?) -> JustValue {
    guard let node = justHTMLFactoryNode(h, "img") else { return .exception }
    let wrapper = justDOMWrap(h, node, newTarget: newTarget)
    guard wrapper.isObj else { return wrapper }
    if let width { justDOMSetAttrQName(h, node, "width", String(width)) }
    if let height { justDOMSetAttrQName(h, node, "height", String(height)) }
    return wrapper
}

// MARK: - HTMLElement

nonisolated func justImpl_HTMLElement_get_translate(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    var current: JustHostNode? = justDOMN(o)
    while let node = current {
        if justDOMIsHTML(node), let raw = justDOMAttrByNS(node, nil, "translate")?.value {
            switch raw.lowercased() {
            case "", "yes": return true
            case "no": return false
            default: break
            }
        }
        current = node.justParent
    }
    return true
}

nonisolated func justImpl_HTMLElement_set_translate(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Bool) {
    justDOMSetAttr(h, justDOMN(o), JustHostAttribute("translate", value ? "yes" : "no"))
}

nonisolated func justImpl_HTMLElement_get_hidden(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    guard let attribute = justDOMAttrByNS(justDOMN(o), nil, "hidden") else { return .falseValue }
    return attribute.value.lowercased() == "until-found" ? justDOMNewStr(h, "until-found") : .trueValue
}

nonisolated func justImpl_HTMLElement_set_hidden(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let node = justDOMN(o)
    if value.isString && justDOMStr(h, value).lowercased() == "until-found" {
        justDOMSetAttr(h, node, JustHostAttribute("hidden", "until-found"))
    } else {
        justReflectSetBool(h, o, "hidden", justToBoolean(value))
    }
}

nonisolated func justImpl_HTMLElement_get_draggable(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    let node = justDOMN(o)
    switch justDOMAttrByNS(node, nil, "draggable")?.value.lowercased() {
    case "true": return true
    case "false": return false
    default:
        return node.justLocalName == "img"
            || (["a", "area"].contains(node.justLocalName) && justDOMAttrByNS(node, nil, "href") != nil)
    }
}

nonisolated func justImpl_HTMLElement_set_draggable(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Bool) {
    justDOMSetAttr(h, justDOMN(o), JustHostAttribute("draggable", value ? "true" : "false"))
}

nonisolated func justImpl_HTMLElement_get_spellcheck(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    var current: JustHostNode? = justDOMN(o)
    while let node = current {
        switch justDOMAttrByNS(node, nil, "spellcheck")?.value.lowercased() {
        case "", "true": return true
        case "false": return false
        default: current = node.justParent
        }
    }
    return true
}

nonisolated func justImpl_HTMLElement_set_spellcheck(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Bool) {
    justDOMSetAttr(h, justDOMN(o), JustHostAttribute("spellcheck", value ? "true" : "false"))
}

nonisolated private func justHTMLElementEditableState(_ node: JustHostNode) -> String? {
    switch justDOMAttrByNS(node, nil, "contenteditable")?.value.lowercased() {
    case "", "true": return "true"
    case "false": return "false"
    case "plaintext-only": return "plaintext-only"
    default: return nil
    }
}

nonisolated func justImpl_HTMLElement_get_contentEditable(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLElementEditableState(justDOMN(o)) ?? "inherit")
}

nonisolated func justImpl_HTMLElement_set_contentEditable(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    let state = justDOMStr(h, value).lowercased()
    let node = justDOMN(o)
    switch state {
    case "true", "false", "plaintext-only":
        justDOMSetAttr(h, node, JustHostAttribute("contenteditable", state))
    case "inherit":
        if let attribute = justDOMAttrByNS(node, nil, "contenteditable") { justDOMRemoveAttr(h, node, attribute) }
    default:
        justThrowDOMException(h, "SyntaxError", "The string did not match the expected pattern.")
    }
}

nonisolated func justImpl_HTMLElement_get_isContentEditable(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Bool {
    var current: JustHostNode? = justDOMN(o)
    while let node = current {
        if let state = justHTMLElementEditableState(node) { return state != "false" }
        current = node.justParent
    }
    return false
}

nonisolated func justImpl_HTMLLabelElement_get_control(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justDOMLabeledControl(justDOMN(o)))
}

nonisolated func justImpl_HTMLTitleElement_get_text(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let node = justDOMN(o)
    var text = ""
    var child = node.justFirstChild
    while let current = child {
        if current.justKind == .text { text += current.justData }
        child = current.justNextSibling
    }
    return justDOMNewStr(h, text)
}

nonisolated func justImpl_HTMLTitleElement_set_text(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justDOMSetTextContent(h, justDOMN(o), justDOMStr(h, value))
}

nonisolated private func justHTMLImageDimension(_ o: JustHTMLElementObject, _ name: String) -> UInt32 {
    let node = justDOMN(o)
    if let rect = node.justBoundingClientRect() {
        let value = name == "width" ? rect.width : rect.height
        if value.isFinite { return UInt32(max(0, min(value, Double(Int32.max)))) }
    }
    guard let raw = justDOMAttrByNS(node, nil, name)?.value,
          let value = justReflectParseInteger(raw, allowNegative: false) else { return 0 }
    return UInt32(value)
}

nonisolated func justImpl_HTMLImageElement_get_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justHTMLImageDimension(o, "width")
}

nonisolated func justImpl_HTMLImageElement_set_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32) {
    justReflectSetULong(h, o, "width", value, 0, .plain)
}

nonisolated func justImpl_HTMLImageElement_get_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justHTMLImageDimension(o, "height")
}

nonisolated func justImpl_HTMLImageElement_set_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32) {
    justReflectSetULong(h, o, "height", value, 0, .plain)
}

// MARK: - Hyperlink URL components

nonisolated private func justHTMLHyperlinkURL(_ o: JustHTMLElementObject) -> WHATWGURL? {
    let node = justDOMN(o)
    guard let attribute = justDOMAttrByNS(node, nil, "href") else { return nil }
    return WHATWGURL.parse(attribute.value, base: justDOMDocumentBaseURL(node))
}

nonisolated private func justSetHTMLHyperlinkPart(
    _ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue, _ set: (inout WHATWGURL, String) -> Void
) {
    guard var url = justHTMLHyperlinkURL(o) else { return }
    let oldURL = url
    set(&url, justDOMStr(h, value))
    if url != oldURL { justDOMSetAttr(h, justDOMN(o), JustHostAttribute("href", url.href)) }
}

nonisolated func justImpl_HTMLAnchorElement_get_text(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justDOMTextContent(justDOMN(o)) ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_text(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justDOMSetTextContent(h, justDOMN(o), justDOMStr(h, value))
}

nonisolated func justImpl_HTMLAnchorElement_get_href(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justReflectGetURL(h, o, "href")
}

nonisolated func justImpl_HTMLAnchorElement_set_href(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justReflectSetString(h, o, "href", value)
}

nonisolated func justImpl_HTMLAreaElement_get_href(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_href(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_href(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_href(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_origin(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.origin ?? "")
}

nonisolated func justImpl_HTMLAreaElement_get_origin(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_origin(h, o)
}

nonisolated func justImpl_HTMLAnchorElement_get_protocol(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.protocolGetter ?? ":")
}

nonisolated func justImpl_HTMLAnchorElement_set_protocol(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setProtocol($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_protocol(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_protocol(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_protocol(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_protocol(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_username(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.username ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_username(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setUsername($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_username(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_username(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_username(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_username(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_password(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.password ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_password(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setPassword($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_password(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_password(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_password(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_password(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_host(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.hostGetter ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_host(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setHost($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_host(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_host(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_host(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_host(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_hostname(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.hostnameGetter ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_hostname(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setHostname($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_hostname(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_hostname(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_hostname(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_hostname(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_port(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.portGetter ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_port(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setPort($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_port(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_port(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_port(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_port(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_pathname(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.pathname ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_pathname(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setPathname($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_pathname(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_pathname(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_pathname(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_pathname(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_search(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.search ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_search(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setSearch($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_search(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_search(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_search(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_search(h, o, value)
}

nonisolated func justImpl_HTMLAnchorElement_get_hash(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justHTMLHyperlinkURL(o)?.hash ?? "")
}

nonisolated func justImpl_HTMLAnchorElement_set_hash(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justSetHTMLHyperlinkPart(h, o, value) { $0.setHash($1) }
}

nonisolated func justImpl_HTMLAreaElement_get_hash(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justImpl_HTMLAnchorElement_get_hash(h, o)
}

nonisolated func justImpl_HTMLAreaElement_set_hash(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: JustValue) {
    justImpl_HTMLAnchorElement_set_hash(h, o, value)
}

nonisolated func justImpl_SVGElement_get_tabIndex(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Int32 {
    justImpl_HTMLElement_get_tabIndex(h, o)
}

nonisolated func justImpl_SVGElement_set_tabIndex(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Int32) {
    justImpl_HTMLElement_set_tabIndex(h, o, value)
}

nonisolated func justImpl_SVGElement_focus(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ options: JustIDLDict_FocusOptions) {
    justImpl_HTMLElement_focus(h, o, options)
}

nonisolated func justImpl_SVGElement_blur(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {
    justImpl_HTMLElement_blur(h, o)
}

nonisolated func justImpl_MathMLElement_get_tabIndex(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Int32 {
    justImpl_HTMLElement_get_tabIndex(h, o)
}

nonisolated func justImpl_MathMLElement_set_tabIndex(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Int32) {
    justImpl_HTMLElement_set_tabIndex(h, o, value)
}

nonisolated func justImpl_MathMLElement_focus(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ options: JustIDLDict_FocusOptions) {
    justImpl_HTMLElement_focus(h, o, options)
}

nonisolated func justImpl_MathMLElement_blur(_ h: JustHeapPtr, _ o: JustHTMLElementObject) {
    justImpl_HTMLElement_blur(h, o)
}


nonisolated func justImpl_HTMLTemplateElement_get_content(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(o).justTemplateContent)
}
