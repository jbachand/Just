// MutationTests (DOM-06): mutation algorithms, DOMException names, MutationObserver records.
// Ports the algorithm parts of JeffJS DOMNodeInterfaceConformance and DOMCharacterDataConformance
// (the JS-conversion parts, e.g. unsigned long wrapping of -1, belong to the bindings) and adds the
// WHATWG DOM §4.2.3 / §4.3 sequences (record order, oldValue, transient observers, replace/replaceAll).

import XCTest
@testable import Just

final class MutationTests: XCTestCase {
    let sink = JustSimpleAtomSink()
    var arena: JustArena!
    var m: JustMutator!
    var doc: JustNodeRef!

    override func setUp() {
        arena = JustArena.create(sink: sink)
        m = JustMutator(arena: arena)
        m.hub.installWillFree()
        doc = arena.createDocument()
    }
    override func tearDown() {
        m = nil
        doc.release()
    }

    // MARK: helpers

    func el(_ tag: String) -> JustNodeRef { arena.createElement(tag: arena.atom(tag), ownerDocument: doc) }
    func text(_ s: String) -> JustNodeRef { arena.createText(s, ownerDocument: doc) }
    func comment(_ s: String) -> JustNodeRef { arena.createComment(s, ownerDocument: doc) }
    func frag() -> JustNodeRef { arena.createFragment(ownerDocument: doc) }
    func doctype() -> JustNodeRef {
        let a = arena.string("html"), b = arena.string(""), c = arena.string("")
        defer { a.release(); b.release(); c.release() }
        return arena.createDoctype(name: a, publicId: b, systemId: c, ownerDocument: doc)
    }
    func kids(_ n: JustNodeRef) -> [JustNodeRef] {
        var o: [JustNodeRef] = []; var c = n.firstChild
        while let x = c { o.append(x); c = x.nextSibling }; return o
    }
    func name(_ n: JustNodeRef?) -> String {
        guard let n else { return "null" }
        if n.isElement { return sink.name(of: n.tag) ?? "?" }
        if n.isText { return "#t(\(n.data!.toString()))" }
        if n.isComment { return "#c(\(n.data!.toString()))" }
        return "#node\(n.type)"
    }
    func names(_ ns: [JustNodeRef]) -> String { ns.map(name).joined(separator: ",") }
    func tree(_ n: JustNodeRef) -> String { names(kids(n)) }
    func err(_ body: () throws -> Void) -> String {
        do { try body(); return "none" } catch let e as JustDOMException { return e.name } catch { return "other" }
    }
    /// Observer that collects records for takeRecords-style checks.
    func observe(_ t: JustNodeRef, _ f: (inout JustMutationObserverInit) -> Void) -> JustMutationObserver {
        let mo = m.hub.makeObserver { _, _ in }
        var i = JustMutationObserverInit(); f(&i)
        try! mo.observe(t, i)
        return mo
    }
    func rec(_ r: JustMutationRecord) -> String {
        switch r.type {
        case .childList:
            return "cl[\(r.target.isFragment ? "frag" : name(r.target))] +\(names(r.addedNodes)) -\(names(r.removedNodes)) p=\(name(r.previousSibling)) n=\(name(r.nextSibling))"
        case .attributes:
            return "attr[\(name(r.target))] \(sink.name(of: r.attributeName)!) old=\(r.oldValueString ?? "null")"
        case .characterData:
            return "cd[\(name(r.target))] old=\(r.oldValueString ?? "null")"
        }
    }
    func recs(_ mo: JustMutationObserver) -> [String] { mo.takeRecords().map(rec) }

    // MARK: validity and exception names

    func testPreInsertValidityNames() {
        let d = el("div"), s = el("span"), t = text("x")
        try! m.preInsert(s, into: d, before: nil)
        XCTAssertEqual(err { try m.preInsert(d, into: s, before: nil) }, "HierarchyRequestError")      // ancestor
        XCTAssertEqual(err { try m.preInsert(d, into: d, before: nil) }, "HierarchyRequestError")      // itself
        XCTAssertEqual(err { try m.preInsert(t, into: t, before: nil) }, "HierarchyRequestError")      // parent is Text
        XCTAssertEqual(err { try m.preInsert(el("b"), into: d, before: t) }, "NotFoundError")          // ref not a child
        XCTAssertEqual(err { try m.preInsert(doc, into: d, before: nil) }, "HierarchyRequestError")    // Document node
        XCTAssertEqual(err { try m.preInsert(doctype(), into: d, before: nil) }, "HierarchyRequestError")
        XCTAssertEqual(err { try m.preInsert(t, into: doc, before: nil) }, "HierarchyRequestError")    // Text in Document
        XCTAssertEqual(err { try m.removeChild(t, from: d) }, "NotFoundError")
        XCTAssertEqual(err { try m.replaceChild(t, with: el("i"), in: d) }, "NotFoundError")
        let sr = arena.createShadowRoot(ownerDocument: doc)
        XCTAssertEqual(err { try m.preInsert(sr, into: d, before: nil) }, "HierarchyRequestError")
        XCTAssertEqual(err { try m.adoptNode(doc, into: doc) }, "NotSupportedError")
        XCTAssertEqual(err { try m.adoptNode(sr, into: doc) }, "HierarchyRequestError")
        // the tree is unchanged by every failure
        XCTAssertEqual(tree(d), "span")
    }

