// PositionsTests.swift — PARSE-21 (Compiler/Positions.swift, Runtime/SourcePositions.swift).
//
//   testSiteKinds          the position of every recorded site kind (call, method call, new, member read / write,
//                          identifier, binary, statement start) through the new front end (JUST_NEWFRONT's pipeline)
//   testExactAfterPasses   the same program under all 16 pass combinations (JUST_BORROW/FUSE/ESCAPE/REGISTER on/off):
//                          call sites identical, property sites contained
//   testExprSpans          "(evaluating 'w.C[b]')" / "(In 'o.f()'...)" texts
//   testLineColumn         source offset -> line / UTF-16 column agrees with JustLineMap (CRLF, LS, astral)
//   testToStringSpans      Function.prototype.toString spans = jsc (table generated from the system jsc)
//   testCodeToString       the same through compiled code (justFunctionSourceText)

import XCTest
import Foundation
@testable import Just

final class PositionsTests: XCTestCase {

    func heap() -> JustHeapPtr { var o = JustOptions(); return withUnsafePointer(to: &o) { justHeapCreate($0) } }

    func compile(_ src: String, _ h: JustHeapPtr, flags: JustLowerFlags = JustLowerFlags()) throws -> UnsafeMutablePointer<JustCode> {
        var out = ""
        return try JustNewFront.compileScript(src, heap: h, dump: false, flags: flags, dumpOut: &out).code
    }

    /// Every instruction of `c` (op, first word).
    func instrs(_ c: UnsafeMutablePointer<JustCode>) -> [(op: JOp, word: Int)] {
        var r: [(JOp, Int)] = []
        var w = 0
        while w < Int(c.pointee.opCount) {
            let op = JOp(rawValue: UInt8(truncatingIfNeeded: c.pointee.ops[w]))!
            r.append((op, w)); w += 1 + justOperandCount(op)
        }
        return r
    }
    func isCall(_ o: JOp) -> Bool { o == .call || o == .callMethod || o == .callCtor || o == .callMethodJ || o == .callMethodPush || o == .callJ }
    func isProp(_ o: JOp) -> Bool {
        switch o {
        case .getField, .getFieldB, .getField2, .putField, .putFieldB, .getLocField, .getArgField, .arithFF, .arithLF2L,
             .thisFieldArith, .retThisField, .getFieldIn, .getFieldBIn, .getLocFieldIn, .getField2In, .getField2Proto, .putFieldIn, .putFieldBIn,
             .getArgFieldIn, .getFieldALen, .getFieldBALen, .getLocFieldALen, .getArgFieldALen:
            return true
        default: return false
        }
    }
    func offsets(_ c: UnsafeMutablePointer<JustCode>, _ pick: (JOp) -> Bool) -> [Int] {
        instrs(c).filter { pick($0.op) }.compactMap { justCodeSourceOffset(c, $0.word) }
    }
    /// Offset of `needle` (the nth occurrence) + `plus`, in UTF-8 bytes.
    func at(_ s: String, _ needle: String, plus: Int = 0, nth: Int = 0) -> Int {
        var from = s.startIndex, r: Range<String.Index>? = nil
        for _ in 0...nth { r = s.range(of: needle, range: from..<s.endIndex); from = r!.upperBound }
        return s.utf8.distance(from: s.utf8.startIndex, to: r!.lowerBound) + plus
    }

    static let program = """
    var o = {a: {b: 1}}; function F() {} function f(x) { return 1 }
    f(1);
    o.m(2);
    new F(3);
    new F;
    var q = o.a.b;
    o.a.b = 5;
    zz;
    var t = o . a . b ( 1 ) ;
    """

