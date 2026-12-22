// ProxyReflectTests.swift — BLT-08 (Builtins/Proxy.swift, ProxyTraps.swift, ProxyTrapsMore.swift, Reflect.swift).
// Every expected value / text is the system jsc's:
//   * text rows: `justProxyTextRows` / `justReflectTextRows` / the templates against JscCapturedTexts (probes rt.proxy.*,
//     tmpl.proxy.*, rt.reflect.* in Scripts/just_jsc_probes.js);
//   * jsCases: JS through JustContext.eval, values captured with `String((0,eval)(src))` under jsc (no strings / arrays /
//     typeof / delete in the compiler yet: a refused case is counted as skipped, not failed);
//   * the invariants through the internal methods (justGet/Set/Has/Delete/GetOwn/Define/OwnKeys ...) on proxies built
//     by eval, with string keys, error texts and order; leak checks with justPayloadLive.

import XCTest
@testable import Just

final class ProxyReflectTests: XCTestCase {

    static let jsCases: [(String, String)] = [
        ("var p = new Proxy({}, {get: function(t,k,r){ return 42 }}); p.x", "42"),
        ("var p = new Proxy({a:1}, {}); p.a", "1"),
        ("var t = {a:1}; var p = new Proxy(t, {}); p.b = 5; t.b", "5"),
        ("var n = 0; var p = new Proxy({}, {set: function(t,k,v,r){ n = v; return true }}); p.q = 7; n", "7"),
        ("var p = new Proxy({a:1}, {}); Object.keys(p).length", "1"),
        ("var p = new Proxy({a:1,b:2}, {ownKeys: function(t){ return Reflect.ownKeys(t) }}); Object.keys(p).length", "2"),
        ("var p = new Proxy(function(a,b){ return a+b }, {}); p(2,3)", "5"),
        ("var p = new Proxy(function(a,b){ return a+b }, {apply: function(t,th,args){ return args.length * 10 }}); p(2,3,4)", "30"),
        ("function F(x){ this.x = x } var P = new Proxy(F, {}); new P(9).x", "9"),
        ("function F(x){ this.x = x } var P = new Proxy(F, {construct: function(t,args,nt){ return {x: args[0]*2} }}); new P(9).x", "18"),
        ("var r = Proxy.revocable({a:1}, {}); r.revoke(); var e = 0; try { r.proxy.a } catch(x) { e = 1 } e", "1"),
        ("var r = Proxy.revocable({a:1}, {}); r.proxy.a", "1"),
        ("var o = Object.create(new Proxy({}, {get: function(t,k,r){ return 5 }})); o.zz", "5"),
        ("var log = 0; var o = Object.create(new Proxy({}, {set: function(t,k,v,r){ log = v; return true }})); o.w = 3; log", "3"),
        ("var p = new Proxy({}, {defineProperty: function(t,k,d){ return Reflect.defineProperty(t,k,d) }}); Object.defineProperty(p, 1, {value: 8}); p[1]", "8"),
        ("var t = Object.freeze({a:1}); var p = new Proxy(t, {get: function(){ return 2 }}); var e = 0; try { p.a } catch(x) { e = 1 } e", "1"),
        ("var p = new Proxy({}, {preventExtensions: function(t){ Object.preventExtensions(t); return true }}); Object.isExtensible(Object.preventExtensions(p))", "false"),
        ("var p = new Proxy({}, {isExtensible: function(){ return false }}); var e = 0; try { Object.isExtensible(p) } catch(x) { e = 1 } e", "1"),
        ("Reflect.apply(Math.max, null, {length: 3, 0: 1, 1: 5, 2: 2})", "5"),
        ("Reflect.construct(function(){ this.v = 3 }, []).v", "3"),
        ("Reflect.has({a:1}, 1)", "false"),
        ("Reflect.set({}, 1, 2)", "true"),
        ("Reflect.defineProperty(Object.freeze({}), 1, {value: 1})", "false"),
        ("Reflect.deleteProperty(Object.freeze({a:1}), 1)", "true"),
        ("Reflect.isExtensible(Object.preventExtensions({}))", "false"),
        ("Reflect.preventExtensions({})", "true"),
        ("Reflect.getOwnPropertyDescriptor({a:7}, 1) === undefined", "true"),
        ("Reflect.ownKeys([1,2]).length", "3"),
        ("Reflect.setPrototypeOf(Object.preventExtensions({}), {})", "false"),
        ("Reflect.apply(function(){ return this }, 4, []) + ''", "4"),           // FIX-02: sloppy `this` is a Number wrapper
        ("typeof Reflect.apply(function(){ return this }, 4, [])", "object"),
        ("Proxy.length", "2"),
        ("var p = new Proxy({}, {}); p instanceof Object", "true"),
        ("var p = new Proxy({}, {ownKeys: function(){ return {length: 0} }}); Object.keys(p).length", "0"),
        ("var t = {}; var p = new Proxy(t, {}); Object.setPrototypeOf(p, null); Object.getPrototypeOf(t) === null", "true"),
        ("var f = Proxy.revocable({}, {}).revoke; f.length", "0"),
        ("var c = 0; var h = new Proxy({}, {get: function(t,k){ c++; return undefined }}); var p = new Proxy({}, h); p.x; p.y = 1; delete p.x; Object.keys(p); Object.getPrototypeOf(p); c", "8"),
        ("var p = new Proxy({a:1}, {deleteProperty: function(t,k){ return delete t[k] }}); delete p.a; Object.keys(p).length", "0"),
        ("var r = Proxy.revocable({}, {}); r.revoke(); var p = new Proxy(r.proxy, {}); Object.keys(r).length", "2"),
        ("var g = new Proxy({}, {getPrototypeOf: function(){ return null }}); Object.getPrototypeOf(g) === null", "true"),
        ("var n = 0; var p = new Proxy({a:1}, {getOwnPropertyDescriptor: function(t,k){ n++; return Reflect.getOwnPropertyDescriptor(t,k) }}); Object.keys(p); n", "1"),
    ]

