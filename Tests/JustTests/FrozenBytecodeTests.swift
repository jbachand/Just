import XCTest
@testable import Just

/// The frozen corpus (Tests/Fixtures/justbc, docs/isa/README.md): `.justbc` files compiled by every release, next to
/// their sources in `src/`. Every later build must run each file itself (no fallback to the stored source) and get
/// the same transcript as running its source. This is what catches an op whose meaning changed under the same
/// number and operands, which the ISA manifest cannot see.
final class FrozenBytecodeTests: XCTestCase {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/justbc")
    }

    private func releases() throws -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fixtures.path) else { throw XCTSkip("no source tree") }
        return try fm.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.lastPathComponent != "src" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Prints, the completion value or exception, and the prints of every microtask and timer after it.
    private func transcript(_ run: (JustContext) throws -> JustValue) rethrows -> (text: String, fallbacks: Int) {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let setup = ctx.eval(source: "var __out = []; function print() { __out.push(Array.prototype.join.call(arguments, ' ')) }",
                             filename: "<setup>")
        ctx.release(setup)
        let v = try run(ctx)
        var text: String
        if v.isException {
            let e = ctx.takeException(); text = "throw " + (ctx.errorText(e) ?? "?"); ctx.release(e)
        } else {
            text = "= " + (ctx.string(of: v) ?? "?"); ctx.release(v)
        }
        _ = ctx.drainMicrotasks(); rt.drainTasks()
        let out = ctx.eval(source: "__out.join('\\n')", filename: "<out>")
        text += "\n" + (ctx.string(of: out) ?? ""); ctx.release(out)
        return (text, rt.bytecodeSourceFallbacks)
    }

    func testEveryReleaseRunsWithTheSameResults() throws {
        var checked = 0
        for dir in try releases() {
            for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                where file.pathExtension == "justbc" {
                let name = file.deletingPathExtension().lastPathComponent
                let src = fixtures.appendingPathComponent("src/\(name).js")
                let source = try String(contentsOf: src, encoding: .utf8)
                let data = try Data(contentsOf: file)
                let info = try JustBytecode.info(of: data)
                XCTAssertTrue(info.isCompatible, "\(dir.lastPathComponent)/\(name): \(String(describing: info.incompatibility))")
                let fromSource = transcript { $0.eval(source: source, filename: "\(name).js") }
                let fromFile = try transcript { try $0.eval(bytecode: data, filename: "\(name).js") }
                XCTAssertEqual(fromFile.fallbacks, 0, "\(dir.lastPathComponent)/\(name) ran from its stored source")
                XCTAssertEqual(fromFile.text, fromSource.text, "\(dir.lastPathComponent)/\(name)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 0)
    }

    /// Every op the compiler can put in a file is used by the newest release's files, except the ones listed in
    /// Tests/Fixtures/justbc/uncovered-ops.txt (runtime-only quickened forms, IR-only ops, and ops the corpus does
    /// not reach yet). A new op must be reached by the corpus or listed; a listed op that is now reached must be
    /// taken off the list.
    func testOpCoverage() throws {
        guard let newest = try releases().last else { throw XCTSkip("no releases") }
        var used = Set<UInt8>()
        for file in try FileManager.default.contentsOfDirectory(at: newest, includingPropertiesForKeys: nil)
            where file.pathExtension == "justbc" {
            let data = try Data(contentsOf: file)
            let rt = JustRuntime(); defer { rt.teardown() }
            let before = rt.heap.pointee.allCodes.count
            _ = try data.withUnsafeBytes { try JustBytecodeLoader.load($0, heap: rt.heap, register: false) }
            for i in before..<rt.heap.pointee.allCodes.count {
                let c = rt.heap.pointee.allCodes[i]
                var pc = 0
                while pc < Int(c.pointee.opCount) {
                    guard let op = JOp(rawValue: UInt8(truncatingIfNeeded: c.pointee.ops[pc])) else { break }
                    used.insert(op.rawValue)
                    pc += 1 + justOperandCount(op)
                }
            }
        }
        let listText = try String(contentsOf: fixtures.appendingPathComponent("uncovered-ops.txt"), encoding: .utf8)
        let listed = Set(listText.split(separator: "\n").map { $0.split(separator: "#")[0].trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        var missing: [String] = [], reached: [String] = []
        for raw in 0...255 {
            guard let op = JOp(rawValue: UInt8(raw)) else { continue }
            let name = "\(op)"
            if !used.contains(op.rawValue) && !listed.contains(name) { missing.append(name) }
            if used.contains(op.rawValue) && listed.contains(name) { reached.append(name) }
        }
        XCTAssertEqual(missing, [], "ops no frozen file uses: reach them in Tests/Fixtures/justbc/src or list them in uncovered-ops.txt")
        XCTAssertEqual(reached, [], "now reached by the corpus: take them off uncovered-ops.txt")
    }
}
