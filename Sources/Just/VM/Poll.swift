// Poll.swift — PERF-1: the loop back-edge interrupt poll by bytecode patching (JSC / V8 style).
//
// The back-edge arms (incLtBri, incCmpBr, cmpLocImmBr, rcmpBr, backward cmpBr / goto / ifTrue / ifFalse) carry no
// poll at all. Every code registers the word index of each backward branch it holds (`justRegisterBackEdges`, at
// the end of lowering; codes are immortal for the heap). `justRequestInterrupt` (the watch thread, or the cycle
// collector's growth trigger on the owner thread) sets `h.interrupt`, lowers `h.frameLimit` (calls), then rewrites
// every registered op word to a poll opcode with one aligned 32-bit store. Ordinary words fit inline;
// words carrying additional flags are saved under the registry lock. The loop's
// `pollBackEdge` arm puts the original word back, polls, and runs the original op at the same ip.
//
// Races are benign because the poll is advisory and the watch asks again every few milliseconds:
// - the owner quickens / de-specializes a back-edge op between the patcher's read and write: either the patch is
//   lost (the next request patches again) or the restore writes the older form back (a guarded or generic form of
//   the same instruction: same operands, same meaning; it re-quickens);
// - a word that already reads `pollBackEdge` is never patched again, so the stored original is never a patch.
// The arm always polls (not only when `h.interrupt` is seen set): a patch seen before the flag still polls once.

import Foundation
import os

/// The heap's back-edge registry: owner-thread appends, any-thread patching, one lock (both are cold).
nonisolated struct JustBackEdgeTable {
    var lock: UnsafeMutablePointer<os_unfair_lock_s>
    var sites: UnsafeMutablePointer<UnsafeMutablePointer<Int32>>?
    var count: Int
    var cap: Int
    var extendedWords: [UnsafeMutablePointer<Int32>: Int32] = [:]
}

nonisolated func justBackEdgeTableCreate() -> UnsafeMutableRawPointer {
    let t = UnsafeMutablePointer<JustBackEdgeTable>.allocate(capacity: 1)
    let l = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
    l.initialize(to: os_unfair_lock_s())
    t.initialize(to: JustBackEdgeTable(lock: l, sites: nil, count: 0, cap: 0))
    return UnsafeMutableRawPointer(t)
}

nonisolated func justBackEdgeTableDestroy(_ raw: UnsafeMutableRawPointer) {
    let t = raw.assumingMemoryBound(to: JustBackEdgeTable.self)
    t.pointee.sites?.deallocate()
    t.pointee.lock.deallocate()
    t.deinitialize(count: 1)
    t.deallocate()
}

/// The word index of the jump offset of a branch op, nil for any other op.
@inline(__always) nonisolated private func justBranchOperand(_ op: JOp) -> Int? {
    switch op {
    case .goto_, .ifTrue, .ifFalse: return 1
    case .cmpBr: return 2
    case .incCmpBr, .incCmpBri, .incLtBri, .cmpLocImmBr, .cmpLocImmBri, .cmpArgImmBr, .cmpArgImmBri, .rcmpBr: return 4
    default: return nil
    }
}

/// Records the backward branches of a freshly lowered code (owner thread, before it first runs).
nonisolated func justRegisterBackEdges(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustCode>) {
    guard let raw = h.pointee.backEdges else { return }
    let t = raw.assumingMemoryBound(to: JustBackEdgeTable.self)
    let ops = c.pointee.ops, n = Int(c.pointee.opCount)
    var pc = 0
    while pc < n {
        guard let op = JOp(rawValue: UInt8(truncatingIfNeeded: ops[pc])) else { break }
        if let k = justBranchOperand(op), ops[pc + k] <= 0 {
            os_unfair_lock_lock(t.pointee.lock)
            if t.pointee.count == t.pointee.cap {
                let nc = max(64, t.pointee.cap * 2)
                let ns = UnsafeMutablePointer<UnsafeMutablePointer<Int32>>.allocate(capacity: nc)
                if let old = t.pointee.sites { ns.update(from: old, count: t.pointee.count); old.deallocate() }
                t.pointee.sites = ns; t.pointee.cap = nc
            }
            t.pointee.sites.unsafelyUnwrapped[t.pointee.count] = ops + pc
            t.pointee.count += 1
            os_unfair_lock_unlock(t.pointee.lock)
        }
        pc += 1 + justOperandCount(op)
    }
}

/// Rewrites every registered back-edge op word to its `pollBackEdge` form (any thread).
@inline(never) nonisolated func justPatchBackEdges(_ h: JustHeapPtr) {
    guard let raw = h.pointee.backEdges else { return }
    let t = raw.assumingMemoryBound(to: JustBackEdgeTable.self)
    let poll = Int32(JOp.pollBackEdge.rawValue)
    os_unfair_lock_lock(t.pointee.lock)
    if let s = t.pointee.sites {
        for i in 0..<t.pointee.count {
            let p = s[i]
            let w = p.pointee
            if w & 0xFF == poll { continue }
            if w & ~0x1FF == 0 {
                p.pointee = poll | w << 16
            } else {
                t.pointee.extendedWords[p] = w
                p.pointee = poll | justPollExtended
            }
        }
    }
    os_unfair_lock_unlock(t.pointee.lock)
}

// This bit is clear in every inline encoding (its payload starts at bit 16).
nonisolated private let justPollExtended: Int32 = 1 << 9

/// The `pollBackEdge` / `pollInterrupt` arm: restore the op word (or take CORE-11's resume word), then poll.
/// Returns the ip to run next; nil = terminate (exception set, uncatchable; unwound from the op).
@inline(never) nonisolated func justServicePoll(_ h: JustHeapPtr, _ ip: UnsafePointer<Int32>) -> UnsafePointer<Int32>? {
    var next = ip
    if ip.pointee & 0xFF == Int32(JOp.pollBackEdge.rawValue) {
        let p = UnsafeMutablePointer(mutating: ip)
        if p.pointee & justPollExtended == 0 {
            p.pointee = p.pointee >> 16
        } else {
            let table = h.pointee.backEdges!.assumingMemoryBound(to: JustBackEdgeTable.self)
            os_unfair_lock_lock(table.pointee.lock)
            p.pointee = table.pointee.extendedWords.removeValue(forKey: p)!
            os_unfair_lock_unlock(table.pointee.lock)
        }
    } else {
        next = h.pointee.pollResume.unsafelyUnwrapped
    }
    return justPollInterrupt(h) ? nil : next
}
