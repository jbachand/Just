// BindingsConvertBRGTests — BRG-01: the WebIDL value converters DOM-14's runtime lacked (Bindings/Converters.swift):
// buffer source types with [AllowShared]/[AllowResizable], bigint, Promise<T>, callback functions / callback
// interfaces, and justIDLPromiseResult. Texts are WebKit's (see the file header / Golden/bindings.webkit.txt).

import XCTest
@testable import Just

final class BindingsConvertBRGTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func ab(_ n: Int, resizable: Bool = false, shared: Bool = false) -> JustValue {
        justNewArrayBuffer(h, byteLength: n, maxByteLength: resizable ? n * 2 : nil, shared: shared)
    }
    private func ta(_ kind: Int, _ n: Int) -> JustValue { justNewTypedArray(h, kind: kind, length: n) }

    // MARK: justIDLIsBuffer / justIDLToBuffer

    func testBufferBrandChecks() {
        let a = ab(8); defer { justFree(h, a) }
        let u8 = ta(JustTAKind.uint8, 4); defer { justFree(h, u8) }
        let u16 = ta(JustTAKind.uint16, 4); defer { justFree(h, u16) }
        XCTAssertTrue(justIDLIsBuffer(a, .arrayBuffer, shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(a, .bufferSource, shared: false, resizable: false))
        XCTAssertFalse(justIDLIsBuffer(a, .view, shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(u8, .view, shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(u8, .typed(JustTAKind.uint8), shared: false, resizable: false))
        XCTAssertFalse(justIDLIsBuffer(u16, .typed(JustTAKind.uint8), shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(u8, .bufferSource, shared: false, resizable: false))
        XCTAssertFalse(justIDLIsBuffer(.int(1), .bufferSource, shared: false, resizable: false))
        XCTAssertFalse(justIDLIsBuffer(.undefined, .arrayBuffer, shared: false, resizable: false))
    }

    func testResizableRejectedUnlessAllowed() {
        let r = ab(8, resizable: true); defer { justFree(h, r) }
        XCTAssertFalse(justIDLIsBuffer(r, .arrayBuffer, shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(r, .arrayBuffer, shared: false, resizable: true))
        // a view over a resizable buffer
        let u8 = justNewTypedArrayView(h, kind: JustTAKind.uint8, buffer: r.objPtr, byteOffset: 0, length: 4, lengthTracking: false)
        defer { justFree(h, u8) }
        XCTAssertFalse(justIDLIsBuffer(u8, .view, shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(u8, .view, shared: false, resizable: true))
    }

    func testSharedRejectedUnlessAllowed() {
        let s = ab(8, shared: true); defer { justFree(h, s) }
        XCTAssertTrue(justIDLIsBuffer(s, .sharedArrayBuffer, shared: false, resizable: false))
        XCTAssertFalse(justIDLIsBuffer(s, .bufferSource, shared: false, resizable: false))
        XCTAssertTrue(justIDLIsBuffer(s, .bufferSource, shared: true, resizable: false))
    }

    func testToBufferTexts() {
        let u16 = ta(JustTAKind.uint16, 4); defer { justFree(h, u16) }
        // specific type: "<ctx> must be an instance of <Type>"
        XCTAssertNil(justIDLToBuffer(h, u16, .typed(JustTAKind.uint8),
                     shared: false, resizable: false, "Argument 1 ('array') to Crypto.getRandomValues", "Uint8Array"))
        XCTAssertEqual(takeText(), "TypeError: Argument 1 ('array') to Crypto.getRandomValues must be an instance of Uint8Array")
        // BufferSource (a union in WebKit): plain "Type error"
        XCTAssertNil(justIDLToBuffer(h, .int(1), .bufferSource, shared: false, resizable: false, "ctx", "BufferSource"))
        XCTAssertEqual(takeText(), "TypeError: Type error")
    }

    func testBufferBytes() {
        let u8 = ta(JustTAKind.uint8, 4); defer { justFree(h, u8) }
        XCTAssertEqual(justIDLBufferBytes(u8)?.count, 4)
        let a = ab(8); defer { justFree(h, a) }
        XCTAssertEqual(justIDLBufferBytes(a)?.count, 8)
    }

    // MARK: bigint

    func testToBigInt() {
        // WebIDL `bigint` = ToBigInt: a BigInt / String / boolean converts; a Number (int or double) throws TypeError.
        let s = justNewString(h, "123"); defer { justFree(h, s) }
        let r = justIDLToBigInt(h, s); defer { justFree(h, r) }
        XCTAssertTrue(r.isBigInt)
        let big = justIDLToBigInt(h, justNewBigInt(h, Int64(9))); defer { justFree(h, big) }
        XCTAssertTrue(big.isBigInt)
        // a Number (even an integer) throws, per ToBigInt.
        XCTAssertTrue(justIDLToBigInt(h, .int(5)).isException)
        justFree(h, justTakeException(h))
        XCTAssertTrue(justIDLToBigInt(h, .double(1.5)).isException)
        justFree(h, justTakeException(h))
    }

    // MARK: Promise<T>

    func testToPromiseResolvesValue() {
        let p = justIDLToPromise(h, .int(42)); defer { justFree(h, p) }
        XCTAssertFalse(p.isException)
        XCTAssertEqual(ctx.classOf(p), .promise)
    }

    func testPromiseResultWrapsException() {
        _ = justThrow(h, .typeError, "boom")
        let bits = justIDLPromiseResult(h, JustValue.exception.bits)
        let p = JustValue(bits: bits); defer { justFree(h, p) }
        XCTAssertEqual(ctx.classOf(p), .promise, "an exception becomes a rejected promise")
        XCTAssertFalse(justHasException(h))
    }

    func testPromiseResultPassesThroughValue() {
        let v = justIDLToPromise(h, .int(1))
        let bits = justIDLPromiseResult(h, v.bits)
        XCTAssertEqual(bits, v.bits)
        justFree(h, JustValue(bits: bits))
    }

    // MARK: Callback interface

    func testCallUserObjectOperation() {
        // an object with a callable `acceptNode` is called with the object as `this`
        let v = ctx.eval(source: "({ v: 9, acceptNode(x){ return this.v + x } })", filename: "t.js")
        defer { justFree(h, v) }
        let args = [JustValue.int(5)]
        let r = args.withUnsafeBufferPointer { justIDLCallUserObjectOperation(h, v, "acceptNode", $0, singleOperation: false) }
        defer { justFree(h, r) }
        XCTAssertEqual(r.asInt32, 14)
    }

    func testCallUserObjectOperationNotCallable() {
        let v = ctx.eval(source: "({})", filename: "t.js"); defer { justFree(h, v) }
        let r = justIDLCallUserObjectOperation(h, v, "acceptNode", singleOperation: false)
        XCTAssertTrue(r.isException)
        XCTAssertEqual(takeText(), "TypeError: 'acceptNode' property of callback interface should be callable")
    }

    func testSingleOperationCallableObject() {
        // a callable object is called itself (this = undefined) for single-operation callback interfaces
        let f = ctx.eval(source: "(function(x){ return x + 1 })", filename: "t.js"); defer { justFree(h, f) }
        let args = [JustValue.int(10)]
        let r = args.withUnsafeBufferPointer { justIDLCallUserObjectOperation(h, f, "handleEvent", $0) }
        defer { justFree(h, r) }
        XCTAssertEqual(r.asInt32, 11)
    }

    func testInvokeCallback() {
        let f = ctx.eval(source: "(function(a,b){ return a*b })", filename: "t.js"); defer { justFree(h, f) }
        let args = [JustValue.int(6), JustValue.int(7)]
        let r = args.withUnsafeBufferPointer { justIDLInvokeCallback(h, f, $0) }
        defer { justFree(h, r) }
        XCTAssertEqual(r.asInt32, 42)
        // non-callable with LegacyTreatNonObjectAsNull => undefined
        XCTAssertTrue(justIDLInvokeCallback(h, .int(1)).isUndefined)
    }

    private func takeText() -> String {
        let e = justTakeException(h); defer { justFree(h, e) }
        return justErrorText(h, e)
    }
}
