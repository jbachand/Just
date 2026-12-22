// Serialize.swift (DOM-07)
// HTML fragment serialization (HTML §13.3), and the markup APIs built on it and on the fragment parser:
// innerHTML / outerHTML getters and setters, getHTML, insertAdjacentHTML. Ported from JeffJS
// JeffJSDOMBridge.serializeNode (live code ~3990-4110), re-derived from the spec.
//
//  * `JustHTMLSerializer` writes UTF-16 code units into a raw buffer and is iterative (explicit frame stack), so a
//    1M-deep tree serializes without recursion. Output is a `JustDOMStr` (+1, release it).
//  * innerHTML / outerHTML never include shadow roots; `getHTML` includes the shadow roots whose `serializable`
//    flag is set (or that are listed in `shadowRoots`) as `<template shadowrootmode=...>` before the host's children.
//  * Setters go through `JustHTMLParser.parseFragment` and DOM-06's `replaceAll` / `replaceChild` / `preInsert`, so
//    every change queues its MutationObserver records. Scripts created by the fragment parser are already "already started".
//  * "Scripting enabled for the node" (decides whether <noscript> text is raw): true unless the node's document is a
//    template-contents inert document or the caller passes `scripting: false` (DOMParser / createHTMLDocument docs).

import Foundation

nonisolated extension JustDOMException {
    static func noModification(_ m: String = "The object can not be modified.") -> JustDOMException { .init(name: "NoModificationAllowedError", message: m) }
    static func syntax(_ m: String = "The string did not match the expected pattern.") -> JustDOMException { .init(name: "SyntaxError", message: m) }
}

nonisolated struct JustSerializeOptions {
    var serializableShadowRoots = false
    /// Shadow roots to serialize regardless of their `serializable` flag.
    var shadowRoots: [JustNodeRef] = []
    var scripting = true
    init(serializableShadowRoots: Bool = false, shadowRoots: [JustNodeRef] = [], scripting: Bool = true) {
        self.serializableShadowRoots = serializableShadowRoots; self.shadowRoots = shadowRoots; self.scripting = scripting
    }
}

/// Growable UTF-16 output buffer (raw memory; `free()` it).
nonisolated struct JustSerialBuf {
    var p: UnsafeMutablePointer<UInt16>
    var n = 0
    var cap: Int
    init(cap: Int = 256) { self.cap = cap; p = .allocate(capacity: cap) }
    func free() { p.deallocate() }
    @inline(__always) mutating func reserve(_ extra: Int) {
        guard n + extra > cap else { return }
        var c = cap * 2
        while c < n + extra { c *= 2 }
        let q = UnsafeMutablePointer<UInt16>.allocate(capacity: c)
        q.update(from: p, count: n)
        p.deallocate(); p = q; cap = c
    }
    @inline(__always) mutating func put(_ u: UInt16) { reserve(1); p[n] = u; n += 1 }
    /// ASCII literal.
    mutating func put(_ s: StaticString) {
        let c = s.utf8CodeUnitCount
        reserve(c)
        let b = s.utf8Start
        for i in 0..<c { p[n + i] = UInt16(b[i]) }
        n += c
    }
    mutating func put(units u: [UInt16]) { reserve(u.count); for x in u { p[n] = x; n += 1 } }
    mutating func put(_ s: JustDOMStr) {
        let c = s.count
        reserve(c)
        if s.isWide { (p + n).update(from: s.utf16, count: c) } else { let l = s.latin1; for i in 0..<c { p[n + i] = UInt16(l[i]) } }
        n += c
    }
    /// "Escaping a string" (§13.3): `&` `U+00A0` always; `<` `>` in text; `"` `<` `>` in attribute values.
    mutating func putEscaped(_ s: JustDOMStr, attribute: Bool) {
        let c = s.count
        reserve(c)
        for i in 0..<c {
            let u = s.unit(i)
            switch u {
            case 0x26: put("&amp;")
            case 0xA0: put("&nbsp;")
            case 0x3C: put("&lt;")
            case 0x3E: put("&gt;")
            case 0x22 where attribute: put("&quot;")
            default: put(u)
            }
        }
    }
}

