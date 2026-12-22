// ShadowDOMTests (DOM-05): attachShadow, slot assignment, flat tree, retargeting.
// Ports the engine-level parts of JeffJS ShadowDOMConformance (the JS-only parts, MutationObserver, event
// dispatch and the custom-element hook, are covered here at the tree-helper level).

import XCTest
@testable import Just

final class ShadowDOMTests: XCTestCase {
    var arena: JustArena!
    var sh: JustShadow!
    var doc: JustNodeRef!

    override func setUp() {
        arena = JustArena.create(sink: JustSimpleAtomSink())
        arena.setWillFree(ctx: nil) { _, p in JustShadow.willFree(JustNodeRef(p.assumingMemoryBound(to: JustNode.self))) }
        sh = JustShadow(arena: arena)
        doc = arena.createDocument()
    }
    override func tearDown() {
        doc.release()
        XCTAssertEqual(arena.liveNodes, 0)
        XCTAssertEqual(arena.liveStrings, 0)
        XCTAssertEqual(arena.destroy(), 0)
    }

    // helpers (nodes returned owned by the tree they are appended to; detached ones are released at the end via `keep`)
    var keep: [JustNodeRef] = []
    func el(_ tag: String, _ attrs: [(String, String)] = [], in parent: JustNodeRef? = nil) -> JustNodeRef {
        let e = arena.createElement(tag: arena.atom(tag), ownerDocument: doc)
        for (k, v) in attrs { set(e, k, v) }
        if let p = parent { XCTAssertTrue(arena.appendChild(p, e)); e.release() } else { keep.append(e) }
        return e
    }
    func text(_ s: String, in parent: JustNodeRef) -> JustNodeRef {
        let t = arena.createText(s, ownerDocument: doc)
        XCTAssertTrue(arena.appendChild(parent, t)); t.release()
        return t
    }
    func set(_ e: JustNodeRef, _ k: String, _ v: String) {
        let s = arena.string(v)
        arena.setAttr(e, name: arena.atom(k), value: s)
        s.release()
    }
    func attach(_ host: JustNodeRef, open: Bool = true, manual: Bool = false) -> JustNodeRef {
        guard case .ok(let r) = sh.attachShadow(host: host, options: JustShadowOptions(open: open, manualAssignment: manual)) else {
            XCTFail("attach failed"); return host
        }
        return r
    }
    func done() { for k in keep { k.release() }; keep = [] }
    func tags(_ a: [JustNodeRef]) -> [String] { a.map { arena.sink.name(of: $0.tag) ?? "#text" } }
    func isText(_ n: JustNodeRef) -> Bool { n.isText }

    // MARK: attachShadow

    func testAttachShadowBasics() {
        let a = el("div"), b = el("x-c")
        let sa = attach(a, open: true), sb = attach(b, open: false)
        XCTAssertTrue(sa.isShadowRoot); XCTAssertEqual(sa.domNodeType, 11)
        XCTAssertEqual(sa.shadowHost, a)
        XCTAssertTrue(JustShadow.isOpen(sa)); XCTAssertFalse(JustShadow.isOpen(sb))
        XCTAssertEqual(JustShadow.exposedShadowRoot(of: a), sa)
        XCTAssertNil(JustShadow.exposedShadowRoot(of: b))
        XCTAssertEqual(b.shadowRoot, sb)
        XCTAssertNil(sa.parent)
        XCTAssertFalse(JustShadow.delegatesFocus(sa))
        XCTAssertFalse(JustShadow.isManualAssignment(sa))
        XCTAssertTrue(a.has(JustNodeFlag.hasShadow))
        done()
    }

