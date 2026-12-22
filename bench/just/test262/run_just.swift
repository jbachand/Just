// run_just.swift — TEST-06: the test262 conformance runner for the Just engine, in process on JustContext.
//
// Compiled TOGETHER with the Just module sources by run_just.sh (so this file is part of that module: it does not
// `import Just` and may use engine internals such as the ArrayBuffer detach). Walks /tmp/test262/test, and for
// every test file:
//
//   * parses the YAML frontmatter: flags (onlyStrict / noStrict / module / async / raw / CanBlockIs*), includes,
//     features, negative { phase, type };
//   * builds the prelude: assert.js + sta.js (+ doneprintHandle.js for async) + includes (none for raw);
//   * installs `print` and `$262` (global, createRealm, evalScript, detachArrayBuffer, gc; `agent` later: tests that
//     use it SKIP) on a fresh JustRuntime per run;
//   * runs it in each mode it asks for: sloppy and strict by default, strict only (onlyStrict), sloppy only
//     (noStrict / raw), or as a module (module: harness as a script first, then the test through a file loader);
//   * async tests drain microtasks and must print `Test262:AsyncTestComplete`;
//   * a negative test passes when the expected error type is thrown in the expected phase (parse / resolution
//     errors must not reach `$DONOTEVALUATE`).
//
// One line per test file in the --out file (both modes must pass):
//
//   PASS|FAIL|SKIP <TAB> path <TAB> message          (FAIL messages name the mode: "[strict] ...")
//
// A RUN marker precedes each test; run_just.sh turns a marker left by a crash or the watchdog into CRASH/TIMEOUT
// and resumes after it (--resume-after). The skip list (--skip <file>, skip.txt) skips by feature or path prefix.
import Foundation

nonisolated let t262Root = ProcessInfo.processInfo.environment["T262_DIR"] ?? "/tmp/test262"
nonisolated let testDir = t262Root + "/test"
nonisolated let harnessDir = t262Root + "/harness"
nonisolated let testTimeout = Int(ProcessInfo.processInfo.environment["T262_TIMEOUT"] ?? "") ?? 5

// MARK: Metadata

nonisolated struct Meta {
    var flags: Set<String> = []
    var includes: [String] = []
    var features: Set<String> = []
    var negPhase: String? = nil
    var negType: String? = nil
}

/// The YAML subset test262 frontmatter uses: `key: [a, b]`, `key:` + `  - a` lists, and the `negative:` map.
nonisolated func parseMeta(_ src: String) -> Meta {
    var m = Meta()
    guard let s = src.range(of: "/*---"), let e = src.range(of: "---*/", range: s.upperBound..<src.endIndex) else { return m }
    var listKey: String? = nil
    var inNegative = false
    func add(_ key: String, _ item: String) {
        let v = item.trimmingCharacters(in: CharacterSet(charactersIn: " \t'\""))
        if v.isEmpty { return }
        switch key {
        case "flags": m.flags.insert(v)
        case "includes": m.includes.append(v)
        case "features": m.features.insert(v)
        default: break
        }
    }
    for raw in src[s.upperBound..<e.lowerBound].split(whereSeparator: \.isNewline) {
        let indented = raw.first == " " || raw.first == "\t"
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { continue }
        if !indented { listKey = nil; inNegative = false }
        if inNegative {
            if line.hasPrefix("phase:") { m.negPhase = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("type:") { m.negType = line.dropFirst(5).trimmingCharacters(in: .whitespaces) }
            continue
        }
        if let k = listKey, line.hasPrefix("- ") { add(k, String(line.dropFirst(2))); continue }
        if indented { continue }
        guard let colon = line.firstIndex(of: ":") else { continue }
        let key = String(line[..<colon])
        let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if key == "negative" { inNegative = true; continue }
        guard key == "flags" || key == "includes" || key == "features" else { continue }
        if rest.isEmpty { listKey = key; continue }
        for item in rest.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "").split(separator: ",") {
            add(key, String(item))
        }
    }
    return m
}

