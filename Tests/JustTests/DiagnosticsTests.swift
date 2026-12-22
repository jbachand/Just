import XCTest
@testable import Just

/// CORE-25: heap census (Runtime/Diagnostics.swift), free poisoning (debug builds), `just --heap-report`.
final class DiagnosticsTests: XCTestCase {
    func run(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "d.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }

    // MARK: census

    func testCensusMatchesLiveCountsAndPayloadCounters() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let h = rt.heap
        var held: [JustValue] = []
        for i in 0..<50 {                                 // {a, b, c} records, each with an array (the compiled subset has no literals for these)
            let o = ctx.makeObject(), arr = justNewArray(h, capacity: 0)
            _ = justArrayPush(h, arr.objPtr, .int(Int32(i))); _ = justArrayPush(h, arr.objPtr, .int(Int32(i + 1)))
            ctx.set(o, "a", .int(Int32(i))); ctx.set(o, "b", arr); ctx.set(o, "c", ctx.string("x\(i)"))
            held.append(o)
        }
        defer { for v in held { ctx.release(v) } }
        let c = justHeapCensus(h)
        XCTAssertEqual(c.liveObjects, h.pointee.liveObjects)
        XCTAssertEqual(c.classes.reduce(0) { $0 + $1.count }, h.pointee.liveObjects)
        XCTAssertEqual(c.payloadRecords, justPayloadLive)
        XCTAssertEqual(c.heapBytes, h.pointee.bytes)
        XCTAssertEqual(c.memoryUsed, justMemoryUsed(h))
        XCTAssertEqual(c.objectBytes + 0, c.classes.reduce(0) { $0 + $1.recordBytes })
        XCTAssertGreaterThanOrEqual(c.objectBytes, h.pointee.liveObjects * justRecordBytes)
        XCTAssertEqual(c.slotBytes, c.classes.reduce(0) { $0 + $1.slotBytes })
        let arrays = c.classes.first { $0.id == JustClass.array.rawValue }
        XCTAssertNotNil(arrays); XCTAssertGreaterThanOrEqual(arrays?.count ?? 0, 50)
        XCTAssertGreaterThan(arrays?.elementBytes ?? 0, 0)
        XCTAssertTrue(c.payloads.contains { $0.kind == "array.elements" })
        XCTAssertGreaterThan(c.treeShapes, 0)
        XCTAssertEqual(c.treeShapes, h.pointee.allShapes.count)
        XCTAssertEqual(c.rootShapes, h.pointee.rootShapes.count)
        XCTAssertGreaterThan(c.atomStrings, 100)
        XCTAssertGreaterThanOrEqual(c.shapes.first?.objects ?? 0, 50)       // the 50 {a,b,c} records share one shape
        XCTAssertTrue(c.shapes.contains { $0.keys == ["a", "b", "c"] })
        XCTAssertEqual(c.cycleZombies, 0)
    }

