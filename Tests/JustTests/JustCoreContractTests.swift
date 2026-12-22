// JustCoreContractTests — CORE-00: the frozen Core v2 layout (JUST_PORT.md §2) and the
// pieces of the contract CORE-00 implements (h.exception channel, ABI v2, class table,
// shape property flags, immortal atoms, the embedding facade).

import XCTest
@testable import Just

final class JustCoreContractTests: XCTestCase {
    func testRecordSizes() {
        XCTAssertEqual(MemoryLayout<JustValue>.size, 8)
        XCTAssertEqual(MemoryLayout<JustObject>.size, 64)            // D8: exactly 64 B
        XCTAssertEqual(MemoryLayout<JustObject>.stride, 64)
        XCTAssertEqual(justRecordBytes, 96)                           // + 4 inline slots = 96 B per plain object (§11b)
        XCTAssertEqual(MemoryLayout<JustCellHeader>.size, 8)
        XCTAssertEqual(MemoryLayout<JustAccessor>.size, 24)           // D19
        XCTAssertEqual(MemoryLayout<JustString>.size, 24)             // D33: units inline at +24
        XCTAssertEqual(MemoryLayout<JustSymbol>.size, 24)
        XCTAssertEqual(MemoryLayout<JustBigInt>.size, 16)
        XCTAssertEqual(MemoryLayout<JustNativeMeta>.size, 8)          // packed in word b
        XCTAssertEqual(MemoryLayout<JustJob>.size, 40)                // D44
        XCTAssertEqual(MemoryLayout<JustPosEntry>.size, 8)            // D39
    }

