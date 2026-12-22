// Diagnostics.swift — JUST_PORT.md §4 CORE-25: heap census, free poisoning, `just --heap-report`.
// Behaviour of JeffJS Core/JeffJSHeapCensus.swift, JeffJSZombieDebug.swift and Environment/JeffJSEnvironment+HeapDebug.swift,
// rebuilt on the live list. Nothing here is on a value path: the census is a walk of `h.gcHead` plus a few counters the
// heap already keeps, and poisoning exists only in debug builds (`#if DEBUG`: in release the hooks are empty inline
// functions, so the kernels' instructions are unchanged).
//
// CENSUS (`justHeapCensus(h)`): objects by class (count, record bytes, out-of-line slot bytes, element bytes), by shape
// (tree shapes by object count, with the key names and the proto's class), by payload kind (classes with a payload
// record, plus array element blocks), the atom table (strings, symbols), shapes (tree, dictionary, retired) and the
// cycle collector's stats. Heap strings are not on any list (they are refcounted leaves), so they are reported as
// what the heap charges (`h.bytes`) and what the atom table holds; no per-string walk exists.
// `census.grew(since:)` is the diff of two censuses by key (JEFFJS_HEAP_CENSUS_S's "grew +N" lines); the periodic
// timer is the embedder's, the engine does not read the environment.
//
// POISONING (debug builds, `JustOptions.poisonFreed` / JUST_POISON=1 through `applyingEnvironment`): every freed object
// record, slot block, payload/element block, var ref and string cell is filled with 0xDD and parked in a bounded
// quarantine ring instead of going back on a free list, so a stale pointer reads rc = 0xDDDDDDDD, shape =
// 0xDDDD_DDDD_DDDD_DDDD and crashes at the first dereference (JeffJSZombieDebug's "freed objects stay allocated, any
// touch is reported", with the process's own SIGSEGV as the report). The ring evicts oldest-first (`free`).

import Foundation

// MARK: - Poisoning

/// Byte every freed block is filled with (debug builds, poisoning on).
nonisolated let justPoisonByte: UInt8 = 0xDD
nonisolated let justPoisonWord: UInt64 = 0xDDDD_DDDD_DDDD_DDDD
/// Blocks kept (poisoned, never reused) before the oldest is really freed.
nonisolated let justQuarantineCapacity = 1 << 14

/// True while at least one heap created with `poisonFreed` is alive (debug builds only; always false in release).
nonisolated(unsafe) var justPoisonEnabled = false

#if DEBUG
/// The ring's lock. A zeroed `pthread_mutex_t()` is not a mutex on Darwin (lock returns EINVAL and locks nothing), so
/// two poisoning heaps on two threads (workers) raced on the ring: double frees at the last heap's flush. Initialized
/// once (Swift global = swift_once) at a stable address.
nonisolated private let justQuarantineMutex: UnsafeMutablePointer<pthread_mutex_t> = {
    let m = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    m.initialize(to: pthread_mutex_t())
    pthread_mutex_init(m, nil)
    return m
}()
nonisolated(unsafe) private var justQuarantineRing: UnsafeMutablePointer<UnsafeMutableRawPointer?>? = nil
nonisolated(unsafe) private var justQuarantineNext = 0
nonisolated(unsafe) private var justPoisonHeaps = 0
nonisolated(unsafe) private var justQuarantineCount = 0

/// A heap was created with poisoning on.
nonisolated func justPoisonHeapCreated() {
    pthread_mutex_lock(justQuarantineMutex)
    if justQuarantineRing == nil {
        let r = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: justQuarantineCapacity)
        r.initialize(repeating: nil, count: justQuarantineCapacity)
        justQuarantineRing = r
    }
    justPoisonHeaps += 1
    justPoisonEnabled = true
    pthread_mutex_unlock(justQuarantineMutex)
}

