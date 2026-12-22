import XCTest
@testable import Just

private nonisolated final class AttributeHostNode: JustHostNode {
    let justKind = JustHostNodeKind.element
    let justLocalName = "canvas"
    let justNamespaceURI: String? = justHTMLNamespace
    var justData = ""
    var justParent: JustHostNode? { nil }
    var justFirstChild: JustHostNode? { nil }
    var justNextSibling: JustHostNode? { nil }
    var justOwnerDocument: JustHostNode? { nil }
    var width = "162"
    var lookups = 0
    var enumerations = 0

    var justAttributes: [JustHostAttribute] {
        enumerations += 1
        return [JustHostAttribute("width", width), JustHostAttribute(namespaceURI: "urn:regression", prefix: "x",
                                                                    localName: "width", value: "9")]
    }

    func justAttribute(namespaceURI: String?, localName: String) -> JustHostAttribute? {
        lookups += 1
        guard localName == "width" else { return nil }
        switch namespaceURI {
        case nil: return JustHostAttribute("width", width)
        case "urn:regression": return JustHostAttribute(namespaceURI: namespaceURI, prefix: "x", localName: localName, value: "9")
        default: return nil
        }
    }

    func justInsertChild(_ child: JustHostNode, before ref: JustHostNode?) {}
    func justRemoveChild(_ child: JustHostNode) {}
}

final class ReflectedAttributeLookupTests: XCTestCase {
    func testReflectedAndNamespaceReadsUseExpandedNameLookup() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let canvas = AttributeHostNode()
        context.set(context.global, "target", context.wrap(canvas))
        let before = canvas.enumerations
        let value = context.eval(source: """
            [target.width, target.height, target.getAttributeNS('urn:regression', 'width'),
             target.hasAttributeNS('', 'width')].join('|')
            """, filename: "reflected-attributes.js")
        defer { context.release(value) }
        XCTAssertEqual(context.string(of: value), "162|150|9|true")
        XCTAssertEqual(canvas.lookups, 4)
        XCTAssertEqual(canvas.enumerations, before)

        canvas.width = "72"
        let updated = context.eval(source: "String(target.width)", filename: "reflected-attributes.js")
        defer { context.release(updated) }
        XCTAssertEqual(context.string(of: updated), "72")
        XCTAssertEqual(canvas.enumerations, before)
    }
}
