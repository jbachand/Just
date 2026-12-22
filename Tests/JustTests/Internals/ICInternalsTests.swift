// ICInternalsTests.swift — TEST-10: inline-cache scenarios from JeffJS's InterfaceShadowIC conformance and
// RefcountLeakTests' "shape eviction keeps inline caches honest", in the JS forms ICTests (data properties through
// the embedding API) could not express when it was written: accessor shadowing on class hierarchies, prototype
// mutation at warm sites, collector runs retiring shapes under polymorphic sites, dictionary-mode receivers.

import XCTest
@testable import Just

final class ICInternalsTests: JustInternalsCase {

    /// An input's `type` lives on HTMLInputElement.prototype and shadows the generic reflector on
    /// HTMLElement.prototype; the second read at a warm site must still see the nearer getter.
    func testInterfaceShadowAccessors() {
        expectTrue([
            ("nearer getter shadows a deeper one at a warm site", """
                (function () {
                    function El() {} Object.defineProperty(El.prototype, 'type', { get: function () { return '' }, configurable: true });
                    function HTMLEl() {} HTMLEl.prototype = Object.create(El.prototype);
                    function Input() {} Input.prototype = Object.create(HTMLEl.prototype);
                    Object.defineProperty(Input.prototype, 'type', { get: function () { return 'text' }, configurable: true });
                    function site(e) { return e.type }
                    var div = new HTMLEl(), input = new Input(), out = [];
                    for (var i = 0; i < 6; i++) { out.push(site(input)); out.push(site(div)) }
                    return out.join() === 'text,,text,,text,,text,,text,,text,'
                })()
                """),
            ("class hierarchy getters / methods / fields shadow at one site", """
                (function () {
                    class A { get k() { return 'a' } m() { return 1 } }
                    class B extends A { get k() { return 'b' } }
                    class C extends B { k = 'c'; m() { return 3 } }
                    function site(o) { return o.k + o.m() }
                    var r = [];
                    for (var i = 0; i < 5; i++) r.push(site(new A()), site(new B()), site(new C()));
                    return r.slice(0, 3).join() === 'a1,b1,c3' && r.join() === 'a1,b1,c3,'.repeat(5).slice(0, -1)
                })()
                """),
            ("accessor becomes data and back at a warm site", """
                (function () {
                    var P = {}; Object.defineProperty(P, 'x', { get: function () { return 1 }, configurable: true });
                    var o = Object.create(P); function site(q) { return q.x } var r = [];
                    for (var i = 0; i < 3; i++) r.push(site(o));
                    Object.defineProperty(P, 'x', { value: 2, configurable: true, writable: true }); r.push(site(o), site(o));
                    Object.defineProperty(P, 'x', { get: function () { return 3 }, configurable: true }); r.push(site(o), site(o));
                    Object.defineProperty(o, 'x', { value: 4, configurable: true }); r.push(site(o));
                    delete o.x; r.push(site(o));
                    return r.join() === '1,1,1,2,2,3,3,4,3'
                })()
                """),
            ("setter on the chain intercepts a cached add", """
                (function () {
                    var log = 0, P = {}; function w(o) { o.z = 5; return Object.hasOwn(o, 'z') }
                    var r = []; for (var i = 0; i < 3; i++) r.push(w(Object.create(P)));
                    Object.defineProperty(P, 'z', { set: function (v) { log += v }, configurable: true });
                    r.push(w(Object.create(P)));
                    return r.join() === 'true,true,true,false' && log === 5
                })()
                """),
            ("setPrototypeOf on a receiver of a warm site", """
                (function () {
                    var A = { v: 1 }, B = { v: 2 }, o = Object.create(A); function site(q) { return q.v } var r = [];
                    for (var i = 0; i < 3; i++) r.push(site(o));
                    Object.setPrototypeOf(o, B); r.push(site(o)); Object.setPrototypeOf(A, B); delete A.v; Object.setPrototypeOf(o, A); r.push(site(o));
                    return r.join() === '1,1,1,2,2'
                })()
                """),
            ("proxy in the chain is never cached past", """
                (function () {
                    var n = 0, P = new Proxy({ v: 1 }, { get: function (t, k, r) { n++; return k === 'v' ? n : undefined } });
                    var o = Object.create(P); function site(q) { return q.v } var r = [];
                    for (var i = 0; i < 4; i++) r.push(site(o));
                    return r.join() === '1,2,3,4'
                })()
                """),
        ])
    }

    /// Fresh prototypes per iteration retire shapes; the collector runs underneath a hot polymorphic site, which
    /// compares shapes by address: a recycled shape record must never answer for a dead one.
    func testShapeRetirementKeepsCachesHonest() {
        _ = run("""
            function read(o) { return o.v + o.w }
            function make(i) { var P = { w: i % 7 }; var o = Object.create(P); o.v = i; if (i % 3) o['x' + (i % 5)] = 1; return o }
            """)
        for round in 0..<6 {
            XCTAssertEqual(run("""
                (function () { var ok = true;
                    for (var i = 0; i < 3000; i++) { var o = make(i); ok = ok && read(o) === i + i % 7 } return ok })()
                """), "true", "round \(round)")
            rt.collectGarbage()
        }
        // Dictionary-mode receivers (many deletes) at the same sites.
        XCTAssertEqual(run("""
            (function () { var ok = true;
                for (var i = 0; i < 300; i++) { var o = make(i); for (var k = 0; k < 40; k++) o['d' + k] = k;
                    for (var k = 0; k < 40; k += 2) delete o['d' + k]; ok = ok && read(o) === i + i % 7 && o.d1 === 1 && !('d0' in o) }
                return ok })()
            """), "true")
    }

    /// Global property cells across delete / redefine / let shadowing (the CORE-18 cell revalidation, from JS).
    func testGlobalCellsFromJS() {
        expectTrue([
            ("global var deleted and recreated as accessor", """
                (function () {
                    globalThis.gq = 1; var read = new Function('return gq'); var r = [];
                    for (var i = 0; i < 3; i++) r.push(read());
                    delete globalThis.gq; try { read() } catch (e) { r.push(e instanceof ReferenceError) }
                    Object.defineProperty(globalThis, 'gq', { get: function () { return 9 }, configurable: true }); r.push(read());
                    return r.join() === '1,1,1,true,9'
                })()
                """),
        ])
        XCTAssertEqual(run("var gv = 1; function rg() { return gv } rg() + rg()"), "2")
        XCTAssertEqual(run("let gv2 = 5; gv = 3; rg()"), "3")
        XCTAssertEqual(run("Object.defineProperty(globalThis, 'gv', { value: 4 }); rg()"), "4")
    }
}