    func testShadowIncludingAncestorRejected() {
        let host = el("div"), inner = el("p"), sr = arena.createShadowRoot(ownerDocument: doc)
        arena.setShadowRoot(host: host, root: sr)
        try! m.preInsert(inner, into: sr, before: nil)
        // host is a host-including ancestor of `inner`
        XCTAssertEqual(err { try m.preInsert(host, into: inner, before: nil) }, "HierarchyRequestError")
        XCTAssertEqual(err { try m.preInsert(host, into: sr, before: nil) }, "HierarchyRequestError")
    }

    func testDocumentChildRules() {
        let html = el("html"), html2 = el("html"), dt = doctype(), dt2 = doctype()
        try! m.preInsert(html, into: doc, before: nil)
        XCTAssertEqual(err { try m.preInsert(html2, into: doc, before: nil) }, "HierarchyRequestError")  // second element
        XCTAssertEqual(err { try m.preInsert(dt, into: doc, before: nil) }, "HierarchyRequestError")     // doctype after element
        XCTAssertEqual(err { try m.preInsert(dt, into: doc, before: html) }, "none")                     // doctype before it
        XCTAssertEqual(err { try m.preInsert(dt2, into: doc, before: html) }, "HierarchyRequestError")   // second doctype
        XCTAssertEqual(tree(doc), "#node10,html")
        // element before a doctype
        let d = el("div")
        XCTAssertEqual(err { try m.preInsert(d, into: doc, before: dt) }, "HierarchyRequestError")
        // replace: swapping the element for another is fine, a second one is not
        XCTAssertEqual(err { try m.replaceChild(html, with: html2, in: doc) }, "none")
        XCTAssertEqual(tree(doc), "#node10,html")
        XCTAssertEqual(err { try m.replaceChild(dt, with: el("x"), in: doc) }, "HierarchyRequestError")  // would be 2 elements
        // fragments: two elements or a text are refused
        let f = frag(); try! m.append([.node(el("a")), .node(el("b"))], to: f)
        XCTAssertEqual(err { try m.preInsert(f, into: arena.createDocument(), before: nil) }, "HierarchyRequestError")
        let g = frag(); try! m.append([.node(text("t"))], to: g)
        XCTAssertEqual(err { try m.preInsert(g, into: arena.createDocument(), before: nil) }, "HierarchyRequestError")
    }

    // MARK: tree algorithms and records

    func testAppendMovesAndRecordsBothSides() {
        let a = el("a"), b = el("b"), x = el("x")
        try! m.preInsert(x, into: a, before: nil)
        let mo = observe(a) { $0.childList = true }, mo2 = observe(b) { $0.childList = true }
        try! m.preInsert(x, into: b, before: nil)
        XCTAssertEqual(recs(mo), ["cl[a] + -x p=null n=null"])
        XCTAssertEqual(recs(mo2), ["cl[b] +x - p=null n=null"])
        XCTAssertEqual(x.parent, b)
    }

    func testInsertBeforeSiblingsAndReferenceIsNode() {
        let p = el("p"), a = el("a"), b = el("b"), c = el("c")
        for n in [a, b, c] { try! m.preInsert(n, into: p, before: nil) }
        let mo = observe(p) { $0.childList = true }
        try! m.preInsert(c, into: p, before: a)
        XCTAssertEqual(tree(p), "c,a,b")
        XCTAssertEqual(recs(mo), ["cl[p] + -c p=b n=null", "cl[p] +c - p=null n=a"])
        // reference child == node: inserts before its next sibling (a no-op move that still records)
        try! m.preInsert(c, into: p, before: c)
        XCTAssertEqual(tree(p), "c,a,b")
    }

