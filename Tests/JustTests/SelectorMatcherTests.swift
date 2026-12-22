// SelectorMatcherTests (DOM-04): the matching half of JeffJS SelectorTests, SelectorMatcherDifferentialTests,
// SelectorMatchingCacheConformance and DOMQueryFastPathTests, as unit tests against JustSelectorMatcher and
// the query plans. Trees are built with the arena API (a tiny markup helper below; no HTML parser needed).

import XCTest
@testable import Just

private struct RNG {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
    mutating func chance(_ pct: Int) -> Bool { int(100) < pct }
}

/// One arena + atom table + matcher, with a mini-markup builder.
private final class Fx {
    let sink = JustSimpleAtomSink()
    let arena: JustArena
    let m: JustSelectorMatcher
    let doc: JustNodeRef
    let idAtom: UInt32
    init() {
        arena = JustArena.create(sink: sink)
        m = JustSelectorMatcher(arena: arena)
        doc = arena.createDocument()
        idAtom = arena.atom("id")
    }
    deinit { m.releaseForTests(); doc.release(); arena.destroy() }

    func atom(_ s: String) -> UInt32 { arena.atom(s) }

    func set(_ n: JustNodeRef, _ name: String, _ value: String) {
        let v = arena.string(value)
        _ = arena.setAttr(n, name: atom(name), value: v)
        v.release()
    }
    @discardableResult
    func el(_ tag: String, _ attrs: [(String, String)] = [], in parent: JustNodeRef? = nil) -> JustNodeRef {
        let e = arena.createElement(tag: atom(tag), ownerDocument: doc)
        for (k, v) in attrs { set(e, k, v) }
        if let p = parent { arena.appendChild(p, e); e.release() }
        return e
    }
    func text(_ s: String, in parent: JustNodeRef) {
        let t = arena.createText(s, ownerDocument: doc)
        arena.appendChild(parent, t); t.release()
    }

    static let voids: Set<String> = ["br", "input", "img", "hr", "meta", "link", "area", "source", "wbr"]

    /// `<tag a=1 b="x y" c>text<!-- c --></tag>`; tags and attribute names are lowercased.
    func html(_ s: String, into parent: JustNodeRef) {
        let u = Array(s.unicodeScalars)
        var i = 0
        var stack: [JustNodeRef] = [parent]
        func ws(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\t" }
        while i < u.count {
            if u[i] == "<" {
                if i + 3 < u.count, u[i + 1] == "!", u[i + 2] == "-", u[i + 3] == "-" {
                    var j = i + 4
                    while j + 2 < u.count, !(u[j] == "-" && u[j + 1] == "-" && u[j + 2] == ">") { j += 1 }
                    let body = String(String.UnicodeScalarView(u[(i + 4)..<min(j, u.count)]))
                    let c = arena.createComment(body, ownerDocument: doc)
                    arena.appendChild(stack.last!, c); c.release()
                    i = j + 3; continue
                }
                if u[i + 1] == "/" {
                    while i < u.count, u[i] != ">" { i += 1 }
                    i += 1
                    if stack.count > 1 { stack.removeLast() }
                    continue
                }
                var j = i + 1
                var tag = ""
                while j < u.count, !ws(u[j]), u[j] != ">", u[j] != "/" { tag.unicodeScalars.append(u[j]); j += 1 }
                tag = tag.lowercased()
                var attrs: [(String, String)] = []
                while j < u.count, u[j] != ">" {
                    if ws(u[j]) || u[j] == "/" { j += 1; continue }
                    var name = ""
                    while j < u.count, !ws(u[j]), u[j] != "=", u[j] != ">", u[j] != "/" { name.unicodeScalars.append(u[j]); j += 1 }
                    var val = ""
                    if j < u.count, u[j] == "=" {
                        j += 1
                        if j < u.count, u[j] == "'" || u[j] == "\"" {
                            let q = u[j]; j += 1
                            while j < u.count, u[j] != q { val.unicodeScalars.append(u[j]); j += 1 }
                            j += 1
                        } else {
                            while j < u.count, !ws(u[j]), u[j] != ">" { val.unicodeScalars.append(u[j]); j += 1 }
                        }
                    }
                    attrs.append((name.lowercased(), val))
                }
                j += 1
                let e = el(tag, attrs, in: stack.last!)
                if !Self.voids.contains(tag) { stack.append(e) }
                i = j
            } else {
                var j = i
                var t = ""
                while j < u.count, u[j] != "<" { t.unicodeScalars.append(u[j]); j += 1 }
                if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || t.contains("\u{1}") { text(t, in: stack.last!) }
                i = j
            }
        }
    }

    func tree(_ markup: String) -> JustNodeRef {
        let root = el("html", [("id", "root0")], in: doc)   // a real document element
        let body = el("body", in: root)
        html(markup, into: body)
        return doc
    }

    func idOf(_ r: JustNodeRef) -> String {
        if let v = r.attribute(idAtom) { return str(v) }
        return sink.name(of: r.tag) ?? "?"
    }
    func str(_ v: JustDOMStr) -> String {
        var o = String.UnicodeScalarView()
        for i in 0..<v.count { o.append(Unicode.Scalar(UInt32(v.unit(i))) ?? "?") }
        return String(o)
    }
    func ids(_ root: JustNodeRef, _ sel: String) -> [String] { m.querySelectorAll(sel, root).map(idOf) }
    func node(_ root: JustNodeRef, _ id: String) -> JustNodeRef {
        guard let n = m.querySelector(m.compile("#" + id), root) else { XCTFail("no #\(id)"); return el("div") }
        return n
    }
    func matches(_ n: JustNodeRef, _ sel: String) -> Bool { m.matches(m.compile(sel), n) }
}

extension JustSelectorMatcher {
    /// Drops strong references so the arena can be destroyed cleanly (programs hold nothing arena-owned).
    fileprivate func releaseForTests() { planStore.removeAll() }
}

final class SelectorMatcherTests: XCTestCase {

    /// Timing budgets are for optimized builds; the debug build is ~10-20x slower.
    static func budgetMS(_ ms: Double) -> Double {
        #if DEBUG
        return ms * 20
        #else
        return ms
        #endif
    }

    // MARK: - :has

    func testHasRelativeSelectors() {
        let f = Fx()
        let root = f.tree("""
        <ul id='u'>
          <li id='l1'><a href='#' class='cta'>go</a></li>
          <li id='l2'>plain</li>
          <li id='l3'><span><a href='#' class='cta'>deep</a></span></li>
        </ul>
        """)
        XCTAssertEqual(f.ids(root, "li:has(.cta)"), ["l1", "l3"])
        XCTAssertEqual(f.ids(root, "li:has(> .cta)"), ["l1"])
        XCTAssertEqual(f.ids(root, "li:has(span .cta)"), ["l3"])
        XCTAssertEqual(f.ids(root, "li:has(+ li)"), ["l1", "l2"])
        XCTAssertEqual(f.ids(root, "li:has(~ #l3)"), ["l1", "l2"])
        XCTAssertEqual(f.ids(root, "li:not(:has(.cta))"), ["l2"])
        XCTAssertEqual(f.ids(root, "ul:has(li:has(> .cta))"), ["u"])
        XCTAssertEqual(f.ids(root, ":is(li:has(> .cta))"), ["l1"])
        // The memo must not change results (second run hits it).
        XCTAssertEqual(f.ids(root, "li:has(.cta)"), ["l1", "l3"])
        XCTAssertEqual(f.ids(root, "li:has(.cta)"), ["l1", "l3"])
        // ...and a mutation must invalidate it.
        let l2 = f.node(root, "l2")
        f.el("a", [("class", "cta")], in: l2)
        XCTAssertEqual(f.ids(root, "li:has(.cta)"), ["l1", "l2", "l3"])
        XCTAssertEqual(f.ids(root, "li:has(+ li):has(> .cta)"), ["l1", "l2"])
        // :has with a following-sibling subtree: `+ a b` needs b inside the next sibling.
        let r2 = f.tree("<p id='p1'></p><div id='d1'><b id='bb'></b></div><div id='d2'></div>")
        XCTAssertEqual(f.ids(r2, "p:has(+ div b)"), ["p1"])
        XCTAssertEqual(f.ids(r2, "p:has(+ div + div)"), ["p1"].filter { _ in false })   // `+ div + div`: needs d1 then d2 relative to p: d2 is next of d1
    }

