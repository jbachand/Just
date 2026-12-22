// WasmTests.swift — MISC-08 / MISC-09: the Wasm decoder, validator/compiler, interpreter and store,
// driven from Swift without any JS value. Module-level cases ported from JeffJS
// WebAssemblyConformance (mem / tbl / imp / glob / ref / multi-value / traps) plus validation
// cases (unreached-invalid, br_table, if, block, binary). Fixtures were assembled with wat2wasm.

import XCTest
@testable import Just

// Generated from WAT with wat2wasm (sources: see test names); the bytes are embedded so the tests need no tool.
nonisolated enum WasmFixtures {
    static let arith = "0061736d01000000013a0b60017e017e60017f017f60027f7f017f60017c017f60027c7c017c60027d7d017d60027e7e017e60017f017e60000060017f027f7f6000017f031211000101020203030405010607010808090a078001110366616300000573756d746f00010273770002046469767300030472656d730004067472756e63660005087472756e63736174000604666d696e000706663332616464000803636c7a000906726f746c3634000a03657874000b0373656c000c03756e72000d03726563000e056d756c7469000f087573656d756c746900100ac201111500200050047e4201052000200042017d10007e0b0b2101017f024003402000450d01200120006a2101200041016b21000c000b0b20010b2200024002400240024020000e03000102030b410a0f0b41140f0b411e0f0b41e3000b0700200020016d0b0700200020016f0b05002000aa0b06002000fc020b070020002001a40b070020002001920b05002000670b070020002001890b05002000ac0b09004107410820001b0b0300000b0400100e0b09002000200041016a0b07004105100f6a0b"
    static let mem = "0061736d0100000001220760017f017f60017f017e60027f7f0060027f7e006000017f60037f7f7f00600000030f0e0000000001020203040005060505050401010103077c0f036d656d0200066c6f616438750000066c6f616438730001076c6f61643136750002066c6f616433320003066c6f6164363400040773746f7265333200050673746f72653800060773746f7265363400070473697a6500080467726f77000904696e6974000a0464726f70000b0466696c6c000c04636f7079000d0c01020a7f0e070020002d00000b070020002c00000b070020002f01010b070020002802000b070020002903000b0900200020013602000b0900200020013a00000b0900200020013703000b04003f000b0600200040000b0c00200020012002fc0801000b0500fc09010b0b00200020012002fc0b000b0c00200020012002fc0a00000b0b19020041080b090102030468656c6c6f01087061737369766521"
    static let tbl = "0061736d01000000011a0560017f017f6000017f60027f7f017f60037f7f7f0060017f00030b0a00010200010003030004040401700004074509017401000563616c6c6900020563616c6c6b0003057473697a650004057467726f7700050574696e697400060574636f707900070669736e756c6c000804747365740009090c020041000b020001010001000a5c0a0700200041026c0b050041cd000b0900200120001100000b070020001101000b0500fc10000b0900d0702000fc0f000b0c00200020012002fc0c01000b0c00200020012002fc0e00000b070020002500d10b08002000d20126000b"
    static let imp = "0061736d0100000001240860027f7f017f6000027f7c60017f006000006000017c6000017f6000017e60017f017f02270403656e760166000003656e760470616972000103656e760167037f0003656e760368697400020307060300040506070503010001060e027e0142050b7f00230041016a0b072706036d656d02000563616c6c6600040373756d0005026763000603696e6300070467726f7700080801030a36060600412a10020b08002000200110000b0c01017c10012100b72000a00b040023020b0b00230142017c240123010b0600200040000b0b08010041000b026162"
    static let valid: [(String, String)] = [
        ("unreach_add", "0061736d010000000105016000017f030201000a06010400006a0b"),
        ("unreach_br", "0061736d010000000105016000017f030201000a0c010a00027f41010c006a0b0b"),
        ("unreach_loop", "0061736d010000000105016000017f030201000a0a01080000037f41010b0b"),
        ("brtable_poly", "0061736d0100000001060160017f017f030201000a0f010d00027f410120000e0100000b0b"),
        ("if_else", "0061736d0100000001060160017f017f030201000a0e010c002000047f41010541020b0b"),
        ("empty", "0061736d01000000"),
        ("custom", "0061736d01000000010401600000030201000a040102000b00050178616263"),
        ("names", "0061736d0100000001050160017f00030201000a06010401017e0b"),
    ]
    static let invalid: [(String, String)] = [
        ("type_mismatch", "0061736d010000000105016000017f030201000a0601040042000b"),
        ("unknown_local", "0061736d01000000010401600000030201000a0701050020051a0b"),
        ("unreach_bad", "0061736d010000000105016000017f030201000a070105000042000b"),
        ("unreach_extra", "0061736d01000000010401600000030201000a070105000041000b"),
        ("br_label", "0061736d01000000010401600000030201000a060104000c030b"),
        ("if_noelse", "0061736d010000000105016000017f030201000a0b0109004100047f41010b0b"),
        ("no_memory", "0061736d010000000105016000017f030201000a0901070041002802000b"),
        ("dup_export", "0061736d01000000010401600000030302000007090201610000016100010a070202000b02000b"),
        ("start_params", "0061736d0100000001050160017f00030201000801000a040102000b"),
        ("immut_set", "0061736d01000000010401600000030201000606017f0041000b0a08010600410124000b"),
        ("stack_leftover", "0061736d01000000010401600000030201000a0601040041010b"),
        ("block_result", "0061736d01000000010401600000030201000a07010500027f0b0b"),
        ("brtable_arity", "0061736d0100000001050160017f00030201000a12011000027f0240410120000e0100010b0b0b"),
        ("select_mix", "0061736d010000000105016000017f030201000a0e010c004101420241001b1a41000b"),
        ("align", "0061736d010000000104016000000302010005030100010a0a01080041002803001a0b"),
    ]
}