    func testFragmentInsertion() {
        let p = el("p"), a = el("a"), z = el("z"), f = frag()
        try! m.preInsert(a, into: p, before: nil)
        try! m.append([.node(el("x")), .node(el("y"))], to: f)
        try! m.preInsert(z, into: p, before: nil)
        let moP = observe(p) { $0.childList = true }, moF = observe(f) { $0.childList = true }
        try! m.preInsert(f, into: p, before: z)
        XCTAssertEqual(tree(p), "a,x,y,z")
        XCTAssertEqual(f.childCount, 0)
        XCTAssertEqual(recs(moF), ["cl[frag] + -x,y p=null n=null"])
        XCTAssertEqual(recs(moP), ["cl[p] +x,y - p=a n=z"])
        // empty fragment: nothing
        try! m.preInsert(f, into: p, before: nil)
        XCTAssertTrue(moP.takeRecords().isEmpty)
    }

    func testReplaceChildRecord() {
        let p = el("p"), a = el("a"), b = el("b"), c = el("c"), n = el("n")
        for x in [a, b, c] { try! m.preInsert(x, into: p, before: nil) }
        let mo = observe(p) { $0.childList = true }
        XCTAssertEqual(try! m.replaceChild(b, with: n, in: p), b)
        XCTAssertEqual(tree(p), "a,n,c")
        XCTAssertEqual(recs(mo), ["cl[p] +n -b p=a n=c"])
        // replacing with a fragment
        let f = frag(); try! m.append([.node(el("x")), .node(el("y"))], to: f)
        try! m.replaceChild(n, with: f, in: p)
        XCTAssertEqual(tree(p), "a,x,y,c")
        XCTAssertEqual(recs(mo), ["cl[p] +x,y -n p=a n=c"])
        // replacing with the next sibling of the child
        try! m.replaceChild(a, with: kids(p)[1], in: p)
        XCTAssertEqual(tree(p), "x,y,c")
        // the node is first adopted out of the parent (child `a` is already gone), then the replace record
        XCTAssertEqual(recs(mo), ["cl[p] + -x p=null n=y", "cl[p] +x -a p=null n=y"])
    }

    func testReplaceAllOneRecord() {
        let p = el("p"), a = el("a"), b = el("b")
        try! m.append([.node(a), .node(b)], to: p)
        let mo = observe(p) { $0.childList = true }
        m.setTextContent(p, "hi")
        XCTAssertEqual(tree(p), "#t(hi)")
        XCTAssertEqual(recs(mo), ["cl[p] +#t(hi) -a,b p=null n=null"])
        m.setTextContent(p, "")
        XCTAssertEqual(recs(mo), ["cl[p] + -#t(hi) p=null n=null"])
        m.setTextContent(p, "")                     // nothing to remove or add: no record
        XCTAssertTrue(mo.takeRecords().isEmpty)
        let f = frag(); try! m.append([.node(el("q")), .node(el("r"))], to: f)
        try! m.replaceChildren([.node(f)], of: p)
        XCTAssertEqual(tree(p), "q,r")
    }

    func testRemoveRecordSiblingsAndOwnership() {
        let p = el("p"), a = el("a"), b = el("b"), c = el("c")
        for x in [a, b, c] { try! m.preInsert(x, into: p, before: nil) }
        let mo = observe(p) { $0.childList = true }
        b.retain()
        try! m.removeChild(b, from: p)
        XCTAssertEqual(recs(mo), ["cl[p] + -b p=a n=c"])
        XCTAssertEqual(b.refCount, 2)   // creator + our retain (the tree edge is gone, the record was dropped)
        b.release()
    }

    func testTransientObserversSeeRemovedSubtree() {
        let p = el("p"), a = el("a"), inner = el("i")
        try! m.preInsert(a, into: p, before: nil)
        try! m.preInsert(inner, into: a, before: nil)
        let mo = observe(p) { $0.childList = true; $0.subtree = true }
        a.retain()
        m.remove(a)
        XCTAssertEqual(recs(mo), ["cl[p] + -a p=null n=null"])
        // a mutation inside the detached subtree still reaches the observer (transient registration)
        try! m.preInsert(el("j"), into: inner, before: nil)
        XCTAssertEqual(recs(mo), ["cl[i] +j - p=null n=null"])
        XCTAssertEqual(m.hub.registrations(on: a).count, 1)
        XCTAssertNotEqual(m.hub.registrations(on: a)[0].transientSource, 0)
        // delivery drops transient registrations
        var delivered = 0
        let mo2 = m.hub.makeObserver { _, r in delivered += r.count }
        try! mo2.observe(p, { var i = JustMutationObserverInit(); i.childList = true; i.subtree = true; return i }())
        m.hub.scheduleDelivery = {}
        let b = el("b"); try! m.preInsert(b, into: p, before: nil); m.remove(b)
        XCTAssertEqual(m.hub.registrations(on: b).count, 2)    // one per subtree observer
        m.hub.notify()
        XCTAssertEqual(delivered, 2)
        XCTAssertEqual(m.hub.registrations(on: b).count, 0)
        // subtree without a transient: a node removed from a non-subtree observer is not tracked
        a.release()
    }

