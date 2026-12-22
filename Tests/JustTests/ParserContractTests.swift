// ParserContractTests.swift — PARSE-00: the frozen front-end contract (Token.swift, AST.swift, AtomSink.swift,
// CompileOptions.swift). A failure here means a PARSE-02..13 package changed the contract: append, never renumber.

import XCTest
@testable import Just

final class ParserContractTests: XCTestCase {

    func testTokenNumbersAreJeffJS() {
        // JeffJS Core/JeffJSConstants.swift JSTokenType.
        XCTAssertEqual([JT.number, JT.string, JT.template, JT.ident, JT.regexp, JT.divAssign, JT.privateName, JT.eof],
                       [128, 129, 130, 131, 132, 133, 135, 136])
        XCTAssertEqual([JT.shlAssign, JT.nullishAssign, JT.shl, JT.optionalChain], [137, 150, 151, 168])
        XCTAssertEqual([JT.kNull, JT.kSuper, JT.kImplements, JT.kLet, JT.kStatic, JT.kYield, JT.kAwait, JT.kOf, JT.kAccessor],
                       [169, 204, 205, 207, 212, 213, 214, 215, 216])
        XCTAssertEqual(JT.count, 217)
        XCTAssertEqual(justTokenSpellings.count, JT.count - JT.divAssign)
        XCTAssertEqual(JT.spelling(JT.kInstanceof), "instanceof")
        XCTAssertEqual(JT.spelling(JT.shrAssign), ">>>=")
        XCTAssertEqual(JT.spelling(JT.optionalChain), "?.")
        XCTAssertEqual(JT.spelling(JT.lbrace), "{")
        XCTAssertEqual(JT.name(JT.eof), "end of input")
        XCTAssertTrue(JT.isAssignOp(JT.assign) && JT.isAssignOp(JT.divAssign) && JT.isAssignOp(JT.nullishAssign))
        XCTAssertFalse(JT.isAssignOp(JT.eq) || JT.isAssignOp(JT.shl))
        XCTAssertTrue(JT.isReserved(JT.kClass) && !JT.isReserved(JT.kLet))
        XCTAssertTrue(JT.isStrictReserved(JT.kLet) && JT.isStrictReserved(JT.kYield) && !JT.isStrictReserved(JT.kAwait))
        XCTAssertTrue(JT.isIdentifierName(JT.ident) && JT.isIdentifierName(JT.kIf) && !JT.isIdentifierName(JT.string))
    }

    func testOperatorMaps() {
        XCTAssertEqual(BinOp.of(token: JT.plus), .add)
        XCTAssertEqual(BinOp.of(token: JT.kIn), .in)
        XCTAssertNil(BinOp.of(token: JT.land))
        XCTAssertEqual(AssignOp.of(token: JT.powAssign)?.compoundBinOp, .pow)
        XCTAssertEqual(AssignOp.of(token: JT.xorAssign)?.compoundBinOp, .bitXor)
        XCTAssertEqual(AssignOp.of(token: JT.nullishAssign)?.compoundLogicalOp, .nullish)
        XCTAssertNil(AssignOp.assign.compoundBinOp)
        XCTAssertNil(AssignOp.assign.compoundLogicalOp)
    }

    func testLayouts() {
        XCTAssertEqual(MemoryLayout<ASTNode>.size, 32)
        XCTAssertEqual(MemoryLayout<ASTNode>.stride, 32)
        XCTAssertEqual(MemoryLayout<JustLit>.size, 9)
        XCTAssertNotNil(NK(rawValue: UInt8(NK.count - 1)))
        XCTAssertNil(NK(rawValue: UInt8(NK.count)))
        XCTAssertEqual(NK(rawValue: UInt8(NK.count - 1)), .importAttribute)
    }