private func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var it = hex.makeIterator()
    while let a = it.next(), let b = it.next() { out.append(UInt8(String([a, b]), radix: 16)!) }
    return out
}

private func f32b(_ f: Float) -> UInt64 { UInt64(f.bitPattern) }
private func f64b(_ d: Double) -> UInt64 { d.bitPattern }
private func i32b(_ v: Int32) -> UInt64 { UInt64(UInt32(bitPattern: v)) }

/// A host that implements imports by the `host` handle of each function (1 = f, 2 = pair, 3 = hit).
private final class TestHost: WasmHostBridge {
    var hits: [UInt64] = []
    var grew = 0
    var released: [UInt64] = []
    var throwNext = false
    func callHost(_ f: WasmFunction, args: UnsafeMutablePointer<UInt64>, results: UnsafeMutablePointer<UInt64>) throws {
        switch f.host {
        case 1:
            let a = Int32(truncatingIfNeeded: args[0]), b = Int32(truncatingIfNeeded: args[1])
            if throwNext { throw WasmError.jsException }
            results[0] = i32b(a &* 10 &+ b)
        case 2:
            results[0] = i32b(7)
            results[1] = f64b(0.5)
        case 3:
            hits.append(args[0])
        default: throw WasmError.trap("bad host")
        }
    }
    func releaseHandle(_ bits: UInt64) { released.append(bits) }
    func retainHandle(_ bits: UInt64) {}
    func memoryGrew(_ m: WasmMemory) { grew += 1 }
}

private struct Inst {
    let store: WasmStore
    let host: TestHost
    let instance: WasmInstance
    func fn(_ name: String) -> WasmFunction {
        let e = instance.module.exports.first { $0.name == name && $0.kind == .function }!
        return instance.functions[e.index]
    }
    func call(_ name: String, _ args: UInt64...) throws -> [UInt64] {
        try WasmInterpreter.invoke(fn(name), args: args)
    }
    func trap(_ name: String, _ args: UInt64...) -> String? {
        do { _ = try WasmInterpreter.invoke(fn(name), args: args); return nil }
        catch WasmError.trap(let m) { return m }
        catch WasmError.stackOverflow { return "stack overflow" }
        catch WasmError.jsException { return "js" }
        catch { return "other \(error)" }
    }
}