/// A poisoning heap is being destroyed: when it was the last, the ring is really freed.
nonisolated func justPoisonHeapDestroyed() {
    pthread_mutex_lock(justQuarantineMutex)
    justPoisonHeaps -= 1
    if justPoisonHeaps <= 0 {
        justPoisonHeaps = 0
        justPoisonEnabled = false
        if let r = justQuarantineRing {
            for i in 0..<justQuarantineCapacity { if let p = r[i] { free(p); r[i] = nil } }
            justQuarantineCount = 0
        }
    }
    pthread_mutex_unlock(justQuarantineMutex)
}

/// Fill `bytes` of `p` (from `skip`) with the poison pattern and park the block; the oldest parked block is freed.
/// `p` must be a malloc'd block no longer reachable from the heap.
nonisolated func justPoisonBlock(_ p: UnsafeMutableRawPointer, bytes: Int) {
    memset(p, Int32(justPoisonByte), bytes)
    pthread_mutex_lock(justQuarantineMutex)
    if let r = justQuarantineRing {
        if let old = r[justQuarantineNext] { free(old) } else { justQuarantineCount += 1 }
        r[justQuarantineNext] = p
        justQuarantineNext = (justQuarantineNext + 1) & (justQuarantineCapacity - 1)
        pthread_mutex_unlock(justQuarantineMutex)
    } else {
        pthread_mutex_unlock(justQuarantineMutex)
        free(p)
    }
}

/// Blocks currently parked (tests).
nonisolated func justQuarantined() -> Int {
    pthread_mutex_lock(justQuarantineMutex); defer { pthread_mutex_unlock(justQuarantineMutex) }
    return justQuarantineCount
}

/// A dead object record (body already run). true = parked, the caller must not recycle or free it.
nonisolated func justPoisonObject(_ p: UnsafeMutablePointer<JustObject>) -> Bool {
    guard justPoisonEnabled else { return false }
    justPoisonBlock(UnsafeMutableRawPointer(p), bytes: justRecordBytes)
    return true
}
/// A size-class / slot / payload block of `bytes` (>= 8). true = parked.
nonisolated func justPoisonSized(_ p: UnsafeMutableRawPointer, bytes: Int) -> Bool {
    guard justPoisonEnabled else { return false }
    justPoisonBlock(p, bytes: bytes)
    return true
}
/// A string cell about to be freed: poison it first (the memory then goes back to malloc).
nonisolated func justPoisonString(_ c: UnsafeMutablePointer<JustString>) -> Bool {
    guard justPoisonEnabled else { return false }
    // A rope's malloc block is justRopeCellBytes; justStringCellBytes also counts the flat cache it will need
    // (accounting), so poisoning that many bytes overran the block into its malloc neighbour (BLT-11 found it).
    let n = c.pointee.kind == JustStringKind.rope ? justRopeCellBytes : justStringCellBytes(c)
    justPoisonBlock(UnsafeMutableRawPointer(c), bytes: n)
    return true
}
#else
@inline(__always) nonisolated func justPoisonHeapCreated() {}
@inline(__always) nonisolated func justPoisonHeapDestroyed() {}
@inline(__always) nonisolated func justPoisonObject(_ p: UnsafeMutablePointer<JustObject>) -> Bool { false }
@inline(__always) nonisolated func justPoisonSized(_ p: UnsafeMutableRawPointer, bytes: Int) -> Bool { false }
@inline(__always) nonisolated func justPoisonString(_ c: UnsafeMutablePointer<JustString>) -> Bool { false }
#endif

// MARK: - Census

nonisolated struct JustCensusClassRow {
    var id: UInt16
    var name: String
    var count = 0
    var recordBytes = 0          // object records (+ the data slots of a native closure)
    var slotBytes = 0            // out-of-line property slot blocks (slotCap * 8)
    var elementBytes = 0         // array / arguments element blocks
}
nonisolated struct JustCensusShapeRow {
    var keys: [String]           // first own keys (at most 6)
    var keyCount: Int
    var protoClass: String       // class of the [[Prototype]] ("null" when none)
    var objects: Int
}
nonisolated struct JustCensusPayloadRow {
    var kind: String             // class name; "array.elements" for element blocks
    var count: Int
}

