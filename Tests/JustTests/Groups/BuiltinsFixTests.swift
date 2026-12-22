// BuiltinsFixTests.swift: TEST-04. One unit test per engine fix made while porting the builtin groups.

import XCTest
@testable import Just

final class BuiltinsFixTests: XCTestCase {
    private func compileError(_ pattern: String, _ flags: String = "") -> String? {
        guard let f = lreParseFlags(flags) else { return "bad flags" }
        return lreCompile(pattern: pattern, flags: f).error
    }

    /// A quantified group that only STARTS with a lookbehind is quantifiable (RegExpAnnexBLookbehind,
    /// `/(?:(?<=(a))(x)){0,2}/`); the lookaround itself still is not.
    func testGroupStartingWithLookaroundIsQuantifiable() {
        XCTAssertNil(compileError("(?:(?<=(a))(x)){0,2}"))
        XCTAssertNil(compileError("(?:(?<=a)x)*"))
        XCTAssertNil(compileError("(?:(?=a)a)+", "u"))
        XCTAssertNotNil(compileError("(?<=a)*"))
        XCTAssertNotNil(compileError("(?<=a){2}"))
        XCTAssertNotNil(compileError("(?=a)+", "u"))
        XCTAssertNil(compileError("(?=a)+"))   // Annex B: a lookahead is quantifiable without u/v
    }
}