    var rt: JustRuntime!
    var cx: JustContext!
    var h: JustHeapPtr { cx.h }
    override func setUp() { rt = JustRuntime(); cx = rt.newContext() }
    override func tearDown() { cx = nil; rt = nil }

    func captured(_ id: String) -> String {
        guard let r = jscCapturedTexts.first(where: { $0.id == id }) else { XCTFail("no probe \(id)"); return "" }
        return r.text
    }
    func ev(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> JustValue {
        let v = cx.eval(source: src, filename: "t.js")
        if v.isException { XCTFail("eval threw: \(pending())", file: file, line: line) }
        return v
    }
    /// The pending exception's "Name: message" (clears it).
    func pending() -> String {
        let e = cx.takeException()
        let m = cx.get(e, "message")
        defer { cx.release(m); cx.release(e) }
        return (justErrorType(e).map(justErrorTypeName) ?? "?") + ": " + (cx.string(of: m) ?? "?")
    }
    func a(_ s: String) -> JustAtom { justAtom(h, s) }

    // MARK: texts

    func testTextRowsMatchCapture() {
        for (id, text) in justProxyTextRows + justReflectTextRows { XCTAssertEqual(text, captured(id), id) }
        XCTAssertEqual(JustProxyText.trapNotCallable("getOwnPropertyDescriptor"), captured("tmpl.proxy.trapNotCallable"))
        XCTAssertEqual(JustProxyText.setFalsy("qq"), captured("tmpl.proxy.setFalsy"))
        XCTAssertEqual(JustProxyText.setFalsy("qs"), captured("tmpl.proxy.setFalsySym"))
        XCTAssertEqual(JustProxyText.defineFalsy("qd"), captured("tmpl.proxy.defineFalsy"))
        XCTAssertEqual(JustProxyText.ownKeysMissingNonConfig("qn"), captured("tmpl.proxy.ownKeysNonConfig"))
        XCTAssertEqual(JustProxyText.ownKeysMissingConfig("qc"), captured("tmpl.proxy.ownKeysConfig"))
        XCTAssertEqual("calling Proxy constructor without new is invalid", captured("rt.proxy.ctorNoNew"))
        XCTAssertEqual(justMsgText(.stackOverflow).description, captured("rt.reflect.applyHuge"))
        XCTAssertEqual(justMsgText(.proxyTargetNotObject).description, captured("rt.proxyTarget"))
    }

    // MARK: PERF-PROXY (the trap lookup fast path, the direct trap entry, the VM's proxy lane)

    /// Each row: the fast path (own data trap of a plain handler, bytecode trap, `p.k` / `p.k = v` in the VM) or one
    /// of its guards failing (inherited / accessor / non-callable / null traps, proxy / array / function handlers,
    /// native and bound traps, traps that revoke, replace themselves, throw or recurse, constrained targets, strict
    /// and sloppy falsy `set`). Expected strings are the system jsc's output for the same source.
    static let fastLaneCases: [(String, String)] = [
        (#"(function(){ var t = {a:1,b:2}; var p = new Proxy(t, {get: function(t,k,r){ return t[k] + (r === p ? 10 : 0) + (this === h ? 100 : 0) }, set: function(t,k,v,r){ t[k] = v * 2; return r === p && this === h }}); var h; return String(p.a) })()"#,
         #"11"#),
        (#"(function(){ var log = []; var t = {a:1}; var h = {get: function(t,k,r){ log.push('get:' + k + ':' + (r === p) + ':' + (this === h) + ':' + arguments.length); return t[k] }, set: function(t,k,v,r){ log.push('set:' + k + ':' + v + ':' + (r === p) + ':' + (this === h) + ':' + arguments.length); t[k] = v; return true }}; var p = new Proxy(t, h); for (var i = 0; i < 3; i++) { p.a = i; log.push(p.a + p.a) } return log.join(' ') })()"#,
         #"set:a:0:true:true:4 get:a:true:true:3 get:a:true:true:3 0 set:a:1:true:true:4 get:a:true:true:3 get:a:true:true:3 2 set:a:2:true:true:4 get:a:true:true:3 get:a:true:true:3 4"#),
        (#"(function(){ var log = []; var base = {get: function(t,k){ log.push('inherited get ' + k); return 7 }}; var h = Object.create(base); var p = new Proxy({}, h); var s = p.x; h.get = function(t,k){ log.push('own get ' + k); return 8 }; s += p.x; delete h.get; s += p.x; return s + ' ' + log.join(',') })()"#,
         #"22 inherited get x,own get x,inherited get x"#),
        (#"(function(){ var log = []; var h = {}; Object.defineProperty(h, 'get', {get: function(){ log.push('getter read'); return function(t,k){ return 5 } }, configurable: true}); Object.defineProperty(h, 'set', {get: function(){ log.push('set getter read'); return function(t,k,v){ log.push('set ' + v); return true } }}); var p = new Proxy({}, h); var s = p.x + p.y; p.z = 3; return s + ' ' + log.join(',') })()"#,
         #"10 getter read,getter read,set getter read,set 3"#),
        (#"(function(){ var out = []; var vals = [1, 'str', {}, true, null, undefined, 0]; for (var i = 0; i < vals.length; i++) { var p = new Proxy({a: 1}, {get: vals[i], set: vals[i]}); try { out.push(String(p.a)) } catch (e) { out.push(e.constructor.name + ': ' + e.message) } try { p.a = 2; out.push('ok') } catch (e) { out.push(e.constructor.name + ': ' + e.message) } } return out.join(' | ') })()"#,
         #"TypeError: 'get' property of a Proxy's handler should be callable | TypeError: 'set' property of a Proxy's handler should be callable | TypeError: 'get' property of a Proxy's handler should be callable | TypeError: 'set' property of a Proxy's handler should be callable | TypeError: 'get' property of a Proxy's handler should be callable | TypeError: 'set' property of a Proxy's handler should be callable | TypeError: 'get' property of a Proxy's handler should be callable | TypeError: 'set' property of a Proxy's handler should be callable | 1 | ok | 1 | ok | TypeError: 'get' property of a Proxy's handler should be callable | TypeError: 'set' property of a Proxy's handler should be callable"#),
        (#"(function(){ var log = []; var inner = new Proxy({get: function(t,k){ return 'via-proxy-handler' }}, {get: function(t,k,r){ log.push('handler get ' + String(k)); return t[k] }}); var p = new Proxy({}, inner); var v = p.q; p.q = 1; return v + ' ' + log.join(',') })()"#,
         #"via-proxy-handler handler get get,handler get set,handler get getOwnPropertyDescriptor,handler get defineProperty"#),
        (#"(function(){ var t = {a: 3}; var p = new Proxy(t, {get: Reflect.get, set: Reflect.set, has: Reflect.has}); p.b = 4; return p.a + ',' + p.b + ',' + t.b + ',' + ('a' in p) + ',' + ('zz' in p) })()"#,
         #"3,4,4,true,false"#),
        (#"(function(){ var hobj = {k: 5}; var p = new Proxy({a: 3}, {get: function(t,k){ return this.k }.bind(hobj), set: function(t,k,v){ hobj.k = v; return true }.bind(null)}); var a = p.a; p.a = 9; return a + ',' + p.a })()"#,
         #"5,9"#),
        (#"(function(){ var arr = []; arr.get = function(t,k){ return 'array handler' }; var f = function(){}; f.get = function(t,k){ return 'function handler' }; return new Proxy({}, arr).x + ',' + new Proxy({}, f).x })()"#,
         #"array handler,function handler"#),
        (#"(function(){ 'use strict'; var p = new Proxy({}, {set: function(){ return false }}); try { p.a = 1; return 'no throw' } catch (e) { return e.constructor.name + ': ' + e.message } })()"#,
         #"TypeError: Proxy object's 'set' trap returned falsy value for property 'a'"#),
        (#"(function(){ var p = new Proxy({}, {set: function(){ return 0 }}); p.a = 1; var q = new Proxy({}, {set: function(){ return '' }}); return String(q.a = 5) })()"#,
         #"5"#),
        (#"(function(){ 'use strict'; var out = []; var vals = [1, 'x', {}, [], -0, NaN, null, undefined, '', 0n]; for (var i = 0; i < vals.length; i++) { var v = vals[i]; var p = new Proxy({}, {set: function(){ return v }}); try { p.a = 1; out.push('ok') } catch (e) { out.push('throw') } } return out.join(',') })()"#,
         #"ok,ok,ok,ok,throw,throw,throw,throw,throw,throw"#),
        (#"(function(){ var t = {}; Object.defineProperty(t, 'a', {value: 1}); Object.defineProperty(t, 'g', {get: undefined, set: undefined}); var p = new Proxy(t, {get: function(t,k){ return 2 }, set: function(){ return true }}); var out = []; try { out.push(p.a) } catch (e) { out.push(e.message) } try { out.push(p.g) } catch (e) { out.push(e.message) } try { p.a = 5; out.push('set ok') } catch (e) { out.push(e.message) } try { p.g = 5; out.push('set ok') } catch (e) { out.push(e.message) } try { p.a = 1; out.push('same value ok') } catch (e) { out.push(e.message) } return out.join(' | ') })()"#,
         #"Proxy handler's 'get' result of a non-configurable and non-writable property should be the same value as the target's property | Proxy handler's 'get' result of a non-configurable accessor property without a getter should be undefined | Proxy handler's 'set' on a non-configurable and non-writable property on 'target' should either return false or be the same value already on the 'target' | Proxy handler's 'set' method on a non-configurable accessor property without a setter should return false | same value ok"#),
        (#"(function(){ var t = {a: 1}; var p = new Proxy(t, {get: function(t,k){ Object.defineProperty(t, k, {value: 1, writable: false, configurable: false}); return 2 }}); try { return String(p.a) } catch (e) { return e.message } })()"#,
         #"Proxy handler's 'get' result of a non-configurable and non-writable property should be the same value as the target's property"#),
        (#"(function(){ var r = Proxy.revocable({a: 1}, {get: function(t,k){ r.revoke(); return t[k] }, set: function(t,k,v){ r.revoke(); t[k] = v; return true }}); var p = r.proxy; var out = [p.a]; try { p.a } catch (e) { out.push(e.message) } try { p.a = 1 } catch (e) { out.push(e.message) } return out.join(' | ') })()"#,
         #"1 | Proxy has already been revoked. No more operations are allowed to be performed on it | Proxy has already been revoked. No more operations are allowed to be performed on it"#),
        (#"(function(){ var t = {a: 1}; var h = {get: function(t,k){ delete h.get; h.set = function(t,k,v){ t[k] = v + 100; return true }; return 'first' }}; var p = new Proxy(t, h); var a = p.a; var b = p.a; p.a = 1; return a + ',' + b + ',' + t.a })()"#,
         #"first,1,101"#),
        (#"(function(){ var p = new Proxy({}, {get: function(t,k){ throw new RangeError('from get ' + k) }, set: function(t,k,v){ throw new RangeError('from set ' + k) }}); var out = []; try { p.a } catch (e) { out.push(e.message) } try { p.b = 1 } catch (e) { out.push(e.message) } return out.join(',') })()"#,
         #"from get a,from set b"#),
        (#"(function(){ var t = []; var p = new Proxy(t, {get: function(t,k){ return k === 'length' ? 'len trap' : t[k] }, set: function(t,k,v){ t[k] = v; return true }}); p.length = 3; return p.length + ',' + t.length })()"#,
         #"len trap,3"#),
        (#"(function(){ var log = []; var p = new Proxy({a: 1}, {get: function(t,k,r){ log.push(typeof k + ':' + String(k)); return t[k] }}); p.a; p[1]; p['2']; p[Symbol.iterator]; var o = {p: p}; o.p.a; return log.join(',') })()"#,
         #"string:a,string:1,string:2,symbol:Symbol(Symbol.iterator),string:a"#),
        (#"(function(){ var p = new Proxy({a: 1}, {get: function(t,k,r){ return r }}); var o = Object.create(p); return (o.a === o) + ',' + (p.a === p) + ',' + (Reflect.get(p, 'a', 5) === 5) })()"#,
         #"true,true,true"#),
        // (150 levels: a debug build's native stack ends near 204 nested trap activations on an 8 MB thread, fewer under XCTest)
        (#"(function(){ var n = 0; var p = new Proxy({}, {get: function(t,k){ n++; return n < 150 ? p.x + 1 : 0 }}); return String(p.x) })()"#,
         #"149"#),
        (#"(function(){ var p = new Proxy({}, {get: function(t,k){ return p.x }}); try { p.x; return 'no throw' } catch (e) { return e.constructor.name + ': ' + e.message } })()"#,
         #"RangeError: Maximum call stack size exceeded."#),
        (#"(function(){ var c = 0; var p = new Proxy({v: 1}, {get: function f(t,k){ c++; return t[k] }, set: function(t,k,v){ c += 10; t[k] = v; return true }}); function rd(o){ return o.v } function wr(o, x){ o.v = x } var plain = {v: 5}; var s = 0; for (var i = 0; i < 6; i++) { s += rd(i % 2 ? p : plain); wr(i % 2 ? p : plain, i) } return s + ',' + c + ',' + plain.v + ',' + p.v })()"#,
         #"12,33,4,5"#),
        (#"(function(){ var p = new Proxy({a: 1}, {get: function(a0, a1, a2, a3, a4){ return [typeof a0, a1, a2 === p, a3, a4, arguments.length].join('/') }}); return p.a })()"#,
         #"object/a/true///3"#),
        (#"(function(){ var p = new Proxy({n: 1}, {get: function(t,k){ return t[k] }, set: function(t,k,v){ t[k] = v; return true }}); p.n += 5; p.n++; ++p.n; p.n -= 1; return String(p.n) })()"#,
         #"7"#),
    ]

    func testFastLaneCases() {
        for (src, want) in Self.fastLaneCases {
            let v = cx.eval(source: src, filename: "case.js")
            if v.isException { XCTFail("\(src): threw \(pending())"); continue }
            XCTAssertEqual(justDisplay(v), want, src)
            cx.release(v)
        }
        // The same sources leave no payload records behind (target / handler / trap references are all released).
        for (src, _) in Self.fastLaneCases.prefix(8) { XCTAssertEqual(leakOf("return " + src), 0, src) }
    }

    // MARK: JS level

    func testJSCases() {
        var ran = 0, skipped: [String] = []
        for (src, want) in Self.jsCases {
            let v = cx.eval(source: src, filename: "case.js")
            if v.isException {
                let text = pending()
                if text.contains("Just: unsupported") { skipped.append(src); continue }
                XCTFail("\(src): threw \(text)"); continue
            }
            XCTAssertEqual(justDisplay(v), want, src)
            cx.release(v); ran += 1
        }
        print("ProxyReflectTests: \(ran) JS cases ran, \(skipped.count) skipped (compiler): \(skipped)")
        XCTAssertGreaterThanOrEqual(ran, 30)
    }

    // MARK: invariants through the internal methods (texts from jsc)

    /// Evaluates `js` (a proxy expression), runs `op` on it and returns the thrown "TypeError: ...".
    func throwsOn(_ js: String, file: StaticString = #filePath, line: UInt = #line, _ op: (UnsafeMutablePointer<JustObject>) -> Bool) -> String {
        let p = ev(js, file: file, line: line)
        defer { cx.release(p) }
        guard p.isObj else { return "" }
        let failed = op(p.objPtr)
        XCTAssertTrue(failed, "did not fail: \(js)", file: file, line: line)
        return justHasException(h) ? pending() : "(no exception)"
    }
    func te(_ s: String) -> String { "TypeError: " + s }

    func testGetSetHasDeleteInvariants() {
        XCTAssertEqual(throwsOn("new Proxy(Object.freeze({a:1}), {get: function(){ return 2 }})") { justGet(h, $0, a("a")).isException },
                       te(JustProxyText.getNonWritable))
        // accessor without getter (non-configurable) on the target
        let t = cx.makeObject()
        let setter = ev("(function(v){})")
        XCTAssertEqual(justDefineAccessor(h, t.objPtr, a("a"), getter: .undefined, setter: setter, flags: 0), 1)
        let hd = ev("({get: function(){ return 2 }, set: function(){ return true }})")
        let p = justProxyCreate(h, t, hd)
        XCTAssertTrue(justGet(h, p.objPtr, a("a")).isException)
        XCTAssertEqual(pending(), te(JustProxyText.getNoGetter))
        let t2 = cx.makeObject()
        XCTAssertEqual(justDefineAccessor(h, t2.objPtr, a("a"), getter: ev("(function(){ return 1 })"), setter: .undefined, flags: 0), 1)
        let p2 = justProxyCreate(h, t2, hd)
        XCTAssertEqual(justSet(h, p2.objPtr, a("a"), .int(1), flags: JP.throwFlag), -1)
        XCTAssertEqual(pending(), te(JustProxyText.setNoSetter))
        cx.release(p); cx.release(p2); cx.release(hd); cx.release(t); cx.release(t2)

        XCTAssertEqual(throwsOn("new Proxy(Object.freeze({a:1}), {set: function(){ return true }})") {
            justSet(h, $0, a("a"), .int(2), flags: JP.throwFlag) < 0 }, te(JustProxyText.setNonWritable))
        XCTAssertEqual(throwsOn("new Proxy({}, {set: function(){ return false }})") {
            justSet(h, $0, a("qq"), .int(2), flags: JP.throwFlag) < 0 }, te(captured("tmpl.proxy.setFalsy")))
        // sloppy: false without a throw
        let ps = ev("new Proxy({}, {set: function(){ return false }})")
        XCTAssertEqual(justSet(h, ps.objPtr, a("x"), .int(2), flags: 0), 0)
        XCTAssertFalse(justHasException(h)); cx.release(ps)
        XCTAssertEqual(throwsOn("new Proxy(Object.freeze({a:1}), {has: function(){ return false }})") { justHas(h, $0, a("a")) < 0 },
                       te(JustProxyText.hasNonConfig))
        XCTAssertEqual(throwsOn("new Proxy(Object.preventExtensions({a:1}), {has: function(){ return false }})") { justHas(h, $0, a("a")) < 0 },
                       te(JustProxyText.hasNonExt))
        XCTAssertEqual(throwsOn("new Proxy(Object.freeze({a:1}), {deleteProperty: function(){ return true }})") { justDelete(h, $0, a("a")) < 0 },
                       te(JustProxyText.deleteNonConfig))
        XCTAssertEqual(throwsOn("new Proxy(Object.preventExtensions({a:1}), {deleteProperty: function(){ return true }})") { justDelete(h, $0, a("a")) < 0 },
                       te(JustProxyText.deleteNonExt))
        // false trap result under throwFlag: the generic text (jsc's)
        XCTAssertEqual(throwsOn("new Proxy({}, {deleteProperty: function(){ return false }})") { justDelete(h, $0, a("a"), flags: JP.throwFlag) < 0 },
                       te(justMsgText(.deleteFailed).description))
    }

    func testDescriptorInvariants() {
        func gopd(_ js: String) -> String { throwsOn(js) { justGetOwn(h, $0, a("a"), nil) < 0 } }
        XCTAssertEqual(gopd("new Proxy({}, {getOwnPropertyDescriptor: function(){ return 1 }})"), te(JustProxyText.gopdBadResult))
        XCTAssertEqual(gopd("new Proxy(Object.freeze({a:1}), {getOwnPropertyDescriptor: function(){}})"), te(JustProxyText.gopdUndefNonConfig))
        XCTAssertEqual(gopd("new Proxy(Object.preventExtensions({a:1}), {getOwnPropertyDescriptor: function(){}})"), te(JustProxyText.gopdUndefNonExt))
        XCTAssertEqual(gopd("new Proxy(Object.freeze({a:1}), {getOwnPropertyDescriptor: function(){ return {value: 2, configurable: false} }})"),
                       te(JustProxyText.gopdIncompatible))
        XCTAssertEqual(gopd("new Proxy(Object.preventExtensions({}), {getOwnPropertyDescriptor: function(){ return {value: 1, configurable: true} }})"),
                       te(JustProxyText.gopdIncompatible))
        XCTAssertEqual(gopd("new Proxy({}, {getOwnPropertyDescriptor: function(){ return {value: 2, configurable: false} }})"), te(JustProxyText.gopdNonConfig))
        XCTAssertEqual(gopd("new Proxy(Object.seal({a:1}), {getOwnPropertyDescriptor: function(){ return {value: 1, configurable: false, writable: false, enumerable: true} }})"),
                       te(JustProxyText.gopdNonWritable))
        XCTAssertEqual(throwsOn("new Proxy({}, {getOwnPropertyDescriptor: 1})") { justGetOwn(h, $0, a("a"), nil) < 0 },
                       te(captured("tmpl.proxy.trapNotCallable")))
        // a valid trap result comes back completed (all fields)
        let p = ev("new Proxy({}, {getOwnPropertyDescriptor: function(){ return {value: 3, configurable: true} }})")
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, p.objPtr, a("a"), &d), 1)
        XCTAssertEqual(d.value.int32, 3)
        XCTAssertEqual(d.flags & (JP.hasWritable | JP.hasEnumerable | JP.hasConfigurable | JP.hasValue),
                       JP.hasWritable | JP.hasEnumerable | JP.hasConfigurable | JP.hasValue)
        XCTAssertEqual(d.flags & JP.cwe, JP.configurable)
        justFreePropDesc(h, &d); cx.release(p)

        func def(_ js: String, _ desc: JustPropDesc) -> String {
            var dd = desc
            return throwsOn(js) { justDefine(h, $0, a("a"), &dd, flags: JP.throwFlag) < 0 }
        }
        let v1 = JustPropDesc(value: .int(1), flags: JP.hasValue)
        let v1nc = JustPropDesc(value: .int(1), flags: JP.hasValue | JP.hasConfigurable)
        XCTAssertEqual(def("new Proxy({}, {defineProperty: function(){ return false }})", v1), te(JustProxyText.defineFalsy("a")))
        XCTAssertEqual(def("new Proxy(Object.preventExtensions({}), {defineProperty: function(){ return true }})", v1), te(JustProxyText.defNonExt))
        XCTAssertEqual(def("new Proxy({}, {defineProperty: function(){ return true }})", v1nc), te(JustProxyText.defNonConfigMissing))
        XCTAssertEqual(def("new Proxy(Object.freeze({a:1}), {defineProperty: function(){ return true }})", JustPropDesc(value: .int(2), flags: JP.hasValue)),
                       te(JustProxyText.defIncompatible))
        XCTAssertEqual(def("new Proxy({a:1}, {defineProperty: function(){ return true }})", v1nc), te(JustProxyText.defNonConfigTargetConfig))
        XCTAssertEqual(def("new Proxy(Object.seal({a:1}), {defineProperty: function(){ return true }})",
                           JustPropDesc(value: .int(1), flags: JP.hasValue | JP.hasConfigurable | JP.hasWritable)), te(JustProxyText.defNonWritable))
        // without throwFlag a false trap is just 0
        let pf = ev("new Proxy({}, {defineProperty: function(){ return false }})")
        var dv = v1
        XCTAssertEqual(justDefine(h, pf.objPtr, a("a"), &dv, flags: 0), 0)
        XCTAssertFalse(justHasException(h)); cx.release(pf)
    }

    func testPrototypeAndExtensibilityInvariants() {
        XCTAssertEqual(throwsOn("new Proxy({}, {getPrototypeOf: function(){ return 1 }})") { justGetPrototypeOf(h, $0).isException }, te(JustProxyText.gpoBadResult))
        XCTAssertEqual(throwsOn("new Proxy(Object.preventExtensions({}), {getPrototypeOf: function(){ return null }})") { justGetPrototypeOf(h, $0).isException },
                       te(JustProxyText.gpoNonExt))
        XCTAssertEqual(throwsOn("new Proxy({}, {setPrototypeOf: function(){ return false }})") { justSetPrototypeOf(h, $0, .null, throwOnFail: true) < 0 },
                       te(JustProxyText.spoFalse))
        XCTAssertEqual(throwsOn("new Proxy(Object.preventExtensions({}), {setPrototypeOf: function(){ return true }})") { justSetPrototypeOf(h, $0, .null, throwOnFail: false) < 0 },
                       te(JustProxyText.spoNonExt))
        XCTAssertEqual(throwsOn("new Proxy({}, {isExtensible: function(){ return false }})") { justIsExtensible(h, $0) < 0 }, te(JustProxyText.isExtFalse))
        XCTAssertEqual(throwsOn("new Proxy(Object.preventExtensions({}), {isExtensible: function(){ return true }})") { justIsExtensible(h, $0) < 0 }, te(JustProxyText.isExtTrue))
        XCTAssertEqual(throwsOn("new Proxy({}, {preventExtensions: function(){ return true }})") { justPreventExtensions(h, $0) < 0 }, te(JustProxyText.prevExtTrue))
        XCTAssertEqual(throwsOn("var r = Proxy.revocable({}, {}); r.revoke(); r.proxy") { justGetPrototypeOf(h, $0).isException }, te(JustProxyText.revoked))
        // Reflect.setPrototypeOf answers false instead of throwing
        let p = ev("new Proxy({}, {setPrototypeOf: function(){ return false }})")
        XCTAssertEqual(justSetPrototypeOf(h, p.objPtr, .null, throwOnFail: false), 0)
        XCTAssertFalse(justHasException(h)); cx.release(p)
    }

    func keys(_ p: UnsafeMutablePointer<JustObject>, _ f: JustKeyFilter = [.strings, .symbols]) -> [String]? {
        var l = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(h, &l) }
        guard justOwnKeys(h, p, f, &l) else { return nil }
        return (0..<l.count).map { justAtomToSwiftString(h, justToPropertyKey(h, l.ptr![$0])) }
    }

    func testOwnKeys() {
        // order is the trap's; the getter of length/indices goes through [[Get]]
        let arr = cx.makeArray([cx.string("b"), cx.string("a"), cx.string("c")])
        let hd = cx.makeObject()
        let f = ev("(function(k){ return function(){ return k } })")
        let trap = cx.call(f, this: .undefined, args: [arr])
        cx.set(hd, "ownKeys", trap)
        let p = justProxyCreate(h, ev("({a:1, b:2})"), hd)
        XCTAssertEqual(keys(p.objPtr), ["b", "a", "c"])
        XCTAssertEqual(keys(p.objPtr, [.strings, .enumerableOnly]), ["b", "a"])      // c: no own property on the target
        cx.release(p); cx.release(hd); cx.release(f); cx.release(arr)

        func ownKeysThrows(_ target: String, _ list: [String]) -> String {
            let la = cx.makeArray(list.map { cx.string($0) })
            let f = ev("(function(k){ return {ownKeys: function(){ return k }} })")
            let hd = cx.call(f, this: .undefined, args: [la])
            let p = justProxyCreate(h, ev(target), hd)
            defer { cx.release(p); cx.release(hd); cx.release(f); cx.release(la) }
            XCTAssertNil(keys(p.objPtr))
            return pending()
        }
        XCTAssertEqual(ownKeysThrows("({})", ["a", "a"]), te(JustProxyText.ownKeysDuplicate))
        XCTAssertEqual(ownKeysThrows("Object.freeze({qn:1})", []), te(captured("tmpl.proxy.ownKeysNonConfig")))
        XCTAssertEqual(ownKeysThrows("Object.preventExtensions({qc:1})", []), te(captured("tmpl.proxy.ownKeysConfig")))
        XCTAssertEqual(ownKeysThrows("Object.preventExtensions({a:1})", ["a", "b"]), te(JustProxyText.ownKeysExtra))
        XCTAssertEqual(throwsOn("new Proxy({}, {ownKeys: function(){ return 1 }})") { keys($0) == nil }, te(JustProxyText.ownKeysNotObject))
        XCTAssertEqual(throwsOn("new Proxy({}, {ownKeys: function(){ return {length: 1, 0: 1} }})") { keys($0) == nil }, te(JustProxyText.ownKeysBadElement))
        XCTAssertEqual(throwsOn("new Proxy({}, {ownKeys: function(){ return {length: 1000000000} }})") { keys($0) == nil }, te(JustProxyText.ownKeysBadElement))
        // non-extensible target, exact key set: fine
        XCTAssertEqual(ownKeysOK("Object.freeze({a:1, b:2})", ["b", "a"]), ["b", "a"])
        // symbols pass through and are filtered by justOwnKeys
        let sym = ev("Symbol()"), so = cx.makeObject()
        XCTAssertEqual(justDefineValue(h, so.objPtr, justToPropertyKey(h, sym), .int(1), flags: JP.cwe), 1)
        let sp = justProxyCreate(h, so, cx.makeObject())
        XCTAssertEqual(keys(sp.objPtr, [.symbols])?.count, 1)
        XCTAssertEqual(keys(sp.objPtr, [.strings])?.count, 0)
        for v in [sym, so, sp] { cx.release(v) }
    }
    func ownKeysOK(_ target: String, _ list: [String]) -> [String]? {
        let la = cx.makeArray(list.map { cx.string($0) })
        let f = ev("(function(k){ return {ownKeys: function(){ return k }} })")
        let hd = cx.call(f, this: .undefined, args: [la])
        let p = justProxyCreate(h, ev(target), hd)
        defer { cx.release(p); cx.release(hd); cx.release(f); cx.release(la) }
        return keys(p.objPtr)
    }

    func testCallConstructAndCreate() {
        let fp = ev("new Proxy(function(){ return 1 }, {})")
        XCTAssertTrue(justIsCallable(h, fp)); XCTAssertTrue(justIsConstructor(h, fp))
        XCTAssertEqual(justTypeofKind(h, fp), .function)
        let op = ev("new Proxy({}, {})")
        XCTAssertFalse(justIsCallable(h, op)); XCTAssertFalse(justIsConstructor(h, op))
        XCTAssertEqual(justTypeofKind(h, op), .object)
        let ap = ev("new Proxy(() => 1, {})")
        XCTAssertTrue(justIsCallable(h, ap)); XCTAssertFalse(justIsConstructor(h, ap))
        XCTAssertTrue(justCall(h, op, .undefined, nil, 0).isException)
        XCTAssertTrue(pending().hasSuffix("is not a function"))
        // a revoked function proxy stays callable (typeof function) but every operation throws
        let r = ev("var r = Proxy.revocable(function(){}, {}); r.revoke(); r.proxy")
        XCTAssertEqual(justTypeofKind(h, r), .function)
        XCTAssertTrue(justCall(h, r, .undefined, nil, 0).isException)
        XCTAssertEqual(pending(), te(JustProxyText.revoked))
        XCTAssertTrue(justConstruct(h, r, newTarget: r, nil, 0).isException)
        XCTAssertEqual(pending(), te(JustProxyText.revoked))
        let cp = ev("new Proxy(function(){}, {construct: function(){ return 1 }})")
        XCTAssertTrue(justConstruct(h, cp, newTarget: cp, nil, 0).isException)
        XCTAssertEqual(pending(), te(JustProxyText.constructNotObject))
        let nc = ev("new Proxy(function(){}, {apply: 1})")
        XCTAssertTrue(justCall(h, nc, .undefined, nil, 0).isException)
        XCTAssertEqual(pending(), te(JustProxyText.trapNotCallable("apply")))
        for v in [fp, op, ap, r, cp, nc] { cx.release(v) }

        // ProxyCreate / constructor errors (jsc texts); revoked target/handler accepted (spec; jsc differs)
        let ctor = cx.get(cx.global, "Proxy")
        XCTAssertTrue(cx.call(ctor, this: .undefined, args: [cx.makeObject(), cx.makeObject()]).isException)
        XCTAssertEqual(pending(), te(captured("rt.proxy.ctorNoNew")))
        XCTAssertTrue(cx.construct(ctor, args: [.int(1), cx.makeObject()]).isException)
        XCTAssertEqual(pending(), te(captured("rt.proxyTarget")))
        XCTAssertTrue(cx.construct(ctor, args: [cx.makeObject(), .null]).isException)
        XCTAssertEqual(pending(), te(captured("rt.proxyHandler")))
        let rv = ev("var r = Proxy.revocable({}, {}); r.revoke(); r.proxy")
        let ok = cx.construct(ctor, args: [rv, rv])
        XCTAssertFalse(ok.isException)
        cx.release(ok); cx.release(rv); cx.release(ctor)
    }

    func testIsArrayAndRevocable() {
        let pa = justProxyCreate(h, cx.makeArray(), cx.makeObject())
        let ppa = justProxyCreate(h, pa, cx.makeObject())
        XCTAssertEqual(justIsArray(h, ppa), 1)
        XCTAssertEqual(justIsArray(h, justProxyCreate(h, cx.makeObject(), cx.makeObject())), 0)
        cx.release(ppa); cx.release(pa)
        let r = cx.call(ev("(function(t){ return Proxy.revocable(t, {}) })"), this: .undefined, args: [cx.makeArray()])
        let revoke = cx.get(r, "revoke"), proxy = cx.get(r, "proxy")
        XCTAssertEqual(cx.string(of: cx.get(revoke, "name")), "")
        XCTAssertEqual(keys(r.objPtr), ["proxy", "revoke"])
        XCTAssertEqual(keys(revoke.objPtr), ["length", "name"])
        XCTAssertTrue(cx.call(revoke).isUndefined)
        XCTAssertTrue(cx.call(revoke).isUndefined)                      // idempotent
        XCTAssertEqual(justIsArray(h, proxy), -1)
        XCTAssertEqual(pending(), te(JustProxyText.revoked))
        for v in [r, revoke, proxy] { cx.release(v) }
    }

    func testReflectErrorsThroughNatives() {
        let reflect = cx.get(cx.global, "Reflect")
        defer { cx.release(reflect) }
        func call(_ m: String, _ args: [JustValue]) -> String {
            let f = cx.get(reflect, m); defer { cx.release(f) }
            let v = cx.call(f, this: .undefined, args: args)
            XCTAssertTrue(v.isException, m)
            return pending()
        }
        for m in ["defineProperty", "deleteProperty", "get", "getOwnPropertyDescriptor", "getPrototypeOf", "has", "isExtensible",
                  "ownKeys", "preventExtensions", "set", "setPrototypeOf"] {
            XCTAssertEqual(call(m, [.int(1)]), te(JustReflectText.firstNotObject(m)))
        }
        XCTAssertEqual(call("apply", [.int(1)]), te(captured("rt.reflect.applyNotCallable")))
        let fn = ev("(function(){})")
        XCTAssertEqual(call("apply", [fn, .null, .int(1)]), te(captured("rt.reflect.applyArgs")))
        XCTAssertEqual(call("construct", [fn, .int(1)]), te(captured("rt.reflect.constructArgs")))
        XCTAssertEqual(call("construct", [fn, cx.makeArray(), .undefined]), te(captured("rt.reflect.constructNewTarget")))
        XCTAssertEqual(call("setPrototypeOf", [cx.makeObject(), .int(1)]), te(captured("rt.reflect.setProtoProto")))
        XCTAssertEqual(call("defineProperty", [cx.makeObject(), cx.string("a"), .int(1)]), te(justMsgText(.descriptorNotObject).description))
        let big = cx.makeObject(); cx.set(big, "length", .int(1_000_000))
        XCTAssertEqual(call("apply", [fn, .null, big]), "RangeError: " + captured("rt.reflect.applyHuge"))
        cx.release(fn); cx.release(big)
        // receivers
        let get = cx.get(reflect, "get"), set = cx.get(reflect, "set")
        let o = ev("({})")
        let g = ev("(function(){ return this })")
        XCTAssertTrue(cx.defineAccessor(o, "a", getter: g, setter: .undefined))
        let other = cx.makeObject()       // (a primitive receiver needs the VM's sloppy-this boxing: unsupported yet)
        let r7 = cx.call(get, this: .undefined, args: [o, cx.string("a"), other])
        XCTAssertEqual(r7.bits, other.bits)
        cx.release(r7); cx.release(other)
        let target = cx.makeObject(), recv = cx.makeObject()
        let ok = cx.call(set, this: .undefined, args: [target, cx.string("x"), .int(3), recv])
        XCTAssertEqual(ok.bits, JustValue.trueValue.bits)
        let rx = cx.get(recv, "x"), tx = cx.get(target, "x")
        XCTAssertEqual(rx.int32, 3); XCTAssertTrue(tx.isUndefined)
        for v in [get, set, o, g, target, recv] { cx.release(v) }
    }

    /// Payload records left after running `src` inside a function (globals are not finalized by teardown, a
    /// pre-existing CORE-11 behaviour: `var m = new Map()` at top level shows it too) and a cycle collection.
    func leakOf(_ src: String) -> Int {
        let before = justPayloadLive
        let rt2 = JustRuntime(), c2 = rt2.newContext()
        let v = c2.eval(source: "(function(){ " + src + " })()", filename: "t.js")
        if v.isException { XCTFail("\(src): threw"); _ = c2.takeException() } else { c2.release(v) }
        _ = rt2.collectGarbage()
        rt2.teardown()
        return justPayloadLive - before
    }

    func testRevocationDuringTrapAndLeaks() {
        // the trap revokes its own proxy: the op holds target/handler, finishes, later ops throw
        let v = ev("(function(){ var r; var h = {get: function(t,k){ r.revoke(); return 9 }}; r = Proxy.revocable({}, h); var x = r.proxy.a; var e = 0; try { r.proxy.a } catch(z) { e = 1 } return x * 10 + e })()")
        XCTAssertEqual(justDisplay(v), "91"); cx.release(v)
        for src in ["new Proxy({}, {})", "Proxy.revocable({}, {})", "var r = Proxy.revocable({}, {}); r.revoke()",
                    "var p = new Proxy({a:1}, {get: function(t,k,r){ return Reflect.get(t,k,r) }}); return p.a",
                    "var p = new Proxy(new Proxy({a:1}, {}), {}); Reflect.ownKeys(p); Object.keys(p); Object.getOwnPropertyDescriptor(p, 1)",
                    "Reflect.apply(Math.max, null, {length: 2, 0: 1, 1: 2})",
                    "var r; var h = {get: function(t,k){ r.revoke(); return 9 }}; r = Proxy.revocable({}, h); return r.proxy.a",
                    "var f = new Proxy(function(a){ return a }, {apply: function(t, th, args){ return args.length }}); return f(1, 2)",
                    "var r = Proxy.revocable({}, {}); var x = 0; try { r.revoke(); r.proxy.a } catch (e) { x = 1 } return x"] {
            XCTAssertEqual(leakOf(src), 0, src)
        }
    }
}
