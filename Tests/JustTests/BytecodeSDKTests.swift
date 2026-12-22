import XCTest
@testable import Just

/// AOT proof on real third-party web SDKs (docs/JUST_BYTECODE.md "Proof"; bench/just/aot/sdk_check.sh runs it).
/// The SDK bundles are not in the repository: point `JUST_AOT_SDK_DIR` at a folder of classic-script builds
/// (`lodash.min.js`, `posthog.array.full.js`, ...). For each file the test compiles it ahead of time, then loads it
/// twice in fresh window-scoped runtimes, once from source and once from the bytecode file, and requires the same
/// transcript from both: the script's completion value or exception, the shape of everything it put on the global
/// (names, types, arities, the text of every function), the driver's output (bench/just/aot/drivers/<name>.driver.js,
/// run after the SDK with virtual time for its timers) and the console.
final class BytecodeSDKTests: XCTestCase {

    private struct Transcript: Equatable { var text: String; var loadMs: Double }

    private static let probe = """
        (function () {
          var before = globalThis.__aotBefore, seen = new Set(), nodes = 0, h = 5381, lines = [];
          function mix(s) { for (var i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) | 0; }
          function walk(path, v, depth) {
            if (nodes++ > 20000) return;
            var t = typeof v, line = path + ' ' + t;
            if (t == 'function') { var src = Function.prototype.toString.call(v); line += ' ' + v.length + ' ' + v.name + ' ' + src.length; mix(src); }
            else if (t != 'object' || v === null) line += ' ' + String(v).slice(0, 80);
            // Random ids and timestamps an SDK stores at load differ between any two runs.
            line = line.replace(/[0-9a-fA-F]{8}-[0-9a-fA-F-]{20,}/g, '<id>').replace(/[0-9]{9,}/g, '<n>');
            mix(line); if (lines.length < 60) lines.push(line);
            if (globalThis.__aotAll) globalThis.__aotAll.push(line);
            if ((t != 'object' && t != 'function') || v === null || seen.has(v) || depth >= 4) return;
            seen.add(v);
            var names = Object.getOwnPropertyNames(v);
            for (var i = 0; i < names.length; i++) {
              var d = Object.getOwnPropertyDescriptor(v, names[i]);
              if (!d) continue;
              if ('value' in d) walk(path + '.' + names[i], d.value, depth + 1);
              else { mix(path + '.' + names[i] + ' accessor ' + typeof d.get + typeof d.set); nodes++; }
            }
            var p = Object.getPrototypeOf(v);
            if (p && p !== Object.prototype && p !== Function.prototype && p !== Array.prototype) walk(path + '.__proto__', p, depth + 1);
          }
          var added = Object.getOwnPropertyNames(globalThis).filter(function (k) { return !before.has(k) && k != '__aotBefore'; });
          for (var i = 0; i < added.length; i++) walk(added[i], globalThis[added[i]], 0);
          return 'globals ' + added.join(',') + '\\nnodes ' + nodes + ' hash ' + (h >>> 0).toString(16) + '\\n' + lines.join('\\n');
        })()
        """