private func instantiate(_ hex: String, store: WasmStore = WasmStore(), host: TestHost = TestHost(),
                         hostFuncs: [UInt64] = [], globals: [UInt64] = []) throws -> Inst {
    store.host = host
    let m = try WasmModule.compile(bytes(hex))
    let inst = WasmInstance(module: m, store: store)
    store.instances.append(inst)
    var funcs: [WasmFunction] = []
    for (i, imp) in m.imports.enumerated() {
        if case .function(let t) = imp.desc {
            let f = WasmFunction(type: m.types[t], instance: nil, code: nil, index: i, store: store)
            f.host = hostFuncs[funcs.count]
            store.hostFunctions.append(f)
            funcs.append(f)
        }
    }
    var gl: [WasmGlobal] = []
    for imp in m.imports { if case .global(let gt) = imp.desc { gl.append(WasmGlobal(type: gt, bits: globals[gl.count])) } }
    try inst.initialize(importedFunctions: funcs, importedTables: [], importedMemories: [], importedGlobals: gl)
    return Inst(store: store, host: host, instance: inst)
}

final class WasmTests: XCTestCase {
    func testArithmeticAndControl() throws {
        let w = try instantiate(WasmFixtures.arith)
        XCTAssertEqual(try w.call("fac", 10), [3628800])
        XCTAssertEqual(try w.call("fac", 20), [2432902008176640000])
        XCTAssertEqual(try w.call("sumto", 100), [5050])
        XCTAssertEqual(try w.call("sw", 0), [10]); XCTAssertEqual(try w.call("sw", 1), [20])
        XCTAssertEqual(try w.call("sw", 2), [30]); XCTAssertEqual(try w.call("sw", 3), [99])
        XCTAssertEqual(try w.call("sw", 4_000_000), [99])
        XCTAssertEqual(try w.call("divs", i32b(-7), 2), [i32b(-3)])
        XCTAssertEqual(try w.call("rems", i32b(-7), 2), [i32b(-1)])
        XCTAssertEqual(try w.call("rems", i32b(Int32.min), i32b(-1)), [0])
        XCTAssertEqual(try w.call("clz", 1), [31])
        XCTAssertEqual(try w.call("rotl64", 0x8000_0000_0000_0001, 1), [3])
        XCTAssertEqual(try w.call("ext", i32b(-1)), [UInt64.max])
        XCTAssertEqual(try w.call("sel", 1), [7]); XCTAssertEqual(try w.call("sel", 0), [8])
        XCTAssertEqual(try w.call("f32add", f32b(1.5), f32b(2.25)), [f32b(3.75)])
        XCTAssertEqual(try w.call("fmin", f64b(-0.0), f64b(0.0)), [f64b(-0.0)])
        XCTAssertTrue(Double(bitPattern: try w.call("fmin", f64b(.nan), f64b(1))[0]).isNaN)
        XCTAssertEqual(try w.call("truncsat", f64b(1e20)), [i32b(Int32.max)])
        XCTAssertEqual(try w.call("truncsat", f64b(.nan)), [0])
        XCTAssertEqual(try w.call("truncsat", f64b(-3.9)), [i32b(-3)])
        XCTAssertEqual(try w.call("multi", 4), [4, 5])
        XCTAssertEqual(try w.call("usemulti"), [11])
    }

    func testTraps() throws {
        let w = try instantiate(WasmFixtures.arith)
        XCTAssertNotNil(w.trap("divs", 1, 0))
        XCTAssertNotNil(w.trap("divs", i32b(Int32.min), i32b(-1)))
        XCTAssertNotNil(w.trap("rems", 1, 0))
        XCTAssertEqual(w.trap("truncf", f64b(.nan)), WasmInterpreter.truncTrap)
        XCTAssertEqual(w.trap("truncf", f64b(3e9)), WasmInterpreter.truncTrap)
        XCTAssertNil(w.trap("truncf", f64b(2147483647.9)))
        XCTAssertNotNil(w.trap("unr"))
        XCTAssertEqual(w.trap("rec"), "stack overflow")
        // still usable after a trap and an overflow
        XCTAssertEqual(try w.call("fac", 5), [120])
        XCTAssertEqual(w.store.stack.top, 0)
    }

