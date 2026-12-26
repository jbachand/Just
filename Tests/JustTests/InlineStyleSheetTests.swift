import XCTest
@testable import Just

final class InlineStyleSheetTests: XCTestCase {
    func testEmptyInlineStyleDrivesLiveRulesAndCascade() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        var forwarded: [String] = []
        context.styleSheetDidChange = { owner, change in
            XCTAssertEqual(owner.justLocalName, "style")
            switch change {
            case .replace(let rules): forwarded.append("replace \(rules.count)")
            case .insert(_, let index): forwarded.append("insert \(index)")
            case .delete(let index): forwarded.append("delete \(index)")
            case .disabled(let disabled): forwarded.append("disabled \(disabled)")
            case .remove: forwarded.append("remove")
            }
        }
        check(context, """
            const style = document.createElement('style');
            const wasDetached = style.sheet === null;
            document.head.appendChild(style);
            const sheet = style.sheet;
            const list = sheet.cssRules;
            const supports = '@supports (height: 100dvh) { :root { --height: 1dvh; } }';
            const firstIndex = sheet.insertRule(supports, list.length);
            const firstRule = list[0];
            const secondIndex = sheet.insertRule('.probe { content: "}"; color: green }', list.length);
            const failed = [];
            for (const [rule, index] of [['a {} b {}', 0], ['a {', 0], ['a {}', 20]]) {
                try { sheet.insertRule(rule, index); }
                catch (e) { failed.push(e.name); }
            }
            sheet.deleteRule(1);
            style.disabled = true;
            const disabled = sheet.disabled;
            sheet.disabled = false;
            wasDetached && sheet instanceof CSSStyleSheet && sheet instanceof StyleSheet && sheet.ownerNode === style &&
                sheet === style.sheet && list === sheet.cssRules && list === sheet.rules && list instanceof CSSRuleList &&
                list.length === 1 && list[0] === firstRule && list.item(0) === firstRule && list.item(1) === null &&
                firstRule instanceof CSSRule && firstRule.cssText === '@supports (height: 100dvh) {\\n  :root { --height: 1dvh; }\\n}' && firstRule.type === 12 &&
                firstIndex === 0 && secondIndex === 1 && style.textContent === '' && disabled && !style.disabled &&
                failed.join(',') === 'SyntaxError,SyntaxError,IndexSizeError'
            """)
        XCTAssertEqual(forwarded, ["replace 1", "insert 1", "delete 1", "disabled true", "disabled false"])
    }

    func testTextAndConnectionCreateNewStyleSheets() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        check(context, """
            const style = document.createElement('style');
            style.type = 'text/example';
            document.head.append(style);
            const unsupported = style.sheet === null;
            style.type = 'TEXT/CSS';
            style.textContent = '.old { color: red }';
            const oldSheet = style.sheet;
            oldSheet.insertRule('.injected { color: green }');
            const stayedText = style.textContent === '.old { color: red }';
            style.firstChild.data = '.new { color: blue }';
            const newSheet = style.sheet;
            style.remove();
            const detached = style.sheet === null && newSheet.ownerNode === null;
            document.head.append(style);
            unsupported && stayedText && detached && oldSheet !== newSheet && oldSheet.ownerNode === null &&
                oldSheet.cssRules.length === 2 && style.sheet !== newSheet && style.sheet.cssRules.length === 1 &&
                style.sheet.cssRules[0].cssText === '.new { color: blue; }'
            """)
    }

    func testConstructedSheetUpdatesDocumentAndTwoShadowScopes() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        var snapshots: [String: [JustAdoptedSheetSnapshot]] = [:]
        context.adoptedStyleSheetsDidChange = { target, sheets in
            let scope = target.justKind == .document ? "document" : target.justShadowHost?.justLocalName ?? ""
            snapshots[scope] = sheets
        }
        check(context, """
            const sheet = new CSSStyleSheet({ media: 'screen' });
            sheet.replaceSync("@import 'ignored.css'; .target { color: red }");
            const body = document.body;
            const firstHost = document.createElement('div'); body.append(firstHost);
            const secondHost = document.createElement('span'); body.append(secondHost);
            const first = firstHost.attachShadow({ mode: 'open' });
            const second = secondHost.attachShadow({ mode: 'open' });
            const live = document.adoptedStyleSheets;
            document.adoptedStyleSheets = [sheet];
            first.adoptedStyleSheets.push(sheet);
            second.adoptedStyleSheets[0] = sheet;
            sheet.insertRule('.target { color: green }', 1);
            sheet.ownerNode === null && sheet.cssRules.length === 2 &&
                sheet.cssRules[0].cssText === '.target { color: red; }' &&
                Array.isArray(live) && document.adoptedStyleSheets === live &&
                live[0] === sheet && first.adoptedStyleSheets[0] === sheet &&
                Reflect.set(live, '5', sheet) === false && Reflect.preventExtensions(live) === false
            """)
        for scope in ["document", "div", "span"] {
            XCTAssertEqual(snapshots[scope]?.first?.rules, [".target { color: red }", ".target { color: green }"])
            XCTAssertEqual(snapshots[scope]?.first?.media, "screen")
        }
        check(context, """
            globalThis.replacedWithSelf = false;
            const pending = sheet.replace('.target { color: blue }');
            pending.then(value => { globalThis.replacedWithSelf = value === sheet; });
            let prevented = false;
            try { sheet.deleteRule(0); } catch (error) { prevented = error.name === 'NotAllowedError'; }
            prevented && sheet.cssRules.length === 2
            """)
        runtime.drainMicrotasks()
        check(context, """
            first.adoptedStyleSheets.pop();
            sheet.disabled = true;
            sheet.disabled = false;
            replacedWithSelf && sheet.cssRules.length === 1 && second.adoptedStyleSheets[0] === sheet
            """)
        XCTAssertEqual(snapshots["document"]?.first?.rules, [".target { color: blue }"])
        XCTAssertEqual(snapshots["div"]?.count, 0)
        XCTAssertEqual(snapshots["span"]?.first?.rules, [".target { color: blue }"])
    }

    func testAdoptedSheetsRejectInlineForeignAndNonStyleSheetValues() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        check(context, """
            const sheet = new CSSStyleSheet();
            const inline = document.createElement('style'); document.head.append(inline);
            const foreign = document.implementation.createHTMLDocument('');
            const host = document.createElement('div'); document.body.append(host);
            const root = host.attachShadow({ mode: 'open' });
            root.adoptedStyleSheets = [sheet];
            document.adoptedStyleSheets = [sheet];
            const denied = [];
            for (const operation of [
                () => { foreign.adoptedStyleSheets = [sheet]; },
                () => { document.adoptedStyleSheets.push(inline.sheet); },
                () => { document.adoptedStyleSheets = [sheet, {}]; },
                () => { inline.sheet.replaceSync('.target { color: red }'); },
                () => { sheet.insertRule("@import 'ignored.css'"); },
                () => { document.adoptedStyleSheets.length = 2.5; }
            ]) {
                try { operation(); } catch (error) { denied.push(error.name); }
            }
            const wasAtomic = document.adoptedStyleSheets.length === 1 && document.adoptedStyleSheets[0] === sheet;
            foreign.adoptNode(host);
            wasAtomic && root.adoptedStyleSheets.length === 0 &&
                denied.join() === 'NotAllowedError,NotAllowedError,TypeError,NotAllowedError,SyntaxError,RangeError'
            """)
    }

    private func check(_ context: JustContext, _ code: String, line: UInt = #line) {
        let result = context.eval(source: code, filename: "stylesheet.js")
        defer { context.release(result) }
        if result.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "Style-sheet script threw", line: line)
            return
        }
        XCTAssertTrue(context.toBool(result), line: line)
    }
}