    func testNoTransientWithoutSubtree() {
        let p = el("p"), a = el("a")
        try! m.preInsert(a, into: p, before: nil)
        _ = observe(p) { $0.childList = true }
        m.remove(a)
        XCTAssertEqual(m.hub.registrations(on: a).count, 0)
    }

    // MARK: observer options and attribute records

    func testObserveOptionValidation() {
        let p = el("p")
        let mo = m.hub.makeObserver { _, _ in }
        func tryObs(_ f: (inout JustMutationObserverInit) -> Void) -> String {
            var i = JustMutationObserverInit(); f(&i)
            do { try mo.observe(p, i); return "ok" } catch let e as JustDOMException { return e.isTypeError ? "TypeError" : e.name } catch { return "?" }
        }
        XCTAssertEqual(tryObs { _ in }, "TypeError")
        XCTAssertEqual(tryObs { $0.attributeOldValue = true; $0.attributes = false }, "TypeError")
        XCTAssertEqual(tryObs { $0.attributeFilter = ["a"]; $0.attributes = false }, "TypeError")
        XCTAssertEqual(tryObs { $0.characterDataOldValue = true; $0.characterData = false }, "TypeError")
        XCTAssertEqual(tryObs { $0.attributeOldValue = true }, "ok")                // implies attributes
        XCTAssertEqual(tryObs { $0.characterDataOldValue = true }, "ok")            // implies characterData
        XCTAssertEqual(tryObs { $0.attributeFilter = ["x"] }, "ok")
    }

    func testAttributeRecordsOldValueFilterAndSubtree() {
        let p = el("p"), c = el("c")
        try! m.preInsert(c, into: p, before: nil)
        let all = observe(p) { $0.attributes = true; $0.attributeOldValue = true; $0.subtree = true }
        let shallow = observe(p) { $0.attributes = true }
        let filtered = observe(p) { $0.attributeFilter = ["keep"]; $0.subtree = true }
        m.setAttribute(c, name: "Keep", value: "1")        // HTML elements lowercase the name
        m.setAttribute(c, name: "keep", value: "2")
        m.setAttribute(c, name: "other", value: "3")
        m.removeAttribute(c, name: "keep")
        m.removeAttribute(c, name: "missing")              // no record
        XCTAssertEqual(recs(all), ["attr[c] keep old=null", "attr[c] keep old=1", "attr[c] other old=null", "attr[c] keep old=2"])
        XCTAssertTrue(shallow.takeRecords().isEmpty)      // not subtree
        XCTAssertEqual(recs(filtered), ["attr[c] keep old=null", "attr[c] keep old=null", "attr[c] keep old=null"])
        m.setAttribute(p, name: "x", value: "v")
        XCTAssertEqual(recs(shallow), ["attr[p] x old=null"])
    }

    func testForeignElementKeepsAttributeCase() {
        let svg = arena.createElement(tag: arena.atom("svg"), ns: JustNS.svg, ownerDocument: doc)
        m.setAttribute(svg, name: "viewBox", value: "0 0 1 1")
        XCTAssertTrue(svg.hasAttribute(arena.atom("viewBox")))
        XCTAssertFalse(svg.hasAttribute(arena.atom("viewbox")))
    }

    func testDisconnectAndTakeRecordsAndReobserve() {
        let p = el("p")
        let mo = observe(p) { $0.attributes = true }
        m.setAttribute(p, name: "a", value: "1")
        XCTAssertEqual(mo.takeRecords().count, 1)
        XCTAssertTrue(mo.takeRecords().isEmpty)
        m.setAttribute(p, name: "a", value: "2")
        mo.disconnect()
        XCTAssertTrue(mo.takeRecords().isEmpty)             // disconnect empties the queue
        m.setAttribute(p, name: "a", value: "3")
        XCTAssertTrue(mo.takeRecords().isEmpty)
        // re-observing the same node replaces the options instead of adding a registration
        try! mo.observe(p, { var i = JustMutationObserverInit(); i.attributes = true; return i }())
        try! mo.observe(p, { var i = JustMutationObserverInit(); i.childList = true; return i }())
        XCTAssertEqual(m.hub.registrations(on: p).count, 1)
        m.setAttribute(p, name: "a", value: "4")
        XCTAssertTrue(mo.takeRecords().isEmpty)
    }

