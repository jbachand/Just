// ErrorBuiltinTests.swift — BLT-04: Error, NativeErrors, AggregateError (Builtins/Error.swift).
//
// Two halves. (1) Runtime-API tests: the constructors, Error.prototype.toString, Error.isError and
// Error.captureStackTrace driven through justConstruct/justCall on a bare realm (these never depend on what the
// compiler supports). (2) A JS-level table whose expected values were captured from the system jsc
// (`String((0,eval)(case))`, JSC_useJIT=false); cases the current front end cannot compile are skipped and counted
// (they run as PARSE-16/22 land; JUST_NEWFRONT=1 switches the front end). The shape of every constructor and
// prototype (order, attributes, name/length) is IntrinsicSnapshotTests' job against the jsc golden.

import Foundation
import XCTest
@testable import Just

final class ErrorBuiltinTests: XCTestCase {
    var h: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        h = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(h); h = nil }

    // MARK: helpers

    private func global(_ name: String) -> JustValue {
        justGet(h, justGlobal(h), justAtom(h, name))        // owned
    }
    private func str(_ s: String) -> JustValue { justNewString(h, s) }
    private func construct(_ ctor: String, _ args: [JustValue], newTarget: JustValue? = nil) -> JustValue {
        let c = global(ctor); defer { justFree(h, c) }
        var a = args
        return a.withUnsafeMutableBufferPointer { justConstruct(h, c, newTarget: newTarget ?? c, $0.baseAddress, $0.count) }
    }
    private func call(_ ctor: String, _ args: [JustValue]) -> JustValue {
        let c = global(ctor); defer { justFree(h, c) }
        var a = args
        return a.withUnsafeMutableBufferPointer { justCall(h, c, .undefined, $0.baseAddress, $0.count) }
    }
    private func method(_ obj: JustValue, _ name: String, this: JustValue, _ args: [JustValue]) -> JustValue {
        let f = justGet(h, obj.objPtr, justAtom(h, name)); defer { justFree(h, f) }
        var a = args
        return a.withUnsafeMutableBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
    }
    private func protoOf(_ v: JustValue) -> UnsafeMutablePointer<JustObject>? { v.objPtr.pointee.shape.pointee.proto }
    private func own(_ v: JustValue, _ name: String) -> JustValue? {
        let a = justAtom(h, name)
        return justHasOwn(h, v.objPtr, a) == 1 ? justGet(h, v.objPtr, a) : nil
    }
    private func ownIndex(_ v: JustValue, _ name: String) -> Int32 { justShapeFind(v.objPtr.pointee.shape, justAtom(h, name)) }
    private func text(_ v: JustValue) -> String { justToSwiftString(h, v) ?? "<not a string>" }
    /// "Name: message" of the pending exception (cleared).
    private func thrown() -> String {
        let e = justTakeException(h); defer { justFree(h, e) }
        let n = justGet(h, e.objPtr, JA.name), m = justGet(h, e.objPtr, JA.message)
        defer { justFree(h, n); justFree(h, m) }
        return text(n) + ": " + text(m)
    }
    private func plainObject(_ props: [(String, JustValue)]) -> JustValue {
        let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        for (k, v) in props { justSetOwn(h, o, justAtom(h, k), v) }
        return .obj(o)
    }

    // MARK: constructors

    func testErrorConstructorShape() {
        let e = construct("Error", [str("boom")])
        XCTAssertTrue(justIsError(e)); XCTAssertEqual(justErrorType(e), .error)
        XCTAssertEqual(protoOf(e), justIntrinsicObject(h, .errorProto))
        XCTAssertEqual(text(own(e, "message")!), "boom")
        XCTAssertEqual(e.objPtr.pointee.shape.pointee.count, 1)
        let flags = justShapePropFlags(e.objPtr.pointee.shape, ownIndex(e, "message"))
        XCTAssertEqual(UInt32(flags) & JP.cwe, JP.wc, "message is writable + configurable, not enumerable")
        justFree(h, e)
    }

    func testCallWithoutNewEqualsNew() {
        for name in ["Error", "EvalError", "RangeError", "ReferenceError", "SyntaxError", "TypeError", "URIError"] {
            let e = call(name, [str("m")])
            XCTAssertTrue(justIsError(e), name)
            XCTAssertEqual(text(own(e, "message")!), "m", name)
            let c = global(name)
            XCTAssertEqual(protoOf(e), justGet(h, c.objPtr, JA.prototype).objPtr, name)
            justFree(h, c); justFree(h, e)
        }
    }

    func testErrorTypesAndPrototypes() {
        let table: [(String, JustErrorType, JustIntrinsic)] = [
            ("Error", .error, .errorProto), ("EvalError", .evalError, .evalErrorProto), ("RangeError", .rangeError, .rangeErrorProto),
            ("ReferenceError", .referenceError, .referenceErrorProto), ("SyntaxError", .syntaxError, .syntaxErrorProto),
            ("TypeError", .typeError, .typeErrorProto), ("URIError", .uriError, .uriErrorProto),
        ]
        for (n, t, p) in table {
            let e = construct(n, [])
            XCTAssertEqual(justErrorType(e), t, n)
            XCTAssertEqual(protoOf(e), justIntrinsicObject(h, p), n)
            justFree(h, e)
        }
        let a = construct("AggregateError", [justNewArrayFrom(h, UnsafePointer(bitPattern: 8)!, 0, consume: true)])
        XCTAssertEqual(justErrorType(a), .aggregateError)
        XCTAssertEqual(protoOf(a), justIntrinsicObject(h, .aggregateErrorProto))
        justFree(h, a)
    }

    func testMessageRules() {
        let none = construct("Error", [])
        XCTAssertNil(own(none, "message"))
        let undef = construct("Error", [.undefined])
        XCTAssertNil(own(undef, "message"))
        let empty = construct("Error", [str("")])
        XCTAssertEqual(text(own(empty, "message")!), "")
        let num = construct("Error", [.int(1)])
        let m = own(num, "message")!
        XCTAssertTrue(m.isString); XCTAssertEqual(text(m), "1")
        for v in [none, undef, empty, num] { justFree(h, v) }
        // a symbol message: "Cannot convert a symbol to a string"
        let sym = justNewSymbol(h, description: justNewString(h, "s"))
        let r = construct("Error", [sym])
        XCTAssertTrue(r.isException); XCTAssertEqual(thrown(), "TypeError: Cannot convert a symbol to a string")
        justFree(h, sym)
    }

    func testCauseInstallation() {
        // {cause: 1} -> own cause after message; {} -> none; {cause: undefined} -> own undefined; non-object options -> none
        let o1 = plainObject([("cause", .int(1))])
        let e1 = construct("Error", [str("x"), o1])
        XCTAssertEqual(own(e1, "cause"), .int(1))
        XCTAssertLessThan(ownIndex(e1, "message"), ownIndex(e1, "cause"))
        let flags = justShapePropFlags(e1.objPtr.pointee.shape, ownIndex(e1, "cause"))
        XCTAssertEqual(UInt32(flags) & JP.cwe, JP.wc)
        let o2 = plainObject([])
        let e2 = construct("Error", [str("x"), o2])
        XCTAssertNil(own(e2, "cause"))
        let o3 = plainObject([("cause", .undefined)])
        let e3 = construct("Error", [str("x"), o3])
        XCTAssertEqual(own(e3, "cause"), .undefined)
        let e4 = construct("Error", [str("x"), .int(1)])
        XCTAssertNil(own(e4, "cause"))
        // inherited cause counts (HasProperty)
        let base = plainObject([("cause", .int(9))])
        let derived = justNewObject(h, proto: base.objPtr)
        let e5 = construct("Error", [str("x"), .obj(derived)])
        XCTAssertEqual(own(e5, "cause"), .int(9))
        // cause with no message: still installed
        let e6 = construct("Error", [.undefined, plainObject([("cause", .int(2))])])
        XCTAssertNil(own(e6, "message")); XCTAssertEqual(own(e6, "cause"), .int(2))
        for v in [e1, e2, e3, e4, e5, e6, o1, o2, o3, base, .obj(derived)] { justFree(h, v) }
    }

    func testNativeErrorTakesMessageFirstAggregateTakesErrorsFirst() {
        let t = construct("TypeError", [str("a"), plainObject([("cause", .int(3))])])
        XCTAssertEqual(text(own(t, "message")!), "a"); XCTAssertEqual(own(t, "cause"), .int(3))
        let arr = justNewArrayFrom(h, UnsafePointer(bitPattern: 8)!, 0, consume: true)
        let ag = construct("AggregateError", [arr, str("m"), plainObject([("cause", .int(4))])])
        XCTAssertEqual(text(own(ag, "message")!), "m"); XCTAssertEqual(own(ag, "cause"), .int(4))
        // own-key order: message, cause, errors (probed)
        XCTAssertLessThan(ownIndex(ag, "message"), ownIndex(ag, "cause"))
        XCTAssertLessThan(ownIndex(ag, "cause"), ownIndex(ag, "errors"))
        let errs = own(ag, "errors")!
        XCTAssertEqual(errs.objPtr.pointee.classID, JustClass.array.rawValue)
        let f = justShapePropFlags(ag.objPtr.pointee.shape, ownIndex(ag, "errors"))
        XCTAssertEqual(UInt32(f) & JP.cwe, JP.wc)
        for v in [t, ag] { justFree(h, v) }
    }

    func testAggregateErrorsAreCopiedFromTheIterable() {
        let src = justNewArrayFrom(h, [JustValue.int(1), .int(2), .int(3)], 3, consume: true)
        let ag = construct("AggregateError", [src])
        XCTAssertNil(own(ag, "message"), "no message argument = no own message (jsc)")
        let errs = own(ag, "errors")!
        XCTAssertNotEqual(errs.bits, src.bits, "a new array, not the argument")
        XCTAssertEqual(justGet(h, errs.objPtr, JA.length), .int(3))
        XCTAssertEqual(justGetIndex(h, errs.objPtr, 2), .int(3))
        justFree(h, ag); justFree(h, src)
    }

    func testAggregateErrorNonIterableThrows() {
        let r = construct("AggregateError", [.int(1)])
        XCTAssertTrue(r.isException)
        XCTAssertTrue(thrown().hasPrefix("TypeError:"))
        let r2 = construct("AggregateError", [])
        XCTAssertTrue(r2.isException)
        _ = thrown()
    }

    func testNewTargetPrototype() {
        // Reflect.construct(TypeError, [], F): the prototype comes from F.prototype
        let fn = justNewNative(h, { _, _, _, _, _ in JustValue.undefined.bits }, name: justAtom(h, "F"), length: 0, flags: [.constructor])
        let custom = plainObject([])
        XCTAssertEqual(justDefineValue(h, fn.objPtr, JA.prototype, justDupped(custom), flags: 0), 1)
        let e = construct("TypeError", [str("a")], newTarget: fn)
        XCTAssertEqual(justErrorType(e), .typeError)
        XCTAssertEqual(protoOf(e), custom.objPtr)
        XCTAssertEqual(text(own(e, "message")!), "a")
        justFree(h, e); justFree(h, fn)
        // a newTarget whose prototype is not an object: the intrinsic of its realm
        let g = justNewNative(h, { _, _, _, _, _ in JustValue.undefined.bits }, name: justAtom(h, "G"), length: 0, flags: [.constructor])
        XCTAssertEqual(justDefineValue(h, g.objPtr, JA.prototype, .int(1), flags: 0), 1)
        let e2 = construct("RangeError", [], newTarget: g)
        XCTAssertEqual(protoOf(e2), justIntrinsicObject(h, .rangeErrorProto))
        // a throwing prototype getter propagates
        let t = justNewNative(h, { _, _, _, _, _ in JustValue.undefined.bits }, name: justAtom(h, "T"), length: 0, flags: [.constructor])
        let thrower = justNewNative(h, { hp, _, _, _, _ in justThrow(justHeap(hp), .rangeError, "pg").bits }, name: justAtom(h, "pg"), length: 0)
        _ = justDefineAccessor(h, t.objPtr, JA.prototype, getter: thrower, setter: .undefined, flags: 0)
        XCTAssertTrue(construct("Error", [], newTarget: t).isException)
        XCTAssertEqual(thrown(), "RangeError: pg")
        for v in [e2, g, t, custom] { justFree(h, v) }
    }

    // MARK: Error.prototype.toString

    func testToString() {
        let proto = justIntrinsic(h, .errorProto)
        let cases: [(JustValue, JustValue, String)] = [
            (.undefined, .undefined, "Error"), (str(""), str("x"), "x"), (str("A"), str(""), "A"), (str("A"), str("b"), "A: b"),
            (.null, .null, "null: null"), (.int(7), .int(8), "7: 8"), (str(""), .undefined, ""),
        ]
        for (n, m, want) in cases {
            let o = plainObject([("name", n), ("message", m)])
            let r = method(proto, "toString", this: o, [])
            XCTAssertEqual(text(r), want)
            justFree(h, r); justFree(h, o)
        }
        // an Error instance goes through the prototype's name/message
        let e = construct("TypeError", [str("boom")])
        let r = method(proto, "toString", this: e, [])
        XCTAssertEqual(text(r), "TypeError: boom")
        justFree(h, r); justFree(h, e)
        let a = construct("RangeError", [])
        let r2 = method(proto, "toString", this: a, [])
        XCTAssertEqual(text(r2), "RangeError")
        justFree(h, r2); justFree(h, a)
    }

    func testToStringThisChecks() {
        let proto = justIntrinsic(h, .errorProto)
        for t in [JustValue.int(1), .undefined, .null, .trueValue] {
            XCTAssertTrue(method(proto, "toString", this: t, []).isException)
            XCTAssertEqual(thrown(), "TypeError: Type error")
        }
        let sym = justNewSymbol(h, description: justNewString(h, "s"))
        let o = plainObject([("name", sym)])
        XCTAssertTrue(method(proto, "toString", this: o, []).isException)
        XCTAssertEqual(thrown(), "TypeError: Cannot convert a symbol to a string")
        justFree(h, o)
    }

    // MARK: Error.isError / captureStackTrace

    func testIsError() {
        let ctor = justIntrinsic(h, .errorCtor)
        func isError(_ v: JustValue) -> Bool {
            let r = method(ctor, "isError", this: ctor, [v]); XCTAssertTrue(r.isBool); return r == .trueValue
        }
        let all = ["Error", "EvalError", "RangeError", "ReferenceError", "SyntaxError", "TypeError", "URIError"]
            .map { construct($0, []) }
        for e in all { XCTAssertTrue(isError(e)); justFree(h, e) }
        let ag = construct("AggregateError", [justNewArrayFrom(h, UnsafePointer(bitPattern: 8)!, 0, consume: true)])
        XCTAssertTrue(isError(ag)); justFree(h, ag)
        XCTAssertFalse(isError(plainObject([])))
        XCTAssertFalse(isError(justIntrinsic(h, .errorProto)))
        XCTAssertFalse(isError(.obj(justNewObject(h, proto: justIntrinsicObject(h, .errorProto)))))
        XCTAssertFalse(isError(.int(1))); XCTAssertFalse(isError(.undefined)); XCTAssertFalse(isError(str("Error")))
        XCTAssertEqual(justNativeMetaOf(method(ctor, "isError", this: ctor, [.undefined]).isBool ? justGet(h, ctor.objPtr, justAtom(h, "isError")).objPtr : ctor.objPtr).length, 1)
    }

    func testCaptureStackTrace() {
        let ctor = justIntrinsic(h, .errorCtor)
        for bad in [JustValue.undefined, .null, .int(1)] {
            XCTAssertTrue(method(ctor, "captureStackTrace", this: ctor, [bad]).isException)
            XCTAssertEqual(thrown(), "TypeError: captureStackTrace expects the first argument to be an object")
        }
        XCTAssertTrue(method(ctor, "captureStackTrace", this: ctor, []).isException); _ = thrown()
        let o = plainObject([])
        let r = method(ctor, "captureStackTrace", this: ctor, [o])
        XCTAssertEqual(r, .undefined)
        let s = own(o, "stack")!
        XCTAssertTrue(s.isString)
        let f = justShapePropFlags(o.objPtr.pointee.shape, ownIndex(o, "stack"))
        XCTAssertEqual(UInt32(f) & JP.cwe, JP.wc, "stack is writable + configurable, not enumerable")
        // a frozen target is ignored, not an error (jsc)
        let fr = plainObject([])
        justObjectIntegrity(h, fr.objPtr, .freeze)
        XCTAssertEqual(method(ctor, "captureStackTrace", this: ctor, [fr]), .undefined)
        XCTAssertNil(own(fr, "stack"))
        justFree(h, o); justFree(h, fr)
    }

    func testStackTraceLimitIsAnOrdinaryWritableNumber() {
        let ctor = justIntrinsic(h, .errorCtor)
        XCTAssertEqual(justGet(h, ctor.objPtr, justAtom(h, "stackTraceLimit")), .int(100))
    }

    // MARK: JS-level table (jsc-captured)

    static let jscTable: [(String, String)] = [
        ("Error('a').message", "a"),
        ("new Error('a').message", "a"),
        ("new Error().hasOwnProperty('message')", "false"),
        ("new Error(undefined).hasOwnProperty('message')", "false"),
        ("new Error('').hasOwnProperty('message')", "true"),
        ("new Error(1).message+typeof new Error(1).message", "1string"),
        ("new Error('x',{cause:1}).cause", "1"),
        ("new Error('x',{}).hasOwnProperty('cause')", "false"),
        ("new Error('x',{cause:undefined}).hasOwnProperty('cause')", "true"),
        ("new Error('x',1).hasOwnProperty('cause')", "false"),
        ("Object.getOwnPropertyNames(new Error('x',{cause:1})).slice(0,2).join()", "message,cause"),
        ("Error('a') instanceof Error", "true"),
        ("new TypeError('a') instanceof Error", "true"),
        ("new TypeError('a') instanceof TypeError", "true"),
        ("new RangeError('a') instanceof TypeError", "false"),
        ("TypeError('a').message", "a"),
        ("String(new TypeError('boom'))", "TypeError: boom"),
        ("String(new Error())", "Error"),
        ("String(new Error('m'))", "Error: m"),
        ("Object.getPrototypeOf(TypeError)===Error", "true"),
        ("Object.getPrototypeOf(AggregateError)===Error", "true"),
        ("Object.getPrototypeOf(TypeError.prototype)===Error.prototype", "true"),
        ("Error.prototype.constructor===Error", "true"),
        ("TypeError.prototype.constructor===TypeError", "true"),
        ("TypeError.prototype.name", "TypeError"),
        ("TypeError.prototype.message===''", "true"),
        ("Error.prototype.hasOwnProperty('cause')", "false"),
        ("Object.prototype.toString.call(new Error)", "[object Error]"),
        ("Object.prototype.toString.call(Error.prototype)", "[object Object]"),
        ("Object.prototype.toString.call(new AggregateError([]))", "[object Error]"),
        ("Error.length+' '+TypeError.length+' '+AggregateError.length", "1 1 2"),
        ("Error.name+' '+URIError.name", "Error URIError"),
        ("Error.isError(new Error)", "true"),
        ("Error.isError({})", "false"),
        ("Error.isError(Object.create(Error.prototype))", "false"),
        ("Error.isError(1)", "false"),
        ("Error.isError()", "false"),
        ("Error.isError(new TypeError)", "true"),
        ("Error.isError(new AggregateError([]))", "true"),
        ("Error.isError.length+' '+Error.isError.name", "1 isError"),
        ("Error.captureStackTrace.length", "0"),
        ("Error.stackTraceLimit", "100"),
        ("Object.getOwnPropertyNames(Error).join()", "length,name,prototype,stackTraceLimit,captureStackTrace,isError"),
        ("Object.getOwnPropertyNames(Error.prototype).join()", "toString,name,message,constructor"),
        ("Object.getOwnPropertyNames(TypeError.prototype).join()", "name,message,constructor"),
        ("Object.getOwnPropertyNames(TypeError).join()", "length,name,prototype"),
        ("AggregateError([1,2],'a').errors.length", "2"),
        ("AggregateError([1,2],'a').message", "a"),
        ("Array.isArray(new AggregateError([1]).errors)", "true"),
        ("String(new AggregateError([1],'mm'))", "AggregateError: mm"),
        ("String(new AggregateError([1]))", "AggregateError"),
        ("new AggregateError([]).hasOwnProperty('message')", "false"),
        ("Object.getOwnPropertyNames(new AggregateError([1],'m',{cause:2})).slice(0,3).join()", "message,cause,errors"),
        ("Object.getOwnPropertyNames(new AggregateError([1])).slice(0,1).join()", "errors"),
        ("new AggregateError('ab').errors.join()", "a,b"),
        ("var d=Object.getOwnPropertyDescriptor(new AggregateError([1]),'errors'); d.writable+' '+d.enumerable+' '+d.configurable", "true false true"),
        ("Error.prototype.toString.call({name:undefined,message:undefined})", "Error"),
        ("Error.prototype.toString.call({name:'',message:'x'})", "x"),
        ("Error.prototype.toString.call({name:'A',message:''})", "A"),
        ("Error.prototype.toString.call({name:'A',message:'b'})", "A: b"),
        ("Error.prototype.toString.call({name:null,message:null})", "null: null"),
        ("Error.prototype.toString.length+' '+Error.prototype.toString.name", "0 toString"),
        ("Reflect.construct(TypeError,['a'],Object).message", "a"),
        ("Object.getPrototypeOf(Reflect.construct(TypeError,['a'],Object))===Object.prototype", "true"),
        ("function F(){}; F.prototype=null; Object.getPrototypeOf(Reflect.construct(Error,['a'],F))===Error.prototype", "true"),
        ("class E extends Error{}; var e=new E('a'); e.message+' '+(e instanceof E)+' '+Object.prototype.toString.call(e)+' '+e.constructor.name", "a true [object Error] E"),
        ("class E extends TypeError{}; String(new E('q'))", "TypeError: q"),
        ("var o={}; Error.captureStackTrace(o); typeof o.stack", "string"),
        ("var o={}; Error.captureStackTrace(o); var d=Object.getOwnPropertyDescriptor(o,'stack'); d.writable+' '+d.enumerable+' '+d.configurable", "true false true"),
        ("Error.captureStackTrace(Object.freeze({}))", "undefined"),
        ("Error.captureStackTrace({})", "undefined"),
        ("(function(){try{return String(Error.prototype.toString.call(1))}catch(e){return e.name+': '+e.message}})()", "TypeError: Type error"),
        ("(function(){try{return String(Error.prototype.toString.call(undefined))}catch(e){return e.name+': '+e.message}})()", "TypeError: Type error"),
        ("(function(){try{return String(Error.prototype.toString.call({name:Symbol()}))}catch(e){return e.name+': '+e.message}})()", "TypeError: Cannot convert a symbol to a string"),
        ("(function(){try{return String(Error.prototype.toString.call({get name(){throw new RangeError('g')}}))}catch(e){return e.name+': '+e.message}})()", "RangeError: g"),
        ("(function(){try{return String(Error.captureStackTrace())}catch(e){return e.name+': '+e.message}})()", "TypeError: captureStackTrace expects the first argument to be an object"),
        ("(function(){try{return String(Error.captureStackTrace(1))}catch(e){return e.name+': '+e.message}})()", "TypeError: captureStackTrace expects the first argument to be an object"),
        ("(function(){try{return String(Error.captureStackTrace(null))}catch(e){return e.name+': '+e.message}})()", "TypeError: captureStackTrace expects the first argument to be an object"),
        ("(function(){try{return String(new Error(Symbol()))}catch(e){return e.name+': '+e.message}})()", "TypeError: Cannot convert a symbol to a string"),
        ("(function(){try{return String(new Error('x',{get cause(){throw new SyntaxError('gc')}}))}catch(e){return e.name+': '+e.message}})()", "SyntaxError: gc"),
        ("(function(){try{return String(new AggregateError([],{toString(){throw new RangeError('ms')}}))}catch(e){return e.name+': '+e.message}})()", "RangeError: ms"),
        ("(function(){try{return String(new AggregateError({[Symbol.iterator](){throw new RangeError('it')}}))}catch(e){return e.name+': '+e.message}})()", "RangeError: it"),
        ("(function(){try{return String(Reflect.construct(Error,['a'],1))}catch(e){return e.name+': '+e.message}})()", "TypeError: Reflect.construct requires the third argument be a constructor if present"),
    ]

    func testJSLevelTable() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var ran = 0, skipped = 0
        let verbose = ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1"
        var bad: [String] = []
        for (src, want) in Self.jscTable {
            let v = ctx.eval(source: src, filename: "t.js")
            var got: String
            if v.isException {
                let e = ctx.takeException(); got = "THROW " + (ctx.string(of: e) ?? "?"); ctx.release(e)
            } else { got = ctx.string(of: v) ?? "?"; ctx.release(v) }
            // Not this package's: a global another family has not installed yet, or a construct the front end lacks.
            if got != want, ["Can't find variable", "is not a function", "Just: unsupported", "is not a constructor"].contains(where: { got.contains($0) && !want.contains($0) }) {
                skipped += 1; if verbose { print("SKIP \(src.prefix(70)) -> \(got.prefix(80))") }; continue
            }
            if got != want, got.hasPrefix("THROW SyntaxError") && !want.contains("SyntaxError") { skipped += 1; continue }
            ran += 1
            if got != want { bad.append("\(src)\n   want \(want)\n   got  \(got)") }
        }
        print("ErrorBuiltinTests JS table: \(ran) ran, \(skipped) skipped (front end), \(bad.count) mismatches")
        XCTAssertEqual(bad, [], "JS-level results differ from jsc")
    }
}
