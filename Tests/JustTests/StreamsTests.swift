import XCTest
@testable import Just

final class StreamsTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!

    override func setUp() {
        var options = JustOptions()
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
    }

    override func tearDown() {
        runtime.teardown()
        context = nil
        runtime = nil
    }

    private func check(_ script: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let source = "globalThis.result = 'pending'; (async () => {\n" + script
            + "\n})().then(value => result = value, error => result = error.name + ': ' + error.message)"
        let promise = context.eval(source: source, filename: "streams.js")
        defer { context.release(promise) }
        guard !promise.isException else {
            let error = context.takeException()
            defer { context.release(error) }
            return XCTFail(context.errorText(error) ?? "Script failed", file: file, line: line)
        }
        runtime.runLoop(until: .idle)
        let value = context.get(context.global, "result")
        defer { context.release(value) }
        XCTAssertEqual(context.string(of: value), expected, file: file, line: line)
    }

    func testDefaultReaderLockingAndAsyncIteration() {
        check("""
            const stream = new ReadableStream({start(controller) {
                controller.enqueue("first");
                controller.enqueue("second");
                controller.close();
            }});
            const reader = stream.getReader();
            const seen = [stream.locked, (await reader.read()).value];
            reader.releaseLock();
            seen.push(stream.locked, stream[Symbol.asyncIterator] === stream.values);
            for await (const value of stream) { seen.push(value); }
            seen.push(stream.locked);
            return seen.join(",");
            """, "true,first,false,true,second,false")
    }

    func testPipeToWriterBackpressureAndClose() {
        check("""
            const seen = [];
            const stream = new ReadableStream({start(controller) {
                controller.enqueue(3);
                controller.enqueue(7);
                controller.close();
            }});
            const destination = new WritableStream({
                write(value) { seen.push(value); },
                close() { seen.push("closed"); }
            }, new CountQueuingStrategy({highWaterMark: 1}));
            await stream.pipeTo(destination);
            return [seen.join(":"), stream.locked, destination.locked].join(",");
            """, "3:7:closed,false,false")
    }

    func testBlobByteReaderAndBYOBEOF() {
        check("""
            const blob = new Blob(["abc"]);
            const initial = blob.stream();
            const reader = initial.getReader({mode:"byob"});
            const first = new Uint8Array(2);
            const a = await reader.read(first);
            const b = await reader.read(new Uint8Array(2));
            const done = await reader.read(new Uint8Array(2));
            reader.releaseLock();
            const duplicate = blob.stream().getReader();
            const all = await duplicate.read();
            return [initial instanceof ReadableStream, ...a.value, ...b.value, done.done, done.value.length,
                    first.byteLength, initial.locked, ...all.value].join(",");
            """, "true,97,98,99,true,0,0,false,97,98,99")
    }

    func testResponseBodyReaderDisturbsAndCloneCanBeReadIndependently() {
        check("""
            const response = new Response("abc");
            const copy = response.clone();
            const stream = response.body;
            const reader = stream.getReader();
            const start = [stream === response.body, response.bodyUsed, response.body.locked];
            try { await response.text(); } catch(e) { start.push(e.name); }
            const chunk = await reader.read();
            const end = await reader.read();
            reader.releaseLock();
            start.push(...chunk.value, end.done, response.bodyUsed, response.body.locked, await copy.text(), copy.body.locked);
            return start.join(",");
            """, "true,false,true,TypeError,97,98,99,true,true,false,abc,true")
    }

    func testTransformBackpressureAndFlush() {
        check("""
            const trace = [];
            const stream = new TransformStream({
                async transform(value, controller) {
                    trace.push(value);
                    controller.enqueue(value * 2);
                },
                flush(controller) { controller.enqueue("flush"); }
            });
            const writer = stream.writable.getWriter();
            const reader = stream.readable.getReader();
            const write = writer.write(4);
            await Promise.resolve();
            await Promise.resolve();
            const before = trace.length;
            const first = await reader.read();
            await write;
            const closed = writer.close();
            const final = await reader.read();
            const done = await reader.read();
            await closed;
            return [before, first.value, final.value, done.done, trace.join("-")].join(",");
            """, "0,8,flush,true,4")
    }

    func testTransformAbortUnblocksAWriteAndErrorsTheReader() {
        check("""
            const trace = [];
            const stream = new TransformStream({cancel(reason) { trace.push("cancel:" + reason); }});
            const writer = stream.writable.getWriter();
            const written = writer.write(9).catch(reason => trace.push("write:" + reason));
            await Promise.resolve();
            await writer.abort("stop");
            await written;
            const reader = stream.readable.getReader();
            await reader.read().catch(reason => trace.push("reader:" + reason));
            return trace.sort().join(",");
            """, "cancel:stop,reader:stop,write:stop")
    }

    func testTextEncoderStreamCarriesSplitSurrogatesAndFlushesLoneSurrogates() {
        check(#"""
            const encoder = new TextEncoderStream();
            const input = ReadableStream.from(["A", "\uD83D", "", "\uDE42", "\uD800"]);
            const chunks = [];
            for await (const bytes of input.pipeThrough(encoder)) {
                chunks.push(bytes instanceof Uint8Array ? [...bytes].join(".") : "bad");
            }
            return [encoder.encoding, chunks.join("-")].join(",");
            """#, "utf-8,65-240.159.153.130-239.191.189")
    }

    func testTextDecoderStreamCarriesPartialBOMAndUTF8() {
        check("""
            const decoder = new TextDecoderStream("UTF-8");
            const chunks = [[239], [187, 191, 97], [240, 159], [153, 130], [226]];
            const input = ReadableStream.from(chunks.map(chunk => new Uint8Array(chunk)));
            const text = [];
            for await (const value of input.pipeThrough(decoder)) text.push(value);
            const keepBOM = new TextDecoderStream("utf-8", {ignoreBOM: true});
            const kept = ReadableStream.from([new Uint8Array([239, 187, 191])]).pipeThrough(keepBOM);
            const first = await kept.getReader().read();
            return [decoder.encoding, decoder.fatal, decoder.ignoreBOM, text.join("-"),
                keepBOM.ignoreBOM, first.value.charCodeAt(0)].join(",");
            """, "utf-8,false,false,a-🙂-�,true,65279")
    }

    func testTextDecoderStreamRejectsInvalidChunksAndIncompleteFatalInput() {
        check("""
            const errors = [];
            try { new TextDecoderStream("invalid"); } catch (error) { errors.push(error.name); }
            const strict = new TextDecoderStream("utf-8", {fatal: true});
            const incomplete = ReadableStream.from([new Uint8Array([240])]).pipeThrough(strict);
            try { await incomplete.getReader().read(); } catch (error) { errors.push(error.name); }
            const invalid = ReadableStream.from([undefined]).pipeThrough(new TextDecoderStream());
            try { await invalid.getReader().read(); } catch (error) { errors.push(error.name); }
            return [strict.fatal, ...errors].join(",");
            """, "true,RangeError,TypeError,TypeError")
    }

    func testTransformAbortUsesAsynchronousCleanupFailureOnReader() {
        check("""
            let rejectCleanup;
            const cleanup = new Promise((resolve, reject) => rejectCleanup = reject);
            const transform = new TransformStream({cancel() { return cleanup; }});
            const reader = transform.readable.getReader();
            let readResult = "pending";
            const reading = reader.read().catch(reason => readResult = reason);
            const aborting = transform.writable.abort("input abort").catch(reason => reason);
            await Promise.resolve();
            await Promise.resolve();
            const beforeCleanup = readResult;
            rejectCleanup("cleanup failure");
            const abortReason = await aborting;
            await reading;
            return [beforeCleanup, readResult, abortReason].join(",");
            """, "pending,cleanup failure,cleanup failure")
    }

    func testTransformCancelDuringFlushWaitsForClose() {
        check("""
            let startFlush, finishFlush, cancels = 0;
            const flushStarted = new Promise(resolve => startFlush = resolve);
            const flushFinished = new Promise(resolve => finishFlush = resolve);
            const transform = new TransformStream({
                flush() { startFlush(); return flushFinished; },
                cancel() { cancels++; }
            });
            const closing = transform.writable.close();
            await flushStarted;
            let cancelled = false;
            const cancelling = transform.readable.cancel("cancel").then(() => cancelled = true);
            await Promise.resolve();
            const beforeFlush = cancelled;
            finishFlush();
            await Promise.all([closing, cancelling]);
            return [beforeFlush, cancelled, cancels].join(",");
            """, "false,true,0")
    }

    func testCloningTeeReplacesAndLocksAnExposedBody() {
        check("""
            const response = new Response("hello");
            const exposedResponseBody = response.body;
            const responseClone = response.clone();
            const beforeRead = [exposedResponseBody.locked, response.body === exposedResponseBody,
                response.bodyUsed, responseClone.bodyUsed];
            const original = await response.body.getReader().read();
            const duplicate = await responseClone.body.getReader({mode: "byob"}).read(new Uint8Array(4));
            const request = new Request("https://example.test", {method: "POST", body: "request"});
            const exposedRequestBody = request.body;
            const requestClone = request.clone();
            const requestText = await requestClone.text();
            const input = await request.body.getReader().read();
            return [...beforeRead, new TextDecoder().decode(original.value), new TextDecoder().decode(duplicate.value),
                exposedRequestBody.locked, request.body === exposedRequestBody, requestText,
                new TextDecoder().decode(input.value)].join(",");
            """, "true,false,false,false,hello,hell,true,false,request,request")
    }

    func testStreamPromiseConversionReleasesAThrownObject() {
        check("""
            const issue = {};
            globalThis.streamFailure = new WeakRef(issue);
            const promise = Promise.resolve();
            Object.defineProperty(promise, "constructor", {get() { throw issue; }});
            const source = new ReadableStream({start() { return promise; }});
            try {
                await source.getReader().read();
            } catch (error) {
                return error === issue ? "rejected" : "wrong error";
            }
            return "resolved";
            """, "rejected")
        _ = runtime.collectGarbage()
        check("return String(streamFailure.deref() === undefined)", "true")
    }

    /// The script and its answers are a WKWebView probe (2026-12-19).
    func testStreamBodiesMatchWebKit() {
        check(#"""
            const out=[]; const enc=new TextEncoder();
            const mk=(...cs)=>new ReadableStream({start(c){for(const x of cs)c.enqueue(x);c.close()}});
            const t=async(n,f)=>{let r;try{r=await f();r=typeof r==='string'?r:JSON.stringify(r)}catch(e){r='THROW '+(e&&e.name)+': '+(e&&e.message||e)}out.push(n+' => '+r)};
            const b=s=>enc.encode(s);
            await t('text',()=>new Response(mk(b('he'),b('llo'))).text());
            await t('json',()=>new Response(mk(b('{"a":'),b('1}'))).json());
            await t('badjson',()=>new Response(mk(b('{'))).json());
            await t('split utf8',()=>new Response(mk(new Uint8Array([0xe2,0x82]),new Uint8Array([0xac]))).text());
            await t('arrayBuffer',async()=>(await new Response(mk(b('abc'))).arrayBuffer()).byteLength);
            await t('bytes',async()=>Array.from(await new Response(mk(b('abc'))).bytes()));
            await t('blob',async()=>{const x=await new Response(mk(b('abc')),{headers:{'Content-Type':'Text/X'}}).blob();return x.size+x.type});
            await t('formData',async()=>(await new Response(mk(b('a=1')),{headers:{'Content-Type':'application/x-www-form-urlencoded'}}).formData()).get('a'));
            await t('ct',async()=>new Response(mk()).headers.get('content-type'));
            await t('same stream',async()=>{const s=mk(b('a'));const r=new Response(s);return [r.body===s,s.locked,r.bodyUsed]});
            await t('after text',async()=>{const s=mk(b('a'));const r=new Response(s);const p=r.text();const x=[r.bodyUsed,s.locked,r.body===s];await p;return x.concat(r.bodyUsed,s.locked)});
            await t('locked ctor',async()=>{const s=mk(b('a'));s.getReader();new Response(s)});
            await t('disturbed ctor',async()=>{const s=mk(b('a'));const r=s.getReader();await r.read();r.releaseLock();new Response(s)});
            await t('string chunk',()=>new Response(mk('str')).text());
            await t('num chunk',()=>new Response(mk(5)).arrayBuffer());
            await t('buffer chunk',()=>new Response(mk(b('abc').buffer)).text());
            await t('dataview chunk',()=>new Response(mk(new DataView(b('abc').buffer))).text());
            await t('u16 chunk',()=>new Response(mk(new Uint16Array([0x4141]))).text());
            await t('errored',()=>new Response(new ReadableStream({start(c){c.error(new RangeError('zz'))}})).text());
            await t('error later',()=>new Response(new ReadableStream({async pull(c){throw new RangeError('later')}})).text());
            await t('pull',()=>{let n=0;return new Response(new ReadableStream({async pull(c){await 0;n++<3?c.enqueue(b('p'+n)):c.close()}})).text()});
            await t('byte stream',()=>{let n=0;return new Response(new ReadableStream({type:'bytes',pull(c){n++<2?c.enqueue(b('q'+n)):c.close()}})).text()});
            await t('transform',()=>new Response(mk('x','y').pipeThrough(new TextEncoderStream())).text());
            await t('clone',async()=>{const r=new Response(mk(b('cl')));const c=r.clone();return [await r.text(),await c.text()]});
            await t('clone body',async()=>{const s=mk(b('cl'));const r=new Response(s);const c=r.clone();return [r.body===s,s.locked,c.body===r.body]});
            await t('rewrap',async()=>{const a=new Response('net');const r=new Response(a.body,{status:201});return [await r.text(),a.bodyUsed,r.status]});
            await t('reader',async()=>{const r=new Response(mk(b('rd')));const d=r.body.getReader();const x=await d.read();return [Array.from(x.value),r.bodyUsed]});
            const U='https://example.com/x';
            await t('req dup half',async()=>{const r=new Request(U,{method:'POST',body:mk(b('u')),duplex:'half'});return [await r.text(),r.headers.get('content-type')]});
            await t('req no duplex',async()=>{new Request(U,{method:'POST',body:mk(b('u'))});return 'ok'});
            await t('req duplex getter',async()=>{let g=0;const r=new Request(U,{method:'POST',body:new ReadableStream,get duplex(){g=1;return 'half'}});return [g,r.headers.has('Content-Type'),'duplex' in r]});
            await t('req keepalive',async()=>{new Request(U,{method:'POST',body:mk(b('u')),duplex:'half',keepalive:true});return 'ok'});
            await t('fetch stream',async()=>{const r=await fetch(U,{method:'POST',body:mk(b('u')),duplex:'half'});return r.status});
            await t('xhr-like rewrap req',async()=>{const a=new Response('net');const r=new Request(U,{method:'POST',body:a.body,duplex:'half'});return await r.text()});
            return out.join("\n");
            """#, #"""
            text => hello
            json => {"a":1}
            badjson => THROW SyntaxError: The string did not match the expected pattern.
            split utf8 => €
            arrayBuffer => 3
            bytes => [97,98,99]
            blob => 3text/x
            formData => 1
            ct => null
            same stream => [true,false,false]
            after text => [true,true,true,true,true]
            locked ctor => THROW TypeError: Input body is locked.
            disturbed ctor => THROW TypeError: Input body is disturbed.
            string chunk => THROW TypeError: Unable to convert chunk to Uin8Array
            num chunk => THROW TypeError: Unable to convert chunk to Uin8Array
            buffer chunk => THROW TypeError: Unable to convert chunk to Uin8Array
            dataview chunk => THROW TypeError: Unable to convert chunk to Uin8Array
            u16 chunk => THROW TypeError: Unable to convert chunk to Uin8Array
            errored => THROW RangeError: zz
            error later => THROW RangeError: later
            pull => p1p2p3
            byte stream => q1q2
            transform => xy
            clone => ["cl","cl"]
            clone body => [false,true,false]
            rewrap => ["net",true,201]
            reader => [[114,100],true]
            req dup half => ["u",null]
            req no duplex => ok
            req duplex getter => [0,false,false]
            req keepalive => THROW TypeError: Request cannot have a ReadableStream body and keepalive set to true
            fetch stream => THROW NotSupportedError: ReadableStream uploading is not supported
            xhr-like rewrap req => net
            """#)
    }

    /// The script and its answers are a WKWebView probe (2026-12-19).
    func testStreamBodyCornersMatchWebKit() {
        check(#"""
            const out=[]; const enc=new TextEncoder();
            const mk=(...cs)=>new ReadableStream({start(c){for(const x of cs)c.enqueue(x);c.close()}});
            const t=async(n,f)=>{let r;try{r=await f();r=typeof r==='string'?r:JSON.stringify(r)}catch(e){r='THROW '+(e&&e.name)+': '+(e&&e.message||e)}out.push(n+' => '+r)};
            const b=s=>enc.encode(s);
            const U='https://example.com/x', R=()=>new Request(U,{method:'POST',body:mk(b('u')),duplex:'half'});
            await t('beacon',async()=>navigator.sendBeacon(U,mk(b('x'))));
            await t('req from req',async()=>{const a=R();const q=new Request(a);return [a.bodyUsed,a.body&&a.body.locked,q.bodyUsed,q.body===a.body,await q.text()]});
            await t('req from req w/ body',async()=>{const a=R();const q=new Request(a,{body:'n',method:'POST'});return [a.bodyUsed,await q.text()]});
            await t('req clone',async()=>{const a=R();const q=a.clone();return [a.bodyUsed,await q.text(),await a.text()]});
            await t('req body same',async()=>{const s=mk(b('a'));const r=new Request(U,{method:'POST',body:s,duplex:'half'});return [r.body===s,r.bodyUsed]});
            await t('req locked',async()=>{const s=mk(b('a'));s.getReader();new Request(U,{method:'POST',body:s,duplex:'half'})});
            await t('fetch(req)',async()=>{const a=R();try{await fetch(a)}catch(e){return [e.name,e.message,a.bodyUsed]}});
            await t('wasm stream',async()=>{const m=await WebAssembly.compileStreaming(new Response(mk(new Uint8Array([0,97,115,109]),new Uint8Array([1,0,0,0])),{headers:{'Content-Type':'application/wasm'}}));return String(m)});
            await t('wasm err',async()=>{await WebAssembly.compileStreaming(new Response(new ReadableStream({start(c){c.error(new RangeError('zz'))}}),{headers:{'Content-Type':'application/wasm'}}))});
            await t('clone chunk identity',async()=>{const u=b('cl');const r=new Response(mk(u));const c=r.clone();const x=(await r.body.getReader().read()).value,y=(await c.body.getReader().read()).value;return [x===u,y===u,x.buffer===y.buffer]});
            await t('bad chunk state',async()=>{let can=0;const s=new ReadableStream({start(c){c.enqueue('s')},cancel(){can++}});const r=new Response(s);try{await r.text()}catch(e){};await 0;return [can,s.locked,r.bodyUsed]});
            await t('shared u8 sub',()=>{const u=b('abcdef').subarray(1,3);return new Response(mk(u)).text()});
            await t('u8clamped',()=>new Response(mk(new Uint8ClampedArray([65]))).text());
            await t('empty',async()=>[await new Response(mk()).text(),(await new Response(mk()).arrayBuffer()).byteLength]);
            await t('bom',()=>new Response(mk(new Uint8Array([0xef,0xbb,0xbf,65]))).text());
            return out.join("\n");
            """#, #"""
            beacon => THROW TypeError: Beacons cannot send ReadableStream body
            req from req => [true,true,false,false,"u"]
            req from req w/ body => [false,"n"]
            req clone => [false,"u","u"]
            req body same => [true,false]
            req locked => THROW TypeError: Input body is locked.
            fetch(req) => ["NotSupportedError","ReadableStream uploading is not supported",true]
            wasm stream => [object WebAssembly.Module]
            wasm err => THROW TypeError: RangeError: zz
            clone chunk identity => [true,false,false]
            bad chunk state => [0,true,true]
            shared u8 sub => bc
            u8clamped => THROW TypeError: Unable to convert chunk to Uin8Array
            empty => ["",0]
            bom => A
            """#)
    }

    func testStreamBodyEngineTexts() {
        check("""
            const mk = () => new ReadableStream({start(c) { c.enqueue(new Uint8Array([97])); c.close(); }}), out = [];
            const t = async f => { try { out.push(await f()); } catch (e) { out.push(e.name + ": " + e.message); } };
            const U = "https://example.com/x";
            await t(async () => { const r = new Response(mk()); await r.text(); return r.text(); });
            await t(async () => { const s = mk(), r = new Response(s); s.getReader(); return r.text(); });
            await t(async () => { new Request(U, {body: mk(), duplex: "half"}); });
            await t(async () => { new Response(mk(), {status: 204}); });
            await t(async () => { let n = 0; return (await new Response(new ReadableStream({pull(c) {
                n++ < 50000 ? c.enqueue(new Uint8Array(2)) : c.close(); }})).arrayBuffer()).byteLength; });
            await t(async () => { const s = new ReadableStream({start(c) { for (let i = 0; i < 50000; i++) c.enqueue(new Uint8Array(1)); c.close(); }});
                return (await new Response(s).arrayBuffer()).byteLength; });
            return out.join("|");
            """, "TypeError: Body already consumed|TypeError: Body already consumed|TypeError: Request with GET/HEAD method cannot have body."
                + "|TypeError: Response cannot have a body with the given status.|100000|50000")
    }

    func testAbandonedStreamBodyReadIsCollected() {
        check("""
            globalThis.gone = [];
            (() => { for (let i = 0; i < 20; i++) { const s = new ReadableStream({pull() { return new Promise(() => {}); }});
                new Response(s).text(); gone.push(new WeakRef(s)); } })();
            return "ok";
            """, "ok")
        _ = runtime.collectGarbage()
        check("return String(gone.filter(r => r.deref() !== undefined).length)", "0")
    }
}
