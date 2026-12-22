// WasmInterpreter.swift
// Just — WebAssembly (MISC-09): the interpreter loop. See WasmRuntime.swift for the model.
//
// Calls between wasm functions run in one loop with an explicit frame stack; imports go through the
// store's `WasmHostBridge`. The memory base pointer and size are cached in locals and re-read after
// every call out, grow and instance switch.
//
// Copyright (c) 2026 Jeff Bachand. MIT License; see the LICENSE file.

import Foundation

nonisolated enum WasmInterpreter {
    /// Calls deeper than this (wasm frames, across re-entries) are a stack overflow.
    static let maxFrames = 20_000

    /// Calls `f` with `args` (`f.type.params.count` slot values); writes `f.type.results.count`
    /// result slots to `results` (may alias `args`).
    static func invoke(_ f: WasmFunction, args: UnsafeMutablePointer<UInt64>, results: UnsafeMutablePointer<UInt64>) throws {
        if f.code == nil { try callHost(f, args: args, results: results); return }
        if f.instance?.dead ?? true { throw WasmError.trap(deadRealm) }
        let stack = f.store.stack
        let fp = stack.top
        guard let code = f.code, fp + code.frameSize < WasmStack.slots else { throw WasmError.stackOverflow }
        let np = f.type.params.count
        if np > 0 { (stack.base + fp).update(from: args, count: np) }
        let saved = stack.top
        defer { stack.top = saved }
        try run(f, fp: fp, stack: stack)
        let n = f.type.results.count
        if n > 0 { results.update(from: stack.base + fp, count: n) }
    }

    /// Array convenience for embedders and tests (instantiation / export calls, not hot).
    static func invoke(_ f: WasmFunction, args: [UInt64]) throws -> [UInt64] {
        let n = max(f.type.params.count, f.type.results.count, 1)
        let buf = UnsafeMutablePointer<UInt64>.allocate(capacity: n)
        defer { buf.deallocate() }
        buf.initialize(repeating: 0, count: n)
        for (i, a) in args.enumerated() where i < n { buf[i] = a }
        try invoke(f, args: buf, results: buf)
        return (0..<f.type.results.count).map { buf[$0] }
    }

    /// A host function called from wasm or through `invoke`: the store's bridge converts and calls.
    @inline(never)
    static func callHost(_ f: WasmFunction, args: UnsafeMutablePointer<UInt64>, results: UnsafeMutablePointer<UInt64>) throws {
        guard let host = f.store.host else { throw WasmError.trap("call to a function with no realm") }
        try host.callHost(f, args: args, results: results)
    }

    private struct Frame {
        unowned(unsafe) var fn: WasmFunction
        var pc: Int
        var fp: Int
    }

    @inline(__always) static func f32(_ b: UInt64) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: b)) }
    @inline(__always) static func f64(_ b: UInt64) -> Double { Double(bitPattern: b) }
    @inline(__always) static func bits(_ v: Float) -> UInt64 { UInt64(v.bitPattern) }
    @inline(__always) static func bits(_ v: Double) -> UInt64 { v.bitPattern }
    @inline(__always) static func u32(_ b: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: b) }
    @inline(__always) static func i32(_ b: UInt64) -> Int32 { Int32(truncatingIfNeeded: b) }
    @inline(__always) static func z(_ v: UInt32) -> UInt64 { UInt64(v) }
    @inline(__always) static func z(_ v: Int32) -> UInt64 { UInt64(UInt32(bitPattern: v)) }
    @inline(__always) static func b(_ v: Bool) -> UInt64 { v ? 1 : 0 }

    static func fmin<T: BinaryFloatingPoint>(_ a: T, _ b: T) -> T {
        if a.isNaN || b.isNaN { return T.nan }
        if a == 0 && b == 0 { return a.sign == .minus ? a : b }
        return a < b ? a : b
    }
    static func fmax<T: BinaryFloatingPoint>(_ a: T, _ b: T) -> T {
        if a.isNaN || b.isNaN { return T.nan }
        if a == 0 && b == 0 { return a.sign == .minus ? b : a }
        return a > b ? a : b
    }

    static let truncTrap = "Out of bounds Trunc operation"
    static let deadRealm = "call to a function whose realm was destroyed"

    /// Truncation to an integer range [lo, hi): the value if in range, nil otherwise (NaN included).
    @inline(__always) static func truncIn(_ v: Double, _ lo: Double, _ hi: Double) -> Double? {
        guard !v.isNaN else { return nil }
        let t = v.rounded(.towardZero)
        guard t >= lo, t < hi else { return nil }
        return t
    }

    @inline(__always) static func satI32(_ v: Double) -> Int32 {
        if v.isNaN { return 0 }
        if v <= -2147483648.0 { return Int32.min }
        if v >= 2147483648.0 { return Int32.max }
        return Int32(v.rounded(.towardZero))
    }
    @inline(__always) static func satU32(_ v: Double) -> UInt32 {
        if v.isNaN || v <= -1 { return 0 }
        if v >= 4294967296.0 { return UInt32.max }
        return UInt32(v.rounded(.towardZero))
    }
    @inline(__always) static func satI64(_ v: Double) -> Int64 {
        if v.isNaN { return 0 }
        if v <= -9223372036854775808.0 { return Int64.min }
        if v >= 9223372036854775808.0 { return Int64.max }
        return Int64(v.rounded(.towardZero))
    }
    @inline(__always) static func satU64(_ v: Double) -> UInt64 {
        if v.isNaN || v <= -1 { return 0 }
        if v >= 18446744073709551616.0 { return UInt64.max }
        return UInt64(v.rounded(.towardZero))
    }

    /// u64 → f32 with one rounding (Float(UInt64) is correctly rounded in Swift).
    @inline(__always) static func u64ToF32(_ v: UInt64) -> Float { Float(v) }

    /// The memory's bytes (address, size) for the interpreter; re-read after anything that may move them.
    @inline(__always)
    private static func memoryView(_ inst: WasmInstance) -> (UnsafeMutablePointer<UInt8>?, Int) {
        guard let m = inst.memories.first, m.byteLength > 0 else { return (nil, 0) }
        return (m.bytes.assumingMemoryBound(to: UInt8.self), m.byteLength)
    }

    /// A callee's frame at slot `f`: room checked, non-parameter locals zeroed.
    @inline(__always)
    private static func enterFrame(_ c: WasmCompiledFunction, at f: Int, stack: WasmStack) throws {
        guard f + c.frameSize < WasmStack.slots else { throw WasmError.stackOverflow }
        if c.localCount > c.paramCount {
            (stack.base + f + c.paramCount).update(repeating: 0, count: c.localCount - c.paramCount)
        }
        stack.top = max(stack.top, f + c.frameSize)
    }

    /// The effective address of an access of `size` bytes, or a trap.
    @inline(__always)
    private static func ea(_ addr: UInt64, _ off: UInt64, _ memSize: Int, _ size: Int) throws -> Int {
        let e = (addr & 0xFFFF_FFFF) &+ off
        guard e &+ UInt64(size) <= UInt64(memSize) else { throw WasmError.trap("Out of bounds memory access") }
        return Int(e)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func run(_ entry: WasmFunction, fp entryFP: Int, stack: WasmStack) throws {
        var frames: [Frame] = []
        var fn = entry
        var code = entry.code!
        var fp = entryFP
        var pc = 0
        var inst = entry.instance!
        var mem: UnsafeMutablePointer<UInt8>? = nil
        var memSize = 0
        let S = stack.base
        stack.depth += 1
        defer { stack.depth -= 1 }
        if stack.depth > maxFrames { throw WasmError.stackOverflow }

        try enterFrame(code, at: fp, stack: stack)
        (mem, memSize) = memoryView(inst)

        var instrs = code.code
        var untilPoll = 4096
        while true {
            untilPoll -= 1
            if untilPoll == 0 {
                try entry.store.host?.pollInterrupt()
                untilPoll = 4096
            }
            let ins = instrs[pc]
            pc += 1
            let s = fp + Int(ins.s)
            switch ins.op {
            case .unreachable: throw WasmError.trap("Unreachable code should not be executed")
            case .jump: pc = Int(ins.a)
            case .br:
                let keep = Int(ins.b & 0xFFFF_FFFF), src = fp + Int(ins.b >> 32)
                if keep > 0, src != s { (S + s).update(from: S + src, count: keep) }
                pc = Int(ins.a)
            case .brIf:
                let keep = Int(ins.b & 0xFFFF_FFFF), src = fp + Int(ins.b >> 32)
                if u32(S[src + keep]) != 0 {
                    if keep > 0, src != s { (S + s).update(from: S + src, count: keep) }
                    pc = Int(ins.a)
                }
            case .brUnless:
                if u32(S[s]) == 0 { pc = Int(ins.a) }
            case .brTable:
                let n = Int(ins.b)
                var idx = Int(u32(S[s + Int(code.branchTables[Int(ins.a)].keep)]))
                if idx > n { idx = n }
                let t = code.branchTables[Int(ins.a) + idx]
                let dest = fp + Int(t.dest), keep = Int(t.keep)
                if keep > 0, s != dest { (S + dest).update(from: S + s, count: keep) }
                pc = Int(t.pc)
            case .ret:
                let keep = Int(ins.b & 0xFFFF_FFFF), src = fp + Int(ins.b >> 32)
                if keep > 0, src != fp { (S + fp).update(from: S + src, count: keep) }
                guard let caller = frames.popLast() else { return }
                fn = caller.fn
                code = fn.code!
                instrs = code.code
                pc = caller.pc
                fp = caller.fp
                if fn.instance !== inst { inst = fn.instance!; (mem, memSize) = memoryView(inst) }
            case .call, .callIndirect:
                let callee: WasmFunction
                if ins.op == .call {
                    callee = inst.functions[Int(ins.a)]
                } else {
                    let table = inst.tables[Int(ins.b)]
                    let type = inst.module.types[Int(ins.a)]
                    let i = Int(u32(S[s + type.params.count]))
                    guard i < table.count else { throw WasmError.trap("Out of bounds call_indirect") }
                    let ref = table[i]
                    guard ref != 0, let f = inst.store.function(ref) else {
                        throw WasmError.trap("call_indirect to a null table entry")
                    }
                    guard f.type == type else { throw WasmError.trap("call_indirect to a signature that does not match") }
                    callee = f
                }
                if let c = callee.code {
                    guard frames.count + stack.depth < maxFrames else { throw WasmError.stackOverflow }
                    frames.append(Frame(fn: fn, pc: pc, fp: fp))
                    try enterFrame(c, at: s, stack: stack)
                    fn = callee
                    code = c
                    instrs = c.code
                    pc = 0
                    fp = s
                    if callee.instance !== inst {
                        guard let ci = callee.instance, !ci.dead else { throw WasmError.trap(deadRealm) }
                        inst = ci
                        (mem, memSize) = memoryView(inst)
                    }
                } else {
                    let savedTop = stack.top
                    try callHost(callee, args: S + s, results: S + s)
                    stack.top = savedTop
                    (mem, memSize) = memoryView(inst)
                }
            case .localGet: S[s] = S[fp + Int(ins.a)]
            case .localSet: S[fp + Int(ins.a)] = S[s]
            case .localTee: S[fp + Int(ins.a)] = S[s]
            case .copySlot: S[s] = S[fp + Int(ins.a)]
            case .globalGet: S[s] = inst.globals[Int(ins.a)].bits
            case .globalSet: inst.globals[Int(ins.a)].bits = S[s]
            case .select: if u32(S[s + 2]) == 0 { S[s] = S[s + 1] }
            case .const_: S[s] = ins.b

            case .i32Load: let e = try ea(S[s], ins.b, memSize, 4); S[s] = z(UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt32.self))
            case .i64Load: let e = try ea(S[s], ins.b, memSize, 8); S[s] = UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt64.self)
            case .f32Load: let e = try ea(S[s], ins.b, memSize, 4); S[s] = z(UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt32.self))
            case .f64Load: let e = try ea(S[s], ins.b, memSize, 8); S[s] = UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt64.self)
            case .i32Load8S: let e = try ea(S[s], ins.b, memSize, 1); S[s] = z(Int32(Int8(bitPattern: mem![e])))
            case .i32Load8U: let e = try ea(S[s], ins.b, memSize, 1); S[s] = UInt64(mem![e])
            case .i32Load16S: let e = try ea(S[s], ins.b, memSize, 2); S[s] = z(Int32(UnsafeRawPointer(mem! + e).loadUnaligned(as: Int16.self)))
            case .i32Load16U: let e = try ea(S[s], ins.b, memSize, 2); S[s] = UInt64(UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt16.self))
            case .i64Load8S: let e = try ea(S[s], ins.b, memSize, 1); S[s] = UInt64(bitPattern: Int64(Int8(bitPattern: mem![e])))
            case .i64Load8U: let e = try ea(S[s], ins.b, memSize, 1); S[s] = UInt64(mem![e])
            case .i64Load16S: let e = try ea(S[s], ins.b, memSize, 2); S[s] = UInt64(bitPattern: Int64(UnsafeRawPointer(mem! + e).loadUnaligned(as: Int16.self)))
            case .i64Load16U: let e = try ea(S[s], ins.b, memSize, 2); S[s] = UInt64(UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt16.self))
            case .i64Load32S: let e = try ea(S[s], ins.b, memSize, 4); S[s] = UInt64(bitPattern: Int64(UnsafeRawPointer(mem! + e).loadUnaligned(as: Int32.self)))
            case .i64Load32U: let e = try ea(S[s], ins.b, memSize, 4); S[s] = UInt64(UnsafeRawPointer(mem! + e).loadUnaligned(as: UInt32.self))
            case .i32Store, .f32Store:
                let e = try ea(S[s], ins.b, memSize, 4); UnsafeMutableRawPointer(mem! + e).storeBytes(of: u32(S[s + 1]), as: UInt32.self)
            case .i64Store, .f64Store:
                let e = try ea(S[s], ins.b, memSize, 8); UnsafeMutableRawPointer(mem! + e).storeBytes(of: S[s + 1], as: UInt64.self)
            case .i32Store8, .i64Store8:
                let e = try ea(S[s], ins.b, memSize, 1); mem![e] = UInt8(truncatingIfNeeded: S[s + 1])
            case .i32Store16, .i64Store16:
                let e = try ea(S[s], ins.b, memSize, 2); UnsafeMutableRawPointer(mem! + e).storeBytes(of: UInt16(truncatingIfNeeded: S[s + 1]), as: UInt16.self)
            case .i64Store32:
                let e = try ea(S[s], ins.b, memSize, 4); UnsafeMutableRawPointer(mem! + e).storeBytes(of: UInt32(truncatingIfNeeded: S[s + 1]), as: UInt32.self)
            case .memorySize: S[s] = z(inst.memories[0].pages)
            case .memoryGrow:
                let m = inst.memories[0]
                if let old = m.grow(by: u32(S[s])) { S[s] = z(old) } else { S[s] = z(UInt32.max) }
                (mem, memSize) = memoryView(inst)
            case .memoryInit:
                let seg = inst.module.datas[Int(ins.a)]
                let d = UInt64(u32(S[s])), sOff = UInt64(u32(S[s + 1])), n = UInt64(u32(S[s + 2]))
                let len = inst.droppedData[Int(ins.a)] ? 0 : UInt64(seg.bytes.count)
                guard sOff + n <= len, d + n <= UInt64(memSize) else { throw WasmError.trap("Out of bounds memory access") }
                if n > 0 {
                    seg.bytes.withUnsafeBytes { src in
                        UnsafeMutableRawPointer(mem! + Int(d)).copyMemory(from: src.baseAddress! + Int(sOff), byteCount: Int(n))
                    }
                }
            case .dataDrop: inst.droppedData[Int(ins.a)] = true
            case .memoryCopy:
                let d = UInt64(u32(S[s])), src = UInt64(u32(S[s + 1])), n = UInt64(u32(S[s + 2]))
                guard src + n <= UInt64(memSize), d + n <= UInt64(memSize) else { throw WasmError.trap("Out of bounds memory access") }
                if n > 0 { memmove(mem! + Int(d), mem! + Int(src), Int(n)) }
            case .memoryFill:
                let d = UInt64(u32(S[s])), v = UInt8(truncatingIfNeeded: S[s + 1]), n = UInt64(u32(S[s + 2]))
                guard d + n <= UInt64(memSize) else { throw WasmError.trap("Out of bounds memory access") }
                if n > 0 { memset(mem! + Int(d), Int32(v), Int(n)) }

            case .tableGet:
                let t = inst.tables[Int(ins.a)], i = Int(u32(S[s]))
                guard i < t.count else { throw WasmError.trap("Out of bounds table access") }
                S[s] = t[i]
            case .tableSet:
                let t = inst.tables[Int(ins.a)], i = Int(u32(S[s]))
                guard i < t.count else { throw WasmError.trap("Out of bounds table access") }
                t[i] = S[s + 1]
            case .tableSize: S[s] = UInt64(inst.tables[Int(ins.a)].count)
            case .tableGrow:
                let t = inst.tables[Int(ins.a)]
                if let old = t.grow(by: u32(S[s + 1]), fill: S[s]) { S[s] = z(old) } else { S[s] = z(UInt32.max) }
            case .tableFill:
                let t = inst.tables[Int(ins.a)]
                let i = UInt64(u32(S[s])), v = S[s + 1], n = UInt64(u32(S[s + 2]))
                guard i + n <= UInt64(t.count) else { throw WasmError.trap("Out of bounds table access") }
                for k in 0..<Int(n) { t[Int(i) + k] = v }
            case .tableCopy:
                let dt = inst.tables[Int(ins.a)], st = inst.tables[Int(ins.b)]
                let d = UInt64(u32(S[s])), src = UInt64(u32(S[s + 1])), n = UInt64(u32(S[s + 2]))
                guard src + n <= UInt64(st.count), d + n <= UInt64(dt.count) else { throw WasmError.trap("Out of bounds table access") }
                if n > 0 { memmove(dt.base + Int(d), st.base + Int(src), Int(n) * 8) }
            case .tableInit:
                let segIndex = Int(ins.a)
                let seg = inst.module.elems[segIndex]
                let t = inst.tables[Int(ins.b)]
                let d = UInt64(u32(S[s])), src = UInt64(u32(S[s + 1])), n = UInt64(u32(S[s + 2]))
                let len = inst.droppedElems[segIndex] ? 0 : UInt64(seg.items.count)
                guard src + n <= len, d + n <= UInt64(t.count) else { throw WasmError.trap("Out of bounds table access") }
                for k in 0..<Int(n) { t[Int(d) + k] = inst.evalConst(seg.items[Int(src) + k]) }
            case .elemDrop: inst.droppedElems[Int(ins.a)] = true
            case .refNull: S[s] = 0
            case .refIsNull: S[s] = b(S[s] == 0)
            case .refFunc: S[s] = inst.functions[Int(ins.a)].refID

            case .i32Eqz: S[s] = b(u32(S[s]) == 0)
            case .i32Eq: S[s] = b(u32(S[s]) == u32(S[s + 1]))
            case .i32Ne: S[s] = b(u32(S[s]) != u32(S[s + 1]))
            case .i32LtS: S[s] = b(i32(S[s]) < i32(S[s + 1]))
            case .i32LtU: S[s] = b(u32(S[s]) < u32(S[s + 1]))
            case .i32GtS: S[s] = b(i32(S[s]) > i32(S[s + 1]))
            case .i32GtU: S[s] = b(u32(S[s]) > u32(S[s + 1]))
            case .i32LeS: S[s] = b(i32(S[s]) <= i32(S[s + 1]))
            case .i32LeU: S[s] = b(u32(S[s]) <= u32(S[s + 1]))
            case .i32GeS: S[s] = b(i32(S[s]) >= i32(S[s + 1]))
            case .i32GeU: S[s] = b(u32(S[s]) >= u32(S[s + 1]))
            case .i64Eqz: S[s] = b(S[s] == 0)
            case .i64Eq: S[s] = b(S[s] == S[s + 1])
            case .i64Ne: S[s] = b(S[s] != S[s + 1])
            case .i64LtS: S[s] = b(Int64(bitPattern: S[s]) < Int64(bitPattern: S[s + 1]))
            case .i64LtU: S[s] = b(S[s] < S[s + 1])
            case .i64GtS: S[s] = b(Int64(bitPattern: S[s]) > Int64(bitPattern: S[s + 1]))
            case .i64GtU: S[s] = b(S[s] > S[s + 1])
            case .i64LeS: S[s] = b(Int64(bitPattern: S[s]) <= Int64(bitPattern: S[s + 1]))
            case .i64LeU: S[s] = b(S[s] <= S[s + 1])
            case .i64GeS: S[s] = b(Int64(bitPattern: S[s]) >= Int64(bitPattern: S[s + 1]))
            case .i64GeU: S[s] = b(S[s] >= S[s + 1])
            case .f32Eq: S[s] = b(f32(S[s]) == f32(S[s + 1]))
            case .f32Ne: S[s] = b(f32(S[s]) != f32(S[s + 1]))
            case .f32Lt: S[s] = b(f32(S[s]) < f32(S[s + 1]))
            case .f32Gt: S[s] = b(f32(S[s]) > f32(S[s + 1]))
            case .f32Le: S[s] = b(f32(S[s]) <= f32(S[s + 1]))
            case .f32Ge: S[s] = b(f32(S[s]) >= f32(S[s + 1]))
            case .f64Eq: S[s] = b(f64(S[s]) == f64(S[s + 1]))
            case .f64Ne: S[s] = b(f64(S[s]) != f64(S[s + 1]))
            case .f64Lt: S[s] = b(f64(S[s]) < f64(S[s + 1]))
            case .f64Gt: S[s] = b(f64(S[s]) > f64(S[s + 1]))
            case .f64Le: S[s] = b(f64(S[s]) <= f64(S[s + 1]))
            case .f64Ge: S[s] = b(f64(S[s]) >= f64(S[s + 1]))

            case .i32Clz: S[s] = UInt64(u32(S[s]).leadingZeroBitCount)
            case .i32Ctz: S[s] = UInt64(u32(S[s]).trailingZeroBitCount)
            case .i32Popcnt: S[s] = UInt64(u32(S[s]).nonzeroBitCount)
            case .i32Add: S[s] = z(u32(S[s]) &+ u32(S[s + 1]))
            case .i32Sub: S[s] = z(u32(S[s]) &- u32(S[s + 1]))
            case .i32Mul: S[s] = z(u32(S[s]) &* u32(S[s + 1]))
            case .i32DivS:
                let a = i32(S[s]), c = i32(S[s + 1])
                guard c != 0 else { throw WasmError.trap("Division by zero") }
                guard !(a == Int32.min && c == -1) else { throw WasmError.trap("Integer overflow") }
                S[s] = z(a / c)
            case .i32DivU:
                let c = u32(S[s + 1])
                guard c != 0 else { throw WasmError.trap("Division by zero") }
                S[s] = z(u32(S[s]) / c)
            case .i32RemS:
                let a = i32(S[s]), c = i32(S[s + 1])
                guard c != 0 else { throw WasmError.trap("Remainder by zero") }
                S[s] = c == -1 ? 0 : z(a % c)
            case .i32RemU:
                let c = u32(S[s + 1])
                guard c != 0 else { throw WasmError.trap("Remainder by zero") }
                S[s] = z(u32(S[s]) % c)
            case .i32And: S[s] = z(u32(S[s]) & u32(S[s + 1]))
            case .i32Or: S[s] = z(u32(S[s]) | u32(S[s + 1]))
            case .i32Xor: S[s] = z(u32(S[s]) ^ u32(S[s + 1]))
            case .i32Shl: S[s] = z(u32(S[s]) &<< (u32(S[s + 1]) & 31))
            case .i32ShrS: S[s] = z(i32(S[s]) &>> Int32(u32(S[s + 1]) & 31))
            case .i32ShrU: S[s] = z(u32(S[s]) &>> (u32(S[s + 1]) & 31))
            case .i32Rotl:
                let v = u32(S[s]), k = u32(S[s + 1]) & 31
                S[s] = z((v &<< k) | (v &>> ((32 &- k) & 31)))
            case .i32Rotr:
                let v = u32(S[s]), k = u32(S[s + 1]) & 31
                S[s] = z((v &>> k) | (v &<< ((32 &- k) & 31)))
            case .i64Clz: S[s] = UInt64(S[s].leadingZeroBitCount)
            case .i64Ctz: S[s] = UInt64(S[s].trailingZeroBitCount)
            case .i64Popcnt: S[s] = UInt64(S[s].nonzeroBitCount)
            case .i64Add: S[s] = S[s] &+ S[s + 1]
            case .i64Sub: S[s] = S[s] &- S[s + 1]
            case .i64Mul: S[s] = S[s] &* S[s + 1]
            case .i64DivS:
                let a = Int64(bitPattern: S[s]), c = Int64(bitPattern: S[s + 1])
                guard c != 0 else { throw WasmError.trap("Division by zero") }
                guard !(a == Int64.min && c == -1) else { throw WasmError.trap("Integer overflow") }
                S[s] = UInt64(bitPattern: a / c)
            case .i64DivU:
                let c = S[s + 1]
                guard c != 0 else { throw WasmError.trap("Division by zero") }
                S[s] = S[s] / c
            case .i64RemS:
                let a = Int64(bitPattern: S[s]), c = Int64(bitPattern: S[s + 1])
                guard c != 0 else { throw WasmError.trap("Remainder by zero") }
                S[s] = c == -1 ? 0 : UInt64(bitPattern: a % c)
            case .i64RemU:
                let c = S[s + 1]
                guard c != 0 else { throw WasmError.trap("Remainder by zero") }
                S[s] = S[s] % c
            case .i64And: S[s] = S[s] & S[s + 1]
            case .i64Or: S[s] = S[s] | S[s + 1]
            case .i64Xor: S[s] = S[s] ^ S[s + 1]
            case .i64Shl: S[s] = S[s] &<< (S[s + 1] & 63)
            case .i64ShrS: S[s] = UInt64(bitPattern: Int64(bitPattern: S[s]) &>> Int64(S[s + 1] & 63))
            case .i64ShrU: S[s] = S[s] &>> (S[s + 1] & 63)
            case .i64Rotl:
                let v = S[s], k = S[s + 1] & 63
                S[s] = (v &<< k) | (v &>> ((64 &- k) & 63))
            case .i64Rotr:
                let v = S[s], k = S[s + 1] & 63
                S[s] = (v &>> k) | (v &<< ((64 &- k) & 63))

            case .f32Abs: S[s] = S[s] & 0x7FFF_FFFF
            case .f32Neg: S[s] = (S[s] ^ 0x8000_0000) & 0xFFFF_FFFF
            case .f32Ceil: S[s] = bits(f32(S[s]).rounded(.up))
            case .f32Floor: S[s] = bits(f32(S[s]).rounded(.down))
            case .f32Trunc: S[s] = bits(f32(S[s]).rounded(.towardZero))
            case .f32Nearest: S[s] = bits(f32(S[s]).rounded(.toNearestOrEven))
            case .f32Sqrt: S[s] = bits(f32(S[s]).squareRoot())
            case .f32Add: S[s] = bits(f32(S[s]) + f32(S[s + 1]))
            case .f32Sub: S[s] = bits(f32(S[s]) - f32(S[s + 1]))
            case .f32Mul: S[s] = bits(f32(S[s]) * f32(S[s + 1]))
            case .f32Div: S[s] = bits(f32(S[s]) / f32(S[s + 1]))
            case .f32Min: S[s] = bits(fmin(f32(S[s]), f32(S[s + 1])))
            case .f32Max: S[s] = bits(fmax(f32(S[s]), f32(S[s + 1])))
            case .f32Copysign: S[s] = (S[s] & 0x7FFF_FFFF) | (S[s + 1] & 0x8000_0000)
            case .f64Abs: S[s] = S[s] & 0x7FFF_FFFF_FFFF_FFFF
            case .f64Neg: S[s] = S[s] ^ 0x8000_0000_0000_0000
            case .f64Ceil: S[s] = bits(f64(S[s]).rounded(.up))
            case .f64Floor: S[s] = bits(f64(S[s]).rounded(.down))
            case .f64Trunc: S[s] = bits(f64(S[s]).rounded(.towardZero))
            case .f64Nearest: S[s] = bits(f64(S[s]).rounded(.toNearestOrEven))
            case .f64Sqrt: S[s] = bits(f64(S[s]).squareRoot())
            case .f64Add: S[s] = bits(f64(S[s]) + f64(S[s + 1]))
            case .f64Sub: S[s] = bits(f64(S[s]) - f64(S[s + 1]))
            case .f64Mul: S[s] = bits(f64(S[s]) * f64(S[s + 1]))
            case .f64Div: S[s] = bits(f64(S[s]) / f64(S[s + 1]))
            case .f64Min: S[s] = bits(fmin(f64(S[s]), f64(S[s + 1])))
            case .f64Max: S[s] = bits(fmax(f64(S[s]), f64(S[s + 1])))
            case .f64Copysign: S[s] = (S[s] & 0x7FFF_FFFF_FFFF_FFFF) | (S[s + 1] & 0x8000_0000_0000_0000)

            case .i32WrapI64: S[s] = S[s] & 0xFFFF_FFFF
            case .i32TruncF32S:
                guard let t = truncIn(Double(f32(S[s])), -2147483648.0, 2147483648.0) else { throw WasmError.trap(truncTrap) }
                S[s] = z(Int32(t))
            case .i32TruncF32U:
                guard let t = truncIn(Double(f32(S[s])), -0.0, 4294967296.0), t > -1 else { throw WasmError.trap(truncTrap) }
                S[s] = z(UInt32(t))
            case .i32TruncF64S:
                guard let t = truncIn(f64(S[s]), -2147483648.0, 2147483648.0) else { throw WasmError.trap(truncTrap) }
                S[s] = z(Int32(t))
            case .i32TruncF64U:
                guard let t = truncIn(f64(S[s]), -0.0, 4294967296.0), t > -1 else { throw WasmError.trap(truncTrap) }
                S[s] = z(UInt32(t))
            case .i64ExtendI32S: S[s] = UInt64(bitPattern: Int64(i32(S[s])))
            case .i64ExtendI32U: S[s] = S[s] & 0xFFFF_FFFF
            case .i64TruncF32S:
                guard let t = truncIn(Double(f32(S[s])), -9223372036854775808.0, 9223372036854775808.0) else { throw WasmError.trap(truncTrap) }
                S[s] = UInt64(bitPattern: Int64(t))
            case .i64TruncF32U:
                guard let t = truncIn(Double(f32(S[s])), -0.0, 18446744073709551616.0), t > -1 else { throw WasmError.trap(truncTrap) }
                S[s] = UInt64(t)
            case .i64TruncF64S:
                guard let t = truncIn(f64(S[s]), -9223372036854775808.0, 9223372036854775808.0) else { throw WasmError.trap(truncTrap) }
                S[s] = UInt64(bitPattern: Int64(t))
            case .i64TruncF64U:
                guard let t = truncIn(f64(S[s]), -0.0, 18446744073709551616.0), t > -1 else { throw WasmError.trap(truncTrap) }
                S[s] = UInt64(t)
            case .f32ConvertI32S: S[s] = bits(Float(i32(S[s])))
            case .f32ConvertI32U: S[s] = bits(Float(u32(S[s])))
            case .f32ConvertI64S: S[s] = bits(Float(Int64(bitPattern: S[s])))
            case .f32ConvertI64U: S[s] = bits(u64ToF32(S[s]))
            case .f32DemoteF64: S[s] = bits(Float(f64(S[s])))
            case .f64ConvertI32S: S[s] = bits(Double(i32(S[s])))
            case .f64ConvertI32U: S[s] = bits(Double(u32(S[s])))
            case .f64ConvertI64S: S[s] = bits(Double(Int64(bitPattern: S[s])))
            case .f64ConvertI64U: S[s] = bits(Double(S[s]))
            case .f64PromoteF32: S[s] = bits(Double(f32(S[s])))
            case .i32Extend8S: S[s] = z(Int32(Int8(truncatingIfNeeded: S[s])))
            case .i32Extend16S: S[s] = z(Int32(Int16(truncatingIfNeeded: S[s])))
            case .i64Extend8S: S[s] = UInt64(bitPattern: Int64(Int8(truncatingIfNeeded: S[s])))
            case .i64Extend16S: S[s] = UInt64(bitPattern: Int64(Int16(truncatingIfNeeded: S[s])))
            case .i64Extend32S: S[s] = UInt64(bitPattern: Int64(Int32(truncatingIfNeeded: S[s])))
            case .i32TruncSatF32S: S[s] = z(satI32(Double(f32(S[s]))))
            case .i32TruncSatF32U: S[s] = z(satU32(Double(f32(S[s]))))
            case .i32TruncSatF64S: S[s] = z(satI32(f64(S[s])))
            case .i32TruncSatF64U: S[s] = z(satU32(f64(S[s])))
            case .i64TruncSatF32S: S[s] = UInt64(bitPattern: satI64(Double(f32(S[s]))))
            case .i64TruncSatF32U: S[s] = satU64(Double(f32(S[s])))
            case .i64TruncSatF64S: S[s] = UInt64(bitPattern: satI64(f64(S[s])))
            case .i64TruncSatF64U: S[s] = satU64(f64(S[s]))
            }
        }
    }
}
