// HostHTML.swift — the HTML parser for embedders whose tree is not the engine's arena.
//
// Just's WHATWG parser (DOM/HTMLParser.swift) builds arena nodes. An embedder with its own `JustHostNode` tree (the
// headless document of the JustSDK package, a test tree) asks here: the markup is parsed into a scratch arena and
// rebuilt with the host document's own factories (`justCreateElement`, `justCreateText`, ...), so the result is the
// host's node type. Scripts in the result are inert until the embedder inserts them (the parser does not run them).

import Foundation

nonisolated public enum JustHostHTML {

    /// Parses `html` as the children of an element named `contextLocalName` (the innerHTML fragment algorithm) and
    /// returns the top-level nodes, parentless, made by `document`. nil when a factory of `document` refused a node.
    public static func parseFragment(_ html: String, contextLocalName: String = "div",
                                     document: JustHostNode) -> [JustHostNode]? {
        let sink = JustSimpleAtomSink()
        let arena = JustArena.create(sink: sink)
        defer { arena.destroy() }
        let fragment = JustHTMLParser.parseFragment(arena: arena, html, contextName: contextLocalName)
        defer { fragment.release() }
        var out: [JustHostNode] = []
        var child = fragment.firstChild
        while let c = child {
            guard let n = convert(c, sink: sink, arena: arena, document: document) else { return nil }
            out.append(n)
            child = c.nextSibling
        }
        return out
    }

    /// Parses a whole document and appends its children (doctype, html element) to the empty `document`.
    /// Returns false when a factory refused a node (the document may then hold a partial tree).
    /// `declarativeShadowRoots`: a `<template shadowrootmode>` becomes a shadow root of its parent, as in a browser's
    /// document parse (HTML §13.2.6.4.1); the host gets it through `justAttachShadow` with `declarative` set. A host
    /// that refuses it (nil) keeps nothing of that template. Off: the template stays an ordinary element.
    @discardableResult
    public static func parseDocument(_ html: String, into document: JustHostNode, scriptingEnabled: Bool = true,
                                     declarativeShadowRoots: Bool = false) -> Bool {
        let sink = JustSimpleAtomSink()
        let arena = JustArena.create(sink: sink)
        defer { arena.destroy() }
        let parsed = JustHTMLParser.parse(arena: arena, html,
                                          options: JustHTMLParseOptions(scriptingEnabled: scriptingEnabled,
                                                                        allowDeclarativeShadowRoots: declarativeShadowRoots))
        defer { parsed.release() }
        var child = parsed.firstChild
        while let c = child {
            guard let n = convert(c, sink: sink, arena: arena, document: document) else { return false }
            document.justInsertChild(n, before: nil)
            child = c.nextSibling
        }
        return true
    }

    private static func namespaceURI(_ ns: UInt8) -> String? {
        switch ns {
        case JustNS.html: return JustNS.htmlURI
        case JustNS.svg: return JustNS.svgURI
        case JustNS.mathml: return JustNS.mathmlURI
        default: return nil
        }
    }

    /// One arena subtree as host nodes. Iterative: markup depth never becomes native stack depth.
    private static func convert(_ root: JustNodeRef, sink: JustSimpleAtomSink, arena: JustArena,
                                document: JustHostNode) -> JustHostNode? {
        func make(_ n: JustNodeRef) -> JustHostNode? {
            if n.isElement {
                let name = sink.name(of: n.tag) ?? ""
                guard let e = document.justCreateElement(localName: name, namespaceURI: namespaceURI(n.ns), prefix: nil) else { return nil }
                for i in 0..<n.attributeCount {
                    let qualified = sink.name(of: n.attributeName(at: i)) ?? ""
                    let value = n.attributeValue(at: i).toString()
                    var attribute = JustHostAttribute(qualified, value)
                    switch n.attributeFlags(at: i) & 3 {
                    case JustAttrNS.xlink:
                        attribute = JustHostAttribute(namespaceURI: "http://www.w3.org/1999/xlink", prefix: "xlink",
                                                      localName: String(qualified.dropFirst(6)), value: value)
                    case JustAttrNS.xml:
                        attribute = JustHostAttribute(namespaceURI: "http://www.w3.org/XML/1998/namespace", prefix: "xml",
                                                      localName: String(qualified.dropFirst(4)), value: value)
                    case JustAttrNS.xmlns:
                        let local = qualified == "xmlns" ? "xmlns" : String(qualified.dropFirst(6))
                        attribute = JustHostAttribute(namespaceURI: "http://www.w3.org/2000/xmlns/",
                                                      prefix: qualified == "xmlns" ? nil : "xmlns", localName: local, value: value)
                    default: break
                    }
                    e.justSetAttribute(attribute)
                }
                return e
            }
            if n.isText { return document.justCreateText(n.data?.toString() ?? "") }
            if n.isComment { return document.justCreateComment(n.data?.toString() ?? "") }
            if n.isDocumentType {
                return document.justCreateDocumentType(name: n.attribute(arena.wk.name)?.toString() ?? "",
                                                       publicId: n.attribute(arena.wk.publicId)?.toString() ?? "",
                                                       systemId: n.attribute(arena.wk.systemId)?.toString() ?? "")
            }
            return document.justCreateFragment()
        }
        guard let top = make(root) else { return nil }
        // (arena node, host node whose children are being filled)
        var stack: [(JustNodeRef, JustHostNode)] = [(root, top)]
        // A declarative shadow root (document parse only): attach it to the host element and fill it like a child list.
        func attachShadow(_ source: JustNodeRef, _ made: JustHostNode) {
            guard let shadow = source.shadowRoot else { return }
            let f = JustShadow.flags(shadow)
            let options = JustShadowOptions(open: f & JustShadowFlag.open != 0,
                                            delegatesFocus: f & JustShadowFlag.delegatesFocus != 0,
                                            manualAssignment: f & JustShadowFlag.manual != 0,
                                            clonable: f & JustShadowFlag.clonable != 0,
                                            serializable: f & JustShadowFlag.serializable != 0,
                                            declarative: f & JustShadowFlag.declarative != 0)
            if let root = made.justAttachShadow(options) { stack.append((shadow, root)) }
        }
        attachShadow(root, top)
        while let (source, target) = stack.popLast() {
            let from = source.templateContent ?? source
            let into = (source.templateContent != nil ? target.justTemplateContent : nil) ?? target
            var child = from.firstChild
            while let c = child {
                guard let made = make(c) else { return nil }
                into.justInsertChild(made, before: nil)
                if c.isElement { attachShadow(c, made) }
                if c.hasChildren || c.templateContent != nil { stack.append((c, made)) }
                child = c.nextSibling
            }
        }
        return top
    }
}