    func testMemory() throws {
        let w = try instantiate(WasmFixtures.mem)
        let mem = w.instance.memories[0]
        XCTAssertEqual(mem.pages, 1)
        XCTAssertEqual(try w.call("load8u", 8), [1])
        XCTAssertEqual(try w.call("load32", 8), [0x04030201])
        XCTAssertEqual(try w.call("load8u", 12), [UInt64(UInt8(ascii: "h"))])
        XCTAssertEqual(try w.call("load16u", 8), [0x0302])   // offset=1
        XCTAssertNil(w.trap("load32", 65532))
        XCTAssertEqual(w.trap("load32", 65533), "Out of bounds memory access")
        XCTAssertEqual(w.trap("load8u", i32b(-1)), "Out of bounds memory access")
        _ = try w.call("store8", 100, 0xFF)
        XCTAssertEqual(try w.call("load8s", 100), [i32b(-1)])
        _ = try w.call("store64", 200, 0x0102030405060708)
        XCTAssertEqual(try w.call("load64", 200), [0x0102030405060708])
        XCTAssertEqual(mem.bytes.load(fromByteOffset: 200, as: UInt8.self), 8)   // little endian, raw bytes
        // fill / copy / init / drop
        _ = try w.call("fill", 300, 0xAB, 4)
        XCTAssertEqual(try w.call("load32", 300), [0xABABABAB])
        _ = try w.call("copy", 302, 300, 4)
        XCTAssertEqual(try w.call("load32", 302), [0xABABABAB])
        _ = try w.call("init", 400, 0, 8)
        XCTAssertEqual(try w.call("load8u", 400), [UInt64(UInt8(ascii: "p"))])
        XCTAssertEqual(w.trap("init", 400, 4, 8), "Out of bounds memory access")
        _ = try w.call("drop")
        XCTAssertNotNil(w.trap("init", 400, 0, 1))
        XCTAssertNil(w.trap("init", 400, 0, 0))   // zero-length after drop is fine
        // grow: 1 -> 2 -> 3 -> fail; old bytes preserved, new bytes zero, memoryGrew called per success
        let before = mem.bytes
        XCTAssertEqual(try w.call("grow", 1), [1])
        XCTAssertEqual(w.host.grew, 1)
        XCTAssertEqual(mem.pages, 2)
        XCTAssertEqual(try w.call("load8u", 8), [1])
        XCTAssertEqual(try w.call("load8u", 65536 + 5), [0])
        XCTAssertEqual(try w.call("grow", 0), [2]); XCTAssertEqual(w.host.grew, 2)
        XCTAssertEqual(try w.call("grow", 1), [2])
        XCTAssertEqual(try w.call("grow", 1), [i32b(-1)]); XCTAssertEqual(w.host.grew, 3)
        XCTAssertEqual(try w.call("size"), [3])
        _ = before
        XCTAssertEqual(mem.byteLength, 3 * 65536)
    }

