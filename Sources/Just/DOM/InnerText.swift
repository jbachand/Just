// DOM/InnerText.swift — DOM-08: the rendered-text algorithms over the host tree (`JustHostNode`):
//   * computed style for the layout-dependent getters: the host's value (`JustInteractionHost.justComputedStyle`),
//     else the element's inline `style` declaration, else the HTML UA stylesheet defaults (`display`, `white-space`)
//     — `JustDOMStyleReader`;
//   * "being rendered" (connected, no `display: none` ancestor, not inside a closed <details>);
//   * the innerText getter (HTML §3.2.7, CSS Text §4.1 white-space processing, text-transform, required line breaks,
//     table cells / rows, <br>, <p>) and setter ("rendered text fragment": Text nodes and <br>s).
// Ported from JeffJS DOM/JeffJSDOMBridge+Interaction.swift (StyleReader, defaultDisplay, innerText, setInnerText),
// logic only. Pure Swift: no engine state except the realm's host delegate.

import Foundation

// MARK: - Style

/// Reads computed values for one operation (host delegate, then inline style, then UA defaults).
nonisolated struct JustDOMStyleReader {
    let host: JustInteractionHost?

    /// The host's value, lowercased; nil when it has none.
    func hostValue(_ node: JustHostNode, _ property: String) -> String? {
        guard let host, let v = host.justComputedStyle(node, property) else { return nil }
        let t = v.trimmingCharacters(in: .whitespaces).lowercased()
        return t.isEmpty ? nil : t
    }

    /// Host value, else the inline declaration, else the UA stylesheet's.
    func value(_ node: JustHostNode, _ property: String) -> String? {
        if let v = hostValue(node, property) { return v }
        if let v = justDOMInlineStyleValue(node, property) { return v }
        return justDOMUADefault(node, property)
    }

    /// `display`, with the UA stylesheet's defaults when nobody says.
    func display(_ node: JustHostNode) -> String {
        value(node, "display") ?? justDOMDefaultDisplay(node)
    }

    /// An inherited property: the host's computed value, else the nearest inline / UA declaration on the node or an
    /// ancestor.
    func inherited(_ node: JustHostNode, _ property: String) -> String? {
        if let v = hostValue(node, property) { return v }
        var cur: JustHostNode? = node
        while let n = cur, n.justKind == .element {
            if let v = justDOMInlineStyleValue(n, property) ?? justDOMUADefault(n, property), v != "inherit" { return v }
            cur = n.justParent
        }
        return nil
    }
}

/// The realm's style reader.
nonisolated func justDOMStyle(_ h: JustHeapPtr) -> JustDOMStyleReader {
    JustDOMStyleReader(host: justInteractionStateIfAny(h)?.host)
}