nonisolated enum JustHTMLSerializer {
    private struct Name { var units: [UInt16]; var isVoid: Bool; var isRaw: Bool; var isNoscript: Bool }
    private enum Close { case none, element(JustNodeRef), shadow }
    private struct Frame { var cur: JustNodeRef?; var raw: Bool; var close: Close }

    private static let voids: Set<String> = ["area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr",
                                             "img", "input", "keygen", "link", "meta", "param", "source", "track", "wbr"]
    private static let raws: Set<String> = ["style", "script", "xmp", "iframe", "noembed", "noframes", "plaintext"]

    private struct Run {
        let arena: JustArena
        let opts: JustSerializeOptions
        var out = JustSerialBuf(cap: 512)
        var names: [UInt32: Name] = [:]
        var attrNames: [UInt32: [UInt16]] = [:]
        var stack: [Frame] = []

        mutating func name(_ el: JustNodeRef) -> Name {
            let key = el.tag
            if el.isHTML, let n = names[key] { return n }
            let s = arena.sink.name(of: key) ?? ""
            let html = el.isHTML
            let n = Name(units: Array(s.utf16), isVoid: html && JustHTMLSerializer.voids.contains(s),
                         isRaw: html && JustHTMLSerializer.raws.contains(s), isNoscript: html && s == "noscript")
            if html { names[key] = n }
            return n
        }

        /// Begin iterating `node`'s children (template: its contents; shadow host: its shadow root first).
        mutating func enter(_ node: JustNodeRef, raw: Bool, close: Close) {
            var kids = node
            if node.isElement, node.isHTML, let t = node.templateContent { kids = t }
            stack.append(Frame(cur: kids.firstChild, raw: raw, close: close))
            if node.isElement, let sr = node.shadowRoot,
               (opts.serializableShadowRoots && JustShadow.isSerializable(sr)) || opts.shadowRoots.contains(sr) {
                out.put("<template shadowrootmode=\"")
                out.put(JustShadow.isOpen(sr) ? "open\"" : "closed\"")
                if JustShadow.delegatesFocus(sr) { out.put(" shadowrootdelegatesfocus=\"\"") }
                if JustShadow.isClonable(sr) { out.put(" shadowrootclonable=\"\"") }
                if JustShadow.isSerializable(sr) { out.put(" shadowrootserializable=\"\"") }
                out.put(">")
                stack.append(Frame(cur: sr.firstChild, raw: false, close: .shadow))
            }
        }

        mutating func visit(_ c: JustNodeRef, raw: Bool) {
            switch c.type {
            case JustNodeType.text:
                if let d = c.data { if raw { out.put(d) } else { out.putEscaped(d, attribute: false) } }
            case JustNodeType.comment:
                out.put("<!--"); if let d = c.data { out.put(d) }; out.put("-->")
            case JustNodeType.processingInstruction:
                out.put("<?")
                if c.tag != 0, let t = arena.sink.name(of: c.tag) { out.put(units: Array(t.utf16)); out.put(" ") }
                if let d = c.data { out.put(d) }
                out.put(">")
            case JustNodeType.doctype:
                out.put("<!DOCTYPE ")
                if let n = c.attribute(arena.wk.name) { out.put(n) }
                out.put(">")
            case JustNodeType.element:
                let nm = name(c)
                out.put("<"); out.put(units: nm.units)
                for i in 0..<c.attributeCount {
                    out.put(" ")
                    let a = c.attributeName(at: i)
                    if let u = attrNames[a] { out.put(units: u) }
                    else if let an = arena.sink.name(of: a) { let u = Array(an.utf16); attrNames[a] = u; out.put(units: u) }
                    out.put("=\"")
                    out.putEscaped(c.attributeValue(at: i), attribute: true)
                    out.put("\"")
                }
                out.put(">")
                if nm.isVoid { return }
                enter(c, raw: nm.isRaw || (nm.isNoscript && opts.scripting), close: .element(c))
            case JustNodeType.document, JustNodeType.fragment, JustNodeType.shadowRoot:
                enter(c, raw: false, close: .none)
            default: break
            }
        }

        mutating func drain() {
            while let top = stack.last {
                if let c = top.cur {
                    stack[stack.count - 1].cur = c.nextSibling
                    visit(c, raw: top.raw)
                } else {
                    stack.removeLast()
                    switch top.close {
                    case .none: break
                    case .shadow: out.put("</template>")
                    case .element(let e): out.put("</"); out.put(units: name(e).units); out.put(">")
                    }
                }
            }
        }

        func finish() -> JustDOMStr {
            let s = UnsafeBufferPointer(start: out.p, count: out.n)
            let r = arena.string(utf16: s)
            out.free()
            return r
        }
    }

    /// "Fragment serializing algorithm": the markup of `node`'s children (a template's contents; with
    /// `options`, shadow roots). `node` may be an element, document, fragment or shadow root.
    static func serializeChildren(of node: JustNodeRef, arena: JustArena, options: JustSerializeOptions = JustSerializeOptions()) -> JustDOMStr {
        var r = Run(arena: arena, opts: options)
        var raw = false
        if node.isElement, node.isHTML, let s = arena.sink.name(of: node.tag) {
            raw = raws.contains(s) || (options.scripting && s == "noscript")
        }
        r.enter(node, raw: raw, close: .none)
        r.drain()
        return r.finish()
    }

    /// `outerHTML`: the node itself plus its subtree.
    static func serializeOuter(_ node: JustNodeRef, arena: JustArena, options: JustSerializeOptions = JustSerializeOptions()) -> JustDOMStr {
        var r = Run(arena: arena, opts: options)
        r.visit(node, raw: false)
        r.drain()
        return r.finish()
    }
}