    func testTablesAndCallIndirect() throws {
        let w = try instantiate(WasmFixtures.tbl)
        XCTAssertEqual(try w.call("calli", 0, 21), [42])
        XCTAssertEqual(try w.call("callk", 1), [77])
        XCTAssertEqual(w.trap("callk", 0), "call_indirect to a signature that does not match")
        XCTAssertEqual(w.trap("calli", 1, 1), "call_indirect to a signature that does not match")
        XCTAssertEqual(w.trap("calli", 2, 1), "call_indirect to a null table entry")
        XCTAssertEqual(w.trap("calli", 9, 1), "Out of bounds call_indirect")
        XCTAssertEqual(try w.call("tsize"), [4])
        XCTAssertEqual(try w.call("isnull", 0), [0]); XCTAssertEqual(try w.call("isnull", 3), [1])
        _ = try w.call("tset", 3)
        XCTAssertEqual(try w.call("callk", 3), [77])
        XCTAssertEqual(try w.call("tgrow", 2), [4]); XCTAssertEqual(try w.call("tsize"), [6])
        XCTAssertEqual(try w.call("tgrow", 100_000_000), [i32b(-1)])
        _ = try w.call("tcopy", 4, 0, 2)
        XCTAssertEqual(try w.call("calli", 4, 5), [10])
        _ = try w.call("tcopy", 1, 0, 3)   // overlapping
        XCTAssertEqual(try w.call("calli", 1, 3), [6])
        XCTAssertEqual(w.trap("tcopy", 5, 0, 2), "Out of bounds table access")
        _ = try w.call("tinit", 5, 0, 1)
        XCTAssertEqual(try w.call("calli", 5, 4), [8])
        XCTAssertEqual(w.trap("tinit", 5, 1, 1), "Out of bounds table access")
        XCTAssertEqual(w.store.function(w.instance.tables[0][0])?.index, 0)
    }

    func testImportsHostGlobalsStartAndMemory() throws {
        let w = try instantiate(WasmFixtures.imp, hostFuncs: [1, 2, 3], globals: [i32b(41)])
        XCTAssertEqual(w.host.hits, [42])                                   // start function ran
        XCTAssertEqual(try w.call("callf", 3, 4), [i32b(34)])
        XCTAssertEqual(Double(bitPattern: try w.call("sum")[0]), 7.5)       // multi-value host result
        XCTAssertEqual(try w.call("gc"), [42])                              // global from imported global
        XCTAssertEqual(try w.call("inc"), [6]); XCTAssertEqual(try w.call("inc"), [7])
        XCTAssertEqual(w.instance.memories[0].bytes.load(as: UInt8.self), UInt8(ascii: "a"))
        w.host.throwNext = true
        XCTAssertEqual(w.trap("callf", 1, 2), "js")
        w.host.throwNext = false
        XCTAssertEqual(try w.call("callf", 1, 2), [12])
        // memory.grow inside wasm reaches the bridge
        XCTAssertEqual(try w.call("grow", 1), [1]); XCTAssertEqual(w.host.grew, 1)
    }

    func testStoreReleaseKillsInstances() throws {
        let w = try instantiate(WasmFixtures.imp, hostFuncs: [1, 2, 3], globals: [0])
        let f = w.fn("callf")
        XCTAssertEqual(w.store.externBits(w.store.extern(0xABCD)), 0xABCD)
        XCTAssertEqual(w.store.extern(0xABCD), w.store.extern(0xABCD))   // one id per value
        w.store.release()
        XCTAssertTrue(w.instance.dead)
        XCTAssertEqual(Set(w.host.released), [1, 2, 3, 0xABCD])
        XCTAssertThrowsError(try WasmInterpreter.invoke(f, args: [1, 2]))
        XCTAssertNil(w.store.function(1))
    }

    func testIndependentStores() throws {
        // Two stores: no shared stack, ids, or tables.
        let a = try instantiate(WasmFixtures.tbl), b = try instantiate(WasmFixtures.tbl)
        XCTAssertTrue(a.store.stack !== b.store.stack)
        _ = try a.call("tgrow", 1)
        XCTAssertEqual(try a.call("tsize"), [5]); XCTAssertEqual(try b.call("tsize"), [4])
    }

    // MARK: validation and decoding

    func testValidModulesCompile() throws {
        for (n, h) in WasmFixtures.valid {
            XCTAssertNoThrow(try WasmModule.compile(bytes(h)), n)
        }
        let names = try WasmModule.compile(bytes(WasmFixtures.valid.first { $0.0 == "custom" }!.1))
        XCTAssertEqual(names.customSections.first?.name, "x")
    }

    func testInvalidModulesRejected() throws {
        for (n, h) in WasmFixtures.invalid {
            do { _ = try WasmModule.compile(bytes(h)); XCTFail("\(n) should not validate") }
            catch WasmError.compile {} catch { XCTFail("\(n): wrong error \(error)") }
        }
    }

