import XCTest
import Foundation
import Just

/// Cost of the `JustLiveTree` reads a renderer makes per node (ns per call), on a saved page.
/// Skipped unless `JUST_LIVETREE_BENCH=<path to an .html file>`; run with `swift test -c release --filter LiveTreeBench`.
/// Prints one line per read, alone and inside one outer `withLock` (the recursive re-lock), and with a second thread
/// reading the same tree (lock contention).
final class LiveTreeBenchTests: XCTestCase {

    func testReadCosts() throws {
        guard let path = ProcessInfo.processInfo.environment["JUST_LIVETREE_BENCH"] else { throw XCTSkip("JUST_LIVETREE_BENCH not set") }
        let html = try String(contentsOfFile: path, encoding: .utf8)
        let t = JustLiveTree()
        let t0 = CFAbsoluteTimeGetCurrent()
        let doc = t.parseDocument(html)
        FileHandle.standardError.write((String(format: "[LiveTreeBench] parse %.1f ms, %d nodes", (CFAbsoluteTimeGetCurrent() - t0) * 1000, t.liveNodeCount) + "\n").data(using: .utf8)!)

        // Every node, pre-order, by an explicit stack.
        var nodes: [JustLiveID] = []
        var stack = [doc]
        while let n = stack.popLast() { nodes.append(n); stack.append(contentsOf: t.children(n).reversed()) }
        let elements = nodes.filter { t.nodeType($0) == .element }
        FileHandle.standardError.write(("[LiveTreeBench] \(nodes.count) nodes, \(elements.count) elements" + "\n").data(using: .utf8)!)

        func bench(_ name: String, _ over: [JustLiveID], _ body: (JustLiveID) -> Int) {
            var sink = 0
            for n in over.prefix(200) { sink &+= body(n) }      // warm caches
            let rounds = 5
            let a = CFAbsoluteTimeGetCurrent()
            for _ in 0..<rounds { for n in over { sink &+= body(n) } }
            let alone = (CFAbsoluteTimeGetCurrent() - a) * 1e9 / Double(rounds * over.count)
            let b = CFAbsoluteTimeGetCurrent()
            t.withLock { for _ in 0..<rounds { for n in over { sink &+= body(n) } } }
            let locked = (CFAbsoluteTimeGetCurrent() - b) * 1e9 / Double(rounds * over.count)
            FileHandle.standardError.write(("[LiveTreeBench] " + name.padding(toLength: 22, withPad: " ", startingAt: 0)
                + String(format: " %7.1f ns/call  %7.1f ns inside withLock  (%d)\n", alone, locked, sink & 1)).data(using: .utf8)!)
        }
        bench("nodeType", nodes) { Int(t.nodeType($0).rawValue) }
        bench("localName", elements) { t.localName($0)?.utf8.count ?? 0 }
        bench("lowercasedLocalName", elements) { t.lowercasedLocalName($0)?.utf8.count ?? 0 }
        bench("parent", nodes) { t.parent($0).map { Int($0.index) } ?? 0 }
        bench("linkedParent", nodes) { t.linkedParent($0).map { Int($0.index) } ?? 0 }
        bench("children", nodes) { t.children($0).count }
        bench("linkedChildren", nodes) { t.linkedChildren($0).count }
        bench("firstChild+next", nodes) { n in
            var k = 0, c = t.firstChild(n)
            while let x = c { k += 1; c = t.nextSibling(x) }
            return k
        }
        bench("idAttribute", elements) { t.idAttribute($0)?.utf8.count ?? 0 }
        bench("attribute(class)", elements) { t.attribute($0, "class")?.utf8.count ?? 0 }
        bench("attributes", elements) { t.attributes($0).count }
        bench("classNames", elements) { t.classNames($0).count }
        bench("hasClass", elements) { t.hasClass($0, "mw-body") ? 1 : 0 }
        bench("data", nodes) { t.data($0)?.utf8.count ?? 0 }
        bench("flatTreeChildren", nodes) { t.flatTreeChildren($0).count }

        // Contention: another thread reads the tree in a loop meanwhile.
        let stop = Atomicish()
        let done = Atomicish()
        let otherCalls = Counterish()
        let other = Thread {
            while !stop.isSet {
                var k = 0
                for n in elements.prefix(2000) { k &+= t.localName(n)?.utf8.count ?? 0 }
                otherCalls.add(2000 + (k & 0))
            }
            done.set()
        }
        other.start()
        let c0 = CFAbsoluteTimeGetCurrent()
        bench("localName (contended)", elements) { t.localName($0)?.utf8.count ?? 0 }
        bench("nodeType (contended)", nodes) { Int(t.nodeType($0).rawValue) }
        let secs = CFAbsoluteTimeGetCurrent() - c0
        stop.set()
        while !done.isSet { usleep(100) }
        FileHandle.standardError.write(String(format: "[LiveTreeBench] other thread meanwhile: %.1f ns/call\n",
                                              secs * 1e9 / Double(max(1, otherCalls.value)))
            .data(using: .utf8)!)
    }
}

private final class Counterish: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add(_ k: Int) { lock.lock(); n += k; lock.unlock() }
}

private final class Atomicish: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
