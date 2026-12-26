import XCTest
@testable import Just

private final class FormSubmissionHost: JustInteractionHost {
    var requests: [(submitter: String?, entries: [String])] = []
    func justSubmitForm(_ form: JustHostNode, submitter: JustHostNode?, entries: [JustFormSubmissionEntry]) -> Bool {
        requests.append((submitter.flatMap { justFormAttr($0, "id") }, entries.map { $0.name + "=" + $0.value }))
        return true
    }
}

final class FormSubmissionTests: XCTestCase {
    private var page: PageHarness!
    private var host: FormSubmissionHost!

    override func setUp() {
        page = PageHarness(poison: true)
        host = FormSubmissionHost()
        page.ctx.interactionHost = host
        page.run("""
            var form = document.createElement('form');
            form.id = 'main';
            document.body.appendChild(form);
            function add(tag, attributes, parent = form) {
                const node = document.createElement(tag);
                for (const name in attributes) node.setAttribute(name, attributes[name]);
                parent.appendChild(node);
                return node;
            }
            """)
    }

    override func tearDown() { page = nil; host = nil }

    private func check(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testValidityStateIsLiveAndReportsUncanceledControls() {
        check("""
            var input = add('input', {name: 'email', type: 'email', required: ''});
            var second = add('input', {name: 'username', required: ''});
            var state = input.validity, seen = [];
            input.addEventListener('invalid', e => { seen.push(e.cancelable && e.isTrusted && !e.bubbles); e.preventDefault(); });
            var first = state instanceof ValidityState && state === input.validity &&
                state.valueMissing && input.validationMessage === 'Fill out this field' &&
                !form.checkValidity() && document.activeElement !== second &&
                !form.reportValidity() && document.activeElement === second;
            input.value = 'invalid';
            var mismatch = state.typeMismatch && !state.valueMissing;
            input.value = 'test@example.test'; second.value = 'ok';
            input.setCustomValidity('Pick a different address');
            var custom = !state.valid && state.customError && input.validationMessage === 'Pick a different address';
            input.setCustomValidity('');
            first && mismatch && custom && state.valid && form.checkValidity() && seen.join() === 'true,true'
            """)
    }

    func testDisabledRequiredChoiceAndPattern() {
        check("""
            var fieldset = add('fieldset', {disabled: ''});
            var legend = add('legend', {}, fieldset), inside = add('input', {required: ''}, legend);
            var outside = add('input', {required: ''}, fieldset);
            var a = add('input', {type: 'radio', name: 'choice', required: ''});
            var b = add('input', {type: 'radio', name: 'choice'});
            var select = add('select', {required: ''});
            add('option', {value: ''}, select);
            add('option', {value: 'chosen'}, select);
            var match = add('input', {pattern: '[[a-z]&&[^aeiou]]+'});
            var missing = a.validity.valueMissing && b.validity.valueMissing && select.validity.valueMissing;
            b.checked = true; select.value = 'chosen'; match.value = 'abc';
            var pattern = match.validity.patternMismatch;
            match.value = 'bcd';
            missing && pattern && match.validity.valid && !a.validity.valueMissing && !b.validity.valueMissing &&
                select.validity.valid && inside.willValidate && !outside.willValidate && !fieldset.willValidate
            """)
    }

    func testUserEditLengthAndNumericStepping() {
        page.run("var field = add('input', {minlength: '3'}); field.value = 'x';")
        check("!field.validity.tooShort")
        let fieldValue = page.ctx.eval(source: "field", filename: "forms.js")
        let field = page.ctx.hostNode(fieldValue)!
        page.ctx.release(fieldValue)
        page.ctx.setFormControlValue(field, "z", userEdited: true)
        check("field.validity.tooShort && field.validationMessage === 'Use at least 3 characters'")
        check("""
            var n = add('input', {type: 'number', min: '0.05', max: '0.7', step: '0.1'});
            n.value = '0.201';
            var off = n.validity.stepMismatch;
            n.stepUp();
            var up = Math.abs(n.valueAsNumber - 0.25) < 1e-9 && !n.validity.stepMismatch;
            n.stepDown();
            var down = Math.abs(n.valueAsNumber - 0.15) < 1e-9;
            n.value = '0.9';
            var tooHigh = n.validity.rangeOverflow;
            n.step = 'any';
            var disallowed = false; try { n.stepUp(); } catch (e) { disallowed = e.name === 'InvalidStateError'; }
            n.valueAsNumber = 1e20;
            var date = add('input', {type: 'date', min: '2024-02-28'});
            date.value = '2024-02-30';
            var invalidDate = date.value === '' && Number.isNaN(date.valueAsNumber);
            date.value = '2024-02-28'; date.stepUp();
            off && up && down && tooHigh && disallowed && n.value === '100000000000000000000' &&
                invalidDate && date.value === '2024-02-29'
            """)
    }

    func testSubmissionUsesNativeFormDataAndHonorsPrevention() {
        page.run("""
            var button = add('button', {id: 'submit', name: 'command', value: 'go'});
            var field = add('input', {name: 'name', required: ''});
            var selection = add('select', {name: 'kind'});
            add('option', {value: 'a'}, selection); add('option', {value: 'b'}, selection);
            var external = add('input', {form: 'main', name: 'external', value: 'one'}, document.body);
            var events = [], cancel = false;
            field.addEventListener('invalid', () => events.push('invalid'));
            form.onsubmit = function(e) {
                events.push(e instanceof SubmitEvent && e.isTrusted && e.submitter === button ? 'submit' : 'wrong');
                if (cancel) e.preventDefault();
            };
            document.addEventListener('formdata', e => {
                events.push(e instanceof FormDataEvent && e.isTrusted && !e.cancelable ? 'formdata' : 'wrong');
                e.formData.set('external', 'two');
            });
            selection.value = 'b';
            form.requestSubmit(button);
            """)
        XCTAssertTrue(host.requests.isEmpty)
        page.run("field.value = 'friend'; cancel = true; form.requestSubmit(button)")
        XCTAssertTrue(host.requests.isEmpty)
        page.run("cancel = false; button.click()")
        XCTAssertEqual(host.requests.count, 1)
        XCTAssertEqual(host.requests.first?.submitter, "submit")
        XCTAssertEqual(host.requests.first?.entries, ["command=go", "name=friend", "kind=b", "external=two"])
        check("events.join() === 'invalid,submit,submit,formdata'")
    }

    func testLegacySubmitAndFormDataConstructor() {
        check("""
            var input = add('input', {name: 'field', required: ''});
            var check = add('input', {name: 'check', type: 'checkbox', checked: ''});
            var file = add('input', {name: 'file', type: 'file'});
            var button = add('button', {name: 'command', value: 'write'});
            var other = add('button', {}, document.body);
            var errors = [], order = [];
            form.addEventListener('submit', () => order.push('submit'));
            form.addEventListener('formdata', () => order.push('data'));
            try { form.requestSubmit(input); } catch(e) { errors.push(e.name); }
            try { form.requestSubmit(other); } catch(e) { errors.push(e.name); }
            var data = new FormData(form, button);
            form.submit();
            errors.join() === 'TypeError,NotFoundError' &&
                data.get('field') === '' && data.get('check') === 'on' &&
                data.get('file') instanceof File && data.get('file').name === '' &&
                data.get('command') === 'write' && order.join() === 'data,data'
            """)
        XCTAssertEqual(host.requests.first?.entries, ["field=", "check=on", "file="])
        XCTAssertNil(host.requests.first?.submitter)
    }

    func testNativeEnterSubmissionAndReset() {
        page.run("""
            var input = add('input', {name: 'field', value: 'initial'});
            var button = add('button', {id: 'enter', name: 'go', value: '1'});
            input.value = 'changed';
            var reset = add('button', {type: 'reset'});
            """)
        let result = page.ctx.eval(source: "input", filename: "forms.js")
        defer { page.ctx.release(result) }
        let input = page.ctx.hostNode(result)!
        XCTAssertEqual(page.ctx.implicitlySubmitForm(for: input), .activated)
        XCTAssertEqual(host.requests.first?.submitter, "enter")
        XCTAssertEqual(host.requests.first?.entries, ["field=changed", "go=1"])
        check("form.onreset = e => e.preventDefault(); reset.click(); input.value === 'changed'")
        check("form.onreset = null; reset.click(); input.value === 'initial'")
        page.run("button.remove(); add('input', {name: 'blocker'})")
        XCTAssertEqual(page.ctx.implicitlySubmitForm(for: input), .none)
    }

    func testLiveFormControlAndRadioCollections() {
        check("""
            var first = add('input', {id: 'action', type: 'radio', name: 'group', value: 'one'});
            var second = add('input', {type: 'radio', name: 'group', value: 'two'});
            var hidden = add('input', {type: 'image', name: 'picture'});
            var external = add('input', {form: 'main', name: 'outside'}, document.body);
            var fields = form.elements, group = fields.namedItem('group');
            var initial = fields instanceof HTMLFormControlsCollection && fields === form.elements &&
                fields.length === 3 && form.length === 3 && form[0] === first && form[2] === external &&
                form.action === first && fields[0] === first && fields.outside === external &&
                fields.namedItem('picture') === null && group instanceof RadioNodeList &&
                group.length === 2 && group[1] === second && group.value === '';
            group.value = 'two';
            var changed = second.checked && fields.group.value === 'two' && form.group.value === 'two';
            first.remove();
            initial && changed && group.length === 1 && group[0] === second &&
                fields.namedItem('group') === second && fields.length === 2 && typeof form.action === 'string'
            """)
    }

    func testOptionDefaultChangesPreserveADirtySelection() {
        check("""
            var select = add('select', {name: 'shipping'});
            var ground = add('option', {value: 'ground'}, select);
            var group = add('optgroup', {label: 'Faster'}, select);
            var express = add('option', {value: 'express'}, group);
            var selected = select.selectedOptions;
            var changes = 0;
            select.addEventListener('input', () => changes++);
            select.addEventListener('change', () => changes++);
            ground.selected = false;
            express.selected = true;
            ground.defaultSelected = true;
            var preserved = select.value === 'express' && selected.length === 1 && selected[0] === express &&
                ground.defaultSelected && !ground.selected && express.selected && express.form === form &&
                new FormData(form).get('shipping') === 'express';
            form.reset();
            var reset = select.value === 'ground' && selected[0] === ground && !express.selected &&
                ground.defaultSelected && new FormData(form).get('shipping') === 'ground';
            express.defaultSelected = true;
            preserved && reset && select.value === 'express' && selected[0] === express && changes === 0
            """)
    }

    func testLiveSelectOptions() {
        check("""
            var select = add('select', {}), fieldset = add('fieldset', {});
            fieldset.appendChild(select);
            var group = add('optgroup', {}, select);
            var a = add('option', {id: 'optA', value: 'a'}, group);
            var b = add('option', {value: 'b'}, select);
            var options = select.options, selected = select.selectedOptions;
            var before = options instanceof HTMLOptionsCollection && select.options === options &&
                selected === select.selectedOptions && select.length === 2 && fieldset.elements[0] === select &&
                select[0] === a && select.item(1) === b && select.namedItem('optA') === a && selected[0] === a;
            options.selectedIndex = 1;
            var after = select.value === 'b' && options.selectedIndex === 1 && selected[0] === b;
            options.length = 1;
            var shrunk = select.length === 1 && selected[0] === a && b.parentNode === null;
            select.length = 3;
            before && after && shrunk && options.length === 3 && select[2] instanceof HTMLOptionElement
            """)
    }

    /// A host drawing a select hears script's change and reads the chosen option back.
    func testSelectChangeReachesHost() {
        var heard: [String] = []
        page.ctx.formValueDidChange = { n, v in heard.append(n.justLocalName + "=" + v) }
        check("const s = add('select', {id: 'sz'}); add('option', {value: 's'}, s); add('option', {value: 'l'}, s); s.value = 'l'; s.value === 'l'")
        XCTAssertEqual(heard, ["select=l"])
        func find(_ n: JustHostNode?) -> JustHostNode? {
            var c = n?.justFirstChild
            while let x = c {
                if x.justAttribute(namespaceURI: nil, localName: "id")?.value == "sz" { return x }
                if let f = find(x) { return f }
                c = x.justNextSibling
            }
            return nil
        }
        let sel = find(page.doc)!
        XCTAssertEqual(page.ctx.formSelectedOptions(sel).map { $0.justAttribute(namespaceURI: nil, localName: "value")?.value }, ["l"])
        check("document.getElementById('sz').selectedIndex = 0; true")
        XCTAssertEqual(page.ctx.formSelectedOptions(sel).map { $0.justAttribute(namespaceURI: nil, localName: "value")?.value }, ["s"])
        XCTAssertEqual(heard.last, "select=s")
    }
}