    func testDeliveryOrderAndMicrotaskScheduling() {
        let p = el("p")
        var log: [String] = []
        var scheduled = 0
        m.hub.scheduleDelivery = { scheduled += 1 }
        let first = m.hub.makeObserver { _, r in log.append("first:\(r.count)") }
        let second = m.hub.makeObserver { _, r in log.append("second:\(r.count)") }
        var i = JustMutationObserverInit(); i.attributes = true
        try! second.observe(p, i); try! first.observe(p, i)      // registration order differs from creation order
        m.setAttribute(p, name: "a", value: "1")
        m.setAttribute(p, name: "b", value: "1")
        XCTAssertEqual(scheduled, 1)
        m.hub.notify()
        XCTAssertEqual(log, ["first:2", "second:2"])             // creation order
        m.setAttribute(p, name: "c", value: "1")
        XCTAssertEqual(scheduled, 2)
        // a record queued from a callback schedules another delivery
        var fired = false
        let third = m.hub.makeObserver { _, _ in if !fired { fired = true; self.m.setAttribute(p, name: "d", value: "1") } }
        try! third.observe(p, i)
        m.setAttribute(p, name: "z", value: "1")             // delivery already queued: no second schedule
        XCTAssertEqual(scheduled, 2)
        m.hub.notify()
        XCTAssertEqual(scheduled, 3)
    }

    func testRecordsKeepRemovedNodesAlive() {
        let p = el("p"), a = el("a")
        try! m.preInsert(a, into: p, before: nil)
        a.release()                                     // the tree is the only holder
        let mo = observe(p) { $0.childList = true }
        m.remove(kids(p)[0])
        let r = mo.takeRecords()
        XCTAssertEqual(name(r[0].removedNodes[0]), "a")  // still valid: the record holds +1
    }

    func testObserverRegistrationsDropWhenNodeFreed() {
        let p = el("p")
        let mo = observe(p) { $0.attributes = true }
        XCTAssertEqual(mo.observedNodeCount, 1)
        XCTAssertTrue(m.hub.hasRegistrations)
        p.release()
        XCTAssertEqual(mo.observedNodeCount, 0)
        XCTAssertFalse(m.hub.hasRegistrations)
    }

    // MARK: adopt

    func testAdoptMovesSubtreeIncludingShadowAndTemplate() {
        let d2 = arena.createDocument()
        let host = el("div"), sr = arena.createShadowRoot(ownerDocument: doc), inner = el("b"), tpl = el("template"), content = frag()
        try! m.preInsert(inner, into: sr, before: nil)
        arena.setShadowRoot(host: host, root: sr)
        arena.setTemplateContent(host: tpl, fragment: content)
        let child = el("c"); try! m.preInsert(child, into: host, before: nil)
        try! m.preInsert(tpl, into: host, before: nil)
        content.release()
        let mo = observe(host) { $0.childList = true }
        try! m.adoptNode(host, into: d2)
        XCTAssertEqual(host.ownerDocument, d2)
        XCTAssertEqual(child.ownerDocument, d2)
        XCTAssertEqual(inner.ownerDocument, d2)
        XCTAssertNotEqual(tpl.templateContent!.ownerDocument, d2)             // inert template document
        XCTAssertEqual(tpl.templateContent!.ownerDocument, m.inertDocument(for: d2))
        XCTAssertTrue(mo.takeRecords().isEmpty)
        // inserting into another document's tree adopts too
        let host2 = el("section")
        try! m.preInsert(host2, into: d2, before: nil)
        let n = el("n")
        try! m.preInsert(n, into: host2, before: nil)
        XCTAssertEqual(n.ownerDocument, d2)
        XCTAssertTrue(n.isConnected)
        d2.release()
    }

    func testAdoptRemovesFromParentWithRecord() {
        let p = el("p"), a = el("a"), d2 = arena.createDocument()
        try! m.preInsert(a, into: p, before: nil)
        let mo = observe(p) { $0.childList = true }
        try! m.adoptNode(a, into: d2)
        XCTAssertEqual(recs(mo), ["cl[p] + -a p=null n=null"])
        XCTAssertNil(a.parent)
        d2.release()
    }

    // MARK: hooks