// MARK: - Markup APIs on the mutator

nonisolated extension JustMutator {

    /// True when `n`'s document is an inert template-contents document (no browsing context: scripting disabled).
    func isInert(_ n: JustNodeRef) -> Bool {
        guard let d = nodeDocument(of: n) else { return false }
        return inertSet.contains(d.p.pointee.index)
    }

    private func serializeOptions(_ node: JustNodeRef, _ base: JustSerializeOptions, scripting: Bool) -> JustSerializeOptions {
        var o = base
        o.scripting = scripting && !isInert(node)
        return o
    }

    /// `innerHTML` getter (element, shadow root, fragment, document): a new +1 string.
    func innerHTML(of node: JustNodeRef, scripting: Bool = true) -> JustDOMStr {
        JustHTMLSerializer.serializeChildren(of: node, arena: arena, options: serializeOptions(node, JustSerializeOptions(), scripting: scripting))
    }

    /// `outerHTML` getter: a new +1 string.
    func outerHTML(of node: JustNodeRef, scripting: Bool = true) -> JustDOMStr {
        JustHTMLSerializer.serializeOuter(node, arena: arena, options: serializeOptions(node, JustSerializeOptions(), scripting: scripting))
    }

    /// `getHTML({serializableShadowRoots, shadowRoots})` on an element or shadow root: a new +1 string.
    func getHTML(of node: JustNodeRef, options: JustSerializeOptions, scripting: Bool = true) -> JustDOMStr {
        JustHTMLSerializer.serializeChildren(of: node, arena: arena, options: serializeOptions(node, options, scripting: scripting))
    }

    /// HTML fragment parsing for `context` (+1 fragment).
    private func parseHTML(_ html: String, context: JustNodeRef, scripting: Bool) -> JustNodeRef {
        JustHTMLParser.parseFragment(arena: arena, html, context: context,
                                     options: JustHTMLParseOptions(scriptingEnabled: scripting && !isInert(context), allowDeclarativeShadowRoots: false))
    }

    /// `innerHTML = html` on an element (template: its contents) or shadow root (context: the host). Replaces all
    /// children with the parsed fragment: one childList record. Other node types do nothing.
    func setInnerHTML(_ node: JustNodeRef, _ html: String, scripting: Bool = true) {
        var context = node
        if node.isShadowRoot, let h = node.shadowHost { context = h } else if !node.isElement && !node.isShadowRoot { return }
        let frag = parseHTML(html, context: context, scripting: scripting)
        defer { frag.release() }
        var target = node
        if node.isElement, node.isHTML, let t = node.templateContent { target = t }
        replaceAll(with: frag, in: target)
    }

    /// `outerHTML = html`. No parent: nothing. Document parent: NoModificationAllowedError. Fragment parent: `body` context.
    func setOuterHTML(_ el: JustNodeRef, _ html: String, scripting: Bool = true) throws {
        guard let parent = el.parent else { return }
        if parent.isDocument { throw JustDOMException.noModification() }
        let frag: JustNodeRef
        if parent.isElement { frag = parseHTML(html, context: parent, scripting: scripting) }
        else { frag = JustHTMLParser.parseFragment(arena: arena, html, contextName: "body", options: JustHTMLParseOptions(scriptingEnabled: scripting, allowDeclarativeShadowRoots: false)) }
        defer { frag.release() }
        try replaceChild(el, with: frag, in: parent)
    }

    /// `insertAdjacentHTML(position, html)`: SyntaxError for an unknown position (case-insensitive);
    /// NoModificationAllowedError when beforebegin/afterend has no element parent.
    func insertAdjacentHTML(_ el: JustNodeRef, position: String, _ html: String, scripting: Bool = true) throws {
        let context: JustNodeRef
        switch position.lowercased() {
        case "beforebegin", "afterend":
            guard let p = el.parent, !p.isDocument else { throw JustDOMException.noModification() }
            context = p
        case "afterbegin", "beforeend": context = el
        default: throw JustDOMException.syntax("The value provided ('\(position)') is not one of 'beforebegin', 'afterbegin', 'beforeend', or 'afterend'.")
        }
        let frag: JustNodeRef
        if context.isElement, context.isHTML, arena.sink.name(of: context.tag) != "html" {
            frag = parseHTML(html, context: context, scripting: scripting)
        } else {
            frag = JustHTMLParser.parseFragment(arena: arena, html, contextName: "body", options: JustHTMLParseOptions(scriptingEnabled: scripting, allowDeclarativeShadowRoots: false))
        }
        defer { frag.release() }
        switch position.lowercased() {
        case "beforebegin": try preInsert(frag, into: el.parent!, before: el)
        case "afterbegin": try preInsert(frag, into: el, before: el.firstChild)
        case "beforeend": try preInsert(frag, into: el, before: nil)
        default: try preInsert(frag, into: el.parent!, before: el.nextSibling)
        }
    }
}
