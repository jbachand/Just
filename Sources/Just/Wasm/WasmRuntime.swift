// WasmRuntime.swift
// Just — WebAssembly (MISC-09): the store, instances, memories, tables, globals and functions.
//
// WebAssembly Core 2.0 §4 (execution). Values live in 64-bit slots as bit patterns: i32 / f32
// zero-extended (so `i64.extend_i32_u` and the reinterprets are free), references as ids into the
// owning store's reference table (0 = null). A frame is a window of the value stack: slots
// 0 ..< localCount are its locals, then its operand stack; a call puts the callee's frame on the
// caller's argument slots, so the results land where the caller expects them (WasmCompiler.swift).
//
// Engine independence (Wave 0): this file knows no JS value type. Every JS value a wasm object has
// to keep (the `WebAssembly.Memory` object, `memory.buffer`, an imported JS callable, an externref)
// is an opaque `UInt64` (the value's bits) that the JS API layer (MISC-10) owns through the
// `WasmHostBridge` the store holds. The bridge also performs host calls and learns of memory growth.
//
// A memory's bytes are a raw `calloc`/`realloc` block owned by `WasmMemory`; the JS `ArrayBuffer`
// over them is a non-owning view. `grow` may move the block: the bridge's `memoryGrew` must detach
// the old buffer (JS API §5.2). The interpreter re-reads the base pointer after every call out,
// grow and instance switch.
//
// Per-store state replaces JeffJS's process-wide `WasmRefs` (NSLock), the thread dictionary stack
// and `unowned` JS context: one JS thread per runtime, nothing locked.
//
// Copyright (c) 2026 Jeff Bachand. MIT License; see the LICENSE file.

import Foundation

/// What the embedding runtime provides to a Wasm store.
nonisolated protocol WasmHostBridge: AnyObject {
    /// Calls the JS function of `f` (a host function). `args` holds `f.type.params` slot values; on
    /// return `results` (which may alias `args`) holds `f.type.results`. Read all args before
    /// writing results. Throw `WasmError.jsException` when a JS exception is pending, `.trap` for a
    /// wasm trap (e.g. wrong result count).
    func callHost(_ f: WasmFunction, args: UnsafeMutablePointer<UInt64>, results: UnsafeMutablePointer<UInt64>) throws
    /// The store drops its claim on an opaque JS value it was handed (release path).
    func releaseHandle(_ bits: UInt64)
    /// The store takes a claim on an opaque JS value (externref registration).
    func retainHandle(_ bits: UInt64)
    /// `memory.grow` succeeded: the old `bytes` pointer is invalid; detach `memory.buffer` and drop
    /// `memory.bufferObject`.
    func memoryGrew(_ m: WasmMemory)
    /// A wasm loop may never call into its host. Poll at interpreter safe points.
    func pollInterrupt() throws
    func reserveStorage(_ bytes: Int) -> Bool
    func releaseStorage(_ bytes: Int)
}

nonisolated extension WasmHostBridge {
    func pollInterrupt() throws {}
    func reserveStorage(_ bytes: Int) -> Bool { true }
    func releaseStorage(_ bytes: Int) {}
}

nonisolated final class WasmMemory {
    private(set) var bytes: UnsafeMutableRawPointer
    private(set) var byteLength: Int
    var maxPages: UInt32?
    /// Bumped by every successful grow (0 pages too): a view made at an older epoch is detached.
    private(set) var epoch: UInt32 = 0
    /// Weak wrapper identities, cleared by the JS binding’s finalizers.
    var bufferObject: UInt64 = 0
    var jsObject: UInt64 = 0
    private let host: WasmHostBridge?

    init?(pages: UInt32, max: UInt32?, host: WasmHostBridge?) {
        let length = Int(pages) * 65_536
        let allocation = Swift.max(length, 1)
        guard length <= 1 << 30, host?.reserveStorage(allocation) != false else { return nil }
        guard let storage = calloc(allocation, 1) else {
            host?.releaseStorage(allocation)
            return nil
        }
        bytes = storage
        byteLength = length
        maxPages = max
        self.host = host
    }

    deinit {
        free(bytes)
        host?.releaseStorage(Swift.max(byteLength, 1))
    }

    var pages: UInt32 { UInt32(byteLength / 65_536) }

    /// A successful grow, including by zero, invalidates the previous fixed-length buffer.
    func grow(by delta: UInt32) -> UInt32? {
        let old = pages
        let limit = min(maxPages ?? WasmDecoder.maxMemoryPages, WasmDecoder.maxMemoryPages)
        guard UInt64(old) + UInt64(delta) <= UInt64(limit) else { return nil }
        let newLength = Int(old + delta) * 65_536
        guard newLength <= 1 << 30 else { return nil }
        if newLength != byteLength {
            let extra = Swift.max(newLength, 1) - Swift.max(byteLength, 1)
            guard host?.reserveStorage(extra) != false else { return nil }
            guard let storage = realloc(bytes, newLength) else {
                host?.releaseStorage(extra)
                return nil
            }
            memset(storage + byteLength, 0, newLength - byteLength)
            bytes = storage
            byteLength = newLength
        }
        epoch &+= 1
        host?.memoryGrew(self)
        return old
    }
}