    func testHooksFire() {
        var log: [String] = []
        m.hooks.willRemove = { n, p in log.append("willRemove \(self.name(n))<\(self.name(p))") }
        m.hooks.didRemove = { n, _ in log.append("didRemove \(self.name(n))") }
        m.hooks.willInsert = { p, b, c in log.append("willInsert \(self.name(p)) \(self.name(b)) \(c)") }
        m.hooks.didInsert = { n, _ in log.append("didInsert \(self.name(n))") }
        m.hooks.childrenChanged = { p in log.append("changed \(self.name(p))") }
        let p = el("p"), a = el("a"), b = el("b")
        try! m.preInsert(a, into: p, before: nil)
        try! m.preInsert(b, into: p, before: a)
        m.remove(a)
        XCTAssertEqual(log, ["willInsert p null 1", "changed p", "didInsert a",
                             "willInsert p a 1", "changed p", "didInsert b",
                             "willRemove a<p", "changed p", "didRemove a"])
    }

    // MARK: ChildNode / ParentNode mixins

    func testBeforeAfterReplaceWithPrependAppend() {
        let p = el("p"), a = el("a"), b = el("b"), c = el("c")
        try! m.append([.node(a), .node(b)], to: p)
        try! m.before([.string("t"), .node(c)], b)
        XCTAssertEqual(tree(p), "a,#t(t),c,b")
        let mo = observe(p) { $0.childList = true }
        try! m.after([.node(a), .string("u")], a)          // viable next sibling skips `a` itself
        XCTAssertEqual(tree(p), "a,#t(u),#t(t),c,b")
        _ = mo.takeRecords()
        try! m.replaceWith([.node(el("x")), .node(el("y"))], c)
        XCTAssertEqual(tree(p), "a,#t(u),#t(t),x,y,b")
        XCTAssertEqual(recs(mo), ["cl[p] +x,y -c p=#t(t) n=b"])
        try! m.prepend([.string("s")], to: p)
        XCTAssertEqual(name(p.firstChild), "#t(s)")
        try! m.append([.string("e")], to: p)
        XCTAssertEqual(name(p.lastChild), "#t(e)")
        // detached node: before/after/replaceWith do nothing
        try! m.before([.string("z")], el("lone"))
        XCTAssertEqual(err { try m.append([.node(p)], to: kids(p)[2]) }, "HierarchyRequestError")
    }

    // MARK: DOMNodeInterfaceConformance (algorithm parts)

    func testHasChildNodesAndRootNode() {
        let d = el("div"), s = el("span"), t = text("x"), f = frag(), c = el("i")
        XCTAssertFalse(d.hasChildren)
        try! m.preInsert(t, into: d, before: nil)
        XCTAssertTrue(d.hasChildren); XCTAssertFalse(t.hasChildren); XCTAssertFalse(f.hasChildren)
        try! m.preInsert(s, into: d, before: nil)
        try! m.preInsert(c, into: f, before: nil)
        XCTAssertEqual(t.root, d); XCTAssertEqual(d.root, d); XCTAssertEqual(c.root, f)
        let html = el("html")
        try! m.preInsert(html, into: doc, before: nil)
        XCTAssertEqual(html.root, doc); XCTAssertTrue(html.isConnected)
    }

    func testNormalizeMergesAndRemovesEmpty() {
        let n = el("div")
        for s in ["", "a", "", "b"] { try! m.preInsert(text(s), into: n, before: nil) }
        let sp = el("span")
        try! m.append([.node(text("c")), .node(text("d"))], to: sp)
        try! m.preInsert(sp, into: n, before: nil)
        try! m.append([.node(text("e")), .node(text(""))], to: n)
        let first = kids(n)[1]
        m.normalize(n)
        XCTAssertEqual(kids(n).count, 3)
        XCTAssertEqual(n.firstChild, first)
        XCTAssertEqual(first.data!.toString(), "ab")
        XCTAssertEqual(sp.childCount, 1)
        XCTAssertEqual(sp.firstChild!.data!.toString(), "cd")
        XCTAssertEqual(n.lastChild!.data!.toString(), "e")
    }

    func testNormalizeRecordOrderMatchesWebKit() {
        let n = el("div")
        for s in ["", "a", "", "b"] { try! m.preInsert(text(s), into: n, before: nil) }
        let sp = el("span")
        try! m.append([.node(text("c")), .node(text("d"))], to: sp)
        try! m.preInsert(sp, into: n, before: nil)
        let mo = observe(n) { $0.childList = true; $0.characterData = true; $0.characterDataOldValue = true; $0.subtree = true }
        m.normalize(n)
        let out = mo.takeRecords().map { r -> String in
            r.type == .characterData ? "cd:\(r.oldValueString!)" : "cl:\(r.removedNodes.count)\(r.target == n ? "n" : "s")"
        }
        XCTAssertEqual(out.joined(separator: " "), "cl:1n cl:1n cd:a cl:1n cd:c cl:1s")
    }

