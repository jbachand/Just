// URLInterfaceTests — BRG-05b. URL / URLSearchParams (Tools/just-idl/Overlay/url.idl -> Bindings/Web.generated.swift,
// impls DOM/URL.swift): a shape / behaviour / error-text table, WPT url/urlsearchparams-* cases ported as Swift tests,
// the searchParams live link, the blob URL host hook and leak checks.

import XCTest
@testable import Just

final class URLInterfaceTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// Runs a function body: "OK <String(value)>" or "<ErrorName>: <message>".
    private func run(_ body: String) -> String {
        let src = "(function(){try{var r=(function(){\(body)})();return 'OK '+String(r)}catch(e){return (e&&e.name)+': '+(e&&e.message)}})()"
        let v = ctx.eval(source: src, filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return "uncaught " + justErrorText(h, e)
        }
        return justToSwiftString(h, v) ?? "?"
    }

    // MARK: Shape, behaviour and texts

    /// (body, expected) rows: the interface shape / descriptors / lengths (WebKit's member order), behaviour, and
    /// the error texts (web-API texts from JeffJS's StdLib where it has one, else the binding runtime's).
    private static let table: [(String, String)] = [
        (#"return Reflect.ownKeys(URL.prototype).map(String).join()"#,
         #"OK constructor,href,origin,protocol,username,password,host,hostname,port,pathname,hash,search,searchParams,toJSON,toString,Symbol(Symbol.toStringTag)"#),
        (#"return Reflect.ownKeys(URL).map(String).join()"#,
         #"OK length,name,prototype,parse,canParse,createObjectURL,revokeObjectURL"#),
        (#"return Reflect.ownKeys(URLSearchParams.prototype).map(String).join()"#,
         #"OK constructor,size,append,delete,get,getAll,has,set,sort,entries,keys,values,forEach,toString,Symbol(Symbol.iterator),Symbol(Symbol.toStringTag)"#),
        (#"return Reflect.ownKeys(URLSearchParams).map(String).join()"#,
         #"OK length,name,prototype"#),
        (#"return [URL.length, URLSearchParams.length, URL.parse.length, URL.canParse.length, URL.createObjectURL.length, URL.revokeObjectURL.length, URL.prototype.toJSON.length, URL.prototype.toString.length].join()"#,
         #"OK 1,0,1,1,1,1,0,0"#),
        (#"return [URLSearchParams.prototype.append.length, URLSearchParams.prototype.delete.length, URLSearchParams.prototype.get.length, URLSearchParams.prototype.getAll.length, URLSearchParams.prototype.has.length, URLSearchParams.prototype.set.length, URLSearchParams.prototype.sort.length, URLSearchParams.prototype.forEach.length, URLSearchParams.prototype.entries.length, URLSearchParams.prototype.toString.length].join()"#,
         #"OK 2,1,1,1,1,2,0,1,0,0"#),
        (#"return JSON.stringify(Object.getOwnPropertyDescriptor(URL.prototype, 'href')).replace(/function[^"]*/g,'f') + typeof Object.getOwnPropertyDescriptor(URL.prototype, 'href').set"#,
         #"OK {"enumerable":true,"configurable":true}function"#),
        (#"return typeof Object.getOwnPropertyDescriptor(URL.prototype, 'origin').set + typeof Object.getOwnPropertyDescriptor(URL.prototype, 'searchParams').set"#,
         #"OK undefinedundefined"#),
        (#"return JSON.stringify(Object.getOwnPropertyDescriptor(URL.prototype, 'toString'))"#,
         #"OK {"writable":true,"enumerable":true,"configurable":true}"#),
        (#"return Object.getOwnPropertyDescriptor(URL.prototype, 'toString').enumerable + ',' + Object.getOwnPropertyDescriptor(URLSearchParams.prototype, 'toString').enumerable + ',' + Object.getOwnPropertyDescriptor(URL, 'canParse').enumerable"#,
         #"OK true,true,true"#),
        (#"return URLSearchParams.prototype[Symbol.iterator] === URLSearchParams.prototype.entries"#,
         #"OK true"#),
        (#"return Object.prototype.toString.call(new URL('http://a/')) + Object.prototype.toString.call(new URLSearchParams())"#,
         #"OK [object URL][object URLSearchParams]"#),
        (#"return Object.prototype.toString.call(new URLSearchParams().entries())"#,
         #"OK [object URLSearchParams Iterator]"#),
        (#"return Reflect.ownKeys(Object.getPrototypeOf(new URLSearchParams().entries())).map(String).join()"#,
         #"OK next,Symbol(Symbol.toStringTag)"#),
        (#"return Object.getPrototypeOf(Object.getPrototypeOf(new URLSearchParams().entries())) === Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]()))"#,
         #"OK true"#),
        (#"return Object.getPrototypeOf(new URLSearchParams().entries()).next.call({})"#,
         #"TypeError: Cannot call next() on a non-Iterator object"#),
        (#"return typeof webkitURL + ',' + (globalThis.webkitURL === URL)"#,
         #"OK function,true"#),
        (#"return JSON.stringify(Object.getOwnPropertyDescriptor(globalThis, 'URL')).replace(/function[^"]*/g,'f')"#,
         #"OK {"writable":true,"enumerable":false,"configurable":true}"#),
        (#"return URL()"#,
         #"TypeError: Constructor requires 'new' operator"#),
        (#"return URLSearchParams()"#,
         #"TypeError: Constructor requires 'new' operator"#),
        (#"return new URL()"#,
         #"TypeError: Not enough arguments"#),
        (#"return new URL('foo')"#,
         #"TypeError: Failed to construct 'URL': Invalid URL"#),
        (#"return new URL('foo', 'bar')"#,
         #"TypeError: Failed to construct 'URL': Invalid URL"#),
        (#"return new URL('http://a b/')"#,
         #"TypeError: Failed to construct 'URL': Invalid URL"#),
        (#"return new URL('/x', 'http://example.org/a/b').href"#,
         #"OK http://example.org/x"#),
        (#"return new URL('foo', undefined)"#,
         #"TypeError: Failed to construct 'URL': Invalid URL"#),
        (#"return new URL({toString(){throw new RangeError('ts')}})"#,
         #"RangeError: ts"#),
        (#"return new URL(Symbol())"#,
         #"TypeError: Cannot convert a symbol to a string"#),
        (#"return URL.parse('foo')"#,
         #"OK null"#),
        (#"return URL.parse('/x', 'http://example.org/').href"#,
         #"OK http://example.org/x"#),
        (#"return URL.parse()"#,
         #"TypeError: Not enough arguments"#),
        (#"return URL.canParse()"#,
         #"TypeError: Not enough arguments"#),
        (#"return URL.canParse('foo') + ',' + URL.canParse('http://a') + ',' + URL.canParse('x', 'http://a/')"#,
         #"OK false,true,true"#),
        (#"return URL.canParse.call(1, 'http://a')"#,
         #"OK true"#),
        (#"return URL.parse('http://a/') instanceof URL"#,
         #"OK true"#),
        (#"return String(new URL('http://u:p@Example.COM:80/a/../b?q=1#h'))"#,
         #"OK http://u:p@example.com/b?q=1#h"#),
        (#"return JSON.stringify(new URL('http://a/b?c#d'))"#,
         #"OK "http://a/b?c#d""#),
        (#"return new URL('http://a/').toJSON.call({})"#,
         #"TypeError: Can only call URL.toJSON on instances of URL"#),
        (#"return URL.prototype.toString.call({})"#,
         #"TypeError: Can only call URL.toString on instances of URL"#),
        (#"return Object.getOwnPropertyDescriptor(URL.prototype, 'href').get.call({})"#,
         #"TypeError: The URL.href getter can only be used on instances of URL"#),
        (#"return Object.getOwnPropertyDescriptor(URL.prototype, 'href').set.call({}, 'x')"#,
         #"TypeError: The URL.href setter can only be used on instances of URL"#),
        (#"return Object.getOwnPropertyDescriptor(URL.prototype, 'search').get.call({})"#,
         #"TypeError: The URL.search getter can only be used on instances of URL"#),
        (#"return URL.prototype.href"#,
         #"TypeError: The URL.href getter can only be used on instances of URL"#),
        (#"var u = new URL('http://a/'); u.href = 'foo'; return u.href"#,
         #"TypeError: Type error"#),
        (#"var u = new URL('http://a/'); u.href = 'https://b/'; return u.href"#,
         #"OK https://b/"#),
        (#"var u = new URL('http://a/'); return [u.protocol, u.username, u.password, u.host, u.hostname, u.port, u.pathname, u.search, u.hash, u.origin].join('|')"#,
         #"OK http:|||a|a||/|||http://a"#),
        (#"var u = new URL('http://a/'); u.protocol = 'https'; u.username = 'x'; u.password = 'y'; u.port = '8080'; u.pathname = 'p q'; u.search = 'a b'; u.hash = 'h h'; return u.href"#,
         #"OK https://x:y@a:8080/p%20q?a%20b#h%20h"#),
        (#"var u = new URL('http://a/'); u.port = 'abc'; u.host = 'b:99'; return u.href"#,
         #"OK http://b:99/"#),
        (#"var u = new URL('http://a/'); return u.searchParams === u.searchParams"#,
         #"OK true"#),
        (#"var u = new URL('http://a/?x=1&y=2'); return u.searchParams.get('y') + ',' + u.searchParams.size"#,
         #"OK 2,2"#),
        (#"var u = new URL('http://a/?x=1'); u.searchParams.append('z', 'a b'); return u.href"#,
         #"OK http://a/?x=1&z=a+b"#),
        (#"var u = new URL('http://a/?x=1'); var sp = u.searchParams; u.search = '?q=9'; return sp.get('q') + ',' + sp.get('x')"#,
         #"OK 9,null"#),
        (#"var u = new URL('http://a/?x=1'); u.searchParams.delete('x'); return u.href + '|' + u.search"#,
         #"OK http://a/|"#),
        (#"var u = new URL('http://a/#f'); u.searchParams.append('a', '1'); return u.href"#,
         #"OK http://a/?a=1#f"#),
        (#"var u = new URL('http://a/?b=2&a=1&b=1'); u.searchParams.sort(); return u.href"#,
         #"OK http://a/?a=1&b=2&b=1"#),
        (#"var u = new URL('http://a/?x=1'); u.href = 'http://b/?k=v'; return u.searchParams.get('k')"#,
         #"OK v"#),
        (#"var u = new URL('http://a/?%20x'); u.searchParams.sort(); return u.search"#,
         #"OK ?+x="#),
        (#"var u = new URL('data:text/plain,hi  ?x'); u.searchParams.delete('x'); return JSON.stringify(u.href)"#,
         #"OK "data:text/plain,hi %20""#),
        (#"return new URL('blob:https://example.com/x').origin + ',' + new URL('file:///x').origin"#,
         #"OK https://example.com,file://"#),
        (#"return new URLSearchParams('?a=1&b=2&a=3').getAll('a').join()"#,
         #"OK 1,3"#),
        (#"return new URLSearchParams('a=1&b').toString()"#,
         #"OK a=1&b="#),
        (#"return new URLSearchParams([['a','1'],['b','2']]).toString()"#,
         #"OK a=1&b=2"#),
        (#"return new URLSearchParams([['a','1','2']])"#,
         #"TypeError: Type error"#),
        (#"return new URLSearchParams([['a']])"#,
         #"TypeError: Type error"#),
        (#"return new URLSearchParams([1])"#,
         #"TypeError: Value is not a sequence"#),
        (#"return new URLSearchParams({a: '1', b: 2}).toString()"#,
         #"OK a=1&b=2"#),
        (#"return new URLSearchParams(new URLSearchParams('x=1')).toString()"#,
         #"OK x=1"#),
        (#"return new URLSearchParams(null).toString()"#,
         #"OK null="#),
        (#"return new URLSearchParams(undefined).toString()"#,
         #"OK "#),
        (#"return new URLSearchParams(123).toString()"#,
         #"OK 123="#),
        (#"return new URLSearchParams({[Symbol.iterator]: 1})"#,
         #"TypeError: Value is not a sequence"#),
        (#"return new URLSearchParams({[Symbol.iterator]: function(){ return 1 }})"#,
         #"TypeError: Iterator result interface is not an object."#),
        (#"return new URLSearchParams('a=b+c%20d&e=%zz').get('a') + '|' + new URLSearchParams('a=b+c%20d&e=%zz').get('e')"#,
         #"OK b c d|%zz"#),
        (#"return new URLSearchParams('a=1').get('b')"#,
         #"OK null"#),
        (#"return new URLSearchParams('a=1').get()"#,
         #"TypeError: Not enough arguments"#),
        (#"return new URLSearchParams('a=1').append('x')"#,
         #"TypeError: Not enough arguments"#),
        (#"return new URLSearchParams('a=1&a=2&b=3').has('a', '2') + ',' + new URLSearchParams('a=1').has('a', '2') + ',' + new URLSearchParams('a=1').has('a', undefined)"#,
         #"OK true,false,true"#),
        (#"var p = new URLSearchParams('a=1&a=2&b=3'); p.delete('a', '2'); return p.toString()"#,
         #"OK a=1&b=3"#),
        (#"var p = new URLSearchParams('a=1&a=2&b=3&a=4'); p.set('a', 'x'); return p.toString()"#,
         #"OK a=x&b=3"#),
        (#"var p = new URLSearchParams('z=1&a=2&😀=3&�=4&a=0'); p.sort(); return p.toString()"#,
         #"OK a=2&a=0&z=1&%F0%9F%98%80=3&%EF%BF%BD=4"#),
        (#"var p = new URLSearchParams('a=1&b=2'); var out = []; p.forEach(function(v, k, o){ out.push(k + '=' + v + (o === p)) }); return out.join()"#,
         #"OK a=1true,b=2true"#),
        (#"var p = new URLSearchParams('a=1&b=2'); var out = []; for (var e of p) out.push(e.join(':')); return out.join()"#,
         #"OK a:1,b:2"#),
        (#"var p = new URLSearchParams('a=1&b=2'); var out = []; for (var k of p.keys()) out.push(k); for (var v of p.values()) out.push(v); return out.join()"#,
         #"OK a,b,1,2"#),
        (#"var p = new URLSearchParams('a=1&b=2&c=3'); var it = p.entries(); it.next(); p.delete('a'); return JSON.stringify(it.next())"#,
         #"OK {"value":["c","3"],"done":false}"#),
        (#"var p = new URLSearchParams('a=1'); var it = p.entries(); it.next(); return JSON.stringify(it.next()) + JSON.stringify(it.next())"#,
         #"OK {"done":true}{"done":true}"#),
        (#"return URLSearchParams.prototype.forEach.call({}, function(){})"#,
         #"TypeError: Can only call URLSearchParams.forEach on instances of URLSearchParams"#),
        (#"return new URLSearchParams().forEach()"#,
         #"TypeError: URLSearchParams.forEach: callback is not a function"#),
        (#"return new URLSearchParams('a=1').forEach(1)"#,
         #"TypeError: URLSearchParams.forEach: callback is not a function"#),
        (#"return URLSearchParams.prototype.entries.call({})"#,
         #"TypeError: Can only call URLSearchParams.entries on instances of URLSearchParams"#),
        (#"return URLSearchParams.prototype.append.call({}, 'a', 'b')"#,
         #"TypeError: Can only call URLSearchParams.append on instances of URLSearchParams"#),
        (#"return Object.getOwnPropertyDescriptor(URLSearchParams.prototype, 'size').get.call({})"#,
         #"TypeError: The URLSearchParams.size getter can only be used on instances of URLSearchParams"#),
        (#"return URLSearchParams.prototype.toString.call({})"#,
         #"TypeError: Can only call URLSearchParams.toString on instances of URLSearchParams"#),
        (#"return String(new URLSearchParams('a=é&b=~*-._ !\'()'))"#,
         #"OK a=%C3%A9&b=%7E*-._+%21%27%28%29"#),
        (#"return new URLSearchParams({a: '\uD800'}).toString()"#,
         #"OK a=%EF%BF%BD"#),
        (#"return new URL('http://a/\uD800').pathname"#,
         #"OK /%EF%BF%BD"#),
        (#"return URL.createObjectURL()"#,
         #"TypeError: Not enough arguments"#),
        (#"return URL.createObjectURL({})"#,
         #"TypeError: Type error"#),
        (#"return URL.createObjectURL('x')"#,
         #"TypeError: Type error"#),
        (#"return URL.revokeObjectURL()"#,
         #"TypeError: Not enough arguments"#),
        (#"return URL.revokeObjectURL('blob:nope')"#,
         #"OK undefined"#),
        (#"return URL.revokeObjectURL({toString(){throw new RangeError('r')}})"#,
         #"RangeError: r"#),
        (#"return URL.createObjectURL.name + ',' + URL.parse.name + ',' + URL.prototype.toJSON.name + ',' + Object.getOwnPropertyDescriptor(URL.prototype, 'href').get.name + ',' + Object.getOwnPropertyDescriptor(URL.prototype, 'href').set.name"#,
         #"OK createObjectURL,parse,toJSON,get href,set href"#),
        (#"return Object.getPrototypeOf(new URLSearchParams().keys()).next.name + ',' + Object.getPrototypeOf(new URLSearchParams().keys())[Symbol.toStringTag]"#,
         #"OK next,URLSearchParams Iterator"#),
        (#"return new URL('http://a/').searchParams.constructor === URLSearchParams"#,
         #"OK true"#),
        (#"var u = new URL('http://a/'); u.foo = 1; return Object.keys(u).join() + '|' + Object.keys(u.searchParams).join()"#,
         #"OK foo|"#),
        (#"return class X extends URL {}, new (class X extends URL {})('http://z/') instanceof URL"#,
         #"OK true"#),
        (#"return new URLSearchParams([['a', '1']], 5).toString()"#,
         #"OK a=1"#),
        (#"return new URLSearchParams({get a(){ return 'g' }}).toString()"#,
         #"OK a=g"#),
        (#"return new URLSearchParams(Object.create({inherited: 1}, {own: {value: 2, enumerable: true}, hid: {value: 3}})).toString()"#,
         #"OK own=2"#),
        (#"return new URLSearchParams([new Set(['a','b'])]).toString()"#,
         #"OK a=b"#),
        (#"return new URLSearchParams([{}]).toString()"#,
         #"TypeError: Value is not a sequence"#),
        (#"return new URLSearchParams(['ab']).toString()"#,
         #"TypeError: Value is not a sequence"#),
    ]

    func testShapeBehaviourAndTexts() {
        for (body, expected) in Self.table { XCTAssertEqual(run(body), expected, body) }
        XCTAssertGreaterThan(Self.table.count, 100)
    }

    // MARK: WPT url/urlsearchparams-*.any.js (ported as (body, expected) cases; bodies use only what the front end
    // compiles today, expectations are the WPT assertions' values)

    private func check(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (body, expected) in cases { XCTAssertEqual(run(body), expected, body, file: file, line: line) }
    }

    func testWPTConstructor() {
        check([
            ("return new URLSearchParams().toString()", "OK "),
            ("return new URLSearchParams('').toString()", "OK "),
            ("return new URLSearchParams('a=b').toString()", "OK a=b"),
            ("var p = new URLSearchParams('a=b'); return new URLSearchParams(p).toString() + (p.toString() === new URLSearchParams(p).toString())", "OK a=btrue"),
            ("return new URLSearchParams({}).toString()", "OK "),
            ("return new URLSearchParams('?a=b').toString()", "OK a=b"),
            ("return new URLSearchParams('??a=b').toString()", "OK %3Fa=b"),
            ("var p = new URLSearchParams('a=b+c'); return p.get('a')", "OK b c"),
            ("var p = new URLSearchParams('a+b=c'); return p.get('a b')", "OK c"),
            ("var p = new URLSearchParams('a=b c'); return p.get('a')", "OK b c"),
            ("var p = new URLSearchParams('a=b\\u0000c'); return p.get('a') === 'b\\u0000c'", "OK true"),
            ("var p = new URLSearchParams('a=b%00c'); return p.get('a') === 'b\\u0000c'", "OK true"),
            ("var p = new URLSearchParams('a\\u2384=b'); return p.get('a\\u2384')", "OK b"),
            ("var p = new URLSearchParams('a%E2%8E%84=b'); return p.get('a\\u2384')", "OK b"),
            ("var p = new URLSearchParams('a=b\\uD83D\\uDCA9c'); return p.get('a') === 'b\\uD83D\\uDCA9c'", "OK true"),
            ("var p = new URLSearchParams('a=b%f0%9f%92%a9c'); return p.get('a') === 'b\\uD83D\\uDCA9c'", "OK true"),
            ("var p = new URLSearchParams('a=%ff'); return p.get('a') === '\\uFFFD'", "OK true"),
            ("var p = new URLSearchParams([]); return p.toString()", "OK "),
            ("var p = new URLSearchParams([['a', 'b'], ['c', 'd']]); return p.get('a') + p.get('c')", "OK bd"),
            ("return new URLSearchParams([[1, 2]]).get('1')", "OK 2"),
            ("return new URLSearchParams([['a', 'b', 'c']])", "TypeError: Type error"),
            ("return new URLSearchParams([['a']])", "TypeError: Type error"),
            ("var p = new URLSearchParams({'+': '%C2'}); return p.toString()", "OK %2B=%25C2"),
            ("var p = new URLSearchParams({c: 'x', a: '?'}); return p.toString()", "OK c=x&a=%3F"),
            ("var p = new URLSearchParams({'\\uD835x': '1', 'xx': '2', '\\uD83Dx': '3'}); return p.get('\\uFFFDx')", "OK 3"),
            ("var p = new URLSearchParams({'a\\0b': '42', 'c\\uD83D': '23', 'd\\u1234': 'foo'}); return p.toString()", "OK a%00b=42&c%EF%BF%BD=23&d%E1%88%B4=foo"),
            ("var o = {}; o[Symbol.iterator] = function(){ var i = 0; return {next: function(){ return i++ ? {done: true} : {value: ['x', 'y'], done: false} }} }; return new URLSearchParams(o).toString()", "OK x=y"),
            ("return new URLSearchParams(function(){}).toString()", "OK "),
        ])
    }

    func testWPTAppendDeleteGetHasSet() {
        check([
            ("var p = new URLSearchParams(); p.append('a', 'b'); p.append('a', 'c'); return p.toString()", "OK a=b&a=c"),
            ("var p = new URLSearchParams(); p.append('', ''); return p.toString()", "OK ="),
            ("var p = new URLSearchParams(); p.append(null, null); return p.toString()", "OK null=null"),
            ("var p = new URLSearchParams(); p.append('first', 1); p.append('second', 2); p.append('third', ''); p.append('first', 10); return p.getAll('first').join() + '|' + p.get('third')", "OK 1,10|"),
            ("var p = new URLSearchParams('a=b&c=d'); p.delete('a'); return p.toString()", "OK c=d"),
            ("var p = new URLSearchParams('a=a&b=b&a=a&c=c'); p.delete('a'); return p.toString()", "OK b=b&c=c"),
            ("var p = new URLSearchParams('a=a&=&b=b&c=c'); p.delete(''); return p.toString()", "OK a=a&b=b&c=c"),
            ("var p = new URLSearchParams('a=a&null=null&b=b'); p.delete(null); return p.toString()", "OK a=a&b=b"),
            ("var p = new URLSearchParams('param1=val1&param2=val2'); p.delete('param1', 'val1'); return p.toString()", "OK param2=val2"),
            ("var p = new URLSearchParams('a=1&a=2&a=null&a=3&b=4'); p.delete('a', undefined); return p.toString()", "OK b=4"),
            ("var p = new URLSearchParams('a=1&a=2&a=null&a=3&b=4'); p.delete('a', null); return p.toString()", "OK a=1&a=2&a=3&b=4"),
            ("var p = new URLSearchParams('a=b&c=d'); return p.get('a') + p.get('c') + p.get('e')", "OK bdnull"),
            ("var p = new URLSearchParams('a=b&c=d&&a=e'); return p.get('a')", "OK b"),
            ("var p = new URLSearchParams('=b&c=d'); return p.get('')", "OK b"),
            ("var p = new URLSearchParams('a=&c=d&a=e'); return JSON.stringify(p.getAll('a'))", "OK [\"\",\"e\"]"),
            ("var p = new URLSearchParams('a=b&c=d'); return p.has('a') + ',' + p.has('c') + ',' + p.has('e')", "OK true,true,false"),
            ("var p = new URLSearchParams('a=b&c=d&&'); p.append('first', 1); p.append('first', 2); return p.has('first') + ',' + p.has('first', 2) + ',' + p.has('first', 3)", "OK true,true,false"),
            ("var p = new URLSearchParams('a=b&c=d'); p.set('a', 'B'); return p.toString()", "OK a=B&c=d"),
            ("var p = new URLSearchParams('a=b&c=d&a=e'); p.set('a', 'B'); return p.toString()", "OK a=B&c=d"),
            ("var p = new URLSearchParams('a=1&a=2&a=3'); p.set('e', 'f'); return p.toString()", "OK a=1&a=2&a=3&e=f"),
            ("var p = new URLSearchParams('a=1&b=2&a=3'); return p.size", "OK 3"),
            ("var p = new URLSearchParams('a=1&b=2&a=3'); p.delete('a'); p.append('x', '1'); return p.size", "OK 2"),
            ("var u = new URL('http://localhost/query?a=1&b=2&a=3'); var s = u.searchParams; u.search = '?'; return s.size + ',' + u.href", "OK 0,http://localhost/query?"),
        ])
    }

    func testWPTForEachAndIteration() {
        check([
            ("var p = new URLSearchParams('a=1&b=2&c=3'); var k = [], v = []; p.forEach(function(value, key){ k.push(key); v.push(value) }); return k.join() + '|' + v.join()", "OK a,b,c|1,2,3"),
            ("var a = new URL('http://a.b/c?a=1&b=2&c=3&d=4'); var b = a.searchParams; var c = []; for (var i of b) { a.search = 'x=1&y=2&z=3'; c.push(i.join('=')) } return c.join()", "OK a=1,y=2,z=3"),
            ("var a = new URL('http://a.b/c'); var n = 0; for (var i of a.searchParams) n++; return n", "OK 0"),
            ("var url = new URL('http://localhost/query?param0=0&param1=1&param2=2'); var sp = url.searchParams; var seen = []; for (var p of sp) { if (p[0] === 'param0') sp.delete('param1'); seen.push(p[0]) } return seen.join()", "OK param0,param2"),
            ("var sp = new URLSearchParams('a=1&b=2'); var it = sp[Symbol.iterator](); return Object.getPrototypeOf(it)[Symbol.toStringTag]", "OK URLSearchParams Iterator"),
        ])
    }

    func testWPTSort() {
        // urlsearchparams-sort.any.js (input -> entries joined); the sort is stable and by UTF-16 code units.
        let rows: [(String, String)] = [
            ("z=b&a=b&z=a&a=a", "a=b,a=a,z=b,z=a"),
            ("\\uFFFD=x&\\uFFFC&\\uFFFD=a", "\\uFFFC=,\\uFFFD=x,\\uFFFD=a"),
            ("\\u00e9&e\\uFFFD&e\\u0301", "e\\u0301=,e\\uFFFD=,\\u00e9="),
            ("z=z&a=a&z=y&a=b&z=x&a=c&z=w&a=d&z=v&a=e&z=u&a=f&z=t&a=g", "a=a,a=b,a=c,a=d,a=e,a=f,a=g,z=z,z=y,z=x,z=w,z=v,z=u,z=t"),
            ("bbb&bb&aaa&aa=x&aa=y", "aa=x,aa=y,aaa=,bb=,bbb="),
            ("z=z&=f&=t&=x", "=f,=t,=x,z=z"),
            ("a\\uD83C\\uDF08&a\\uD83D\\uDCA9", "a\\uD83C\\uDF08=,a\\uD83D\\uDCA9="),
        ]
        for (input, out) in rows {
            let body = "var p = new URLSearchParams('\(input)'); p.sort(); var r = []; for (var e of p) r.push(e[0] + '=' + e[1]); return r.join() === '\(out)'"
            XCTAssertEqual(run(body), "OK true", input)
            let body2 = "var u = new URL('?\(input)', 'https://example/'); u.searchParams.sort(); var r = []; for (var e of new URLSearchParams(u.search)) r.push(e[0] + '=' + e[1]); return r.join() === '\(out)'"
            XCTAssertEqual(run(body2), "OK true", "URL " + input)
        }
        check([("var u = new URL('http://example.com/?'); u.searchParams.sort(); return u.href + '|' + u.search", "OK http://example.com/|")])
    }

    func testWPTStringifier() {
        check([
            ("var p = new URLSearchParams(); p.append('a', 'b c'); return p + ''", "OK a=b+c"),
            ("var p = new URLSearchParams(); p.append('a', ''); p.append('', 'b'); return p + ''", "OK a=&=b"),
            ("var p = new URLSearchParams(); p.append('a', 'b%c'); return p + ''", "OK a=b%25c"),
            ("var p = new URLSearchParams(); p.append('a', 'b\\0c'); return p + ''", "OK a=b%00c"),
            ("var p = new URLSearchParams(); p.append('a', 'b\\uD83D\\uDCA9c'); return p + ''", "OK a=b%F0%9F%92%A9c"),
            ("var p = new URLSearchParams('a=b&c=d&&e&&'); return p.toString()", "OK a=b&c=d&e="),
            ("var p = new URLSearchParams('a = b &a=b&c=d%20'); return p.toString()", "OK a+=+b+&a=b&c=d+"),
            ("var p = new URLSearchParams('a=&a=b'); return p.toString()", "OK a=&a=b"),
            ("var p = new URLSearchParams('b=%2sf%2a'); return p.toString()", "OK b=%252sf*"),
            ("var p = new URLSearchParams('b=%%2a'); return p.toString()", "OK b=%25*"),
            ("var u = new URL('http://www.example.com/?a=b,c'); var p = u.searchParams; p.append('x', 'y'); return u.toString() + '|' + p.toString()", "OK http://www.example.com/?a=b%2Cc&x=y|a=b%2Cc&x=y"),
            ("var u = new URL('http://www.example.com/'); var p = u.searchParams; p.append('a', 'b c'); return u.href", "OK http://www.example.com/?a=b+c"),
        ])
    }

    // MARK: URL members, live link

    func testURLStaticsAndLiveLink() {
        check([
            ("return URL.parse('https://example.com/a', 'bad base')", "OK null"),
            ("return URL.canParse('a', 'https://b/') + ',' + URL.canParse('a', 'nope')", "OK true,false"),
            ("return URL.parse('a', 'https://b/c/d').href", "OK https://b/c/a"),
            ("var a = URL.parse('https://x/'), b = URL.parse('https://x/'); return a !== b", "OK true"),
            ("var u = new URL('https://x/?a=1'); var s = u.searchParams; u.href = 'https://y/?b=2&c=3'; return s.get('b') + s.size", "OK 22"),
            ("var u = new URL('https://x/?a=1'); var s = u.searchParams; u.search = ''; return s.size + u.href", "OK 0https://x/"),
            ("var u = new URL('https://x/'); var s = u.searchParams; s.set('k', 'v w'); u.hash = 'h'; return u.href", "OK https://x/?k=v+w#h"),
            ("var u = new URL('https://x/?a=b'); u.searchParams.set('a', 'c'); return u.search", "OK ?a=c"),
            ("return new URL('https://x/').toJSON === URL.prototype.toJSON", "OK true"),
            ("var s = new URL('https://x/?q=1').searchParams; return s.get('q')", "OK 1"),
            ("var s = (function(){ return new URL('https://x/?q=1').searchParams })(); s.append('r', '2'); return s.toString()", "OK q=1&r=2"),
        ])
    }

    // MARK: createObjectURL host hook

    private final class Store: JustBlobURLHost {
        var revoked: [String] = []
        func createObjectURL(_ blob: JustBlobContents) -> String? { "blob:null/x" }
        func revokeObjectURL(_ url: String) { revoked.append(url) }
    }

    func testBlobURLHost() {
        // No Blob yet (BRG-09): createObjectURL is "Type error" with or without a host; revoke reaches the host.
        XCTAssertEqual(run("return URL.createObjectURL({})"), "TypeError: Type error")
        let s = Store()
        ctx.blobURLHost = s
        XCTAssertTrue(ctx.blobURLHost === s)
        XCTAssertEqual(run("return URL.createObjectURL({})"), "TypeError: Type error")
        XCTAssertEqual(run("return URL.revokeObjectURL('blob:null/x')"), "OK undefined")
        XCTAssertEqual(s.revoked, ["blob:null/x"])
        ctx.blobURLHost = nil
        XCTAssertEqual(run("return URL.revokeObjectURL('blob:null/y')"), "OK undefined")
        XCTAssertEqual(s.revoked, ["blob:null/x"])
    }

    // MARK: Leaks

    func testNoLeaks() {
        _ = run("return [URL, URLSearchParams, new URL('a:b').searchParams, new URLSearchParams('a=1').entries().next()].length")
        let live = rt.stats.liveObjects, pay = justPayloadLive
        for _ in 0..<3 {
            _ = run("""
                var u = new URL('https://x/?a=1&b=2'); var s = u.searchParams; s.append('c', '3'); u.search = '?z=1';
                var it = s.entries(); it.next(); var t = new URLSearchParams([['a', 'b']]); t.sort();
                var orphan = new URL('https://y/?q=1').searchParams; orphan.append('r', '2');
                var cyc = new URL('https://c/'); cyc.searchParams.self = cyc;
                URL.parse('https://p/'); return s.toString() + orphan.toString()
                """)
            rt.collectGarbage()
        }
        XCTAssertEqual(justPayloadLive, pay)
        XCTAssertEqual(rt.stats.liveObjects, live)
    }
}