    /// Timestamps, random ids and durations differ between any two runs: long digit / hex runs are not compared.
    private static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "[0-9a-fA-F]{8}-[0-9a-fA-F-]{20,}", with: "<id>", options: .regularExpression)
         .replacingOccurrences(of: "[0-9]{9,}", with: "<n>", options: .regularExpression)
    }

    private func transcript(prerequisites: [(source: String, bytecode: Data, name: String)], source: String, bytecode: Data?,
                            name: String, driver: String?) -> Transcript {
        var o = JustOptions()
        o.globalScope = .window
        let rt = JustRuntime(options: o)
        defer { rt.teardown() }
        let clock = JustManualClock(now: 1000)
        rt.clock = clock
        let ctx = rt.newContext()
        var lines: [String] = []
        ctx.consoleSink = { m in lines.append("console.\(m.level.rawValue) \(m.text)") }
        rt.onError = { e in lines.append("uncaught \(ctx.string(of: e) ?? "?")") }
        ctx.registerNativeFunction("out", length: 1) { c, _, args in
            lines.append("out \(args.first.flatMap { c.string(of: $0) } ?? "")"); return .undefined
        }
        func text(_ v: JustValue) -> String {
            defer { ctx.release(v) }
            guard v.isException else { return ctx.string(of: v) ?? "?" }
            let e = ctx.takeException(); defer { ctx.release(e) }
            let st = ctx.get(e, "stack"); defer { ctx.release(st) }
            return "!" + (ctx.string(of: e) ?? "?") + "\n" + (ctx.string(of: st) ?? "")
        }
        func load(_ src: String, _ bc: Data?, _ n: String) -> (String, Double) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let v: JustValue
            if let bc { do { v = try ctx.eval(bytecode: bc) } catch { return ("load error: \(error)", 0) } }
            else { v = ctx.eval(source: src, filename: n) }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            return (text(v), ms)
        }
        for p in prerequisites { lines.append("requires \(p.name): " + load(p.source, bytecode == nil ? nil : p.bytecode, p.name).0) }
        ctx.release(ctx.eval(source: "globalThis.__aotBefore = new Set(Object.getOwnPropertyNames(globalThis)); 0", filename: "<before>"))
        let (result, ms) = load(source, bytecode, name)
        lines.append("result " + result)
        let dump = ProcessInfo.processInfo.environment["JUST_AOT_DUMP"]
        if dump != nil { ctx.release(ctx.eval(source: "globalThis.__aotAll = []; 0", filename: "<dump>")) }
        lines.append(text(ctx.eval(source: Self.probe, filename: "<probe>")))
        if dump != nil { lines.append(text(ctx.eval(source: "var __a = __aotAll.join('\\n'); delete globalThis.__aotAll; __a", filename: "<dump>"))) }
        if let driver {
            lines.append("driver " + text(ctx.eval(source: driver, filename: "driver.js")))
            ctx.drainMicrotasks()
            _ = rt.runLoop(until: .deadline(clock.now + 10_000))
            ctx.drainMicrotasks()
        }
        return Transcript(text: Self.normalize(lines.joined(separator: "\n")), loadMs: ms)
    }

    func testRealSDKs() throws {
        guard let dir = ProcessInfo.processInfo.environment["JUST_AOT_SDK_DIR"] else { throw XCTSkip("set JUST_AOT_SDK_DIR to a folder of SDK builds") }
        let fm = FileManager.default
        let drivers = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("bench/just/aot/drivers")
        let files = try fm.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".js") }.sorted()
        XCTAssertFalse(files.isEmpty, "no .js files in \(dir)")
        var compiled: [String: (source: String, bytecode: Data)] = [:]
        var compileMs: [String: Double] = [:]
        for f in files {
            let src = try String(contentsOfFile: dir + "/" + f, encoding: .utf8)
            let t0 = DispatchTime.now().uptimeNanoseconds
            do {
                compiled[f] = (src, try JustBytecode.compile(source: src, options: .init(filename: "https://cdn.test/" + f)))
            } catch { XCTFail("\(f): \(error)"); continue }
            compileMs[f] = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        }
        var report = "| SDK | source | bytecode | functions | load from source | load from bytecode | speedup | same results |\n|---|---|---|---|---|---|---|---|\n"
        let showTranscripts = ProcessInfo.processInfo.environment["JUST_AOT_SHOW"] != nil
        for f in files {
            guard let c = compiled[f] else { continue }
            let key = String(f.split(separator: ".")[0])
            let driver = try? String(contentsOf: drivers.appendingPathComponent(key + ".driver.js"), encoding: .utf8)
            var pre: [(source: String, bytecode: Data, name: String)] = []
            if let driver, let line = driver.split(separator: "\n").first(where: { $0.hasPrefix("// requires: ") }) {
                for n in line.dropFirst("// requires: ".count).split(separator: " ") {
                    guard let p = compiled[String(n)] else { XCTFail("\(f): prerequisite \(n) is not in \(dir)"); continue }
                    pre.append((p.source, p.bytecode, String(n)))
                }
            }
            let name = "https://cdn.test/" + f
            let a = transcript(prerequisites: pre, source: c.source, bytecode: nil, name: name, driver: driver)
            let b = transcript(prerequisites: pre, source: c.source, bytecode: c.bytecode, name: name, driver: driver)
            if let d = ProcessInfo.processInfo.environment["JUST_AOT_DUMP"], a.text != b.text {
                try? a.text.write(toFile: d + "/" + f + ".source.txt", atomically: true, encoding: .utf8)
                try? b.text.write(toFile: d + "/" + f + ".bytecode.txt", atomically: true, encoding: .utf8)
            }
            XCTAssertEqual(a.text, b.text, "\(f): source and bytecode runs differ")
            XCTAssertFalse(b.text.contains("load error"), "\(f): \(b.text)")
            if showTranscripts { print("=== \(f)\n\(b.text)\n") }
            // Load time: best of 7 fresh runtimes each (the SDK's own top-level code runs in both).
            var bestS = a.loadMs, bestB = b.loadMs
            for _ in 0..<6 {
                bestS = min(bestS, transcript(prerequisites: pre, source: c.source, bytecode: nil, name: name, driver: nil).loadMs)
                bestB = min(bestB, transcript(prerequisites: pre, source: c.source, bytecode: c.bytecode, name: name, driver: nil).loadMs)
            }
            let i = try JustBytecode.info(of: c.bytecode)
            report += "| \(f) | \(c.source.utf8.count) | \(c.bytecode.count) | \(i.functionCount) | \(String(format: "%.2f", bestS)) ms | \(String(format: "%.2f", bestB)) ms | \(String(format: "%.1f", bestS / max(bestB, 0.001)))x | \(a.text == b.text ? "yes" : "NO") |\n"
        }
        print(report)
        if let out = ProcessInfo.processInfo.environment["JUST_AOT_REPORT"] { try report.write(toFile: out, atomically: true, encoding: .utf8) }
    }
}