    func testNormalizeNothingToDo() {
        let n = el("div")
        try! m.append([.node(text("a")), .node(el("b")), .node(text("c"))], to: n)
        let mo = observe(n) { $0.childList = true; $0.characterData = true; $0.subtree = true }
        m.normalize(n)
        XCTAssertTrue(mo.takeRecords().isEmpty)
        XCTAssertEqual(n.childCount, 3)
    }

    // MARK: DOMCharacterDataConformance (algorithm parts)

    func testDataAndLengthCountUTF16() {
        let t = text("ab\u{1F600}"), c = comment("xyz")
        XCTAssertEqual(t.data!.count, 4)
        XCTAssertEqual(t.data!.toString(), "ab\u{1F600}")
        XCTAssertEqual(c.data!.count, 3)
        XCTAssertNil(el("div").data)
    }

    func testSubstringDataClampsAndThrows() {
        let t = text("hello")
        func sub(_ o: Int, _ c: Int) -> String { let s = try! m.substringData(t, offset: o, count: c); defer { s.release() }; return s.toString() }
        XCTAssertEqual(sub(1, 3), "ell"); XCTAssertEqual(sub(2, 100), "llo"); XCTAssertEqual(sub(5, 1), "")
        XCTAssertEqual(sub(0, 0), "")
        XCTAssertEqual(err { _ = try m.substringData(t, offset: 6, count: 1) }, "IndexSizeError")
    }

    func testAppendInsertDeleteReplaceData() {
        let t = text("abc")
        m.appendData(t, "de"); XCTAssertEqual(t.data!.toString(), "abcde")
        try! m.insertData(t, offset: 1, "X"); XCTAssertEqual(t.data!.toString(), "aXbcde")
        try! m.deleteData(t, offset: 2, count: 2); XCTAssertEqual(t.data!.toString(), "aXde")
        try! m.replaceData(t, offset: 0, count: 2, with: "QQQ"); XCTAssertEqual(t.data!.toString(), "QQQde")
        try! m.replaceData(t, offset: 1, count: 99, with: ""); XCTAssertEqual(t.data!.toString(), "Q")
        XCTAssertEqual(err { try m.deleteData(t, offset: 4, count: 1) }, "IndexSizeError")
        XCTAssertEqual(err { try m.insertData(t, offset: 2, "x") }, "IndexSizeError")
        XCTAssertEqual(err { try m.replaceData(t, offset: 2, count: 0, with: "x") }, "IndexSizeError")
        try! m.deleteData(t, offset: 0, count: 1); XCTAssertEqual(t.data!.toString(), "")
    }

    func testLoneSurrogatesSurviveSplitInsidePair() {
        let t = text("a\u{1F600}b")
        let n = try! m.splitText(t, offset: 2)               // between the two halves of the pair
        XCTAssertEqual(t.data!.count, 2); XCTAssertEqual(n.data!.count, 2)
        XCTAssertEqual(t.data!.unit(1), 0xD83D); XCTAssertEqual(n.data!.unit(0), 0xDE00)
        n.release()
    }

    func testCharacterDataRecordsInOrder() {
        let d = el("div"), t = text("a")
        try! m.preInsert(t, into: d, before: nil)
        let mo = observe(d) { $0.characterData = true; $0.characterDataOldValue = true; $0.subtree = true }
        m.setData(t, "b"); m.setData(t, "c"); m.setTextContent(t, "d")
        m.appendData(t, "e"); try! m.insertData(t, offset: 0, "f"); try! m.deleteData(t, offset: 0, count: 1)
        try! m.replaceData(t, offset: 0, count: 1, with: "g")
        XCTAssertEqual(mo.takeRecords().map { $0.oldValueString! }.joined(separator: " "), "a b c d de fde de")
        XCTAssertEqual(t.data!.toString(), "ge")
    }

