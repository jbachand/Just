import XCTest
@testable import Just

final class IndexedDBCodecTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var heap: JustHeapPtr { runtime.heap }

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

    private func eval(_ source: String) -> JustValue {
        context.eval(source: source, filename: "idb-storage.js")
    }

    func testRoundTripsCurrentStructuredClonePayloads() {
        let original = eval("""
            (() => {
                const buffer = new ArrayBuffer(4, {maxByteLength: 8});
                new Uint8Array(buffer)[2] = 42;
                const tracking = new Uint16Array(buffer, 2);
                const fixed = new DataView(buffer, 1, 2);
                const error = new TypeError("failure");
                error.stack = "preserved stack";
                const file = new File(["abc"], "record.txt", { type: "text/plain", lastModified: -5 });
                const blob = new Blob(["data"], { type: "text/plain" });
                const domError = new DOMException("missing", "NotFoundError");
                const object = { buffer, tracking, fixed, error, file, repeatedFile: file, blob, domError, id: -999n };
                object.self = object;
                object.map = new Map([[object, file], ["blob", blob]]);
                return object;
            })()
            """)
        defer { context.release(original) }
        guard !original.isException, let bytes = context.withRealm({ justSerializeForStorage(heap, original) }) else {
            let error = context.takeException()
            defer { context.release(error) }
            return XCTFail(context.errorText(error) ?? "Could not serialize structured clone")
        }
        let copy = context.withRealm { justDeserializeFromStorage(heap, bytes) }
        defer { context.release(copy) }
        guard !copy.isException else {
            let error = context.takeException()
            defer { context.release(error) }
            return XCTFail(context.errorText(error) ?? "Could not deserialize structured clone")
        }
        context.set(context.global, "copy", copy)
        let checked = eval("""
            const graph = copy;
            graph.buffer.resize(8);
            [graph.self === graph, graph.tracking.buffer === graph.buffer, graph.tracking.length, graph.tracking[0],
             graph.fixed.byteLength, graph.fixed.byteOffset, graph.error.name, graph.error.message, graph.error.stack,
             graph.file instanceof File, graph.file.name, graph.file.lastModified, graph.file.type, graph.file.size,
             graph.repeatedFile === graph.file, graph.blob instanceof Blob, graph.blob.size, graph.map.get(graph) === graph.file,
             graph.map.get("blob") === graph.blob, graph.domError.name, graph.domError.message, graph.id].join(",");
            """)
        defer { context.release(checked) }
        XCTAssertEqual(context.string(of: checked),
                       "true,true,3,42,2,1,TypeError,failure,preserved stack,true,record.txt,-5,text/plain,3,true,true,4,true,true,NotFoundError,missing,-999")
    }

    func testUnsupportedValuesAndExceptionsFromGetters() {
        for (source, errorName) in [("(() => {})", "DataCloneError"), ("({get broken(){ throw new RangeError('getter') }})", "RangeError")] {
            let object = eval(source)
            defer { context.release(object) }
            XCTAssertNil(context.withRealm { justSerializeForStorage(heap, object) })
            let error = context.takeException()
            defer { context.release(error) }
            let name = context.get(error, "name")
            defer { context.release(name) }
            XCTAssertEqual(context.string(of: name), errorName)
        }
    }

    func testReadsOriginalFixedBufferAndViewRecord() {
        let view = wire([17], integer(2), [16], integer(3), [1, 5, 9], integer(1), integer(2))
        let copy = context.withRealm { justDeserializeFromStorage(heap, view) }
        defer { context.release(copy) }
        guard !copy.isException else { return XCTFail("Legacy fixed view did not decode") }
        context.set(context.global, "copy", copy)
        let result = eval("[copy instanceof Uint8Array, copy.byteOffset, ...copy].join(',')")
        defer { context.release(result) }
        XCTAssertEqual(context.string(of: result), "true,1,5,9")
    }

    func testCorruptBackendRecordsReturnDataCloneError() {
        let arrays: [[UInt8]] = [
            [],
            [0, 0],
            wire([5], integer(Int64.max)),
            wire([7], integer(0)),
            wire([8], integer(1), integer(0)),
            wire([9], integer(Int64.max), integer(0)),
            [12, 1],
            wire([17], integer(9), [0], integer(0), integer(1)),
            wire([17], integer(0), [7], integer(0), integer(0), integer(0)),
            wire([17], integer(9), [16], integer(8), Array(repeating: 0, count: 8), integer(0), integer(Int64.max)),
            wire([20], integer(1), [5], integer(0)),
            wire([21], integer(0), [16], integer(1), [5], integer(0), integer(0)),
            wire([13], integer(2), [0, 8], integer(0), [0, 1]),
            wire(Array(repeating: wire([14], integer(1)), count: 600).flatMap { $0 }, [0]),
        ]
        for bytes in arrays {
            let result = context.withRealm { justDeserializeFromStorage(heap, bytes) }
            XCTAssertTrue(result.isException, "The damaged backend record must fail safely")
            context.release(result)
            let error = context.takeException()
            defer { context.release(error) }
            let name = context.get(error, "name")
            defer { context.release(name) }
            XCTAssertEqual(context.string(of: name), "DataCloneError")
        }
    }

    private func integer(_ value: Int64) -> [UInt8] {
        let bits = UInt64(bitPattern: value)
        return stride(from: 0, to: 64, by: 8).map { UInt8(truncatingIfNeeded: bits >> $0) }
    }

    private func wire(_ parts: [UInt8]...) -> [UInt8] {
        parts.flatMap { $0 }
    }
}

