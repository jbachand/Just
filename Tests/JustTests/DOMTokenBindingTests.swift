import XCTest
@testable import Just

final class DOMTokenBindingTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        context.attachDocument(FakeNode.document())
    }

    override func tearDown() {
        runtime.teardown()
        context = nil
        runtime = nil
    }

    private func check(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = context.eval(source: source, filename: "dom-tokens.js")
        if result.isException {
            let exception = context.takeException()
            XCTFail(context.errorText(exception) ?? "Unknown exception", file: file, line: line)
            context.release(exception)
            return
        }
        defer { context.release(result) }
        XCTAssertEqual(context.string(of: result), expected, file: file, line: line)
    }

    func testClassListIsLiveIndexedAndIterable() {
        check("""
            const el = document.createElement("div");
            const list = el.classList;
            el.className = "a  b  a";
            const start = [list instanceof DOMTokenList, list === el.classList, list.length,
                           list[1], list.item(2), String(list), [...list].join("-"), Object.keys(list).join("-")];
            list.remove("a");
            list.add("c", "d", "c");
            list.replace("d", "b");
            const toggled = list.toggle("missing", false);
            const end = [toggled, list.value, el.getAttribute("class")];
            el.classList = "one two";
            [...start, ...end, list[1]].join(",");
            """,
            "true,true,2,b,,a  b  a,a-b,0-1,false,b c,b c,two")
    }

    func testTokenValidationIsAtomicAndBlockingSharesTheIDL() {
        check("""
            const el = document.createElement("script");
            el.className = "saved";
            const list = el.classList;
            const errors = [];
            for (const call of [
                () => list.add("extra", ""),
                () => list.replace("saved", "bad token"),
                () => list.supports("anything")
            ]) {
                try { call(); } catch (error) { errors.push(error.name); }
            }
            el.blocking = "render";
            [...errors, list.value, el.blocking === el.blocking, el.blocking.value,
             el.blocking.supports("RENDER"), el.blocking.supports("unknown")].join(",");
            """,
            "SyntaxError,InvalidCharacterError,TypeError,saved,true,render,true,false")
    }

    func testDatasetNamesAndMutations() {
        check("""
            const el = document.createElement("div");
            el.setAttribute("data-a-b", "1");
            el.setAttribute("data-x--y", "2");
            el.setAttribute("data-to-string", "3");
            el.setAttributeNS("urn:example", "p:data-hidden", "4");
            const data = el.dataset;
            const start = [data instanceof DOMStringMap, data === el.dataset, Object.keys(data).join("."),
                           data.aB, data["x-Y"], data.toString, data.hidden];
            data.userId = 8;
            data[0] = null;
            const written = [el.getAttribute("data-user-id"), el.getAttribute("data-0"), data[0]];
            const removed = delete data.aB;
            const errors = [];
            for (const key of ["bad-name", "bad name"]) {
                try { data[key] = "no"; } catch (error) { errors.push(error.name); }
            }
            const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
            svg.dataset.nodeType = "vector";
            [...start, ...written, removed, el.hasAttribute("data-a-b"), ...errors,
             svg.getAttribute("data-node-type")].join(",");
            """,
            "true,true,aB.x-Y.toString,1,2,3,,8,null,null,true,false,SyntaxError,InvalidCharacterError,vector")
    }

    func testWrappersSurviveHostSweepAndKeepDetachedElementAlive() {
        check("""
            let el = document.createElement("div");
            el.id = "holder";
            document.body.appendChild(el);
            globalThis.tokens = el.classList;
            globalThis.dataAttrs = el.dataset;
            el = null;
            "attached";
            """, "attached")
        _ = context.sweepDOMWrappers()
        check("""
            const found = document.getElementById("holder");
            document.body.removeChild(found);
            dataAttrs.activeFlag = true;
            tokens.add("active");
            [tokens === found.classList, dataAttrs === found.dataset,
             found.getAttribute("data-active-flag"), found.className].join(",");
            """, "true,true,true,active")
    }
}