    func testAttachShadowValidity() {
        XCTAssertFalse(sh.canHaveShadowRoot(el("img")))
        XCTAssertFalse(sh.canHaveShadowRoot(el("font-face")))
        XCTAssertFalse(sh.canHaveShadowRoot(el("X-C")))
        XCTAssertTrue(sh.canHaveShadowRoot(el("x-c")))
        XCTAssertTrue(sh.canHaveShadowRoot(el("h4")))
        XCTAssertTrue(sh.canHaveShadowRoot(el("my-élément")))
        XCTAssertFalse(sh.canHaveShadowRoot(el("slot")))
        // foreign namespace
        let svg = arena.createElement(tag: arena.atom("div"), ns: JustNS.svg, ownerDocument: doc)
        XCTAssertFalse(sh.canHaveShadowRoot(svg)); svg.release()
        let d = el("div")
        _ = attach(d)
        guard case .notSupported = sh.attachShadow(host: d, options: JustShadowOptions(open: true)) else { return XCTFail() }
        guard case .notSupported = sh.attachShadow(host: el("img"), options: JustShadowOptions(open: true)) else { return XCTFail() }
        guard case .notSupported = sh.attachShadow(host: el("x-d"), options: JustShadowOptions(open: true), definitionDisallowsShadow: true) else { return XCTFail() }
        guard case .ok(let r) = sh.attachShadow(host: el("span"), options: JustShadowOptions(open: true, delegatesFocus: true, clonable: true, serializable: true)) else { return XCTFail() }
        XCTAssertTrue(JustShadow.delegatesFocus(r)); XCTAssertTrue(JustShadow.isClonable(r)); XCTAssertTrue(JustShadow.isSerializable(r))
        done()
    }

    func testDeclarativeReuse() {
        let h = el("div")
        guard case .ok(let r) = sh.attachShadow(host: h, options: JustShadowOptions(open: true, declarative: true)) else { return XCTFail() }
        _ = el("p", in: r)
        XCTAssertTrue(JustShadow.isDeclarative(r))
        guard case .notSupported = sh.attachShadow(host: h, options: JustShadowOptions(open: false)) else { return XCTFail() }
        guard case .ok(let r2) = sh.attachShadow(host: h, options: JustShadowOptions(open: true)) else { return XCTFail() }
        XCTAssertEqual(r2, r); XCTAssertFalse(r.hasChildren); XCTAssertFalse(JustShadow.isDeclarative(r))
        guard case .notSupported = sh.attachShadow(host: h, options: JustShadowOptions(open: true)) else { return XCTFail() }
        done()
    }

    func testCustomElementNames() {
        for n in ["a-b", "x-y.z", "a-1", "a-_"] { XCTAssertTrue(JustShadow.isValidCustomElementName(n), n) }
        for n in ["ab", "-a", "1-a", "a-B", "annotation-xml", "missing-glyph", "font-face", ""] { XCTAssertFalse(JustShadow.isValidCustomElementName(n), n) }
    }

    // MARK: tree facts

    func testShadowChildrenRootAndConnected() {
        let body = el("body", in: doc)
        let h = el("div", in: body)
        let r = attach(h)
        XCTAssertTrue(r.isConnected)
        let p = el("p", [("id", "in")], in: r)
        let b = el("b", in: p)
        XCTAssertEqual(b.root, r)
        XCTAssertEqual(JustShadow.rootNode(b, composed: true), doc)
        XCTAssertEqual(JustShadow.rootNode(b, composed: false), r)
        XCTAssertTrue(b.isConnected)
        XCTAssertFalse(b.isDescendant(of: doc)); XCTAssertTrue(b.isDescendant(of: r)); XCTAssertFalse(b.isDescendant(of: h))
        XCTAssertEqual(arena.getElementById(root: r, atom: arena.atom("in")), p)
        XCTAssertNil(arena.getElementById(root: doc, atom: arena.atom("in")))
        XCTAssertEqual(h.childCount, 0)
        XCTAssertTrue(JustShadow.isShadowIncludingInclusiveAncestor(doc, of: b))
        XCTAssertTrue(JustShadow.isShadowIncludingInclusiveAncestor(h, of: b))
        XCTAssertFalse(JustShadow.isShadowIncludingInclusiveAncestor(b, of: h))
        arena.remove(h)
        XCTAssertFalse(b.isConnected)
        done()
    }

