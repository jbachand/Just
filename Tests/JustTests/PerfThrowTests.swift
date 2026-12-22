// PerfThrowTests.swift — PERF-THROW: the dense integer `switch` jump table (`switchJmp`, Compiler/EmitStmtCore.swift
// denseSwitchTable), the Array element / `length` fast paths (VM/Ops16.swift getByVal, VM/IC.swift justGetFieldMiss),
// and the capture-time stack work (Runtime/Stack.swift). Expected values: the system jsc, `String((0, eval)(src))`.

import XCTest
@testable import Just

final class PerfThrowTests: XCTestCase {

    func runNew(_ src: String) -> String {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        let entry: UnsafeMutablePointer<JustCode>
        do { entry = try JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code }
        catch { return "compile \(error)" }
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return "THROW " + justExceptionText(h) }
        let t = justDisplay(v); justFree(h, v); return t
    }

    static let cases: [(String, String)] = [
        ("function f(x){switch(x){case 0:return 'a';case 1:return 'b';case 2:return 'c';case 3:return 'd';default:return 'z'}} [0,1,2,3,4,-1,2.0,1.5,-0,NaN,'1',null,undefined,4/2].map(f).join()",
         "a,b,c,d,z,z,c,z,a,z,z,z,z,c"),
        ("function f(x){var r='';switch(x){case 5:r+='5';case 6:r+='6';break;case 7:r+='7';case 8:r+='8';}return r+'|'} [4,5,6,7,8,9].map(f).join()",
         "|,56|,6|,78|,8|,|"),
        ("function f(x){switch(x){case -2:return 1;case -1:return 2;case 0:return 3;case 1:return 4;case 1:return 99;default:return 0}} [-3,-2,-1,0,1,2].map(f).join()",
         "0,1,2,3,4,0"),
        ("function f(x){switch(x){case 10:return 1;default:return 9;case 12:return 2;case 14:return 3;case 16:return 4}} [10,11,12,13,14,15,16,17].map(f).join()",
         "1,9,2,9,3,9,4,9"),
        ("function f(x){var s=0;for(var i=0;i<3;i++){switch(x+i){case 1:s+=1;continue;case 2:s+=10;break;case 3:s+=100;break;case 4:s+=1000;}s+=5}return s} [0,1,2,3].map(f).join()",
         "21,121,1125,1115"),
        ("function f(x){switch(x){case 0:let y=1;return y;case 1:return typeof y;case 2:case 3:return 'x'}return 'n'} [0,2,3,4].map(f).join()",
         "1,x,x,n"),
        ("function f(x){switch(x){case 0x7fffffff:return 1;case 2147483646:return 2;case 2147483645:return 3;case 2147483644:return 4}return 0} [2147483647,2147483646,2147483644,2147483648,0].map(f).join()",
         "1,2,4,0,0"),
        ("var a=[1,2,,4]; var s=0; for (var i=0;i<6;i++){ s+= (a[i]===undefined?100:a[i]) } s+':'+a.length",
         "307:4"),
        ("var a=[]; a.length; Object.defineProperty(Array.prototype,'3',{get:function(){return 7},configurable:true}); var b=[1,2,3,,5]; var r=b[3]+':'+b[-1]+':'+b[9]; delete Array.prototype[3]; r",
         "7:undefined:undefined"),
        ("var e; try { throw new Error('m') } catch(x) { e = x } typeof e.stack + ':' + (e.line>0)",
         "string:true"),
    ]

    func testCases() {
        for (src, want) in Self.cases { XCTAssertEqual(runNew(src), want, src) }
    }

    /// A dense integer switch compiles to one switchJmp (no compare chain); a sparse one keeps the chain.
    func testSwitchJmpEmitted() throws {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        func ops(_ src: String) throws -> String {
            var dump = ""
            _ = try JustNewFront.compileScript(src, heap: h, dump: true, dumpOut: &dump)
            return dump
        }
        let dense = try ops("function f(x){switch(x){case 0:return 1;case 1:return 2;case 2:return 3;case 3:return 4}} f(1)")
        XCTAssertTrue(dense.contains("switchJmp"), dense)
        let sparse = try ops("function f(x){switch(x){case 0:return 1;case 100:return 2;case 200:return 3;case 300:return 4}} f(1)")
        XCTAssertFalse(sparse.contains("switchJmp"), sparse)
        let strs = try ops("function f(x){switch(x){case 'a':return 1;case 1:return 2;case 2:return 3;case 3:return 4}} f(1)")
        XCTAssertFalse(strs.contains("switchJmp"), strs)
    }
}