// MARK: Skip list

nonisolated struct SkipList {
    var features: Set<String> = []
    var paths: [String] = []

    /// `feature: <name>` / `path: <prefix>` lines; `#` starts a comment.
    init(file: String?) {
        guard let file, let text = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        for raw in text.split(separator: "\n") {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if line.hasPrefix("feature:") { features.insert(line.dropFirst(8).trimmingCharacters(in: .whitespaces)) }
            else if line.hasPrefix("path:") { paths.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) }
        }
    }
}

// MARK: Harness

nonisolated(unsafe) var harnessCache: [String: String] = [:]

nonisolated func harness(_ name: String) -> String? {
    if let s = harnessCache[name] { return s }
    guard let s = try? String(contentsOfFile: "\(harnessDir)/\(name)", encoding: .utf8) else { return nil }
    harnessCache[name] = s
    return s
}

// MARK: $262 and print

/// Lines the test printed (doneprintHandle.js reports async completion through `print`).
nonisolated(unsafe) var printed: [String] = []

/// Defines `print` and `$262` on `ctx`'s global; returns the `$262` object (borrowed: it lives on the global).
@discardableResult
nonisolated func install262(_ ctx: JustContext) -> JustValue {
    let g = ctx.global
    ctx.defineFunction(on: g, name: "print", length: 1) { c, _, a in
        printed.append(a.count > 0 ? (c.string(of: a[0]) ?? "") : "")
        return .undefined
    }
    let o = ctx.makeObject()
    _ = ctx.define(o, "global", ctx.retain(g))
    ctx.defineFunction(on: o, name: "createRealm", length: 0) { c, _, _ in
        let r = c.newRealm()
        realms.append(r)
        return c.retain(install262(r))
    }
    ctx.defineFunction(on: o, name: "evalScript", length: 1) { c, _, a in
        guard a.count > 0, let src = c.string(of: a[0]) else { return c.throwTypeError("evalScript: source must be a string") }
        return c.eval(source: src, filename: "evalScript")
    }
    ctx.defineFunction(on: o, name: "detachArrayBuffer", length: 1) { c, _, a in
        guard a.count > 0, a[0].isObj, a[0].objPtr.pointee.classID == JustClass.arrayBuffer.rawValue else {
            return c.throwTypeError("detachArrayBuffer: not an ArrayBuffer")
        }
        if !justArrayBufferDetach(c.h, a[0].objPtr) { return c.throwTypeError("detachArrayBuffer: not detachable") }
        return .null
    }
    ctx.defineFunction(on: o, name: "gc", length: 0) { c, _, _ in
        _ = c.owner.collectGarbage()
        return .undefined
    }
    _ = ctx.define(g, "$262", o)
    return ctx.get(g, "$262").releasing(ctx)
}

extension JustValue {
    /// For a value we only need borrowed while its holder keeps it alive.
    nonisolated func releasing(_ ctx: JustContext) -> JustValue { ctx.release(self); return self }
}

/// Realms made by `$262.createRealm` during the current run (kept until its runtime goes away).
nonisolated(unsafe) var realms: [JustContext] = []

// MARK: Running one test

nonisolated enum Res { case pass, fail(String), skip(String) }

nonisolated enum Mode: String { case sloppy, strict, module }

/// What happened: completed, or threw (error constructor name + display text).
nonisolated enum Outcome { case completed, threw(type: String, text: String) }

nonisolated func errorInfo(_ ctx: JustContext, _ e: JustValue) -> (String, String) {
    var text = ctx.string(of: e) ?? "unknown error"
    guard e.isObj else { return ("", text) }
    if e.objPtr.pointee.classID != JustClass.error.rawValue {
        // Test262Error and other thrown objects: "<constructor name>: <message>".
        let msg = ctx.get(e, "message")
        if msg.isException { ctx.release(ctx.takeException()) } else if let s = ctx.string(of: msg) { text = s }
        ctx.release(msg)
    }
    let ctor = ctx.get(e, "constructor")
    var type = ""
    if ctor.isObj {
        let n = ctx.get(ctor, "name")
        type = ctx.string(of: n) ?? ""
        ctx.release(n)
    } else if ctor.isException {
        ctx.release(ctx.takeException())
    }
    ctx.release(ctor)
    if e.objPtr.pointee.classID != JustClass.error.rawValue && !type.isEmpty { text = "\(type): \(text)" }
    return (type, text)
}

