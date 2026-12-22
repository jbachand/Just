import XCTest
@testable import Just

final class SlotElementTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var document: FakeNode!
    private var host: FakeNode!

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        document = FakeNode.document()
        context.attachDocument(document)
        host = document.el("div")
        document.kids[0].kids[1].justInsertChild(host, before: nil)
        define("host", host)
    }

    override func tearDown() {
        context = nil
        runtime.teardown()
        runtime = nil
    }

    private func define(_ name: String, _ node: FakeNode) {
        let value = context.wrap(node)
        defer { context.release(value) }
        context.set(context.global, name, value)
    }

    private func check(_ expression: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let value = context.eval(source: "String(\(expression))", filename: "slot-element.js")
        if context.hasException {
            XCTFail(justExceptionText(runtime.heap), file: file, line: line)
            return
        }
        defer { context.release(value) }
        XCTAssertEqual(context.string(of: value), expected, file: file, line: line)
    }

    private func root(open: Bool = true) -> FakeNode {
        host.justAttachShadow(JustShadowOptions(open: open)) as! FakeNode
    }

    private func makeNode(_ kind: JustHostNodeKind, data: String) -> FakeNode {
        let node = FakeNode(kind)
        node.doc = document
        node.justData = data
        return node
    }

    func testSlotBrandReflectionAndDetachedFallback() {
        check("""
            (() => {
              const slot = document.createElement('slot');
              slot.name = 'target';
              const child = document.createElement('em');
              child.slot = 'outer';
              slot.appendChild(child);
              return [slot instanceof HTMLSlotElement, slot.getAttribute('name'), child.getAttribute('slot'),
                      slot.assignedNodes().length, slot.assignedElements({flatten:true}).length].join('|');
            })()
            """, "true|target|outer|0|0")
    }

    func testDirectDistributionOrderElementsAndSnapshots() {
        let shadow = root()
        let slot = document.el("slot")
        let text = makeNode(.text, data: "first")
        let strong = document.el("strong")
        shadow.justInsertChild(slot, before: nil)
        host.justInsertChild(text, before: nil)
        host.justInsertChild(strong, before: nil)
        text.assignedSlot = slot
        strong.assignedSlot = slot
        define("target", slot)
        define("text", text)
        define("strong", strong)
        check("""
            (() => {
              const original = target.assignedNodes();
              const elements = target.assignedElements({flatten:true});
              const same = original[0] === text && original[1] === strong && elements[0] === strong;
              original.pop();
              return [Array.isArray(original),same,target.assignedNodes().length,text.assignedSlot === target,
                      strong.assignedSlot === target].join('|');
            })()
            """, "true|true|2|true|true")
    }

    func testNestedFallbackFlatteningAndClosedAssignedSlot() {
        let shadow = root(open: false)
        let outer = document.el("slot")
        let inner = document.el("slot")
        let fallback = makeNode(.text, data: "fallback")
        let comment = makeNode(.comment, data: "ignored")
        let aside = document.el("aside")
        let strong = document.el("strong")
        shadow.justInsertChild(outer, before: nil)
        outer.justInsertChild(inner, before: nil)
        outer.justInsertChild(comment, before: nil)
        outer.justInsertChild(aside, before: nil)
        inner.justInsertChild(fallback, before: nil)
        host.justInsertChild(strong, before: nil)
        define("outer", outer)
        define("strong", strong)
        check("outer.assignedNodes().length", "0")
        check("outer.assignedNodes({flatten:true}).map(n => n.nodeName + ':' + (n.data || '')).join('|')",
              "#text:fallback|ASIDE:")
        strong.assignedSlot = inner
        check("outer.assignedElements({flatten:true}).map(n => n.localName).join(',')", "strong,aside")
        check("strong.assignedSlot === null", "true")
    }
}
