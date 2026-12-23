// BytecodeWrite.swift — AOT: `JustCode` tree -> bytecode file (docs/JUST_BYTECODE.md).
//
// Finding the atoms. Explicit fields (function names, template strings, script declarations, object-literal
// template shapes) are atoms by their type. The instruction words and the eval-environment constants are not typed:
// an atom can be a whole operand or packed with flag bits (`atom << 2 | sub`), and which operand of which op holds
// one is spread over the emitter, the fusion pass and every sub-op family. Instead of a hand-kept operand table that
// a new fused op could silently fall out of, the compiler is run twice on heaps whose dynamic atom ids differ by a
// known constant (`pad` dead ids ahead of the first dynamic one): a word that differs between the two compiles holds
// an atom, the size of the difference gives the bit position, and any other difference is refused. The file is then
// loaded into a third heap and compared with a direct compile there (BytecodeCompile.swift), which proves the
// relocations for this very file.
//
// In the file, a dynamic atom is `predefinedAtomCount + n` (n = its row in the names section, first-use order);
// predefined atoms and integer atoms (bit 31) are themselves. The words are stored already rewritten to those ids,
// so the same source always produces the same bytes.

import Foundation

/// One code's record, in the order the loader reads it. Every number is LEB128 (`v`), signed ones zigzag (`sv`):
///
///     v    opCount, argCount, varCount, stackSize, icCount, flags (JustBCCodeFlag), nameAtom
///     v    kind | fnFlags << 8, length, info.nameAtom, info.fileAtom, srcStart, srcEnd
///     v    childCount, closureVarCount, relocCount, posCount, constCount, constRelocCount,
///          templateSiteCount, shapeCount, handlerCount, markCount
///     sv   ops[opCount]
///     relocs x relocCount:       v word (difference from the previous relocation's word), v shift, v name row
///     v    children[childCount]  code indices (always lower than this code's)
///     closure vars x count:      v isLocal | isArg << 1, sv index
///     positions x posCount:      sv op, sv offset, each the difference from the entry before
///     consts x constCount:       v low word, v high word (non-cell values)
///     const relocs:              v index, v shift, v name row
///     template sites:            v n, then n x (v cooked atom, v raw atom)
///     shapes x shapeCount:       v ic index, v n, n x v atom  (object-literal templates: the shape an IC is born with)
///     bindings (flag):           v lexicals, functions, vars; lexicals x (atom, writable); function atoms; var atoms
///     eh (flag):                 handlers x 6 sv (start end target depth kind slot); marks x (sv word difference, v mask)
nonisolated final class JustBCImageBuilder {
    let hA: JustHeapPtr
    let table: JustAtomTable
    let predefined: UInt32
    let atomLimit: UInt32          // atom ids of the first compile are below this
    let fieldMask: UInt32          // low bits wide enough for any of them
    let pad: UInt32
    let includeSource: Bool

    /// compile atom -> row in the names section
    private var rows: [UInt32: UInt32] = [:]
    private(set) var names: [UInt32] = []
    private var codeIndex: [UnsafeMutablePointer<JustCode>: UInt32] = [:]
    private var records = JustBCWriter()
    private(set) var codeCount: UInt32 = 0
    private(set) var source: UnsafeMutablePointer<JustSource>? = nil

    init(heap: JustHeapPtr, pad: UInt32, includeSource: Bool) {
        hA = heap
        table = justAtomTable(heap)
        predefined = UInt32(justPredefinedAtomCount)
        atomLimit = UInt32(table.count)
        var bits: UInt32 = 1
        while bits < 31, (UInt32(1) << bits) < atomLimit &+ pad &+ 1 { bits += 1 }   // the second compile's ids fit too
        fieldMask = (UInt32(1) << bits) - 1
        self.pad = pad
        self.includeSource = includeSource
    }

    // MARK: Atoms

    private func isStringAtom(_ a: UInt32) -> Bool {
        guard let e = table.entry(a) else { return false }
        return e.pointee.kind == 0
    }

    /// The file's id for an atom held in a typed field.
    private func ref(_ a: JustAtom, _ what: String) throws(JustBytecodeError) -> UInt32 {
        if a & justAtomIntTag != 0 || a < predefined { return a }
        guard isStringAtom(a) else { throw .unsupported("\(what): a symbol or private-name atom in compiled code") }
        return predefined + row(a)
    }
    private func row(_ a: UInt32) -> UInt32 {
        if let r = rows[a] { return r }
        let r = UInt32(names.count)
        rows[a] = r
        names.append(a)
        return r
    }

    /// One 32-bit word of the two compiles: the word to store, and its relocation when it holds a dynamic atom.
    private func relocate(_ a: UInt32, _ b: UInt32, _ what: @autoclosure () -> String) throws(JustBytecodeError) -> (word: UInt32, shift: UInt32, row: UInt32)? {
        if a == b { return nil }
        let d = b &- a
        guard d % pad == 0, (d / pad).nonzeroBitCount == 1 else {
            throw .notRelocatable("\(what()): words \(a) / \(b) differ by something that is not one atom")
        }
        let s = UInt32((d / pad).trailingZeroBitCount)
        let atom = (a >> s) & fieldMask
        guard atom >= predefined, atom < atomLimit, isStringAtom(atom), (b >> s) & fieldMask == atom &+ pad else {
            throw .notRelocatable("\(what()): no string atom at bit \(s) of \(a) / \(b)")
        }
        let r = row(atom)
        return (a &+ (((predefined &+ r) &- atom) << s), s, r)
    }

    // MARK: Codes

    /// Adds `a` (and, first, every function inside it) to the image; `b` is the same function of the second compile.
    @discardableResult
    func add(_ a: UnsafeMutablePointer<JustCode>, _ b: UnsafeMutablePointer<JustCode>) throws(JustBytecodeError) -> UInt32 {
        if let i = codeIndex[a] { return i }
        let ca = a.pointee, cb = b.pointee
        guard ca.opCount == cb.opCount, ca.childCount == cb.childCount, ca.icCount == cb.icCount,
              ca.info.constCount == cb.info.constCount, ca.varCount == cb.varCount, ca.argCount == cb.argCount else {
            throw .notRelocatable("the two compiles of one function differ in size")
        }
        var children: [UInt32] = []
        children.reserveCapacity(Int(ca.childCount))
        for i in 0..<Int(ca.childCount) {
            guard let x = ca.children[i], let y = cb.children[i] else { throw .unsupported("a function with a missing child") }
            children.append(try add(x, y))
        }
        let info = ca.info
        guard info.lazy == nil else { throw .unsupported("a lazily compiled function (compile eagerly)") }
        let fname = info.nameAtom != JA.null ? table.name(info.nameAtom) ?? "?" : "<anonymous>"

        // The words.
        let n = Int(ca.opCount)
        var words = [UInt32](repeating: 0, count: n)
        var relocs: [(UInt32, UInt32, UInt32)] = []
        for i in 0..<n {
            let x = UInt32(bitPattern: ca.ops[i]), y = UInt32(bitPattern: cb.ops[i])
            if let r = try relocate(x, y, "function \(fname), word \(i)") {
                words[i] = r.word
                relocs.append((UInt32(i), r.shift, r.row))
            } else {
                words[i] = x
            }
        }

        noteISA(ca.ops, n)

        // Constants: plain values only (today: the eval-environment record, ints that may be atoms).
        let nc = Int(info.constCount)
        var consts = [UInt64](repeating: 0, count: nc)
        var constRelocs: [(UInt32, UInt32, UInt32)] = []
        if nc > 0 {
            guard let ka = info.consts, let kb = cb.info.consts else { throw .unsupported("a constant block without storage") }
            for i in 0..<nc {
                let x = ka[i].bits, y = kb[i].bits
                guard !ka[i].isCell else { throw .unsupported("a heap constant in function \(fname)") }
                guard x >> 32 == y >> 32 else { throw .notRelocatable("function \(fname), constant \(i)") }
                if let r = try relocate(UInt32(truncatingIfNeeded: x), UInt32(truncatingIfNeeded: y), "function \(fname), constant \(i)") {
                    consts[i] = (x & 0xFFFF_FFFF_0000_0000) | UInt64(r.word)
                    constRelocs.append((UInt32(i), r.shift, r.row))
                } else {
                    consts[i] = x
                }
            }
        }

        // Inline caches are empty after a compile, except the shape an object-literal template is born with.
        var shapes: [(UInt32, [UInt32])] = []
        let root = hA.pointee.realm.pointee.objectRoot
        for k in 0..<Int(ca.icCount) {
            let ic = ca.ics[k]
            guard ic.holder == nil, ic.holderShape == nil, ic.newShape == nil, ic.poly == nil else {
                throw .unsupported("a filled inline cache in freshly compiled code")
            }
            guard let sh = ic.shape else { continue }
            var atoms: [UInt32] = []
            var walk = root
            for j in 0..<Int(sh.pointee.count) {
                let at = sh.pointee.atoms.unsafelyUnwrapped[j]
                walk = justShapeChild(hA, walk, at)
                atoms.append(try ref(at, "object template"))
            }
            guard walk == sh else { throw .unsupported("an inline-cache shape that is not an object-literal template") }
            shapes.append((UInt32(k), atoms))
        }

        var flags: UInt32 = 0
        if ca.isStrict { flags |= JustBCCodeFlag.isStrict }
        if ca.hasPrototype { flags |= JustBCCodeFlag.hasPrototype }
        if let s = info.source {
            if let known = source, known != s { throw .unsupported("functions of more than one source text") }
            source = s
            if includeSource { flags |= JustBCCodeFlag.hasSource }
        }
        if info.scriptBindings != nil { flags |= JustBCCodeFlag.hasBindings }
        if ca.eh != nil { flags |= JustBCCodeFlag.hasEH }

        var w = JustBCWriter(capacity: 64 + n * 2)
        w.v(UInt32(ca.opCount)); w.v(UInt32(ca.argCount)); w.v(UInt32(ca.varCount)); w.v(UInt32(ca.stackSize)); w.v(UInt32(ca.icCount))
        w.v(flags); w.v(try ref(ca.nameAtom, "function name"))
        w.v(UInt32(info.kind) | UInt32(info.flags) << 8); w.v(UInt32(info.length))
        w.v(try ref(info.nameAtom, "function name")); w.v(try ref(info.fileAtom, "file name"))
        w.v(info.srcStart); w.v(info.srcEnd)
        let handlers = ca.eh.map { Int($0.pointee.handlerCount) } ?? 0, marks = ca.eh.map { Int($0.pointee.markCount) } ?? 0
        w.v(UInt32(ca.childCount)); w.v(UInt32(ca.closureVarCount)); w.v(UInt32(relocs.count)); w.v(UInt32(info.posCount))
        w.v(UInt32(info.constCount)); w.v(UInt32(constRelocs.count)); w.v(UInt32(info.templateSiteCount))
        w.v(UInt32(shapes.count)); w.v(UInt32(handlers)); w.v(UInt32(marks))

        for x in words { w.sv(Int32(bitPattern: x)) }
        var last: UInt32 = 0
        for (word, shift, r) in relocs { w.v(word &- last); w.v(shift); w.v(r); last = word }
        for c in children { w.v(c) }
        for i in 0..<Int(ca.closureVarCount) {
            let cv = ca.closureVars[i]
            w.v((cv.isLocal ? 1 : 0) | (cv.isArg ? 2 : 0)); w.sv(cv.index)
        }
        if info.posCount > 0, let p = info.positions {
            // Each entry as the difference from the one before (the table is sorted by word, section by section).
            var po: UInt32 = 0, pf: UInt32 = 0
            for i in 0..<Int(info.posCount) {
                w.sv(Int32(bitPattern: p[i].op &- po)); w.sv(Int32(bitPattern: p[i].offset &- pf))
                po = p[i].op; pf = p[i].offset
            }
        }
        for x in consts { w.v(UInt32(truncatingIfNeeded: x)); w.v(UInt32(truncatingIfNeeded: x >> 32)) }
        for (index, shift, r) in constRelocs { w.v(index); w.v(shift); w.v(r) }
        if info.templateSiteCount > 0, let sites = info.templateSites {
            for i in 0..<info.templateSiteCount {
                let site = sites[i]
                w.v(UInt32(site.count))
                for j in 0..<site.count {
                    w.v(try ref(site.elements[j].cooked, "template string")); w.v(try ref(site.elements[j].raw, "template string"))
                }
            }
        }
        for (k, atoms) in shapes {
            w.v(k); w.v(UInt32(atoms.count))
            for at in atoms { w.v(at) }
        }
        if let bp = info.scriptBindings {
            let bd = bp.pointee
            w.v(UInt32(bd.lexicals.count)); w.v(UInt32(bd.functions.count)); w.v(UInt32(bd.vars.count))
            for l in bd.lexicals { w.v(try ref(l.name, "script declaration")); w.v(l.writable ? 1 : 0) }
            for f in bd.functions { w.v(try ref(f, "script declaration")) }
            for v in bd.vars { w.v(try ref(v, "script declaration")) }
        }
        if let eh = ca.eh {
            for i in 0..<handlers {
                let x = eh.pointee.handlers[i]
                w.sv(x.start); w.sv(x.end); w.sv(x.target); w.sv(x.depth); w.sv(x.kind); w.sv(x.slot)
            }
            var lw: Int32 = 0
            for i in 0..<marks { let m = eh.pointee.marks[i]; w.sv(m.word &- lw); w.v(m.mask); lw = m.word }
        }
        records.raw(w.bytes)
        let index = codeCount
        codeIndex[a] = index
        codeCount += 1
        return index
    }

    // MARK: The module record

    /// The compiler's `JustModuleCode` minus its entry code, after the last function. Every number is LEB128:
    ///
    ///     v    hasTopLevelAwait
    ///     v    requests;  each: v specifier, v attribute count, n x (v key, v value)
    ///     v    cells;     each: v name, v kind, v child + 1
    ///     v    imports;   each: v request, v importName, v localName, v cell
    ///     v    local exports, then v indirect exports; each: v exportName, v localName, v cell + 1, v request + 1, v importName
    ///     v    star exports; each: v request
    ///
    /// `JustModuleCell.binding` is the compiler's own index (nothing reads it after the compile): not stored.
    func addModule(_ m: JustModuleCode) throws(JustBytecodeError) {
        isModule = true
        var w = JustBCWriter()
        w.v(m.hasTopLevelAwait ? 1 : 0)
        w.v(UInt32(m.requests.count))
        for (i, q) in m.requests.enumerated() {
            w.v(try ref(q, "module specifier"))
            let attrs = i < m.requestAttributes.count ? m.requestAttributes[i] : []
            w.v(UInt32(attrs.count))
            for a in attrs { w.v(try ref(a.key, "import attribute")); w.v(try ref(a.value, "import attribute")) }
        }
        w.v(UInt32(m.cells.count))
        for c in m.cells { w.v(try ref(c.name, "module binding")); w.v(UInt32(c.kind.rawValue)); w.v(UInt32(c.child + 1)) }
        w.v(UInt32(m.imports.count))
        for i in m.imports {
            w.v(UInt32(i.request)); w.v(try ref(i.importName, "import name")); w.v(try ref(i.localName, "import name")); w.v(UInt32(i.cell))
        }
        for list in [m.localExports, m.indirectExports] {
            w.v(UInt32(list.count))
            for e in list {
                w.v(try ref(e.exportName, "export name")); w.v(try ref(e.localName, "export name"))
                w.v(UInt32(e.cell + 1)); w.v(UInt32(e.request + 1)); w.v(try ref(e.importName, "export name"))
            }
        }
        w.v(UInt32(m.starExports.count))
        for s in m.starExports { w.v(UInt32(s)) }
        records.raw(w.bytes)
    }
    private var isModule = false

    // MARK: Instruction set

    /// The newest ISA minor any op or sub-op written so far arrived in, and the ops that need it.
    private(set) var isaMinor: UInt16 = 0
    private(set) var isaNewest: [String] = []

    /// Walks one function's words (the framing `justOperandCount` gives) and raises `isaMinor` to what they use.
    private func noteISA(_ ops: UnsafeMutablePointer<Int32>, _ n: Int) {
        var pc = 0
        while pc < n {
            guard let op = JOp(rawValue: UInt8(truncatingIfNeeded: ops[pc])) else { return }
            var m = UInt16(justISAOpMinor[Int(op.rawValue)])
            var what = "\(op)"
            let family: Int? = op == .pattern ? 0 : op == .classOp ? 1 : op == .asyncOp ? 2 : op == .evalOp ? 3 : nil
            if let f = family, pc + 1 < n {
                let sub = Int(ops[pc + 1]), table = justISASubOpMinor[f]
                if sub >= 0, sub < table.count, UInt16(table[sub]) > m { m = UInt16(table[sub]); what += " \(sub)" }
            }
            if m > isaMinor { isaMinor = m; isaNewest = [] }
            if m == isaMinor, m > 0, isaNewest.count < 8, !isaNewest.contains(what) { isaNewest.append(what) }
            pc += 1 + justOperandCount(op)
        }
    }

    /// The minor whose predefined atom table this build's ids need (the writer's ids are all of this build's table).
    var atomISAMinor: UInt16 {
        let n = UInt32(justPredefinedAtomCount)
        return UInt16(justISAAtomCountAtMinor.firstIndex { $0 >= n } ?? justISAAtomCountAtMinor.count - 1)
    }

    // MARK: The file

    /// The finished file. Call after `add(entry, entryOfSecondCompile)`: the entry is the last code.
    func finish(filename: String, strict: Bool, sourceBytes: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var w = JustBCWriter(capacity: justBCHeaderSize + records.bytes.count + (includeSource ? sourceBytes.count : 0) + names.count * 16)
        var hd = JustBCHeader()
        hd.flags = (strict ? JustBCFlag.strict : 0) | (includeSource ? JustBCFlag.hasSource : 0) | (isModule ? JustBCFlag.isModule : 0)
        hd.isaMajor = justISAMajor
        hd.isaMinor = max(isaMinor, atomISAMinor)
        hd.passes = justBCPassBits(hA.pointee.lowerFlags)
        hd.predefinedAtoms = predefined
        hd.sourceHash = justBCSourceHash(sourceBytes)
        hd.sourceLength = UInt32(sourceBytes.count)
        hd.codeCount = codeCount
        hd.atomCount = UInt32(names.count)
        hd.write(to: &w)

        let fn = Array(filename.utf8)
        w.u32(UInt32(fn.count)); w.raw(fn); w.pad4()

        // Names: u32 length | wide << 31, then the units (Latin-1 bytes or UTF-16LE), padded.
        for a in names {
            let e = table.entry(a).unsafelyUnwrapped.pointee
            let len = Int(e.len), wide = e.flags & JustAtomFlags.wide != 0
            w.u32(UInt32(len) | (wide ? 1 << 31 : 0))
            if len > 0, let c = e.chars {
                if wide {
                    let u = c.assumingMemoryBound(to: UInt16.self)
                    for i in 0..<len { w.bytes.append(UInt8(truncatingIfNeeded: u[i])); w.bytes.append(UInt8(truncatingIfNeeded: u[i] >> 8)) }
                } else {
                    w.raw(UnsafeRawBufferPointer(start: c, count: len))
                }
            }
            w.pad4()
        }
        if includeSource { w.raw(UnsafeRawBufferPointer(sourceBytes)); w.pad4() }
        w.raw(records.bytes)

        w.patchU32(at: 52, UInt32(w.bytes.count))
        let sum = w.bytes.withUnsafeBytes { justBCChecksum(UnsafeRawBufferPointer(rebasing: $0[justBCHeaderSize...])) }
        w.patchU64(at: 56, sum)
        return w.bytes
    }
}
