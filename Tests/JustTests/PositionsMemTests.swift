import XCTest
import Foundation
@testable import Just

final class PositionsMemTests: XCTestCase {
    /// JUST_POS_FILE=path: table bytes per KB of source (reports; skipped unless set).
    func testTableBytesPerKB() throws {
        guard let path = ProcessInfo.processInfo.environment["JUST_POS_FILE"], let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw XCTSkip("JUST_POS_FILE not set") }
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var out = ""
        do { _ = try JustNewFront.compileScript(text, heap: h, dump: false, dumpOut: &out) }
        catch { print("POSMEM compile failed: \(error)"); return }
        var entries = 0, codes = 0, words = 0
        for c in h.pointee.allCodes { entries += Int(c.pointee.info.posCount); codes += 1; words += Int(c.pointee.opCount) }
        let kb = Double(text.utf8.count) / 1024
        print("POSMEM source \(String(format: "%.1f", kb)) KB, codes \(codes), words \(words), table entries \(entries), bytes \(entries * 8), bytes/KB \(String(format: "%.1f", Double(entries * 8) / kb)), bytes/word \(String(format: "%.2f", Double(entries * 8) / Double(max(words, 1))))")
    }
}
