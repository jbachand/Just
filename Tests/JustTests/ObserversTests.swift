// ObserversTests — DOM-22: ResizeObserver / IntersectionObserver (Page/Observers.swift), MediaQueryList change events
// and MediaQueryListEvent (Page/MediaQuery.swift), getComputedStyle through the host (DOM/CSSOM.swift), over fake hosts.
// The fake layout reads each element's `data-*` attributes, so page script can "resize" elements from callbacks.
// Shapes from the app's WebKitSurface.swift (iOS 26.2); texts from the app's polyfills.

import XCTest
@testable import Just

/// Layout from attributes: data-x/y/w/h = border box (viewport coords), data-pad = padding on every side,
/// data-border = border width, data-hidden = no box, data-vertical = vertical writing mode, data-clip = "x,y,w,h".
private final class AttrLayout: JustLayoutObservationHost {
    var reads = 0
    private func num(_ n: FakeNode, _ k: String) -> Double { Double(n.attrs.first { $0.localName == k }?.value ?? "") ?? 0 }
    private func has(_ n: FakeNode, _ k: String) -> Bool { n.attrs.contains { $0.localName == k } }
    func layoutBox(of element: JustHostNode) -> JustLayoutBox? {
        reads += 1
        let n = element as! FakeNode
        if has(n, "data-hidden") { return nil }
        let pad = num(n, "data-pad"), border = num(n, "data-border")
        let r = JustLayoutRect(x: num(n, "data-x"), y: num(n, "data-y"), width: num(n, "data-w"), height: num(n, "data-h"))
        let client = JustLayoutRect(x: r.x + border, y: r.y + border, width: r.width - 2 * border, height: r.height - 2 * border)
        return JustLayoutBox(borderBox: r, contentWidth: max(0, r.width - 2 * (pad + border)),
                             contentHeight: max(0, r.height - 2 * (pad + border)), paddingLeft: pad, paddingTop: pad,
                             clientBox: client, verticalWritingMode: has(n, "data-vertical"))
    }
    func intersectionRect(of target: JustHostNode, root: JustHostNode?) -> JustLayoutRect? {
        let n = target as! FakeNode
        if let c = n.attrs.first(where: { $0.localName == "data-clip" }) {
            let p = c.value.split(separator: ",").compactMap { Double($0) }
            return p.count == 4 ? JustLayoutRect(x: p[0], y: p[1], width: p[2], height: p[3]) : nil
        }
        return layoutBox(of: target)?.borderBox
    }
}
private final class Frames: JustFrameScheduler { var asked = 0; func scheduleAnimationFrame() { asked += 1 } }
private final class Styles: JustComputedStyleHost {
    var asked: [String?] = []
    func computedStyle(of element: JustHostNode, pseudoElement: String?) -> [(name: String, value: String)]? {
        asked.append(pseudoElement)
        let n = element as! FakeNode
        return [("display", n.localName == "span" ? "inline" : "block"), ("float", "left"), ("-webkit-line-clamp", "2"),
                ("--Brand", pseudoElement ?? "none"), ("padding-left", "4px")]
    }
}