    func testArenaListsAndNumbers() {
        var src = Array("a + 1.5".utf8)
        src.withUnsafeBufferPointer { b in
            let ast = JustAST(source: b)
            XCTAssertEqual(ast.nodeCount, 0)
            let outer = ast.listMark()
            let x = ast.add(.identifier, start: 0, end: 1, a: 42)
            ast.listPush(x)
            let inner = ast.listMark()
            ast.listPush(ast.addNumber(1.5, start: 4, end: 7))
            ast.listPush(astNone)
            let il = ast.listEnd(inner)
            let seq = ast.add(.sequence, start: 0, end: 7, a: il.start, b: il.count)
            ast.listPush(seq)
            let ol = ast.listEnd(outer)
            XCTAssertEqual(ol.count, 2)
            XCTAssertEqual(Array(ast.items(ol)), [x, seq])
            XCTAssertEqual(ast.listAB(seq), il)
            let n = ast.items(il)[0]
            XCTAssertEqual(ast.kind(n), .numberLit)
            XCTAssertEqual(ast.number(n), 1.5)
            XCTAssertEqual(ast.number(ast.addNumber(-0.0, start: 0, end: 0)).sign, .minus)
            XCTAssertEqual(ast.text(n), "1.5")
            XCTAssertEqual(ast[x].a, 42)
            let l = ast.addLit(JustLit(start: 0, count: 1, kind: .sourceASCII))
            XCTAssertEqual(ast.litString(ast.lit(Int(l))), "a")
            ast.arena.units.append(0xD800)
            XCTAssertEqual(ast.litUnits(JustLit(start: 0, count: 1, kind: .units16)), [0xD800])
            XCTAssertEqual(ast.addFunc(ASTFunc()), 0)
        }
    }

    func testParserAtomsCache() {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: h))
        XCTAssertEqual(atoms.keyword(JT.kClass), justAtom(h, "class"))
        XCTAssertEqual(atoms.of, justAtom(h, "of"))
        XCTAssertEqual(atoms.async_, justAtom(h, "async"))
        var src = Array("foo bar foo".utf8)
        src.withUnsafeBufferPointer { b in
            func hash(_ s: Int, _ n: Int) -> UInt32 {
                var hh = JustParserAtoms.hashSeed
                for i in s..<(s + n) { hh = JustParserAtoms.hashStep(hh, b[i]) }
                return hh
            }
            let before = atoms.misses
            let a1 = atoms.atom(b.baseAddress!, 0, 3, hash: hash(0, 3))
            let a2 = atoms.atom(b.baseAddress!, 4, 3, hash: hash(4, 3))
            let a3 = atoms.atom(b.baseAddress!, 8, 3, hash: hash(8, 3))
            XCTAssertEqual(a1, a3)
            XCTAssertNotEqual(a1, a2)
            XCTAssertEqual(a1, justAtom(h, "foo"))
            XCTAssertEqual(atoms.misses - before, 2)
        }
        // Growth keeps every entry.
        var many = [UInt8]()
        for i in 0..<3000 { many += Array("n\(i) ".utf8) }
        many.withUnsafeBufferPointer { b in
            var s = 0, ids: [JustAtom] = []
            while s < b.count {
                var e = s; while b[e] != 0x20 { e += 1 }
                var hh = JustParserAtoms.hashSeed
                for i in s..<e { hh = JustParserAtoms.hashStep(hh, b[i]) }
                ids.append(atoms.atom(b.baseAddress!, s, e - s, hash: hh))
                s = e + 1
            }
            XCTAssertEqual(Set(ids).count, 3000)
            XCTAssertEqual(ids[1234], justAtom(h, "n1234"))
        }
    }

    func testLineMap() {
        var src = Array("ab\ncd\r\nef\u{2028}g\u{1F600}h".utf8)
        src.withUnsafeBufferPointer { b in
            var m = JustLineMap(b)
            XCTAssertEqual(m.lineColumn(0).line, 1)
            XCTAssertEqual(m.lineColumn(1).column, 2)
            XCTAssertEqual(m.lineColumn(3).line, 2)
            XCTAssertEqual(m.lineColumn(7).line, 3)
            XCTAssertEqual(m.lineColumn(12).line, 4)                  // after LS
            let h = b.count - 1                                        // 'h' after a 4-byte emoji: 2 UTF-16 units
            XCTAssertEqual(m.lineColumn(h).column, 4)
            XCTAssertEqual(m.lineColumn(0, baseLine: 10, baseColumn: 5).column, 5)
            var e = JustParseError("Unexpected EOF", offset: 4)
            m.locate(&e)
            XCTAssertEqual(e.description, "2:2: Unexpected EOF")
        }
    }

    func testCompileOptions() {
        var o = JustCompileOptions()
        XCTAssertFalse(o.startsStrict)
        o.kind = .module
        XCTAssertTrue(o.startsStrict && o.isModule)
        XCTAssertFalse(o.lazy)                                         // D69: wave 1 is eager
    }
}