/// `property` of the element's `style` attribute (lowercased, `!important` dropped), nil when absent.
nonisolated func justDOMInlineStyleValue(_ node: JustHostNode, _ property: String) -> String? {
    guard node.justKind == .element, let style = justDOMAttr(node, "style"), !style.isEmpty else { return nil }
    var found: String? = nil
    for decl in style.split(separator: ";") {
        guard let colon = decl.firstIndex(of: ":") else { continue }
        let name = decl[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard name == property else { continue }
        var v = String(decl[decl.index(after: colon)...])
        if let bang = v.range(of: "!important", options: .caseInsensitive) { v = String(v[..<bang.lowerBound]) }
        v = v.trimmingCharacters(in: .whitespaces).lowercased()
        if !v.isEmpty { found = v }                     // the last declaration wins
    }
    return found
}

/// An HTML element's ASCII-lowercase local name, "" for anything else.
@inline(__always) nonisolated func justDOMHTMLTag(_ n: JustHostNode) -> String {
    n.justKind == .element && justDOMIsHTML(n) ? n.justLocalName.lowercased() : ""
}

/// UA stylesheet values the rendered-text algorithms depend on other than `display`: `white-space` of the
/// preformatted elements.
nonisolated func justDOMUADefault(_ node: JustHostNode, _ property: String) -> String? {
    guard property == "white-space" else { return nil }
    switch justDOMHTMLTag(node) {
    case "pre", "listing", "xmp", "plaintext": return "pre"
    case "textarea": return "pre-wrap"
    case "nobr": return "nowrap"
    case "td", "th": return justDOMAttr(node, "nowrap") != nil ? "nowrap" : nil
    default: return nil
    }
}

/// JeffJS `DOMNode.blockElements`: the HTML UA stylesheet's `display: block` elements not special-cased below.
nonisolated let justDOMBlockElements: Set<String> = [
    "address", "article", "aside", "blockquote", "canvas", "details", "dialog",
    "dd", "div", "dl", "dt", "fieldset", "figcaption", "figure",
    "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header",
    "hgroup", "hr", "li", "main", "nav", "noscript", "ol", "p", "pre",
    "section", "table", "tfoot", "ul", "video",
]

/// The HTML UA stylesheet's `display` for an element nobody styled.
nonisolated func justDOMDefaultDisplay(_ node: JustHostNode) -> String {
    let tag = justDOMHTMLTag(node)
    if tag.isEmpty { return "inline" }
    if justDOMAttr(node, "hidden") != nil { return "none" }
    switch tag {
    case "head", "script", "style", "template", "title", "meta", "link", "base", "noscript", "datalist",
         "param", "source", "track", "area", "noembed", "noframes", "rp":
        return "none"
    case "dialog": return justDOMAttr(node, "open") != nil ? "block" : "none"
    case "input": return justDOMAttr(node, "type")?.lowercased() == "hidden" ? "none" : "inline-block"
    case "li": return "list-item"
    case "table": return "table"
    case "tr": return "table-row"
    case "td", "th": return "table-cell"
    case "thead": return "table-header-group"
    case "tbody": return "table-row-group"
    case "tfoot": return "table-footer-group"
    case "caption": return "table-caption"
    case "col": return "table-column"
    case "colgroup": return "table-column-group"
    case "button", "select", "textarea", "meter", "progress": return "inline-block"
    case "html", "body", "summary", "legend", "center", "menu", "dir", "listing", "plaintext", "xmp",
         "search", "optgroup", "option", "frameset", "frame":
        return "block"
    default:
        return justDOMBlockElements.contains(tag) ? "block" : "inline"
    }
}

/// The first <summary> child of a <details> element (its "summary for its parent details").
nonisolated func justDOMDetailsSummary(_ details: JustHostNode) -> JustHostNode? {
    var c = details.justFirstChild
    while let n = c {
        if justDOMHTMLTag(n) == "summary" { return n }
        c = n.justNextSibling
    }
    return nil
}

/// Children of a closed <details> other than its summary are not rendered.
nonisolated func justDOMIsHiddenByClosedDetails(_ node: JustHostNode) -> Bool {
    guard let p = node.justParent, justDOMHTMLTag(p) == "details", justDOMAttr(p, "open") == nil else { return false }
    return justDOMDetailsSummary(p) !== node
}

/// `node` is connected (its root is a document).
@inline(__always) nonisolated func justDOMIsConnected(_ node: JustHostNode) -> Bool {
    justDOMRoot(node).justKind == .document
}

/// "Being rendered": connected, and neither it nor an ancestor has `display: none` or sits in a closed <details>.
nonisolated func justDOMIsBeingRendered(_ node: JustHostNode, _ style: JustDOMStyleReader) -> Bool {
    guard justDOMIsConnected(node) else { return false }
    var cur: JustHostNode? = node.justKind == .element ? node : node.justParent
    while let n = cur, n.justKind == .element {
        if style.display(n) == "none" || justDOMIsHiddenByClosedDetails(n) { return false }
        cur = n.justParent
    }
    return true
}

// MARK: - innerText getter (HTML §3.2.7)

nonisolated enum JustInnerTextItem: Equatable {
    case text(String, collapsible: Bool)
    case lineBreak                         // <br>, a table row's "\n"
    case tab                               // a table cell's "\t"
    case required(Int)                     // required line break count
}

nonisolated struct JustInnerTextContext {
    var visible = true
    var whiteSpace = "normal"
    var textTransform = "none"
}

nonisolated let justDOMBlockLevelDisplays: Set<String> = [
    "block", "flow-root", "list-item", "table", "flex", "grid", "table-caption", "-webkit-box",
    "block flow", "block flow-root", "block flex", "block grid", "block table",
]

/// Replaced / form elements contribute no text of their own.
nonisolated let justDOMInnerTextOpaque: Set<String> = [
    "textarea", "select", "img", "video", "audio", "canvas", "iframe", "object", "embed", "input", "svg", "math",
]

/// The innerText getter: the rendered text, or the text content when the element is not being rendered.
nonisolated func justDOMInnerText(_ node: JustHostNode, _ style: JustDOMStyleReader) -> String {
    guard node.justKind == .element, justDOMIsBeingRendered(node, style) else { return justDOMTextContent(node) ?? "" }
    var ctx = JustInnerTextContext()
    let vis = style.inherited(node, "visibility") ?? "visible"
    ctx.visible = vis != "hidden" && vis != "collapse"
    ctx.whiteSpace = style.inherited(node, "white-space") ?? "normal"
    ctx.textTransform = style.inherited(node, "text-transform") ?? "none"
    var items: [JustInnerTextItem] = []
    var c = node.justFirstChild
    while let n = c { justDOMCollectInnerText(n, ctx, style, &items); c = n.justNextSibling }
    return justDOMJoinInnerText(items)
}

nonisolated func justDOMCollectInnerText(_ node: JustHostNode, _ inherited: JustInnerTextContext, _ style: JustDOMStyleReader,
                                         _ items: inout [JustInnerTextItem]) {
    switch node.justKind {
    case .text, .cdataSection:
        guard inherited.visible else { return }
        let raw = node.justData
        guard !raw.isEmpty else { return }
        let (text, collapsible) = justDOMProcessWhiteSpace(raw, inherited.whiteSpace)
        items.append(.text(justDOMApplyTextTransform(text, inherited.textTransform), collapsible: collapsible))
    case .element:
        let display = style.display(node)
        if display == "none" || justDOMIsHiddenByClosedDetails(node) { return }
        let tag = justDOMHTMLTag(node)
        var mine = inherited
        if let v = style.value(node, "visibility"), v != "inherit" { mine.visible = !(v == "hidden" || v == "collapse") }
        if let v = style.value(node, "white-space"), v != "inherit" { mine.whiteSpace = v }
        if let v = style.value(node, "text-transform"), v != "inherit" { mine.textTransform = v }
        var inner: [JustInnerTextItem] = []
        if !justDOMInnerTextOpaque.contains(tag) && !(node.justLocalName == "svg" || node.justLocalName == "math") {
            var c = node.justFirstChild
            while let n = c { justDOMCollectInnerText(n, mine, style, &inner); c = n.justNextSibling }
        }
        guard mine.visible else { items.append(contentsOf: inner); return }
        if tag == "br" { inner.append(.lineBreak) }
        if display == "table-cell", justDOMHasFollowingSibling(node, display: "table-cell", style) { inner.append(.tab) }
        if display == "table-row", justDOMHasFollowingSibling(node, display: "table-row", style) { inner.append(.lineBreak) }
        if tag == "p" {
            items.append(.required(2)); items.append(contentsOf: inner); items.append(.required(2))
        } else if justDOMBlockLevelDisplays.contains(display) {
            items.append(.required(1)); items.append(contentsOf: inner); items.append(.required(1))
        } else {
            items.append(contentsOf: inner)
        }
    default:
        return
    }
}

/// A later element sibling with the same `display` (a cell in the same row, a later row) exists.
nonisolated func justDOMHasFollowingSibling(_ node: JustHostNode, display: String, _ style: JustDOMStyleReader) -> Bool {
    var c = node.justNextSibling
    while let n = c {
        if n.justKind == .element, style.display(n) == display { return true }
        c = n.justNextSibling
    }
    return false
}

@inline(__always) nonisolated func justDOMIsASCIIWhitespace(_ s: Unicode.Scalar) -> Bool {
    s == " " || s == "\t" || s == "\n" || s == "\u{0C}" || s == "\r"
}

/// CSS Text §4.1 white-space processing for one text node: the text and whether its spaces collapse across nodes.
nonisolated func justDOMProcessWhiteSpace(_ raw: String, _ whiteSpace: String) -> (String, Bool) {
    switch whiteSpace {
    case "pre", "pre-wrap", "break-spaces", "preserve", "preserve breaks":
        return (raw.replacingOccurrences(of: "\r\n", with: "\n"), false)
    case "pre-line", "preserve-breaks":
        var out = ""
        var pendingSpace = false
        for s in raw.unicodeScalars {
            if s == "\n" || s == "\r" {
                pendingSpace = false
                if s == "\r" { continue }
                while out.hasSuffix(" ") { out.removeLast() }
                out.append("\n")
            } else if s == " " || s == "\t" || s == "\u{0C}" {
                pendingSpace = true
            } else {
                if pendingSpace, !out.hasSuffix("\n") { out.append(" ") }
                pendingSpace = false
                out.unicodeScalars.append(s)
            }
        }
        if pendingSpace { out.append(" ") }
        return (out, true)
    default:
        var out = ""
        var inSpace = false
        for s in raw.unicodeScalars {
            if justDOMIsASCIIWhitespace(s) {
                if !inSpace { out.append(" "); inSpace = true }
            } else {
                out.unicodeScalars.append(s); inSpace = false
            }
        }
        return (out, true)
    }
}

nonisolated func justDOMApplyTextTransform(_ text: String, _ transform: String) -> String {
    switch transform {
    case "uppercase": return text.uppercased()
    case "lowercase": return text.lowercased()
    case "capitalize":
        var out = ""
        var atWordStart = true
        for ch in text {
            if ch.isLetter || ch.isNumber {
                out += atWordStart ? String(ch).uppercased() : String(ch)
                atWordStart = false
            } else {
                out.append(ch)
                atWordStart = ch.isWhitespace || ch.isPunctuation && ch != "'"
            }
        }
        return out
    default:
        return text
    }
}

/// Joins the items: collapsible spaces collapse across nodes and vanish at line starts / ends; runs of required line
/// breaks become the largest count of "\n"; leading ones are dropped. Trailing ones are kept, as WebKit does (JeffJS).
nonisolated func justDOMJoinInnerText(_ items: [JustInnerTextItem]) -> String {
    var out = ""
    var pending = 0
    var started = false
    var trailingSpace = false
    func dropTrailingSpace() { if trailingSpace { out.removeLast(); trailingSpace = false } }
    func flushPending() {
        guard pending > 0 else { return }
        dropTrailingSpace()
        out += String(repeating: "\n", count: pending)
        pending = 0
    }
    for item in items {
        switch item {
        case .required(let k):
            if started { pending = max(pending, k) }
        case .text(var s, let collapsible):
            guard !s.isEmpty else { continue }
            flushPending()
            if collapsible {
                if s.hasPrefix(" "), out.isEmpty || out.hasSuffix("\n") || out.hasSuffix("\t") || trailingSpace {
                    s.removeFirst()
                }
                guard !s.isEmpty else { continue }
                out += s
                trailingSpace = s.hasSuffix(" ")
            } else {
                out += s
                trailingSpace = false
            }
            started = true
        case .lineBreak:
            flushPending(); dropTrailingSpace()
            out += "\n"; started = true
        case .tab:
            flushPending(); dropTrailingSpace()
            out += "\t"; started = true
        }
    }
    dropTrailingSpace()
    if pending > 0 { out += String(repeating: "\n", count: pending) }
    return out
}

// MARK: - innerText setter

/// HTML "rendered text fragment": the lines of `value` as Text nodes with a <br> for every CR, LF or CRLF.
/// nil when the document's factories cannot make the nodes (NotSupportedError pending).
nonisolated func justDOMRenderedTextFragment(_ h: JustHeapPtr, _ value: String, document: JustHostNode) -> JustHostNode? {
    guard let frag = document.justCreateFragment() else { _ = justThrowDOMException(h, "NotSupportedError", nil); return nil }
    var line = ""
    var scalars = value.unicodeScalars.makeIterator()
    var next = scalars.next()
    func flushLine() -> Bool {
        guard !line.isEmpty else { return true }
        guard let t = document.justCreateText(line) else { return false }
        frag.justInsertChild(t, before: nil)
        line = ""
        return true
    }
    while let s = next {
        next = scalars.next()
        if s == "\n" || s == "\r" {
            if s == "\r", next == "\n" { next = scalars.next() }
            guard flushLine(),
                  let br = document.justCreateElement(localName: "br", namespaceURI: justHTMLNamespace, prefix: nil) else {
                _ = justThrowDOMException(h, "NotSupportedError", nil); return nil
            }
            frag.justInsertChild(br, before: nil)
        } else {
            line.unicodeScalars.append(s)
        }
    }
    guard flushLine() else { _ = justThrowDOMException(h, "NotSupportedError", nil); return nil }
    return frag
}

/// The innerText setter: replace all children with the rendered text fragment. false = exception pending.
@discardableResult
nonisolated func justDOMSetInnerText(_ h: JustHeapPtr, _ node: JustHostNode, _ value: String) -> Bool {
    guard let doc = justDOMDocumentOf(node) else { return true }
    guard let frag = justDOMRenderedTextFragment(h, value, document: doc) else { return false }
    justDOMReplaceAll(h, frag.justFirstChild == nil ? nil : frag, in: node)
    return true
}

// MARK: - Bindings

nonisolated func justImpl_HTMLElement_get_innerText(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMInnerText(justDOMN(p0), justDOMStyle(h)))
}
nonisolated func justImpl_HTMLElement_set_innerText(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justDOMSetInnerText(h, justDOMN(p0), justDOMStr(h, p1))
}