    func testSiteKinds() throws {
        let h = heap(); defer { justHeapDestroy(h) }
        let s = PositionsTests.program
        let c = try compile(s, h)
        // Calls, in order: f(1) (callee end), o.m(2), new F(3), new F (start of `new`), o.a.b(1) with spaces.
        let calls = offsets(c, isCall)
        XCTAssertEqual(calls, [at(s, "f(1)", plus: 1), at(s, "o.m(2)", plus: 3), at(s, "F(3)", plus: 1), at(s, "new F;"),
                               at(s, "o . a . b ( 1 )", plus: 9)])
        // Property sites: the `.` of every access (`o.m` fetch, `o.a`, `.b`, the stores).
        let props = Set(offsets(c, isProp))
        for p in [at(s, "o.m(2)", plus: 1), at(s, "o.a.b;", plus: 1), at(s, "o.a.b;", plus: 3),
                  at(s, "o.a.b = 5", plus: 1), at(s, "o.a.b = 5", plus: 3), at(s, "o . a . b", plus: 2), at(s, "o . a . b", plus: 6)] {
            XCTAssertTrue(props.contains(p), "no property site at \(p)")
        }
        // Identifier reference: the END of the name (ReferenceError position).
        let gv = Set(offsets(c, { $0 == .getVar }))
        XCTAssertTrue(gv.contains(at(s, "zz;", plus: 2)))
        // Line / column through the table.
        let first = instrs(c).first { isCall($0.op) }!
        let lc = justCodePosition(c, first.word)
        XCTAssertEqual(lc.line, 2); XCTAssertEqual(lc.col, 2)          // `f(1);` on line 2: the `(` is column 2
        // Any word inside the instruction maps to the same site.
        XCTAssertEqual(justCodeSourceOffset(c, first.word + 2), justCodeSourceOffset(c, first.word))
    }

    func testStatementAndBinaryAndThrow() throws {
        let h = heap(); defer { justHeapDestroy(h) }
        let s = "function g(a, b) {\n  var s = 0;\n  s = a.x + b;\n  throw s;\n}\n"
        let c = try compile(s, h)
        let g = c.pointee.children[0]!
        let thr = instrs(g).first { $0.op == .throw_ }!
        XCTAssertEqual(justCodeSourceOffset(g, thr.word), at(s, "throw s"))
        XCTAssertEqual(justCodePosition(g, thr.word).line, 4)
        // The add: left operand start (JSC), through whatever fused form carries it.
        let adds = instrs(g).filter { [.add, .rbin, .rbinLL, .arithLF2L, .arithFF, .arithLL2L].contains($0.op) }
        XCTAssertFalse(adds.isEmpty)
        let offs = Set(adds.compactMap { justCodeSourceOffset(g, $0.word) })
        XCTAssertTrue(offs.contains(at(s, "a.x + b") ) || offs.contains(at(s, "a.x + b", plus: 1)), "add offsets \(offs)")
    }

    func testExactAfterPasses() throws {
        let src = PositionsTests.program + """

        function w(a, b) { var s = 0; for (var i = 0; i < 10; i++) { s = s + a.x; s = s + b.y; s = s + i } return s + a.f(b) }
        w({x: 1, y: 2, f: function (v) { return v }}, {y: 1});
        """
        var base: [Int]? = nil, baseW: [Int]? = nil
        for bits in 0..<16 {
            let fl = JustLowerFlags(borrow: bits & 1 != 0, fuse: bits & 2 != 0, escape: bits & 4 != 0, register: bits & 8 != 0)
            let h = heap(); defer { justHeapDestroy(h) }
            let c = try compile(src, h, flags: fl)
            let calls = offsets(c, isCall)
            let w = c.pointee.children[2]!      // F, f, w
            let wc = offsets(w, isCall)
            if base == nil { base = calls; baseW = wc }
            XCTAssertEqual(calls, base, "program calls, flags \(bits)")
            XCTAssertEqual(wc, baseW, "w calls, flags \(bits)")
            // Every `a.x` / `b.y` / `a.f` access of w keeps its `.` site whatever fused it.
            let props = Set(offsets(w, isProp))
            for p in [at(src, "a.x", plus: 1), at(src, "b.y", plus: 1), at(src, "a.f(b)", plus: 1)] {
                XCTAssertTrue(props.contains(p), "property site \(p) missing, flags \(bits)")
            }
        }
        XCTAssertEqual(baseW?.count, 1)
    }

