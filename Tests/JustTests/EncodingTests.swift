// EncodingTests — BRG-04. TextEncoder / TextDecoder (DOM/Encoding.swift) and atob / btoa (DOM/Base64Global.swift):
//   * shape, lengths, JeffJS's error texts (WebPlatformGlue's TextDecoder / TextEncoder, StdLib's atob / btoa), decode
//     edge cases, every WHATWG label and single-byte table (testLabelsAndTables, against Tools/brg04's spec data);
//   * WPT encoding/ and html/webappapis/atob cases (textdecoder-*.any.js, textencoder-*.any.js, api-*.any.js,
//     base64.any.js) as Swift assertions;
//   * worker scope, lazy/eager parity, leaks.

import XCTest
@testable import Just

final class EncodingTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() { make(.window) }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func make(_ scope: JustGlobalScope) {
        ctx = nil; rt?.teardown()
        var o = JustOptions(); o.globalScope = scope
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        _ = str("var window = globalThis; ''")
    }

    /// Evaluates `src` (a script) to a Swift string; an exception renders as "Name: message".
    @discardableResult
    private func str(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return "EXC " + justErrorText(h, e)
        }
        let s = justToString(h, justDupped(v)); defer { justFree(h, s) }
        return justToSwiftString(h, s) ?? "?"
    }
    /// Runs `body` in a function: "OK <value>" or "<name>: <message>".
    private func probe(_ body: String) -> String {
        str("(function(){try{var r=(function(){\(body)})();return 'OK '+String(r)}catch(e){return (e&&e.name)+': '+(e&&e.message)}})()")
    }
    private func js(_ body: String) -> String { str("(function(){ \(body) })()") }

    // MARK: Shape and error texts (texts: JeffJS's WebPlatformGlue TextDecoder / TextEncoder and StdLib atob / btoa)

    func testShape() {
        XCTAssertEqual(js("return Object.getOwnPropertyNames(TextEncoder.prototype).join()"), "constructor,encoding,encode,encodeInto")
        XCTAssertEqual(js("return Object.getOwnPropertyNames(TextDecoder.prototype).join()"), "constructor,encoding,fatal,ignoreBOM,decode")
        XCTAssertEqual(js("return [TextEncoder.length, TextDecoder.length, TextEncoder.prototype.encode.length, TextEncoder.prototype.encodeInto.length, TextDecoder.prototype.decode.length, atob.length, btoa.length].join()"),
                       "0,0,0,2,0,1,1")
        XCTAssertEqual(js("return Object.prototype.toString.call(new TextEncoder()) + Object.prototype.toString.call(new TextDecoder())"),
                       "[object TextEncoder][object TextDecoder]")
        XCTAssertEqual(js("return JSON.stringify(Object.getOwnPropertyDescriptor(globalThis,'atob'))"), "{\"writable\":true,\"enumerable\":true,\"configurable\":true}")
        XCTAssertEqual(js("var r = new TextEncoder().encodeInto('ab', new Uint8Array(4)); return Object.getOwnPropertyNames(r).join() + (Object.getPrototypeOf(r) === Object.prototype)"),
                       "read,writtentrue")
        XCTAssertEqual(js("return Object.prototype.toString.call(new TextEncoder().encode('a'))"), "[object Uint8Array]")
        XCTAssertEqual(js("return new TextEncoder().encode().length + ',' + new TextEncoder().encode(null).join()"), "0,110,117,108,108")
    }

    func testErrorTexts() {
        XCTAssertEqual(probe("return new TextDecoder('nope')"),
                       "RangeError: Failed to construct 'TextDecoder': The encoding label provided ('nope') is invalid.")
        XCTAssertEqual(probe("return new TextDecoder(' bogus ')"),
                       "RangeError: Failed to construct 'TextDecoder': The encoding label provided (' bogus ') is invalid.")
        XCTAssertEqual(probe("return new TextDecoder('replacement')"),
                       "RangeError: Failed to construct 'TextDecoder': The encoding label provided ('replacement') is invalid.")
        XCTAssertEqual(probe("return new TextDecoder(null)"),
                       "RangeError: Failed to construct 'TextDecoder': The encoding label provided ('null') is invalid.")
        XCTAssertEqual(probe("return new TextDecoder('utf-8', {fatal:true}).decode(new Uint8Array([0xff]))"),
                       "TypeError: The encoded data was not valid.")
        XCTAssertEqual(probe("return new TextDecoder('windows-1253', {fatal:true}).decode(new Uint8Array([0xaa]))"),
                       "TypeError: The encoded data was not valid.")
        for bad in ["'x'", "{}", "[]", "null", "5"] {
            XCTAssertEqual(probe("return new TextDecoder().decode(\(bad))"),
                           "TypeError: Argument 1 ('input') to TextDecoder.decode must be an instance of ArrayBuffer or ArrayBufferView", bad)
        }
        XCTAssertEqual(probe("return new TextEncoder().encodeInto('a', new Uint16Array(2))"),
                       "TypeError: Argument 2 ('destination') to TextEncoder.encodeInto must be an instance of Uint8Array")
        XCTAssertEqual(probe("return new TextEncoder().encodeInto('a')"), "TypeError: Not enough arguments")
        XCTAssertEqual(probe("return Object.getOwnPropertyDescriptor(TextDecoder.prototype,'encoding').get.call({})"),
                       "TypeError: The TextDecoder.encoding getter can only be used on instances of TextDecoder")
        XCTAssertEqual(probe("return TextEncoder.prototype.encode.call({}, 'a')"),
                       "TypeError: Can only call TextEncoder.encode on instances of TextEncoder")
        XCTAssertEqual(probe("return new TextDecoder(Symbol())"), "TypeError: Cannot convert a symbol to a string")
        XCTAssertEqual(probe("return atob()"), "TypeError: atob requires 1 argument")
        XCTAssertEqual(probe("return btoa()"), "TypeError: btoa requires 1 argument")
        XCTAssertEqual(probe("return atob('a')"), "InvalidCharacterError: The string to be decoded is not correctly encoded")
        XCTAssertEqual(probe("return btoa('\\u0100')"),
                       "InvalidCharacterError: The string to be encoded contains characters outside of the Latin1 range")
        XCTAssertEqual(probe("return atob.call({}, 'YQ==')"), "TypeError: Can only call Window.atob on instances of Window")
        XCTAssertEqual(probe("return atob.call(undefined, 'YQ==')"), "OK a")
        XCTAssertEqual(js("try { atob('*') } catch(e) { return e.name + '|' + e.code + '|' + (e instanceof DOMException) + '|' + Object.getOwnPropertyNames(e).join() }"),
                       "InvalidCharacterError|5|true|line,column,sourceURL,stack")
    }

    func testDecodeBehaviour() {
        XCTAssertEqual(js("return new TextDecoder('utf-16').encoding + ',' + new TextDecoder('unicodefffe').encoding + ',' + new TextDecoder(' UTF-8\\n').encoding + ',' + new TextDecoder(undefined).encoding"),
                       "utf-16le,utf-16be,utf-8,utf-8")
        XCTAssertEqual(js("return new TextDecoder({toString(){return 'latin1'}}).encoding"), "windows-1252")
        XCTAssertEqual(js("return new TextDecoder('utf-8', {fatal: 1, ignoreBOM: 'x'}).fatal + ',' + new TextDecoder('utf-8', {fatal: 1, ignoreBOM: 'x'}).ignoreBOM"), "true,true")
        XCTAssertEqual(js("var d=new TextDecoder(); return d.decode(new Uint8Array([0xe2,0x82]),{stream:true}) === '' && d.decode() === '\\uFFFD'"), "true")
        XCTAssertEqual(js("var d=new TextDecoder(); return JSON.stringify([d.decode(new Uint8Array([0xef,0xbb]),{stream:true}), d.decode(new Uint8Array([0xbf,0x41]),{stream:true}), d.decode(new Uint8Array([0xef,0xbb,0xbf]))]) === JSON.stringify(['', 'A', '\\uFEFF'])"), "true")
        XCTAssertEqual(js("var d=new TextDecoder(); return d.decode(new Uint8Array([0xef,0xbb,0xbf,0x41])) + d.decode(new Uint8Array([0xef,0xbb,0xbf,0x42]))"), "AB")
        XCTAssertEqual(js("return new TextDecoder('utf-8',{ignoreBOM:true}).decode(new Uint8Array([0xef,0xbb,0xbf,0x41])).charCodeAt(0).toString(16)"), "feff")
        XCTAssertEqual(js("return new TextDecoder('utf-16le').decode(new Uint8Array([0xfe,0xff,0x41,0x00])).charCodeAt(0).toString(16)"), "fffe")
        XCTAssertEqual(js("return new TextDecoder('windows-1252').decode(new Uint8Array([0xef,0xbb,0xbf,0x41]))"), "\u{EF}\u{BB}\u{BF}A")
        XCTAssertEqual(js("return Array.from(new TextDecoder().decode(new Uint8Array([0xf0,0x90,0x80,0xe0,0x80,0xed,0xa0,0x80,0xc0,0xaf,0xf4,0x90,0x80,0x80]))).length"), "12")
        XCTAssertEqual(js("return Array.from(new TextDecoder('utf-16le').decode(new Uint8Array([0x00,0xd8,0x41,0x00,0x00,0xdc,0x00]))).map(function(c){return c.codePointAt(0).toString(16)}).join(' ')"),
                       "fffd 41 fffd fffd")
        XCTAssertEqual(js("var d=new TextDecoder('utf-16le'); return JSON.stringify([d.decode(new Uint8Array([0x41]),{stream:true}), d.decode(new Uint8Array([0x00]),{stream:true}), d.decode()])"),
                       "[\"\",\"A\",\"\"]")
        XCTAssertEqual(js("var d=new TextDecoder('utf-8',{fatal:true}); try { d.decode(new Uint8Array([0xe2,0x82]),{stream:true}); d.decode() } catch(e) { return e.name + '|' + d.decode(new Uint8Array([0x41])) }"),
                       "TypeError|A")
        XCTAssertEqual(js("var b=new ArrayBuffer(4); var u=new Uint8Array(b); ArrayBuffer.prototype.transfer.call(b); return JSON.stringify(new TextDecoder().decode(b)) + JSON.stringify(new TextEncoder().encodeInto('abc', u))"),
                       "\"\"{\"read\":0,\"written\":0}")
    }

    /// Every label of encodings.json resolves to its encoding (replacement's fail), and every single-byte encoding decodes
    /// 0x80...0xFF as its index-*.txt says (no entry = U+FFFD).
    func testLabelsAndTables() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Tools/brg04")
        let data = try Data(contentsOf: dir.appendingPathComponent("encodings.json"))
        let groups = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        var labels = 0
        for g in groups {
            for e in g["encodings"] as! [[String: Any]] {
                let name = (e["name"] as! String).lowercased()
                for l in e["labels"] as! [String] {
                    let got = probe("return new TextDecoder('\(l)').encoding")
                    XCTAssertEqual(got, name == "replacement" ? "RangeError: Failed to construct 'TextDecoder': The encoding label provided ('\(l)') is invalid." : "OK " + name, l)
                    labels += 1
                }
                guard g["heading"] as! String == "Legacy single-byte encodings" else { continue }
                let file = "index-" + (name == "iso-8859-8-i" ? "iso-8859-8" : name) + ".txt"
                let text = try String(contentsOf: dir.appendingPathComponent("indexes/" + file), encoding: .utf8)
                var table = [String](repeating: "fffd", count: 128)
                for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                    let f = line.split(separator: "\t")
                    table[Int(f[0])!] = String(Int(f[1].dropFirst(2), radix: 16)!, radix: 16)
                }
                let got = js("return Array.from(new TextDecoder('\(name)').decode(Uint8Array.from({length:128},function(_,i){return i+128}))).map(function(c){return c.codePointAt(0).toString(16)}).join(' ')")
                XCTAssertEqual(got, table.joined(separator: " "), name)
            }
        }
        XCTAssertEqual(labels, 228)
    }

    // MARK: WPT encoding/

    func testWPTTextEncoder() {
        // textencoder-constructor-non-utf.any.js, api-basics.any.js, textencoder-utf16-surrogates.any.js
        XCTAssertEqual(js("return new TextEncoder().encoding"), "utf-8")
        XCTAssertEqual(js("return new TextEncoder().encode('\\uD834\\uDD1E').join()"), "240,157,132,158")
        XCTAssertEqual(js("return new TextEncoder().encode('\\uDC00\\uD800').join()"), "239,191,189,239,191,189")
        XCTAssertEqual(js("return new TextEncoder().encode('\\uD800\\uD834\\uDD1E').join()"), "239,191,189,240,157,132,158")
        XCTAssertEqual(js("return new TextEncoder().encode('z\\u00A2\\u6C34\\uD834\\uDD1E\\uF8FF\\uDBFF\\uDFFD\\uFFFE').join()"),
                       "122,194,162,230,176,180,240,157,132,158,239,163,191,244,143,191,189,239,191,190")
        XCTAssertEqual(js("return new TextEncoder().encode('\\u00e9\\u00ff').join()"), "195,169,195,191")
        XCTAssertEqual(js("var u=new TextEncoder().encode('x'); return (u.buffer.byteLength) + ',' + (u instanceof Uint8Array)"), "1,true")
        // encodeInto.any.js
        let cases: [(String, Int, String)] = [
            ("'Hi'", 0, "0,0"), ("'A'", 10, "1,1"), ("'\\u{1D306}'", 4, "2,4"), ("'\\u{1D306}A'", 4, "2,4"),
            ("'\\u{1D306}A'", 5, "3,5"), ("'\\uD834A\\uDF06A\\u00A5Hi'", 10, "5,10"), ("'A\\uDF06'", 4, "2,4"),
            ("'\\u00A5\\u00A5'", 3, "1,2"), ("'\\u00A5\\u00A5'", 4, "2,4"),
        ]
        for (s, n, exp) in cases {
            XCTAssertEqual(js("var r=new TextEncoder().encodeInto(\(s), new Uint8Array(\(n))); return r.read+','+r.written"), exp, s)
        }
        XCTAssertEqual(js("var u=new Uint8Array(6).fill(0x2a); new TextEncoder().encodeInto('\\u00A5', u.subarray(2,5)); return u.join()"),
                       "42,42,194,165,42,42")
        XCTAssertEqual(js("var b=new ArrayBuffer(4); var v=new Uint8Array(b,1); return JSON.stringify(new TextEncoder().encodeInto('abcd', v)) + new Uint8Array(b).join()"),
                       "{\"read\":3,\"written\":3}0,97,98,99")
    }

    func testWPTTextDecoderBasics() {
        // api-basics.any.js, textdecoder-labels.any.js (case / whitespace), textdecoder-fatal.any.js
        XCTAssertEqual(js("return new TextDecoder().encoding + new TextDecoder().fatal + new TextDecoder().ignoreBOM"), "utf-8falsefalse")
        XCTAssertEqual(js("return new TextDecoder('\\t\\n\\f\\r UTF-16 \\r\\f\\n\\t').encoding"), "utf-16le")
        XCTAssertEqual(js("return new TextDecoder('LATIN1').encoding"), "windows-1252")
        XCTAssertEqual(js("try { new TextDecoder('\\u00A0utf-8') } catch (e) { return e.name }"), "RangeError")
        XCTAssertEqual(js("try { new TextDecoder('utf-8\\u000b') } catch (e) { return e.name }"), "RangeError")
        let fatal: [String] = ["[0xFF]", "[0xC0]", "[0xE0]", "[0xC0, 0x00]", "[0xC0, 0xC0]", "[0xE0, 0x00]", "[0xE0, 0xC0]",
                               "[0xE0, 0x80, 0x00]", "[0xE0, 0x80, 0xC0]", "[0xFC, 0x80, 0x80, 0x80, 0x80, 0x80]", "[0xFE, 0x80]",
                               "[0xC0, 0x80]", "[0xE0, 0x80, 0x80]", "[0xF0, 0x80, 0x80, 0x80]", "[0xED, 0xA0, 0x80]",
                               "[0xF4, 0x90, 0x80, 0x80]", "[0xEF, 0xBF, 0xBF, 0x80]"]
        for b in fatal {
            XCTAssertEqual(js("try { new TextDecoder('utf-8', {fatal:true}).decode(new Uint8Array(\(b))); return 'no' } catch (e) { return e.name }"),
                           "TypeError", b)
        }
        XCTAssertEqual(js("return new TextDecoder('utf-16le', {fatal:true}).decode(new Uint8Array([0x00,0xd8,0x00,0xdc])).codePointAt(0).toString(16)"), "10000")
        for b in ["[0x00]", "[0x00, 0xd8]", "[0x00, 0xd8, 0x00, 0x00]", "[0x00, 0xdc, 0x00, 0x00]", "[0x00, 0xdc, 0x00, 0xd8]"] {
            XCTAssertEqual(js("try { new TextDecoder('utf-16le', {fatal:true}).decode(new Uint8Array(\(b))); return 'no' } catch (e) { return e.name }"),
                           "TypeError", b)
        }
        // textdecoder-byte-order-marks.any.js
        XCTAssertEqual(js("return new TextDecoder('utf-16be').decode(new Uint8Array([0xFE,0xFF,0x00,0x7A]))"), "z")
        XCTAssertEqual(js("return new TextDecoder('utf-8').decode(new Uint8Array([0xFF,0xFE,0x7A,0x00])).length"), "4")
        XCTAssertEqual(js("return new TextDecoder('utf-16be').decode(new Uint8Array([0xFF,0xFE,0x7A,0x00])).charCodeAt(0).toString(16)"), "fffe")
        // textdecoder-copy.any.js / arguments: views, DataView, ArrayBuffer, empty / undefined input
        XCTAssertEqual(js("var b=new Uint8Array([0x41,0x42,0x43,0x44]).buffer; return new TextDecoder().decode(new Uint8Array(b,1,2)) + new TextDecoder().decode(new DataView(b,2)) + new TextDecoder().decode(b)"),
                       "BCCDABCD")
        XCTAssertEqual(js("return JSON.stringify([new TextDecoder().decode(), new TextDecoder().decode(undefined), new TextDecoder().decode(new Uint8Array(0))])"),
                       "[\"\",\"\",\"\"]")
        XCTAssertEqual(js("try { new TextDecoder().decode(null) } catch (e) { return e.name }"), "TypeError")
    }

    func testWPTStreaming() {
        // textdecoder-streaming.any.js: every chunk size over a mixed string, for utf-8 / utf-16le / utf-16be
        let src = """
        var str = 'A\\u0000\\u007F\\u0080\\u00FF\\u0100\\u07FF\\u0800\\u0FFF\\u1000\\uFFFD\\uFFFF\\uD800\\uDC00\\uDBFF\\uDFFF';
        var enc = {
          'utf-8': Array.from(new TextEncoder().encode(str)),
          'utf-16le': [], 'utf-16be': []
        };
        for (var i = 0; i < str.length; i++) { var c = str.charCodeAt(i);
          enc['utf-16le'].push(c & 0xFF, c >> 8); enc['utf-16be'].push(c >> 8, c & 0xFF); }
        var bad = [];
        ['utf-8', 'utf-16le', 'utf-16be'].forEach(function (label) {
          var bytes = enc[label];
          for (var len = 1; len <= 5; len++) {
            var d = new TextDecoder(label), out = '';
            for (var i = 0; i < bytes.length; i += len) out += d.decode(new Uint8Array(bytes.slice(i, i + len)), {stream: true});
            out += d.decode();
            if (out !== str) bad.push(label + '/' + len);
          }
        });
        return bad.join() || 'ok';
        """
        XCTAssertEqual(js(src), "ok")
        // textdecoder-eof.any.js
        XCTAssertEqual(js("return new TextDecoder().decode(new Uint8Array([0xF0])) === '\\uFFFD'"), "true")
        XCTAssertEqual(js("var d=new TextDecoder(); return (d.decode(new Uint8Array([0xF0]),{stream:true}) === '') + ',' + (d.decode() === '\\uFFFD') + ',' + (d.decode() === '')"),
                       "true,true,true")
        // single-byte and x-user-defined in a stream keep no state
        XCTAssertEqual(js("var d=new TextDecoder('koi8-r'); return d.decode(new Uint8Array([0xC1]),{stream:true}) + d.decode(new Uint8Array([0xC2]))"), "аб")
    }

    func testSingleByteAndLegacy() {
        // windows-1252 is the latin1 / ascii decoder; 0x80 -> euro, 0x81 is mapped through (C1 control)
        XCTAssertEqual(js("return Array.from(new TextDecoder('latin1').decode(new Uint8Array([0x80,0x81,0x9F,0xFF]))).map(function(c){return c.charCodeAt(0).toString(16)}).join()"),
                       "20ac,81,178,ff")
        XCTAssertEqual(js("return new TextDecoder('windows-1253').decode(new Uint8Array([0xAA])).charCodeAt(0).toString(16)"), "fffd")
        XCTAssertEqual(js("return new TextDecoder('iso-8859-8-i').decode(new Uint8Array([0xE0]))"), "א")
        XCTAssertEqual(js("return new TextDecoder('x-user-defined').decode(new Uint8Array([0x7F,0x80])).charCodeAt(1).toString(16)"), "f780")
        // multi-byte via CoreFoundation
        XCTAssertEqual(js("return new TextDecoder('shift_jis').decode(new Uint8Array([0x93,0xfa,0x96,0x7b]))"), "日本")
        XCTAssertEqual(js("return new TextDecoder('gbk').decode(new Uint8Array([0x80,0xC4,0xE3]))"), "€你")
        XCTAssertEqual(js("var d=new TextDecoder('euc-kr'); return d.decode(new Uint8Array([0xc7]),{stream:true}) + '|' + d.decode(new Uint8Array([0xd1]))"), "|한")
    }

    // MARK: WPT html/webappapis/atob (base64.any.js)

    func testWPTBase64() {
        let atobCases: [(String, String?)] = [
            ("''", ""), ("'abcd'", "i\u{b7}\u{1d}"), ("' abcd'", "i\u{b7}\u{1d}"), ("'abcd '", "i\u{b7}\u{1d}"),
            ("' abcd==='", nil), ("'abcd=== '", nil), ("'abcd ==='", nil), ("'a'", nil), ("'ab'", "i"), ("'abc'", "i\u{b7}"),
            ("'abcde'", nil), ("'\\uD800\\uDC00'", nil), ("'='", nil), ("'=='", nil), ("'==='", nil), ("'===='", nil),
            ("'====='", nil), ("'a='", nil), ("'a=='", nil), ("'a==='", nil), ("'a===='", nil), ("'a====='", nil),
            ("'ab='", nil), ("'ab=='", "i"), ("'ab==='", nil), ("'abc='", "i\u{b7}"), ("'abc=='", nil), ("'abcd='", nil),
            ("'ab\\tcd'", "i\u{b7}\u{1d}"), ("'ab\\ncd'", "i\u{b7}\u{1d}"), ("'ab\\fcd'", "i\u{b7}\u{1d}"),
            ("'ab\\rcd'", "i\u{b7}\u{1d}"), ("'ab cd'", "i\u{b7}\u{1d}"), ("'ab\\u00a0cd'", nil), ("'ab\\tcd'", "i\u{b7}\u{1d}"),
            ("'A\\u0000B'", nil), ("'_-'", nil), ("'+/'", "\u{fb}"), ("'Zm9v'", "foo"), ("'Zm9v Zm9v'", "foofoo"),
            ("'Zm9vYmFy'", "foobar"), ("undefined", nil), ("null", "\u{9e}\u{e9}e"), ("7", nil), ("12", "\u{d7}"),
            ("1.5", nil), ("true", "\u{b6}\u{bb}\u{9e}"), ("false", nil), ("NaN", "5\u{a3}"), ("-Infinity", nil),
            ("Infinity", "\"w\u{e2}\u{9e}+r"), ("0", nil), ("-0", nil), ("{toString: function(){ return 'foo' }}", "~\u{8a}"),
            ("{toString: function(){ return 'abcd' }}", "i\u{b7}\u{1d}"),
        ]
        for (input, exp) in atobCases {
            let got = js("try { var s = atob(\(input)); return 'OK ' + Array.from(s).map(function(c){return c.charCodeAt(0)}).join() } catch (e) { return e.name }")
            if let exp {
                XCTAssertEqual(got, "OK " + exp.unicodeScalars.map { String($0.value) }.joined(separator: ","), input)
            } else {
                XCTAssertEqual(got, "InvalidCharacterError", input)
            }
        }
        // btoa: every Latin-1 string round-trips; anything above U+00FF throws
        XCTAssertEqual(js("var s=''; for (var i=0;i<256;i++) s+=String.fromCharCode(i); return atob(btoa(s)) === s"), "true")
        XCTAssertEqual(js("return [btoa('a'), btoa('ab'), btoa('abc'), btoa('\\u00ff\\u00fe\\u00fd')].join()"), "YQ==,YWI=,YWJj,//79")
        XCTAssertEqual(js("try { btoa('\\u0100'); } catch (e) { return e.name + '|' + e.code + '|' + e.message + '|' + (e instanceof DOMException) }"),
                       "InvalidCharacterError|5|The string to be encoded contains characters outside of the Latin1 range|true")
        XCTAssertEqual(js("var a = String.fromCharCode(0x100) + 'x'; try { btoa(a.slice(1) + '\\u2603') } catch (e) { return e.name }"), "InvalidCharacterError")
    }

    // MARK: Scopes, laziness, leaks

    func testWorkerScopeAndNone() {
        make(.worker)
        XCTAssertEqual(js("return [typeof TextEncoder, typeof TextDecoder, typeof atob, typeof btoa, btoa('hi')].join()"),
                       "function,function,function,function,aGk=")
        make(.none)
        XCTAssertEqual(js("return [typeof TextEncoder, typeof TextDecoder, typeof atob, typeof btoa].join()"),
                       "undefined,undefined,undefined,undefined")
    }

    func testLazyGlobals() {
        // Nothing is made until touched; enumeration shows the entries in table order.
        XCTAssertEqual(js("return Object.keys(globalThis).filter(function(k){return /^(atob|btoa)$/.test(k)}).join()"), "atob,btoa")
        XCTAssertEqual(js("return JSON.stringify(Object.getOwnPropertyDescriptor(globalThis,'btoa').writable) + atob.name + btoa.length"),
                       "trueatob1")
        XCTAssertEqual(js("atob = 5; return typeof atob"), "number")
        XCTAssertEqual(js("return Object.getOwnPropertyNames(globalThis).filter(function(k){return /^Text(En|De)coder$/.test(k)}).length"), "2")
    }

    func testNoLeaks() {
        let before = justPayloadLive
        for _ in 0..<3 {
            _ = js("""
            var d = new TextDecoder('utf-8', {fatal: false}); var e = new TextEncoder();
            for (var i = 0; i < 50; i++) { d.decode(e.encode('h\\u00e9llo \\u{1F600}' + i), {stream: true}); e.encodeInto('abc', new Uint8Array(2)); }
            d.decode(); new TextDecoder('shift_jis').decode(new Uint8Array([0x93]), {stream: true});
            try { new TextDecoder('nope') } catch (x) {}
            try { atob('*') } catch (x) {}
            return btoa(atob('YWJj'));
            """)
        }
        _ = rt.collectGarbage()
        XCTAssertEqual(justPayloadLive, before)
    }
}