nonisolated func takeOutcome(_ ctx: JustContext) -> Outcome {
    let e = ctx.takeException()
    defer { ctx.release(e) }
    let (t, s) = errorInfo(ctx, e)
    return .threw(type: t, text: s)
}

nonisolated func moduleLoader(_ spec: String, _ referrer: String?) -> JustModuleLoadResult {
    let base = (referrer.map { ($0 as NSString).deletingLastPathComponent }) ?? testDir
    let path = spec.hasPrefix("/") ? spec : ((base as NSString).appendingPathComponent(spec) as NSString).standardizingPath
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return .failure(message: "cannot load \(spec)") }
    return .source(url: path, text: text)
}

nonisolated func runMode(_ path: String, _ src: String, _ prelude: String, _ m: Meta, _ mode: Mode) -> Res {
    printed.removeAll(keepingCapacity: true)
    let rt = JustRuntime()
    defer { realms.removeAll(); rt.teardown() }
    let ctx = rt.newContext()
    let deadline = Date().addingTimeInterval(Double(testTimeout) * 0.4)
    rt.interruptHook = { Date() > deadline }
    install262(ctx)
    ctx.setModuleLoader(moduleLoader)   // modules, and import() from scripts

    var outcome: Outcome = .completed
    if mode == .module {
        // The harness runs as a script on the same realm first, then the test as the root module.
        if !prelude.isEmpty {
            let v = ctx.eval(source: prelude, filename: "harness")
            if v.isException { if case .threw(_, let s) = takeOutcome(ctx) { return .fail("harness threw: \(s)") } }
            ctx.release(v)
        }
        let p = ctx.eval(source: src, filename: path, kind: .module)
        if p.isException {
            outcome = takeOutcome(ctx)
        } else {
            ctx.drainMicrotasks()
            switch ctx.promiseStatus(p) {
            case .rejected:
                if let r = ctx.promiseResult(p) { let (t, s) = errorInfo(ctx, r); outcome = .threw(type: t, text: s); ctx.release(r) }
            case .pending where !m.flags.contains("async"):
                outcome = .threw(type: "", text: "module evaluation still pending")
            default: break
            }
            ctx.release(p)
        }
    } else {
        let program = prelude + src
        let v = ctx.eval(source: program, filename: path, kind: mode == .strict ? .strict : .global)
        if v.isException { outcome = takeOutcome(ctx) } else { ctx.release(v); ctx.drainMicrotasks() }
    }

    if let negType = m.negType {
        let want = m.negPhase ?? "runtime"
        switch outcome {
        case .completed:
            return .fail("expected \(want) \(negType), but completed")
        case .threw(let t, let s):
            if want != "runtime" && s.contains("should not be evaluated") { return .fail("expected \(want) \(negType), but the test body ran") }
            if t == negType || (t.isEmpty && s.hasPrefix(negType)) { return .pass }
            return .fail("expected \(want) \(negType), got: \(s)")
        }
    }
    if case .threw(_, let s) = outcome {
        if s.contains("terminated") || s.contains("interrupted") { return .fail("timeout: \(s)") }
        return .fail(s)
    }
    if m.flags.contains("async") {
        if printed.contains("Test262:AsyncTestComplete") { return .pass }
        if let f = printed.first(where: { $0.hasPrefix("Test262:AsyncTestFailure:") }) {
            return .fail(String(f.dropFirst("Test262:AsyncTestFailure:".count)))
        }
        return .fail("async test did not call $DONE")
    }
    return .pass
}

