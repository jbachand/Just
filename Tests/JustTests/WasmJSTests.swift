import Foundation
import XCTest
@testable import Just

final class WasmJSTests: XCTestCase {
    func testCompileSnapshotsBytesAndUsesNativeResponse() {
        var options = JustOptions()
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let result = context.eval(source: """
            var bytes = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]);
            var header = {"Content-Type": "application/wasm"};
            var response = new Response(bytes, {headers: header});
            var pending = WebAssembly.compile(bytes);
            bytes[0] = 255;
            var wasmResult = "pending";
            Promise.all([
              pending,
              WebAssembly.instantiateStreaming(Promise.resolve(response)),
              WebAssembly.compileStreaming(new Response(bytes, {headers: {"Content-Type": "application/wasm;"}}))
                .then(() => false, error => error instanceof TypeError)
            ]).then(values => {
              wasmResult = values[0] instanceof WebAssembly.Module &&
                values[1].instance instanceof WebAssembly.Instance && values[2] && response.bodyUsed;
            }, error => { wasmResult = String(error); });
            """, filename: "wasm-streaming.js")
        defer { context.release(result) }
        XCTAssertFalse(result.isException)
        _ = context.drainMicrotasks()
        let value = context.get(context.global, "wasmResult")
        defer { context.release(value) }
        XCTAssertTrue(value.isBool && context.toBool(value), context.string(of: value) ?? "no value")
    }

    func testLoopHonorsRuntimeInterrupt() {
        let runtime = JustRuntime()
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let setup = context.eval(source: """
            var binary = new Uint8Array([
              0, 97, 115, 109, 1, 0, 0, 0, 1, 4, 1, 96, 0, 0, 3, 2, 1, 0,
              7, 8, 1, 4, 108, 111, 111, 112, 0, 0, 10, 9, 1, 7, 0, 3, 64, 12, 0, 11, 11
            ]);
            var loop = new WebAssembly.Instance(new WebAssembly.Module(binary)).exports.loop;
            """, filename: "wasm-loop.js")
        defer { context.release(setup) }
        guard !setup.isException else {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "Could not prepare loop")
            return
        }
        let deadline = Date().addingTimeInterval(0.05)
        runtime.interruptHook = { Date() >= deadline }
        let result = context.eval(source: "loop()", filename: "wasm-loop.js")
        runtime.interruptHook = nil
        XCTAssertTrue(result.isException)
        context.release(result)
        let error = context.takeException()
        defer { context.release(error) }
        XCTAssertTrue(context.errorText(error)?.contains("terminated") ?? false)
    }

    func testStorageBudgetSpansRealmsAndReleasesStandaloneWrappers() {
        var options = JustOptions()
        options.memoryLimit = 1 << 20
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let other = context.newRealm()
        XCTAssertEqual(run(context, "typeof WebAssembly.Memory"), "function")
        XCTAssertEqual(run(other, "typeof WebAssembly.Table"), "function")
        runtime.heap.pointee.memoryLimit = min(options.memoryLimit, justMemoryUsed(runtime.heap) + 2 * 65_536 + 16_384)

        XCTAssertEqual(run(context, """
            var memory = new WebAssembly.Memory({initial: 1, maximum: 4});
            var witness = new WeakRef(memory.buffer);
            memory.buffer.byteLength;
            """), "65536")
        XCTAssertEqual(run(other, """
            var table = new WebAssembly.Table({element: "externref", initial: 4096, maximum: 16384});
            table.length;
            """), "4096")
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 65_536 + 32_768)

        _ = runtime.collectGarbage()
        XCTAssertEqual(run(context, """
            (function () {
                try { new WebAssembly.Memory({initial: 1}); return false; }
                catch (error) { if (!(error instanceof RangeError)) return false; }
                try { memory.grow(1); return false; }
                catch (error) { return error instanceof RangeError && witness.deref() === memory.buffer; }
            })();
            """), "true")
        XCTAssertEqual(run(other, """
            (function () {
                try { new WebAssembly.Table({element: "externref", initial: 8192}); return false; }
                catch (error) { if (!(error instanceof RangeError)) return false; }
                try { table.grow(8192); return false; }
                catch (error) { return error instanceof RangeError && table.length === 4096; }
            })();
            """), "true")
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 65_536 + 32_768)

        XCTAssertEqual(run(other, "table = null; true;"), "true")
        _ = runtime.collectGarbage()
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 65_536)
        XCTAssertEqual(run(context, """
            var old = memory.buffer;
            var prior = memory.grow(1);
            var kept = memory.buffer;
            memory = null;
            [prior, old.byteLength, kept.byteLength].join(",");
            """), "1,0,131072")
        _ = runtime.collectGarbage()
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 2 * 65_536)
        XCTAssertEqual(run(context, "new Uint8Array(kept)[0]"), "0")
        XCTAssertEqual(run(context, "kept = null; true;"), "true")
        _ = runtime.collectGarbage()
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 0)
    }

    func testWasmGrowthUsesTheSameStorageBudget() {
        var options = JustOptions()
        options.memoryLimit = 1 << 20
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        XCTAssertEqual(run(context, JustTestRunner.wasmPrelude + "\n" + """
            var memoryExports = wnew("mem");
            W.tbl = W.tbl.replace("0405017001040a", "040401700004");
            var tableExports = wnew("tbl");
            var blocker = new WebAssembly.Memory({initial: 1});
            true;
            """), "true")
        let used = justMemoryUsed(runtime.heap)
        runtime.heap.pointee.memoryLimit = min(options.memoryLimit, used + 16_384)
        XCTAssertEqual(run(context, """
            [memoryExports.grow(1), tableExports.grow(4096)].join(",");
            """), "-1,-1")
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 2 * 65_536 + 4 * 8)
        XCTAssertEqual(run(context, """
            (function () {
                var resourceModule = new WebAssembly.Module(new Uint8Array([
                    0, 97, 115, 109, 1, 0, 0, 0, 4, 4, 1, 112, 0, 2, 5, 3, 1, 0, 2
                ]));
                try { new WebAssembly.Instance(resourceModule); return false; }
                catch (error) { return error instanceof RangeError; }
            })();
            """), "true")
        XCTAssertEqual(runtime.heap.pointee.wasmStorageBytes, 2 * 65_536 + 4 * 8)
        XCTAssertEqual(run(context, "blocker = null; true;"), "true")
        _ = runtime.collectGarbage()
        XCTAssertEqual(run(context, """
            [memoryExports.grow(1), tableExports.grow(1), memoryExports.mem.buffer.byteLength].join(",");
            """), "1,4,131072")
        XCTAssertGreaterThanOrEqual(runtime.heap.pointee.wasmStorageBytes, 2 * 65_536 + 5 * 8)
    }

    private func run(_ context: JustContext, _ source: String,
                     file: StaticString = #filePath, line: UInt = #line) -> String? {
        let result = context.eval(source: source, filename: "wasm-storage.js")
        defer { context.release(result) }
        guard !result.isException else {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "WebAssembly evaluation failed", file: file, line: line)
            return nil
        }
        _ = context.drainMicrotasks()
        return context.string(of: result)
    }
}
