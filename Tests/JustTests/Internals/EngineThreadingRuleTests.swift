// TEST-10: the runtime belongs to its runner thread. SwiftPM does not supply the app's default MainActor isolation,
// so verify the source annotations that keep Just declarations on their caller's thread in that build as well.

import Foundation
import XCTest

final class EngineThreadingRuleTests: XCTestCase {
    /// Top-level Just declarations follow the engine's column-zero style. Type aliases have no actor isolation
    /// modifier. A declaration explicitly confined to the main actor must state that in its source.
    private static let declaration = try! NSRegularExpression(pattern:
        #"^(?<prefix>(?:(?:@[\w.]+(?:\([^)]*\))?|public|internal|private|fileprivate|package|open|final|indirect|nonisolated(?:\(unsafe\))?)\h+)*)(?<kind>struct|enum|class|actor|protocol|extension|func|let|var)\h+(?<name>[\w`]+)"#)
    private static let isolation = try! NSRegularExpression(pattern: #"\bnonisolated\b|@MainActor\b"#)

    /// Mask comments and Swift string literals without changing columns or line numbers.
    private static func codeOnly(_ source: String) -> String {
        let bytes = Array(source.utf8)
        var code = bytes
        var index = 0

        func count(_ byte: UInt8, from start: Int) -> Int {
            var end = start
            while end < bytes.count, bytes[end] == byte { end += 1 }
            return end - start
        }

        func mask(_ start: Int, _ end: Int) {
            for i in start..<end where bytes[i] != 10 { code[i] = 32 }
        }

        while index < bytes.count {
            if bytes[index] == 47, index + 1 < bytes.count {
                if bytes[index + 1] == 47 {
                    let start = index
                    while index < bytes.count, bytes[index] != 10 { index += 1 }
                    mask(start, index)
                    continue
                }
                if bytes[index + 1] == 42 {
                    let start = index
                    index += 2
                    var depth = 1
                    while index + 1 < bytes.count, depth > 0 {
                        if bytes[index] == 47, bytes[index + 1] == 42 { depth += 1; index += 2 }
                        else if bytes[index] == 42, bytes[index + 1] == 47 { depth -= 1; index += 2 }
                        else { index += 1 }
                    }
                    mask(start, depth == 0 ? index : bytes.count)
                    continue
                }
            }
            let hashes = count(35, from: index)
            let openingQuote = index + hashes
            if openingQuote < bytes.count, bytes[openingQuote] == 34 {
                let start = index
                let quotes = count(34, from: openingQuote) >= 3 ? 3 : 1
                index = openingQuote + quotes
                while index < bytes.count {
                    if bytes[index] == 92, count(35, from: index + 1) >= hashes {
                        index = min(bytes.count, index + hashes + 2)
                        continue
                    }
                    if bytes[index] == 34, count(34, from: index) >= quotes,
                       count(35, from: index + quotes) >= hashes {
                        index += quotes + hashes
                        break
                    }
                    index += 1
                }
                mask(start, index)
            } else {
                index += max(1, hashes)
            }
        }
        return String(decoding: code, as: UTF8.self)
    }

    private static func declarations(in text: String) -> (count: Int, offenses: [String]) {
        var count = 0
        var offenses: [String] = []
        var attributes = ""
        for (index, line) in codeOnly(text).components(separatedBy: "\n").enumerated() {
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = declaration.firstMatch(in: line, range: range) {
                let prefix = ns.substring(with: match.range(withName: "prefix")) + attributes
                count += 1
                if isolation.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) == nil {
                    let kind = ns.substring(with: match.range(withName: "kind"))
                    let name = ns.substring(with: match.range(withName: "name"))
                    offenses.append("\(index + 1): \(kind) \(name)")
                }
                attributes = ""
            } else if line.hasPrefix("@") {
                attributes += " " + line
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                attributes = ""
            }
        }
        return (count, offenses)
    }

    func testTopLevelEngineDeclarationsAreNonisolated() throws {
        #if os(macOS)
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Just", isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var checked = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            let scanned = Self.declarations(in: try String(contentsOf: url, encoding: .utf8))
            checked += scanned.count
            let path = url.path.replacingOccurrences(of: sources.path + "/", with: "")
            offenders.append(contentsOf: scanned.offenses.map { path + ":" + $0 })
        }
        XCTAssertGreaterThan(checked, 500, "found too few engine declarations at \(sources.path)")
        XCTAssertTrue(offenders.isEmpty, "\(offenders.count) engine declarations need explicit isolation:\n" + offenders.sorted().joined(separator: "\n"))
        #else
        throw XCTSkip("the source checkout is available to the macOS test runner")
        #endif
    }

    func testScanIgnoresCommentAndStringText() {
        let fixture = ##"""
            /*
            func nestedComment() {}
            /* class MoreComment {} */
            */
            nonisolated let raw = #"""
            class InTheRawString {}
            """#
            @inline(__always) nonisolated func allowed() {}
            @MainActor
            final class MainThreadOnly {}
            typealias Alias = Int
            public func missed() {} // nonisolated is required
            """##
        let result = Self.declarations(in: fixture)
        XCTAssertEqual(result.count, 4)
        XCTAssertEqual(result.offenses, ["12: func missed"])
    }
}