nonisolated func runOne(_ rel: String, _ skips: SkipList) -> Res {
    let path = "\(testDir)/\(rel)"
    guard let src = try? String(contentsOfFile: path, encoding: .utf8) else { return .skip("unreadable") }
    if let p = skips.paths.first(where: { rel.hasPrefix($0) }) { return .skip("path \(p)") }
    let m = parseMeta(src)
    if let f = m.features.sorted().first(where: { skips.features.contains($0) }) { return .skip("feature \(f)") }
    if m.flags.contains("CanBlockIsTrue") { return .skip("CanBlockIsTrue") }
    if src.contains("$262.agent") { return .skip("$262.agent") }

    var prelude = ""
    if !m.flags.contains("raw") {
        var names = ["assert.js", "sta.js"]
        if m.flags.contains("async") { names.append("doneprintHandle.js") }
        for inc in m.includes where !names.contains(inc) { names.append(inc) }
        for n in names {
            guard let h = harness(n) else { return .skip("missing harness \(n)") }
            prelude += h + "\n"
        }
    }

    let modes: [Mode]
    if m.flags.contains("module") { modes = [.module] }
    else if m.flags.contains("raw") || m.flags.contains("noStrict") { modes = [.sloppy] }
    else if m.flags.contains("onlyStrict") { modes = [.strict] }
    else { modes = [.sloppy, .strict] }

    for mode in modes {
        if case .fail(let msg) = runMode(path, src, prelude, m, mode) {
            return .fail(modes.count > 1 || mode == .strict ? "[\(mode.rawValue)] \(msg)" : msg)
        }
    }
    return .pass
}

// MARK: Driver

// Watchdog state: the main thread bumps `currentTest`; a background thread kills the process (exit 3) when one test
// runs longer than the limit, leaving a RUN marker the driver script turns into TIMEOUT and resumes after.
nonisolated(unsafe) var currentTest = 0
nonisolated(unsafe) var outHandle: FileHandle? = nil

nonisolated func emit(_ line: String) {
    outHandle?.write(Data((line + "\n").utf8))
}

nonisolated func oneLine(_ s: String, _ n: Int) -> String {
    String(s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ").prefix(n))
}

@main
nonisolated struct Runner {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            defer { args.removeSubrange(i...i+1) }
            return args[i+1]
        }
        let outPath = option("--out") ?? "results/just.txt"
        let resumeAfter = option("--resume-after")
        let skips = SkipList(file: option("--skip"))
        let listOnly = args.contains("--list-only"); args.removeAll { $0 == "--list-only" }
        let filters = args

        var files: [String] = []
        if let en = FileManager.default.enumerator(atPath: testDir) {
            for case let f as String in en where f.hasSuffix(".js") && !f.contains("_FIXTURE") {
                if filters.isEmpty || filters.contains(where: { f.hasPrefix($0) }) { files.append(f) }
            }
        }
        files.sort()
        if listOnly { for f in files { print(f) }; return }
        if let r = resumeAfter, let i = files.firstIndex(of: r) { files.removeFirst(i + 1) }

        if !FileManager.default.fileExists(atPath: outPath) { FileManager.default.createFile(atPath: outPath, contents: nil) }
        outHandle = FileHandle(forWritingAtPath: outPath); outHandle?.seekToEndOfFile()

        Thread.detachNewThread {
            var last = -1, same = 0
            while true {
                sleep(1)
                let c = currentTest
                if c == last { same += 1; if same >= testTimeout { exit(3) } } else { last = c; same = 0 }
            }
        }

        for (n, f) in files.enumerated() {
            currentTest = n
            emit("RUN\t\(f)")
            switch runOne(f, skips) {
            case .pass: emit("PASS\t\(f)\t")
            case .fail(let m): emit("FAIL\t\(f)\t\(oneLine(m, 200))")
            case .skip(let m): emit("SKIP\t\(f)\t\(oneLine(m, 80))")
            }
        }
    }
}
