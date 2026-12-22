// StructuredCloneTests — BRG-16. HTML structured serialization (Builtins/StructuredClone.swift): the global
// structuredClone(value, {transfer}), the WPT html/infrastructure/safe-passing-of-structured-data battery
// (structured-clone-battery-of-tests.js, -with-transferables.js) ported as Swift cases, postMessage over the same
// serializer (MessagePort / BroadcastChannel), History state (ForStorage) and User Timing detail, texts (JeffJS:
// "The object can not be cloned.", "Duplicate transferable", "Not enough arguments"), exposure and leaks.

import XCTest
@testable import Just

final class StructuredCloneTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!

    override func setUp() { makeRuntime() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func makeRuntime(scope: JustGlobalScope = .window) {
        var o = JustOptions(); o.globalScope = scope
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        rt.clock = JustManualClock(now: 1000)
        ctx.installTimers(lazy: true)
        _ = ctx.eval(source: "var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
    }

    @discardableResult
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    private func sync(_ body: String) -> String {
        run("(function(){ try { var r = (function(){\(body)})(); return 'OK ' + String(r) } catch (e) { return (e && e.name) + ': ' + (e && e.message) } })()")
    }
    private func probe(_ body: String) -> String {
        run("log = []")
        let r = run("(function(){ try { (function(){\(body)})() } catch (e) { L('sync ' + e) } })()")
        XCTAssertFalse(r.hasPrefix("THROW"), r)
        ctx.drainMicrotasks()
        rt.runLoop()
        return run("log.join(',')")
    }
    private func check(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (body, expected) in cases {
            XCTAssertEqual(sync(body), expected, body, file: file, line: line)
        }
    }

    // MARK: Shape and texts

    func testShapeAndTexts() {
        check([
            ("return [typeof structuredClone, structuredClone.length, structuredClone.name].join()", "OK function,1,structuredClone"),
            ("return JSON.stringify(Object.getOwnPropertyDescriptor(globalThis, 'structuredClone'), ['writable','enumerable','configurable'])",
             "OK {\"writable\":true,\"enumerable\":true,\"configurable\":true}"),
            ("structuredClone()", "TypeError: Not enough arguments"),
            ("structuredClone(function(){})", "DataCloneError: The object can not be cloned."),
            ("try { structuredClone(Symbol()) } catch (e) { return [e instanceof DOMException, e.code].join() }", "OK true,25"),
            ("var b = new ArrayBuffer(1); structuredClone(1, {transfer: [b, b]})", "DataCloneError: Duplicate transferable"),
            ("structuredClone(1, {transfer: [{}]})", "DataCloneError: The object can not be cloned."),
            ("structuredClone(1, {transfer: 5})", "TypeError: Value is not a sequence"),
            ("structuredClone.call({}, 1)", "TypeError: Can only call Window.structuredClone on instances of Window"),
            ("return structuredClone.call(undefined, 7)", "OK 7"),
            ("return structuredClone(3, null)", "OK 3"),
        ])
    }

    // MARK: WPT battery (structured-clone-battery-of-tests.js)

    func testPrimitives() {
        check([
            ("return structuredClone(undefined) === undefined", "OK true"),
            ("return structuredClone(null) === null", "OK true"),
            ("return [structuredClone(true), structuredClone(false)].join()", "OK true,false"),
            ("return ['', 'this is a sample string', 'null(\\0)'].every(function(s){ return structuredClone(s) === s })", "OK true"),
            ("return ['\\uD800', '\\uDC00', 'a\\uD800b', '\\uDBFF\\uDFFF', '\\uFFFE'].every(function(s){ return structuredClone(s) === s })", "OK true"),
            ("return [0.2, 0, 1/0, -1/0, Number.MAX_VALUE, Number.MIN_VALUE, 2147483647, -2147483648].every(function(n){ return structuredClone(n) === n })", "OK true"),
            ("return 1/structuredClone(-0)", "OK -Infinity"),
            ("var n = structuredClone(NaN); return n !== n", "OK true"),
            ("return [-1n, 0n, 1n, 2n**100n, -(2n**64n)].every(function(n){ return structuredClone(n) === n })", "OK true"),
        ])
    }

    func testBoxedAndDates() {
        check([
            ("var c = structuredClone(new Boolean(true)); return [typeof c, c instanceof Boolean, c.valueOf()].join()", "OK object,true,true"),
            ("var c = structuredClone(new Boolean(false)); return c.valueOf()", "OK false"),
            ("var c = structuredClone(new String('abc')); return [c instanceof String, c.valueOf(), c.length, c[1]].join()", "OK true,abc,3,b"),
            ("var c = structuredClone(new String('\\uD800')); return c.valueOf() === '\\uD800'", "OK true"),
            ("var c = structuredClone(new Number(-0)); return [c instanceof Number, 1/c.valueOf()].join()", "OK true,-Infinity"),
            ("var c = structuredClone(new Number(NaN)); return isNaN(c.valueOf())", "OK true"),
            ("var c = structuredClone(Object(12n)); return [typeof c, c.valueOf() === 12n].join()", "OK object,true"),
            ("var d = new Date(1e13); var c = structuredClone(d); return [c instanceof Date, c !== d, c.getTime()].join()", "OK true,true,10000000000000"),
            ("var d = new Date(-1e13); return structuredClone(d).getTime()", "OK -10000000000000"),
            ("return isNaN(structuredClone(new Date(NaN)).getTime())", "OK true"),
        ])
    }

    func testRegExp() {
        check([
            ("var r = structuredClone(/abc/); return [r instanceof RegExp, r.source, r.flags].join()", "OK true,abc,"),
            ("var r = structuredClone(/abc/gimsuyd); return r.flags", "OK dgimsuy"),
            ("var r = structuredClone(/[\\u{1F600}]/v); return [r.unicodeSets, r.source].join()", "OK true,[\\u{1F600}]"),
            ("var r = /a/g; r.lastIndex = 5; return structuredClone(r).lastIndex", "OK 0"),
            ("var r = /a/; r.foo = 1; return structuredClone(r).foo", "OK undefined"),
            ("var r = structuredClone(new RegExp('\\n')); return r.source", "OK \\n"),
        ])
    }

    func testBuffersAndViews() {
        check([
            ("var b = new Uint8Array([1,2,3]).buffer; var c = structuredClone(b); return [c instanceof ArrayBuffer, c !== b, c.byteLength, new Uint8Array(c)[2], b.byteLength].join()", "OK true,true,3,3,3"),
            ("var b = new ArrayBuffer(4, {maxByteLength: 16}); var c = structuredClone(b); return [c.resizable, c.maxByteLength, c.byteLength].join()", "OK true,16,4"),
            ("var names = ['Int8Array','Uint8Array','Uint8ClampedArray','Int16Array','Uint16Array','Int32Array','Uint32Array','Float16Array','Float32Array','Float64Array','BigInt64Array','BigUint64Array']; return names.map(function(n){ var C = globalThis[n]; var a = new C(4); a[1] = n.indexOf('Big') === 0 ? 5n : 5; var c = structuredClone(a); return c.constructor === C && c.length === 4 && c[1] == 5 && c !== a }).join()",
             "OK true,true,true,true,true,true,true,true,true,true,true,true"),
            ("var b = new ArrayBuffer(8); var a = new Uint8Array(b, 2, 3), d = new DataView(b, 1, 4); var c = structuredClone({a: a, d: d}); return [c.a.buffer === c.d.buffer, c.a.byteOffset, c.a.length, c.d.byteOffset, c.d.byteLength, c.a.buffer.byteLength].join()",
             "OK true,2,3,1,4,8"),
            ("var b = new ArrayBuffer(8, {maxByteLength: 16}); var t = new Uint8Array(b, 2); var c = structuredClone(t); c.buffer.resize(12); return [c.length, t.length].join()", "OK 10,6"),
            ("var b = new ArrayBuffer(8, {maxByteLength: 16}); var d = new DataView(b, 4); var c = structuredClone(d); c.buffer.resize(16); return c.byteLength", "OK 12"),
            ("var b = new ArrayBuffer(4); b.transfer(); structuredClone(b)", "DataCloneError: The object can not be cloned."),
            ("var b = new ArrayBuffer(4); var t = new Uint8Array(b); b.transfer(); structuredClone(t)", "DataCloneError: The object can not be cloned."),
            ("var b = new ArrayBuffer(8, {maxByteLength: 8}); var t = new Uint8Array(b, 4, 4); b.resize(2); structuredClone(t)", "DataCloneError: The object can not be cloned."),
            ("structuredClone(new SharedArrayBuffer(4))", "DataCloneError: The object can not be cloned."),
            ("structuredClone(new Uint8Array(new SharedArrayBuffer(4)))", "DataCloneError: The object can not be cloned."),
            ("var b = new ArrayBuffer(4); var c = structuredClone([b, b]); return c[0] === c[1]", "OK true"),
        ])
    }

    func testMapSet() {
        check([
            ("var m = new Map([[1, 'a'], ['k', {x: 1}]]); var c = structuredClone(m); return [c instanceof Map, c !== m, c.size, c.get(1), c.get('k').x].join()", "OK true,true,2,a,1"),
            ("var o = {}; var m = new Map([[o, o]]); var c = structuredClone(m); var k = c.keys().next().value; return [k === c.get(k), k !== o].join()", "OK true,true"),
            ("var s = new Set([1, 'b', NaN]); var c = structuredClone(s); return [c instanceof Set, c.size, c.has(NaN), Array.from(c).join('|')].join()", "OK true,3,true,1|b|NaN"),
            ("var m = new Map(); m.set(m, m); var c = structuredClone(m); return [c.get(c) === c, c.has(c)].join()", "OK true,true"),
            // entries are copied before any is serialized: a getter adding entries does not add to the clone
            ("var m = new Map(); m.set(1, {get x(){ m.set(2, 2); return 'x' }}); var c = structuredClone(m); return [c.size, c.get(1).x, m.size].join()", "OK 1,x,2"),
            ("var m = new Map([[1, 2]]); m.foo = 1; return structuredClone(m).foo", "OK undefined"),
        ])
    }

    func testErrors() {
        check([
            ("var names = ['Error','EvalError','RangeError','ReferenceError','SyntaxError','TypeError','URIError']; return names.map(function(n){ var e = new globalThis[n]('msg'); var c = structuredClone(e); return Object.getPrototypeOf(c) === globalThis[n].prototype && c.message === 'msg' && c.name === n }).join()",
             "OK true,true,true,true,true,true,true"),
            ("var c = structuredClone(new Error()); return [c instanceof Error, Object.prototype.hasOwnProperty.call(c, 'message')].join()", "OK true,false"),
            ("var e = new TypeError('m'); e.name = 'Foo'; var c = structuredClone(e); return [Object.getPrototypeOf(c) === Error.prototype, c.name, c.message].join()", "OK true,Error,m"),
            ("var e = new Error('m'); e.name = 'RangeError'; return Object.getPrototypeOf(structuredClone(e)) === RangeError.prototype", "OK true"),
            ("var e = new Error(); e.message = 12; var c = structuredClone(e); return [typeof c.message, c.message].join()", "OK string,12"),
            ("var e = new Error('m'); Object.defineProperty(e, 'message', {get: function(){ return 'g' }}); return Object.prototype.hasOwnProperty.call(structuredClone(e), 'message')", "OK false"),
            ("var c = structuredClone(new Error('m')); return [Object.getOwnPropertyDescriptor(c, 'message').enumerable, Object.getOwnPropertyDescriptor(c, 'message').writable].join()", "OK false,true"),
            ("var e = new Error('m'); e.foo = 1; return structuredClone(e).foo", "OK undefined"),
            ("var e = new Error('m'); var s = e.stack; return structuredClone(e).stack === s", "OK true"),
            ("var c = structuredClone(new AggregateError([], 'a')); return [Object.getPrototypeOf(c) === Error.prototype, c.message].join()", "OK true,a"),
            ("var e = new Error('m'); Object.defineProperty(e, 'name', {get: function(){ throw new RangeError('boom') }}); structuredClone(e)", "RangeError: boom"),
        ])
    }

    func testArraysAndObjects() {
        check([
            ("var a = [1, 'x', null]; var c = structuredClone(a); return [Array.isArray(c), c !== a, c.join('|')].join()", "OK true,true,1|x|"),
            ("var c = structuredClone([1, , 3]); return [c.length, 1 in c, c[2]].join()", "OK 3,false,3"),
            ("var a = []; a.length = 5; var c = structuredClone(a); return [c.length, Object.keys(c).length].join()", "OK 5,0"),
            ("var a = [1]; a.foo = 'bar'; var c = structuredClone(a); return [c.foo, c.length].join()", "OK bar,1"),
            ("var a = []; a[4294967294] = 'last'; var c = structuredClone(a); return [c.length, c[4294967294]].join()", "OK 4294967295,last"),
            ("var a = [1]; a.push(a); var c = structuredClone(a); return c[1] === c", "OK true"),
            ("var o = {a: 1, b: {c: 'd'}}; var c = structuredClone(o); return [c !== o, c.b !== o.b, c.a, c.b.c].join()", "OK true,true,1,d"),
            ("var o = {}; o.self = o; var c = structuredClone(o); return [c.self === c, c !== o].join()", "OK true,true"),
            ("var x = {}; var c = structuredClone({a: x, b: x}); return c.a === c.b", "OK true"),
            ("return Object.keys(structuredClone({b: 1, a: 2, 1: 3, 0: 4})).join()", "OK 0,1,b,a"),
            ("var o = {}; Object.defineProperty(o, 'h', {value: 1, enumerable: false}); return 'h' in structuredClone(o)", "OK false"),
            ("var o = {}; o[Symbol('s')] = 1; return Object.getOwnPropertySymbols(structuredClone(o)).length", "OK 0"),
            ("var p = {inherited: 1}; var o = Object.create(p); o.own = 2; var c = structuredClone(o); return [c.inherited, c.own, Object.getPrototypeOf(c) === Object.prototype].join()", "OK ,2,true"),
            ("class K { constructor(){ this.v = 1 } }; var c = structuredClone(new K()); return [c instanceof K, c.v, Object.getPrototypeOf(c) === Object.prototype].join()", "OK false,1,true"),
            ("var c = structuredClone(Object.create(null)); return Object.getPrototypeOf(c) === Object.prototype", "OK true"),
            ("var o = {get x(){ return 'got' }}; var d = Object.getOwnPropertyDescriptor(structuredClone(o), 'x'); return [d.value, d.writable, d.enumerable, d.configurable].join()", "OK got,true,true,true"),
            ("var o = Object.freeze({a: 1}); return Object.isFrozen(structuredClone(o))", "OK false"),
            // a key deleted by an earlier getter is skipped (HasOwnProperty before Get)
            ("var o = {get a(){ delete this.b; return 1 }, b: 2}; return JSON.stringify(structuredClone(o))", "OK {\"a\":1}"),
            ("var o = {get a(){ throw new Error('getter') }}; structuredClone(o)", "Error: getter"),
            ("var o = {get a(){ this.b = 3; return 1 }}; return JSON.stringify(structuredClone(o))", "OK {\"a\":1}"),
            ("function f(){ return structuredClone(arguments) } var c = f(1, 2); return [Array.isArray(c), c[0], c[1]].join()", "OK false,1,2"),
        ])
    }

    func testNotSerializable() {
        let fails = ["function(){}", "() => 1", "class {}", "Symbol('x')", "{f: function(){}}", "[Symbol()]", "new WeakMap()", "new WeakSet()",
                     "new WeakRef({})", "Promise.resolve()", "new Proxy({}, {})", "new Proxy([], {})", "(function*(){})()", "globalThis",
                     "Object(Symbol())", "new Map([[1, function(){}]])", "new Set([Symbol()])", "new EventTarget()", "new AbortController()",
                     "new MessageChannel()", "location", "history", "navigator", "new Headers()", "Math.max", "new FinalizationRegistry(function(){})"]
        for src in fails {
            XCTAssertEqual(sync("structuredClone(\(src))"), "DataCloneError: The object can not be cloned.", src)
        }
    }

    func testPlatformObjects() {
        check([
            ("var e = new DOMException('msg', 'NotFoundError'); var c = structuredClone(e); return [c instanceof DOMException, c !== e, c.name, c.message, c.code].join()", "OK true,true,NotFoundError,msg,8"),
            ("var c = structuredClone(new DOMException()); return [c.name, c.message].join('|')", "OK Error|"),
            ("var e = new DOMException('m', 'X'); var c = structuredClone({a: e, b: e}); return c.a === c.b", "OK true"),
            ("var b = new Blob(['abc'], {type: 'text/plain'}); var c = structuredClone(b); return [c instanceof Blob, c !== b, c.size, c.type, c instanceof File].join()", "OK true,true,3,text/plain,false"),
            ("var f = new File(['hello'], 'f.txt', {type: 'text/x', lastModified: 42}); var c = structuredClone(f); return [c instanceof File, c.name, c.type, c.size, c.lastModified].join()", "OK true,f.txt,text/x,5,42"),
        ])
        XCTAssertEqual(probe("structuredClone(new Blob(['xyz'])).text().then(L)"), "xyz")
    }

    // MARK: Transfer (structured-clone-battery-of-tests-with-transferables.js)

    func testTransfer() {
        check([
            ("var b = new Uint8Array([1,2,3]).buffer; var c = structuredClone(b, {transfer: [b]}); return [b.byteLength, b.detached, c.byteLength, new Uint8Array(c)[2]].join()", "OK 0,true,3,3"),
            ("var b = new ArrayBuffer(4); var t = new Uint8Array(b); t[0] = 9; var c = structuredClone(t, {transfer: [b]}); return [b.detached, c.buffer.byteLength, c[0], c.length].join()", "OK true,4,9,4"),
            ("var b = new ArrayBuffer(4); var c = structuredClone({x: b, y: b}, {transfer: [b]}); return [c.x === c.y, c.x.byteLength].join()", "OK true,4"),
            ("var b = new ArrayBuffer(4, {maxByteLength: 8}); var c = structuredClone(b, {transfer: [b]}); return [c.resizable, c.maxByteLength].join()", "OK true,8"),
            ("var b = new ArrayBuffer(4); var c = structuredClone(1, {transfer: [b]}); return [c, b.detached].join()", "OK 1,true"),
            ("var b = new ArrayBuffer(4); b.transfer(); structuredClone(1, {transfer: [b]})", "DataCloneError: The object can not be cloned."),
            ("var b = new SharedArrayBuffer(4); structuredClone(1, {transfer: [b]})", "DataCloneError: The object can not be cloned."),
            ("var b = new ArrayBuffer(4); try { structuredClone(function(){}, {transfer: [b]}) } catch (e) { return [e.name, b.byteLength].join() }", "OK DataCloneError,4"),
            // a getter that detaches a transferred buffer: the transfer step fails
            ("var b = new ArrayBuffer(4); var o = {get x(){ b.transfer(); return 1 }}; structuredClone(o, {transfer: [b]})", "DataCloneError: The object can not be cloned."),
            // bytes are taken after the whole graph: a getter's write is visible
            ("var b = new ArrayBuffer(2); var o = {b: b, get x(){ new Uint8Array(b)[0] = 7; return 1 }}; var c = structuredClone(o, {transfer: [b]}); return new Uint8Array(c.b)[0]", "OK 7"),
            ("var b = new ArrayBuffer(2); var o = {get x(){ new Uint8Array(b)[0] = 7; return 1 }, b: b}; var c = structuredClone(o); return new Uint8Array(c.b)[0]", "OK 7"),
            ("var ch = new MessageChannel(); var c = structuredClone(ch.port1, {transfer: [ch.port1]}); return [c instanceof MessagePort, c !== ch.port1].join()", "OK true,true"),
            ("var ch = new MessageChannel(); structuredClone(ch.port1)", "DataCloneError: The object can not be cloned."),
            ("var ch = new MessageChannel(); structuredClone(1, {transfer: [ch.port1, ch.port1]})", "DataCloneError: Duplicate transferable"),
            ("var ch = new MessageChannel(); structuredClone(1, {transfer: [ch.port1]}); structuredClone(1, {transfer: [ch.port1]})", "DataCloneError: The object can not be cloned."),
        ])
        XCTAssertEqual(probe("var ch = new MessageChannel(); var p = structuredClone(ch.port1, {transfer: [ch.port1]}); p.onmessage = function(e){ L('cloned port got ' + e.data) }; ch.port2.postMessage('hi')"),
                       "cloned port got hi")
    }

    // MARK: postMessage / History / User Timing over the same serializer

    func testPostMessagePlumbing() {
        let cases: [(String, String)] = [
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ var d=e.data; L([d.e instanceof RangeError, d.e.message, d.x.name, d.b instanceof Blob, d.r.resizable].join()) }; c.port2.postMessage({e: new RangeError('r'), x: new DOMException('m','AbortError'), b: new Blob(['1']), r: new ArrayBuffer(1, {maxByteLength: 2})})",
             "true,r,AbortError,true,true"),
            ("var c=new MessageChannel(); var b=new ArrayBuffer(3); c.port1.onmessage=function(e){ L(e.data.byteLength) }; c.port2.postMessage(b, [b]); L(b.byteLength)", "0,3"),
            ("var c=new MessageChannel(); var b=new ArrayBuffer(3); c.port1.onmessage=function(e){ L(e.data.byteLength) }; c.port2.postMessage(b, {transfer: [b]}); L(b.detached)", "true,3"),
            ("var c=new MessageChannel(); try { c.port2.postMessage(1, [new ArrayBuffer(1), {}]) } catch(e) { L(e.name + ':' + e.message) }", "DataCloneError:The object can not be cloned."),
            ("var a=new BroadcastChannel('s'), b=new BroadcastChannel('s'); b.onmessage=function(e){ L(e.data.get('k').size) }; a.postMessage(new Map([['k', new Set([1,2])]]))", "2"),
            ("var a=new BroadcastChannel('s'); try { a.postMessage(Symbol()) } catch(e) { L(e.name) }", "DataCloneError"),
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ L(e.data.message) }; var x = {get message(){ return 'getter ran at post' }}; c.port2.postMessage(x)", "getter ran at post"),
        ]
        for (body, expected) in cases {
            tearDown(); makeRuntime()
            XCTAssertEqual(probe(body), expected, body)
        }
    }

    func testHistoryAndPerformance() {
        check([
            ("history.pushState({m: new Map([[1,2]]), d: new Date(5), e: new TypeError('t')}, ''); var s = history.state; return [s.m.get(1), s.d.getTime(), s.e instanceof TypeError].join()", "OK 2,5,true"),
            ("var o = {}; history.replaceState(o, ''); return history.state !== o", "OK true"),
            ("history.pushState(new SharedArrayBuffer(1), '')", "DataCloneError: The object can not be cloned."),
            ("history.pushState({p: new MessageChannel().port1}, '')", "DataCloneError: The object can not be cloned."),
            ("var d = {m: new Map([[1, 'v']])}; var m = performance.mark('x', {detail: d}); return [m.detail !== d, m.detail.m.get(1)].join()", "OK true,v"),
            ("performance.mark('y', {detail: Symbol()})", "DataCloneError: The object can not be cloned."),
        ])
    }

    // MARK: Exposure, depth, leaks

    func testExposure() {
        tearDown(); makeRuntime(scope: .worker)
        XCTAssertEqual(sync("return structuredClone({a: [1]}).a[0]"), "OK 1")
        tearDown(); makeRuntime(scope: .none)
        XCTAssertEqual(sync("return typeof structuredClone"), "OK undefined")
    }

    func testDeepGraph() {
        // 100k nested arrays: either clones or throws the engine's RangeError, never crashes.
        let r = sync("var a = []; for (var i = 0; i < 100000; i++) a = [a]; var c = structuredClone(a); return Array.isArray(c)")
        XCTAssertTrue(r == "OK true" || r == "RangeError: Maximum call stack size exceeded.", r)
        XCTAssertEqual(sync("var a = []; for (var i = 0; i < 1000; i++) a = [a]; var c = structuredClone(a); for (var j = 0; j < 1000; j++) c = c[0]; return c.length"), "OK 0")
    }

    func testNoLeaks() {
        let body = """
            var o = {a: [1, 'x', 2n, new Date(1), /r/g, new Map([[1, {}]]), new Set([2]), new Error('e'), new Number(1),
                         new Uint8Array([1, 2]), new DataView(new ArrayBuffer(4)), new DOMException('m', 'AbortError'), new Blob(['b'])]};
            o.self = o; o.a.push(o.a);
            var c = structuredClone(o);
            var b = new ArrayBuffer(8); structuredClone({b: b, t: new Int16Array(b)}, {transfer: [b]});
            try { structuredClone({x: 1, f: function(){}}) } catch (e) {}
            try { structuredClone({get g(){ throw 1 }}) } catch (e) {}
            var ch = new MessageChannel(); var p = structuredClone(ch.port1, {transfer: [ch.port1]}); p.close(); ch.port2.close();
            history.replaceState({s: new Set([o])}, '');
            """
        _ = probe(body)
        for round in 0..<2 {
            run("log = []; history.replaceState(null, '')")
            rt.collectGarbage()
            let before = rt.stats.liveObjects, pay = justPayloadLive
            _ = probe("(function(){ \(body) })(); history.replaceState(null, '')")
            rt.collectGarbage()
            if round == 1 {
                XCTAssertEqual(rt.stats.liveObjects, before, "live objects")
                XCTAssertEqual(justPayloadLive, pay, "payload records")
            }
        }
    }
}
