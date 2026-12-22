// IOSJscOrderTests.swift — the Just Lab smoke on iOS 27.1 (JavaScriptCore in the simulator / on device) vs Just:
// iOS 27 JSC follows the spec's constructor order for DataView and the typed arrays, where macOS 26 jsc (the
// Golden/*.jsc.txt captures) read the prototype at another step. Expected strings: the probes run in a JSContext
// in the iOS 27.1 simulator (`xcrun simctl spawn`). Also: join's native-stack guard on a 512 MB thread (the app's
// Lab / page threads) stops at JSC's budget instead of recursing until the interrupt deadline.

import Foundation
import XCTest
@testable import Just

final class IOSJscOrderTests: XCTestCase {
    static let helpers = """
    function V(log, tag, v){ return {valueOf: function(){ log.push(tag); return v }} }
    function DVP(label, f){ var log=[]; var nt=function(){}.bind(); Object.defineProperty(nt,'prototype',{get: function(){log.push('p'); return {}}});
      var r; try { f(nt, log); r = 'ok' } catch(e) { r = e.name + ': ' + e.message } return label + ' | ' + log.join() + ' | ' + r }
    function TAP(label, f){ var log=[]; var nt=new Proxy(function(){}, {get: function(t, k){ if (typeof k === 'string') log.push(k); return t[k] }});
      var r; try { f(nt, log); r = 'ok' } catch(e) { r = e.name + ': ' + e.message } return label + ' | ' + log.join() + ' | ' + r }
    function T(label, f){ var r; try { f(); r='ok' } catch(e) { r = e.name + ': ' + e.message } return label + ' | ' + r }
    """