nonisolated final class WasmTable {
    let elemType: WasmValType
    private(set) var base: UnsafeMutablePointer<UInt64>
    private(set) var count: Int
    private var capacity: Int
    private let host: WasmHostBridge?
    var max: UInt32?
    var jsObject: UInt64 = 0

    init?(type: WasmValType, size: UInt32, max: UInt32?, fill: UInt64 = 0, host: WasmHostBridge?) {
        let capacity = Swift.max(Int(size), 1)
        let length = capacity * MemoryLayout<UInt64>.stride
        guard size <= WasmDecoder.maxTableSize, host?.reserveStorage(length) != false else { return nil }
        guard let storage = malloc(length) else {
            host?.releaseStorage(length)
            return nil
        }
        elemType = type
        count = Int(size)
        self.capacity = capacity
        base = storage.bindMemory(to: UInt64.self, capacity: capacity)
        base.initialize(repeating: fill, count: count)
        self.max = max
        self.host = host
    }

    deinit {
        free(base)
        host?.releaseStorage(capacity * MemoryLayout<UInt64>.stride)
    }

    subscript(i: Int) -> UInt64 {
        @inline(__always) get { base[i] }
        @inline(__always) set { base[i] = newValue }
    }

    func grow(by delta: UInt32, fill: UInt64) -> UInt32? {
        let old = UInt32(count)
        let limit = min(max ?? WasmDecoder.maxTableSize, WasmDecoder.maxTableSize)
        guard UInt64(old) + UInt64(delta) <= UInt64(limit) else { return nil }
        let newCount = count + Int(delta)
        if newCount > capacity {
            let preferred = min(Int(limit), Swift.max(newCount, capacity * 2))
            if !resizeCapacity(preferred) {
                guard preferred != newCount, resizeCapacity(newCount) else { return nil }
            }
        }
        (base + count).initialize(repeating: fill, count: Int(delta))
        count = newCount
        return old
    }

    private func resizeCapacity(_ limit: Int) -> Bool {
        let stride = MemoryLayout<UInt64>.stride
        let extra = (limit - capacity) * stride
        guard host?.reserveStorage(extra) != false else { return false }
        guard let storage = realloc(base, limit * stride) else {
            host?.releaseStorage(extra)
            return false
        }
        base = storage.bindMemory(to: UInt64.self, capacity: limit)
        capacity = limit
        return true
    }
}

nonisolated final class WasmGlobal {
    let type: WasmGlobalType
    var bits: UInt64
    var jsObject: UInt64 = 0
    init(type: WasmGlobalType, bits: UInt64) { self.type = type; self.bits = bits }
}

/// A function: defined in an instance, or a host (JS) function imported into one.
nonisolated final class WasmFunction {
    let type: WasmFuncType
    unowned(unsafe) var instance: WasmInstance?
    /// Keeps `instance` alive while the function is reachable (a table, an exported JS function,
    /// another instance's imports): a failed instantiation's functions can outlive it in an imported
    /// table (linking.wast). The instance → function → instance cycle is broken by `WasmStore.release`.
    var instanceRef: WasmInstance?
    let code: WasmCompiledFunction?
    /// A host function: the JS callable's bits (owned by the JS layer, released through the bridge).
    var host: UInt64 = 0
    /// The function's index in its module (exported functions are named after it).
    let index: Int
    /// The exported JS function object (identity across exports / tables), opaque, 0 = none.
    var jsObject: UInt64 = 0
    /// The store the function was made in (owns its reference id).
    let store: WasmStore
    private var refIDStorage: UInt64 = 0
    /// The funcref bits of this function, registered on first use.
    var refID: UInt64 {
        if refIDStorage == 0 { refIDStorage = store.register(self) }
        return refIDStorage
    }

    init(type: WasmFuncType, instance: WasmInstance?, code: WasmCompiledFunction?, index: Int, store: WasmStore) {
        self.type = type
        self.instance = instance
        self.instanceRef = instance
        self.code = code
        self.index = index
        self.store = store
    }
}

