// QuickenTests — CORE-23: the interpreter fast paths added for methodcall / exprtree / floatloop.
// Each program runs its site enough times to quicken, then feeds the case that must de-specialize
// (overflow, -0, a type change, a non-object `this`), so both the fast handler and its fallback run.
// Expected values are JavaScriptCore's (`jsc --useJIT=false`).

import XCTest
@testable import Just

final class JustQuickenTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }
    private func fails(_ source: String, _ prefix: String, file: StaticString = #filePath, line: UInt = #line) {
        let (_, err, _) = JustEngine.run(source: source, filename: "<test>")
        XCTAssertTrue(err?.hasPrefix(prefix) == true, "got \(err ?? "no error")", file: file, line: line)
    }

    // thisFieldArith: `this.f op= b` as one op (b an argument, a local or a constant).
    func testThisFieldArith() {
        eval("function P(){ this.v=0; } P.prototype.inc=function(n){ this.v+=n; return this.v; }; var p=new P(); for(var i=0;i<10;i++) p.inc(i); p.v", "45")
        eval("function P(){ this.v=0; } P.prototype.inc=function(){ var k=3; this.v+=k; this.v-=1; return this.v; }; var p=new P(); p.inc(); p.inc()", "4")
        eval("function P(){ this.v=7; } P.prototype.f=function(n){ this.v&=n; this.v|=8; this.v^=1; return this.v; }; var p=new P(); p.f(3)", "10")
        eval("function P(){ this.v=1.5; } P.prototype.inc=function(n){ this.v*=n; return this.v; }; var p=new P(); p.inc(2); p.inc(0.5)", "1.5")
    }
    func testThisFieldArithOverflowAndShapes() {
        eval("function P(){ this.v=2147483647; } P.prototype.inc=function(n){ this.v+=n; return this.v; }; var p=new P(); p.inc(1); p.inc(1)", "2147483649")
        // two receiver shapes at one site, and a property found on the prototype (the write adds an own one)
        eval("function P(){ this.v=0; } P.prototype.inc=function(n){ this.v+=n; return this.v; }; var a=new P(), b={w:1,v:10,inc:P.prototype.inc}; a.inc(1)+b.inc(2)+a.inc(3)+b.inc(4)", "33")
        eval("function P(){ } P.prototype.v=100; P.prototype.inc=function(n){ this.v+=n; return this.v; }; var p=new P(); p.inc(1); p.inc(1)+P.prototype.v", "202")
    }
    func testThisFieldSloppyAndStrictThis() {
        eval("var v=3; function g(n){ this.v+=n; return this.v; } g(4)+g(1)", "15")
        eval("function g(){ return this.v; } var v=12; g()", "12")
        fails("\"use strict\"; function g(n){ this.v+=n; return 1; } g(1)", "TypeError")
        fails("\"use strict\"; function g(){ return this.v; } g()", "TypeError")
    }
    // retThisField: `return this.f` (owned result; a constructor's `return <primitive>` still yields `this`).
    func testRetThisField() {
        eval("function P(){ this.v={a:1}; } P.prototype.get=function(){ return this.v; }; var p=new P(); var o=p.get(); o.a=5; p.get().a", "5")
        eval("function P(){ this.v=1; return this.v; } var p=new P(); p.v", "1")
        eval("function P(){ this.v=1; } P.prototype.get=function(){ return this.w; }; var p=new P(); p.get() === undefined", "true")
    }
    // rmulLLi / rmulLKi: int products, back to the generic op on overflow or -0.
    func testIntMultiplyQuickened() {
        eval("function f(){ let s=1; for(let i=1;i<40;i++){ s = s*i; } return s } f()", "2.0397882081197442e+46")
        eval("function f(){ let s=1; for(let i=1;i<40;i++){ s = (s*i)|0; } return s } f()", "0")
        eval("function f(){ let r=0; for(let i=3;i>-3;i--){ let z = i*0; r = r + 1/z; } return r } f()", "NaN")
        eval("function f(){ let r=0; for(let i=-3;i<3;i++){ let z = (i*0)|0; r = r + 1/z; } return r } f()", "Infinity")
        eval("function f(){ let a=65536, s=0; for(let i=0;i<3;i++){ s = a*a; } return s } f()", "4294967296")
        eval("function f(){ let s=0, t=1; for(let i=0;i<3000;i++){ s = (s + i*3 - (i>>1) + (t & 7)) | 0; t = t + s & 1023; } return s + t; } f()", "11258165")
        eval("function f(){ let s=0, t=1; for(let i=0;i<3000;i++){ s = (s + i*300000 - (i>>1) + (t & 7)) | 0; t = t + s & 1023; } return s + t; } f()", "928031333")
    }
    // arithLC2Ld: a double local through constant + - *; an int input goes back to arithLC2L.
    func testDoubleConstChain() {
        eval("function f(){ let s=0.5; for(let i=0;i<3000;i++){ s=s*1.0000001+0.25; } return s } f()", "750.6126237621551")
        eval("function f(){ let s=0.5; for(let i=0;i<10;i++){ s=s*2-1; } return s } f()", "-511")
        eval("function h(x){ let s=x; for(let i=0;i<3;i++){ s=s*1.5+0.25; } return s } h(0.5)+h(2)+h(0.5)", "13.6875")
        eval("function f(){ let s=0.5; for(let i=0;i<5;i++){ s=s*2+0.5; } s=3; for(let i=0;i<5;i++){ s=s*2+0.5; } return s } f()", "111.5")
    }
    // incLtBri: `++i < K` back-edges, including the int32 limit and a double counter.
    func testIncLessThanBranch() {
        eval("function f(){ let s=0; for(let i=0;i<10;i++){ s+=i; } return s } f()", "45")
        eval("function f(){ let s=0; for(let i=2147483640;i<2147483647;i++){ s=s+1; } return s } f()", "7")
        eval("function f(){ let s=0; for(let i=0.5;i<10;i++){ s+=i; } return s } f()", "50")
    }
}
