import XCTest
@testable import Just

/// AOT (Sources/Just/Bytecode/, docs/JUST_BYTECODE.md): a script compiled ahead of time to a bytecode file runs
/// with the results its source gives, and a file this build cannot run is refused before anything runs.
final class BytecodeTests: XCTestCase {

    /// A fresh window-scoped runtime per run, so the two sides never share state.
    private func run(source: String? = nil, bytecode: Data? = nil, filename: String = "https://cdn.test/sdk.js",
                     strict: Bool = false, drain: Bool = true) -> String {
        let rt = JustRuntime()
        defer { rt.teardown() }
        let ctx = rt.newContext()
        let v: JustValue
        if let bytecode {
            do { v = try ctx.eval(bytecode: bytecode) } catch { return "load error: \(error)" }
        } else {
            v = ctx.eval(source: source!, filename: filename, kind: strict ? .strict : .global)
        }
        defer { ctx.release(v) }
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            let stack = ctx.get(e, "stack"); defer { ctx.release(stack) }
            return "!" + (ctx.string(of: e) ?? "?") + " @ " + (ctx.string(of: stack) ?? "")
        }
        if drain { ctx.drainMicrotasks() }
        let out = ctx.get(ctx.global, "__out"); defer { ctx.release(out) }
        return (ctx.string(of: v) ?? "?") + " | " + (out.isUndefined ? "" : ctx.string(of: out) ?? "?")
    }

    /// Source and bytecode give the same text; returns it.
    @discardableResult
    private func same(_ source: String, strict: Bool = false, includeSource: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) -> String {
        var o = JustBytecode.CompileOptions(filename: "https://cdn.test/sdk.js", strict: strict)
        o.includeSource = includeSource
        let data: Data
        do { data = try JustBytecode.compile(source: source, options: o) } catch {
            XCTFail("compile: \(error)", file: file, line: line); return ""
        }
        let a = run(source: source, strict: strict), b = run(bytecode: data)
        XCTAssertEqual(a, b, file: file, line: line)
        XCTAssertFalse(b.hasPrefix("load error"), b, file: file, line: line)
        return b
    }

    // MARK: Same results

    func testArithmeticAndCompletionValue() {
        XCTAssertEqual(same("var a = 6; a * 7"), "42 | ")
        XCTAssertEqual(same("let s = 0; for (let i = 0; i < 100; i++) s += i; s"), "4950 | ")
    }

    func testNamesObjectsAndTemplates() {
        // Dynamic atoms as whole operands (properties, globals), in object-literal templates, in string chains
        // (the packed `atom << 2` form) and in tagged-template sites.
        let r = same("""
            var cfg = { apiHost: 'https://x.test', token: 'abc', retries: 3, nested: { depthKey: 1, otherKey: 2 } };
            function label(o) { return 'host=' + o.apiHost + ';token=' + o.token + ';r=' + o.retries; }
            function tag(parts, ...v) { return parts.raw.join('|') + '#' + v.join(','); }
            var __out = [label(cfg), tag`alpha${1}beta\\n${2}gamma`, Object.keys(cfg.nested).join(), typeof undefinedGlobalName].join(' ; ');
            cfg.nested.depthKey + cfg.nested.otherKey
            """)
        XCTAssertEqual(r, "3 | host=https://x.test;token=abc;r=3 ; alpha|beta\\n|gamma#1,2 ; depthKey,otherKey ; undefined")
    }

    func testClosuresClassesGeneratorsAsync() {
        let r = same("""
            class Queue { #items = []; static made = 0; constructor() { Queue.made++; }
              push(x) { this.#items.push(x); return this; } get size() { return this.#items.length; }
              *[Symbol.iterator]() { yield* this.#items; } }
            class Timed extends Queue { push(x) { return super.push([x, 'timed']); } }
            const counter = (() => { let n = 0; return { inc: () => ++n, get value() { return n; } }; })();
            function* fib() { let [a, b] = [0, 1]; for (;;) { yield a; [a, b] = [b, a + b]; } }
            var __out = '';
            (async function () {
              const q = new Timed().push('a').push('b');
              for await (const v of (async function* () { yield 1; yield 2; })()) counter.inc();
              const it = fib(); const f = []; for (let i = 0; i < 8; i++) f.push(it.next().value);
              __out = [q.size, [...q].join('/'), counter.value, f.join(','), Queue.made, 2n ** 64n, /a(b+)c/.exec('xabbbc')[1]].join(' ; ');
            })();
            'started'
            """)
        XCTAssertEqual(r, "started | 2 ; a,timed/b,timed ; 2 ; 0,1,1,2,3,5,8,13 ; 1 ; 18446744073709551616 ; bbb")
    }

    func testExceptionsTryFinallyAndStacks() {
        // The exception record (try regions, borrow marks) and the position table: a caught error's line:column and
        // an uncaught error's stack are the source run's.
        same("""
            function thrower(o) { return o.missing.deeper; }
            var __out;
            try { thrower({}); } catch (e) { __out = e.constructor.name + ':' + e.message + '@' + e.line + ':' + e.column + '\\n' + e.stack; }
            finally { __out += ' fin'; }
            (function () { for (const x of [1, 2, 3]) { try { if (x == 2) continue; } finally { __out += x; } } })();
            __out.length
            """)
        let r = same("function outer() { inner(); }\nfunction inner() { null.f(); }\nouter();")
        XCTAssertTrue(r.hasPrefix("!TypeError"), r)
        XCTAssertTrue(r.contains("https://cdn.test/sdk.js:2"), r)
    }

    func testFunctionToStringNeedsSource() {
        // Split: CompilerDiffTests scrapes whole literals, and the prototype front end has no source text.
        XCTAssertEqual(same("function add(a, b) { return a + b; }\n" + "add" + ".toString()"), "function add(a, b) { return a + b; } | ")
    }

    func testScriptDeclarationsAndStrict() {
        // Global declaration instantiation comes from the file: let/const/class and functions land on the realm.
        XCTAssertEqual(same("let topLet = 1; const topConst = 2; class TopClass {} function topFn() {} var topVar = 5;" +
                            "[typeof topFn, typeof TopClass, topLet + topConst + topVar, 'topVar' in globalThis, 'topLet' in globalThis].join()"),
                       "function,function,8,true,false | ")
        XCTAssertTrue(same("undeclaredName = 1; 'sloppy ok'", strict: false).hasPrefix("sloppy ok"))
        XCTAssertTrue(same("undeclaredName = 1;", strict: true).hasPrefix("!ReferenceError"))
    }

    func testDirectEvalAndWith() {
        // The eval-environment constants hold atoms as plain ints: they are relocated like instruction words.
        XCTAssertEqual(same("""
            function f(localName) { var innerName = 2; return eval('localName + innerName + (() => innerName)()'); }
            var o = { withProp: 10 }; var r; with (o) { r = withProp + f(1); } r
            """), "15 | ")
    }

    func testSwitchLabelsDestructuringSpread() {
        XCTAssertEqual(same("""
            function k(v) { switch (v) { case 0: return 'zero'; case 1: return 'one'; case 2: return 'two'; case 3: return 'three'; default: return 'many'; } }
            const { alpha, beta: [b0, ...rest], ...others } = { alpha: 1, beta: [2, 3, 4], gamma: 5, delta: 6 };
            outer: for (let i = 0; i < 3; i++) { for (let j = 0; j < 3; j++) { if (j == 1) continue outer; } }
            [k(0), k(3), k(9), alpha, b0, rest.join('+'), Object.keys(others).join('+'), Math.max(...rest, alpha)].join()
            """), "zero,three,many,1,2,3+4,gamma+delta,4 | ")
    }

    func testWideAndNumericNames() {
        // Names stored wide (UTF-16), a lone surrogate, and numeric-looking strings.
        XCTAssertEqual(same("var o = { 'ключ': 1, '日本語のキー': 2, 'emoji🙂key': 3, '007': 4, 12: 5 }; var s = '\\ud83d' + 'x';" +
                            "[o['ключ'] + o['日本語のキー'] + o['emoji🙂key'] + o['007'] + o[12], Object.keys(o).join('|'), s.length, s.charCodeAt(0)].join()"),
                       "15,12|ключ|日本語のキー|emoji🙂key|007,2,55357 | ")
    }

    func testSameFileTwiceAndTwoRealms() {
        let src = "var hits = (globalThis.hits || 0) + 1; var shape = { first: 1, second: 2 }; hits + ':' + Object.getPrototypeOf(shape).constructor.name + ':' + (shape instanceof Object)"
        let data = try! JustBytecode.compile(source: src)
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        func go(_ c: JustContext) -> String { let v = try! c.eval(bytecode: data); defer { c.release(v) }; return c.string(of: v) ?? "?" }
        XCTAssertEqual(go(ctx), "1:Object:true")
        XCTAssertEqual(go(ctx), "2:Object:true")
        // A second realm gets its own load: the object-literal template is born on that realm's Object.prototype.
        let other = ctx.newRealm()
        XCTAssertEqual(go(other), "1:Object:true")
        XCTAssertEqual(go(ctx), "3:Object:true")
    }

    func testLoadsIntoAHeapThatAlreadyKnowsOtherNames() {
        // The loading heap's atom numbering has nothing to do with the compiling heap's.
        let src = "var conf = { zebraKey: 'z', appleKey: 'a' }; function pick(o) { return o.appleKey + o.zebraKey + o.mangoKey; } pick({ ...conf, mangoKey: 'm' })"
        let data = try! JustBytecode.compile(source: src)
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let w = ctx.eval(source: "var pre = {}; for (var i = 0; i < 500; i++) pre['filler' + i] = i; var mangoKey = 1, zz = { zebraKey: 0 }; 0", filename: "warm.js")
        ctx.release(w)
        let v = try! ctx.eval(bytecode: data); defer { ctx.release(v) }
        XCTAssertEqual(ctx.string(of: v), "azm")
    }

    func testFilenameOverride() {
        let data = try! JustBytecode.compile(source: "function f() { throw new Error('x'); }\nf();", options: .init(filename: "build/input.js"))
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let v = try! ctx.eval(bytecode: data, filename: "https://cdn.test/renamed.js")
        XCTAssertTrue(v.isException)
        let e = ctx.takeException(); defer { ctx.release(e) }
        let st = ctx.get(e, "stack"); defer { ctx.release(st) }
        let stack = ctx.string(of: st) ?? ""
        XCTAssertTrue(stack.contains("https://cdn.test/renamed.js:1"), stack)
        XCTAssertFalse(stack.contains("build/input.js"), stack)
    }

    func testStrippedSourceStillRuns() {
        var o = JustBytecode.CompileOptions(filename: "s.js")
        o.includeSource = false
        let src = "function secretName(a) { return a * 2; } var __out = String(secretName(21)); try { null.x } catch (e) { __out += e.name } __out"
        let data = try! JustBytecode.compile(source: src, options: o)
        XCTAssertNil(data.range(of: Data("return a * 2".utf8)))
        XCTAssertFalse(try! JustBytecode.info(of: data).hasSource)
        XCTAssertEqual(run(bytecode: data), "42TypeError | 42TypeError")
    }

    // MARK: The file

    func testDeterministicAndInfo() {
        let src = "var x = { one: 1, two: 2 }; function f() { return x.one + x.two; } f()"
        let a = try! JustBytecode.compile(source: src, options: .init(filename: "a.js"))
        let b = try! JustBytecode.compile(source: src, options: .init(filename: "a.js"))
        XCTAssertEqual(a, b)
        XCTAssertTrue(JustBytecode.isBytecode(a))
        XCTAssertFalse(JustBytecode.isBytecode(Data(src.utf8)))
        let i = try! JustBytecode.info(of: a)
        XCTAssertEqual(i.filename, "a.js")
        XCTAssertTrue(i.isCompatible && i.hasSource && !i.strict)
        XCTAssertEqual(i.functionCount, 2)
        XCTAssertEqual(i.sourceHash, JustBytecode.sourceHash(src))
        XCTAssertEqual(i.sourceLength, src.utf8.count)
        XCTAssertEqual(i.byteCount, a.count)
        XCTAssertNoThrow(try JustBytecode.validate(a))
    }

    func testSyntaxErrorIsReported() {
        XCTAssertThrowsError(try JustBytecode.compile(source: "var a = ;\n", options: .init(filename: "bad.js"))) { e in
            guard case JustBytecodeError.syntax(let m, let line, _) = e else { return XCTFail("\(e)") }
            XCTAssertTrue(m.hasPrefix("SyntaxError"), m)
            XCTAssertEqual(line, 1)
        }
    }

    func testRefusals() {
        let good = try! JustBytecode.compile(source: "var q = { a: 1 }; q.a")
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        func refuse(_ d: Data, _ expect: (JustBytecodeError) -> Bool, line: UInt = #line) {
            XCTAssertThrowsError(try ctx.eval(bytecode: d), line: line) { e in XCTAssertTrue(expect(e as! JustBytecodeError), "\(e)", line: line) }
            XCTAssertFalse(ctx.hasException, line: line)
        }
        refuse(Data("var a = 1".utf8)) { $0 == .badMagic }
        refuse(Data()) { $0 == .badMagic }
        refuse(good.prefix(40)) { $0 == .truncated }
        refuse(good.prefix(good.count - 8)) { $0 == .truncated }
        var flipped = good; flipped[good.count - 5] ^= 0x40
        refuse(flipped) { $0 == .checksumMismatch }
        // Another instruction set: refused when the source is stripped (a file with its source runs that instead:
        // testOtherInstructionSetRunsStoredSource).
        var otherISA = try! JustBytecode.compile(source: "var q = { a: 1 }; q.a", options: { var o = JustBytecode.CompileOptions(); o.includeSource = false; return o }())
        otherISA[16] ^= 0xFF
        refuse(otherISA) { $0 == .isaMismatch(file: "254.0", engine: JustBytecode.isa) }
        var newerMinor = otherISA; newerMinor[16] ^= 0xFF; newerMinor[18] = 0x7F
        refuse(newerMinor) { $0 == .isaMismatch(file: "1.127", engine: JustBytecode.isa) }
        var unreleased = otherISA; unreleased[8] = 2
        refuse(unreleased) { if case .unknownBuild = $0 { return true }; return false }
        var otherFormat = good; otherFormat[8] = 99
        refuse(otherFormat) { $0 == .formatVersion(found: 99, expected: JustBytecode.formatVersion) }
        // Nothing was left half-loaded: the good file still runs.
        let v = try! ctx.eval(bytecode: good); defer { ctx.release(v) }
        XCTAssertEqual(ctx.string(of: v), "1")
    }

    func testDamagedBodyNeverCrashes() {
        // With the checksum made to match, a damaged function record must throw or load, never read or write out of
        // bounds while loading. (Nothing is run: the instruction words are trusted input by design.)
        let good = try! JustBytecode.compile(source: "var q = { a: 1, b: 2 }; function g(x) { try { return x.a } catch (e) { return 0 } } g(q)")
        let hd = try! good.withUnsafeBytes { try JustBCHeader.read($0) }
        var seed: UInt64 = 0x1234_5678
        let recordsStart = good.count - 260          // inside the function records (names and source come first)
        for _ in 0..<400 {
            var d = [UInt8](good)
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let at = max(justBCHeaderSize, recordsStart) + Int(seed >> 33) % (d.count - max(justBCHeaderSize, recordsStart))
            d[at] = UInt8(truncatingIfNeeded: seed >> 8)
            if seed & 0x10000 != 0, at + 1 < d.count { d[at + 1] |= 0x80 }
            let sum = d.withUnsafeBytes { justBCChecksum(UnsafeRawBufferPointer(rebasing: $0[justBCHeaderSize..<Int(hd.totalLength)])) }
            for k in 0..<8 { d[56 + k] = UInt8(truncatingIfNeeded: sum >> (8 * UInt64(k))) }
            let rt = JustRuntime(); defer { rt.teardown() }
            _ = try? d.withUnsafeBytes { try JustBytecodeLoader.load($0, heap: rt.heap, register: false) }
        }
    }

    /// A file of another instruction set (or a recalled compiler, or an unreleased format-2 build) runs the source
    /// stored in it, and the runtime counts it.
    func testOtherInstructionSetRunsStoredSource() {
        var file = try! JustBytecode.compile(source: "var q = { a: 40 }; function f() { return q.a + 2 } f()", options: .init(filename: "q.js"))
        file[18] = 0x7F                                         // needs ISA 1.127
        let info = try! JustBytecode.info(of: file)
        XCTAssertEqual(info.isa, "1.127")
        XCTAssertFalse(info.isCompatible)
        XCTAssertEqual(info.incompatibility, .isaMismatch(file: "1.127", engine: JustBytecode.isa))
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let v = try! ctx.eval(bytecode: file); defer { ctx.release(v) }
        XCTAssertEqual(ctx.string(of: v), "42")
        XCTAssertEqual(rt.bytecodeSourceFallbacks, 1)
        XCTAssertEqual(rt.lastBytecodeFallback, .isaMismatch(file: "1.127", engine: JustBytecode.isa))
    }

    func testHeaderCarriesISAAndCompiler() {
        let file = try! JustBytecode.compile(source: "1 + 1")
        let i = try! JustBytecode.info(of: file)
        XCTAssertEqual(i.formatVersion, 3)
        XCTAssertEqual(i.isa, "\(justISAMajor).0")            // nothing newer than the first minor is used
        XCTAssertEqual(i.compilerVersion, JustVersion.string)
        XCTAssertTrue(i.isCompatible)
        var o = JustBytecode.CompileOptions(); o.targetISA = "\(justISAMajor).0"
        XCTAssertNoThrow(try JustBytecode.compile(source: "1 + 1", options: o))
        o.targetISA = "\(justISAMajor + 1).0"
        XCTAssertThrowsError(try JustBytecode.compile(source: "1 + 1", options: o))
        o.targetISA = "one"
        XCTAssertThrowsError(try JustBytecode.compile(source: "1 + 1", options: o))
    }
}
