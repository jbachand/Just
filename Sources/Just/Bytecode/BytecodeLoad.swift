// BytecodeLoad.swift — AOT: bytecode file -> `JustCode` tree on a heap (docs/JUST_BYTECODE.md).
//
// What a load does, in file order: check the container (magic, layout version, ISA version, checksum), intern
// the file's names in this heap, copy the source text into a shared `JustSource`, then build each function exactly
// as `JustPasses.lower` + the emitter would have left it: the words (copied, then the atom words patched), empty
// inline caches (an object-literal template's shape rebuilt from the current realm's object root), closure
// variables, children, positions, constants, template sites, script declarations and the exception record.
// The codes join `heap.allCodes` (immortal, freed with the heap) and register their loop back-edges for the
// interrupt poll, as compiled codes do. No JavaScript runs and nothing is parsed.
//
// Record layout: BytecodeWrite.swift. A count read from the file is checked against the bytes that remain before
// anything is allocated for it (every element takes at least one byte), and every index (child, inline cache, word, name) against its table, so a damaged
// file throws instead of reading out of bounds. That is not a verifier: the instruction words themselves are
// trusted (see BytecodeFormat.swift).

import Foundation

nonisolated enum JustBytecodeLoader {

    /// Checks everything that can be checked without a heap: container, ISA version, compiler recalls, checksum.
    @discardableResult
    static func check(_ p: UnsafeRawBufferPointer, verifyChecksum: Bool = true) throws(JustBytecodeError) -> JustBCHeader {
        let hd = try JustBCHeader.read(p)
        try justBCCheckISA(hd)
        if verifyChecksum {
            let body = UnsafeRawBufferPointer(rebasing: p[justBCHeaderSize..<Int(hd.totalLength)])
            guard justBCChecksum(body) == hd.checksum else { throw .checksumMismatch }
        }
        return hd
    }

    /// The file name stored in a bytecode file (the name it was compiled under).
    static func filename(_ p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> String {
        _ = try JustBCHeader.read(p)
        guard var r = JustBCReader(p) else { throw .truncated }
        r.pos = justBCHeaderSize
        let n = try r.count(unit: 1)
        return String(decoding: try r.take(n), as: UTF8.self)
    }

    /// The source text stored in the file (nil when stripped): what `eval(bytecode:)` runs when this build cannot
    /// run the file's code. Reads the container only, so it works for a file of another instruction set.
    static func sourceText(_ p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> String? {
        let hd = try JustBCHeader.read(p)
        guard hd.flags & JustBCFlag.hasSource != 0 else { return nil }
        guard var r = JustBCReader(UnsafeRawBufferPointer(rebasing: p[0..<Int(hd.totalLength)])) else { throw .truncated }
        r.pos = justBCHeaderSize
        _ = try r.take(try r.count(unit: 1)); try r.pad4()                     // the script's name
        for _ in 0..<hd.atomCount {                                            // the names
            let w = try r.u32()
            let len = Int(w & 0x7FFF_FFFF) * (w >> 31 != 0 ? 2 : 1)
            _ = try r.take(len); try r.pad4()
        }
        return String(decoding: try r.take(Int(hd.sourceLength)), as: UTF8.self)
    }

    /// Builds the file's functions on `h` for the current realm and returns the entry script (run it with `justRun`).
    /// `filename` replaces the stored name in stacks and diagnostics (nil: the name it was compiled under).
    static func load(_ p: UnsafeRawBufferPointer, heap h: JustHeapPtr, filename: String? = nil,
                     verifyChecksum: Bool = true, register: Bool = true) throws(JustBytecodeError) -> UnsafeMutablePointer<JustCode> {
        let hd = try JustBCHeader.read(p)
        guard hd.flags & JustBCFlag.isModule == 0 else { throw .unsupported("running a module file as a script") }
        return try loadAny(p, heap: h, filename: filename, verifyChecksum: verifyChecksum, register: register).code
    }

    /// The same for a file compiled as an ES module (`CompileOptions.module`): what `JustDriver.compileModule` returns
    /// for its source. `url` names the module (stacks, `import()` referrers).
    static func loadModule(_ p: UnsafeRawBufferPointer, heap h: JustHeapPtr, url: String,
                           register: Bool = true) throws(JustBytecodeError) -> JustModuleCode {
        let hd = try JustBCHeader.read(p)
        guard hd.flags & JustBCFlag.isModule != 0 else { throw .unsupported("running a script file as a module") }
        // import.meta / import() find the running module by its JustSource (Runtime/Module.swift `bySource`).
        guard hd.flags & JustBCFlag.hasSource != 0 else { throw .unsupported("a module file without its source text") }
        guard let m = try loadAny(p, heap: h, filename: url, verifyChecksum: true, register: register).module else { throw .malformed("module record") }
        return m
    }

    private static func loadAny(_ p: UnsafeRawBufferPointer, heap h: JustHeapPtr, filename: String?, verifyChecksum: Bool,
                                register: Bool) throws(JustBytecodeError) -> (code: UnsafeMutablePointer<JustCode>, module: JustModuleCode?) {
        let hd = try check(p, verifyChecksum: verifyChecksum)
        guard hd.codeCount > 0 else { throw .malformed("no code") }
        guard var r = JustBCReader(UnsafeRawBufferPointer(rebasing: p[0..<Int(hd.totalLength)])) else { throw .truncated }
        r.pos = justBCHeaderSize
        let predefined = hd.predefinedAtoms

        let fnLen = try r.count(unit: 1)
        let stored = String(decoding: try r.take(fnLen), as: UTF8.self)
        try r.pad4()
        let fn = filename ?? stored

        // Names. A file name row is a table entry by construction, so canonical-index strings stay entries too.
        let table = justAtomTable(h)
        let nAtoms = Int(hd.atomCount)
        guard nAtoms <= (r.count - r.pos) / 4 else { throw .truncated }
        var map = [UInt32](repeating: 0, count: nAtoms)
        var wide: [UInt16] = []
        for i in 0..<nAtoms {
            let word = try r.u32()
            let len = Int(word & 0x7FFF_FFFF)
            if word >> 31 != 0 {
                guard len <= (r.count - r.pos) / 2 else { throw .truncated }
                let b = try r.take(len * 2)
                wide.removeAll(keepingCapacity: true)
                wide.reserveCapacity(len)
                for k in 0..<len { wide.append(UInt16(b[2 * k]) | UInt16(b[2 * k + 1]) << 8) }
                map[i] = wide.withUnsafeBufferPointer { table.internUTF16($0.baseAddress ?? UnsafePointer(bitPattern: 2)!, len, index: false) }
            } else {
                let b = try r.take(len)
                map[i] = table.internLatin1(b.baseAddress.map { $0.assumingMemoryBound(to: UInt8.self) } ?? UnsafePointer(bitPattern: 1)!, len, index: false)
            }
            try r.pad4()
        }
        @inline(__always) func atom(_ f: UInt32) throws(JustBytecodeError) -> JustAtom {
            if f & justAtomIntTag != 0 || f < predefined { return f }
            let row = Int(f - predefined)
            guard row < nAtoms else { throw .malformed("name \(row) of \(nAtoms)") }
            return map[row]
        }

        // Source text: one shared, refcounted copy; each function that had it holds a reference.
        var src: UnsafeMutablePointer<JustSource>? = nil
        if hd.flags & JustBCFlag.hasSource != 0 {
            let bytes = try r.take(Int(hd.sourceLength))
            try r.pad4()
            let url: JustAtom = fn.isEmpty || (fn.hasPrefix("<") && fn.hasSuffix(">")) ? JA.null : justAtom(h, fn)
            let s = justSourceCreate(UnsafeBufferPointer(start: bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: bytes.count), url: url)
            if url != JA.null, register { JustScriptSources.register(s, url: fn) }
            src = s
        }
        defer { if let s = src { justSourceRelease(s) } }   // the creator's reference

        var codes: [UnsafeMutablePointer<JustCode>] = []
        codes.reserveCapacity(Int(min(hd.codeCount, 1 << 20)))
        let root = h.pointee.realm.pointee.objectRoot
        for _ in 0..<hd.codeCount {
            let opCount = Int(try r.v()), argCount = Int32(bitPattern: try r.v()), varCount = Int32(bitPattern: try r.v())
            let stackSize = Int32(bitPattern: try r.v())
            let icCount = Int(try r.v())
            let flags = try r.v()
            let nameAtom = try atom(try r.v())
            let kf = try r.v(), length = try r.v()
            let infoName = try atom(try r.v()), infoFile = try atom(try r.v())
            let srcStart = try r.v(), srcEnd = try r.v()
            let childCount = Int(try r.v()), cvCount = Int(try r.v()), relocCount = Int(try r.v())
            let posCount = Int(try r.v()), constCount = Int(try r.v()), constRelocCount = Int(try r.v())
            let siteCount = Int(try r.v()), shapeCount = Int(try r.v())
            let handlerCount = Int(try r.v()), markCount = Int(try r.v())
            // Every element of every table takes at least one byte of what is left.
            let left = r.count - r.pos
            guard opCount > 0, opCount <= left, argCount >= 0, varCount >= 0, stackSize >= 0,
                  icCount <= opCount, childCount <= left, cvCount <= left, relocCount <= opCount, posCount <= left,
                  constCount <= left, constRelocCount <= constCount, siteCount <= left, shapeCount <= icCount,
                  handlerCount <= left, markCount <= left else { throw .malformed("function header") }

            // Words, then the atom words.
            let ops = UnsafeMutablePointer<Int32>.allocate(capacity: opCount)
            var keep = false
            defer { if !keep { ops.deallocate() } }
            for i in 0..<opCount { ops[i] = try r.sv() }
            // The back-edge scan (justRegisterBackEdges) decodes from word 0 until a word that is no op: every
            // instruction it will look at must lie inside the code.
            var pc = 0
            while pc < opCount, let op = JOp(rawValue: UInt8(truncatingIfNeeded: ops[pc])) {
                pc += 1 + justOperandCount(op)
                guard pc <= opCount else { throw .malformed("instruction stream") }
            }
            var word = 0
            for _ in 0..<relocCount {
                word += Int(try r.v())
                let shift = try r.v(), row = Int(try r.v())
                guard word < opCount, shift < 32, row < nAtoms else { throw .malformed("relocation") }
                let delta = (map[row] &- (predefined &+ UInt32(row))) << shift
                ops[word] = Int32(bitPattern: UInt32(bitPattern: ops[word]) &+ delta)
            }

            var children: [UnsafeMutablePointer<JustCode>] = []
            children.reserveCapacity(childCount)
            for _ in 0..<childCount {
                let i = Int(try r.v())
                guard i < codes.count else { throw .malformed("child index") }
                children.append(codes[i])
            }
            var cvs: [JustClosureVar] = []
            cvs.reserveCapacity(cvCount)
            for _ in 0..<cvCount {
                let f = try r.v(), index = try r.sv()
                cvs.append(JustClosureVar(isLocal: f & 1 != 0, isArg: f & 2 != 0, index: index))
            }
            var positions: UnsafeMutablePointer<JustPosEntry>? = nil
            defer { if !keep { positions?.deallocate() } }
            if posCount > 0 {
                let pp = UnsafeMutablePointer<JustPosEntry>.allocate(capacity: posCount)
                positions = pp
                var po: UInt32 = 0, pf: UInt32 = 0
                for i in 0..<posCount {
                    po = po &+ UInt32(bitPattern: try r.sv()); pf = pf &+ UInt32(bitPattern: try r.sv())
                    (pp + i).initialize(to: JustPosEntry(op: po, offset: pf))
                }
            }
            var consts: [UInt64] = []
            consts.reserveCapacity(constCount)
            for _ in 0..<constCount {
                let lo = try r.v(), hi = try r.v()
                let v = UInt64(lo) | UInt64(hi) << 32
                guard !JustValue(bits: v).isCell else { throw .malformed("heap constant") }
                consts.append(v)
            }
            for _ in 0..<constRelocCount {
                let index = Int(try r.v()), shift = try r.v(), row = Int(try r.v())
                guard index < constCount, shift < 32, row < nAtoms else { throw .malformed("constant relocation") }
                let low = UInt32(truncatingIfNeeded: consts[index]) &+ ((map[row] &- (predefined &+ UInt32(row))) << shift)
                consts[index] = (consts[index] & 0xFFFF_FFFF_0000_0000) | UInt64(low)
            }
            var sites: [[JustTemplateElement]] = []
            for _ in 0..<siteCount {
                let n = try r.vcount()
                var els: [JustTemplateElement] = []
                els.reserveCapacity(n)
                for _ in 0..<n { els.append(JustTemplateElement(cooked: try atom(try r.v()), raw: try atom(try r.v()))) }
                sites.append(els)
            }
            var shapes: [(Int, UnsafeMutablePointer<JustShape>)] = []
            for _ in 0..<shapeCount {
                let k = Int(try r.v()), n = try r.vcount()
                guard k < icCount else { throw .malformed("template inline cache") }
                var sh = root
                for _ in 0..<n { sh = justShapeChild(h, sh, try atom(try r.v())) }
                shapes.append((k, sh))
            }
            var bindings: JustScriptBindings? = nil
            if flags & JustBCCodeFlag.hasBindings != 0 {
                let nl = try r.vcount(), nf = try r.vcount(), nv = try r.vcount()
                var b = JustScriptBindings()
                b.lexicals.reserveCapacity(nl); b.functions.reserveCapacity(nf); b.vars.reserveCapacity(nv)
                for _ in 0..<nl { b.lexicals.append(.init(name: try atom(try r.v()), writable: try r.v() != 0)) }
                for _ in 0..<nf { b.functions.append(try atom(try r.v())) }
                for _ in 0..<nv { b.vars.append(try atom(try r.v())) }
                bindings = b
            }
            var handlers: [JustHandler] = [], marks: [JustBorrowMark] = []
            if flags & JustBCCodeFlag.hasEH != 0 {
                handlers.reserveCapacity(handlerCount); marks.reserveCapacity(markCount)
                for _ in 0..<handlerCount {
                    let s = try r.sv(), e = try r.sv(), t = try r.sv(), d = try r.sv(), k = try r.sv(), sl = try r.sv()
                    guard s >= 0, e >= s, Int(e) <= opCount, t >= 0, Int(t) < opCount, d >= 0 else { throw .malformed("try region") }
                    handlers.append(JustHandler(start: s, end: e, target: t, depth: d, kind: k, slot: sl))
                }
                var lw: Int32 = 0
                for _ in 0..<markCount { lw = lw &+ (try r.sv()); marks.append(JustBorrowMark(word: lw, mask: try r.v())) }
            }

            // Everything read: build the record (nothing below throws).
            keep = true
            let code = UnsafeMutablePointer<JustCode>.allocate(capacity: 1)
            let icPtr = UnsafeMutablePointer<JustIC>.allocate(capacity: max(icCount, 1))
            icPtr.initialize(repeating: JustIC(), count: max(icCount, 1))
            for (k, sh) in shapes { icPtr[k].shape = sh }
            let chPtr = UnsafeMutablePointer<UnsafeMutablePointer<JustCode>?>.allocate(capacity: max(childCount, 1))
            chPtr.initialize(repeating: nil, count: max(childCount, 1))
            for (i, c) in children.enumerated() { chPtr[i] = c }
            let cvPtr = UnsafeMutablePointer<JustClosureVar>.allocate(capacity: max(cvCount, 1))
            for (i, cv) in cvs.enumerated() { (cvPtr + i).initialize(to: cv) }
            code.initialize(to: JustCode(ops: ops, opCount: Int32(opCount), argCount: argCount, varCount: varCount,
                                         stackSize: stackSize, ics: icPtr, icCount: Int32(icCount),
                                         isStrict: flags & JustBCCodeFlag.isStrict != 0,
                                         hasPrototype: flags & JustBCCodeFlag.hasPrototype != 0,
                                         children: chPtr, childCount: Int32(childCount),
                                         closureVars: cvPtr, closureVarCount: Int32(cvCount), nameAtom: nameAtom))
            var info = JustFunctionInfo()
            info.kind = UInt8(truncatingIfNeeded: kf); info.flags = UInt16(truncatingIfNeeded: kf >> 8)
            info.length = UInt16(truncatingIfNeeded: length)
            info.nameAtom = infoName; info.fileAtom = infoFile
            info.srcStart = srcStart; info.srcEnd = srcEnd
            if flags & JustBCCodeFlag.hasSource != 0, let s = src { info.source = justSourceRetain(s) }
            if let pp = positions { info.positions = pp; info.posCount = Int32(posCount) }
            if constCount > 0 {
                let kp = UnsafeMutablePointer<JustValue>.allocate(capacity: constCount)   // immortal, as a compile's
                for (i, v) in consts.enumerated() { (kp + i).initialize(to: JustValue(bits: v)) }
                info.consts = kp; info.constCount = Int32(constCount)
            }
            if !sites.isEmpty {
                let sp = UnsafeMutablePointer<JustTemplateSite>.allocate(capacity: sites.count)
                for (i, els) in sites.enumerated() {
                    let ep = UnsafeMutablePointer<JustTemplateElement>.allocate(capacity: max(els.count, 1))
                    for (j, e) in els.enumerated() { (ep + j).initialize(to: e) }
                    (sp + i).initialize(to: JustTemplateSite(elements: UnsafePointer(ep), count: els.count))
                }
                info.templateSites = sp; info.templateSiteCount = sites.count
            }
            code.pointee.info = info
            if let b = bindings {
                // Not `install(on:)`: a record with no names is still a record (the compare with a direct compile).
                let bp = UnsafeMutablePointer<JustScriptBindings>.allocate(capacity: 1)
                bp.initialize(to: b)
                code.pointee.info.scriptBindings = bp
            }
            if flags & JustBCCodeFlag.hasEH != 0 { code.pointee.eh = justMakeEH(handlers, marks) }
            h.pointee.allCodes.append(code)
            justRegisterBackEdges(h, code)
            codes.append(code)
        }
        let entry = codes[codes.count - 1]
        guard hd.flags & JustBCFlag.isModule != 0 else { return (entry, nil) }

        // The module record (BytecodeWrite.swift `addModule`), every index checked against its table.
        var m = JustModuleCode(code: entry)
        func index(_ v: UInt32, _ n: Int, _ what: String) throws(JustBytecodeError) -> Int32 {
            guard Int(v) < n else { throw .malformed(what) }
            return Int32(v)
        }
        m.hasTopLevelAwait = try r.v() != 0
        for _ in 0..<(try r.vcount()) {
            m.requests.append(try atom(try r.v()))
            var attrs: [(key: JustAtom, value: JustAtom)] = []
            for _ in 0..<(try r.vcount()) { attrs.append((key: try atom(try r.v()), value: try atom(try r.v()))) }
            m.requestAttributes.append(attrs)
        }
        let nq = m.requests.count
        for _ in 0..<(try r.vcount()) {
            let name = try atom(try r.v()), raw = try r.v(), child = try r.v()
            guard raw < 256, let kind = JustModuleCellKind(rawValue: UInt8(raw)), Int(child) <= Int(entry.pointee.childCount),
                  kind != .function || child > 0 else { throw .malformed("module cell") }
            m.cells.append(JustModuleCell(name: name, kind: kind, child: Int32(child) - 1))
        }
        let nc = m.cells.count
        guard nc == Int(entry.pointee.closureVarCount) else { throw .malformed("module cell count") }
        for _ in 0..<(try r.vcount()) {
            let q = try index(try r.v(), nq, "import request"), im = try atom(try r.v()), lo = try atom(try r.v())
            m.imports.append(JustModuleImport(request: q, importName: im, localName: lo, cell: try index(try r.v(), nc, "import cell")))
        }
        func exports() throws(JustBytecodeError) -> [JustModuleExport] {
            var out: [JustModuleExport] = []
            for _ in 0..<(try r.vcount()) {
                let ex = try atom(try r.v()), lo = try atom(try r.v())
                let cell = try index(try r.v(), nc + 1, "export cell") - 1, q = try index(try r.v(), nq + 1, "export request") - 1
                out.append(JustModuleExport(exportName: ex, localName: lo, cell: cell, request: q, importName: try atom(try r.v())))
            }
            return out
        }
        m.localExports = try exports()
        guard m.localExports.allSatisfy({ $0.cell >= 0 }) else { throw .malformed("local export") }
        m.indirectExports = try exports()
        guard m.indirectExports.allSatisfy({ $0.request >= 0 }) else { throw .malformed("indirect export") }
        for _ in 0..<(try r.vcount()) { m.starExports.append(try index(try r.v(), nq, "star export")) }
        return (entry, m)
    }
}