/// An externref's entry in the reference table.
nonisolated final class WasmExtern {
    let bits: UInt64
    init(_ bits: UInt64) { self.bits = bits }
}

/// The value stack of one store (re-entered calls stack up). Zero pages come lazily from calloc.
nonisolated final class WasmStack {
    static let slots = 1 << 19   // 4 MiB of 64-bit slots
    let base: UnsafeMutablePointer<UInt64>
    var top: Int = 0   // first free slot
    var depth = 0

    init() {
        base = calloc(Self.slots, 8)!.assumingMemoryBound(to: UInt64.self)
    }
    deinit { free(base) }
}

/// The store (Core §4.2.1) of one realm: the instances, host functions, reference ids and JS
/// handles made in it. Swift objects here hold opaque JS values that hold them back, a cycle the JS
/// collector cannot see, so the whole store lives until its realm is destroyed, which calls `release`.
/// Reference ids (funcref / externref slot bits, 0 = null) index `refs`; they are never reused and
/// are meaningful only inside this store.
nonisolated final class WasmStore {
    var instances: [WasmInstance] = []
    var hostFunctions: [WasmFunction] = []
    /// `refs[id - 1]`; nil after release.
    private(set) var refs: [AnyObject?] = []
    private var externIDs: [UInt64: UInt64] = [:]
    /// Exported functions whose JS objects the store owns.
    var wrappedFunctions: [WasmFunction] = []
    var host: WasmHostBridge?
    private var stackStorage: WasmStack?
    var stack: WasmStack {
        if let s = stackStorage { return s }
        let s = WasmStack()
        stackStorage = s
        return s
    }

    init() {}

    func register(_ o: AnyObject) -> UInt64 {
        refs.append(o)
        return UInt64(refs.count)
    }

    func function(_ id: UInt64) -> WasmFunction? {
        guard id != 0, id <= UInt64(refs.count) else { return nil }
        return refs[Int(id - 1)] as? WasmFunction
    }

    /// An externref for an opaque JS value (the JS layer maps null to 0 itself); one id per distinct bits.
    func extern(_ bits: UInt64) -> UInt64 {
        if let id = externIDs[bits] { return id }
        host?.retainHandle(bits)
        let id = register(WasmExtern(bits))
        externIDs[bits] = id
        return id
    }

    /// The JS value bits of an externref id (0 for null).
    func externBits(_ id: UInt64) -> UInt64 {
        guard id != 0, id <= UInt64(refs.count), let e = refs[Int(id - 1)] as? WasmExtern else { return 0 }
        return e.bits
    }

    func makeMemory(pages: UInt32, max: UInt32?) -> WasmMemory? {
        WasmMemory(pages: pages, max: max, host: host)
    }

    func makeTable(type: WasmValType, size: UInt32, max: UInt32?, fill: UInt64 = 0) -> WasmTable? {
        WasmTable(type: type, size: size, max: max, fill: fill, host: host)
    }

    /// The realm is going away: drop every JS value held from Swift and break the instance cycles.
    /// A function another realm still holds keeps its (now dead) instance; calling it traps.
    func release() {
        if let h = host {
            for f in wrappedFunctions {
                if f.jsObject != 0 { h.releaseHandle(f.jsObject) }
                f.jsObject = 0
            }
            for f in hostFunctions { if f.host != 0 { h.releaseHandle(f.host) }; f.host = 0 }
            for o in refs { if let e = o as? WasmExtern { h.releaseHandle(e.bits) } }
        }
        wrappedFunctions = []
        hostFunctions = []
        for inst in instances {
            inst.dead = true
            inst.functions = []
            inst.tables = []
            inst.memories = []
            inst.globals = []
        }
        instances = []
        for i in refs.indices { refs[i] = nil }
        externIDs = [:]
        host = nil
    }
}

