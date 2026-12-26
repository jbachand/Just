// CSSRulesTests — CSS-RULES (DOM/Impl/CSSRules.swift, Overlay/dom-css-rules.idl): rules wrap as their kind's
// interface with WebKit's members, a rule's style is live and edits rewrite the rule. Expected values are WKWebView's.

import XCTest
@testable import Just

final class CSSRulesTests: XCTestCase {
    func testRuleInterfacesAndMembers() {
        let page = PageHarness()
        let r = page.check(#"""
            const s = document.createElement('style');
            s.textContent = '.a{color:red} @media (min-width:1px){.b{color:blue}} @keyframes k{from{opacity:0}} @import url("x.css") screen; @namespace svg url(http://www.w3.org/2000/svg); @font-face{font-family:F} @supports (display:grid){p{}} @layer base{i{}} @layer a, b;';
            document.head.appendChild(s);
            const r = s.sheet.cssRules;
            const chain = o => { const a = []; for (let p = Object.getPrototypeOf(o); p && a.length < 3; p = Object.getPrototypeOf(p)) a.push(p.constructor.name); return a.join('>'); };
            const got = [r[0].selectorText, r[0].style.color, r[0].cssText, r[0].parentRule, r[0].parentStyleSheet === s.sheet,
                r[1].conditionText, r[1].media.mediaText, String(r[1].media), r[1].cssRules.length, String(r[1].cssRules[0]),
                r[1].cssRules[0].parentRule === r[1], r[2].name, r[2].cssRules.length, String(r[2].cssRules[0]),
                r[2].cssRules[0].keyText, r[2].findRule('from').keyText, r[0] instanceof CSSStyleRule, r[0] instanceof CSSRule,
                CSSRule.STYLE_RULE, CSSRule.MEDIA_RULE, CSSRule.KEYFRAMES_RULE, Array.from(r, x => x.type).join(),
                chain(r[1]), r[3].href, r[3].media.mediaText, r[4].prefix, r[4].namespaceURI, String(r[5]),
                r[6].conditionText, r[7].name, Array.from(r[8].nameList).join(), Object.isFrozen(r[8].nameList), r[1].cssText];
            JSON.stringify(got) === JSON.stringify(['.a', 'red', '.a { color: red; }', null, true, '(min-width: 1px)',
                '(min-width: 1px)', '(min-width: 1px)', 1, '[object CSSStyleRule]', true, 'k', 1, '[object CSSKeyframeRule]',
                '0%', '0%', true, true, 1, 4, 7, '1,4,7,3,10,5,12,0,0', 'CSSMediaRule>CSSConditionRule>CSSGroupingRule',
                'x.css', 'screen', 'svg', 'http://www.w3.org/2000/svg', '[object CSSFontFaceRule]', '(display: grid)', 'base',
                'a,b', true, '@media (min-width: 1px) {\n  .b { color: blue; }\n}']) || JSON.stringify(got)
            """#)
        XCTAssertTrue(r.ok, r.detail)
    }

    func testEditsRewriteRules() {
        let page = PageHarness()
        let r = page.check(#"""
            const s = document.createElement('style');
            s.textContent = '.a{color:red} @media print{.b{color:blue}} @keyframes k{from{opacity:0}}';
            document.head.appendChild(s);
            const r = s.sheet.cssRules;
            r[0].style.color = 'green'; r[0].style.setProperty('margin-top', '1px');
            const got = [r[0].cssText, r[0].style.cssText, r[0].style.parentRule === r[0]];
            r[0].selectorText = '.z'; got.push(r[0].cssText);
            r[1].insertRule('.c{top:1px}', 1); got.push(r[1].cssRules.length, r[1].cssRules[1].selectorText);
            r[1].cssRules[0].style.color = 'red'; got.push(r[1].cssText);
            r[1].deleteRule(0); got.push(r[1].cssRules.length);
            r[1].media.appendMedium('screen'); got.push(r[1].media.mediaText, r[1].media.length, r[1].media[1]);
            r[2].appendRule('to{opacity:1}'); got.push(r[2].length, r[2].cssRules[1].keyText);
            r[2].cssRules[1].keyText = '50%'; got.push(r[2].findRule('50%') === r[2].cssRules[1]);
            r[2].deleteRule('0%'); got.push(r[2].length);
            let bad; try { r[2].cssRules[0].keyText = 'nope'; bad = 'no throw'; } catch (e) { bad = e.name; } got.push(bad);
            JSON.stringify(got) === JSON.stringify(['.a { color: green; margin-top: 1px; }', 'color: green; margin-top: 1px;', true,
                '.z { color: green; margin-top: 1px; }', 2, '.c', '@media print {\n  .b { color: red; }\n  .c { top: 1px; }\n}', 1,
                'print, screen', 2, 'screen', 2, '100%', true, 1, 'SyntaxError']) || JSON.stringify(got)
            """#)
        XCTAssertTrue(r.ok, r.detail)
    }
}
