// HTMLMoreElementsTests — HTML-MORE-ELEMENTS (DOM/Impl/HTMLMoreElements.swift, Overlay/dom-html-more.idl): the
// per-tag interfaces WebKit has for object / embed / meter / progress / output / datalist / map / menu / dir / param /
// frame / frameset / marquee / font, their members, and the Option legacy factory. Expected values are WKWebView's.

import XCTest
@testable import Just

final class HTMLMoreElementsTests: XCTestCase {
    private func check(_ page: PageHarness, _ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testInterfacesByTag() {
        let page = PageHarness()
        check(page, """
            const pairs = {object: 'HTMLObjectElement', embed: 'HTMLEmbedElement', meter: 'HTMLMeterElement',
                progress: 'HTMLProgressElement', output: 'HTMLOutputElement', datalist: 'HTMLDataListElement',
                map: 'HTMLMapElement', menu: 'HTMLMenuElement', dir: 'HTMLDirectoryElement', param: 'HTMLParamElement',
                frame: 'HTMLFrameElement', frameset: 'HTMLFrameSetElement', marquee: 'HTMLMarqueeElement', font: 'HTMLFontElement'};
            const bad = Object.keys(pairs).filter(t => {
                const e = document.createElement(t), I = globalThis[pairs[t]];
                return !(typeof I === 'function' && e instanceof I && e.constructor === I
                    && Object.prototype.toString.call(e) === '[object ' + pairs[t] + ']'
                    && Object.getPrototypeOf(I.prototype) === HTMLElement.prototype);
            });
            bad.length === 0 || bad.join()
            """)
    }

    func testMeterProgressOutput() {
        let page = PageHarness()
        check(page, """
            const m = document.createElement('meter'); m.setAttribute('value', '0.5'); m.max = 2;
            const p = document.createElement('progress');
            const a = [m.value, m.min, m.max, m.low, m.high, m.optimum, String(m.labels), p.value, p.max, p.position];
            p.value = 3; p.max = 4; a.push(p.value, p.position);
            const o = document.createElement('output'); o.value = 'v';
            a.push(o.value, o.defaultValue, o.type, String(o.htmlFor), o.textContent, o.willValidate);
            const f = document.createElement('form'); f.appendChild(o); f.reset(); a.push(o.value);
            const l = document.createElement('label'); l.htmlFor = 'mm'; m.id = 'mm';
            document.body.append(l, m); a.push(m.labels.length, m.labels[0] === l);
            const s = JSON.stringify(a);
            s === '[0.5,0,2,0,2,1,"[object NodeList]",0,1,-1,3,0.75,"v","","output","",' +
                '"v",false,"",1,true]' || s
            """)
    }

    func testObjectAndOption() {
        let page = PageHarness()
        check(page, """
            const o = document.createElement('object'); o.data = 'x.pdf'; o.type = 'application/pdf';
            const a = [o.data.slice(-5), o.type, o.width, o.contentDocument, o.form, o.willValidate,
                String(o.validity), typeof o.getSVGDocument, o.hspace];
            const opt = new Option('T', 'v', true, false);
            a.push(String(opt), opt.text, opt.value, opt.defaultSelected, opt.selected, opt.tagName,
                Option.prototype === HTMLOptionElement.prototype, new Option().outerHTML);
            let call; try { Option(); call = 'no throw'; } catch (e) { call = e.constructor.name; }
            a.push(call, document.createElement('datalist').options.length, String(document.createElement('map').areas));
            const s = JSON.stringify(a);
            s === '["x.pdf","application/pdf","",null,null,false,"[object ValidityState]","function",0,' +
                '"[object HTMLOptionElement]","T","v",true,false,"OPTION",true,"<option></option>","TypeError",0,' +
                '"[object HTMLCollection]"]' || s
            """)
    }
}