final class ObserversTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var doc: FakeNode!
    private var layout = AttrLayout(), frames = Frames(), styles = Styles()
    private var errors: [String] = []
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        doc = FakeNode.document()
        ctx.attachDocument(doc)
        layout = AttrLayout(); frames = Frames(); styles = Styles(); errors = []
        rt.onError = { [weak self] e in self?.errors.append(self?.ctx.string(of: e) ?? "?") }
        let w = ctx.window
        w.layout = layout; w.frameScheduler = frames; w.computedStyle = styles
        w.viewport = JustViewport(width: 400, height: 800, devicePixelRatio: 2)
        run("globalThis.log = []; globalThis.mk = (tag, attrs, parent) => { const e = document.createElement(tag); for (const k in attrs) e.setAttribute('data-' + k, String(attrs[k])); (parent || document.body).appendChild(e); return e }")
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; doc = nil }

    @discardableResult private func run(_ src: String) -> String {
        let v = ctx.eval(source: "(function(){ try { \(src) } catch (e) { return (e instanceof DOMException ? 'D:' : '') + e.name + ': ' + e.message } })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return justErrorText(h, e)
        }
        if v.isUndefined { return "undefined" }
        return justToSwiftString(h, justToString(h, justDupped(v))) ?? "?"
    }
    private func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(run(src), expected, src, file: file, line: line)
    }
    /// The page's log, joined by " | ", then cleared.
    private func takeLog() -> String { run("const s = log.join(' | '); log.length = 0; return s") }
    private func frame() { ctx.runLayoutObservations() }
    private func loop() { _ = rt.runLoop(until: .idle) }

    // MARK: Surface

    func testSurfaceShapes() {
        check("return [typeof ResizeObserver, typeof ResizeObserverEntry, typeof ResizeObserverSize, typeof IntersectionObserver, typeof IntersectionObserverEntry, typeof MediaQueryListEvent].join()",
              "function,function,function,function,function,function")
        check("return [ResizeObserver.length, ResizeObserverEntry.length, ResizeObserverSize.length, IntersectionObserver.length, IntersectionObserverEntry.length, MediaQueryListEvent.length].join()", "1,0,0,1,1,1")
        check("return Object.getOwnPropertyNames(IntersectionObserver.prototype).join()",
              "constructor,root,rootMargin,scrollMargin,thresholds,observe,unobserve,disconnect,takeRecords")
        check("return Object.getOwnPropertyNames(IntersectionObserverEntry.prototype).join()",
              "constructor,time,rootBounds,boundingClientRect,intersectionRect,isIntersecting,intersectionRatio,target")
        check("return Object.getOwnPropertyNames(ResizeObserver.prototype).join()", "constructor,observe,unobserve,disconnect")
        check("return Object.getOwnPropertyNames(ResizeObserverEntry.prototype).join()", "constructor,target,contentRect,borderBoxSize,contentBoxSize")
        check("return Object.getOwnPropertyNames(ResizeObserverSize.prototype).join()", "constructor,inlineSize,blockSize")
        check("return Object.getOwnPropertyNames(MediaQueryListEvent.prototype).join()", "constructor,media,matches")
        check("return Object.getPrototypeOf(MediaQueryListEvent.prototype) === Event.prototype && matchMedia('all') instanceof EventTarget", "true")
        check("return Object.prototype.toString.call(new ResizeObserver(() => 0))", "[object ResizeObserver]")
        check("new ResizeObserverEntry()", "TypeError: Illegal constructor")
    }

    func testConstructorAndArgumentTexts() {
        check("new ResizeObserver(1)", "TypeError: Failed to construct 'ResizeObserver': parameter 1 is not of type 'Function'.")
        check("new IntersectionObserver({})", "TypeError: Failed to construct 'IntersectionObserver': parameter 1 is not of type 'Function'.")
        check("new ResizeObserver(() => 0).observe({})", "TypeError: Failed to execute 'observe' on 'ResizeObserver': parameter 1 is not of type 'Element'.")
        check("new IntersectionObserver(() => 0).observe(document.createTextNode('x'))", "TypeError: Failed to execute 'observe' on 'IntersectionObserver': parameter 1 is not of type 'Element'.")
        check("new IntersectionObserver(() => 0).unobserve(null)", "TypeError: Failed to execute 'unobserve' on 'IntersectionObserver': parameter 1 is not of type 'Element'.")
        check("new IntersectionObserver(() => 0, { threshold: 2 })", "RangeError: Failed to construct 'IntersectionObserver': Threshold values must be numbers between 0 and 1")
        check("new IntersectionObserver(() => 0, { threshold: [0.5, NaN] })", "RangeError: Failed to construct 'IntersectionObserver': Threshold values must be numbers between 0 and 1")
        check("new IntersectionObserver(() => 0, { rootMargin: '10em' })", "D:SyntaxError: Failed to construct 'IntersectionObserver': rootMargin must be specified in pixels or percent.")
        check("new IntersectionObserver(() => 0, { rootMargin: '5' })", "D:SyntaxError: Failed to construct 'IntersectionObserver': rootMargin must be specified in pixels or percent.")
        check("new IntersectionObserver(() => 0, { rootMargin: '1px 1px 1px 1px 1px' })", "D:SyntaxError: Failed to construct 'IntersectionObserver': rootMargin must be specified in pixels or percent.")
        check("new IntersectionObserver(() => 0, { root: {} })", "TypeError: Failed to construct 'IntersectionObserver': member root is not of type (Element or Document).")
        XCTAssertTrue(run("new ResizeObserver(() => 0).observe(document.body, { box: 'padding-box' })").hasPrefix("TypeError: "))
    }

    func testIntersectionObserverAttributes() {
        check("const o = new IntersectionObserver(() => 0); return [o.root, o.rootMargin, o.scrollMargin, o.thresholds.join(), Object.isFrozen(o.thresholds), o.thresholds === o.thresholds].join('|')",
              "|0px 0px 0px 0px|0px 0px 0px 0px|0|true|true")
        check("return new IntersectionObserver(() => 0, { rootMargin: '10px' }).rootMargin", "10px 10px 10px 10px")
        check("return new IntersectionObserver(() => 0, { rootMargin: '1px 2%' }).rootMargin", "1px 2% 1px 2%")
        check("return new IntersectionObserver(() => 0, { rootMargin: ' 1PX -2.5px 3e1% ' }).rootMargin", "1px -2.5px 30% -2.5px")
        check("return new IntersectionObserver(() => 0, { rootMargin: '' }).rootMargin + '|' + new IntersectionObserver(() => 0, { rootMargin: '0' }).rootMargin", "0px 0px 0px 0px|0px 0px 0px 0px")
        check("return new IntersectionObserver(() => 0, { threshold: [1, 0, 0.5] }).thresholds.join()", "0,0.5,1")
        check("return new IntersectionObserver(() => 0, { threshold: 0.25 }).thresholds.join()", "0.25")
        check("return new IntersectionObserver(() => 0, { threshold: [] }).thresholds.join()", "0")
        check("return new IntersectionObserver(() => 0, { root: document.body }).root === document.body && new IntersectionObserver(() => 0, { root: document }).root === document", "true")
    }

    // MARK: ResizeObserver

    func testResizeFirstObservationAndChanges() {
        run("""
            globalThis.a = mk('div', { w: 100, h: 50, pad: 10 });
            globalThis.ro = new ResizeObserver(function (entries, obs) {
              for (const e of entries) log.push([e.target === a, e.contentRect.x, e.contentRect.y, e.contentRect.width, e.contentRect.height,
                e.contentBoxSize[0].inlineSize, e.contentBoxSize[0].blockSize, e.borderBoxSize[0].inlineSize, e.borderBoxSize[0].blockSize,
                this === ro, obs === ro, entries.length].join(','));
            });
            ro.observe(a);
            """)
        XCTAssertEqual(frames.asked, 1)
        XCTAssertTrue(ctx.hasLayoutObservers)
        XCTAssertEqual(takeLog(), "")                       // nothing before the rendering update
        frame()
        XCTAssertEqual(takeLog(), "true,10,10,80,30,80,30,100,50,true,true,1")
        frame()
        XCTAssertEqual(takeLog(), "")                       // unchanged
        run("a.setAttribute('data-w', '120')")
        frame()
        XCTAssertEqual(takeLog(), "true,10,10,100,30,100,30,120,50,true,true,1")
        run("a.setAttribute('data-pad', '0')")              // border box same, content box changes
        frame()
        XCTAssertEqual(takeLog(), "true,0,0,120,50,120,50,120,50,true,true,1")
        check("const e = new ResizeObserver(() => 0); return 'ok'", "ok")
        run("ro.unobserve(a)")
        XCTAssertFalse(ctx.hasLayoutObservers)
        run("a.setAttribute('data-w', '7')")
        frame()
        XCTAssertEqual(takeLog(), "")
    }

    func testResizeBoxOptionsHiddenDisconnectedAndVertical() {
        run("""
            globalThis.b = mk('div', { w: 60, h: 40, pad: 5 });
            globalThis.hid = mk('div', { hidden: 1, w: 10, h: 10 });
            globalThis.det = document.createElement('div');
            globalThis.v = mk('div', { w: 30, h: 90, vertical: 1 });
            globalThis.ro = new ResizeObserver(es => { for (const e of es) log.push(e.target.localName + (e.target === b ? 'b' : e.target === hid ? 'h' : 'v') + ':' + e.contentBoxSize[0].inlineSize + 'x' + e.contentBoxSize[0].blockSize + '/' + e.borderBoxSize[0].inlineSize); });
            ro.observe(b, { box: 'border-box' }); ro.observe(hid); ro.observe(det); ro.observe(v);
            """)
        frame()
        XCTAssertEqual(takeLog(), "divb:50x30/60 | divh:0x0/0 | divv:90x30/90")   // det not connected: skipped
        run("b.setAttribute('data-pad', '0')")              // observing the border box: content change not reported
        frame()
        XCTAssertEqual(takeLog(), "")
        run("b.setAttribute('data-w', '61')")
        frame()
        XCTAssertEqual(takeLog(), "divb:61x40/61")
        run("document.body.appendChild(det); det.setAttribute('data-w', '3')")
        frame()
        XCTAssertEqual(takeLog(), "divv:3x0/3")             // connected now: first observation
        run("ro.disconnect()")
        XCTAssertFalse(ctx.hasLayoutObservers)
    }

    func testResizeDepthLoopAndSkipped() {
        run("""
            globalThis.p = mk('div', { w: 100, h: 100 });
            globalThis.c = mk('div', { w: 10, h: 10 }, p);
            globalThis.ro = new ResizeObserver(es => {
              for (const e of es) {
                const name = e.target === p ? 'p' : 'c';
                log.push(name + e.contentRect.width);
                if (name === 'p' && e.contentRect.width === 200) c.setAttribute('data-w', '20');
                if (name === 'c' && e.contentRect.width === 30) p.setAttribute('data-w', '300');
              }
            });
            ro.observe(p); ro.observe(c);
            """)
        frame()
        XCTAssertEqual(takeLog(), "p100 | c10")
        run("p.setAttribute('data-w', '200')")
        frame()
        XCTAssertEqual(takeLog(), "p200 | c20")             // the deeper child is delivered in the same update
        let asked = frames.asked
        run("c.setAttribute('data-w', '30')")
        frame()
        XCTAssertEqual(takeLog(), "c30")                    // the shallower parent is skipped this update ...
        XCTAssertEqual(frames.asked, asked + 1)              // ... and another update is requested
        frame()
        XCTAssertEqual(takeLog(), "p300")
    }

    func testResizeCallbackErrorsAreReportedAndOthersRun() {
        run("""
            globalThis.a = mk('div', { w: 1, h: 1 });
            new ResizeObserver(() => { throw new Error('boom') }).observe(a);
            new ResizeObserver(() => log.push('second')).observe(a);
            """)
        frame()
        XCTAssertEqual(takeLog(), "second")
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors.first?.contains("boom") ?? false, "\(errors)")
    }

    // MARK: IntersectionObserver

    func testIntersectionViewportAndThresholds() {
        run("""
            globalThis.t = mk('div', { x: 0, y: 1000, w: 100, h: 100 });
            globalThis.io = new IntersectionObserver(function (es, o) {
              for (const e of es) log.push([e.isIntersecting, e.intersectionRatio, e.boundingClientRect.top, e.intersectionRect.height,
                e.rootBounds.width + 'x' + e.rootBounds.height, e.target === t, typeof e.time, this === io, o === io].join(','));
            }, { threshold: [0, 0.5, 1] });
            io.observe(t);
            """)
        XCTAssertEqual(frames.asked, 1)
        XCTAssertEqual(ctx.runLayoutObservations().intersectionEntries, 1)
        XCTAssertEqual(takeLog(), "")                       // delivered in a task
        loop()
        XCTAssertEqual(takeLog(), "false,0,1000,0,400x800,true,number,true,true")
        frame(); loop()
        XCTAssertEqual(takeLog(), "")
        run("t.setAttribute('data-y', '760')")              // 40 of 100 visible
        frame(); loop()
        XCTAssertEqual(takeLog(), "true,0.4,760,40,400x800,true,number,true,true")
        run("t.setAttribute('data-y', '750')")              // 0.5: crosses the 0.5 threshold
        frame(); loop()
        XCTAssertEqual(takeLog(), "true,0.5,750,50,400x800,true,number,true,true")
        run("t.setAttribute('data-y', '740')")              // 0.6: same index, nothing
        frame(); loop()
        XCTAssertEqual(takeLog(), "")
        run("t.setAttribute('data-y', '800')")              // edge-adjacent: intersecting, ratio 0
        frame(); loop()
        XCTAssertEqual(takeLog(), "true,0,800,0,400x800,true,number,true,true")
        run("t.setAttribute('data-hidden', '1')")           // no box: never intersects
        frame(); loop()
        XCTAssertEqual(takeLog(), "false,0,0,0,400x800,true,number,true,true")
    }

    func testIntersectionRootMarginRootElementClipAndTakeRecords() {
        run("""
            globalThis.t = mk('div', { x: 0, y: 820, w: 10, h: 10 });
            globalThis.io = new IntersectionObserver(es => { for (const e of es) log.push('m' + e.isIntersecting + ',' + e.rootBounds.bottom) }, { rootMargin: '0px 0px 5% 0px' });
            io.observe(t);
            """)
        frame(); loop()
        XCTAssertEqual(takeLog(), "mtrue,840")              // 5% of 800 below the viewport
        run("io.disconnect()")
        run("""
            globalThis.clipped = mk('div', { x: 0, y: 0, w: 50, h: 50, clip: '0,0,10,50' });
            globalThis.io3 = new IntersectionObserver(es => { for (const e of es) log.push('c' + e.intersectionRatio) });
            io3.observe(clipped);
            """)
        frame()
        check("const r = io3.takeRecords(); return r.length + ',' + r[0].intersectionRatio + ',' + (r[0] instanceof IntersectionObserverEntry) + ',' + io3.takeRecords().length", "1,0.2,true,0")
        loop()
        XCTAssertEqual(takeLog(), "")                       // taken before the task ran
    }

    func testIntersectionRootElementExact() {
        run("""
            globalThis.root = mk('div', { x: 0, y: 0, w: 100, h: 100, border: 10 });
            globalThis.inner = mk('div', { x: 85, y: 0, w: 10, h: 10 }, root);
            globalThis.far = mk('div', { x: 95, y: 0, w: 10, h: 10 }, root);
            globalThis.outside = mk('div', { x: 0, y: 0, w: 10, h: 10 });
            globalThis.io = new IntersectionObserver(es => { for (const e of es) log.push((e.target === inner ? 'in' : e.target === far ? 'far' : 'out') + ':' + e.isIntersecting + ',' + e.intersectionRect.width + ',' + e.rootBounds.left + ',' + e.rootBounds.width) }, { root });
            io.observe(inner); io.observe(far); io.observe(outside);
            """)
        frame(); loop()
        XCTAssertEqual(takeLog(), "in:true,5,10,80 | far:false,0,10,80 | out:false,0,10,80")
    }

    func testIntersectionObserverEntryConstructor() {
        check("""
            const e = new IntersectionObserverEntry({ time: 5, rootBounds: null, boundingClientRect: { x: 1, y: 2, width: 3, height: 4 }, intersectionRect: {}, isIntersecting: true, intersectionRatio: 0.5, target: document.body });
            return [e.time, e.rootBounds, e.boundingClientRect.bottom, e.intersectionRect.width, e.isIntersecting, e.intersectionRatio, e.target === document.body].join()
            """, "5,,6,0,true,0.5,true")
        check("new IntersectionObserverEntry({ time: 1 })", "TypeError: Member IntersectionObserverEntryInit.boundingClientRect is required and must be an instance of object")
    }

    func testObserversKeepAliveAndRelease() {
        run("(() => { const t = mk('div', { w: 1, h: 1 }); new ResizeObserver(() => log.push('alive')).observe(t) })()")
        _ = rt.collectGarbage()
        frame()
        XCTAssertEqual(takeLog(), "alive")                  // rooted while it observes
        let w = ctx.window
        XCTAssertEqual(w.observers.resize.count, 1)
        run("(() => { const t = mk('div', { y: 0, w: 1, h: 1 }); const o = new IntersectionObserver(() => 0); o.observe(t); t.o = o; o.t = t; o.disconnect() })()")
        XCTAssertEqual(w.observers.intersection.count, 0)
        run("(() => { const t = mk('div', { w: 1, h: 1 }); const o = new IntersectionObserver(() => 0); o.observe(t); t.o = o })()")
        XCTAssertEqual(w.observers.intersection.count, 1)
        frame()                                             // queued entries + a pending task at teardown
    }

    // MARK: MediaQueryList change events

    func testMediaQueryChangeEvents() {
        run("""
            globalThis.m = matchMedia('(max-width: 300px)');
            const f = e => log.push('L:' + e.type + ',' + e.media + ',' + e.matches + ',' + (e instanceof MediaQueryListEvent) + ',' + e.isTrusted + ',' + (e.target === m));
            m.addListener(f); m.addListener(f);
            m.addEventListener('change', e => log.push('E:' + e.matches));
            m.onchange = function (e) { log.push('H:' + (this === m) + ',' + m.matches) };
            """)
        XCTAssertEqual(ctx.reportMediaQueryChanges(), 0)
        ctx.window.viewport.innerWidth = 250
        XCTAssertEqual(ctx.reportMediaQueryChanges(), 1)
        XCTAssertEqual(takeLog(), "L:change,(max-width: 300px),true,true,true,true | E:true | H:true,true")
        XCTAssertEqual(ctx.reportMediaQueryChanges(), 0)
        run("m.removeListener(m.onchange); m.onchange = null")
        ctx.window.viewport.innerWidth = 350
        XCTAssertEqual(ctx.reportMediaQueryChanges(), 1)
        XCTAssertEqual(takeLog(), "L:change,(max-width: 300px),false,true,true,true | E:false")
    }

    func testMediaQueryListenerKeepsListAlive() {
        run("matchMedia('(prefers-color-scheme: dark)').addListener(e => log.push('dark:' + e.matches)); matchMedia('(min-width: 1px)')")
        _ = rt.collectGarbage()
        ctx.window.prefersDark = true
        XCTAssertEqual(ctx.reportMediaQueryChanges(), 1)
        XCTAssertEqual(takeLog(), "dark:true")
    }

    func testMediaQueryListEventConstructor() {
        check("const e = new MediaQueryListEvent('change', { media: '(x)', matches: true, bubbles: true }); return [e.type, e.media, e.matches, e.bubbles, e.isTrusted].join()", "change,(x),true,true,false")
        check("const e = new MediaQueryListEvent('x'); return JSON.stringify([e.media, e.matches])", "[\"\",false]")
        check("const m = matchMedia('all'); let n = 0; m.addEventListener('change', () => n++); m.dispatchEvent(new MediaQueryListEvent('change')); return n", "1")
    }

    // MARK: getComputedStyle

    func testComputedStyleThroughHost() {
        check("""
            const cs = getComputedStyle(document.body);
            return [cs.length, cs[0], cs.display, cs.cssFloat, cs.float, cs.webkitLineClamp, cs.WebkitLineClamp, cs.getPropertyValue('--Brand'),
              cs.getPropertyValue('--brand'), cs.getPropertyValue('PADDING-LEFT'), cs.paddingLeft, cs.getPropertyValue('nope'), cs.parentRule, cs instanceof CSSStyleProperties].join('|')
            """, "5|display|block|left|left|2|2|none||4px|4px|||true")
        check("getComputedStyle(document.body).setProperty('color', 'red')", "D:NoModificationAllowedError: The object can not be modified.")
        check("return getComputedStyle(document.body, ':before').getPropertyValue('--Brand') + ',' + getComputedStyle(document.body, '::AFTER').getPropertyValue('--Brand')", "::before,::after")
        check("return getComputedStyle(document.body, 'before').getPropertyValue('--Brand') + ',' + getComputedStyle(document.body, '').length", "none,5")
        check("return getComputedStyle(document.body, '::bogus').length + ',' + getComputedStyle(document.body, ':hover').length", "0,0")
        XCTAssertEqual(styles.asked.compactMap { $0 }, ["::before", "::after"])
    }
}
