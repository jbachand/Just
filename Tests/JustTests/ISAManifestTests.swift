import XCTest
@testable import Just

/// The ISA manifest (docs/isa/JUST_ISA.txt, Scripts/just_isa.py) is read from the Swift sources as text. These tests
/// hold it to the compiled engine: every op number, name and operand count, and the predefined atom count, as the
/// running code sees them. And the manifest must be current and its version must follow the bump rules.
final class ISAManifestTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func manifest() throws -> [String] {
        let url = root.appendingPathComponent("docs/isa/JUST_ISA.txt")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no source tree") }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func testOpsMatchTheEngine() throws {
        var listed: [String] = []
        for line in try manifest() where line.hasPrefix("ops|") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false)
            listed.append("\(f[2].split(separator: " ")[0]) \(f[1]) \(f[2].split(separator: " ")[1])")
        }
        var engine: [String] = []
        for raw in 0...255 {
            guard let op = JOp(rawValue: UInt8(raw)) else { continue }
            engine.append("\(raw) \(op) operands=\(justOperandCount(op))")
        }
        XCTAssertEqual(listed, engine, "docs/isa/JUST_ISA.txt disagrees with JOp: run Scripts/just_isa.py")
    }

    func testAtomCountMatchesTheEngine() throws {
        let line = try manifest().first { $0.hasPrefix("atoms|count|") }
        XCTAssertEqual(line?.split(separator: "|")[2], Substring(String(justPredefinedAtomCount)))
    }

    func testManifestIsCurrentAndVersioned() throws {
        let script = root.appendingPathComponent("Scripts/just_isa.py").path
        guard FileManager.default.isExecutableFile(atPath: script) else { throw XCTSkip("no source tree") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", script, "--check"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run(); p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(p.terminationStatus, 0, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