    func testShadowIncludingCycleCheck() {
        let h = el("div"); let r = attach(h)
        XCTAssertTrue(JustShadow.wouldCreateShadowCycle(inserting: h, under: r))
        let inner = el("i", in: r)
        XCTAssertTrue(JustShadow.wouldCreateShadowCycle(inserting: h, under: inner))
        XCTAssertFalse(JustShadow.wouldCreateShadowCycle(inserting: inner, under: h))
        done()
    }

    func testShadowIncludingOrder() {
        let w = el("div")
        let xa = el("x-a", in: w); _ = el("x-b", in: xa)
        let sr = attach(xa)
        _ = el("x-s", in: sr)
        let after = el("em", in: w)
        var order: [String] = []
        var n: JustNodeRef? = w
        while let x = n {
            if x.isElement { order.append(arena.sink.name(of: x.tag)!) }
            n = JustShadow.nextShadowIncluding(x, root: w)
        }
        XCTAssertEqual(order, ["div", "x-a", "x-s", "x-b", "em"])
        _ = after
        done()
    }

    // MARK: slot assignment

    func testNamedAssignment() {
        let h = el("div")
        let sa = el("span", [("slot", "a")], in: h)
        let t = text("t", in: h)
        let b = el("b", in: h)
        let zz = el("i", [("slot", "zz")], in: h)
        let r = attach(h)
        let s1 = el("slot", [("name", "a")], in: r)
        let sd = el("slot", in: r)
        let s2 = el("slot", [("name", "a")], in: r)
        XCTAssertEqual(sh.assignedNodes(s1), [sa])
        XCTAssertEqual(sh.assignedNodes(sd), [t, b])
        XCTAssertEqual(sh.assignedElements(sd), [b])
        XCTAssertEqual(sh.assignedNodes(s2), [])
        XCTAssertEqual(sh.findSlot(sa, openOnly: true), s1)
        XCTAssertNil(sh.findSlot(zz))
        XCTAssertEqual(sh.findSlot(t), sd)
        done()
    }

    func testClosedRootAssignedSlot() {
        let h = el("div"); let c = el("p", in: h)
        let r = attach(h, open: false)
        let s = el("slot", in: r)
        XCTAssertNil(sh.findSlot(c, openOnly: true))
        XCTAssertEqual(sh.findSlot(c), s)
        XCTAssertEqual(sh.assignedNodes(s), [c])
        done()
    }

    func testAssignmentFollowsMutations() {
        let h = el("div"); let sp = el("span", in: h)
        let r = attach(h)
        let sn = el("slot", [("name", "n")], in: r), sd = el("slot", in: r)
        XCTAssertEqual(sh.assignedNodes(sd), [sp]); XCTAssertEqual(sh.assignedNodes(sn), [])
        set(sp, "slot", "n")
        XCTAssertEqual(sh.assignedNodes(sn), [sp]); XCTAssertEqual(sh.assignedNodes(sd), [])
        set(sn, "name", "m")
        XCTAssertEqual(sh.assignedNodes(sn), [])
        let em = el("em", in: h)
        XCTAssertEqual(sh.assignedNodes(sd), [em])
        arena.remove(sd)
        XCTAssertNil(sh.findSlot(em))
        done()
    }

