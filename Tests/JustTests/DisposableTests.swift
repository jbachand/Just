// DisposableTests.swift — T262-DISP: SuppressedError, DisposableStack, AsyncDisposableStack, Symbol.dispose /
// asyncDispose, Iterator.prototype[@@dispose], %AsyncIteratorPrototype%[@@asyncDispose] (Builtins/Disposable.swift).
// Expected values were captured from the system jsc run with --useExplicitResourceManagement=true, except the cases in
// `specOverJsc` (jsc deviates from the shipped spec there; the value is the spec's, as test262 checks it).
// The intrinsic layout is checked by IntrinsicSnapshotTests (golden captured with the same flag).

import XCTest
@testable import Just

final class DisposableTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// "R <String(result)>" or "E <name>: <message>"; when the case assigns the global `out` (async cases, after a
    /// microtask drain) that value is the result.
    private func outcome(_ src: String, in r: JustRuntime? = nil) -> String {
        let c = (r ?? rt).newContext()
        c.release(c.eval(source: "globalThis.out = undefined", filename: "reset.js"))
        let v = c.eval(source: src, filename: "d.js")
        var r: String
        if v.isException {
            let e = c.takeException(); defer { c.release(e) }
            let n = c.get(e, "name"), m = c.get(e, "message")
            defer { c.release(n); c.release(m) }
            r = "E " + (c.string(of: n) ?? "?") + ": " + (c.string(of: m) ?? "?")
        } else {
            r = "R " + str(c, v)
            c.release(v)
        }
        _ = c.drainMicrotasks()
        let o = c.get(c.global, "out")
        if !o.isUndefined { r = "R " + str(c, o) }
        c.release(o)
        return r
    }
    private func str(_ c: JustContext, _ v: JustValue) -> String {
        let s = c.get(c.global, "String")
        let r = c.call(s, this: .undefined, args: [v])
        defer { c.release(s); c.release(r) }
        return c.string(of: r) ?? "?"
    }

    /// (source, expected) captured from jsc.
    static let jscCases: [(String, String)] = [
        ("var l=[];var s=new DisposableStack();s.use({[Symbol.dispose](){l.push(\"a\")}});s.defer(function(){l.push(\"b\")});s.adopt(5,function(v){l.push(\"c\"+v)});s.dispose();l.join()", "R c5,b,a"),
        ("var s=new DisposableStack();var r=[s.disposed];s.dispose();r.push(s.disposed);r.push(s.dispose());r.join()", "R false,true,"),
        ("var s=new DisposableStack();s.use(null);s.use(undefined);var o={[Symbol.dispose](){}};String(s.use(o)===o)", "R true"),
        ("var s=new DisposableStack();var m=s.move();[s.disposed,m.disposed,Object.getPrototypeOf(m)===DisposableStack.prototype].join()", "R true,false,true"),
        ("var s=new DisposableStack();s.defer(function(){throw 1});s.defer(function(){throw 2});s.defer(function(){throw 3});try{s.dispose()}catch(e){[e.name,e.error,e.suppressed.name,e.suppressed.error,e.suppressed.suppressed,\"message\" in e,Object.prototype.hasOwnProperty.call(e,\"message\")].join()}", "R SuppressedError,1,SuppressedError,2,3,true,false"),
        ("var x={};var s=new DisposableStack();var a;s.use({[Symbol.dispose](){a=this}});var o2={[Symbol.dispose](){a=this===o2}};s.use(o2);s.dispose();String(a)", "R [object Object]"),
        ("var s=new DisposableStack();var r;s.defer(function(){try{s.defer(function(){})}catch(e){r=e.name}});s.dispose();r", "R ReferenceError"),
        ("var f;var s=new DisposableStack();s.adopt(1,function(){f=arguments.length});s.dispose();String(f)", "R 1"),
        ("var s=new DisposableStack();var g=0;var o={get [Symbol.dispose](){g++;return function(){}}};s.use(o);s.dispose();String(g)", "R 1"),
        ("var e=new SuppressedError(1,2,\"m\");[e.name,e.message,e.error,e.suppressed,Object.getOwnPropertyNames(e).slice(0,3).join(\"/\"),e instanceof Error,Object.prototype.toString.call(e)].join()", "R SuppressedError,m,1,2,message/error/suppressed,true,[object Error]"),
        ("var e=SuppressedError(1,2);[e.message,Object.prototype.hasOwnProperty.call(e,\"message\"),e.constructor===SuppressedError].join()", "R ,false,true"),
        ("var e=new SuppressedError(1,2,undefined,{cause:1});String(Object.prototype.hasOwnProperty.call(e,\"cause\"))", "R false"),
        ("var o=[];new SuppressedError({toString(){o.push(\"e\")}},{toString(){o.push(\"s\")}},{toString(){o.push(\"m\");return \"x\"}});o.join()", "R m"),
        ("[DisposableStack.length,AsyncDisposableStack.length,SuppressedError.length,DisposableStack.prototype[Symbol.dispose]===DisposableStack.prototype.dispose,AsyncDisposableStack.prototype[Symbol.asyncDispose]===AsyncDisposableStack.prototype.disposeAsync].join()", "R 0,0,3,true,true"),
        ("Object.getOwnPropertyNames(DisposableStack.prototype).join()+\"|\"+Object.getOwnPropertyNames(AsyncDisposableStack.prototype).join()", "R adopt,defer,dispose,disposed,use,move,constructor|adopt,defer,disposeAsync,disposed,move,use,constructor"),
        ("[typeof Symbol.dispose,Symbol.dispose.description,Symbol.asyncDispose.toString()].join()", "R symbol,Symbol.dispose,Symbol(Symbol.asyncDispose)"),
        ("var c=0;var it={return(){c++;return {}}};var IP=Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]()));IP[Symbol.dispose].call(it);var r=IP[Symbol.dispose].call({});[c,r].join()", "R 1,"),
        ("var n=0;function*g(){try{yield 1}finally{n++}}var i=g();i.next();i[Symbol.dispose]();String(n)", "R 1"),
        ("class S extends DisposableStack{};var s=new S();[s instanceof S,s instanceof DisposableStack,Object.prototype.toString.call(s)].join()", "R true,true,[object DisposableStack]"),
        ("var l=[];var a=new AsyncDisposableStack();a.use({[Symbol.asyncDispose](){l.push(\"x\");return Promise.resolve()}});a.defer(function(){l.push(\"y\")});var p=a.disposeAsync();l.push(\"sync\");p.then(function(v){out=l.join()+\"|\"+v})", "R y,sync,x|undefined"),
        ("var a=new AsyncDisposableStack();a.defer(function(){throw 1});a.defer(async function(){throw 2});a.disposeAsync().then(null,function(e){out=[e.name,e.error,e.suppressed].join()})", "R SuppressedError,1,2"),
        ("var a=new AsyncDisposableStack();var m=a.move();out=[a.disposed,m.disposed,Object.prototype.toString.call(m)].join()", "R true,false,[object AsyncDisposableStack]"),
        ("var p=Object.getPrototypeOf(Object.getPrototypeOf(async function*(){}.prototype))[Symbol.asyncDispose].call({return(){throw 9}});p.then(null,function(e){out=String(e)})", "R 9"),
        ("var r=[];var it={return(v){r.push(arguments.length,v);return 5}};var p=Object.getPrototypeOf(Object.getPrototypeOf(async function*(){}.prototype))[Symbol.asyncDispose].call(it);p.then(function(v){r.push(v);out=r.join()})", "R 0,,"),
        // error texts (probes rt.disp.* / tmpl.disp.*)
        ("new DisposableStack().use(1)", "E TypeError: Disposable value must be an object"),
        ("new DisposableStack().use({})", "E TypeError: @@dispose must be callable"),
        ("new AsyncDisposableStack().use({[Symbol.asyncDispose]: 1})", "E TypeError: @@asyncDispose must be callable"),
        ("DisposableStack()", "E TypeError: calling DisposableStack constructor without new is invalid"),
        ("AsyncDisposableStack()", "E TypeError: calling AsyncDisposableStack constructor without new is invalid"),
        ("DisposableStack.prototype.use.call({})", "E TypeError: DisposableStack.prototype.use requires that |this| be a DisposableStack object"),
        ("AsyncDisposableStack.prototype.move.call({})", "E TypeError: AsyncDisposableStack.prototype.move requires that |this| be a AsyncDisposableStack object"),
        ("Object.getOwnPropertyDescriptor(DisposableStack.prototype, 'disposed').get.call({})", "E TypeError: DisposableStack.prototype.disposed getter requires that |this| be a DisposableStack object"),
        ("Object.getOwnPropertyDescriptor(AsyncDisposableStack.prototype, 'disposed').get.call({})", "E TypeError: AsyncDisposableStack.prototype.disposed getter requires that |this| be a DisposableStack object"),
        ("(function(){ var s = new DisposableStack(); s.dispose(); s.defer(function(){}) })()", "E ReferenceError: DisposableStack.prototype.defer requires that |this| be a pending DisposableStack object"),
        ("(function(){ var s = new AsyncDisposableStack(); s.disposeAsync(); s.adopt(1, function(){}) })()", "E ReferenceError: AsyncDisposableStack.prototype.adopt requires that |this| be a pending AsyncDisposableStack object"),
        ("new DisposableStack().adopt(1, 2)", "E TypeError: DisposableStack.prototype.adopt requires that onDispose argument be a callable"),
        ("new AsyncDisposableStack().defer(3)", "E TypeError: AsyncDisposableStack.prototype.defer requires that onAsyncDispose argument be a callable"),
        ("AsyncDisposableStack.prototype.disposeAsync.call({}).catch(function(e){out=e.message})", "R AsyncDisposableStack.prototype.disposeAsync requires that |this| be a AsyncDisposableStack object"),
    ]

    /// jsc deviates from the spec (and test262) here; values are the spec's.
    static let specOverJsc: [(String, String)] = [
        // GetDisposeMethod(V, async-dispose) falls back to @@dispose (jsc throws "@@asyncDispose must be callable").
        ("var l=[];var a=new AsyncDisposableStack();a.use(null);a.use({[Symbol.dispose](){l.push(\"s\")}});a.disposeAsync();Promise.resolve().then(function(){l.push(\"t1\")}).then(function(){l.push(\"t2\")}).then(function(){out=l.join()})", "R s,t1,t2"),
        // a rejected async-dispose result rejects disposeAsync (jsc never settles it).
        ("var l=[];var a=new AsyncDisposableStack();a.adopt(1,function(v){l.push(\"ad\"+v);return Promise.reject(4)});a.disposeAsync().then(null,function(e){out=l.join()+\"|\"+e})", "R ad1|4"),
        // a disposed stack's disposeAsync resolves at once (jsc's harness run here did not settle the chain).
        ("var a=new AsyncDisposableStack();var r=[];a.disposeAsync().then(function(v){r.push(v,a.disposed)});a.disposeAsync().then(function(v){r.push(v);out=r.join()})", "R ,true,"),
    ]

    func testCasesMatchJSC() {
        for (src, want) in Self.jscCases { XCTAssertEqual(outcome(src), want, src) }
    }

    func testSpecOverJsc() {
        for (src, want) in Self.specOverJsc { XCTAssertEqual(outcome(src), want, src) }
    }

    func testTextsMatchCapture() {
        func cap(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }?.text ?? "<no probe \(id)>" }
        typealias T = JustDisposableText
        XCTAssertEqual(T.notObject.description, cap("rt.disp.notObject"))
        XCTAssertEqual(T.disposeNotCallable.description, cap("rt.disp.notCallable"))
        XCTAssertEqual(T.asyncDisposeNotCallable.description, cap("rt.disp.notCallableAsync"))
        XCTAssertEqual(T.this("DisposableStack", "use"), cap("tmpl.disp.this"))
        XCTAssertEqual(T.this("AsyncDisposableStack", "move"), cap("tmpl.disp.thisAsync"))
        XCTAssertEqual(T.this("AsyncDisposableStack", "disposeAsync"), cap("tmpl.disp.disposeAsyncThis"))
        XCTAssertEqual(T.getter("DisposableStack"), cap("tmpl.disp.getter"))
        XCTAssertEqual(T.getter("AsyncDisposableStack"), cap("tmpl.disp.getterAsync"))
        XCTAssertEqual(T.pending("DisposableStack", "defer"), cap("tmpl.disp.pending"))
        XCTAssertEqual(T.pending("AsyncDisposableStack", "adopt"), cap("tmpl.disp.pendingAsync"))
        XCTAssertEqual(T.callback("DisposableStack", "adopt", async: false), cap("tmpl.disp.onDispose"))
        XCTAssertEqual(T.callback("AsyncDisposableStack", "defer", async: true), cap("tmpl.disp.onAsyncDispose"))
    }

    /// Stacks, closures, promises and machine records are released (a cycle through a stack included) once the
    /// runtime goes away.
    func testNoLeaks() {
        let extra = "var s=new DisposableStack(); s.use({s:s,[Symbol.dispose](){}}); var a=new AsyncDisposableStack(); a.defer(function(){return a})"
        var leaking: [String] = []
        for (src, _) in Self.jscCases + Self.specOverJsc + [(extra, "")] {
            let before = justPayloadLive
            let r = JustRuntime()
            _ = outcome("(function(){" + src + "})()", in: r)   // function scope: a promise / generator in a global
            _ = r.collectGarbage()                              // var is kept past teardown (pre-existing, not ours)
            r.teardown()
            if justPayloadLive != before { leaking.append(src) }
        }
        XCTAssertEqual(leaking, [])
    }
}