    /// Columns checked against the system jsc (`Error().stack` of the same statement inside `t(function(){ ... })`,
    /// prefix `t(function(){ ` = 14 columns): member access = the `.`, call = end of callee, identifier = its end,
    /// `new X` without arguments = start, binary = start, parenthesized callee includes `)`.
    func testJscColumns() throws {
        let cases: [(String, (JOp) -> Bool, Int)] = [
            ("U  . m ();", { $0 == .getField2 }, 18), ("U  . m ();", { $0 == .callMethod }, 21),
            ("o.q  (3) ;", { $0 == .callMethod }, 18),
            ("x_u ;", { $0 == .getVar }, 18),
            ("o.q . x = 3 ;", { $0 == .putField }, 19),
            ("(void 0)();", { $0 == .call }, 23),
            ("new  o.q ;", { $0 == .callCtor }, 15),
            ("o.q .  x ;", { $0 == .getField }, 16),
            ("var r = 1 +   S;", { $0 == .add || $0 == .rbin || $0 == .arithConst }, 23),
        ]
        for (stmt, pick, col) in cases {
            let h = heap(); defer { justHeapDestroy(h) }
            let c = try compile("function t(){ \(stmt) }", h)
            let f = c.pointee.children[0]!
            let w = instrs(f).first { pick($0.op) }
            XCTAssertNotNil(w, stmt)
            if let w { XCTAssertEqual(justCodePosition(f, w.word).col, col, stmt) }
        }
    }

    func testExprSpans() throws {
        let h = heap(); defer { justHeapDestroy(h) }
        let s = "var o = {a: {}}; o.f(1); var z = o.a.b.c;"
        let c = try compile(s, h)
        var texts: [String] = []
        for i in instrs(c) { if let t = justCodeExprText(c, i.word) { texts.append(t) } }
        XCTAssertTrue(texts.contains("o.f(1)"), "\(texts)")
        XCTAssertTrue(texts.contains("o.a.b"), "\(texts)")          // the failing read of `.c`'s object
        XCTAssertTrue(texts.contains("o.f"), "\(texts)")            // the method fetch
        // A word that is not an instruction with a span has none.
        XCTAssertNil(justCodeExprSpan(c, 0))
    }

    func testLineColumn() {
        let srcs = ["a\nbb\r\nccc\rd\u{2028}e\u{2029}f", "x = '\u{e9}\u{1D4B3}z'; y\nq", "", "\n\n"]
        for s in srcs {
            let bytes = Array(s.utf8)
            let js = bytes.withUnsafeBufferPointer { justSourceCreate($0) }
            defer { justSourceRelease(js) }
            bytes.withUnsafeBufferPointer { b in
                var map = JustLineMap(b)
                for off in 0...bytes.count {
                    // only offsets on a character boundary
                    if off < bytes.count, bytes[off] & 0xC0 == 0x80 { continue }
                    let want = map.lineColumn(off), got = justSourceLineColumn(js, off)
                    XCTAssertEqual(got.line, want.line, "line at \(off) of \(s.debugDescription)")
                    XCTAssertEqual(got.col, want.column, "col at \(off) of \(s.debugDescription)")
                }
            }
        }
    }

    func testToStringSpans() throws {
        for (src, texts) in positionsToStringCases {
            let h = heap(); defer { justHeapDestroy(h) }
            let bytes = Array(src.utf8)
            let got: [String] = try bytes.withUnsafeBufferPointer { buf in
                let atoms = JustParserAtoms(sink: JustAtomSink(heap: h))
                var opts = JustCompileOptions(); opts.kind = .script
                let ast = try JustParser.parse(source: buf, atoms: atoms, options: opts)
                var r: [String] = []
                for i in 1..<ast.funcs.count {
                    let f = ast.funcs[i]
                    r.append(String(decoding: buf[Int(f.srcStart)..<Int(f.srcEnd)], as: UTF8.self))
                }
                // A class without an explicit constructor has no function record: its text is the class node's span
                // (PARSE-19 gives the synthesized constructor that span).
                for i in 1..<ast.nodes.count where ast.nodes[i].kind == .classNode {
                    r.append(String(decoding: buf[Int(ast.nodes[i].start)..<Int(ast.nodes[i].end)], as: UTF8.self))
                }
                return r
            }
            for t in texts { XCTAssertTrue(got.contains(t), "\(t.debugDescription) not a span of \(src.debugDescription): \(got)") }
        }
    }

    func testCodeToString() throws {
        let h = heap(); defer { justHeapDestroy(h) }
        let s = "function  f ( a , b )  { return a+b }  var g = function  ( a ){ return a }; var ar = (a, b) => a + b ;"
        let c = try compile(s, h)
        var texts: [String] = []
        for i in 0..<Int(c.pointee.childCount) { texts.append(justFunctionSourceText(c.pointee.children[i]!) ?? "nil") }
        XCTAssertEqual(texts, ["function  f ( a , b )  { return a+b }", "function  ( a ){ return a }", "(a, b) => a + b"])
        XCTAssertEqual(justFunctionSourceText(c), s)
    }
}
