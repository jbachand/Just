// LexerPunct.swift — PARSE-01: multi-character punctuators, longest match (JeffJSTokenizer.nextToken's operator
// cases). Every operator's first byte has its own dispatch code, so `next()` reaches the right function with its
// one jump-table branch (a second switch here cost a second mispredicted indirect branch per operator).
// `( ) [ ] ; , : ~ {` are finished inline in `next()`; `. ... / /= }` are there too.

nonisolated extension JustLexer {

    /// The bytes after `p` (0 past the end).
    @inline(__always) func after(_ p: Int) -> (UInt8, UInt8) {
        let s = src, n = count
        return (p + 1 < n ? s[p + 1] : 0, p + 2 < n ? s[p + 2] : 0)
    }

    @inline(__always) func opQuestion(_ p: Int) {          // ? ?. ?? ??=
        let (c1, c2) = after(p)
        if c1 == 0x3F { c2 == 0x3D ? punct(p, 3, JT.nullishAssign) : punct(p, 2, JT.nullish) }
        else if c1 == 0x2E && !(c2 >= 0x30 && c2 <= 0x39) { punct(p, 2, JT.optionalChain) }
        else { punct(p, 1, JT.question) }
    }
    @inline(__always) func opAssign(_ p: Int) {            // = == === =>
        let (c1, c2) = after(p)
        if c1 == 0x3D { c2 == 0x3D ? punct(p, 3, JT.strictEq) : punct(p, 2, JT.eq) }
        else if c1 == 0x3E { punct(p, 2, JT.arrow) }
        else { punct(p, 1, JT.assign) }
    }
    @inline(__always) func opBang(_ p: Int) {              // ! != !==
        let (c1, c2) = after(p)
        if c1 == 0x3D { c2 == 0x3D ? punct(p, 3, JT.strictNeq) : punct(p, 2, JT.neq) }
        else { punct(p, 1, JT.bang) }
    }
    @inline(__always) func opLess(_ p: Int) {              // < <= << <<=
        let (c1, c2) = after(p)
        if c1 == 0x3C { c2 == 0x3D ? punct(p, 3, JT.shlAssign) : punct(p, 2, JT.shl) }
        else if c1 == 0x3D { punct(p, 2, JT.le) }
        else { punct(p, 1, JT.lt) }
    }
    @inline(__always) func opGreater(_ p: Int) {           // > >= >> >>= >>> >>>=
        let (c1, c2) = after(p)
        if c1 == 0x3E {
            if c2 == 0x3E {
                let c3: UInt8 = p + 3 < count ? src[p + 3] : 0
                c3 == 0x3D ? punct(p, 4, JT.shrAssign) : punct(p, 3, JT.shr)
            } else if c2 == 0x3D { punct(p, 3, JT.sarAssign) }
            else { punct(p, 2, JT.sar) }
        } else if c1 == 0x3D { punct(p, 2, JT.ge) }
        else { punct(p, 1, JT.gt) }
    }
    @inline(__always) func opPlus(_ p: Int) {              // + ++ +=
        let (c1, _) = after(p)
        if c1 == 0x2B { punct(p, 2, JT.inc) } else if c1 == 0x3D { punct(p, 2, JT.addAssign) } else { punct(p, 1, JT.plus) }
    }
    @inline(__always) func opMinus(_ p: Int) {             // - -- -=
        let (c1, _) = after(p)
        if c1 == 0x2D { punct(p, 2, JT.dec) } else if c1 == 0x3D { punct(p, 2, JT.subAssign) } else { punct(p, 1, JT.minus) }
    }
    @inline(__always) func opStar(_ p: Int) {              // * *= ** **=
        let (c1, c2) = after(p)
        if c1 == 0x2A { c2 == 0x3D ? punct(p, 3, JT.powAssign) : punct(p, 2, JT.pow) }
        else if c1 == 0x3D { punct(p, 2, JT.mulAssign) }
        else { punct(p, 1, JT.star) }
    }
    @inline(__always) func opPercent(_ p: Int) {           // % %=
        after(p).0 == 0x3D ? punct(p, 2, JT.modAssign) : punct(p, 1, JT.percent)
    }
    @inline(__always) func opCaret(_ p: Int) {             // ^ ^=
        after(p).0 == 0x3D ? punct(p, 2, JT.xorAssign) : punct(p, 1, JT.caret)
    }
    @inline(__always) func opAmp(_ p: Int) {               // & && &= &&=
        let (c1, c2) = after(p)
        if c1 == 0x26 { c2 == 0x3D ? punct(p, 3, JT.landAssign) : punct(p, 2, JT.land) }
        else if c1 == 0x3D { punct(p, 2, JT.andAssign) }
        else { punct(p, 1, JT.amp) }
    }
    @inline(__always) func opPipe(_ p: Int) {              // | || |= ||=
        let (c1, c2) = after(p)
        if c1 == 0x7C { c2 == 0x3D ? punct(p, 3, JT.lorAssign) : punct(p, 2, JT.lor) }
        else if c1 == 0x3D { punct(p, 2, JT.orAssign) }
        else { punct(p, 1, JT.pipe) }
    }
}