    func testFlattened() {
        let outer = el("div")
        let inner = el("x-in", in: outer)
        let ws = el("slot", in: inner)                 // light child of inner, slot in outer's shadow later
        let ri = attach(inner)
        let innerSlot = el("slot", in: ri)
        _ = el("em", in: innerSlot)
        let ro = attach(outer)
        XCTAssertTrue(arena.insertBefore(ro, inner, ref: nil))     // moved from outer's light tree into outer's shadow tree
        let u = el("u", in: outer)
        XCTAssertEqual(sh.assignedNodes(innerSlot), [ws])
        // ws is a slot in ro's tree: its flattened slottables are outer's assigned nodes ([u])
        XCTAssertEqual(sh.assignedNodes(innerSlot, flatten: true), [u])
        let eh = el("div"); let er = attach(eh)
        let fb = el("slot", in: er); let b = el("b", in: fb)
        XCTAssertEqual(sh.assignedNodes(fb), [])
        XCTAssertEqual(sh.assignedNodes(fb, flatten: true), [b])
        // a slot outside any shadow tree
        XCTAssertEqual(sh.assignedNodes(el("slot")), [])
        done()
    }

    func testManualAssignment() {
        let h = el("div"); let p1 = el("p", in: h); let p2 = el("p", [("slot", "x")], in: h)
        let r = attach(h, manual: true)
        let s1 = el("slot", in: r), s2 = el("slot", in: r)
        XCTAssertEqual(sh.assignedNodes(s1), [])
        sh.assign(slot: s1, nodes: [p2])
        XCTAssertEqual(sh.assignedNodes(s1), [p2])
        sh.assign(slot: s2, nodes: [p2, p1])
        XCTAssertEqual(sh.assignedNodes(s1), [])
        XCTAssertEqual(sh.assignedNodes(s2), [p2, p1])
        XCTAssertEqual(sh.findSlot(p1), s2)
        // reassign clears the old set
        sh.assign(slot: s2, nodes: [p1])
        XCTAssertEqual(sh.assignedNodes(s2), [p1]); XCTAssertNil(sh.findSlot(p2))
        // a non-child is ignored; removal and reinsertion restores it
        p1.retain(); arena.remove(p1)
        XCTAssertEqual(sh.assignedNodes(s2), [])
        XCTAssertTrue(arena.appendChild(h, p1)); p1.release()
        XCTAssertEqual(sh.assignedNodes(s2), [p1])
        done()
    }

    func testManualNodeFreed() {
        let h = el("div"); let r = attach(h, manual: true); let s = el("slot", in: r)
        let p = arena.createElement(tag: arena.atom("p"), ownerDocument: doc)
        XCTAssertTrue(arena.appendChild(h, p))
        sh.assign(slot: s, nodes: [p])
        XCTAssertEqual(sh.assignedNodes(s), [p])
        arena.remove(p)          // rc 1 held by us
        p.release()              // freed
        XCTAssertEqual(sh.assignedNodes(s), [])
        sh.assign(slot: s, nodes: [])
        done()
    }

    // MARK: slotchange queue

    func testSlotchangeQueue() {
        let h = el("div")
        let r = attach(h)
        let s = el("slot", in: r)
        var q = JustSlotChangeQueue()
        sh.assignSlottablesForTree(root: r, &q); XCTAssertTrue(q.isEmpty)
        let b = el("b", in: h)
        sh.afterChildListChange(parent: h, &q)
        XCTAssertEqual(q.take(in: arena), [s])
        sh.afterChildListChange(parent: h, &q); XCTAssertTrue(q.isEmpty)       // no diff
        set(b, "slot", "other"); sh.afterAttributeChange(element: b, name: arena.atom("slot"), &q)
        XCTAssertEqual(q.take(in: arena), [s])
        // fallback content change signals an empty slot
        _ = el("i", in: s); sh.afterChildListChange(parent: s, &q)
        XCTAssertEqual(q.take(in: arena), [s])
        // a slot name change that picks up nodes
        set(b, "slot", "n")
        let n = el("slot", [("name", "zzz")], in: r)
        sh.afterChildListChange(parent: r, &q); XCTAssertTrue(q.isEmpty)
        set(n, "name", "n"); sh.afterAttributeChange(element: n, name: arena.atom("name"), &q)
        XCTAssertEqual(q.take(in: arena), [n])
        done()
    }

    // MARK: flat tree

