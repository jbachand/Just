import XCTest
@testable import Just

final class TextControlSelectionTests: XCTestCase {
    private func check(_ page: PageHarness, _ source: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testTextTypesDirectionAndNullableOffsets() {
        let page = PageHarness()
        check(page, """
            var field = document.createElement('input');
            var ok = field.selectionStart === 0 && field.selectionEnd === 0 && field.selectionDirection === 'none';
            for (const type of ['text','search','tel','url','password']) {
                field.type = type;
                field.value = 'Ab😀\u{200D}cd';
                field.setSelectionRange(2, 5, 'backward');
                ok &&= field.selectionStart === 2 && field.selectionEnd === 5 && field.selectionDirection === 'backward';
                field.selectionStart = 6;
                ok &&= field.selectionStart === 6 && field.selectionEnd === 6 && field.selectionDirection === 'backward';
                field.selectionEnd = null;
                ok &&= field.selectionStart === 0 && field.selectionEnd === 0;
                field.setSelectionRange(-1, -1, 'invalid');
                ok &&= field.selectionStart === 7 && field.selectionEnd === 7 && field.selectionDirection === 'none';
                field.select();
                ok &&= field.selectionStart === 0 && field.selectionEnd === 7;
            }
            for (const type of ['email','number','date','button','checkbox','range','file','color']) {
                field.type = type;
                ok &&= field.selectionStart === null && field.selectionEnd === null && field.selectionDirection === null;
                for (const operation of [() => field.selectionStart = 0, () => field.selectionEnd = 0,
                    () => field.selectionDirection = 'forward', () => field.setSelectionRange(0, 1),
                    () => field.setRangeText('x')]) {
                    try { operation(); ok = false; } catch (e) { ok &&= e.name === 'InvalidStateError'; }
                }
                field.select();
            }
            ok
            """)
    }

    func testReplacementModesAndSplitSurrogate() {
        let page = PageHarness()
        check(page, #"""
            var a = document.createElement('textarea'), ok = true;
            for (const [mode, start, end] of [['select',2,4],['start',2,2],['end',4,4],['preserve',1,5]]) {
                a.value = 'abcdef';
                a.setSelectionRange(1, 6, 'backward');
                a.setRangeText('XY', 2, 5, mode);
                ok &&= a.value === 'abXYf' && a.selectionStart === start && a.selectionEnd === end
                    && a.selectionDirection === 'none';
            }
            a.value = 'A😀B';
            a.setSelectionRange(2, 3);
            a.setRangeText('x');
            ok &&= a.value.length === 4 && a.value.charCodeAt(1) === 0xD83D
                && a.value.charAt(2) === 'x' && a.value.charAt(3) === 'B';
            a.value = 'x\uDFFFz';
            ok &&= a.value.length === 3 && a.value.charCodeAt(1) === 0xDFFF;
            a.value = 'A\r\nB';
            a.setRangeText('replaced', 0, 2);
            ok &&= a.value === 'replacedB';
            try { a.setRangeText('invalid', 100, 2); ok = false; } catch (e) { ok &&= e.name === 'IndexSizeError'; }
            try { a.setRangeText('invalid', 0); ok = false; } catch (e) { ok &&= e.name === 'TypeError'; }
            ok && a.value === 'replacedB'
            """#)
    }

    func testValueAndDefaultMutationsClampOrMoveTheCaret() {
        let page = PageHarness()
        check(page, """
            var f = document.createElement('input');
            f.defaultValue = 'abcdefgh'; f.setSelectionRange(5, 7);
            f.defaultValue = 'ab'; f.defaultValue = 'abcdefghi';
            var ok = f.selectionStart === 2 && f.selectionEnd === 2;
            f.value = 'abcdefghi'; ok &&= f.selectionStart === 2 && f.selectionEnd === 2;
            f.value = 'x😀'; ok &&= f.selectionStart === 3 && f.selectionEnd === 3;
            f.setSelectionRange(0, 1, 'forward'); f.defaultValue = '';
            ok &&= f.value === 'x😀' && f.selectionStart === 0 && f.selectionEnd === 1;
            var a = document.createElement('textarea');
            a.defaultValue = 'hello'; a.setSelectionRange(1, 4, 'backward');
            a.firstChild.data = 'z'; a.firstChild.data = 'abcdef';
            ok &&= a.selectionStart === 1 && a.selectionEnd === 1;
            var b = document.createElement('input');
            b.defaultValue = 'before';
            try { b.setRangeText('invalid', 2, 1); } catch(e) {}
            b.defaultValue = 'after';
            ok && b.value === 'before'
            """)
    }

    func testSelectDoesNotFireOnUnfocusedEmailOrNumber() {
        let page = PageHarness()
        page.run("""
            var selectEvents = [];
            for (const [type, value] of [['email','abc@example.test'], ['number','123']]) {
                const field = document.createElement('input');
                field.type = type;
                field.value = value;
                document.body.appendChild(field);
                field.addEventListener('select', () => selectEvents.push(type));
                field.select();
            }
            """)
        page.settle()
        check(page, "selectEvents.length === 0")
    }

    func testNativeEditorAdoptsUntouchedCloneAndPreservesExplicitZero() {
        let page = PageHarness()
        page.run("""
            var field = document.createElement('input');
            field.value = 'flashlight';
            field.setSelectionRange(10, 10);
            var clone = field.cloneNode(false);
            clone.value = field.value;
            var exact = field.cloneNode(false);
            exact.setSelectionRange(0, 0);
            """)
        func node(_ name: String) -> JustHostNode {
            let value = page.ctx.eval(source: name, filename: "native-selection.js")
            defer { page.ctx.release(value) }
            return page.ctx.hostNode(value)!
        }
        let clone = node("clone"), exact = node("exact")
        XCTAssertEqual(page.ctx.formTextSelection(clone), .init(start: 0, end: 0))
        XCTAssertNil(page.ctx.formTextSelectionForNativeEditor(clone))
        XCTAssertEqual(page.ctx.formTextSelectionForNativeEditor(exact), .init(start: 0, end: 0))
        page.ctx.hostTextSelectionChanged(clone, .init(start: 10, end: 10), initial: true)
        page.ctx.hostTextSelectionChanged(exact, .init(start: 10, end: 10), initial: true)
        check(page, "clone.selectionStart === 10 && clone.selectionEnd === 10 && exact.selectionStart === 0")
        page.ctx.hostTextSelectionChanged(exact, .init(start: 5, end: 5))
        check(page, "exact.selectionStart === 5 && exact.selectionEnd === 5")
    }

    func testUserReplacementDoesNotEchoAnIntermediateClampToUIKit() {
        let page = PageHarness()
        page.run("var field = document.createElement('input'); field.value = 'abcdef'; field.setSelectionRange(1, 6);")
        let field = page.ctx.eval(source: "field", filename: "native-replacement.js")
        let node = page.ctx.hostNode(field)!
        page.ctx.release(field)
        var echoes: [JustTextControlSelection] = []
        page.ctx.formTextSelectionDidChange = { _, selection in echoes.append(selection) }
        page.ctx.setFormControlValue(node, "aXY", userEdited: true)
        page.ctx.hostTextSelectionChanged(node, .init(start: 3, end: 3))
        XCTAssertTrue(echoes.isEmpty)
        check(page, "field.value === 'aXY' && field.selectionStart === 3 && field.selectionEnd === 3")
    }

    func testQueuedEventsAndHostSelectionRoundTrip() {
        let page = PageHarness()
        page.run("""
            var field = document.createElement('input'), timeline = [];
            document.body.appendChild(field);
            field.value = 'A😀B';
            """)
        page.settle()
        let value = page.ctx.eval(source: "field", filename: "selection-host.js")
        let node = page.ctx.hostNode(value)!
        page.ctx.release(value)
        var changes: [JustTextControlSelection] = []
        page.ctx.formTextSelectionDidChange = { target, selection in
            XCTAssertTrue(target === node)
            changes.append(selection)
        }
        page.run("""
            for (const type of ['select', 'selectionchange', 'input', 'change']) {
                document.body.addEventListener(type, event =>
                    timeline.push([event.type, event.target === field, event.bubbles, event.isTrusted].join(':')));
            }
            field.setSelectionRange(1, 3, 'backward');
            field.setSelectionRange(1, 3, 'backward');
            field.setSelectionRange(0, 2, 'forward');
            """)
        check(page, "timeline.length === 0 && field.selectionEnd === 2;")
        XCTAssertEqual(changes, [.init(start: 1, end: 3, direction: .backward), .init(start: 0, end: 2, direction: .forward)])
        page.settle()
        check(page, "timeline.join() === 'select:true:true:true,selectionchange:true:true:true,select:true:true:true'")
        page.ctx.hostTextSelectionChanged(node, .init(start: 1, end: 3))
        XCTAssertEqual(page.ctx.formTextSelection(node), .init(start: 1, end: 3))
        XCTAssertEqual(changes.count, 2)
        page.settle()
        check(page, "field.selectionStart === 1 && field.selectionEnd === 3 && timeline.length === 5")
    }
}