    func testCensusPayloadKindsAndDictionaryShapes() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let h = rt.heap
        let before = justHeapCensus(h)
        let pay0 = justPayloadLive
        let m = justNewMapObject(h, proto: nil, class: .map)
        _ = justMapSet(h, justMapTable(m.objPtr), key: .int(1), value: ctx.makeObject())
        let st = justNewMapObject(h, proto: nil, class: .set)
        _ = justMapSet(h, justMapTable(st.objPtr), key: .int(7), value: .undefined)
        let d = ctx.makeObject()
        for i in 0..<300 { ctx.set(d, "k\(i)", .int(Int32(i))) }     // 300 keys: dictionary mode
        defer { ctx.release(m); ctx.release(st); ctx.release(d) }
        let c = justHeapCensus(h)
        XCTAssertEqual(c.payloadRecords, justPayloadLive)
        XCTAssertGreaterThan(justPayloadLive, pay0)
        XCTAssertTrue(c.payloads.contains { $0.kind == "map" && $0.count >= 1 })
        XCTAssertTrue(c.payloads.contains { $0.kind == "set" && $0.count >= 1 })
        XCTAssertGreaterThanOrEqual(c.dictionaryShapes, before.dictionaryShapes + 1)      // 300 keys: dictionary mode
        XCTAssertEqual(c.liveObjects, h.pointee.liveObjects)
    }

    func testCensusTracksFreeAndCycleStats() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        _ = run(ctx, "function mk(n){ var a = {v: n}; var b = {a: a}; a.b = b; return n } for (var i = 0; i < 500; i++) mk(i); 0")
        let leaked = justHeapCensus(rt.heap)
        let freed = rt.collectGarbage()
        let after = justHeapCensus(rt.heap)
        XCTAssertGreaterThanOrEqual(freed, 1000)
        XCTAssertEqual(leaked.liveObjects - after.liveObjects, freed)
        XCTAssertEqual(after.cycleRuns, rt.heap.pointee.cycleRuns)
        XCTAssertGreaterThanOrEqual(after.cycleFreed, freed)
        XCTAssertEqual(after.cycleZombies, 0)
        // grew(): the leaked cycles show up as the largest change between the two key censuses
        let g = JustHeapCensus.grew(from: justCensusKeys(rt.heap), to: justCensusKeys(rt.heap))
        XCTAssertTrue(g.isEmpty)
    }

    func testGrewReportsKeyDeltas() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let k0 = justCensusKeys(rt.heap)
        var held: [JustValue] = []
        defer { for v in held { ctx.release(v) } }
        for i in 0..<40 { let o = ctx.makeObject(); ctx.set(o, "leakA", .int(Int32(i))); ctx.set(o, "leakB", .int(Int32(i))); held.append(o) }
        let g = JustHeapCensus.grew(from: k0, to: justCensusKeys(rt.heap))
        let row = g.first { $0.key == "object{leakA,leakB}" }
        XCTAssertEqual(row?.delta, 40)
        XCTAssertEqual(row?.now, 40)
        XCTAssertEqual(g.first?.key, "object{leakA,leakB}")                  // sorted by |delta|, largest first
    }

    func testTextAndJSONReports() throws {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.set(o, "q\"uo\\te\n", .int(2))
        let c = justHeapCensus(rt.heap)
        let t = c.text()
        for needle in ["[heap] objects \(c.liveObjects)", "by class:", "by payload kind:", "by shape", "shapes: tree", "atoms: entries", "cycles: runs"] {
            XCTAssertTrue(t.contains(needle), needle)
        }
        let j = c.json()
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any])
        XCTAssertEqual(obj["objects"] as? Int, c.liveObjects)
        XCTAssertEqual((obj["memory"] as? [String: Any])?["payloadRecords"] as? Int, c.payloadRecords)
        XCTAssertEqual((obj["classes"] as? [[String: Any]])?.reduce(0) { $0 + (($1["count"] as? Int) ?? 0) }, c.liveObjects)
        XCTAssertNotNil((obj["cycles"] as? [String: Any])?["zombies"])
        XCTAssertEqual(j, c.json())            // deterministic
    }

    func testHeapReportDriver() throws {
        let (err, text) = JustDiagnostics.heapReport(source: "var keep = {a: {d: 1}, b: {c: 3}}; 0", filename: "r.js", json: false)
        XCTAssertNil(err)
        XCTAssertTrue(text.hasPrefix("[heap] objects "), text)
        let (err2, json) = JustDiagnostics.heapReport(source: "var keep = {z: {y: 1}}; 0", filename: "r.js", json: true)
        XCTAssertNil(err2)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let (err3, report3) = JustDiagnostics.heapReport(source: "null.x", filename: "r.js", json: false)
        XCTAssertNotNil(err3)
        XCTAssertTrue(report3.hasPrefix("[heap]"))
    }

    // MARK: poisoning (debug builds)

    func testPoisonIsOffByDefaultAndOptionParses() {
        XCTAssertFalse(JustOptions().poisonFreed)
        XCTAssertTrue(JustOptions().applyingEnvironment(["JUST_POISON": "1"]).poisonFreed)
        XCTAssertFalse(JustOptions().applyingEnvironment(["JUST_POISON": "0"]).poisonFreed)
        let rt = JustRuntime(); defer { rt.teardown() }
        XCTAssertFalse(rt.heap.pointee.poison)
    }

    #if DEBUG
    func testFreedObjectIsPoisonedAndNeverRecycled() {
        var o = JustOptions(); o.poisonFreed = true
        let rt = JustRuntime(options: o)
        XCTAssertTrue(justPoisonEnabled)
        let ctx = rt.newContext()
        let obj = ctx.makeObject()
        ctx.set(obj, "x", .int(1))
        let p = obj.objPtr
        let q0 = justQuarantined()
        ctx.release(obj)                                   // rc 0: freed
        XCTAssertGreaterThan(justQuarantined(), q0)
        let raw = UnsafeRawPointer(p)
        XCTAssertEqual(raw.load(fromByteOffset: 0, as: Int32.self), Int32(bitPattern: 0xDDDDDDDD))      // rc
        XCTAssertEqual(raw.load(fromByteOffset: 24, as: UInt64.self), justPoisonWord)                   // shape
        XCTAssertEqual(raw.load(fromByteOffset: 48, as: UInt64.self), justPoisonWord)                   // payload word a
        for i in 0..<justRecordBytes { XCTAssertEqual(raw.load(fromByteOffset: i, as: UInt8.self), justPoisonByte) }
        let again = ctx.makeObject()                       // the freed record must not come back
        XCTAssertNotEqual(again.objPtr, p)
        ctx.release(again)
        XCTAssertEqual(raw.load(fromByteOffset: 0, as: Int32.self), Int32(bitPattern: 0xDDDDDDDD))
        rt.teardown()
        XCTAssertFalse(justPoisonEnabled)
    }

    func testFreedSlotBlockAndStringArePoisoned() {
        var o = JustOptions(); o.poisonFreed = true
        let rt = JustRuntime(options: o); defer { rt.teardown() }
        let ctx = rt.newContext()
        let obj = ctx.makeObject()
        for i in 0..<12 { ctx.set(obj, "k\(i)", .int(Int32(i))) }      // out-of-line slots
        let slots = obj.objPtr.pointee.slots
        XCTAssertNotNil(slots)
        let s = ctx.string("a string that is long enough to need its own cell")
        let sp = UnsafeRawPointer(s.strPtr)
        let len = Int(s.strPtr.pointee.length)
        XCTAssertGreaterThan(len, 0)
        ctx.release(obj)
        let raw = UnsafeRawPointer(slots!)
        XCTAssertEqual(raw.load(fromByteOffset: 0, as: UInt64.self), justPoisonWord)
        XCTAssertEqual(raw.load(fromByteOffset: 8, as: UInt64.self), justPoisonWord)
        ctx.release(s)
        XCTAssertEqual(sp.load(fromByteOffset: 0, as: Int32.self), Int32(bitPattern: 0xDDDDDDDD))
    }

    func testPoisonedRuntimeStillRunsScriptsAndCollectsCycles() {
        var o = JustOptions(); o.poisonFreed = true
        let rt = JustRuntime(options: o)
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, "function mk(n){ var a = {v: n}; var b = {a: a, w: n}; a.b = b; return {k: n} } var t = 0; for (var i = 0; i < 3000; i++) t += mk(i).k; t"), "4498500")
        rt.collectGarbage()
        XCTAssertEqual(justHeapCensus(rt.heap).cycleZombies, 0)
        rt.teardown()
    }

    /// A deliberate use-after-free crashes: the child process frees an object under poisoning and reads its shape.
    func testUseAfterFreeCrashesInASubprocess() throws {
        if ProcessInfo.processInfo.environment["JUST_C25_CHILD"] == "1" {
            var o = JustOptions(); o.poisonFreed = true
            let rt = JustRuntime(options: o)
            let ctx = rt.newContext()
            let obj = ctx.makeObject()
            let p = obj.objPtr
            ctx.release(obj)
            let n = p.pointee.shape.pointee.count             // shape = 0xDDDD...: SIGSEGV / SIGBUS
            print("survived \(n)")
            rt.teardown()
            return
        }
        let bundle = Bundle(for: DiagnosticsTests.self).bundlePath
        func child(poison: Bool) throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["xctest", "-XCTest", "JustTests.DiagnosticsTests/testUseAfterFreeCrashesInASubprocess", bundle]
            var env = ProcessInfo.processInfo.environment
            env["JUST_C25_CHILD"] = "1"
            p.environment = env
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            return p
        }
        let p = try child(poison: true)
        XCTAssertEqual(p.terminationReason, .uncaughtSignal, "the stale read must crash, status \(p.terminationStatus)")
    }
    #endif
}