    func testFlatTree() {
        let body = el("body", in: doc)
        let h = el("div", in: body)
        let a = el("span", [("slot", "a")], in: h)
        let lost = el("i", [("slot", "none")], in: h)
        let t = text("hi", in: h)
        let r = attach(h)
        let wrap = el("section", in: r)
        let sa = el("slot", [("name", "a")], in: wrap)
        let fbk = el("u", in: sa)
        let sd = el("slot", in: wrap)
        let empty = el("slot", [("name", "e")], in: wrap)
        let fb2 = el("em", in: empty)
        func kids(_ n: JustNodeRef) -> [JustNodeRef] {
            var it = sh.flatTreeChildren(of: n); var o: [JustNodeRef] = []
            while let x = it.next() { o.append(x) }
            return o
        }
        XCTAssertEqual(kids(h), [wrap])
        XCTAssertEqual(kids(wrap), [sa, sd, empty])
        XCTAssertEqual(kids(sa), [a])
        XCTAssertEqual(kids(sd), [t])
        XCTAssertEqual(kids(empty), [fb2])
        XCTAssertEqual(kids(body), [h])
        XCTAssertEqual(sh.flatTreeParent(of: wrap), h)
        XCTAssertEqual(sh.flatTreeParent(of: a), sa)
        XCTAssertEqual(sh.flatTreeParent(of: t), sd)
        XCTAssertNil(sh.flatTreeParent(of: lost))
        XCTAssertTrue(sh.isUnslottedLightChild(lost)); XCTAssertFalse(sh.isUnslottedLightChild(a))
        XCTAssertNil(sh.flatTreeParent(of: r))
        XCTAssertEqual(sh.flatTreeParent(of: fbk), sa)
        XCTAssertEqual(sh.flatTreeParent(of: h), body)
        done()
    }

    // MARK: retargeting / event path

    func testRetargetAndEventPath() {
        let body = el("body", in: doc)
        let h = el("div", in: body)
        let r = attach(h)
        let btn = el("button", in: r)
        XCTAssertEqual(JustShadow.retarget(btn, against: body), h)
        XCTAssertEqual(JustShadow.retarget(btn, against: btn), btn)
        XCTAssertEqual(JustShadow.retarget(btn, against: r), btn)
        XCTAssertEqual(JustShadow.retarget(h, against: btn), h)
        XCTAssertEqual(JustShadow.retarget(btn, against: nil), h)
        // nested: host in the shadow tree of another host
        let outer = el("div", in: body); let ro = attach(outer)
        let innerHost = el("x-i", in: ro); let ri = attach(innerHost)
        let leaf = el("b", in: ri)
        XCTAssertEqual(JustShadow.retarget(leaf, against: outer), outer)
        XCTAssertEqual(JustShadow.retarget(leaf, against: ro), innerHost)
        XCTAssertEqual(sh.eventPath(from: btn, composed: true), [btn, r, h, body, doc])
        XCTAssertEqual(sh.eventPath(from: btn, composed: false), [btn, r])
        // slotted target: path goes through the slot
        let slot = el("slot", in: r); let light = el("p", in: h)
        XCTAssertEqual(sh.eventPath(from: light, composed: true), [light, slot, r, h, body, doc])
        done()
    }

    func testManyChildrenLookupScales() {
        let h = el("div")
        let r = attach(h)
        var slots: [JustNodeRef] = []
        for i in 0..<20 { slots.append(el("slot", [("name", "s\(i)")], in: r)) }
        var kids: [JustNodeRef] = []
        for i in 0..<5000 { kids.append(el("p", [("slot", "s\(i % 20)")], in: h)) }
        for (i, k) in kids.enumerated() { XCTAssertEqual(sh.findSlot(k), slots[i % 20]) }
        XCTAssertEqual(sh.assignedNodes(slots[3]).count, 250)
        var cnt = 0
        var it = sh.flatTreeChildren(of: slots[7]); while it.next() != nil { cnt += 1 }
        XCTAssertEqual(cnt, 250)
        done()
    }
}