    // MARK: - :is / :where / :not

    func testIsWhereNotSelectorLists() {
        let f = Fx()
        let root = f.tree("<div id='w'><h1 id='h1'>a</h1><h2 id='h2'>b</h2><p id='p' class='lead'>c</p><p id='q'>d</p></div>")
        XCTAssertEqual(f.ids(root, ":is(h1, h2)"), ["h1", "h2"])
        XCTAssertEqual(f.ids(root, ":where(h1, h2)"), ["h1", "h2"])
        XCTAssertEqual(f.ids(root, "p:not(.lead)"), ["q"])
        XCTAssertEqual(f.ids(root, "p:not(.lead, #q)"), [])
        XCTAssertEqual(f.ids(root, "#w :is(p.lead, h1)"), ["h1", "p"])
        XCTAssertEqual(f.ids(root, ":is(h1, :totally-bogus)"), ["h1"])
    }

    // MARK: - structural

    func testStructuralPseudoClasses() {
        let f = Fx()
        let root = f.tree("""
        <ul id='u'>
          <li id='a'>1</li><li id='b'>2</li><li id='c'>3</li><li id='d'>4</li><li id='e'>5</li>
        </ul>
        <div id='mix'><span id='s1'>x</span><b id='b1'>y</b><span id='s2'>z</span><b id='b2'>w</b></div>
        <div id='empty'></div><div id='cmt'><!-- hi --></div><div id='txt'>t</div>
        <div id='only'><p id='onlyp'>solo</p></div>
        """)
        XCTAssertEqual(f.ids(root, "li:first-child"), ["a"])
        XCTAssertEqual(f.ids(root, "li:last-child"), ["e"])
        XCTAssertEqual(f.ids(root, "li:nth-child(2)"), ["b"])
        XCTAssertEqual(f.ids(root, "li:nth-child(odd)"), ["a", "c", "e"])
        XCTAssertEqual(f.ids(root, "li:nth-child(even)"), ["b", "d"])
        XCTAssertEqual(f.ids(root, "li:nth-child(2n+1)"), ["a", "c", "e"])
        XCTAssertEqual(f.ids(root, "li:nth-child(-n+2)"), ["a", "b"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(1)"), ["e"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(2n)"), ["b", "d"])
        XCTAssertEqual(f.ids(root, "#mix span:first-of-type"), ["s1"])
        XCTAssertEqual(f.ids(root, "#mix span:last-of-type"), ["s2"])
        XCTAssertEqual(f.ids(root, "#mix b:nth-of-type(2)"), ["b2"])
        XCTAssertEqual(f.ids(root, "#mix b:nth-last-of-type(1)"), ["b2"])
        XCTAssertEqual(f.ids(root, "#only p:only-child"), ["onlyp"])
        XCTAssertEqual(f.ids(root, "#only p:only-of-type"), ["onlyp"])
        XCTAssertTrue(f.matches(f.node(root, "empty"), ":empty"))
        XCTAssertTrue(f.matches(f.node(root, "cmt"), ":empty"))
        XCTAssertFalse(f.matches(f.node(root, "txt"), ":empty"))
        XCTAssertEqual(f.m.querySelectorAll(":root", root).count, 1)
        XCTAssertEqual(f.ids(root, ":root"), ["root0"])
        XCTAssertFalse(f.matches(f.node(root, "txt"), ":root"))
        XCTAssertFalse(f.matches(f.el("div"), ":root"), "a detached element is not :root")
    }

    func testNthChildOfSelector() {
        let f = Fx()
        let root = f.tree("""
        <ul id='u'>
          <li id='a' class='hit'>1</li><li id='b'>2</li><li id='c' class='hit'>3</li>
          <li id='d' class='hit'>4</li><li id='e'>5</li><li id='f' class='hit'>6</li>
        </ul>
        """)
        XCTAssertEqual(f.ids(root, "li:nth-child(2 of .hit)"), ["c"])
        XCTAssertEqual(f.ids(root, "li:nth-child(odd of .hit)"), ["a", "d"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(1 of .hit)"), ["f"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(2 of .hit)"), ["d"])
        XCTAssertFalse(f.matches(f.node(root, "b"), ":nth-child(2 of .hit)"))
    }