nonisolated final class WasmInstance {
    let module: WasmModule
    var functions: [WasmFunction] = []
    var tables: [WasmTable] = []
    var memories: [WasmMemory] = []
    var globals: [WasmGlobal] = []
    var droppedData: [Bool] = []
    var droppedElems: [Bool] = []
    let store: WasmStore
    /// Set when the realm's store was released: the instance's state is gone, calls into it trap.
    var dead = false

    init(module: WasmModule, store: WasmStore) {
        self.module = module
        self.store = store
    }

    /// Instantiation (§4.5.4) after the imports were resolved and type-checked by the JS API:
    /// globals, tables, memories, element and data segments, then the start function.
    func initialize(importedFunctions: [WasmFunction], importedTables: [WasmTable],
                    importedMemories: [WasmMemory], importedGlobals: [WasmGlobal]) throws {
        let m = module
        // Prepare the whole allocation before publishing anything or applying active segments.
        // The temporary arrays release their reservations if any allocation fails.
        var newTables = importedTables
        for table in m.tables.dropFirst(m.importedTableCount) {
            guard let created = store.makeTable(type: table.elem, size: table.limits.min, max: table.limits.max) else {
                throw WasmError.allocationFailed
            }
            newTables.append(created)
        }
        var newMemories = importedMemories
        for memory in m.memories.dropFirst(m.importedMemoryCount) {
            guard let created = store.makeMemory(pages: memory.min, max: memory.max) else {
                throw WasmError.allocationFailed
            }
            newMemories.append(created)
        }
        tables = newTables
        memories = newMemories
        functions = importedFunctions
        for (i, code) in m.code.enumerated() {
            let idx = m.importedFuncCount + i
            functions.append(WasmFunction(type: m.types[m.funcTypes[idx]], instance: self, code: code, index: idx, store: store))
        }
        globals = importedGlobals
        for def in m.globalDefs {
            globals.append(WasmGlobal(type: def.type, bits: evalConst(def.initExpr)))
        }
        droppedData = [Bool](repeating: false, count: m.datas.count)
        droppedElems = [Bool](repeating: false, count: m.elems.count)
        // Element segments (active: copied, then dropped; declarative: dropped).
        for (i, seg) in m.elems.enumerated() {
            switch seg.mode {
            case .active(let t, let off):
                let offset = UInt32(truncatingIfNeeded: evalConst(off))
                let table = tables[t]
                guard UInt64(offset) + UInt64(seg.items.count) <= UInt64(table.count) else {
                    throw WasmError.trap("Out of bounds table access")
                }
                for (k, item) in seg.items.enumerated() { table[Int(offset) + k] = evalConst(item) }
                droppedElems[i] = true
            case .declarative: droppedElems[i] = true
            case .passive: break
            }
        }
        for (i, seg) in m.datas.enumerated() {
            guard case .active(let mi, let off) = seg.mode else { continue }
            let offset = UInt32(truncatingIfNeeded: evalConst(off))
            let mem = memories[mi]
            guard UInt64(offset) + UInt64(seg.bytes.count) <= UInt64(mem.byteLength) else {
                throw WasmError.trap("Out of bounds memory access")
            }
            if !seg.bytes.isEmpty {
                seg.bytes.withUnsafeBytes { src in
                    (mem.bytes + Int(offset)).copyMemory(from: src.baseAddress!, byteCount: seg.bytes.count)
                }
            }
            droppedData[i] = true
        }
        if let s = m.start {
            _ = try WasmInterpreter.invoke(functions[s], args: [])
        }
    }

    func evalConst(_ e: WasmConstExpr) -> UInt64 {
        switch e {
        case .i32(let v): return UInt64(UInt32(bitPattern: v))
        case .i64(let v): return UInt64(bitPattern: v)
        case .f32(let b): return UInt64(b)
        case .f64(let b): return b
        case .globalGet(let g): return globals[g].bits
        case .refNull: return 0
        case .refFunc(let f): return functions[f].refID
        case .program(let ops):
            var st: [UInt64] = []
            for op in ops {
                switch op {
                case .push(let e): st.append(evalConst(e))
                default:
                    let b = st.removeLast(), a = st.removeLast()
                    switch op {
                    case .i32Add: st.append(UInt64(UInt32(truncatingIfNeeded: a) &+ UInt32(truncatingIfNeeded: b)))
                    case .i32Sub: st.append(UInt64(UInt32(truncatingIfNeeded: a) &- UInt32(truncatingIfNeeded: b)))
                    case .i32Mul: st.append(UInt64(UInt32(truncatingIfNeeded: a) &* UInt32(truncatingIfNeeded: b)))
                    case .i64Add: st.append(a &+ b)
                    case .i64Sub: st.append(a &- b)
                    case .i64Mul: st.append(a &* b)
                    case .push: break
                    }
                }
            }
            return st.last ?? 0
        }
    }
}
