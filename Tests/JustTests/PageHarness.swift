// PageHarness.swift — a small page for tests: a window-scope context with a fake document, a watchdog, and a tally
// for table-driven groups. Every case of a group is (name, JS expression that must evaluate to `true`).
//
// The page: a JustContext with globalScope = .window and a FakeNode document (html/head/body, CoreDOMTests) attached.
// With `poison: true` the runtime runs with JustOptions.poisonFreed: a use-after-free crashes at the first touch.
//
// Known failures: a case that needs an API Just lacks is listed in its group's `known` map (case name -> the missing
// API). It is still run; a known failure that starts passing is printed ("NOW PASSES") so the list can shrink.
// Each group prints one tally line: "PAGE-CASES <group>: <pass> pass, <known> known-failure, <fail> fail".

import XCTest
@testable import Just

/// One page: runtime + window context + document, with a watchdog so a hang fails instead of spinning.
final class PageHarness {
    let rt: JustRuntime
    let ctx: JustContext
    let doc: FakeNode?
    let clock = JustManualClock(now: 1000)
    private var deadline = Date.distantFuture

    init(document: Bool = true, poison: Bool = false, timers: Bool = false) {
        var o = JustOptions(); o.globalScope = .window; o.poisonFreed = poison
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        if document { let d = FakeNode.document(); ctx.attachDocument(d); doc = d } else { doc = nil }
        rt.interruptHook = { [unowned self] in Date() > self.deadline }
        if timers { rt.clock = clock; ctx.installTimers() }
    }
    deinit { if !rt.isTornDown { rt.teardown() } }

    /// Evaluates `js`; ok when the completion value is the boolean `true`. The detail is the value or the exception.
    func check(_ js: String, filename: String = "<page>", in context: JustContext? = nil) -> (ok: Bool, detail: String) {
        let c = context ?? ctx
        deadline = Date().addingTimeInterval(20)
        defer { deadline = .distantFuture }
        c.resetGlobalLexicals()     // each case is its own page
        let v = c.eval(source: js, filename: filename)
        defer { c.release(v); if !v.isException { rt.drainMicrotasks() } }
        if v.isException {
            let e = c.takeException(); defer { c.release(e) }
            return (false, "threw " + (c.string(of: e) ?? "?"))
        }
        let ok = v.isBool && c.toBool(v)
        return (ok, c.string(of: v) ?? "?")
    }

    /// Runs a statement whose result does not matter (setup); fails the test on an exception.
    func run(_ js: String, file: StaticString = #filePath, line: UInt = #line) {
        let v = ctx.eval(source: js, filename: "<page-setup>")
        if v.isException {
            let e = ctx.takeException()
            XCTFail("setup threw \(ctx.string(of: e) ?? "?")", file: file, line: line)
            ctx.release(e)
        }
        ctx.release(v)
    }

    /// Microtasks, then due timers / tasks until idle (the manual clock jumps to each deadline).
    func settle() {
        rt.drainMicrotasks()
        rt.runLoop()
        rt.drainMicrotasks()
    }
}

/// Per-group tally + the known-failure bookkeeping.
struct PageHarnessTally {
    let group: String
    let known: [String: String]
    var pass = 0, knownFail = 0, fail = 0
    var nowPasses: [String] = []

    init(_ group: String, known: [String: String] = [:]) { self.group = group; self.known = known }

    mutating func record(_ name: String, _ r: (ok: Bool, detail: String), file: StaticString = #filePath, line: UInt = #line) {
        seen.insert(name)
        if let missing = known[name] {
            if r.ok { pass += 1; nowPasses.append(name); print("PAGE-CASES \(group): NOW PASSES (drop from known): \(name)") }
            else { knownFail += 1; print("PAGE-CASES \(group): known failure [\(missing)]: \(name) -> \(r.detail)") }
            return
        }
        if r.ok { pass += 1 } else { fail += 1; XCTFail("\(group): \(name) -> \(r.detail)", file: file, line: line) }
    }

    /// Runs `cases` on `page`.
    mutating func run(_ cases: [(String, String)], on page: PageHarness, filename: String = "<page>",
                      file: StaticString = #filePath, line: UInt = #line) {
        for (name, js) in cases { record(name, page.check(js, filename: filename), file: file, line: line) }
    }

    func finish(file: StaticString = #filePath, line: UInt = #line) {
        print("PAGE-CASES \(group): \(pass) pass, \(knownFail) known-failure, \(fail) fail")
        for k in known.keys where !seen.contains(k) {
            XCTFail("\(group): known-failure entry names no case: \(k)", file: file, line: line)
        }
    }
    private var seen: Set<String> = []
}