nonisolated struct JustHeapCensus {
    // objects
    var liveObjects = 0
    var objectBytes = 0          // records incl. native data slots
    var slotBytes = 0
    var elementBytes = 0
    var classes: [JustCensusClassRow] = []        // by count, descending
    var shapes: [JustCensusShapeRow] = []         // tree shapes by object count, descending (top 16)
    var payloads: [JustCensusPayloadRow] = []     // by count, descending
    /// Counters the heap keeps (tests compare the census against them).
    var payloadRecords = 0       // justPayloadLive
    var heapBytes = 0            // h.bytes: payload records, big blocks, counted strings
    var memoryUsed = 0           // justMemoryUsed (heapBytes + liveObjects * record)
    var memoryLimit = 0
    // strings and atoms
    var atomEntries = 0          // ids in the table, id 0 included
    var atomStrings = 0          // live string atoms
    var atomSymbols = 0          // live symbol / private-name atoms
    var atomCachedCells = 0      // string atoms with a cached string cell
    var atomBytes = 0            // character bytes of non-static string atoms
    // shapes
    var treeShapes = 0           // allShapes (immortal), retired roots included
    var rootShapes = 0           // entries of rootShapes
    var retiredShapes = 0        // root shapes no longer in rootShapes (cycle collector: proto nil, never freed)
    var hashedShapes = 0
    var dictionaryShapes = 0     // one per object in dictionary mode
    var shapeKeyCapacity = 0
    var codes = 0                // JustCode records
    var realms = 0
    // cycle collector
    var cycleRuns = 0, cycleFreed = 0, cycleZombies = 0, cycleShapesRetired = 0, cycleLastNanos = 0
    var bytesSinceCycle = 0, cycleThreshold = 0
}

nonisolated func justCensusClassName(_ h: JustHeapPtr, _ id: UInt16) -> String {
    if id >= JustClass.firstHost {
        let a = h.pointee.classes[Int(id)].name
        if a != JA.null, let n = justAtomTable(h).name(a), !n.isEmpty { return n }
        return "host\(id - JustClass.firstHost)"
    }
    return JustClass(rawValue: id).map { "\($0)" } ?? "class\(id)"
}

