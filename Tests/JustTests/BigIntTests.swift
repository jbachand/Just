// BigIntTests.swift — CORE-13: BigInt cells + arithmetic. Limb-level fuzz (Karatsuba / Burnikel-Ziegler / divide-and-conquer
// radix conversion with lowered thresholds), error texts, and a differential test against the real jsc on a generated corpus.
import XCTest
@testable import Just

private struct SplitMix { var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

final class JustBigIntTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }
    private func str(_ h: JustHeapPtr, _ v: JustValue) -> String {
        let u = justStringUnits(h, v); return String(decoding: (0..<u.count).map { u[$0] }, as: UTF16.self)
    }
    private func big(_ h: JustHeapPtr, _ s: String) -> JustValue {
        let v = justStringToBigInt(h, justNewString(h, s)); XCTAssertTrue(v.isBigInt, s); return v
    }
    private func dec(_ h: JustHeapPtr, _ v: JustValue, _ radix: Int = 10) -> String {
        let s = justBigIntToString(h, v, radix: radix); let r = str(h, s); justFree(h, s); return r
    }
    // MARK: limb level

    private func randLimbs(_ r: inout SplitMix, _ n: Int) -> [UInt32] {
        var a: [UInt32] = (0..<n).map { _ -> UInt32 in
            switch r.below(8) { case 0: return UInt32(0xFFFF_FFFF); case 1: return UInt32(0); default: return UInt32(truncatingIfNeeded: r.next()) }
        }
        if n > 0 && a[n - 1] == 0 { a[n - 1] = 1 + UInt32(r.below(5)) }
        return a
    }

    func testKaratsubaMatchesSchoolbook() {
        let saved = jbmKaratsubaThreshold; defer { jbmKaratsubaThreshold = saved }
        var r = SplitMix(s: 1)
        for thr in [4, 8, 32] {
            jbmKaratsubaThreshold = thr
            for _ in 0..<300 {
                let an = 1 + r.below(150), bn = 1 + r.below(150)
                let a = randLimbs(&r, an), b = randLimbs(&r, bn)
                var x = [UInt32](repeating: 0, count: an + bn), y = x
                let nx = a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in x.withUnsafeMutableBufferPointer { jbmMul($0.baseAddress!, ap.baseAddress!, an, bp.baseAddress!, bn) } } }
                a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in y.withUnsafeMutableBufferPointer { jbmMulSchool($0.baseAddress!, ap.baseAddress!, an, bp.baseAddress!, bn) } } }
                XCTAssertEqual(Array(x[0..<nx]), Array(y[0..<nx]), "thr \(thr) \(an)x\(bn)")
                XCTAssertEqual(jbmNorm(y, an + bn), nx)
            }
        }
    }

    func testBurnikelZieglerMatchesKnuthAndIdentity() {
        let sb = jbmBZThreshold, sk = jbmKaratsubaThreshold; defer { jbmBZThreshold = sb; jbmKaratsubaThreshold = sk }
        var r = SplitMix(s: 2)
        for (bz, kt) in [(4, 4), (6, 8), (16, 8), (80, 32)] {
            jbmBZThreshold = bz; jbmKaratsubaThreshold = kt
            for it in 0..<250 {
                let bn = 2 + r.below(bz * 6)
                let an = bn + r.below(bz * 10)
                let a = randLimbs(&r, an), b = randLimbs(&r, bn)
                let ql = an - bn + 1
                var q = [UInt32](repeating: 0, count: ql + 1), rem = [UInt32](repeating: 0, count: bn + 1)
                let (qn, rn) = a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in
                    q.withUnsafeMutableBufferPointer { qp in rem.withUnsafeMutableBufferPointer { rp in
                        jbmDivMod(qp.baseAddress!, rp.baseAddress!, ap.baseAddress!, an, bp.baseAddress!, bn) } } } }
                // Knuth reference
                var q2 = [UInt32](repeating: 0, count: ql + 1), r2 = [UInt32](repeating: 0, count: bn + 1)
                a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in
                    q2.withUnsafeMutableBufferPointer { qp in r2.withUnsafeMutableBufferPointer { rp in
                        jbmDivKnuth(qp.baseAddress!, rp.baseAddress!, ap.baseAddress!, an, bp.baseAddress!, bn) } } } }
                let q2n = jbmNorm(q2, ql), r2n = jbmNorm(r2, bn)
                XCTAssertEqual(qn, q2n, "bz \(bz) it \(it) \(an)/\(bn)")
                XCTAssertEqual(rn, r2n)
                if qn == q2n { XCTAssertEqual(Array(q[0..<qn]), Array(q2[0..<qn])) }
                if rn == r2n { XCTAssertEqual(Array(rem[0..<rn]), Array(r2[0..<rn])) }
                _ = rn
            }
        }
    }

    func testRadixRoundTripWithLoweredThresholds() {
        let sd = jbRadixDCThreshold, sb = jbmBZThreshold, sk = jbmKaratsubaThreshold
        defer { jbRadixDCThreshold = sd; jbmBZThreshold = sb; jbmKaratsubaThreshold = sk }
        var r = SplitMix(s: 3)
        withHeap { h in
            for (dc, bz, kt) in [(2, 4, 4), (5, 6, 8), (40, 80, 32)] {
                jbRadixDCThreshold = dc; jbmBZThreshold = bz; jbmKaratsubaThreshold = kt
                for _ in 0..<JustTestEnv.scale(full: 60, fast: 12) {
                    let n = 1 + r.below(400)
                    let a = randLimbs(&r, n)
                    let j = JBigInt(negative: r.below(2) == 0, limbs: a)
                    let v = justNewBigInt(h, from: j)
                    for radix in [2, 3, 7, 8, 10, 16, 31, 32, 36] {
                        let s = dec(h, v, radix)
                        // reference conversion by repeated small division
                        var cur = a; var digs = [UInt8]()
                        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)
                        while !cur.isEmpty {
                            var rem: UInt64 = 0
                            for i in stride(from: cur.count - 1, through: 0, by: -1) { let c = (rem << 32) | UInt64(cur[i]); cur[i] = UInt32(c / UInt64(radix)); rem = c % UInt64(radix) }
                            digs.append(chars[Int(rem)])
                            while let l = cur.last, l == 0 { cur.removeLast() }
                        }
                        let want = (j.negative ? "-" : "") + String(decoding: digs.reversed(), as: UTF8.self)
                        XCTAssertEqual(s, want, "radix \(radix) n \(n) dc \(dc)")
                        // parse back
                        let digitsOnly = Array(want.utf8.dropFirst(j.negative ? 1 : 0))
                        let pv = digitsOnly.withUnsafeBufferPointer { justBigIntParseDigits(h, $0.baseAddress!, $0.count, radix: radix, negative: j.negative) }
                        XCTAssertTrue(pv.isBigInt)
                        if pv.isBigInt { XCTAssertEqual(justBigIntCompare(pv, v), 0, "parse radix \(radix) n \(n)"); justFree(h, pv) }
                    }
                    justFree(h, v)
                }
            }
        }
    }

    // MARK: semantics / error texts (jsc-verified in the probe below)

    func testBasicsAndErrors() {
        withHeap { h in
            func b(_ s: String) -> JustValue { big(h, s) }
            let r1 = justBigIntDiv(h, b("1"), b("0")); XCTAssertTrue(r1.isException)
            XCTAssertEqual(justErrorMessage(h), "0 is an invalid divisor value.")
            let r2 = justBigIntPow(h, b("2"), b("-1")); XCTAssertTrue(r2.isException)
            XCTAssertEqual(justErrorMessage(h), "Negative exponent is not allowed")
            let r3 = justBigIntPow(h, b("2"), b("1048576")); XCTAssertTrue(r3.isException)
            XCTAssertEqual(justErrorMessage(h), "Out of memory: BigInt generated from this operation is too big")
            let ok = justBigIntPow(h, b("2"), b("1048575")); XCTAssertTrue(ok.isBigInt)
            XCTAssertEqual(jbmBitLength(JCLimbs(justBigIntLimbs(ok.bigPtr)), Int(ok.bigPtr.pointee.count)), 1 << 20)
            XCTAssertTrue(justBigIntAdd(h, ok, ok).isException)
            XCTAssertEqual(dec(h, justBigIntDiv(h, b("-7"), b("2"))), "-3")
            XCTAssertEqual(dec(h, justBigIntMod(h, b("-7"), b("2"))), "-1")
            XCTAssertEqual(dec(h, justBigIntMod(h, b("7"), b("-2"))), "1")
            XCTAssertEqual(dec(h, justBigIntSar(h, b("-5"), b("1"))), "-3")
            XCTAssertEqual(dec(h, justBigIntSar(h, b("-1"), b("100000000000000000000"))), "-1")
            XCTAssertEqual(dec(h, justBigIntShl(h, b("1"), b("-100000000000000000000"))), "0")
            XCTAssertTrue(justBigIntShl(h, b("1"), b("100000000000000000000")).isException)
            XCTAssertEqual(dec(h, justBigIntAsIntN(h, 64, b("9223372036854775808"))), "-9223372036854775808")
            XCTAssertEqual(dec(h, justBigIntAsUintN(h, 64, b("-1"))), "18446744073709551615")
            XCTAssertEqual(dec(h, justBigIntAsIntN(h, 3, b("25"))), "1")
            XCTAssertEqual(dec(h, justBigIntAsIntN(h, 2, b("-2"))), "-2")
            XCTAssertEqual(dec(h, justBigIntAsIntN(h, 2, b("2"))), "-2")
            XCTAssertEqual(dec(h, justBigIntAsUintN(h, 1 << 40, b("5"))), "5")
            XCTAssertEqual(dec(h, justBigIntNot(h, b("5"))), "-6")
            XCTAssertEqual(dec(h, justBigIntBitwise(h, .or, b("-18446744073709551616"), b("1"))), "-18446744073709551615")
            XCTAssertEqual(dec(h, justBigIntBitwise(h, .and, b("-5"), b("3"))), "3")
            for bad in ["1_0", "1n", "0b", "-0x1", "1e3", "0o18", "--1", "+-", "x"] {
                XCTAssertTrue(justStringToBigInt(h, justNewString(h, bad)).isUndefined, bad)
            }
            XCTAssertEqual(dec(h, b("  0x1F ")), "31"); XCTAssertEqual(dec(h, b("\u{a0}12\u{2028}")), "12")
            XCTAssertEqual(dec(h, b("")), "0"); XCTAssertEqual(dec(h, b("+5")), "5")
            XCTAssertEqual(dec(h, b("-")), "0"); XCTAssertEqual(dec(h, b(" + ")), "0")      // jsc: a lone sign is 0n (BLT-21)
            XCTAssertEqual(justBigIntToDouble(b("9007199254740993")), 9007199254740992)
            XCTAssertEqual(justBigIntToDouble(b("9007199254740995")), 9007199254740996)
            XCTAssertEqual(justBigIntToDouble(justBigIntSub(h, justBigIntPow(h, b("2"), b("1024")), b("1"))), .infinity)
            XCTAssertEqual(justBigIntCompareDouble(b("2"), 2.5), -1)
            XCTAssertEqual(justBigIntCompareDouble(b("3"), 2.5), 1)
            XCTAssertEqual(justBigIntCompareDouble(b("-3"), -2.5), -1)
            XCTAssertNil(justBigIntCompareDouble(b("3"), .nan))
            let two64 = justBigIntPow(h, b("2"), b("64"))
            XCTAssertEqual(justBigIntCompareDouble(two64, 18446744073709551616.0), 0)
            XCTAssertEqual(justBigIntCompareDouble(justBigIntAdd(h, two64, b("1")), 18446744073709551616.0), 1)
            let f = justBigIntFromDouble(h, 1e30)!
            XCTAssertEqual(dec(h, f), "1000000000000000019884624838656")
            XCTAssertNil(justBigIntFromDouble(h, 1.5))
        }
    }
    private func justErrorMessage(_ h: JustHeapPtr) -> String {
        let e = h.pointee.exception
        guard e.isObject else { return "<no exception>" }
        let m = justGet(h, e.objPtr, JA.message)
        defer { justFree(h, m) }
        return m.isString ? justStringCellToSwift(m.strPtr) : "<no message>"
    }

    // MARK: differential against jsc

    static let jsc = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"

    private func corpus(_ seed: UInt64, count: Int, maxBits: Int) -> [String] {   // hex strings with optional '-'
        var r = SplitMix(s: seed)
        var out = ["0", "1", "-1", "2", "ffffffff", "-ffffffff", "100000000", "ffffffffffffffff", "10000000000000000", "-10000000000000000",
                   "7fffffffffffffff", "-8000000000000000", "8000000000000000"]
        while out.count < count {
            let bits: Int
            switch r.below(6) { case 0: bits = 1 + r.below(64); case 1: bits = 1 + r.below(200); case 2: bits = 1 + r.below(1200)
            case 3: bits = 1 + r.below(4000); case 4: bits = 1 + r.below(maxBits); default: bits = maxBits / 2 + r.below(maxBits / 2) }
            var hex = ""
            let digits = (bits + 3) / 4
            let style = r.below(6)
            for i in 0..<digits {
                let d: Int
                switch style { case 0: d = 15; case 1: d = i == 0 ? 1 : 0; case 2: d = r.below(2) == 0 ? 0 : 15; default: d = r.below(16) }
                hex.append(String(d == 0 && i == 0 ? 1 : d, radix: 16))
            }
            if style == 1 && r.below(2) == 0 { hex = String(hex.dropLast()) + "f" }
            out.append((r.below(2) == 0 ? "-" : "") + hex)
        }
        return out
    }

    func testDifferentialAgainstJSC() throws {
        guard FileManager.default.isExecutableFile(atPath: Self.jsc) else { throw XCTSkip("no jsc") }
        let vals = corpus(7, count: JustTestEnv.scale(full: 36, fast: 22), maxBits: JustTestEnv.scale(full: 90_000, fast: 30_000))
        var js = "const P=s=>s[0]=='-'?-BigInt('0x'+s.slice(1)):BigInt('0x'+s);\nconst V=[\(vals.map { "'\($0)'" }.joined(separator: ","))].map(P);\n"
        js += """
        const R=[10,16,36];
        function t(f,i){try{return f().toString(R[i%3])}catch(e){return 'E'}}
        function cmp(a,b){return a<b?-1:a>b?1:0}
        function num(a){return String(Number(a))}
        for(let i=0;i<V.length;i++){
          const a=V[i]; let o=[];
          o.push(t(()=>a,i), t(()=>a,i+1), t(()=>-a,i), t(()=>~a,i), t(()=>a+1n,i), t(()=>a-1n,i), num(a));
          o.push(t(()=>BigInt.asUintN(64,a),i), t(()=>BigInt.asIntN(64,a),i), t(()=>BigInt.asUintN(100,a),i), t(()=>BigInt.asIntN(33,a),i), t(()=>BigInt.asIntN(1000,a),i),t(()=>BigInt.asUintN(5000,a),i));
          o.push(t(()=>a<<7n,i), t(()=>a>>13n,i), t(()=>a<<64n,i), t(()=>a>>(BigInt(i)*37n),i), t(()=>a<<-5n,i));
          if (a>-5000n && a<5000n) o.push(t(()=>a**3n,i), t(()=>a**77n,i)); else o.push('-');
          print('U '+i+' '+o.join(' '));
          for(let j=0;j<V.length;j++){
            const b=V[j]; let p=[];
            p.push(t(()=>a+b,i+j), t(()=>a-b,i+j), t(()=>a*b,i+j), t(()=>a/b,i+j), t(()=>a%b,i+j), t(()=>a&b,i+j), t(()=>a|b,i+j), t(()=>a^b,i+j), String(cmp(a,b)));
            p.push(String(a==b), String(a<b));
            print('B '+i+' '+j+' '+p.join(' '));
          }
        }
        """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("justbigint-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("c.js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: Self.jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertFalse(lines.isEmpty)
        if let l = lines.first(where: { $0.hasPrefix("Exception") }) { XCTFail("jsc: \(l) \(lines.last ?? "")"); return }
        XCTAssertEqual(lines.count, vals.count + vals.count * vals.count)
        withHeap { h in
            func parse(_ s: String) -> JustValue {
                var t = Substring(s); let neg = t.hasPrefix("-"); if neg { t = t.dropFirst() }
                let v = big(h, "0x" + t); return neg ? justBigIntNeg(h, v) : v
            }
            let V = vals.map(parse)
            func s(_ v: JustValue, _ i: Int) -> String { v.isException ? "E" : dec(h, v, [10, 16, 36][i % 3]) }
            var mismatches = 0
            for line in lines {
                let f = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                var want = [String](), got = [String]()
                if f[0] == "U" {
                    let i = Int(f[1])!; let a = V[i]
                    want = Array(f[2...])
                    let one = justNewBigInt(h, 1)
                    got = [s(a, i), s(a, i + 1), s(justBigIntNeg(h, a), i), s(justBigIntNot(h, a), i), s(justBigIntAdd(h, a, one), i), s(justBigIntSub(h, a, one), i), "\(justBigIntToDouble(a))"]
                    got.append(contentsOf: [s(justBigIntAsUintN(h, 64, a), i), s(justBigIntAsIntN(h, 64, a), i), s(justBigIntAsUintN(h, 100, a), i), s(justBigIntAsIntN(h, 33, a), i), s(justBigIntAsIntN(h, 1000, a), i), s(justBigIntAsUintN(h, 5000, a), i)])
                    got.append(contentsOf: [s(justBigIntShl(h, a, justNewBigInt(h, 7)), i), s(justBigIntSar(h, a, justNewBigInt(h, 13)), i), s(justBigIntShl(h, a, justNewBigInt(h, 64)), i),
                                            s(justBigIntSar(h, a, justNewBigInt(h, Int64(i) * 37)), i), s(justBigIntShl(h, a, justNewBigInt(h, -5)), i)])
                    let small = justBigIntCompare(a, justNewBigInt(h, -5000)) > 0 && justBigIntCompare(a, justNewBigInt(h, 5000)) < 0
                    if small { got.append(s(justBigIntPow(h, a, justNewBigInt(h, 3)), i)); got.append(s(justBigIntPow(h, a, justNewBigInt(h, 77)), i)) } else { got.append("-") }
                    // Number() text: compare as doubles
                    var w2 = want; if let d = Double(w2[6]) { w2[6] = "\(d)" }
                    want = w2
                } else if f[0] == "B" {
                    let i = Int(f[1])!, j = Int(f[2])!; let a = V[i], b = V[j], k = i + j
                    want = Array(f[3...])
                    got = [s(justBigIntAdd(h, a, b), k), s(justBigIntSub(h, a, b), k), s(justBigIntMul(h, a, b), k), s(justBigIntDiv(h, a, b), k), s(justBigIntMod(h, a, b), k),
                           s(justBigIntBitwise(h, .and, a, b), k), s(justBigIntBitwise(h, .or, a, b), k), s(justBigIntBitwise(h, .xor, a, b), k), "\(justBigIntCompare(a, b))",
                           "\(justBigIntCompare(a, b) == 0)", "\(justBigIntCompare(a, b) < 0)"]
                    if h.pointee.exception.isException { }
                } else { continue }
                if want != got {
                    mismatches += 1
                    if mismatches < 6 {
                        for (n, (x, y)) in zip(want, got).enumerated() where x != y { XCTFail("line \(f[0..<min(3, f.count)].joined(separator: " ")) col \(n): jsc \(x.prefix(60)) vs just \(y.prefix(60))"); break }
                    }
                }
            }
            XCTAssertEqual(mismatches, 0)
        }
    }

    func testDecimalAndNumberDifferentialAgainstJSC() throws {
        guard FileManager.default.isExecutableFile(atPath: Self.jsc) else { throw XCTSkip("no jsc") }
        var r = SplitMix(s: 11)
        // doubles: bit patterns incl. subnormal-free integers and fractions
        var dbl = [Double]()
        for _ in 0..<400 {
            let e = Int(r.below(1100)) - 20
            let m = Double(r.next() >> 11) / 9007199254740992.0 + 1
            var d = scalbn(m, e); if r.below(3) == 0 { d = d.rounded() }; if r.below(2) == 0 { d = -d }
            if d.isFinite { dbl.append(d) }
        }
        dbl += [0.5, -0.5, 1, -1, 2.5, 9007199254740993, 18446744073709551615, 18446744073709551616, 1.7976931348623157e308, 4294967296, 9223372036854775808, -9223372036854775808]
        let vals = corpus(5, count: 60, maxBits: 1500)
        var js = "const P=s=>s[0]=='-'?-BigInt('0x'+s.slice(1)):BigInt('0x'+s);\nconst V=[\(vals.map { "'\($0)'" }.joined(separator: ","))].map(P);\n"
        js += "const D=[\(dbl.map { "\($0)" }.joined(separator: ","))];\n"
        js += """
        for(let i=0;i<V.length;i++){ let o=[]; for(let j=0;j<D.length;j+=7){ const d=D[j]; o.push((V[i]<d?'<':V[i]>d?'>':'=')+(V[i]==d?'1':'0')) } print(String(V[i])+' '+String(Number(V[i]))+' '+o.join(',')) }
        for(let j=0;j<D.length;j++){ const d=D[j]; let s='x'; try{ s=BigInt(d).toString() }catch(e){} print('D '+j+' '+s) }
        """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("justbigint2-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("c.js"); try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: Self.jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        if let l = lines.first(where: { $0.hasPrefix("Exception") }) { XCTFail("jsc: \(l)"); return }
        withHeap { h in
            var bad = 0
            var vi = 0
            for line in lines {
                let f = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                if f[0] == "D" {
                    let d = dbl[Int(f[1])!]
                    let v = justBigIntFromDouble(h, d)
                    let got = v.map { dec(h, $0) } ?? "x"
                    if got != f[2] { bad += 1; XCTFail("fromDouble \(d): jsc \(f[2]) just \(got)") }
                    continue
                }
                let v = big(h, f[0])                                   // decimal parse (D&C for the larger ones)
                XCTAssertEqual(dec(h, v), f[0], "decimal round trip \(vi)")
                if Double(f[1]) != justBigIntToDouble(v) { bad += 1; XCTFail("toDouble \(f[0].prefix(30)): jsc \(f[1]) vs \(justBigIntToDouble(v))") }
                var got = [String]()
                for j in stride(from: 0, to: dbl.count, by: 7) {
                    let c = justBigIntCompareDouble(v, dbl[j])!
                    got.append((c < 0 ? "<" : c > 0 ? ">" : "=") + (c == 0 ? "1" : "0"))
                }
                if got.joined(separator: ",") != f[2] { bad += 1; XCTFail("compareDouble \(f[0].prefix(30))") }
                vi += 1
            }
            XCTAssertEqual(bad, 0)
        }
    }

    // MARK: benchmark (JUST_BENCH=1)

    func testBenchmark() throws {
        guard ProcessInfo.processInfo.environment["JUST_BENCH"] != nil else { throw XCTSkip("JUST_BENCH") }
        var r = SplitMix(s: 9)
        withHeap { h in
            func time(_ name: String, _ reps: Int, _ f: () -> Void) {
                let t0 = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<reps { f() }
                let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(reps)
                print("BENCH \(name): \(String(format: "%.1f", dt / 1000)) us")
            }
            for bits in [64, 256, 1024, 4096, 16384, 65536, 262144] {
                let a = justNewBigInt(h, from: JBigInt(negative: false, limbs: randLimbs(&r, bits / 32)))
                let b = justNewBigInt(h, from: JBigInt(negative: false, limbs: randLimbs(&r, bits / 32)))
                let reps = max(1, 2_000_000 / bits)
                time("mul \(bits)b", max(1, reps / 4)) { justFree(h, justBigIntMul(h, a, b)) }
                let ab = justBigIntMul(h, a, b)
                time("div \(2 * bits)b/\(bits)b", max(1, reps / 4)) { justFree(h, justBigIntDiv(h, ab, b)) }
                time("toString10 \(bits)b", max(1, reps / 8)) { justFree(h, justBigIntToString(h, a, radix: 10)) }
                let s = justBigIntToString(h, a, radix: 10)
                time("parse10 \(bits)b", max(1, reps / 8)) { justFree(h, justStringToBigInt(h, s)) }
            }
        }
    }
}
