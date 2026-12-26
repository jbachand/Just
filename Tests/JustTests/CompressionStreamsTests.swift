// CompressionStreamsTests — CompressionStream / DecompressionStream (DOM/StreamsCompression.swift): round trips for
// the three formats, fixed vectors a zlib encoder writes (deflate, gzip with a file name), corrupt input and bad
// chunks erroring the stream, and the checksums.

import XCTest
@testable import Just

final class CompressionStreamsTests: XCTestCase {
    func testChecksums() {
        XCTAssertEqual(justCRC32(Array("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(justAdler32(Array("Wikipedia".utf8)), 0x11E6_0398)
        XCTAssertEqual(justInflate(justDeflate([], .gzip)!, .gzip), [])
    }

    func testRoundTripsAndVectors() {
        let page = PageHarness()
        page.run("""
            globalThis.out = [];
            const enc = new TextEncoder(), dec = new TextDecoder();
            const pipe = async (stream, chunks) => {
                const w = stream.writable.getWriter();
                for (const c of chunks) w.write(c);
                w.close();
                const parts = []; const r = stream.readable.getReader();
                for (;;) { const {value, done} = await r.read(); if (done) break; parts.push(...value); }
                return new Uint8Array(parts);
            };
            (async () => {
                const text = 'hello hello hello hello ' + 'x'.repeat(5000);
                for (const f of ['gzip', 'deflate', 'deflate-raw']) {
                    const z = await pipe(new CompressionStream(f), [enc.encode(text.slice(0, 10)), enc.encode(text.slice(10))]);
                    const back = dec.decode(await pipe(new DecompressionStream(f), [z.slice(0, 7), z.slice(7)]));
                    out.push(f + ':' + (back === text) + ':' + (z.length < text.length));
                }
                // zlib.compress(b'abc') and gzip of 'abc' with FNAME 'a' (python gzip), as written by zlib.
                const zl = new Uint8Array([0x78,0x9c,0x4b,0x4c,0x4a,0x06,0x00,0x02,0x4d,0x01,0x27]);
                out.push(dec.decode(await pipe(new DecompressionStream('deflate'), [zl])));
                const gz = new Uint8Array([0x1f,0x8b,0x08,0x08,0,0,0,0,0x02,0xff,0x61,0x00,0x4b,0x4c,0x4a,0x06,0x00,
                                           0xc2,0x41,0x24,0x35,0x03,0,0,0]);
                out.push(dec.decode(await pipe(new DecompressionStream('gzip'), [gz])));
                const g = await pipe(new CompressionStream('gzip'), []);
                out.push([...g.slice(0, 4)].join(',') + ':' + g[9]);
                try { await pipe(new DecompressionStream('gzip'), [new Uint8Array([1, 2, 3])]); out.push('no'); }
                catch (e) { out.push(e.name); }
                try { await pipe(new CompressionStream('gzip'), ['text']); out.push('no'); } catch (e) { out.push(e.name); }
                try { new CompressionStream('brotli'); out.push('no'); } catch (e) { out.push(e.name); }
            })();
            """)
        page.settle()
        let r = page.check("""
            out.join('|') === 'gzip:true:true|deflate:true:true|deflate-raw:true:true|abc|abc|31,139,8,0:3|TypeError|TypeError|TypeError'
                || out.join('|')
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
