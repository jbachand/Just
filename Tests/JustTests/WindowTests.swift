// WindowTests — BRG-19: the Window interface as the realm global (Page/*.swift, Tools/just-idl/Overlay/window.idl),
// with fake host hooks. Key orders and attributes from the app's WebKitSurface.swift (iOS 26.2 capture, W / P rows).

import XCTest
@testable import Just

private final class FakeNav: JustNavigationHost {
    var navs: [(String, JustNavigationKind)] = []
    var changes: [(String, JustNavigationKind)] = []
    var traversals: [Int] = []
    var opened: [String] = []
    func navigate(to url: String, kind: JustNavigationKind) { navs.append((url, kind)) }
    func sessionHistoryChanged(url: String, kind: JustNavigationKind) { changes.append((url, kind)) }
    func traverseHistory(by delta: Int) { traversals.append(delta) }
    func openWindow(url: String, target: String, features: String) { opened.append("\(url)|\(target)|\(features)") }
}
private final class FakeFrames: JustFrameScheduler { var asked = 0; func scheduleAnimationFrame() { asked += 1 } }
private final class FakeDialogs: JustDialogHost {
    var alerts: [String] = []
    func alert(_ message: String) { alerts.append(message) }
    func confirm(_ message: String) -> Bool { message == "yes" }
    func prompt(_ message: String, defaultValue: String) -> String? { message == "none" ? nil : "\(message):\(defaultValue)" }
}
private final class FakeViewport: JustViewportHost {
    var scrolls: [(Double, Double, JustScrollBehavior)] = []
    func scroll(toX x: Double, y: Double, behavior: JustScrollBehavior) { scrolls.append((x, y, behavior)) }
}
private final class FakeStyle: JustComputedStyleHost {
    func computedStyle(node: UInt64, pseudoElement: String?) -> [(name: String, value: String)]? {
        [("display", "block"), ("background-color", pseudoElement == nil ? "red" : "blue")]
    }
}
private final class FakeMedia: JustMediaQueryHost { func matches(media: String) -> Bool { media == "(x-test: 1)" } }

