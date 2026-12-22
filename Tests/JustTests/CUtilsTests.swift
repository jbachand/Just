import XCTest
@testable import Just

final class CUtilsTests: XCTestCase {
    private func dec8(_ b: [UInt8]) -> (UInt32, Int) {
        b.withUnsafeBufferPointer { let r = justUTF8Decode($0.baseAddress!, $0.baseAddress! + $0.count); return (r.cp, r.len) }
    }
    private func enc8(_ cp: UInt32) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 4)
        let n = buf.withUnsafeMutableBufferPointer { justUTF8Encode(cp, $0.baseAddress!) }
        return Array(buf[0..<n])
    }

    func testUTF8RoundTrip() {
        for cp: UInt32 in [0, 0x41, 0x7F, 0x80, 0x7FF, 0x800, 0xFFFF, 0x10000, 0x1F600, 0x10FFFF] {
            let e = enc8(cp)
            XCTAssertEqual(e.count, justUTF8Length(cp))
            let (d, l) = dec8(e)
            XCTAssertEqual(d, cp); XCTAssertEqual(l, e.count)
        }
        XCTAssertEqual(enc8(0x110000), [0xEF, 0xBF, 0xBD])
        XCTAssertEqual(enc8(0xD800), [0xED, 0xA0, 0x80])
    }
    func testUTF8Malformed() {
        XCTAssertEqual(dec8([0xC0, 0x80]).0, 0xFFFD)        // overlong
        XCTAssertEqual(dec8([0xED, 0xA0, 0x80]).0, 0xFFFD)  // surrogate
        XCTAssertEqual(dec8([0xF4, 0x90, 0x80, 0x80]).0, 0xFFFD) // > 10FFFF
        XCTAssertEqual(dec8([0xE2, 0x82]).1, 1)             // truncated
        XCTAssertEqual(dec8([0x80]).1, 1)                   // stray continuation
        XCTAssertEqual(dec8([0xFF]).0, 0xFFFD)
    }
    func testUTF16() {
        var out = [UInt16](repeating: 0, count: 2)
        XCTAssertEqual(justUTF16Encode(0x1F600, &out), 2)
        XCTAssertEqual(out, [0xD83D, 0xDE00])
        let r = out.withUnsafeBufferPointer { justUTF16Decode($0.baseAddress!, $0.baseAddress! + 2) }
        XCTAssertEqual(r.cp, 0x1F600); XCTAssertEqual(r.len, 2)
        let lone: [UInt16] = [0xD83D, 0x41]
        let l = lone.withUnsafeBufferPointer { justUTF16Decode($0.baseAddress!, $0.baseAddress! + 2) }
        XCTAssertEqual(l.cp, 0xD83D); XCTAssertEqual(l.len, 1)
    }
    func testTranscode() {
        let s = "héllo \u{1F600} 世界"
        let u16 = Array(s.utf16), u8 = Array(s.utf8)
        let n8 = u16.withUnsafeBufferPointer { justUTF8Length(ofUTF16: $0.baseAddress!, count: $0.count) }
        XCTAssertEqual(n8, u8.count)
        var o8 = [UInt8](repeating: 0, count: n8)
        let w8 = u16.withUnsafeBufferPointer { p in o8.withUnsafeMutableBufferPointer { justUTF16ToUTF8(p.baseAddress!, count: p.count, $0.baseAddress!) } }
        XCTAssertEqual(w8, n8); XCTAssertEqual(o8, u8)
        let n16 = u8.withUnsafeBufferPointer { justUTF16Length(ofUTF8: $0.baseAddress!, count: $0.count) }
        XCTAssertEqual(n16, u16.count)
        var o16 = [UInt16](repeating: 0, count: n16)
        let w16 = u8.withUnsafeBufferPointer { p in o16.withUnsafeMutableBufferPointer { justUTF8ToUTF16(p.baseAddress!, count: p.count, $0.baseAddress!) } }
        XCTAssertEqual(w16, n16); XCTAssertEqual(o16, u16)
    }
    func testHexAndClasses() {
        XCTAssertEqual(justFromHex(0x39), 9); XCTAssertEqual(justFromHex(0x41), 10); XCTAssertEqual(justFromHex(0x66), 15)
        XCTAssertEqual(justFromHex(0x47), -1); XCTAssertEqual(justFromHex(0x2F), -1); XCTAssertEqual(justFromHex(0x3A), -1)
        XCTAssertTrue(justIsDigit(0x30)); XCTAssertFalse(justIsDigit(0x2F))
        XCTAssertTrue(justIsAlpha(0x5A)); XCTAssertFalse(justIsAlpha(0x5B)); XCTAssertFalse(justIsAlpha(0x40))
        XCTAssertTrue(justIsAlnum(0x7A)); XCTAssertEqual(justASCIIUpper(0x61), 0x41); XCTAssertEqual(justASCIILower(0x5A), 0x7A)
        XCTAssertEqual(justASCIIUpper(0x40), 0x40); XCTAssertEqual(justASCIILower(0x5B), 0x5B)
    }
    private func str(_ f: (UnsafeMutablePointer<UInt8>) -> Int) -> String {
        var b = [UInt8](repeating: 0, count: justIntToASCIIMax)
        let n = b.withUnsafeMutableBufferPointer { f($0.baseAddress!) }
        return String(decoding: b[0..<n], as: UTF8.self)
    }
    func testIntToASCII() {
        XCTAssertEqual(str { justU64toa(0, $0) }, "0")
        XCTAssertEqual(str { justU64toa(UInt64.max, $0) }, "18446744073709551615")
        XCTAssertEqual(str { justU64toa(UInt64.max, radix: 2, $0) }, String(UInt64.max, radix: 2))
        XCTAssertEqual(str { justI64toa(Int64.min, $0) }, "-9223372036854775808")
        XCTAssertEqual(str { justI64toa(-255, radix: 16, $0) }, "-ff")
        XCTAssertEqual(str { justI64toa(Int64.min, radix: 2, $0) }, String(Int64.min, radix: 2))
        XCTAssertEqual(str { justU64toa(123456789, radix: 36, $0) }, String(123456789, radix: 36))
    }
    func testScanUInt() {
        func scan(_ s: String, _ r: Int = 10) -> (UInt64, Int, Bool) {
            let b = Array(s.utf8)
            return b.withUnsafeBufferPointer { let x = justScanUInt($0.baseAddress!, $0.baseAddress! + $0.count, radix: r); return (x.value, x.count, x.overflow) }
        }
        XCTAssertTrue(scan("123x") == (123, 3, false))
        XCTAssertTrue(scan("ff", 16) == (255, 2, false))
        XCTAssertTrue(scan("zZ", 36) == (35 * 36 + 35, 2, false))
        XCTAssertTrue(scan("18446744073709551615") == (UInt64.max, 20, false))
        XCTAssertTrue(scan("18446744073709551616") == (UInt64.max, 20, true))
        XCTAssertTrue(scan("g", 16) == (0, 0, false))
    }
    func testLE() {
        var b = [UInt8](repeating: 0, count: 16)
        b.withUnsafeMutableBytes { justPutLE64($0.baseAddress! + 1, 0x0102030405060708); justPutLE32($0.baseAddress! + 9, 0xAABBCCDD); justPutLE16($0.baseAddress! + 13, 0xEEFF) }
        XCTAssertEqual(Array(b[1..<9]), [8, 7, 6, 5, 4, 3, 2, 1])
        b.withUnsafeBytes {
            XCTAssertEqual(justGetLE64($0.baseAddress! + 1), 0x0102030405060708)
            XCTAssertEqual(justGetLE32($0.baseAddress! + 9), 0xAABBCCDD)
            XCTAssertEqual(justGetLE16($0.baseAddress! + 13), 0xEEFF)
        }
    }
}
