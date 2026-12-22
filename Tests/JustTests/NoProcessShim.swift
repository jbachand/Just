// NoProcessShim.swift — watchOS / iOS / tvOS / visionOS have no Foundation `Process`. The tests that compare
// against the system jsc (macOS only) still compile there: this stand-in throws XCTSkip from run().
#if !os(macOS)
import Foundation
import XCTest

final class Process {
    enum TerminationReason { case exit, uncaughtSignal }
    var terminationReason: TerminationReason { .exit }
    var executableURL: URL?
    var arguments: [String]?
    var environment: [String: String]?
    var standardOutput: Any?
    var standardError: Any?
    var terminationStatus: Int32 { 0 }
    func run() throws { throw XCTSkip("no Process (jsc) on this platform") }
    func waitUntilExit() {}
}
#endif
