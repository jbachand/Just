// AtomSink.swift — PARSE-00: compile-time interning for the lexer and parser (D32).
//
// `JustAtomSink` (Runtime/Atoms.swift, the frozen core contract) interns a name into the heap's atom table. In front
// of it every compile has a `JustParserAtoms`: a per-compile identifier cache keyed by the name's bytes IN THE
// SOURCE (open addressing, raw memory, no copy of the name), so the sink is called once per distinct name per
// compile — the lexer's per-identifier cost is a hash over the bytes + one probe + a memcmp. It also holds the
// atoms of every keyword spelling (a keyword token carries its atom: `o.class`, `{if: 1}`, sloppy `let`) and the
// contextual words the parser tests (`async`, `of`, `get`, …), interned once per compile.
// CORE-02 may later make these predefined `JA` atoms; the field names here are the parser's API either way.

import Foundation

nonisolated final class JustParserAtoms {
    let sink: JustAtomSink
    /// Atoms of the keyword tokens, indexed by `t - JT.firstKeyword`.
    let keywordAtoms: UnsafeMutablePointer<JustAtom>

    // Contextual words (identifiers with meaning in some positions).
    let async_, of, from, get, set, as_, target, meta, constructor, prototype, arguments, eval, accessor, source,
        defer_, using, let_, static_, yield_, await_, name, length: JustAtom

    // The identifier cache: entries of 4 x UInt32 (hash, atom, offset, length).
    private var table: UnsafeMutablePointer<UInt32>
    private var mask: Int
    private var used = 0
    /// Names interned through the sink (cache misses) and lookups (stats).
    private(set) var misses = 0

    init(sink: JustAtomSink) {
        self.sink = sink
        keywordAtoms = .allocate(capacity: JT.lastKeyword - JT.firstKeyword + 1)
        for t in JT.firstKeyword...JT.lastKeyword { keywordAtoms[t - JT.firstKeyword] = JustParserAtoms.intern(sink, JT.spelling(t)) }
        func a(_ s: String) -> JustAtom { JustParserAtoms.intern(sink, s) }
        async_ = a("async"); of = a("of"); from = a("from"); get = a("get"); set = a("set"); as_ = a("as")
        target = a("target"); meta = a("meta"); constructor = a("constructor"); prototype = a("prototype")
        arguments = a("arguments"); eval = a("eval"); accessor = a("accessor"); source = a("source"); defer_ = a("defer")
        using = a("using"); let_ = a("let"); static_ = a("static"); yield_ = a("yield"); await_ = a("await")
        name = a("name"); length = a("length")
        mask = 1023
        table = .allocate(capacity: (mask + 1) * 4)
        table.initialize(repeating: 0, count: (mask + 1) * 4)
    }
    deinit { keywordAtoms.deallocate(); table.deallocate() }

    static func intern(_ sink: JustAtomSink, _ s: String) -> JustAtom {
        var s = s
        return s.withUTF8 { sink.intern($0) }
    }
    /// Intern a Swift string (cold: parser setup, synthesized names such as "get x").
    func intern(_ s: String) -> JustAtom { JustParserAtoms.intern(sink, s) }
    /// Intern decoded bytes that are not in the source (escaped identifiers): straight to the sink, uncached.
    func intern(bytes: UnsafeBufferPointer<UInt8>) -> JustAtom { misses += 1; return sink.intern(bytes) }

    @inline(__always) func keyword(_ t: Int) -> JustAtom { keywordAtoms[t - JT.firstKeyword] }

    /// The text the cache's offsets point into. A lexer over a DIFFERENT text (the Function constructor parses two
    /// assembled texts with one compile's atoms; tests reuse one instance) empties the cache first: stale offsets
    /// read past the new text's end (ASan heap-buffer-overflow in `atom`'s memcmp).
    private var boundSrc: UnsafePointer<UInt8>? = nil
    private var boundCount = 0
    func bindSource(_ p: UnsafePointer<UInt8>, _ n: Int) {
        if p == boundSrc && n == boundCount { return }
        if boundSrc != nil && used > 0 { table.update(repeating: 0, count: (mask + 1) * 4); used = 0 }
        boundSrc = p; boundCount = n
    }

    /// The identifier hash the lexer computes while scanning (`h = (h ^ c) * 0x01000193`, FNV-1a), finished.
    @inline(__always) static func hashStep(_ h: UInt32, _ c: UInt8) -> UInt32 { (h ^ UInt32(c)) &* 0x0100_0193 }
    static let hashSeed: UInt32 = 0x811C_9DC5

    /// The atom of the source bytes `src[off ..< off+len]` whose FNV-1a hash is `h`.
    @inline(__always)
    func atom(_ src: UnsafePointer<UInt8>, _ off: Int, _ len: Int, hash h: UInt32) -> JustAtom {
        var slot = Int(h) & mask
        while true {
            let e = table + slot &* 4
            let eh = e[0], ea = e[1]
            if ea == 0 { break }
            if eh == h && Int(e[3]) == len && memcmp(src + Int(e[2]), src + off, len) == 0 { return ea }
            slot = (slot &+ 1) & mask
        }
        return insert(src, off, len, h, slot)
    }

    @inline(never)
    private func insert(_ src: UnsafePointer<UInt8>, _ off: Int, _ len: Int, _ h: UInt32, _ slot: Int) -> JustAtom {
        misses += 1
        let a = sink.intern(UnsafeBufferPointer(start: src + off, count: len))
        // Atom 0 (JA.null) is never a name; guard so an empty slot stays distinguishable.
        if a == 0 { return a }
        let e = table + slot * 4
        e[0] = h; e[1] = a; e[2] = UInt32(off); e[3] = UInt32(len)
        used += 1
        if used * 2 > mask { grow() }
        return a
    }

    private func grow() {
        let old = table, oldN = mask + 1
        mask = mask * 2 + 1
        table = .allocate(capacity: (mask + 1) * 4)
        table.initialize(repeating: 0, count: (mask + 1) * 4)
        for i in 0..<oldN where old[i * 4 + 1] != 0 {
            var slot = Int(old[i * 4]) & mask
            while table[slot * 4 + 1] != 0 { slot = (slot + 1) & mask }
            for k in 0..<4 { table[slot * 4 + k] = old[i * 4 + k] }
        }
        old.deallocate()
    }
}