    func testBinaryFormatErrors() throws {
        let good = bytes(WasmFixtures.arith)
        func bad(_ b: [UInt8], _ why: String) {
            do { _ = try WasmModule.compile(b); XCTFail("accepted: \(why)") } catch WasmError.compile {} catch { XCTFail("\(why): \(error)") }
        }
        bad([], "empty")
        bad([0, 0x61, 0x73], "short magic")
        bad([1, 0x61, 0x73, 0x6D, 1, 0, 0, 0], "bad magic")
        bad([0, 0x61, 0x73, 0x6D, 2, 0, 0, 0], "bad version")
        bad([0, 0x61, 0x73, 0x6D, 1, 0, 0, 0, 1], "section id without size")
        bad([0, 0x61, 0x73, 0x6D, 1, 0, 0, 0, 1, 5, 0], "section size past end")
        bad([0, 0x61, 0x73, 0x6D, 1, 0, 0, 0, 3, 1, 0, 1, 1, 0x60, 0, 0], "func section before type section")
        bad([0, 0x61, 0x73, 0x6D, 1, 0, 0, 0, 0x7F, 0], "unknown section id")
        for cut in stride(from: 9, to: good.count - 1, by: 7) { bad(Array(good[..<cut]), "truncated at \(cut)") }
        // every proper prefix that ends inside the type section header region must fail, never crash
        for cut in 0..<min(good.count, 64) { _ = try? WasmModule.compile(Array(good[..<cut])) }
        // bit flips never crash (decoder + validator are total)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            var b = good
            b[Int.random(in: 8..<b.count, using: &rng)] ^= UInt8.random(in: 1...255, using: &rng)
            _ = try? WasmModule.compile(b)
        }
    }

    /// A block / loop / if opcode as the very last byte of the module: the block type is missing.
    /// (Was an out-of-bounds read in `WasmCompiler.blockType`: the bit flip `end` 0x0B -> 0x02 in
    /// a module whose code section is last.)
    func testBlockOpcodeAtEndOfModuleIsACompileError() throws {
        // (module (func)) with the body's final `end` replaced.
        let prefix = "0061736d01000000010401600000030201000a04010200"
        // (Hex is kept in whole-module strings: EmitTests compiles every string literal in this folder as JS.)
        for op: UInt8 in [0x02, 0x03, 0x04] {
            do { _ = try WasmModule.compile(bytes(prefix) + [op]); XCTFail("accepted \(op)") }
            catch WasmError.compile(let msg) {
                XCTAssertEqual(msg, "WebAssembly.Module doesn't parse at byte 24: unexpected end of input", "\(op)")
            } catch { XCTFail("\(op): \(error)") }
        }
        var b = bytes(WasmFixtures.arith)
        XCTAssertEqual(b.last, 0x0B)
        for op: UInt8 in [0x02, 0x03, 0x04] {
            b[b.count - 1] = op
            do { _ = try WasmModule.compile(b); XCTFail("accepted \(op)") } catch WasmError.compile {} catch { XCTFail("\(error)") }
        }
        // Block opcode last in its body but not in the module: the next section's bytes are not a block type.
        do { _ = try WasmModule.compile(bytes(prefix + "0200050178616263")); XCTFail("accepted") }
        catch WasmError.compile {} catch { XCTFail("\(error)") }
    }

    /// Declared locals are kept run-length until a function is compiled: many small bodies that
    /// each declare the maximum must not cost 50 000 entries apiece at decode time.
    func testManyBodiesWithMaximumLocalsDecodeCompactly() throws {
        func leb(_ v: Int) -> [UInt8] {
            var v = v, out: [UInt8] = []
            repeat { var b = UInt8(v & 0x7F); v >>= 7; if v != 0 { b |= 0x80 }; out.append(b) } while v != 0
            return out
        }
        let n = 40
        let body: [UInt8] = [1] + leb(50_000) + [0x7F, 0x0B]            // one group: 50 000 i32 locals
        var mod = bytes("0061736d01000000010401600000")
        mod += [3] + leb(leb(n).count + n) + leb(n) + [UInt8](repeating: 0, count: n)
        var code = leb(n)
        for _ in 0..<n { code += leb(body.count) + body }
        mod += [10] + leb(code.count) + code
        let m = try WasmModule.compile(mod)
        XCTAssertEqual(m.bodies.count, n)
        XCTAssertEqual(m.bodies[0].localGroups.count, 1)
        XCTAssertEqual(m.code[n - 1].localCount, 50_000)
        // One more local than the limit, in two groups.
        let over: [UInt8] = [2] + leb(50_000) + [0x7F, 1, 0x7E, 0x0B]
        var bad = bytes("0061736d0100000001040160000003020100")
        bad += [10] + leb(over.count + 2) + [1] + leb(over.count) + over
        do { _ = try WasmModule.compile(bad); XCTFail("accepted") }
        catch WasmError.compile(let msg) { XCTAssertTrue(msg.hasSuffix("too many locals"), msg) } catch { XCTFail("\(error)") }
    }

    /// Seeded mutations of valid modules: the decoder and validator either accept or throw
    /// `WasmError.compile`; they never trap. Fixed seed, so a failure reproduces.
    func testSeededFuzzNeverCrashes() throws {
        // JUST_WASM_FUZZ_SEED / JUST_WASM_FUZZ_ROUNDS widen the search by hand.
        let env = ProcessInfo.processInfo.environment
        var state: UInt64 = env["JUST_WASM_FUZZ_SEED"].flatMap { UInt64($0) } ?? 0x5EED_2026_1221_0001
        let rounds = env["JUST_WASM_FUZZ_ROUNDS"].flatMap { Int($0) } ?? 6000
        func next() -> UInt64 {   // splitmix64
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
        let interesting: [UInt8] = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x0B, 0x0E, 0x11, 0x1C, 0x3F, 0x40, 0x41, 0x60,
                                    0x6F, 0x70, 0x7B, 0x7E, 0x7F, 0x80, 0xD0, 0xD2, 0xFC, 0xFF]
        let seeds = [WasmFixtures.arith, WasmFixtures.mem, WasmFixtures.tbl, WasmFixtures.imp].map { bytes($0) }
            + WasmFixtures.valid.map { bytes($0.1) }
        var accepted = 0, rejected = 0
        for round in 0..<rounds {
            var b = seeds[round % seeds.count]
            for _ in 0...below(3) {
                guard b.count > 8 else { break }
                let i = 8 + below(b.count - 8)
                switch below(7) {
                case 0: b[i] ^= UInt8(1 << below(8))
                case 1: b[i] = UInt8(truncatingIfNeeded: next())
                case 2: b[i] = interesting[below(interesting.count)]
                case 3: b.removeSubrange(i...)                                   // truncate
                case 4: b.remove(at: i)
                case 5: b.insert(interesting[below(interesting.count)], at: i)
                default:                                                         // an over-long / huge LEB128
                    b.replaceSubrange(i...i, with: [0xFF, 0xFF, 0xFF, 0xFF, UInt8(below(2) == 0 ? 0x0F : 0x7F)])
                }
            }
            do { _ = try WasmModule.compile(b); accepted += 1 }
            catch WasmError.compile { rejected += 1 }
            catch { XCTFail("round \(round): \(error)") }
        }
        XCTAssertEqual(accepted + rejected, rounds)
        XCTAssertGreaterThan(rejected, rounds / 6)
    }

    func testInstantiationBoundsErrors() throws {
        // data segment past memory end: wat built inline (hex of (module (memory 1) (data (i32.const 65535) "xy")))
        let h = "0061736d010000000503010001" + "0b0a01" + "0041ffff03" + "0b02" + "7879"
        let m = try WasmModule.compile(bytes(h))
        let inst = WasmInstance(module: m, store: WasmStore())
        XCTAssertThrowsError(try inst.initialize(importedFunctions: [], importedTables: [], importedMemories: [], importedGlobals: [])) {
            guard case WasmError.trap = $0 else { return XCTFail("\($0)") }
        }
    }
}
