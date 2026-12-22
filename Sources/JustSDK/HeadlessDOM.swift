// HeadlessDOM.swift — the document a hosted script sees.
//
// A web SDK expects a page: `document.head`, a first `<script>` to insert next to, `document.cookie`, elements it can
// create and append (script tags for its chunks, tracking pixels, iframes). There is no view here, so the tree is a
// plain Swift node type implementing the engine's `JustHostNode`: no layout, no style, no rendering. Selectors run on
// the engine's own matcher (`JustHostSelectors`), markup goes through the engine's HTML parser (`JustHostHTML`).
//
// One JS thread per `WebSDKHost`: nodes are only touched on it.

import Foundation
import Just

nonisolated let webSDKHTMLNamespace = "http://www.w3.org/1999/xhtml"

nonisolated final class HeadlessNode: JustHostNode {
    let justKind: JustHostNodeKind
    // Tree: children are owned through `first` / `next`; the rest are back references.
    private(set) weak var parent: HeadlessNode?
    private(set) var first: HeadlessNode?
    private(set) weak var last: HeadlessNode?
    private(set) var next: HeadlessNode?
    private(set) weak var previous: HeadlessNode?
    /// The node document (self-less for a document).
    weak var document: HeadlessNode?
    /// A document created by this one (DOMParser, createHTMLDocument) keeps itself alive through its wrapper only.
    var localName = ""
    var namespaceURI: String?
    var prefix: String?
    var attributes: [JustHostAttribute] = []
    var justData = ""
    var publicId = "", systemId = ""
    // Document
    var url = "about:blank"
    var contentType = "text/html"
    // Shadow DOM / template
    var shadowRoot: HeadlessNode?
    weak var shadowHostNode: HeadlessNode?
    var shadowOptions: JustShadowOptions?
    var templateContent: HeadlessNode?
    /// Image elements: the source last handed to the network, and what came back.
    var imageSource: String?
    var imageComplete = false
    var imageWidth: UInt32 = 0, imageHeight: UInt32 = 0

    init(_ kind: JustHostNodeKind) { justKind = kind }

    /// An empty HTML document at `url` with a doctype, `<html>`, `<head>` and `<body>`.
    static func makeDocument(url: String, title: String? = nil) -> HeadlessNode {
        let d = HeadlessNode(.document)
        d.url = url
        let doctype = HeadlessNode(.documentType)
        doctype.localName = "html"; doctype.document = d
        d.justInsertChild(doctype, before: nil)
        let html = d.element("html"), head = d.element("head"), body = d.element("body")
        d.justInsertChild(html, before: nil)
        html.justInsertChild(head, before: nil)
        html.justInsertChild(body, before: nil)
        if let title {
            let t = d.element("title")
            let text = HeadlessNode(.text); text.justData = title; text.document = d
            t.justInsertChild(text, before: nil)
            head.justInsertChild(t, before: nil)
        }
        return d
    }

    func element(_ name: String) -> HeadlessNode {
        let e = HeadlessNode(.element)
        e.localName = name; e.namespaceURI = webSDKHTMLNamespace; e.document = justKind == .document ? self : document
        if name == "template" {
            let content = HeadlessNode(.documentFragment)
            content.document = e.document
            e.templateContent = content
        }
        return e
    }

    var documentElement: HeadlessNode? {
        var c = first
        while let n = c { if n.justKind == .element { return n }; c = n.next }
        return nil
    }
    func child(named name: String) -> HeadlessNode? {
        var c = first
        while let n = c { if n.justKind == .element && n.localName == name { return n }; c = n.next }
        return nil
    }
    var head: HeadlessNode? { documentElement?.child(named: "head") }
    var body: HeadlessNode? { documentElement?.child(named: "body") }

    func attribute(_ name: String) -> String? {
        attributes.first { $0.namespaceURI == nil && $0.localName == name }?.value
    }

    /// Whether the node is in its document's tree (shadow trees included).
    var isConnected: Bool {
        var n: HeadlessNode? = self
        while let c = n {
            if c.justKind == .document { return true }
            n = c.parent ?? c.shadowHostNode
        }
        return false
    }

    // MARK: JustHostNode — tree

    var justParent: JustHostNode? { parent }
    var justFirstChild: JustHostNode? { first }
    var justLastChild: JustHostNode? { last }
    var justPreviousSibling: JustHostNode? { previous }
    var justNextSibling: JustHostNode? { next }
    var justOwnerDocument: JustHostNode? { justKind == .document ? nil : document }
    var justShadowHost: JustHostNode? { shadowHostNode }
    var justTemplateContent: JustHostNode? { templateContent }
    var justAttachedShadowRoot: JustHostNode? { shadowRoot }
    var justShadowOptions: JustShadowOptions? { shadowOptions }
    var justIsClosedShadowRoot: Bool { shadowHostNode != nil && shadowOptions?.open == false }

    func justAttachShadow(_ options: JustShadowOptions) -> JustHostNode? {
        if let existing = shadowRoot {
            guard existing.shadowOptions?.declarative == true, existing.shadowOptions?.open == options.open else { return nil }
            existing.shadowOptions?.declarative = false
            return existing
        }
        let root = HeadlessNode(.documentFragment)
        root.document = document
        root.shadowHostNode = self
        root.shadowOptions = options
        shadowRoot = root
        return root
    }

    func justInsertChild(_ child: JustHostNode, before ref: JustHostNode?) {
        guard let c = child as? HeadlessNode else { return }
        if c.parent != nil { c.parent?.justRemoveChild(c) }
        c.parent = self
        if let r = ref as? HeadlessNode, r.parent === self {
            c.next = r
            c.previous = r.previous
            if let p = r.previous { p.next = c } else { first = c }
            r.previous = c
        } else {
            c.previous = last
            c.next = nil
            if let l = last { l.next = c } else { first = c }
            last = c
        }
    }

    func justRemoveChild(_ child: JustHostNode) {
        guard let c = child as? HeadlessNode, c.parent === self else { return }
        let p = c.previous, n = c.next
        if let n { n.previous = p } else { last = p }
        // `c` stays alive through the caller's reference while the links are rewritten.
        if let p { p.next = n } else { first = n }
        c.parent = nil; c.previous = nil; c.next = nil
    }

    func justAdopt(into document: JustHostNode) {
        guard let d = document as? HeadlessNode else { return }
        var stack: [HeadlessNode] = [self]
        while let n = stack.popLast() {
            n.document = d
            if let s = n.shadowRoot { stack.append(s) }
            if let t = n.templateContent { stack.append(t) }
            var c = n.first
            while let k = c { stack.append(k); c = k.next }
        }
    }

    // MARK: JustHostNode — element, character data, doctype

    var justLocalName: String { localName }
    var justNamespaceURI: String? { namespaceURI }
    var justPrefix: String? { prefix }
    var justAttributes: [JustHostAttribute] { attributes }
    func justSetAttribute(_ a: JustHostAttribute) {
        if let i = attributes.firstIndex(where: { $0.namespaceURI == a.namespaceURI && $0.localName == a.localName }) {
            attributes[i] = a
        } else {
            attributes.append(a)
        }
    }
    func justRemoveAttribute(namespaceURI: String?, localName: String) {
        attributes.removeAll { $0.namespaceURI == namespaceURI && $0.localName == localName }
    }
    var justPublicId: String { publicId }
    var justSystemId: String { systemId }

    // MARK: JustHostNode — document

    private var factoryDocument: HeadlessNode { justKind == .document ? self : (document ?? self) }

    func justCreateElement(localName: String, namespaceURI: String?, prefix: String?) -> JustHostNode? {
        let e = HeadlessNode(.element)
        e.localName = localName; e.namespaceURI = namespaceURI; e.prefix = prefix; e.document = factoryDocument
        if localName == "template" && namespaceURI == webSDKHTMLNamespace {
            let content = HeadlessNode(.documentFragment)
            content.document = factoryDocument
            e.templateContent = content
        }
        return e
    }
    func justCreateText(_ data: String) -> JustHostNode? {
        let t = HeadlessNode(.text); t.justData = data; t.document = factoryDocument; return t
    }
    func justCreateComment(_ data: String) -> JustHostNode? {
        let t = HeadlessNode(.comment); t.justData = data; t.document = factoryDocument; return t
    }
    func justCreateFragment() -> JustHostNode? {
        let f = HeadlessNode(.documentFragment); f.document = factoryDocument; return f
    }
    func justCreateDocumentType(name: String, publicId: String, systemId: String) -> JustHostNode? {
        let t = HeadlessNode(.documentType)
        t.localName = name; t.publicId = publicId; t.systemId = systemId; t.document = factoryDocument
        return t
    }
    func justCreateDocument(contentType: String, url: String) -> JustHostNode? {
        let d = HeadlessNode(.document)
        d.contentType = contentType; d.url = url
        return d
    }
    func justParseHTMLDocument(_ source: String, url: String) -> JustHostNode? {
        let d = HeadlessNode(.document)
        d.url = url
        return JustHostHTML.parseDocument(source, into: d, scriptingEnabled: false) ? d : nil
    }
    var justURL: String { justKind == .document ? url : (document?.url ?? "about:blank") }
    var justBaseURL: String {
        let d = factoryDocument
        if let base = d.head?.child(named: "base")?.attribute("href"),
           let resolved = URL(string: base, relativeTo: URL(string: d.url))?.absoluteString {
            return resolved
        }
        return d.url
    }
    var justContentType: String { contentType }

    // MARK: JustHostNode — selectors (the engine's matcher, run over a mirror of this tree) and markup

    func justQuerySelectorAll(_ selectors: String, firstOnly: Bool) -> JustHostQuery {
        JustHostSelectors.query(selectors, root: self, firstOnly: firstOnly)
    }

    func justMatches(_ selectors: String) -> Bool? {
        JustHostSelectors.matches(selectors, element: self) ?? false
    }


    func justInnerHTML() -> String? {
        var out = ""
        HeadlessNode.serializeChildren(of: templateContent ?? self, into: &out)
        return out
    }
    func justOuterHTML() -> String? {
        var out = ""
        HeadlessNode.serialize(self, into: &out)
        return out
    }
    func justSetInnerHTML(_ html: String) -> Bool {
        let target = templateContent ?? self
        let context = justKind == .element ? localName : "div"
        guard let nodes = html.isEmpty ? [] : JustHostHTML.parseFragment(html, contextLocalName: context, document: factoryDocument) else {
            return false
        }
        while let c = target.first { target.justRemoveChild(c) }
        for n in nodes { target.justInsertChild(n, before: nil) }
        return true
    }

    // MARK: Serialization (HTML fragment serialization algorithm, HTML §13.3)

    private static let voidElements: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link",
                                                    "meta", "source", "track", "wbr"]
    private static let rawTextElements: Set<String> = ["style", "script", "xmp", "iframe", "noembed", "noframes", "plaintext"]

    private static func escape(_ s: String, attribute: Bool, into out: inout String) {
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "\u{A0}": out += "&nbsp;"
            case "\"" where attribute: out += "&quot;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.unicodeScalars.append(ch)
            }
        }
    }

    private enum Step { case open(HeadlessNode), close(String) }

    /// Iterative: tree depth never becomes native stack depth.
    private static func serialize(_ root: HeadlessNode, into out: inout String) {
        var stack: [Step] = [.open(root)]
        while let step = stack.popLast() {
            switch step {
            case .close(let name):
                out += "</\(name)>"
            case .open(let n):
                switch n.justKind {
                case .element:
                    let name = n.prefix.map { $0 + ":" + n.localName } ?? n.localName
                    out += "<\(name)"
                    for a in n.attributes {
                        out += " \(a.name)=\""
                        escape(a.value, attribute: true, into: &out)
                        out += "\""
                    }
                    out += ">"
                    if n.namespaceURI == webSDKHTMLNamespace && voidElements.contains(n.localName) { continue }
                    stack.append(.close(name))
                    pushChildren(of: n.templateContent ?? n, onto: &stack)
                case .text:
                    if let p = n.parent, p.justKind == .element, p.namespaceURI == webSDKHTMLNamespace,
                       rawTextElements.contains(p.localName) {
                        out += n.justData
                    } else {
                        escape(n.justData, attribute: false, into: &out)
                    }
                case .comment: out += "<!--\(n.justData)-->"
                case .documentType: out += "<!DOCTYPE \(n.localName)>"
                case .processingInstruction: out += "<?\(n.localName) \(n.justData)>"
                case .cdataSection: out += "<![CDATA[\(n.justData)]]>"
                default: pushChildren(of: n, onto: &stack)
                }
            }
        }
    }

    private static func pushChildren(of n: HeadlessNode, onto stack: inout [Step]) {
        var c = n.last
        while let k = c { stack.append(.open(k)); c = k.previous }
    }

    private static func serializeChildren(of n: HeadlessNode, into out: inout String) {
        var c = n.first
        while let k = c { serialize(k, into: &out); c = k.next }
    }

    /// Teardown: unlink the sibling chain iteratively so a very long child list does not release recursively.
    deinit {
        var c = first
        first = nil
        while let n = c {
            let after = n.next
            n.next = nil
            c = after
        }
    }
}