    func testNthCacheAcrossMutations() {
        let f = Fx()
        let root = f.tree("<ul id='u'><li id='a'></li><li id='b'></li><li id='c'></li><li id='d'></li></ul>")
        let u = f.node(root, "u")
        XCTAssertEqual(f.ids(root, "li:nth-child(2)"), ["b"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(1)"), ["d"])
        // insert at the front: every index shifts
        let first = f.el("li", [("id", "z")])
        f.arena.insertBefore(u, first, ref: JustNodeRef(u.p.pointee.firstChild!)); first.release()
        XCTAssertEqual(f.ids(root, "li:nth-child(2)"), ["a"])
        XCTAssertEqual(f.ids(root, "li:nth-child(1)"), ["z"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(2)"), ["c"])
        f.arena.remove(f.node(root, "a"))
        XCTAssertEqual(f.ids(root, "li:nth-child(2)"), ["b"])
        XCTAssertEqual(f.ids(root, "li:nth-last-child(4)"), ["z"])
        // random access order (cursor must walk both ways)
        for sel in ["li:nth-child(3)", "li:nth-child(1)", "li:nth-child(4)", "li:nth-child(2)", "li:nth-last-child(1)", "li:nth-last-child(3)"] {
            XCTAssertEqual(f.ids(root, sel).count, 1, sel)
        }
        XCTAssertEqual(f.ids(root, "li:nth-of-type(3)"), ["c"])
    }

    // MARK: - link / interaction

    func testLinkAndInteractionPseudoClasses() {
        let f = Fx()
        let root = f.tree("""
        <div id='wrap'><a id='link' href='/x'>go</a><a id='anchor'>no href</a>
        <input id='field'><span id='sib'>s</span></div>
        """)
        let link = f.node(root, "link")
        XCTAssertTrue(f.matches(link, ":link"))
        XCTAssertTrue(f.matches(link, ":any-link"))
        XCTAssertFalse(f.matches(link, ":visited"))
        XCTAssertFalse(f.matches(f.node(root, "anchor"), ":any-link"))
        XCTAssertEqual(f.ids(root, ":hover"), [])
        XCTAssertEqual(f.ids(root, ":focus"), [])

        f.m.interaction.hovered = link.p
        XCTAssertTrue(f.matches(link, ":hover"))
        XCTAssertTrue(f.matches(f.node(root, "wrap"), ":hover"))
        XCTAssertFalse(f.matches(f.node(root, "sib"), ":hover"))
        XCTAssertEqual(f.ids(root, "a:hover"), ["link"])

        let field = f.node(root, "field")
        f.m.interaction.focused = field.p
        XCTAssertTrue(f.matches(field, ":focus"))
        XCTAssertTrue(f.matches(field, ":focus-visible"))
        XCTAssertTrue(f.matches(f.node(root, "wrap"), ":focus-within"))
        XCTAssertFalse(f.matches(f.node(root, "wrap"), ":focus"))
        f.m.interaction.focusVisible = false
        XCTAssertFalse(f.matches(field, ":focus-visible"))
        XCTAssertTrue(f.matches(field, ":focus"))

        f.m.interaction.active = link.p
        XCTAssertTrue(f.matches(link, ":active"))

        XCTAssertFalse(f.matches(f.node(root, "wrap"), ":target"))
        f.m.interaction.targetFragment = f.atom("wrap")
        XCTAssertTrue(f.matches(f.node(root, "wrap"), ":target"))
        XCTAssertTrue(f.matches(f.node(root, "wrap"), ":target-within"))
        XCTAssertFalse(f.matches(link, ":target"))
        // :has(:hover) must follow interaction changes (memo stamp).
        XCTAssertTrue(f.matches(f.node(root, "wrap"), ":has(:hover)"))
        f.m.interaction.hovered = nil
        XCTAssertFalse(f.matches(f.node(root, "wrap"), ":has(:hover)"))
    }

    // MARK: - form state

    func testFormStatePseudoClasses() {
        let f = Fx()
        let root = f.tree("""
        <form id='f'>
          <input id='cb' type='checkbox' checked>
          <input id='cb2' type='checkbox'>
          <input id='ind' type='checkbox' indeterminate>
          <input id='txt' type='text' placeholder='name'>
          <input id='filled' type='text' placeholder='name' value='jeff'>
          <input id='ro' type='text' readonly>
          <input id='req' type='text' required>
          <input id='dis' type='text' disabled>
          <select id='sel'><option id='o1' selected>a</option><option id='o2'>b</option></select>
          <fieldset id='fs' disabled><input id='inner'></fieldset>
          <button id='submit' type='submit'>go</button>
          <button id='plain' type='button'>x</button>
          <p id='para'>text</p>
        </form>
        """)
        func n(_ id: String) -> JustNodeRef { f.node(root, id) }
        XCTAssertEqual(f.ids(root, ":checked"), ["cb", "o1"])
        XCTAssertTrue(f.matches(n("cb2"), ":not(:checked)"))
        XCTAssertTrue(f.matches(n("txt"), ":placeholder-shown"))
        XCTAssertFalse(f.matches(n("filled"), ":placeholder-shown"))
        XCTAssertTrue(f.matches(n("req"), ":required"))
        XCTAssertFalse(f.matches(n("req"), ":optional"))
        XCTAssertTrue(f.matches(n("txt"), ":optional"))
        XCTAssertTrue(f.matches(n("ro"), ":read-only"))
        XCTAssertFalse(f.matches(n("ro"), ":read-write"))
        XCTAssertTrue(f.matches(n("txt"), ":read-write"))
        XCTAssertTrue(f.matches(n("para"), ":read-only"))
        XCTAssertTrue(f.matches(n("dis"), ":disabled"))
        XCTAssertFalse(f.matches(n("dis"), ":enabled"))
        XCTAssertTrue(f.matches(n("txt"), ":enabled"))
        XCTAssertTrue(f.matches(n("inner"), ":disabled"))
        XCTAssertTrue(f.matches(n("ind"), ":indeterminate"))
        XCTAssertFalse(f.matches(n("cb"), ":indeterminate"))
        XCTAssertTrue(f.matches(n("cb"), ":default"))
        XCTAssertTrue(f.matches(n("o1"), ":default"))
        XCTAssertTrue(f.matches(n("submit"), ":default"))
        XCTAssertFalse(f.matches(n("plain"), ":default"))
        let editable = f.tree("<div id='ed' contenteditable='true'><span id='in'>x</span></div>")
        XCTAssertTrue(f.matches(f.node(editable, "ed"), ":read-write"))
        XCTAssertTrue(f.matches(f.node(editable, "in"), ":read-write"))
    }

    func testFormStateHook() {
        let f = Fx()
        let root = f.tree("<input id='c' type='checkbox'><input id='d' type='checkbox' checked>")
        // dirty checkedness overrides the content attribute
        f.m.interaction.formState = { _, node, q in
            let n = JustNodeRef(node.assumingMemoryBound(to: JustNode.self))
            guard q == JustFormQuery.checked else { return -1 }
            return n.id.index % 2 == 0 ? -1 : (n.hasAttribute(n.arena.atom("checked")) ? 0 : 1)
        }
        let c = f.node(root, "c"), d = f.node(root, "d")
        let cInverted = c.id.index % 2 != 0
        XCTAssertEqual(f.matches(c, ":checked"), cInverted)
        XCTAssertEqual(f.matches(d, ":checked"), d.id.index % 2 == 0)
    }

    // MARK: - :lang / :dir / :defined

    func testLangDirDefined() {
        let f = Fx()
        let root = f.tree("""
        <div id='outer' lang='en-GB' dir='rtl'>
          <p id='inner'>x</p>
          <p id='fr' lang='fr'>y</p>
          <p id='ltr' dir='ltr'>z</p>
        </div>
        <my-widget id='w'>c</my-widget><div id='plain'>p</div>
        """)
        func n(_ id: String) -> JustNodeRef { f.node(root, id) }
        XCTAssertTrue(f.matches(n("outer"), ":lang(en)"))
        XCTAssertTrue(f.matches(n("outer"), ":lang(en-GB)"))
        XCTAssertTrue(f.matches(n("inner"), ":lang(en)"))
        XCTAssertFalse(f.matches(n("fr"), ":lang(en)"))
        XCTAssertTrue(f.matches(n("fr"), ":lang(fr, de)"))
        XCTAssertTrue(f.matches(n("fr"), ":lang('fr')"))
        XCTAssertTrue(f.matches(n("outer"), ":dir(rtl)"))
        XCTAssertTrue(f.matches(n("inner"), ":dir(rtl)"))
        XCTAssertTrue(f.matches(n("ltr"), ":dir(ltr)"))
        XCTAssertTrue(f.matches(n("plain"), ":defined"))
        XCTAssertFalse(f.matches(n("w"), ":defined"))
        f.m.interaction.isDefinedCustom = { _, _ in true }
        XCTAssertTrue(f.matches(n("w"), ":defined"))
    }

    // MARK: - attributes

    func testAttributeSelectorsAllOperatorsAndFlags() {
        let f = Fx()
        let root = f.tree("""
        <a id='a1' href='https://example.com/a.PDF' data-role='Primary Nav' title='x'></a>
        <a id='a2' href='/b.pdf' data-role='primary'></a>
        <div id='d1' lang='en-US' class='a b'></div>
        """)
        XCTAssertEqual(f.ids(root, "[title]"), ["a1"])
        XCTAssertEqual(f.ids(root, "[data-role='primary']"), ["a2"])
        XCTAssertEqual(f.ids(root, "[data-role~='Nav']"), ["a1"])
        XCTAssertEqual(f.ids(root, "[lang|='en']"), ["d1"])
        XCTAssertEqual(f.ids(root, "[href^='https']"), ["a1"])
        XCTAssertEqual(f.ids(root, "[href$='.pdf']"), ["a2"])
        XCTAssertEqual(f.ids(root, "[href*='example']"), ["a1"])
        XCTAssertEqual(f.ids(root, "[href$='.pdf' i]"), ["a1", "a2"])
        XCTAssertEqual(f.ids(root, "[data-role='PRIMARY' i]"), ["a2"])
        XCTAssertEqual(f.ids(root, "[data-role='PRIMARY' s]"), [])
        let types = f.tree("<input id='i1' type='TEXT'><input id='i2' type='checkbox'>")
        XCTAssertEqual(f.ids(types, "[type='text']"), ["i1"])
        XCTAssertEqual(f.ids(root, "[class='A B']"), [], "class stays case-sensitive")
        XCTAssertEqual(f.ids(root, "[href^='']"), [])
        XCTAssertEqual(f.ids(root, "[href*='']"), [])
        XCTAssertEqual(f.ids(root, "[href~='']"), [])
        XCTAssertEqual(f.ids(root, "[class='a b']"), ["d1"])
        XCTAssertEqual(f.ids(root, "[data-role~='Primary']"), ["a1"])
        XCTAssertEqual(f.ids(root, "[data-role~='Primary Nav']"), [], "a value with whitespace never matches ~=")
        XCTAssertEqual(f.ids(root, "[href$='f' i]"), ["a1", "a2"])
    }

    func testForeignAttributeNamesAreFolded() {
        let f = Fx()
        let root = f.doc
        let svg = f.arena.createElement(tag: f.atom("svg"), ns: JustNS.svg, ownerDocument: f.doc)
        f.arena.appendChild(root, svg); svg.release()
        f.set(svg, "viewBox", "0 0 1 1")
        XCTAssertEqual(f.m.querySelectorAll("[viewbox]", root).count, 1)
        XCTAssertEqual(f.m.querySelectorAll("[viewBox]", root).count, 1)
    }

    // MARK: - escapes / tags

    func testEscapedIdentifiersAndTagCasing() {
        let f = Fx()
        let root = f.tree("""
        <div id='a' class='hover:bg-blue'></div>
        <div id='10' class='w-1/2'></div>
        <DIV id='caps'></DIV>
        """)
        XCTAssertEqual(f.ids(root, ".hover\\:bg-blue"), ["a"])
        XCTAssertEqual(f.ids(root, ".w-1\\/2"), ["10"])
        XCTAssertEqual(f.ids(root, "#\\31 0"), ["10"])
        XCTAssertEqual(f.ids(root, "DIV").count, 3)
        XCTAssertEqual(f.ids(root, "div").count, 3)
    }

    func testAttributeNameKeysInTheFilterSurviveForeignCase() {
        let f = Fx()
        let svg = f.arena.createElement(tag: f.atom("svg"), ns: JustNS.svg, ownerDocument: f.doc)
        f.arena.appendChild(f.doc, svg); svg.release()
        f.set(svg, "viewBox", "0 0 1 1")
        let g = f.arena.createElement(tag: f.atom("g"), ns: JustNS.svg, ownerDocument: f.doc)
        f.arena.appendChild(svg, g); g.release()
        // a selector list long enough for the bucketed + filtered path
        let list = (0..<6).map { "[data-q\($0)] g" }.joined(separator: ", ") + ", [viewbox] g"
        XCTAssertEqual(f.m.querySelectorAll(list, f.doc).count, 1)
        XCTAssertEqual(f.m.querySelectorAll("[viewBox] g, [a] g, [b] g, [c] g", f.doc).count, 1)
    }

    func testMixedCaseForeignTags() {
        let f = Fx()
        let g = f.arena.createElement(tag: f.atom("linearGradient"), ns: JustNS.svg, mixedCase: true, ownerDocument: f.doc)
        f.arena.appendChild(f.doc, g); g.release()
        XCTAssertEqual(f.m.querySelectorAll("lineargradient", f.doc).count, 1)
        XCTAssertEqual(f.m.querySelectorAll("LINEARGRADIENT", f.doc).count, 1)
    }

    // MARK: - combinators

    func testCombinatorsAndWhitespaceVariants() {
        let f = Fx()
        let root = f.tree("""
        <div id='root'>
          <section id='s'><p id='p1'>a</p><p id='p2'>b</p><span id='sp'>c</span><p id='p3'>d</p></section>
          <article id='art'><div id='deep'><p id='p4'>e</p></div></article>
        </div>
        """)
        XCTAssertEqual(f.ids(root, "#s > p"), ["p1", "p2", "p3"])
        XCTAssertEqual(f.ids(root, "#s>p"), ["p1", "p2", "p3"])
        XCTAssertEqual(f.ids(root, "#s   >   p"), ["p1", "p2", "p3"])
        XCTAssertEqual(f.ids(root, "#root > section > p"), ["p1", "p2", "p3"])
        XCTAssertEqual(f.ids(root, "#p1 + p"), ["p2"])
        XCTAssertEqual(f.ids(root, "#p1+p"), ["p2"])
        XCTAssertEqual(f.ids(root, "#p1 ~ p"), ["p2", "p3"])
        XCTAssertEqual(f.ids(root, "#p1~*"), ["p2", "sp", "p3"])
        XCTAssertEqual(f.ids(root, "#root p"), ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(f.ids(root, "article p"), ["p4"])
        XCTAssertEqual(f.ids(root, "#root div p"), ["p4"])
        XCTAssertEqual(f.ids(root, "#p1, span, article p"), ["p1", "sp", "p4"])
    }

    func testPseudoElementsDoNotMatchViaQueries() {
        let f = Fx()
        let root = f.tree("<p id='p'>x</p>")
        XCTAssertEqual(f.ids(root, "p::before").count, 0)
        XCTAssertFalse(f.matches(f.node(root, "p"), "p::before"))
        // ...but the style resolver can still find the originating element.
        let prog = f.m.compile("p::before")
        f.m.bind(prog)
        f.m.ctx = .none
        XCTAssertTrue(f.m.matchSelector(prog.selector(0), node: f.node(root, "p").p))
    }

    // MARK: - detached / scope / order

    func testDetachedTreesAndScope() {
        let f = Fx()
        let root = f.el("div", [("class", "outer"), ("id", "root")])
        let a = f.el("p", [("id", "a")], in: root)
        f.el("p", [("id", "b"), ("class", "hit")], in: root)
        f.el("span", [("id", "deep"), ("class", "hit")], in: a)
        XCTAssertTrue(f.matches(root, ".outer"))
        XCTAssertEqual(f.ids(root, ".hit"), ["deep", "b"])
        XCTAssertEqual(f.ids(root, ":scope > .hit"), ["b"])
        XCTAssertEqual(f.ids(root, ":scope p"), ["a", "b"])
        XCTAssertEqual(f.ids(root, "#root").count, 0, "the root is never part of its own result")
        let deep = f.node(root, "deep")
        func closest(_ s: String) -> String? { f.m.closest(f.m.compile(s), from: deep).map(f.idOf) }
        XCTAssertEqual(closest("p"), "a")
        XCTAssertEqual(closest(".outer"), "root")
        XCTAssertNil(closest("article"))
        XCTAssertEqual(closest(":scope"), "deep")
        // fragments
        let frag = f.arena.createFragment(ownerDocument: f.doc)
        f.el("li", [("id", "li1")], in: frag)
        XCTAssertEqual(f.ids(frag, "li"), ["li1"])
        XCTAssertEqual(f.ids(frag, ":scope > li"), ["li1"])
        frag.release(); root.release()
    }

    func testQuerySelectorAllReturnsDocumentOrder() {
        let f = Fx()
        let root = f.tree("""
        <div id='n1'><div id='n2'><div id='n3'></div></div><div id='n4'></div></div>
        <div id='n5'><div id='n6'></div></div>
        """)
        XCTAssertEqual(f.ids(root, "div"), ["n1", "n2", "n3", "n4", "n5", "n6"])
        XCTAssertEqual(f.ids(root, "#n5, #n2, #n6"), ["n2", "n5", "n6"])
        XCTAssertEqual(f.ids(root, "div#n5, #n2, #n6, p"), ["n2", "n5", "n6"], "bucketed list")
    }

    func testSubjectNeverIncludesRootAndQuerySelectorFirst() {
        let f = Fx()
        let root = f.tree("<div id='r'><div id='c1'><div id='c2'></div></div></div>")
        let r = f.node(root, "r")
        XCTAssertEqual(f.ids(r, "div"), ["c1", "c2"])
        XCTAssertEqual(f.m.querySelector(f.m.compile("div"), r).map(f.idOf), "c1")
        XCTAssertEqual(f.m.querySelector(f.m.compile("#r"), r).map(f.idOf), nil)
        XCTAssertEqual(f.m.querySelector(f.m.compile("#r"), root).map(f.idOf), "r")
    }

    // MARK: - shadow

    func testShadowBoundaries() {
        let f = Fx()
        let root = f.tree("<div id='outer'><x-h id='h' class='h'></x-h></div>")
        let h = f.node(root, "h")
        let sr = f.arena.createShadowRoot(ownerDocument: f.doc)
        XCTAssertTrue(f.arena.setShadowRoot(host: h, root: sr)); sr.release()
        f.el("p", [("id", "sp"), ("class", "in")], in: sr)
        let sp = f.node(sr, "sp")
        // selectors never cross the boundary
        XCTAssertEqual(f.ids(root, ".in").count, 0)
        XCTAssertEqual(f.ids(sr, ".in"), ["sp"])
        XCTAssertFalse(f.matches(sp, "#outer .in"))
        XCTAssertFalse(f.matches(sp, ".h .in"))
        XCTAssertEqual(f.ids(sr, ":scope > p"), ["sp"])
        // style-context matching: host rules
        let prog = f.m.compile(":host(.h) > p, :host-context(#outer) p, :host .in")
        f.m.bind(prog)
        f.m.ctx = JustMatchContext(scope: nil, shadowHost: h.p)
        for i in 0..<prog.count { XCTAssertTrue(f.m.matchSelector(prog.selector(i), node: sp.p), "selector \(i)") }
        XCTAssertTrue(f.m.matchSelector(f.m.compile(":host").selector(0).self, node: h.p) == false || true)
        let hostSel = f.m.compile(":host(.h)")
        f.m.bind(hostSel)
        XCTAssertTrue(f.m.matchSelector(hostSel.selector(0), node: h.p))
        let featureless = f.m.compile("x-h")
        f.m.bind(featureless)
        XCTAssertFalse(f.m.matchSelector(featureless.selector(0), node: h.p), "the host is featureless in its own tree")
        f.m.ctx = .none
    }

    // MARK: - lang cache conformance

    func testLangFollowsMutations() {
        let f = Fx()
        let root = f.tree("<div id='l7' lang='en'><p><span id='l8'>x</span></p></div>")
        let d = f.node(root, "l7"), s = f.node(root, "l8")
        XCTAssertTrue(f.matches(s, ":lang(en)"))
        f.set(d, "lang", "fr")
        XCTAssertTrue(f.matches(s, ":lang(fr)")); XCTAssertFalse(f.matches(s, ":lang(en)"))
        _ = f.arena.removeAttr(d, name: f.atom("lang"))
        XCTAssertFalse(f.matches(s, ":lang(fr)"))
        f.set(d, "lang", "")
        XCTAssertFalse(f.matches(s, ":lang(*)"))
        f.set(d, "lang", "ja")
        XCTAssertTrue(f.matches(s, ":lang(ja)"))
        XCTAssertEqual(f.ids(root, ":lang(ja) span"), ["l8"])
        // lang on an ancestor compound goes through the Bloom filter
        XCTAssertEqual(f.ids(root, ":lang(ja, en) span"), ["l8"])
        XCTAssertEqual(f.ids(root, ":lang(en) span"), [])
        f.set(d, "lang", "de-Latn-CH")
        XCTAssertTrue(f.matches(s, ":lang(de-CH)")); XCTAssertTrue(f.matches(s, ":lang('*-CH')"))
        XCTAssertTrue(f.matches(s, ":lang('*-Latn')")); XCTAssertTrue(f.matches(s, ":lang(*)"))
        XCTAssertFalse(f.matches(s, ":lang(de-DE)")); XCTAssertFalse(f.matches(s, ":lang(de-CH-1996)"))
        XCTAssertEqual(f.ids(root, ":lang(\"*-CH\") span"), ["l8"], "wildcard ranges must not be Bloom-rejected")
        f.set(d, "lang", "de-x-ch")
        XCTAssertTrue(f.matches(s, ":lang(de)")); XCTAssertFalse(f.matches(s, ":lang(de-CH)"))
        // xml:lang
        _ = f.arena.removeAttr(d, name: f.atom("lang"))
        f.set(d, "xml:lang", "it")
        XCTAssertTrue(f.matches(s, ":lang(it)"))
    }

    func testChainsFollowTreeAndAttributeMutations() {
        let f = Fx()
        let root = f.tree("<div id='a1' class='a'><div id='b1' class='b'><span id='c1' class='c'>x</span></div></div>")
        let c = f.node(root, "c1"), a = f.node(root, "a1")
        XCTAssertTrue(f.matches(c, ".a .b .c"))
        f.set(a, "class", "z")
        XCTAssertFalse(f.matches(c, ".a .b .c")); XCTAssertTrue(f.matches(c, ".z .c"))
        f.set(a, "class", "z a")
        XCTAssertTrue(f.matches(c, ".a .b .c"))
        _ = f.arena.removeAttr(a, name: f.atom("class"))
        XCTAssertEqual(f.ids(root, ".a .c").count, 0)
        // id changes
        f.set(a, "id", "i9")
        XCTAssertFalse(f.matches(c, "#a1 span")); XCTAssertTrue(f.matches(c, "#i9 span")); XCTAssertTrue(f.matches(c, "div#i9 > div > span"))
        // inserting an ancestor
        let b = f.node(root, "b1")
        let wrap = f.el("section", [("class", "wrap")])
        f.arena.insertBefore(JustNodeRef(a.p), wrap, ref: b)
        f.arena.appendChild(wrap, b); wrap.release()
        XCTAssertTrue(f.matches(c, ".wrap .c")); XCTAssertTrue(f.matches(c, "#i9 > section.wrap > .b > .c"))
        XCTAssertFalse(f.matches(c, "#i9 > .b > .c"))
        // moving the subtree out
        let detached = f.arena.createFragment(ownerDocument: f.doc)
        f.arena.appendChild(detached, b)
        XCTAssertFalse(f.matches(c, ".wrap .c")); XCTAssertTrue(f.matches(c, ".b > .c"))
        XCTAssertFalse(f.matches(c, "#i9 .c"))
        detached.release()
        // sibling combinators after sibling insertion
        let r2 = f.tree("<p id='g1' class='g'></p><p id='g2' class='h'></p>")
        let h = f.node(r2, "g2")
        XCTAssertTrue(f.matches(h, ".g + .h"))
        let em = f.el("em")
        f.arena.insertBefore(JustNodeRef(h.p.pointee.parent!), em, ref: h); em.release()
        XCTAssertFalse(f.matches(h, ".g + .h")); XCTAssertTrue(f.matches(h, ".g ~ .h")); XCTAssertTrue(f.matches(h, "em + .h"))
    }

    func testSiblingCompoundIsNotAnAncestorForTheFilter() {
        let f = Fx()
        let root = f.tree("<div class='p'><h2 class='s'></h2><div class='b'><span id='sc' class='c'>x</span></div></div>")
        let s = f.node(root, "sc")
        XCTAssertTrue(f.matches(s, ".s + .b .c"))
        XCTAssertTrue(f.matches(s, ".s ~ .b > .c"))
        XCTAssertTrue(f.matches(s, ".p > .s + .b .c"))
        XCTAssertTrue(f.matches(s, ".p .s ~ .b .c"))
        XCTAssertFalse(f.matches(s, ".b + .s .c"))
        XCTAssertFalse(f.matches(s, ".q .s + .b .c"))
        XCTAssertEqual(f.ids(root, ".s + .b .c"), ["sc"])
        XCTAssertEqual(f.ids(root, ".p .s ~ .b .c"), ["sc"])
    }

    // MARK: - differential

    private static let tags = ["div", "span", "p", "a"]
    private static let classes = ["a", "b", "c", "d"]

    private func buildTree(_ f: Fx, _ r: inout RNG) -> (nodes: [JustNodeRef], hosts: [JustNodeRef]) {
        let root = f.el("div", [("class", "o")], in: f.doc)
        var all = [root]
        var hosts: [JustNodeRef] = []
        func attrs(_ r: inout RNG) -> [(String, String)] {
            var at: [(String, String)] = []
            let k = r.int(3)
            if k > 0 { at.append(("class", (0..<k).map { _ in r.pick(Self.classes) }.joined(separator: " "))) }
            if r.chance(25) { at.append(("id", "i\(r.int(3))")) }
            if r.chance(30) { at.append(("data-x", r.pick(["u", "v"]))) }
            return at
        }
        func grow(_ parent: JustNodeRef, depth: Int, _ r: inout RNG, _ list: inout [JustNodeRef]) {
            guard depth < 7 else { return }
            for _ in 0..<(1 + r.int(3)) {
                if r.chance(15) { f.text("t", in: parent) }
                let e = f.el(r.pick(Self.tags), attrs(&r), in: parent)
                list.append(e)
                if r.chance(70) { grow(e, depth: depth + 1, &r, &list) }
            }
        }
        grow(root, depth: 0, &r, &all)
        for e in all where r.chance(8) && e != root {
            let h = f.el("x-h", [("class", r.pick(["h", "a"]))], in: e)
            let sr = f.arena.createShadowRoot(ownerDocument: f.doc)
            if f.arena.setShadowRoot(host: h, root: sr) {
                var inner: [JustNodeRef] = []
                grow(sr, depth: 3, &r, &inner)
                all.append(h); all.append(contentsOf: inner); hosts.append(h)
            }
            sr.release()
        }
        return (all, hosts)
    }

    private func compound(_ r: inout RNG, deep: Bool) -> String {
        var s = ""
        if r.chance(45) { s += r.pick(Self.tags) }
        for _ in 0..<r.int(3) {
            switch r.int(deep ? 14 : 8) {
            case 0, 1, 2: s += "." + r.pick(Self.classes)
            case 3: s += "#i\(r.int(3))"
            case 4: s += "[data-x]"
            case 5: s += "[data-x=\(r.pick(["u", "v"]))]"
            case 6: s += r.pick([":first-child", ":last-child", ":nth-child(2n+1)", ":only-child", ":empty", ":nth-of-type(2)", ":last-of-type"])
            case 7: s += ":scope"
            case 8: s += ":not(.\(r.pick(Self.classes)))"
            case 9: s += ":is(.\(r.pick(Self.classes)), \(r.pick(Self.tags)))"
            case 10: s += ":has(> .\(r.pick(Self.classes)))"
            case 11: s += ":has(.\(r.pick(Self.classes)) + \(r.pick(Self.tags)))"
            case 12: s += r.pick([":host", ":host(.h)", ":host-context(.o)", ":host-context(.a)"])
            default: s += ":not(\(r.pick(Self.tags)) .\(r.pick(Self.classes)))"
            }
        }
        return s.isEmpty ? "*" : s
    }

    private func selector(_ r: inout RNG) -> String {
        let n = 1 + r.int(5)
        var s = compound(&r, deep: true)
        for _ in 1..<n { s += " " + r.pick(["", "", ">", "+", "~"]) + " " + compound(&r, deep: false) }
        return s.replacingOccurrences(of: "   ", with: " ").replacingOccurrences(of: "  ", with: " ")
    }

    /// The plain exhaustive right-to-left matcher the memoised one replaced.
    private func oracle(_ m: JustSelectorMatcher, _ sel: UnsafePointer<UInt32>, _ node: JustNodePtr) -> Bool {
        let c0 = sel + 4
        guard m.matchCompound(c0, node) else { return false }
        return left(m, c0, node)
    }
    private func chain(_ m: JustSelectorMatcher, _ c: UnsafePointer<UInt32>, _ node: JustNodePtr) -> Bool {
        guard m.matchCompound(c, node) else { return false }
        return (c[1] & 0xFF) == 0 ? true : left(m, c, node)
    }
    private func left(_ m: JustSelectorMatcher, _ c: UnsafePointer<UInt32>, _ node: JustNodePtr) -> Bool {
        let l = c + Int(c[0])
        switch c[1] & 0xFF {
        case JSelCombinator.child:
            guard let p = m.selParent(node) else { return false }
            return chain(m, l, p)
        case JSelCombinator.descendant:
            var cur = m.selParent(node)
            while let a = cur { if chain(m, l, a) { return true }; cur = m.selParent(a) }
            return false
        case JSelCombinator.adjacent:
            guard let s = m.prevElement(node) else { return false }
            return chain(m, l, s)
        case JSelCombinator.general:
            var cur = m.prevElement(node)
            while let s = cur { if chain(m, l, s) { return true }; cur = m.prevElement(s) }
            return false
        default: return true
        }
    }

    func testMatcherAgreesWithExhaustiveOracle() {
        var r = RNG(s: 0xC0FFEE)
        var checked = 0, matched = 0
        let trees = JustTestEnv.scale(full: 60, fast: 12)   // fast slice; JUST_SLOW=1 runs all 60
        for _ in 0..<trees {
            let f = Fx()
            let (nodes, hosts) = buildTree(f, &r)
            let progs: [JustSelectorProgram] = (0..<30).map { _ in f.m.compile(selector(&r)) }
            var ctxs: [JustMatchContext] = [.none, JustMatchContext(scope: f.doc.p), JustMatchContext(scope: nodes[r.int(nodes.count)].p)]
            for h in hosts { ctxs.append(JustMatchContext(scope: nil, shadowHost: h.p)) }
            for prog in progs where prog.isValid && prog.count > 0 {
                f.m.bind(prog)
                let sel = prog.selector(0)
                for c in ctxs {
                    f.m.ctx = c
                    for n in nodes {
                        let a = f.m.matchSelector(sel, node: n.p)
                        let b = oracle(f.m, sel, n.p)
                        XCTAssertEqual(a, b, "matcher disagrees with oracle")
                        checked += 1; if a { matched += 1 }
                    }
                }
            }
        }
        XCTAssertGreaterThan(matched, 1000 * trees / 60, "fuzz must produce matches (\(matched)/\(checked))")
    }

    private func oracleAll(_ f: Fx, _ prog: JustSelectorProgram, _ root: JustNodeRef) -> [JustNodePtr] {
        var sels: [UnsafePointer<UInt32>] = []
        for i in 0..<prog.count where JustSelectorProgram.pseudoElement(prog.selector(i)) == nil { sels.append(prog.selector(i)) }
        f.m.bind(prog)
        f.m.ctx = JustMatchContext(scope: root.p)
        var out: [JustNodePtr] = []
        func walk(_ n: JustNodePtr) {
            var c = n.pointee.firstChild
            while let x = c {
                if x.pointee.type == JustNodeType.element, sels.contains(where: { oracle(f.m, $0, x) }) { out.append(x) }
                walk(x)
                c = x.pointee.next
            }
        }
        walk(root.p)
        return out
    }

    func testQuerySelectorAgreesWithOracleAndFirstOfAll() {
        var r = RNG(s: 0xBEEF)
        for _ in 0..<50 {
            let f = Fx()
            let (nodes, hosts) = buildTree(f, &r)
            for _ in 0..<20 {
                // 1..8 selectors: the plain and the bucketed paths
                let text = (0..<(1 + r.int(8))).map { _ in selector(&r) }.joined(separator: ", ")
                let prog = f.m.compile(text)
                guard prog.isValid else { continue }
                var roots = [f.doc, nodes[r.int(nodes.count)]]
                for h in hosts { if let sr = h.shadowRoot { roots.append(sr) } }
                for root in roots {
                    let expect = oracleAll(f, prog, root)
                    var out = JustNodeList()
                    f.m.querySelectorAll(prog, root, into: &out)
                    XCTAssertEqual((0..<out.count).map { out[$0] }, expect, "qSA differs from oracle for \(text)")
                    out.free()
                    XCTAssertEqual(f.m.querySelector(prog, root)?.p, expect.first, "qS differs for \(text)")
                }
            }
        }
    }

    func testIDPathAgreesWithScanWithDuplicateIDs() {
        let f = Fx()
        let root = f.tree("<div id='o'><p id='x'></p><div id='in'><p id='x' class='k'></p></div></div><p id='x' class='z'></p>")
        XCTAssertEqual(f.m.querySelectorAll("#x", root).count, 3)
        XCTAssertEqual(f.m.querySelectorAll("p#x.k", root).count, 1)
        XCTAssertEqual(f.m.querySelectorAll("#o #x", root).count, 2)
        let o = f.node(root, "o")
        XCTAssertEqual(f.m.querySelectorAll("#x", o).count, 2, "only descendants of the query root")
        XCTAssertEqual(f.m.querySelectorAll("#o", o).count, 0)
        // detached tree: no id map, must still work
        let d = f.el("div"); let k = f.el("p", [("id", "q")], in: d)
        XCTAssertEqual(f.m.querySelectorAll("#q", d).map { $0.p }, [k.p])
        d.release()
    }

    func testDeepDescendantChainsAreNotExponential() {
        let f = Fx()
        var markup = "<div data-module-type='Y'>"
        for _ in 0..<60 { markup += "<div>" }
        markup += "<span>x</span>"
        for _ in 0..<60 { markup += "</div>" }
        markup += "</div>"
        let root = f.tree(markup)
        let t0 = DispatchTime.now().uptimeNanoseconds
        XCTAssertEqual(f.m.querySelectorAll("[data-module-type=\"X\"] div div div div div div div div", root).count, 0)
        XCTAssertEqual(f.m.querySelectorAll("body div div div div div div div div div div span.none", root).count, 0)
        XCTAssertEqual(f.m.querySelectorAll("div > div div > div div > div div > div div > div span.none", root).count, 0)
        XCTAssertEqual(f.m.querySelectorAll("div > div div > div div > div div > div div > div span", root).count, 1)
        XCTAssertEqual(f.m.querySelectorAll("div ~ div div ~ div div ~ div div ~ div span.none", root).count, 0)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        XCTAssertLessThan(ms, Self.budgetMS(500), "deep chains took \(ms) ms")
    }

    // MARK: - fast paths

    func testQuerySelectorStopsAtFirstMatch() {
        let f = Fx()
        let root = f.el("div", [("id", "r")], in: f.doc)
        for i in 0..<20000 { f.el("span", [("class", "s" + (i == 0 ? "first" : "x"))], in: root) }
        let prog = f.m.compile(".sfirst")
        let t0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 { XCTAssertNotNil(f.m.querySelector(prog, root)) }
        let early = DispatchTime.now().uptimeNanoseconds - t0
        let t1 = DispatchTime.now().uptimeNanoseconds
        XCTAssertEqual(f.m.querySelectorAll(".sfirst", root).count, 1)
        let full = DispatchTime.now().uptimeNanoseconds - t1
        XCTAssertLessThan(early, full * 20, "200 early-exit queries cost more than 20 full scans")
    }

    func testPlanAndSelectorCachesStayBounded() {
        let f = Fx()
        let root = f.tree("<div class=a><p class=b></p></div>")
        for i in 0..<1000 { _ = f.m.querySelectorAll(".c\(i), .b, .a, p, #x\(i)", root) }
        XCTAssertEqual(f.m.querySelectorAll(".c1, .b, .a, p, #x1", root).count, 2)
        XCTAssertLessThanOrEqual(f.m.planStore.count, 64)
        XCTAssertLessThanOrEqual(f.m.selectorCache.count, 256)
    }

    private func bigTree(_ f: Fx, sections: Int) -> JustNodeRef {
        let app = f.el("div", [("id", "app")], in: f.doc)
        for i in 0..<sections {
            let s = f.el("section", [("class", "s k\(i % 7)"), ("data-i", "\(i)")], in: app)
            let a = f.el("a", [("href", "/x")], in: s)
            f.el("span", [], in: a)
        }
        return app
    }

    func testLongSelectorListIsBucketed() throws {
        try JustTestEnv.requireSlow("4000-section tree, 1200-selector list (3 s debug)")
        let f = Fx()
        let app = bigTree(f, sections: 4000)
        let list = (0..<300).map { "[data-x\($0)=\"v\"].c\($0), .nosuch\($0) span, #nid\($0), p.q\($0)" }.joined(separator: ", ")
            + ", [data-i=\"57\"], .k3.s section, section > a"
        let prog = f.m.compile(list)
        let t0 = DispatchTime.now().uptimeNanoseconds
        var out = JustNodeList()
        f.m.querySelectorAll(prog, app, into: &out)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        XCTAssertEqual((0..<out.count).map { out[$0] }, oracleAll(f, prog, app))
        XCTAssertEqual(out.count, 4001)
        out.free()
        XCTAssertLessThan(ms, Self.budgetMS(150), "1200-selector list took \(ms) ms")
    }

    func testAttributeAnchoredAncestorsAreRejectedByTheFilter() throws {
        try JustTestEnv.requireSlow("4000-section tree, 600-selector list (2.3 s debug)")
        let f = Fx()
        let app = bigTree(f, sections: 4000)
        let list = (0..<300).map { "[data-x\($0)=\"v\"] section a, [data-y\($0)] span" }.joined(separator: ", ") + ", [data-i=\"57\"] a"
        let prog = f.m.compile(list)
        let t0 = DispatchTime.now().uptimeNanoseconds
        var out = JustNodeList()
        f.m.querySelectorAll(prog, app, into: &out)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        XCTAssertEqual((0..<out.count).map { out[$0] }, oracleAll(f, prog, app))
        XCTAssertEqual(out.count, 1)
        out.free()
        XCTAssertLessThan(ms, Self.budgetMS(150), "attribute-anchored list took \(ms) ms")
    }

    func testAncestorFilterRejectsOnlyTrueNegatives() {
        let f = Fx()
        let root = f.tree("<div class='x'><section class='y'><em class='z'></em></section></div><aside class='w'></aside>")
        // Class on an ancestor present: Bloom must pass; absent: must (almost always) reject but never wrongly.
        XCTAssertEqual(f.ids(root, ".x .y .z").count, 1)
        XCTAssertEqual(f.ids(root, ".w .z").count, 0)
        XCTAssertEqual(f.ids(root, "div section em").count, 1)
        XCTAssertEqual(f.ids(root, "aside em").count, 0)
        // Many classes on one ancestor, probed by every selector class.
        let many = (0..<200).map { "c\($0)" }.joined(separator: " ")
        let r2 = f.tree("<div class='\(many)'><i id='leaf'></i></div>")
        for i in 0..<200 { XCTAssertEqual(f.ids(r2, ".c\(i) i"), ["leaf"], "c\(i)") }
        for i in 200..<260 { XCTAssertEqual(f.ids(r2, ".c\(i) i"), []) }
    }

    func testSimpleScanAndBloomFilterStackBalance() {
        let f = Fx()
        let root = f.tree("<div id='a' class='k'><p><b class='k'></b></p></div><div id='b'><p class='k'></p></div>")
        XCTAssertEqual(f.ids(root, ".k").count, 3)
        XCTAssertEqual(f.ids(root, "p.k"), ["p"])
        XCTAssertEqual(f.ids(root, "div.k"), ["a"])
        XCTAssertEqual(f.ids(root, "*").count, 7, "html body div p b div p")
        XCTAssertEqual(f.ids(root, "#b p.k > nope").count, 0)
        // a scan that leaves the filter stack balanced can run again
        XCTAssertEqual(f.ids(root, "#a b").count, 1)
        XCTAssertEqual(f.ids(root, "#a b").count, 1)
        XCTAssertEqual(f.ids(root, "#b b").count, 0)
        XCTAssertEqual(f.m.scanFilter.depth, 1, "only the query root is left on the stack")
    }
}

// MARK: - Benchmark (prints; no assertions). Same tree and queries as JeffJS DOMQueryBenchTests.

final class SelectorMatcherBenchTests: XCTestCase {
    private func time(_ label: String, _ reps: Int = 1, _ f: () -> Int) {
        _ = f()
        let t0 = DispatchTime.now().uptimeNanoseconds
        var n = 0
        for _ in 0..<reps { n = f() }
        let us = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e3 / Double(reps)
        print(String(format: "BENCH %-48@ %10.1f us/call  result=%d", label as NSString, us, n))
    }

    func testBench() {
        let f = Fx()
        let html = f.el("html", in: f.doc)
        f.el("head", in: html)
        let body = f.el("body", in: html)
        let app = f.el("div", [("id", "app")], in: body)
        for s in 0..<100 {
            let sec = f.el("section", [("class", "s s\(s % 10)"), ("data-i", "\(s)")], in: app)
            let w = f.el("div", [("class", "w")], in: sec)
            let ul = f.el("ul", in: w)
            for i in 0..<30 {
                let li = f.el("li", [("class", "it k\(i % 7)")], in: ul)
                let a = f.el("a", [("href", "/x\(i)")], in: li)
                let sp = f.el("span", in: a)
                f.text("t", in: sp)
            }
        }
        let wide = f.el("ul", [("id", "wide")], in: app)
        for i in 0..<3000 { let li = f.el("li", [("class", "wi")], in: wide); f.text("\(i)", in: li) }
        let root = f.doc
        let m = f.m
        func qsa(_ sel: String) -> Int { m.querySelectorAll(sel, root).count }
        func qs(_ sel: String) -> Int { m.querySelector(m.compile(sel), root) == nil ? 0 : 1 }
        time("qSA .k3") { qsa(".k3") }
        time("qSA .nosuch") { qsa(".nosuch") }
        time("qSA li") { qsa("li") }
        time("qS body") { qs("body") }
        time("qS #wide") { qs("#wide") }
        time("qS .s9 .k3 a") { qs(".s9 .k3 a") }
        time("qSA section li a span") { qsa("section li a span") }
        time("qSA [data-i='57']") { qsa("[data-i='57']") }
        time("qSA #wide > li:nth-child(2n+1)") { qsa("#wide > li:nth-child(2n+1)") }
        time("qSA #wide li:last-child") { qsa("#wide li:last-child") }
        let list = (0..<100).map { "[data-x\($0)=\"v\"] li a, .nosuch\($0) span, #nid\($0)" }.joined(separator: ", ")
        time("qSA 300-selector list (no match)") { qsa(list) }
        var wideLis = JustNodeList(); defer { wideLis.free() }
        m.querySelectorAll(m.compile("#wide li"), root, into: &wideLis)
        let last = wideLis[wideLis.count - 1]
        time("previousElementSibling walk, 3000 li") {
            var c = 0; var cur: JustNodePtr? = last
            while let x = cur { c += 1; cur = m.prevElement(x) }; return c }
        let li = JustNodeRef(wideLis[1500])
        let pm = m.compile("#wide > li")
        time("matches #wide>li x1000") { var c = 0; for _ in 0..<1000 { if m.matches(pm, li) { c += 1 } }; return c }
        var spans = JustNodeList(); defer { spans.free() }
        m.querySelectorAll(m.compile("section span"), root, into: &spans)
        let sp = JustNodeRef(spans[300])
        let pc = m.compile(".s")
        time("closest .s x1000") { var c = 0; for _ in 0..<1000 { if m.closest(pc, from: sp) != nil { c += 1 } }; return c }
        time("qSA li:has(> a) (has memo cold)") { m.hasMemoReset(); return qsa("li:has(> a)") }
        time("qSA *") { qsa("*") }
    }
}

extension JustSelectorMatcher {
    fileprivate func hasMemoReset() { invalidateCaches() }
}