/// Walks the live list. Not for a script in flight with a half-built object, but safe at any VM safe point.
nonisolated func justHeapCensus(_ h: JustHeapPtr) -> JustHeapCensus {
    var c = JustHeapCensus()
    let atoms = justAtomTable(h)
    var cls: [UInt16: JustCensusClassRow] = [:]
    var shapeCount: [UInt: Int] = [:]
    var elemBlocks = 0
    var o = h.pointee.gcHead
    while let p = o {
        o = p.pointee.gcNext
        let id = p.pointee.classID
        var row = cls[id] ?? JustCensusClassRow(id: id, name: justCensusClassName(h, id))
        row.count += 1
        var rb = justRecordBytes
        if id == JustClass.nativeFunction.rawValue { rb += Int(justNativeMetaOf(p).nData) * MemoryLayout<JustValue>.stride }
        row.recordBytes += rb
        let sb = Int(p.pointee.slotCap) * MemoryLayout<JustValue>.stride
        row.slotBytes += sb
        if (id == JustClass.array.rawValue || id == JustClass.arguments.rawValue || id == JustClass.mappedArguments.rawValue),
           p.pointee.flags & JustObjFlags.dictElements == 0, p.pointee.a != 0 {
            row.elementBytes += Int((p.pointee.b >> 32) & 0x1FFF_FFFF) * MemoryLayout<JustValue>.stride
            elemBlocks += 1
        }
        cls[id] = row
        c.liveObjects += 1; c.objectBytes += rb; c.slotBytes += sb
        let s = p.pointee.shape
        if s.pointee.flags & JustShapeFlags.isDict != 0 { c.dictionaryShapes += 1 }
        else { shapeCount[UInt(bitPattern: s), default: 0] += 1 }
    }
    c.classes = cls.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
    c.elementBytes = c.classes.reduce(0) { $0 + $1.elementBytes }

    // payload kinds: classes whose rows say they carry a payload record
    var pay: [JustCensusPayloadRow] = []
    for r in c.classes where h.pointee.classes[Int(r.id)].flags.contains(.hasPayload) { pay.append(JustCensusPayloadRow(kind: r.name, count: r.count)) }
    if elemBlocks > 0 { pay.append(JustCensusPayloadRow(kind: "array.elements", count: elemBlocks)) }
    c.payloads = pay.sorted { $0.count != $1.count ? $0.count > $1.count : $0.kind < $1.kind }

    // shapes
    var rootSet = Set<UInt>(h.pointee.rootShapes.values.map { UInt(bitPattern: $0) })
    for s in h.pointee.allShapes {
        if s.pointee.parent == nil && !rootSet.contains(UInt(bitPattern: s)) { c.retiredShapes += 1 }
        if s.pointee.hash != nil { c.hashedShapes += 1 }
    }
    rootSet.removeAll()
    c.treeShapes = h.pointee.allShapes.count
    c.rootShapes = h.pointee.rootShapes.count
    c.shapeKeyCapacity = justShapeStats(h).keyCapacity
    var rows: [JustCensusShapeRow] = []
    for (addr, n) in shapeCount.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(16) {
        let s = UnsafeMutablePointer<JustShape>(bitPattern: addr).unsafelyUnwrapped
        var keys: [String] = []
        if let a = s.pointee.atoms {
            for i in 0..<Int(s.pointee.count) where a[i] != 0 && keys.count < 6 { keys.append(atoms.name(a[i]) ?? "#\(a[i])") }
        }
        let pc = s.pointee.proto.map { justCensusClassName(h, $0.pointee.classID) } ?? "null"
        rows.append(JustCensusShapeRow(keys: keys, keyCount: Int(s.pointee.count), protoClass: pc, objects: n))
    }
    c.shapes = rows

    // atoms
    c.atomEntries = atoms.count
    c.atomSymbols = atoms.liveSymbols
    for i in 1..<max(atoms.count, 1) {
        let e = atoms.entries + i
        if e.pointee.kind == 0 {
            c.atomStrings += 1
            if e.pointee.cell != nil { c.atomCachedCells += 1 }
            if e.pointee.flags & JustAtomFlags.isStatic == 0 {
                c.atomBytes += Int(e.pointee.len) * (e.pointee.flags & JustAtomFlags.wide != 0 ? 2 : 1)
            }
        }
    }

    // counters and stats
    c.payloadRecords = justPayloadLive
    c.heapBytes = h.pointee.bytes
    c.memoryUsed = justMemoryUsed(h)
    c.memoryLimit = h.pointee.memoryLimit
    c.codes = h.pointee.allCodes.count
    for i in 0..<256 where h.pointee.realms[i] != nil { c.realms += 1 }
    c.cycleRuns = h.pointee.cycleRuns; c.cycleFreed = h.pointee.cycleFreed; c.cycleZombies = h.pointee.cycleZombies
    c.cycleShapesRetired = h.pointee.cycleShapesRetired; c.cycleLastNanos = h.pointee.cycleLastNanos
    c.bytesSinceCycle = h.pointee.bytesSinceCycle; c.cycleThreshold = h.pointee.cycleThreshold
    return c
}