    /// (probe, iOS 27.1 JSContext result).
    static let ios27: [(String, String)] = [
        (#"DVP('noargs', function(nt){ Reflect.construct(DataView, [], nt) })"#, "noargs |  | TypeError: DataView constructor requires at least one argument."),
        (#"DVP('notbuf', function(nt,l){ Reflect.construct(DataView, [1, V(l,'o',0)], nt) })"#, "notbuf |  | TypeError: Expected ArrayBuffer for the first argument."),
        (#"DVP('det off-1', function(nt,l){ var b=new ArrayBuffer(1); b.transfer(); Reflect.construct(DataView, [b, V(l,'o',-1)], nt) })"#, "det off-1 | o | RangeError: byteOffset cannot be negative"),
        (#"DVP('det off5', function(nt,l){ var b=new ArrayBuffer(1); b.transfer(); Reflect.construct(DataView, [b, V(l,'o',5), V(l,'l',0)], nt) })"#, "det off5 | o | TypeError: Buffer is already detached"),
        (#"DVP('det off0 len-1', function(nt,l){ var b=new ArrayBuffer(1); b.transfer(); Reflect.construct(DataView, [b, V(l,'o',0), V(l,'l',-1)], nt) })"#, "det off0 len-1 | o | TypeError: Buffer is already detached"),
        (#"DVP('det off0', function(nt,l){ var b=new ArrayBuffer(1); b.transfer(); Reflect.construct(DataView, [b, V(l,'o',0), V(l,'l',0)], nt) })"#, "det off0 | o | TypeError: Buffer is already detached"),
        (#"DVP('off>bl', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',5), V(l,'l',0)], nt) })"#, "off>bl | o | RangeError: byteOffset exceeds source ArrayBuffer byteLength"),
        (#"DVP('len-1', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',1), V(l,'l',-1)], nt) })"#, "len-1 | o,l | RangeError: byteLength cannot be negative"),
        (#"DVP('lenbig', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',1), V(l,'l',2**53)], nt) })"#, "lenbig | o,l | RangeError: byteLength larger than (2 ** 53) - 1"),
        (#"DVP('off+len>bl', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',1), V(l,'l',4)], nt) })"#, "off+len>bl | o,l | RangeError: Length out of range of buffer"),
        (#"DVP('off detach in len', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',1), {valueOf:function(){l.push('l');b.transfer();return 1}}], nt) })"#, "off detach in len | o,l,p | TypeError: Buffer is already detached"),
        (#"DVP('detach in off', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, {valueOf:function(){l.push('o');b.transfer();return 0}}], nt) })"#, "detach in off | o | TypeError: Buffer is already detached"),
        (#"DVP('detach in off len', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, {valueOf:function(){l.push('o');b.transfer();return 0}}, V(l,'l',-1)], nt) })"#, "detach in off len | o | TypeError: Buffer is already detached"),
        (#"DVP('detach in proto', function(nt,l){ var b=new ArrayBuffer(4); var nt2=function(){}.bind(); Object.defineProperty(nt2,'prototype',{get: function(){l.push('p'); b.transfer(); return {}}}); Reflect.construct(DataView, [b, V(l,'o',1)], nt2) })"#, "detach in proto | o,p | TypeError: Buffer is already detached"),
        (#"DVP('shrink in proto off', function(nt,l){ var b=new ArrayBuffer(4,{maxByteLength:8}); var nt2=function(){}.bind(); Object.defineProperty(nt2,'prototype',{get: function(){l.push('p'); b.resize(1); return {}}}); Reflect.construct(DataView, [b, V(l,'o',2)], nt2) })"#, "shrink in proto off | o,p | RangeError: byteOffset exceeds source ArrayBuffer byteLength"),
        (#"DVP('shrink in proto len', function(nt,l){ var b=new ArrayBuffer(4,{maxByteLength:8}); var nt2=function(){}.bind(); Object.defineProperty(nt2,'prototype',{get: function(){l.push('p'); b.resize(2); return {}}}); Reflect.construct(DataView, [b, V(l,'o',1), V(l,'l',2)], nt2) })"#, "shrink in proto len | o,l,p | RangeError: Length out of range of buffer"),
        (#"DVP('ok', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',1), V(l,'l',2)], nt) })"#, "ok | o,l,p | ok"),
        (#"DVP('ok undefined len', function(nt,l){ var b=new ArrayBuffer(4); Reflect.construct(DataView, [b, V(l,'o',1), undefined], nt) })"#, "ok undefined len | o,p | ok"),
        (#"TAP('len -1', function(nt){ Reflect.construct(Int8Array, [-1], nt) })"#, "len -1 |  | RangeError: length cannot be negative"),
        (#"TAP('len 2**53', function(nt){ Reflect.construct(Int8Array, [2**53], nt) })"#, "len 2**53 |  | RangeError: length larger than (2 ** 53) - 1"),
        (#"TAP('len obj-valueOf? (object=arraylike)', function(nt,l){ Reflect.construct(Int8Array, [V(l,'v',2)], nt) })"#, "len obj-valueOf? (object=arraylike) | prototype | ok"),
        (#"TAP('len 2', function(nt){ Reflect.construct(Int8Array, [2], nt) })"#, "len 2 | prototype | ok"),
        (#"TAP('len 1e10', function(nt){ Reflect.construct(Int8Array, [1e10], nt) })"#, "len 1e10 | prototype | RangeError: Out of memory"),
        (#"TAP('len undefined', function(nt){ Reflect.construct(Int8Array, [undefined], nt) })"#, "len undefined | prototype | ok"),
        (#"TAP('len sym', function(nt){ Reflect.construct(Int8Array, [Symbol()], nt) })"#, "len sym |  | TypeError: Cannot convert a symbol to a number"),
        (#"TAP('buf off-1', function(nt,l){ Reflect.construct(Int8Array, [new ArrayBuffer(4), V(l,'o',-1)], nt) })"#, "buf off-1 | prototype,o | RangeError: byteOffset cannot be negative"),
        (#"TAP('buf off3 i32', function(nt,l){ Reflect.construct(Int32Array, [new ArrayBuffer(8), V(l,'o',3)], nt) })"#, "buf off3 i32 | prototype,o | RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"),
        (#"TAP('buf len-1', function(nt,l){ Reflect.construct(Int8Array, [new ArrayBuffer(4), V(l,'o',1), V(l,'l',-1)], nt) })"#, "buf len-1 | prototype,o,l | RangeError: length cannot be negative"),
        (#"TAP('buf det', function(nt,l){ var b=new ArrayBuffer(4); b.transfer(); Reflect.construct(Int8Array, [b, V(l,'o',1), V(l,'l',1)], nt) })"#, "buf det | prototype,o,l | TypeError: Buffer is already detached"),
        (#"TAP('buf det off-1', function(nt,l){ var b=new ArrayBuffer(4); b.transfer(); Reflect.construct(Int8Array, [b, V(l,'o',-1)], nt) })"#, "buf det off-1 | prototype,o | RangeError: byteOffset cannot be negative"),
        (#"TAP('buf off>bl', function(nt,l){ Reflect.construct(Int8Array, [new ArrayBuffer(4), V(l,'o',5)], nt) })"#, "buf off>bl | prototype,o | RangeError: Length out of range of buffer"),
        (#"TAP('buf off+len>bl', function(nt,l){ Reflect.construct(Int8Array, [new ArrayBuffer(4), V(l,'o',1), V(l,'l',4)], nt) })"#, "buf off+len>bl | prototype,o,l | RangeError: Length out of range of buffer"),
        (#"TAP('buf notmult', function(nt,l){ Reflect.construct(Int32Array, [new ArrayBuffer(5), V(l,'o',0)], nt) })"#, "buf notmult | prototype,o | RangeError: ArrayBuffer length minus the byteOffset is not a multiple of the element size"),
        (#"TAP('ta det', function(nt,l){ var t=new Int8Array(2); t.buffer.transfer(); Reflect.construct(Int8Array, [t], nt) })"#, "ta det | prototype | TypeError: Underlying ArrayBuffer has been detached from the view or out-of-bounds"),
        (#"TAP('arraylike', function(nt,l){ Reflect.construct(Int8Array, [{length: V(l,'len',1)}], nt) })"#, "arraylike | prototype,len | ok"),
        (#"TAP('iter', function(nt,l){ Reflect.construct(Int8Array, [{[Symbol.iterator]: function(){ l.push('it'); return [][Symbol.iterator]() }}], nt) })"#, "iter | prototype,it | ok"),
        (#"TAP('ok', function(nt,l){ Reflect.construct(Int8Array, [new ArrayBuffer(4), V(l,'o',1), V(l,'l',2)], nt) })"#, "ok | prototype,o,l | ok"),
        (#"TAP('noargs', function(nt,l){ Reflect.construct(Int8Array, [], nt) })"#, "noargs | prototype | ok"),
        (#"T('i32 off2 len1', function(){ new Int32Array(new ArrayBuffer(8), 2, 1) })"#, "i32 off2 len1 | RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"),
        (#"T('i32 off2', function(){ new Int32Array(new ArrayBuffer(8), 2) })"#, "i32 off2 | RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"),
        (#"T('i32 off12 len1', function(){ new Int32Array(new ArrayBuffer(8), 12, 1) })"#, "i32 off12 len1 | RangeError: Length out of range of buffer"),
        (#"T('i32 off12', function(){ new Int32Array(new ArrayBuffer(8), 12) })"#, "i32 off12 | RangeError: Length out of range of buffer"),
        (#"T('i32 off2 rs', function(){ new Int32Array(new ArrayBuffer(8,{maxByteLength:16}), 2) })"#, "i32 off2 rs | RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"),
        (#"T('i32 off12 rs', function(){ new Int32Array(new ArrayBuffer(8,{maxByteLength:16}), 12) })"#, "i32 off12 rs | RangeError: byteOffset exceeds source ArrayBuffer byteLength"),
        (#"T('i32 off12 rs len1', function(){ new Int32Array(new ArrayBuffer(8,{maxByteLength:16}), 12, 1) })"#, "i32 off12 rs len1 | RangeError: Length out of range of buffer"),
        (#"T('i32 off2 det', function(){ var b=new ArrayBuffer(8); b.transfer(); new Int32Array(b, 2) })"#, "i32 off2 det | RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"),
        (#"T('i32 buf5 off4', function(){ new Int32Array(new ArrayBuffer(5), 4) })"#, "i32 buf5 off4 | RangeError: ArrayBuffer length minus the byteOffset is not a multiple of the element size"),
        (#"T('i32 buf5 off8', function(){ new Int32Array(new ArrayBuffer(5), 8) })"#, "i32 buf5 off8 | RangeError: ArrayBuffer length minus the byteOffset is not a multiple of the element size"),
        (#"T('i32 buf5 rs off8', function(){ new Int32Array(new ArrayBuffer(5,{maxByteLength:16}), 8) })"#, "i32 buf5 rs off8 | RangeError: byteOffset exceeds source ArrayBuffer byteLength"),
        (#"T('i8 det off0', function(){ var b=new ArrayBuffer(8); b.transfer(); new Int8Array(b) })"#, "i8 det off0 | TypeError: Buffer is already detached"),
        (#"T('i8 det len-1', function(){ var b=new ArrayBuffer(8); b.transfer(); new Int8Array(b, 0, -1) })"#, "i8 det len-1 | RangeError: length cannot be negative"),
        (#"T('i32 off2 len-1', function(){ new Int32Array(new ArrayBuffer(8), 2, -1) })"#, "i32 off2 len-1 | RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"),
        (#"T('len huge 2**40', function(){ new Int8Array(new ArrayBuffer(8), 0, 2**40) })"#, "len huge 2**40 | RangeError: Length out of range of buffer"),
    ]

    func testConstructorOrderMatchesIOS27() {
        let rt = JustRuntime(), ctx = rt.newContext()
        defer { rt.teardown() }
        let pre = ctx.eval(source: Self.helpers, filename: "helpers.js")
        XCTAssertFalse(pre.isException); ctx.release(pre)
        var bad: [String] = []
        for (src, want) in Self.ios27 {
            let v = ctx.eval(source: src, filename: "t.js")
            if v.isException { let e = ctx.takeException(); ctx.release(e); bad.append("EXC " + src); continue }
            let got = ctx.string(of: v) ?? "?"
            ctx.release(v)
            if got != want { bad.append("\(src)\n    ios27: \(want)\n    just : \(got)") }
        }
        XCTAssertEqual(bad, [])
    }

    /// arrayiterate.cases.txt line 27 on a 512 MB-stack thread (JustLab's worker): JSC throws RangeError at once;
    /// Just used the whole stack, its join checker scan is linear per level, and the Lab's 2 s deadline killed it.
    func testDeepJoinOnBigStackThrowsQuickly() {
        var result = "", ms = 0.0
        let done = DispatchSemaphore(value: 0)
        let t = Thread {
            let rt = JustRuntime(), ctx = rt.newContext()
            let t0 = CFAbsoluteTimeGetCurrent()
            let v = ctx.eval(source: "var a = []; for (var i = 0; i < 200000; i++) a = [a]; try { String(a) } catch (e) { e.name }",
                             filename: "t.js")
            ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            if v.isException { let e = ctx.takeException(); result = "EXC " + (ctx.string(of: e) ?? "?"); ctx.release(e) }
            else { result = ctx.string(of: v) ?? "?"; ctx.release(v) }
            rt.teardown()
            done.signal()
        }
        t.stackSize = 512 << 20
        t.start()
        done.wait()
        XCTAssertEqual(result, "RangeError")
        XCTAssertLessThan(ms, 1500, "deep join took \(ms) ms")
    }
}