    func testCharacterDataRecordScoping() {
        let d = el("div"), t = text("a"), c = comment("x")
        try! m.preInsert(t, into: d, before: nil); try! m.preInsert(c, into: d, before: nil)
        let m1 = observe(d) { $0.characterData = true; $0.subtree = true }
        let m2 = observe(d) { $0.characterData = true }
        let m3 = observe(t) { $0.characterData = true }
        m.setData(t, "b"); m.appendData(c, "y")
        let r1 = m1.takeRecords()
        XCTAssertEqual(r1.count, 2)
        XCTAssertNil(r1[0].oldValue)                        // oldValue only when asked
        XCTAssertEqual(r1[1].target, c)
        XCTAssertTrue(m2.takeRecords().isEmpty)
        XCTAssertEqual(m3.takeRecords().count, 1)
    }

    func testCharacterDataAndAttributeRecordsInterleave() {
        let b = el("div"); let t = text("a"); try! m.preInsert(t, into: b, before: nil)
        let mo = observe(b) { $0.attributes = true; $0.attributeOldValue = true; $0.characterData = true; $0.characterDataOldValue = true; $0.subtree = true }
        m.setAttribute(b, name: "data-a", value: "1"); m.setAttribute(b, name: "data-a", value: "2"); m.removeAttribute(b, name: "data-a")
        m.setData(t, "b"); m.setData(t, "c")
        let s = mo.takeRecords().map { ($0.type == .attributes ? "a" : "c") + ($0.oldValueString ?? "N") }.joined(separator: "_")
        XCTAssertEqual(s, "aN_a1_a2_ca_cb")
    }

    func testSplitText() {
        let d = el("div"), t = text("hello")
        try! m.preInsert(t, into: d, before: nil); try! m.preInsert(el("b"), into: d, before: nil)
        let n = try! m.splitText(t, offset: 2)
        let lone = text("xyz"), l2 = try! m.splitText(lone, offset: 3)
        XCTAssertEqual(t.data!.toString(), "he"); XCTAssertEqual(n.data!.toString(), "llo")
        XCTAssertEqual(t.nextSibling, n); XCTAssertEqual(name(n.nextSibling), "b"); XCTAssertEqual(d.childCount, 3)
        XCTAssertEqual(lone.data!.toString(), "xyz"); XCTAssertEqual(l2.data!.count, 0); XCTAssertNil(l2.parent)
        XCTAssertEqual(err { _ = try m.splitText(t, offset: 9) }, "IndexSizeError")
        XCTAssertEqual(n.ownerDocument, doc)
        n.release(); l2.release()
    }

    func testSplitTextRecordOrder() {
        let d = el("div"), t = text("hello")
        try! m.preInsert(t, into: d, before: nil)
        let mo = observe(d) { $0.childList = true; $0.characterData = true; $0.characterDataOldValue = true; $0.subtree = true }
        let n = try! m.splitText(t, offset: 3)
        XCTAssertEqual(mo.takeRecords().map { r in
            r.type == .childList ? "cl\(r.addedNodes.count)\(r.previousSibling == t ? "p" : "")" : "cd\(r.oldValueString!)"
        }.joined(separator: " "), "cdhello cl1p")
        n.release()
    }

    func testWholeText() {
        let d = el("div"), m1 = text("b")
        try! m.append([.node(text("a")), .node(m1), .node(text("c")), .node(el("i")), .node(text("z"))], to: d)
        func whole(_ n: JustNodeRef) -> String { let s = m.wholeText(of: n); defer { s.release() }; return s.toString() }
        XCTAssertEqual(whole(m1), "abc"); XCTAssertEqual(whole(d.lastChild!), "z"); XCTAssertEqual(whole(text("q")), "q")
    }

    // MARK: leak accounting

    func testNoLeaksAfterRandomSurgery() {
        let live0 = arena.liveNodes
        let root = el("root")
        var pool: [JustNodeRef] = [root]
        var s: UInt64 = 12345
        func rnd(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(n)) }
        let mo = observe(root) { $0.childList = true; $0.subtree = true; $0.attributes = true }
        for _ in 0..<2000 {
            let a = pool[rnd(pool.count)], b = pool[rnd(pool.count)]
            switch rnd(5) {
            case 0: let n = el("e"); pool.append(n); _ = try? m.preInsert(n, into: a, before: nil)
            case 1: _ = try? m.preInsert(b, into: a, before: a.firstChild)
            case 2: m.remove(b)
            case 3: let r = el("r"); pool.append(r); _ = try? m.replaceChild(b, with: r, in: a)
            default: m.setAttribute(a, name: "k", value: "v")
            }
            if rnd(7) == 0 { _ = mo.takeRecords() }
        }
        _ = mo.takeRecords(); mo.disconnect()
        for n in pool { n.release() }
        XCTAssertEqual(arena.liveNodes, live0)
    }
}