/// Per-key live counts, stable across censuses so two can be diffed (leak hunting): class name; plain objects add their
/// first own keys (`Object{type,target,...}`), functions their name.
nonisolated func justCensusKeys(_ h: JustHeapPtr) -> [String: Int] {
    var out: [String: Int] = [:]
    let atoms = justAtomTable(h)
    var o = h.pointee.gcHead
    while let p = o {
        o = p.pointee.gcNext
        let id = p.pointee.classID
        var key = justCensusClassName(h, id)
        if id == JustClass.object.rawValue {
            let s = p.pointee.shape
            if s.pointee.flags & JustShapeFlags.isDict != 0 { key += "{dict}" }
            else if let a = s.pointee.atoms {
                var names: [String] = [], n = 0
                for i in 0..<Int(s.pointee.count) where a[i] != 0 { n += 1; if names.count < 6 { names.append(atoms.name(a[i]) ?? "#\(a[i])") } }
                key += "{" + names.joined(separator: ",") + (n > 6 ? ",...+\(n - 6)" : "") + "}"
            }
        } else if id == JustClass.bytecodeFunction.rawValue || id == JustClass.nativeFunction.rawValue {
            let nm = p.pointee.u32 != 0 ? (atoms.name(p.pointee.u32) ?? "?") : ""
            key += " " + (nm.isEmpty ? "<anon>" : nm)
        }
        out[key, default: 0] += 1
    }
    return out
}

