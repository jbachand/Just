// JustLowerCoreTests — PARSE-14: the backend contract (LInsn stream + label table -> JustCode).

import XCTest
@testable import Just

final class JustLowerCoreTests: XCTestCase {
    /// `if (!0) { pushInt 7; drop }; <label at end>`: a branch to a label bound after the last instruction.
    private func stream() -> [LInsn] {
        var a = LInsn(op: .pushInt, operands: JustLOps(0), pushes: 1)
        var j = LInsn(op: .ifFalse, operands: JustLOps(0), pops: 1); j.targetPC = 0; j.targetOperand = 0
        var b = LInsn(op: .pushInt, operands: JustLOps(7), pushes: 1)
        var d = LInsn(op: .drop, pops: 1)
        a.pc = 0; j.pc = 1; b.pc = 2; d.pc = 3
        return [a, j, b, d]
    }

    private func lower(_ insns: [LInsn], labels: [Int32]) -> String {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var meta = JustLowerMeta(); meta.stackSize = 2
        var stats = JustLowerStats()
        let code = insns.withUnsafeBufferPointer { ib in
            labels.withUnsafeBufferPointer { lb in
                try! JustLowerCore.finish(h, insns: ib, labels: lb, info: JustFunctionInfo(), meta: meta,
                                          flags: JustLowerFlags(), stats: &stats)
            }
        }
        return justDisassemble(code, name: "t")
    }

    func testLabelBoundPastTheEndLandsOnRetUndef() {
        let s = lower(stream(), labels: [4])           // label 0 -> instruction 4 == insns.count
        XCTAssertTrue(s.contains("retUndef"), s)
    }

    func testLabelTableMatchesPreResolvedStream() {
        var pre = stream(); pre[1].targetPC = 3        // jump to the drop, pcs as set
        let viaLabels = lower(stream(), labels: [3])
        XCTAssertEqual(viaLabels, lower(pre, labels: []))
    }

    func testEmptyBodyGetsAReturn() {
        XCTAssertTrue(lower([], labels: []).contains("retUndef"))
    }
}
