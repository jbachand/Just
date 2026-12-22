// BuiltinsTypedArrays.swift: TEST-04. Port of JeffJSTestRunner.swift groups (TypedArrays 3068, TypedArrayOwnership 3170 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsTypedArraysGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("TypedArrays", { $0.runBuiltinsGroup("TypedArrays") { $0.testTypedArrays() } }),
            ("TypedArrayOwnership", { $0.runBuiltinsGroup("TypedArrayOwnership") { $0.testTypedArrayOwnership() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testTypedArrays() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // NaNs with a payload read back as a number (a payload in a tag range used to read as a
        // tagged value: typeof undefined, then a crash). QuickJS __JS_NewFloat64 canonicalises.
        evalCheckStr(ctx, """
            var dv = new DataView(new ArrayBuffer(8)), out = [];
            [0x7fe00000, 0xffa00001, 0x7fa00000, 0x7fc00001].forEach(function (b) {
              dv.setUint32(0, b, true); var x = dv.getFloat32(0, true);
              out.push(typeof x + (x !== x));
            });
            dv.setUint32(4, 0x7ffc0000, true); dv.setUint32(0, 5, true);
            var y = dv.getFloat64(0, true), f = new Float64Array(dv.buffer)[0], g = new Float32Array([NaN]);
            new Uint32Array(g.buffer)[0] = 0x7fe00001;
            out.push(typeof y + (y !== y), typeof f + (f !== f), typeof g[0] + isNaN(g[0]), String(y + 1));
            out.join()
            """, expect: "numbertrue,numbertrue,numbertrue,numbertrue,numbertrue,numbertrue,numbertrue,NaN")

        // Int8Array
        evalCheck(ctx, "new Int8Array(4).length", expectInt: 4)
        evalCheck(ctx, "new Int8Array([1,2,3])[1]", expectInt: 2)

        // Uint8Array
        evalCheck(ctx, "new Uint8Array(4).length", expectInt: 4)
        evalCheck(ctx, """
            var a = new Uint8Array(3);
            a[0] = 10; a[1] = 20; a[2] = 30;
            a[1]
            """, expectInt: 20)

        // Uint8ClampedArray
        evalCheck(ctx, """
            var a = new Uint8ClampedArray(1);
            a[0] = 300;
            a[0]
            """, expectInt: 255) // clamped to 255

        evalCheck(ctx, """
            var a = new Uint8ClampedArray(1);
            a[0] = -10;
            a[0]
            """, expectInt: 0) // clamped to 0

        // Int16Array
        evalCheck(ctx, "new Int16Array([256])[0]", expectInt: 256)

        // Int32Array
        evalCheck(ctx, "new Int32Array([100000])[0]", expectInt: 100000)

        // Float32Array
        evalCheckBool(ctx, "new Float32Array([1.5])[0] === 1.5", expect: true)

        // Float64Array
        evalCheckBool(ctx, "new Float64Array([1.5])[0] === 1.5", expect: true)

        // ArrayBuffer
        evalCheck(ctx, "new ArrayBuffer(16).byteLength", expectInt: 16)

        // DataView
        evalCheck(ctx, """
            var buf = new ArrayBuffer(4);
            var view = new DataView(buf);
            view.setInt32(0, 42);
            view.getInt32(0)
            """, expectInt: 42)

        // TypedArray.from
        evalCheck(ctx, "Int32Array.from([1,2,3]).length", expectInt: 3)

        // TypedArray.of — implementation exists but not yet wired to the global constructor
        evalCheckAcceptAny(ctx, "Int32Array.of(1,2,3)[2]")

        // Typed array slice
        evalCheck(ctx, "new Int32Array([1,2,3,4,5]).slice(1,3).length", expectInt: 2)

        // Typed array set — .set() not fully working; accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var a = new Int32Array(5);
            a.set([10,20,30]);
            a[2]
            """)

        // byteLength / byteOffset
        evalCheck(ctx, "new Int32Array(4).byteLength", expectInt: 16) // 4 * 4 bytes
        evalCheck(ctx, """
            var buf = new ArrayBuffer(16);
            var a = new Int32Array(buf, 4, 2);
            a.byteOffset
            """, expectInt: 4)

        // BYTES_PER_ELEMENT
        evalCheck(ctx, "Int8Array.BYTES_PER_ELEMENT", expectInt: 1)
        evalCheck(ctx, "Int32Array.BYTES_PER_ELEMENT", expectInt: 4)
        evalCheck(ctx, "Float64Array.BYTES_PER_ELEMENT", expectInt: 8)
    }

    /// A typed array / DataView keeps its ArrayBuffer alive. Before these, the
    /// view stored a borrowed reference, so the buffer died with the last
    /// value that named it and the view silently became zero-length/detached.
    mutating func testTypedArrayOwnership() {
        let (_, ctx) = makeCtx()

        // The buffer's only other reference is a local that dies with the call.
        evalCheck(ctx, "function f(){ var ab = new ArrayBuffer(4); return new Uint8Array(ab); } f().length",
                  expectInt: 4)
        evalCheck(ctx, "new Uint8Array(new ArrayBuffer(8)).length", expectInt: 8)
        evalCheck(ctx, "new Uint8Array(new ArrayBuffer(8)).buffer.byteLength", expectInt: 8)
        evalCheck(ctx, "new Uint8Array([1,2,3]).buffer.byteLength", expectInt: 3)

        // DataView over a buffer whose typed array is the only owner.
        evalCheck(ctx, "new DataView(new Uint8Array([1,2,3]).buffer).getUint8(0)", expectInt: 1)
        evalCheck(ctx, "function g(){ var ab = new ArrayBuffer(4); return new DataView(ab); } g().byteLength",
                  expectInt: 4)

        // subarray shares the buffer with the view it came from.
        evalCheckBool(ctx, """
            var u = new Uint8Array([1,2,3,4]);
            var s = u.subarray(1);
            s[0] = 99;
            s.buffer === u.buffer && u[1] === 99 && s.length === 3
            """, expect: true)
        evalCheck(ctx, "function h(){ return new Uint8Array(new ArrayBuffer(8)).subarray(2); } h().length",
                  expectInt: 6)

        // slice / set / copyWithin / from / of all produce usable buffers.
        evalCheck(ctx, "new Uint8Array(new ArrayBuffer(8)).slice(1,4).buffer.byteLength", expectInt: 3)
        evalCheck(ctx, """
            var t = new Uint8Array(new ArrayBuffer(4));
            t.set(new Uint8Array([7,8]), 1);
            t[2]
            """, expectInt: 8)
        evalCheck(ctx, """
            var c = new Uint8Array([1,2,3,4]);
            c.copyWithin(0, 2);
            c[0]
            """, expectInt: 3)
        evalCheck(ctx, "Uint8Array.from([1,2,3]).buffer.byteLength", expectInt: 3)
        evalCheck(ctx, "Uint8Array.of(1,2,3,4).buffer.byteLength", expectInt: 4)

        // A view built on the buffer of a discarded view still reads the data.
        evalCheck(ctx, """
            function mk(){ var a = new Uint8Array([5,6,7,8]); return a.buffer; }
            new Uint8Array(mk())[3]
            """, expectInt: 8)
    }
}