final class WindowTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }
    private var nav = FakeNav(), frames = FakeFrames(), dialogs = FakeDialogs(), vp = FakeViewport(), style = FakeStyle(), media = FakeMedia()
    private var errors: [String] = []

    override func setUp() {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        nav = FakeNav(); frames = FakeFrames(); dialogs = FakeDialogs(); vp = FakeViewport(); style = FakeStyle(); media = FakeMedia()
        errors = []
        rt.onError = { [weak self] e in self?.errors.append(self?.ctx.string(of: e) ?? "?") }
        let w = ctx.window
        w.url = "https://example.com/dir/page.html?q=1#top"
        w.navigation = nav; w.frameScheduler = frames; w.dialogs = dialogs; w.computedStyle = style
        w.viewport = JustViewport(width: 390, height: 844, devicePixelRatio: 3)
        w.screen = JustScreen(width: 390, height: 844)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    @discardableResult private func run(_ src: String) -> JustValue {
        let v = ctx.eval(source: src, filename: "https://example.com/t.js")
        if v.isException { XCTFail("threw: \(justExceptionText(h)) for \(src)") }
        return v
    }
    private func s(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let v = ctx.eval(source: "String(\(src))", filename: "t.js")
        if v.isException { XCTFail("threw: \(justExceptionText(h)) for \(src)", file: file, line: line); return "<exception>" }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }
    /// The error text (`name: message`) a statement throws, or "none".
    private func err(_ src: String) -> String {
        s("(() => { try { \(src); return 'none' } catch (e) { return e.name + ': ' + e.message } })()")
    }

    // MARK: Global identity, prototype, own keys

    func testGlobalIsWindow() {
        XCTAssertEqual(s("window === globalThis && self === window && frames === window && top === window && parent === window"), "true")
        XCTAssertEqual(s("Object.getPrototypeOf(window) === Window.prototype"), "true")
        XCTAssertEqual(s("window instanceof Window"), "true")
        XCTAssertEqual(s("Object.prototype.toString.call(window)"), "[object Window]")
        XCTAssertEqual(s("Object.getOwnPropertyNames(Window.prototype).join()"), "constructor")
        XCTAssertEqual(s("opener === null && frameElement === null && closed === false && length === 0"), "true")
        XCTAssertEqual(s("clientInformation === navigator && navigator === navigator && location === location"), "true")
    }

    /// The Window members' own-key order and attributes, against WebKitSurface.swift's W rows (filtered to the members
    /// this package defines; WebKit interleaves other packages' members and the ES globals).
    func testOwnKeyOrderAndDescriptors() {
        let expected: [(String, String)] = [
            ("window", "ae:g"), ("closed", "aec:g"), ("location", "ae:gs"), ("self", "aec:gs"), ("opener", "aec:gs"),
            ("frames", "aec:gs"), ("length", "aec:gs"), ("top", "ae:g"), ("parent", "aec:gs"), ("name", "aec:gs"),
            ("history", "aec:g"), ("locationbar", "aec:gs"), ("menubar", "aec:gs"), ("personalbar", "aec:gs"),
            ("scrollbars", "aec:gs"), ("statusbar", "aec:gs"), ("toolbar", "aec:gs"), ("status", "aec:gs"),
            ("frameElement", "aec:g"), ("navigator", "aec:g"), ("clientInformation", "aec:gs"), ("screen", "aec:gs"),
            ("innerWidth", "aec:gs"), ("innerHeight", "aec:gs"), ("scrollX", "aec:gs"), ("pageXOffset", "aec:gs"),
            ("scrollY", "aec:gs"), ("pageYOffset", "aec:gs"), ("screenX", "aec:gs"), ("screenLeft", "aec:gs"),
            ("screenY", "aec:gs"), ("screenTop", "aec:gs"), ("outerWidth", "aec:gs"), ("outerHeight", "aec:gs"),
            ("devicePixelRatio", "aec:gs"), ("close", "decw:f0"), ("focus", "decw:f0"), ("blur", "decw:f0"),
            ("stop", "decw:f0"), ("open", "decw:f0"), ("alert", "decw:f0"), ("confirm", "decw:f0"), ("prompt", "decw:f0"),
            ("print", "decw:f0"), ("captureEvents", "decw:f0"), ("releaseEvents", "decw:f0"),
            ("webkitRequestAnimationFrame", "decw:f1"), ("webkitCancelAnimationFrame", "decw:f1"),
            ("webkitCancelRequestAnimationFrame", "decw:f1"), ("requestAnimationFrame", "decw:f1"),
            ("cancelAnimationFrame", "decw:f1"), ("getComputedStyle", "decw:f1"), ("matchMedia", "decw:f1"),
            ("moveTo", "decw:f2"), ("moveBy", "decw:f2"), ("resizeTo", "decw:f2"), ("resizeBy", "decw:f2"),
            ("scroll", "decw:f0"), ("scrollTo", "decw:f0"), ("scrollBy", "decw:f0"),
        ]
        let names = expected.map { "'\($0.0)'" }.joined(separator: ",")
        let got = s("""
        (() => { const want = [\(names)]; const set = new Set(want);
          const order = Object.getOwnPropertyNames(window).filter(k => set.has(k));
          return order.map(k => { const d = Object.getOwnPropertyDescriptor(window, k);
            if ('value' in d) return k + '=d' + (d.enumerable ? 'e' : '') + (d.configurable ? 'c' : '') + (d.writable ? 'w' : '') + ':f' + d.value.length;
            return k + '=a' + (d.enumerable ? 'e' : '') + (d.configurable ? 'c' : '') + ':' + (d.get ? 'g' : '') + (d.set ? 's' : ''); }).join(' ') })()
        """)
        XCTAssertEqual(got, expected.map { "\($0.0)=\($0.1)" }.joined(separator: " "))
        XCTAssertEqual(s("typeof requestIdleCallback"), "undefined")   // Safari parity: off by default
    }

    func testBrandChecks() {
        XCTAssertEqual(err("Object.getOwnPropertyDescriptor(window, 'innerWidth').get.call({})"),
                       "TypeError: The Window.innerWidth getter can only be used on instances of Window")
        XCTAssertEqual(err("alert.call({})"), "TypeError: Can only call Window.alert on instances of Window")
        XCTAssertEqual(s("Object.getOwnPropertyDescriptor(window, 'innerWidth').get.call(undefined)"), "390")
        XCTAssertEqual(s("(0, Object.getOwnPropertyDescriptor(window, 'devicePixelRatio').get)()"), "3")
        XCTAssertEqual(err("History.prototype.back.call(window)"), "TypeError: Can only call History.back on instances of History")
        XCTAssertEqual(err("new Window()"), "TypeError: Illegal constructor")
    }

    func testReplaceable() {
        run("innerWidth = 5; self = 7")
        XCTAssertEqual(s("innerWidth + ',' + self + ',' + Object.getOwnPropertyDescriptor(window,'innerWidth').writable"), "5,7,true")
    }

    // MARK: Location

    func testLocationGetters() {
        XCTAssertEqual(s("[location.href, location.protocol, location.host, location.hostname, location.port, location.pathname, location.search, location.hash, location.origin].join('|')"),
                       "https://example.com/dir/page.html?q=1#top|https:|example.com|example.com||/dir/page.html|?q=1|#top|https://example.com")
        XCTAssertEqual(s("location + ''"), "https://example.com/dir/page.html?q=1#top")
        XCTAssertEqual(s("Object.prototype.toString.call(location)"), "[object Location]")
        XCTAssertEqual(s("Object.getOwnPropertyNames(location).join()"),
                       "href,protocol,host,hostname,port,pathname,search,hash,origin,assign,replace,reload,toString,valueOf")
        XCTAssertEqual(s("location.valueOf === Object.prototype.valueOf && Object.getOwnPropertyDescriptor(location,'valueOf').configurable"), "false")
        XCTAssertEqual(s("Object.getOwnPropertyNames(Location.prototype).join()"), "constructor")
        XCTAssertEqual(s("Object.getOwnPropertyDescriptor(location,'href').configurable"), "false")
    }

    func testLocationNavigations() {
        run("location.href = '/other'")
        XCTAssertEqual(nav.navs.map { "\($0.0) \($0.1)" }, ["https://example.com/other assign"])
        XCTAssertEqual(s("location.href"), "https://example.com/dir/page.html?q=1#top")   // not committed by the host
        run("location.replace('x.html'); location.reload(); location.search = 'a=b'; location.pathname = '/p'")
        XCTAssertEqual(nav.navs.dropFirst().map { "\($0.0) \($0.1)" },
                       ["https://example.com/dir/x.html replace", "https://example.com/dir/page.html?q=1#top reload",
                        "https://example.com/dir/page.html?a=b#top assign", "https://example.com/p?q=1#top assign"])
        XCTAssertEqual(err("location.href = 'http://[bad'"), "SyntaxError: The string did not match the expected pattern.")
        nav.navs = []
        run("window.location = 'https://b.example/'")   // [PutForwards=href]
        XCTAssertEqual(nav.navs.map { $0.0 }, ["https://b.example/"])
    }

    func testFragmentNavigation() {
        var events: [JustPageEvent] = []
        ctx.window.onPageEvent = { events.append($0) }
        run("location.hash = 'sec'")
        XCTAssertEqual(s("location.hash + ',' + history.length"), "#sec,2")
        XCTAssertEqual(nav.changes.map { "\($0.0) \($0.1)" }, ["https://example.com/dir/page.html?q=1#sec push"])
        XCTAssertTrue(nav.navs.isEmpty)
        XCTAssertTrue(events.isEmpty)                      // hashchange is a task
        _ = rt.runLoop()
        XCTAssertEqual(events, [.hashchange(oldURL: "https://example.com/dir/page.html?q=1#top", newURL: "https://example.com/dir/page.html?q=1#sec")])
        run("location.hash = 'sec'")                       // same fragment: nothing
        XCTAssertEqual(s("history.length"), "2")
    }

    // MARK: History

    func testHistoryPushReplaceGo() {
        var events: [JustPageEvent] = []
        ctx.window.onPageEvent = { events.append($0) }
        run("history.pushState({a: [1, 2]}, '', '/one'); history.pushState(5, '', '?two')")
        XCTAssertEqual(s("history.length + ',' + location.href + ',' + history.state"), "3,https://example.com/one?two,5")
        run("history.replaceState({r: 1}, '')")
        XCTAssertEqual(s("JSON.stringify(history.state) + ',' + history.length"), "{\"r\":1},3")
        XCTAssertEqual(s("history.state === history.state"), "true")
        XCTAssertEqual(nav.changes.map { "\($0.1)" }, ["push", "push", "replaceState"])
        run("history.back()")
        XCTAssertEqual(s("location.search"), "?two")   // a traversal is a task
        _ = rt.runLoop()
        XCTAssertEqual(s("location.href + ' ' + JSON.stringify(history.state)"), "https://example.com/one {\"a\":[1,2]}")
        XCTAssertEqual(events, [.popstate])
        run("history.go(-5)")
        _ = rt.runLoop()
        XCTAssertEqual(nav.traversals, [-5])
        run("history.forward(); history.go(0)")
        _ = rt.runLoop()
        XCTAssertEqual(s("location.search"), "?two")
        XCTAssertEqual(nav.navs.last?.1, .reload)
        // A new entry drops the forward entries.
        run("history.back()"); _ = rt.runLoop()
        run("history.pushState(null, '', '#x')")
        XCTAssertEqual(s("history.length"), "3")
    }

    func testHistoryErrors() {
        XCTAssertEqual(err("history.pushState(() => 1, '')"), "DataCloneError: The object can not be cloned.")
        XCTAssertEqual(err("history.pushState({s: Symbol()}, '')"), "DataCloneError: The object can not be cloned.")
        XCTAssertEqual(err("history.pushState(null, '', 'https://other.example/')"),
                       "SecurityError: Failed to execute 'pushState' on 'History': A history state object with URL 'https://other.example/' cannot be created in a document with URL 'https://example.com/dir/page.html?q=1#top'.")
        XCTAssertEqual(err("history.pushState()"), "TypeError: Not enough arguments")
        XCTAssertEqual(s("history.scrollRestoration"), "auto")
        run("history.scrollRestoration = 'manual'; history.scrollRestoration = 'bogus'")
        XCTAssertEqual(s("history.scrollRestoration"), "manual")
        XCTAssertEqual(s("(() => { const o = {}; o.self = o; history.replaceState(o, ''); return history.state.self === history.state && history.state !== o })()"), "true")
        XCTAssertEqual(s("Object.getOwnPropertyNames(History.prototype).join()"),
                       "constructor,length,scrollRestoration,state,back,forward,go,pushState,replaceState")
    }

    // MARK: Navigator / Screen / BarProp

    func testNavigator() {
        var p = JustNavigatorProfile()
        p.userAgent = "Mozilla/5.0 (iPhone) Test"; p.platform = "iPhone"; p.languages = ["fr-FR", "en"]; p.maxTouchPoints = 5
        ctx.window.navigator = p
        XCTAssertEqual(s("[navigator.userAgent, navigator.appVersion, navigator.platform, navigator.language, navigator.languages.join('+'), navigator.maxTouchPoints, navigator.vendor, navigator.product, navigator.productSub, navigator.appName, navigator.appCodeName, navigator.cookieEnabled, navigator.onLine, navigator.webdriver, navigator.javaEnabled(), navigator.pdfViewerEnabled].join('|')"),
                       "Mozilla/5.0 (iPhone) Test|5.0 (iPhone) Test|iPhone|fr-FR|fr-FR+en|5|Apple Computer, Inc.|Gecko|20030107|Netscape|Mozilla|true|true|false|false|true")
        XCTAssertEqual(s("navigator.languages === navigator.languages && Object.isFrozen(navigator.languages)"), "true")
        XCTAssertEqual(s("[4, 8].includes(navigator.hardwareConcurrency)"), "true")
        XCTAssertEqual(s("Object.prototype.toString.call(navigator)"), "[object Navigator]")
        XCTAssertEqual(s("screen.width + 'x' + screen.height + ' ' + screen.colorDepth + ' ' + screen.availWidth"), "390x844 24 390")
        XCTAssertEqual(s("locationbar.visible && toolbar !== locationbar && toolbar === toolbar"), "true")
    }

    // MARK: Viewport and scrolling

    func testViewportAndScroll() {
        XCTAssertEqual(s("[innerWidth, innerHeight, outerWidth, devicePixelRatio, scrollX, pageYOffset].join()"), "390,844,390,3,0,0")
        run("scrollTo(10, 20)")
        XCTAssertEqual(s("scrollX + ',' + scrollY"), "10,20")
        run("scrollBy({top: 5, behavior: 'smooth'}); scroll({left: NaN})")
        XCTAssertEqual(s("scrollX + ',' + scrollY"), "0,25")
        ctx.window.viewportHost = vp
        run("scrollTo({left: 3, top: 4, behavior: 'smooth'})")
        XCTAssertEqual(vp.scrolls.map { "\($0.0),\($0.1),\($0.2)" }, ["3.0,4.0,smooth"])
        XCTAssertEqual(err("scrollTo({behavior: 'fast'})").hasPrefix("TypeError"), true)
    }

    func testVisualViewportUsesLayoutAndDispatchesTrustedChanges() {
        run("""
        var vv = visualViewport, vvEvents = [];
        vv.onresize = e => vvEvents.push(e.type + ':' + e.isTrusted + ':' + (e.target === vv));
        for (const type of ['scroll', 'scrollend']) {
            vv.addEventListener(type, e => vvEvents.push(e.type + ':' + e.isTrusted + ':' + (e.target === vv)));
        }
        """)
        XCTAssertEqual(s("[vv === visualViewport, vv instanceof VisualViewport, vv instanceof EventTarget, vv.width, vv.height, vv.scale].join()"),
                       "true,true,true,390,844,1")
        XCTAssertTrue(err("new VisualViewport()").hasPrefix("TypeError"))
        XCTAssertTrue(err("Object.getOwnPropertyDescriptor(VisualViewport.prototype, 'width').get.call({})").hasPrefix("TypeError"))
        XCTAssertFalse(ctx.reportVisualViewportChanges())

        ctx.window.viewport.scrollX = 5
        ctx.window.viewport.scrollY = 80
        ctx.configureVisualViewport(bottomInset: 244, offsetLeft: 2, offsetTop: 12, scale: 2, zoom: 2)
        XCTAssertEqual(s("[vv.offsetLeft, vv.offsetTop, vv.pageLeft, vv.pageTop, vv.width, vv.height, vv.scale].join()"),
                       "2,12,7,92,195,300,2")
        XCTAssertTrue(ctx.reportVisualViewportChanges())
        XCTAssertFalse(ctx.reportVisualViewportChanges())
        XCTAssertTrue(ctx.reportVisualViewportScrollEnd())
        XCTAssertFalse(ctx.reportVisualViewportScrollEnd())
        XCTAssertEqual(s("vvEvents.join()"), "resize:true:true,scroll:true:true,scrollend:true:true")
        XCTAssertEqual(s("(visualViewport = null, window.visualViewport === null && vv.height === 300)"), "true")
    }

    // MARK: matchMedia

    func testMatchMedia() {
        XCTAssertEqual(s("matchMedia('(MIN-WIDTH:300px)').media"), "(min-width: 300px)")
        XCTAssertEqual(s("matchMedia('(min-width: 300px)').matches"), "true")
        XCTAssertEqual(s("matchMedia('(max-width: 300px)').matches"), "false")
        XCTAssertEqual(s("matchMedia('screen and (orientation: portrait)').matches"), "true")
        XCTAssertEqual(s("matchMedia('print').matches + ',' + matchMedia('not print').matches"), "false,true")
        XCTAssertEqual(s("matchMedia('(prefers-color-scheme: dark)').matches"), "false")
        XCTAssertEqual(s("matchMedia('(min-resolution: 2dppx), (bogus: 1)').matches"), "true")
        XCTAssertEqual(s("matchMedia('(bogus-feature)').matches"), "false")
        XCTAssertEqual(s("Object.prototype.toString.call(matchMedia('all'))"), "[object MediaQueryList]")
        XCTAssertEqual(s("(() => { const m = matchMedia('all'); const f = () => 1; m.addListener(f); m.addListener(f); m.removeListener(f); m.onchange = f; const a = m.onchange === f; m.onchange = 3; return a + ',' + m.onchange })()"), "true,null")
        ctx.window.mediaQueries = media
        XCTAssertEqual(s("matchMedia('(x-test:1)').matches + ',' + matchMedia('all').matches"), "true,false")
    }

    // MARK: Animation frames and idle callbacks

    func testAnimationFrames() {
        run("var log = []; var a = requestAnimationFrame(t => { log.push('a' + t); Promise.resolve().then(() => log.push('micro')); cancelAnimationFrame(c); requestAnimationFrame(() => log.push('next')) });")
        run("var b = webkitRequestAnimationFrame(t => { throw new Error('boom') }); var c = requestAnimationFrame(() => log.push('c'))")
        XCTAssertEqual(frames.asked, 1)
        XCTAssertEqual(s("[a, b, c].join()"), "1,2,3")
        XCTAssertEqual(ctx.runAnimationFrame(timestamp: 16), 2)
        XCTAssertEqual(s("log.join()"), "a16,micro")
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(frames.asked, 2)
        XCTAssertTrue(ctx.hasPendingAnimationFrame)
        XCTAssertEqual(ctx.runAnimationFrame(timestamp: 32), 1)
        XCTAssertEqual(s("log.join()"), "a16,micro,next")
        XCTAssertEqual(err("requestAnimationFrame(5)"), "TypeError: Argument 1 ('callback') to Window.requestAnimationFrame must be a function")
    }

    func testIdleCallbacks() {
        ctx.enableIdleCallbacks()
        XCTAssertEqual(s("typeof requestIdleCallback + typeof cancelIdleCallback"), "functionfunction")
        run("var out = []; requestIdleCallback(d => out.push(d.didTimeout + ':' + (d.timeRemaining() > 0) + ':' + Object.prototype.toString.call(d))); var x = requestIdleCallback(() => out.push('no')); cancelIdleCallback(x)")
        _ = rt.runLoop()
        XCTAssertEqual(s("out.join()"), "false:true:[object IdleDeadline]")
        XCTAssertEqual(s("typeof IdleDeadline"), "undefined")
    }

    // MARK: Dialogs, open, getComputedStyle

    func testDialogsAndOpen() {
        run("alert('hi'); alert()")
        XCTAssertEqual(dialogs.alerts, ["hi", ""])
        XCTAssertEqual(s("confirm('yes') + ',' + confirm('no') + ',' + prompt('q', 'd') + ',' + prompt('none')"), "true,false,q:d,null")
        XCTAssertEqual(s("open('/w', 'n', 'f')"), "null")
        XCTAssertEqual(nav.opened, ["https://example.com/w|n|f"])
        ctx.window.dialogs = nil
        XCTAssertEqual(s("confirm('yes')"), "false")
    }

    func testGetComputedStyle() {
        ctx.attachDocument(FakeNode.document())   // DOM-19: getComputedStyle needs a real Element
        XCTAssertEqual(s("(() => { const cs = getComputedStyle(document.body); return [cs.length, cs[0], cs[1], cs.display, cs.backgroundColor, cs.getPropertyValue('background-color'), cs.item(1), cs.getPropertyValue('nope'), cs instanceof CSSStyleProperties].join('|') })()"),
                       "2|display|background-color|block|red|red|background-color||true")
        XCTAssertEqual(s("getComputedStyle(document.body, '::before').backgroundColor"), "blue")
        XCTAssertEqual(err("getComputedStyle({})"), "TypeError: Argument 1 ('element') to Window.getComputedStyle must be an instance of Element")
        XCTAssertEqual(err("getComputedStyle(1)"), "TypeError: Argument 1 ('element') to Window.getComputedStyle must be an instance of Element")
    }

    // MARK: Laziness, eager parity, lifetime

    func testEagerParity() {
        let lazyKeys = s("Object.getOwnPropertyNames(window).join()")
        var o = JustOptions(); o.globalScope = .window
        setenv("JUST_IDL_EAGER", "1", 1)
        defer { unsetenv("JUST_IDL_EAGER") }
        let rt2 = JustRuntime(options: o)
        let c2 = rt2.newContext()
        let v = c2.eval(source: "Object.getOwnPropertyNames(window).join()", filename: "t.js")
        XCTAssertEqual(c2.string(of: v), lazyKeys)
        c2.release(v)
        rt2.teardown()
    }

    func testNoLeaksAndTeardownWithPending() {
        ctx.attachDocument(FakeNode.document())
        run("document.body")   // the wrapper map keeps the body's wrapper for the page's life
        let before = h.pointee.liveObjects
        run("""
        (() => { for (let i = 0; i < 3; i++) { history.pushState({i, a: [i]}, ''); matchMedia('all').addListener(() => i);
          getComputedStyle(document.body); navigator.languages; location.href } })()
        """)
        run("requestAnimationFrame(() => 1); requestAnimationFrame(() => 2)")
        ctx.enableIdleCallbacks()
        run("requestIdleCallback(() => 3)")
        _ = rt.collectGarbage()
        XCTAssertGreaterThanOrEqual(h.pointee.liveObjects, before)
        // teardown with pending frames, idle callbacks, history states and posted tasks must not crash or trap.
    }

    func testRealmWithoutWindowScope() {
        let rt2 = JustRuntime(options: JustOptions())   // globalScope .none
        let c2 = rt2.newContext()
        let v = c2.eval(source: "typeof window + typeof location + typeof Window", filename: "t.js")
        XCTAssertEqual(c2.string(of: v), "undefinedundefinedundefined")
        c2.release(v)
        rt2.teardown()
    }

    func testSecondRealmHasOwnWindow() {
        let c2 = ctx.newRealm()
        c2.window.url = "https://two.example/"
        let v = c2.eval(source: "location.host + (window === globalThis)", filename: "t.js")
        XCTAssertEqual(c2.string(of: v), "two.exampletrue")
        c2.release(v)
        XCTAssertEqual(s("location.host"), "example.com")
    }
}
