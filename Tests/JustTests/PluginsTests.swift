// PluginsTests — PLUGINS (Page/Plugins.swift, Overlay/dom-plugins.idl): navigator.plugins / mimeTypes are WebKit's
// PDF-viewer PluginArray / MimeTypeArray with Plugin / MimeType objects. Expected values are WKWebView's.

import XCTest
@testable import Just

final class PluginsTests: XCTestCase {
    func testPDFViewerPlugins() {
        let page = PageHarness()
        let r = page.check("""
            const P = navigator.plugins, M = navigator.mimeTypes;
            const got = [String(P), P.length, P === navigator.plugins, Object.getPrototypeOf(P) === PluginArray.prototype,
                Array.from(P, p => [String(p), p.name, p.filename, p.description, p.length].join(':')).join('|'),
                String(M), M.length, Array.from(M, m => [m.type, m.suffixes, m.description, m.enabledPlugin.name].join(':')).join('|'),
                P['PDF Viewer'] === P[0], P.namedItem('WebKit built-in PDF') === P[4], M['application/pdf'] === M[0],
                P[0][0] === M[0], P[1].item(1) === M[1], P[0]['text/pdf'] === M[1], M[0].enabledPlugin === P[0],
                Object.keys(P).join(), P.item(9), P.namedItem('x'), P.refresh()];
            JSON.stringify(got) === JSON.stringify(['[object PluginArray]', 5, true, true,
                '[object Plugin]:PDF Viewer:internal-pdf-viewer:Portable Document Format:2|[object Plugin]:Chrome PDF Viewer:internal-pdf-viewer:Portable Document Format:2|[object Plugin]:Chromium PDF Viewer:internal-pdf-viewer:Portable Document Format:2|[object Plugin]:Microsoft Edge PDF Viewer:internal-pdf-viewer:Portable Document Format:2|[object Plugin]:WebKit built-in PDF:internal-pdf-viewer:Portable Document Format:2',
                '[object MimeTypeArray]', 2, 'application/pdf:pdf:Portable Document Format:PDF Viewer|text/pdf:pdf:Portable Document Format:PDF Viewer',
                true, true, true, true, true, true, true, '0,1,2,3,4', null, null, null]) || JSON.stringify(got)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
