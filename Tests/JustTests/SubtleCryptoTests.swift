// SubtleCryptoTests — Web Crypto secret-key algorithms and CryptoKey (DOM/CryptoSubtle.swift).
// Vectors: RFC 4231 / Wikipedia HMAC, RFC 6070-style PBKDF2-SHA256, RFC 5869 HKDF case 1, NIST SP 800-38A F.2.1 / F.5.1,
// GCM spec test case 1. The same script gives the same answers in WKWebView.

import XCTest
@testable import Just

final class SubtleCryptoTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        ctx.installTimers()
        _ = ctx.eval(source: """
            var log = []; function L(x){ log.push(String(x)) }
            function hx(b){ return Array.from(new Uint8Array(b)).map(function(x){ return (x < 16 ? '0' : '') + x.toString(16) }).join('') }
            function bx(s){ var a = new Uint8Array(s.length / 2); for (var i = 0; i < a.length; i++) a[i] = parseInt(s.substr(i * 2, 2), 16); return a }
            function tx(s){ return new TextEncoder().encode(s) }
            function E(e){ L(e.name) }
            """, filename: "h.js")
    }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    private func probe(_ body: String) -> String {
        _ = run("log = []")
        let r = run("(async function(){ try { \(body) } catch (e) { L('throw ' + e.name + ' ' + e.message) } })(); 0")
        XCTAssertFalse(r.hasPrefix("THROW"), r)
        for _ in 0..<8 { ctx.drainMicrotasks(); rt.runLoop() }
        return run("log.join(',')")
    }

    func testHMACSignVerifyAndKeyShape() {
        XCTAssertEqual(probe("""
            const s = crypto.subtle;
            const k = await s.importKey('raw', tx('key'), {name: 'hmac', hash: 'sha-256'}, false, ['verify', 'sign', 'sign']);
            L(k instanceof CryptoKey); L(k.type); L(k.extractable); L(k.usages.join('|'));
            L(k.algorithm.name + ' ' + k.algorithm.hash.name + ' ' + k.algorithm.length); L(k.algorithm === k.algorithm && k.usages === k.usages);
            const mac = await s.sign('HMAC', k, tx('The quick brown fox jumps over the lazy dog')); L(hx(mac));
            L(await s.verify({name: 'HMAC'}, k, mac, tx('The quick brown fox jumps over the lazy dog')));
            L(await s.verify('HMAC', k, new Uint8Array(32), tx('x')));
            await s.exportKey('raw', k).catch(E);
            await s.encrypt({name: 'AES-GCM', iv: new Uint8Array(12)}, k, tx('x')).catch(E);
            """), "true,secret,false,sign|verify,HMAC SHA-256 24,true,f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8,true,false,InvalidAccessError,InvalidAccessError")
    }

    func testAESModesVectorsAndRoundTrip() {
        XCTAssertEqual(probe("""
            const s = crypto.subtle;
            const zero = await s.importKey('raw', new Uint8Array(16), 'AES-GCM', true, ['encrypt', 'decrypt']);
            L(hx(await s.encrypt({name: 'AES-GCM', iv: new Uint8Array(12)}, zero, new Uint8Array(0))));
            const ct = await s.encrypt({name: 'AES-GCM', iv: new Uint8Array(12), additionalData: tx('a')}, zero, tx('hello'));
            L(new TextDecoder().decode(await s.decrypt({name: 'AES-GCM', iv: new Uint8Array(12), additionalData: tx('a')}, zero, ct)));
            await s.decrypt({name: 'AES-GCM', iv: new Uint8Array(12), additionalData: tx('b')}, zero, ct).catch(E);
            const nk = bx('2b7e151628aed2a6abf7158809cf4f3c');
            const cbc = await s.importKey('raw', nk, {name: 'AES-CBC'}, false, ['encrypt', 'decrypt']);
            const c1 = await s.encrypt({name: 'AES-CBC', iv: bx('000102030405060708090a0b0c0d0e0f')}, cbc, bx('6bc1bee22e409f96e93d7e117393172a'));
            L(hx(c1).slice(0, 32) + ' ' + c1.byteLength);
            L(hx(await s.decrypt({name: 'AES-CBC', iv: bx('000102030405060708090a0b0c0d0e0f')}, cbc, c1)));
            const ctr = await s.importKey('raw', nk, 'AES-CTR', false, ['encrypt']);
            L(hx(await s.encrypt({name: 'AES-CTR', counter: bx('f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff'), length: 64}, ctr, bx('6bc1bee22e409f96e93d7e117393172a'))));
            const j = await s.exportKey('jwk', zero);
            L([j.kty, j.alg, j.k, j.ext, j.key_ops.join('|')].join(' '));
            const back = await s.importKey('jwk', j, 'AES-GCM', false, ['decrypt']);
            L(back.algorithm.name + ' ' + back.algorithm.length + ' ' + back.extractable);
            const g = await s.generateKey({name: 'AES-CBC', length: 256}, true, ['encrypt']);
            L((await s.exportKey('raw', g)).byteLength);
            await s.importKey('raw', new Uint8Array(5), 'AES-GCM', false, ['encrypt']).catch(E);
            await s.importKey('raw', new Uint8Array(16), 'AES-GCM', false, ['sign']).catch(E);
            await s.importKey('raw', new Uint8Array(16), 'AES-GCM', false, []).catch(E);
            await s.encrypt({name: 'AES-GCM'}, zero, tx('x')).catch(E);
            """), "58e2fccefa7e3061367f1d57a4e7455a,hello,OperationError,7649abac8119b246cee98e9b12e9197d 32,6bc1bee22e409f96e93d7e117393172a,874d6191b620e3261bef6864990db6ce,oct A128GCM AAAAAAAAAAAAAAAAAAAAAA true encrypt|decrypt,AES-GCM 128 false,32,DataError,SyntaxError,SyntaxError,TypeError")
    }

    func testDerivation() {
        XCTAssertEqual(probe("""
            const s = crypto.subtle;
            const pw = await s.importKey('raw', tx('password'), 'PBKDF2', false, ['deriveBits', 'deriveKey']);
            L(pw.algorithm.name + ' ' + pw.extractable);
            L(hx(await s.deriveBits({name: 'PBKDF2', salt: tx('salt'), iterations: 1, hash: 'SHA-256'}, pw, 256)));
            const ik = await s.importKey('raw', bx('0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b'), 'HKDF', false, ['deriveBits']);
            L(hx(await s.deriveBits({name: 'HKDF', hash: 'SHA-256', salt: bx('000102030405060708090a0b0c'), info: bx('f0f1f2f3f4f5f6f7f8f9')}, ik, 336)));
            const aes = await s.deriveKey({name: 'PBKDF2', salt: tx('salt'), iterations: 1, hash: 'SHA-256'}, pw, {name: 'AES-GCM', length: 128}, true, ['encrypt']);
            L(hx(await s.exportKey('raw', aes)));
            await s.importKey('raw', tx('p'), 'PBKDF2', true, ['deriveBits']).catch(E);
            await s.deriveBits({name: 'PBKDF2', salt: tx('salt'), iterations: 1, hash: 'SHA-256'}, pw, 0).catch(E);
            await s.importKey('spki', new Uint8Array(4), {name: 'ECDSA', namedCurve: 'P-256'}, false, ['verify']).catch(function(e){ L(e.name + ': ' + e.message) });
            """), "PBKDF2 false,120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b,3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865,120fb6cffcf8b32c43e7225256c4f837,SyntaxError,OperationError,NotSupportedError: crypto.subtle.importKey is not supported")
    }
}
