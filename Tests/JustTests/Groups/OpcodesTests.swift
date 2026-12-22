// OpcodesTests.swift: TEST-03. XCTest entry for the opcode groups: every group on a fresh runtime (torn down
// after), no failure outside the known-failures list, and every listed known failure still failing.
//
//   xcrun xctest -XCTest JustTests.OpcodesTests .build/debug/JustTests.xctest

import XCTest
@testable import Just

final class OpcodesTests: XCTestCase {
    func testOpcodeGroups() {
        setvbuf(stdout, nil, _IONBF, 0)
        var pass = 0, fail = 0
        var failures: [String] = []
        JustOpcodeGroups.knownHit = [:]
        let done = expectation(description: "opcodes")
        let thread = Thread {
            for (name, fn) in JustOpcodeGroups.groups() {
                var runner = JustTestRunner()
                JustTestRunner.currentLabel = name
                fn(&runner)
                JustTestRunner.cleanupSharedContext()
                pass += runner.passCount
                fail += runner.failCount
                failures.append(contentsOf: runner.errors.map { "[\(name)] \($0)" })
            }
            done.fulfill()
        }
        thread.stackSize = 32 << 20
        thread.start()
        wait(for: [done], timeout: 600)
        let known = JustOpcodeGroups.knownFailures.values.reduce(0) { $0 + $1.count }
        print("Just Opcodes: \(pass) passed, \(fail) failed, \(known) known failures")
        for f in failures { print("  \(f)") }
        XCTAssertEqual(fail, 0, failures.prefix(20).joined(separator: "\n"))
        for (group, lines) in JustOpcodeGroups.knownFailures {
            let hit = Set(JustOpcodeGroups.knownHit[group] ?? [])
            for line in lines where !hit.contains(line) {
                XCTFail("[\(group)] known failure now passes (remove it from the list): \(line)")
            }
        }
    }

    /// TEST-03 fix: a RegExp literal is made by RegExpCreate, so it has an own writable `lastIndex` = 0.
    func testRegExpLiteralOwnLastIndex() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        defer { rt.teardown() }
        func str(_ code: String) -> String {
            let r = ctx.eval(source: code, filename: "<t>", kind: .global)
            defer { ctx.release(r) }
            if r.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
            return ctx.string(of: r) ?? "?"
        }
        XCTAssertEqual(str("'lastIndex' in /a/"), "true")
        XCTAssertEqual(str("Object.getOwnPropertyNames(/a/g).join()"), "lastIndex")
        XCTAssertEqual(str("var d = Object.getOwnPropertyDescriptor(/a/, 'lastIndex'); [d.value, d.writable, d.enumerable, d.configurable].join()"),
                       "0,true,false,false")
        XCTAssertEqual(str("var re = /b/g; re.exec('abc'); re.lastIndex"), "2")
        XCTAssertEqual(str("/a/gi.flags + /x/y.sticky + /c/.source"), "gitruec")
        XCTAssertEqual(str("function f() { return /a/; } f() !== f()"), "true")
        XCTAssertEqual(str("try { new Function('return /(/')(); 'no' } catch (e) { e.name }"), "SyntaxError")
    }
}