nonisolated extension JustHeapCensus {
    /// (key, delta, now) for keys whose count changed between `previous` and `now`, largest change first.
    static func grew(from previous: [String: Int], to now: [String: Int]) -> [(key: String, delta: Int, now: Int)] {
        var d: [(String, Int, Int)] = []
        for (k, v) in now where v != previous[k] ?? 0 { d.append((k, v - (previous[k] ?? 0), v)) }
        for (k, v) in previous where now[k] == nil { d.append((k, -v, 0)) }
        d.sort { abs($0.1) != abs($1.1) ? abs($0.1) > abs($1.1) : $0.0 < $1.0 }
        return d.map { (key: $0.0, delta: $0.1, now: $0.2) }
    }

    /// Human text (`just --heap-report`).
    func text(top: Int = 25) -> String {
        var l: [String] = []
        l.append("[heap] objects \(liveObjects)  records \(objectBytes) B  slots \(slotBytes) B  elements \(elementBytes) B")
        l.append("[heap] memory used \(memoryUsed) B  (counted \(heapBytes) B + records)  limit \(memoryLimit == 0 ? "none" : "\(memoryLimit) B")  payload records \(payloadRecords)")
        l.append("[heap] by class:")
        for r in classes.prefix(top) {
            l.append("[heap]   \(r.count)  \(r.name)  records \(r.recordBytes) B, slots \(r.slotBytes) B" + (r.elementBytes > 0 ? ", elements \(r.elementBytes) B" : ""))
        }
        if classes.count > top { l.append("[heap]   ... \(classes.count - top) more classes") }
        l.append("[heap] by payload kind:")
        for r in payloads.prefix(top) { l.append("[heap]   \(r.count)  \(r.kind)") }
        l.append("[heap] by shape (top \(shapes.count)):")
        for r in shapes {
            l.append("[heap]   \(r.objects) x {\(r.keys.joined(separator: ","))\(r.keyCount > r.keys.count ? ",...+\(r.keyCount - r.keys.count)" : "")} proto \(r.protoClass)")
        }
        l.append("[heap] shapes: tree \(treeShapes) (roots \(rootShapes), retired \(retiredShapes), hashed \(hashedShapes), key capacity \(shapeKeyCapacity)), dictionary \(dictionaryShapes)")
        l.append("[heap] atoms: entries \(atomEntries), strings \(atomStrings) (cached cells \(atomCachedCells), \(atomBytes) B dynamic), symbols \(atomSymbols)")
        l.append("[heap] code records \(codes), realms \(realms)")
        l.append("[heap] cycles: runs \(cycleRuns), freed \(cycleFreed), zombies \(cycleZombies), shapes retired \(cycleShapesRetired), last \(cycleLastNanos) ns, since last \(bytesSinceCycle) B / threshold \(cycleThreshold) B")
        return l.joined(separator: "\n")
    }

    /// JSON (`just --heap-report --json`): objects only, keys sorted, deterministic.
    func json() -> String {
        func s(_ x: String) -> String {
            var o = "\""
            for u in x.unicodeScalars {
                switch u {
                case "\"": o += "\\\""
                case "\\": o += "\\\\"
                case "\n": o += "\\n"
                case "\t": o += "\\t"
                default:
                    if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
                }
            }
            return o + "\""
        }
        func arr(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }
        let cl = classes.map { r in
            "{\"count\":\(r.count),\"elementBytes\":\(r.elementBytes),\"id\":\(r.id),\"name\":\(s(r.name)),\"recordBytes\":\(r.recordBytes),\"slotBytes\":\(r.slotBytes)}"
        }
        let pl = payloads.map { "{\"count\":\($0.count),\"kind\":\(s($0.kind))}" }
        let sh = shapes.map { r in
            "{\"keyCount\":\(r.keyCount),\"keys\":\(arr(r.keys.map(s))),\"objects\":\(r.objects),\"protoClass\":\(s(r.protoClass))}"
        }
        return "{" +
            "\"atoms\":{\"bytes\":\(atomBytes),\"cachedCells\":\(atomCachedCells),\"entries\":\(atomEntries),\"strings\":\(atomStrings),\"symbols\":\(atomSymbols)}," +
            "\"classes\":\(arr(cl))," +
            "\"codes\":\(codes)," +
            "\"cycles\":{\"bytesSinceCycle\":\(bytesSinceCycle),\"freed\":\(cycleFreed),\"lastNanos\":\(cycleLastNanos),\"runs\":\(cycleRuns),\"shapesRetired\":\(cycleShapesRetired),\"threshold\":\(cycleThreshold),\"zombies\":\(cycleZombies)}," +
            "\"memory\":{\"counted\":\(heapBytes),\"elementBytes\":\(elementBytes),\"limit\":\(memoryLimit),\"objectBytes\":\(objectBytes),\"payloadRecords\":\(payloadRecords),\"slotBytes\":\(slotBytes),\"used\":\(memoryUsed)}," +
            "\"objects\":\(liveObjects)," +
            "\"payloads\":\(arr(pl))," +
            "\"realms\":\(realms)," +
            "\"shapeTable\":\(arr(sh))," +
            "\"shapes\":{\"dictionary\":\(dictionaryShapes),\"hashed\":\(hashedShapes),\"keyCapacity\":\(shapeKeyCapacity),\"retired\":\(retiredShapes),\"roots\":\(rootShapes),\"tree\":\(treeShapes)}" +
            "}"
    }
}

// MARK: - CLI driver (`just --heap-report`)

/// Public entry for the command-line driver: runs the script on a fresh runtime, then censuses the heap before teardown
/// (the completion value is released first, so the census shows what the script left behind).
public nonisolated enum JustDiagnostics {
    /// `json` selects JSON over text. Returns the script's error text (nil when it ran) and the report.
    public static func heapReport(source: String, filename: String, json: Bool, options: JustOptions = JustOptions()) -> (error: String?, report: String) {
        var o = options
        if o.maxCallDepth == JustOptions().maxCallDepth { o.maxCallDepth = 1 << 16 }
        let rt = JustRuntime(options: o)
        defer { rt.teardown() }
        var err: String? = nil
        var report = ""
        do {
            let ctx = rt.newContext()
            let v = ctx.eval(source: source, filename: filename)
            if v.isException {
                let e = ctx.takeException()
                err = ctx.string(of: e) ?? "exception"
                ctx.release(e)
            } else {
                ctx.release(v)
            }
            rt.drainMicrotasks()
            let census = justHeapCensus(rt.heap)
            report = json ? census.json() : census.text()
        }
        return (err, report)
    }
}