    func testObjectFieldOffsets() {
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.rc), 0)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.classID), 4)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.flags), 6)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.realm), 7)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.gcPrev), 8)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.gcNext), 16)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.shape), 24)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.slots), 32)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.slotCap), 40)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.u32), 44)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.a), 48)
        XCTAssertEqual(MemoryLayout<JustObject>.offset(of: \JustObject.b), 56)
        // rc at offset 0 of every cell (D2)
        XCTAssertEqual(MemoryLayout<JustString>.offset(of: \JustString.rc), 0)
        XCTAssertEqual(MemoryLayout<JustSymbol>.offset(of: \JustSymbol.rc), 0)
        XCTAssertEqual(MemoryLayout<JustBigInt>.offset(of: \JustBigInt.rc), 0)
        XCTAssertEqual(MemoryLayout<JustShape>.offset(of: \JustShape.rc), 0)
        XCTAssertEqual(MemoryLayout<JustVarRef>.offset(of: \JustVarRef.rc), 0)
        XCTAssertEqual(MemoryLayout<JustAccessor>.offset(of: \JustAccessor.rc), 0)
    }

    func testValueTags() {
        XCTAssertTrue(JustValue.int(3).isNumber && JustValue.int(3).isInt && !JustValue.int(3).isCell)
        XCTAssertTrue(JustValue.double(.nan).isDouble)
        XCTAssertEqual(JustValue.double(-.nan).bits, 0x7FF8_0000_0000_0000)
        let fake = UnsafeMutablePointer<JustString>(bitPattern: 0x1000)!
        let s = JustValue.string(fake)
        XCTAssertTrue(s.isString && s.isCell && !s.isObj && !s.isNumber)
        XCTAssertEqual(s.strPtr, fake)
        XCTAssertTrue(JustValue.symbol(UnsafeMutablePointer(bitPattern: 0x2000)!).isSymbol)
        XCTAssertTrue(JustValue.bigint(UnsafeMutablePointer(bitPattern: 0x3000)!).isBigInt)
        XCTAssertFalse(JustValue.undefined.isCell)
        XCTAssertTrue(justSameValue(.int(1), .double(1)))             // D6: one number, two encodings
        XCTAssertFalse(justSameValue(.double(0), .double(-0.0)))
        XCTAssertTrue(justSameValueZero(.double(.nan), .double(.nan)))
        XCTAssertEqual(justNumber(2.0).bits, JustValue.int(2).bits)
        XCTAssertFalse(justNumber(-0.0).isInt)
    }

    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }

    func testAtomsAreImmortalAndIndexTagged() {
        withHeap { h in
            XCTAssertEqual(justAtom(h, "prototype"), JA.prototype)
            XCTAssertEqual(justAtom(h, "length"), JA.length)
            let a = justAtom(h, "fooBar")
            XCTAssertEqual(justAtom(h, "fooBar"), a)
            XCTAssertEqual(justAtomToSwiftString(h, a), "fooBar")
            let i = justAtom(h, "42")
            XCTAssertTrue(justAtomIsIndex(i)); XCTAssertEqual(justAtomIndex(i), 42)
            XCTAssertFalse(justAtomIsIndex(justAtom(h, "042")))
            XCTAssertFalse(justAtomIsIndex(justIndexAtom(h, 0xFFFF_FFFE)))
        }
    }

    func testExceptionChannelBuildsAnErrorObject() {
        withHeap { h in
            let r = justThrow(h, .typeError, .notAFunction)
            XCTAssertTrue(r.isException)
            XCTAssertTrue(justHasException(h))
            let e = justTakeException(h)
            XCTAssertTrue(e.isObj)
            XCTAssertEqual(e.objPtr.pointee.classID, JustClass.error.rawValue)
            XCTAssertEqual(justErrorText(h, e), "TypeError: undefined is not a function")   // JSC base text (CORE-08, D37); was the placeholder "not a function"
            XCTAssertEqual(e.objPtr.pointee.shape.pointee.proto, justIntrinsicObject(h, .typeErrorProto))
            justFree(h, e)
            XCTAssertFalse(justHasException(h))
        }
    }

    func testNativeABIv2CalleeDataAndConstructBit() {
        withHeap { h in
            let fn: JustNativeFn = { hp, this, argv, argc, callee in
                let h = justHeap(hp)
                _ = h
                let d = justData(callee, 0).pointee
                let k = Int32(justMagic(callee))
                return JustValue.int(justArg(argv, argc, 0).int32 * k + d.int32 + (justIsConstruct(argc) ? 1000 : 0)
                                     + Int32(justArgc(argc)) * 100).bits
            }
            var data = JustValue.int(7)
            let f = justNewNative(h, fn, name: justAtom(h, "f"), length: 1, magic: 3, flags: [.constructor], data: &data, nData: 1)
            XCTAssertEqual(justNativeMetaOf(f.objPtr).length, 1)
            XCTAssertEqual(f.objPtr.pointee.realm, 0)
            XCTAssertTrue(justIsCallable(h, f) && justIsConstructor(h, f))
            XCTAssertEqual(justCall1(h, f, .undefined, .int(5)).int32, 5 * 3 + 7 + 100)
            var arg = JustValue.int(5)
            XCTAssertEqual(justConstruct(h, f, newTarget: f, &arg, 1).int32, 5 * 3 + 7 + 100 + 1000)
            justFree(h, f)                                              // big record (data slot) freed with free()
        }
    }

    func testShapePropertyFlagsAndTransitions() {
        withHeap { h in
            let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
            let a = justAtom(h, "x")
            XCTAssertEqual(justDefineValue(h, o, a, .int(1), flags: JP.wc), 1)
            let s = o.pointee.shape
            XCTAssertEqual(UInt32(justShapePropFlags(s, 0)), JP.wc)
            // (atom, flags, op): the same key with other flags is another edge
            let root = justRootShape(h, proto: justIntrinsicObject(h, .objectProto))
            XCTAssertNotEqual(justShapeAdd(h, root, a, UInt8(JP.cwe)), s)
            XCTAssertEqual(justShapeAdd(h, root, a, UInt8(JP.wc)), s)
            XCTAssertEqual(justSet(h, o, a, .int(2)), 1)
            XCTAssertEqual(justGet(h, o, a).int32, 2)
            var d = JustPropDesc()
            XCTAssertEqual(justGetOwn(h, o, a, &d), 1)
            XCTAssertEqual(d.flags & JP.cwe, JP.wc)
            // read-only: sloppy set fails quietly, throwing set throws
            let ro = justAtom(h, "ro")
            _ = justDefineValue(h, o, ro, .int(9), flags: 0)
            XCTAssertEqual(justSet(h, o, ro, .int(1), flags: 0), 0)
            XCTAssertEqual(justSet(h, o, ro, .int(1)), -1)
            justFree(h, justTakeException(h))
            XCTAssertEqual(justGet(h, o, ro).int32, 9)
            var keys = JustValueList(ptr: nil, count: 0, cap: 0)
            _ = justDefineValue(h, o, justAtom(h, "3"), .int(0), flags: JP.cwe)
            _ = justDefineValue(h, o, justAtom(h, "1"), .int(0), flags: JP.cwe)
            XCTAssertTrue(justOwnKeys(h, o, [.strings], &keys))
            XCTAssertEqual((0..<keys.count).map { justToSwiftString(h, keys.ptr![$0]) ?? "?" }, ["1", "3", "x", "ro"])
            justListFree(h, &keys)
            justFree(h, .obj(o))
        }
    }

    func testClassTableAndHostClassRegistration() {
        withHeap { h in
            XCTAssertNotNil(justClassInfo(h, JustClass.nativeFunction.rawValue).pointee.finalize)
            var info = JustClassInfo()
            info.name = justAtom(h, "HostThing")
            let id = justRegisterHostClass(h, info)
            XCTAssertEqual(id, JustClass.firstHost)
            XCTAssertTrue(justClassInfo(h, id).pointee.flags.contains(.host))
            let o = justNewHostObject(h, class: id, proto: nil, payload: nil, word: 42)
            XCTAssertEqual(o.objPtr.pointee.b, 42)
            justFree(h, o)
        }
    }

    func testStringsCellsRoundTrip() {
        withHeap { h in
            let a = justNewString(h, "héllo"), b = justNewString(h, " wörld ☃")
            XCTAssertEqual(justStringUnits(h, a).latin1 != nil, true)
            let c = justConcat(h, a, b)
            XCTAssertEqual(justToSwiftString(h, c), "héllo wörld ☃")
            XCTAssertTrue(justStrictEquals(c, c))
            let d = justNewString(h, "héllo wörld ☃")
            XCTAssertTrue(justStrictEquals(c, d))
            justFree(h, c); justFree(h, d)
        }
    }

    func testEmbeddingFacade() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let v = ctx.eval(source: "var o = {a: 2}; o.a * 21;", filename: "<t>")
        XCTAssertEqual(ctx.string(of: v), "42")
        let o = ctx.get(ctx.global, "o")
        XCTAssertEqual(ctx.classOf(o), .object)
        XCTAssertEqual(ctx.ownProperties(o).map { $0.name }, ["a"])
        XCTAssertEqual(ctx.readOwnData(o, "a").map { ctx.string(of: $0) }, "2")
        ctx.release(o)
        let bad = ctx.eval(source: "nope();", filename: "<t>")
        XCTAssertTrue(bad.isException)
        let e = ctx.takeException()
        XCTAssertEqual(ctx.string(of: e), "ReferenceError: Can't find variable: nope")
        ctx.release(e)
        let r2 = ctx.newRealm()
        XCTAssertEqual(ctx.string(of: r2.eval(source: "typeof1 = 3; typeof1 + 1;", filename: "<t>")), "4")
        rt.teardown()
    }
}
