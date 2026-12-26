// FileReaderTests — FILE-READER (DOM/FileReader.swift, Overlay/file-reader.idl): FileReader reads Blobs as text,
// data URL, ArrayBuffer and binary string with WebKit's event order (loadstart, progress, load, loadend in a task),
// readyState, abort and the busy error. Expected values are WKWebView's.

import XCTest
@testable import Just

final class FileReaderTests: XCTestCase {
    func testReadsAndEvents() {
        let page = PageHarness(timers: true)
        page.run("""
            globalThis.out = {};
            const S = v => v instanceof ArrayBuffer ? 'AB(' + Array.from(new Uint8Array(v)).join(' ') + ')' : JSON.stringify(v);
            function read(name, kind, blob, arg) {
                const fr = new FileReader(), ev = [];
                for (const n of ['loadstart', 'progress', 'load', 'loadend', 'error', 'abort'])
                    fr.addEventListener(n, e => { ev.push(n + ':' + fr.readyState + ':' + e.loaded + '/' + e.total);
                        if (n === 'loadend') out[name] = ev.join(',') + '|' + S(fr.result) + '|' + fr.error; });
                const before = fr.readyState; fr[kind](blob, arg); ev.push('sync:' + before + '->' + fr.readyState);
            }
            read('text', 'readAsText', new Blob(['héllo ', 'wörld']));
            read('latin1', 'readAsText', new Blob([new Uint8Array([0x63, 0xe9])]), 'iso-8859-1');
            read('url', 'readAsDataURL', new Blob(['abc'], {type: 'text/plain'}));
            read('urlNoType', 'readAsDataURL', new Blob(['abc']));
            read('ab', 'readAsArrayBuffer', new Blob([new Uint8Array([1, 2, 255])]));
            read('bin', 'readAsBinaryString', new Blob([new Uint8Array([65, 200])]));
            const a = new FileReader(), aev = [];
            for (const n of ['load', 'abort', 'loadend']) a.addEventListener(n, () => aev.push(n));
            a.readAsText(new Blob(['x'])); a.abort(); aev.push('rs' + a.readyState + a.result); out.abort = aev.join();
            const b = new FileReader(); b.readAsText(new Blob(['x']));
            try { b.readAsText(new Blob(['y'])); out.busy = 'no throw'; } catch (e) { out.busy = e.name + ': ' + e.message; }
            try { new FileReader().readAsText('x'); out.nonBlob = 'no throw'; } catch (e) { out.nonBlob = e.constructor.name; }
            out.consts = [FileReader.EMPTY, FileReader.LOADING, FileReader.DONE, FileReader.prototype.DONE,
                new FileReader().readyState, new FileReader().result, String(new FileReader())].join();
            """)
        page.settle()
        let expect: [(String, String)] = [
            ("text", #""sync:0->1,loadstart:1:0/13,progress:1:13/13,load:2:13/13,loadend:2:13/13|\"héllo wörld\"|null""#),
            ("latin1", #""sync:0->1,loadstart:1:0/2,progress:1:2/2,load:2:2/2,loadend:2:2/2|\"cé\"|null""#),
            ("url", #""sync:0->1,loadstart:1:0/3,progress:1:3/3,load:2:3/3,loadend:2:3/3|\"data:text/plain;base64,YWJj\"|null""#),
            ("urlNoType", #""sync:0->1,loadstart:1:0/3,progress:1:3/3,load:2:3/3,loadend:2:3/3|\"data:application/octet-stream;base64,YWJj\"|null""#),
            ("ab", #""sync:0->1,loadstart:1:0/3,progress:1:3/3,load:2:3/3,loadend:2:3/3|AB(1 2 255)|null""#),
            ("bin", #""sync:0->1,loadstart:1:2/2,progress:1:2/2,load:2:2/2,loadend:2:2/2|\"AÈ\"|null""#),
            ("abort", #""abort,loadend,rs2null""#),
            ("busy", #""InvalidStateError: The object is in an invalid state.""#),
            ("nonBlob", #""TypeError""#),
            ("consts", #""0,1,2,2,0,,[object FileReader]""#),
        ]
        for (k, v) in expect {
            let r = page.check("JSON.stringify(out.\(k)) === \(Self.js(v)) || JSON.stringify(out.\(k))")
            XCTAssertTrue(r.ok, "\(k): \(r.detail)")
        }
        let r = page.check("""
            out.attr = null; const fr = new FileReader();
            fr.onload = function (e) { out.attr = [String(e), e.type, e.target === fr, this.result].join(); };
            fr.readAsText(new Blob(['z'])); true
            """)
        XCTAssertTrue(r.ok, r.detail)
        page.settle()
        let a = page.check("out.attr === '[object ProgressEvent],load,true,z' || String(out.attr)")
        XCTAssertTrue(a.ok, a.detail)
    }

    private static func js(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
