// LiveTree.swift — Just's node arena as a live, lockable tree for embedders that render it directly.
//
// `JustLiveTree` owns one DOM arena (DOM/Arena.swift) with its atom sink, mutator (DOM/Mutation*.swift), selector
// matcher (DOM/SelectorMatcher.swift, DOM/Query.swift) and shadow-DOM helper (DOM/Shadow.swift). A renderer reads the
// arena in place instead of mirroring it into its own node objects.
//
// THREADS
//  * The arena is single-threaded; this class makes it shareable. One recursive lock guards EVERY read and
//    write (including the caches the readers fill: slot assignment, sibling positions, class tokens, selector memos).
//    A build worker may read while the JS thread mutates: each call sees the tree before or after a write, never in
//    between. `withLock { ... }` holds the lock across several calls (a consistent multi-read, or a batch of writes);
//    calls nest (the lock is recursive). Never block on another thread inside `withLock`. The lock
//    (`JustLiveTreeLock`) spins briefly before it blocks: its critical sections are tens of nanoseconds, and a
//    renderer's build and style workers read concurrently.
//  * `version` (per tree) and `JustLiveTree.globalEpoch` (process-wide) increase on every write, readable without the
//    lock (atomics, release on write / acquire on read): a reader that sees a value sees every write before it.
//
// HANDLES
//  * `JustLiveID` is the arena's node id (slot index + generation). A freed slot gets a new generation, so a handle
//    to a dead node never resolves to the node that reuses its slot. Every read answers "empty" for a dead or
//    unknown handle (nil, [], "", false, 0). An id means something only to the tree that made it.
//
// RETENTION (who keeps a node alive)
//  * A node in a tree lives as long as its parent does (the tree edge). The document from `parseDocument` lives until
//    the next `parseDocument` or the tree is dropped.
//  * The tree HOLDS (one reference each) every node it hands out detached: the results of `create*` and
//    `parseFragment`, and every node a write takes out of its parent (`remove`, `replaceChild`'s old child,
//    `removeAllChildren` with `hold: true`). A hold ends when the node is inserted under a parent (the tree edge takes
//    over), on `release(_:)`, on `releaseDetached()` (drops the hold of every held node that is still parentless,
//    the safe-point sweep), or when the tree is dropped. Nodes removed by other writes (`setTextContent`,
//    `setInnerHTML`, a parser) are freed when nothing holds them, as in a browser with no script reference.
//  * Holding a `JustLiveID` keeps nothing alive.
//
// SYNTHETIC LINKS (renderer-only boxes): `setSyntheticParent` / `setSyntheticChildren` give a node a parent or child
//  list that exists only for readers that ask through `linkedParent` / `linkedChildren` (a layout engine's anonymous
//  table boxes, generated `::before` boxes). The real tree, the DOM reads above, mutation records and `version` are
//  untouched; only `globalEpoch` moves (a cache stamp). `releaseDetached()` never sweeps a node that has a synthetic
//  link (it stays held until `release(_:)` or the tree is dropped). A link to or from a dead node reads as absent.
//
// HOST NODES (page scripts): `hostNode(for:)` hands out `JustLiveHostNode` (API/LiveTreeHost.swift), the node as
//  Just's DOM host object (`JustHostNode`). One object per live node: the cache maps the id to a WEAK entry, so the
//  object stays the same while anyone (Just's wrapper map, a script value) references it, and `===` holds. A host
//  node keeps its node alive (+1 on the arena node, dropped in its deinit) and keeps the tree alive (a strong
//  reference), as a script reference keeps a node alive in a browser. A dead id gets nil, never an object. The
//  side tables the host API needs (element prefixes, namespaced attribute records, document URL / content type)
//  live here, keyed by node, and their entries go when the node dies (`willFree`).
//
// MUTATION HOOK: `mutationHook` is called after every write (any writer), under the lock. A page host that drives
//  scripts through `JustContext` also gets `domMutationHook` for the script-made subset.
//
// NAMES: element names as the parser gave them (lowercase for HTML, authored case for SVG's `linearGradient`),
//  attribute names likewise (HTML lowercase; foreign exact: `viewBox`), namespaces as URIs (HTML included).
//
// Not here (yet): MutationObserver records (the mutator queues none: no observer is registered), custom elements,
//  events, cloning, form state. All declarations are `nonisolated`.

import Foundation
import Synchronization

/// A node of a `JustLiveTree`: the arena id (index + generation). `.none` (raw 0) is no node.
nonisolated public struct JustLiveID: Hashable, Sendable, CustomStringConvertible {
    public let raw: UInt64
    @inline(__always) public init(raw: UInt64) { self.raw = raw }
    public static let none = JustLiveID(raw: 0)
    @inline(__always) public var isNone: Bool { raw == 0 }
    /// Arena slot index (stable while the node lives).
    public var index: UInt32 { UInt32(truncatingIfNeeded: raw) }
    /// Slot generation (bumped when the slot is freed).
    public var generation: UInt32 { UInt32(truncatingIfNeeded: raw >> 32) }
    public var description: String { "JustLiveID(\(index)#\(generation))" }
}

/// Node kinds (DOM `nodeType` numbers; `shadowRoot` reports 11 to the DOM, `none` = dead / unknown handle).
nonisolated public enum JustLiveNodeType: UInt8, Sendable {
    case none = 0
    case element = 1
    case text = 3
    case processingInstruction = 7
    case comment = 8
    case document = 9
    case documentType = 10
    case documentFragment = 11
    case shadowRoot = 12

    /// The DOM `nodeType` number (0 for `none`).
    public var domNodeType: Int { self == .shadowRoot ? 11 : Int(rawValue) }
}

/// Document quirks mode (decided by the parser from the DOCTYPE).
nonisolated public enum JustLiveQuirksMode: UInt8, Sendable {
    case noQuirks = 0
    case quirks = 1
    case limitedQuirks = 2
}

/// A shadow root's record.
nonisolated public struct JustLiveShadowInfo: Sendable, Equatable {
    public var host: JustLiveID
    public var open: Bool
    public var delegatesFocus: Bool
    public var manualAssignment: Bool
    public var clonable: Bool
    public var serializable: Bool
    public var declarative: Bool
}

/// The interaction state `:hover`, `:active`, `:focus*`, `:target` and `:defined` read in this tree's selector calls.
nonisolated public struct JustLiveInteraction: Sendable, Equatable {
    public var hovered: JustLiveID = .none
    public var active: JustLiveID = .none
    public var focused: JustLiveID = .none
    public var focusVisible = true
    /// URL fragment without `#` (`:target`); nil = none.
    public var targetFragment: String?
    /// Custom element names that `:defined` treats as defined.
    public var definedCustomElements: Set<String> = []
    public init(hovered: JustLiveID = .none, active: JustLiveID = .none, focused: JustLiveID = .none,
                focusVisible: Bool = true, targetFragment: String? = nil, definedCustomElements: Set<String> = []) {
        self.hovered = hovered; self.active = active; self.focused = focused; self.focusVisible = focusVisible
        self.targetFragment = targetFragment; self.definedCustomElements = definedCustomElements
    }
}

/// Bumped by every write to any `JustLiveTree` in the process.
nonisolated private let justLiveGlobalEpoch = Atomic<UInt64>(1)
/// Set once any tree attached a shadow root (or parsed markup that may declare one).
nonisolated private let justLiveAnyShadowRoots = Atomic<Bool>(false)

/// The `willFree` hook of every live tree's arena: frees the shadow-DOM side record of a dying node and the tree's
/// side tables for it (`ctx` is the tree, unretained; nil while the tree is being destroyed).
nonisolated private func justLiveWillFree(_ ctx: UnsafeMutableRawPointer?, _ node: UnsafeMutableRawPointer) {
    let r = JustNodeRef(node.assumingMemoryBound(to: JustNode.self))
    JustShadow.willFree(r)
    if let ctx { Unmanaged<JustLiveTree>.fromOpaque(ctx).takeUnretainedValue().nodeWillFree(r.id.raw) }
}

/// A change to a `JustLiveTree`, reported to `JustLiveTree.mutationHook` after it happened (any writer: script
/// through `JustLiveHostNode`, a renderer, the embedder).
nonisolated public struct JustLiveMutation: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case childList, attributes, characterData, shadowRoot, slotAssignment
        /// `parseDocument` / `setDocument` replaced the tree's `document`.
        case document
    }
    public let kind: Kind
    public let target: JustLiveID
    /// `.childList`: the nodes inserted (a fragment's children, in order).
    public let addedNodes: [JustLiveID]
    /// `.childList`: the nodes taken out (they may be dead by the time the hook runs).
    public let removedNodes: [JustLiveID]
    /// `.attributes`: the attribute's qualified name.
    public let attributeName: String?
    public init(kind: Kind, target: JustLiveID, addedNodes: [JustLiveID] = [], removedNodes: [JustLiveID] = [],
                attributeName: String? = nil) {
        self.kind = kind; self.target = target; self.addedNodes = addedNodes; self.removedNodes = removedNodes
        self.attributeName = attributeName
    }
}

/// What `JustLiveTree.layoutRects` asks the embedder's layout for.
nonisolated public enum JustLiveGeometryQuery: Sendable { case bounds, fragments }

/// A tree's liveness handle (`JustLiveTree.handle`): what an embedder keeps instead of a `weak` reference to the tree.
/// A `weak` reference to any Swift object gives it a side table, and from then on every retain and release of that
/// object takes the slow side-table path; a renderer that reads the tree through thousands of short calls a frame pays
/// for that on each one. The handle is a separate object the tree holds strongly: keep the handle (strong or weak),
/// check `isAlive`, and reach the tree through `tree` only while it is true. `isAlive` turns false when the tree's
/// deinit starts. Like a weak load it answers "dropped" only for a drop that happened before the check: an embedder
/// that may drop the tree on another thread while it reads must keep its own strong reference.
nonisolated public final class JustLiveTreeHandle: @unchecked Sendable {
    private let alive = Atomic<Bool>(true)
    /// The tree; valid only while `isAlive` (unretained: holding the handle does not keep the tree).
    public unowned(unsafe) let tree: JustLiveTree
    init(_ tree: JustLiveTree) { self.tree = tree }
    public var isAlive: Bool { alive.load(ordering: .acquiring) }
    fileprivate func markDead() { alive.store(false, ordering: .releasing) }
}

/// The tree's recursive lock: an owner word and a depth over a plain lock (`os_unfair_lock` on Darwin, a default
/// pthread mutex elsewhere). A re-lock by the owner is a load and an increment. A contended acquire spins on the
/// owner word for a short while before it blocks: tree calls hold the lock for tens of nanoseconds, and a kernel wait
/// and wake per call (what a pthread recursive mutex does under contention) costs far more than the work.
/// `JUST_LIVETREE_SPIN` (default 256) is the number of spin rounds before blocking; 0 blocks at once.
nonisolated final class JustLiveTreeLock: @unchecked Sendable {
    private let owner = Atomic<UInt>(0)
    private var depth = 0
#if canImport(Darwin)
    private let word: UnsafeMutablePointer<os_unfair_lock>
#else
    private let word: UnsafeMutablePointer<pthread_mutex_t>
#endif

    init() {
        word = .allocate(capacity: 1)
#if canImport(Darwin)
        word.initialize(to: os_unfair_lock())
#else
        pthread_mutex_init(word, nil)
#endif
    }
    deinit {
#if !canImport(Darwin)
        pthread_mutex_destroy(word)
#endif
        word.deallocate()
    }

    static let spinLimit: Int = Int(ProcessInfo.processInfo.environment["JUST_LIVETREE_SPIN"] ?? "") ?? 256
    @inline(__always) private static var me: UInt { unsafeBitCast(pthread_self(), to: UInt.self) }

    @inline(__always) func lock() {
        let me = Self.me
        if owner.load(ordering: .relaxed) == me { depth += 1; return }
        acquire()
        owner.store(me, ordering: .relaxed)
        depth = 1
    }

    @inline(__always) func unlock() {
        depth -= 1
        if depth == 0 {
            owner.store(0, ordering: .relaxed)
            release()
        }
    }

    /// Threads in the contended acquire path (a batch holder hands the lock over when this is non-zero).
    private let waiters = Atomic<Int>(0)
    /// `JUST_LIVETREE_HANDOFF` (default 0 = off; 4096 was the first default): after a read batch releases the lock
    /// with another thread waiting, the rounds it waits for that thread to take it before it may take the lock
    /// again. Off by default: a renderer's batches run back to back against a reading layout thread, and the spin
    /// cost both of them (the fairness test passes without it; a waiter blocked in the lock still gets it).
    static let handoffLimit: Int = Int(ProcessInfo.processInfo.environment["JUST_LIVETREE_HANDOFF"] ?? "") ?? 0

    /// Called after the outermost unlock of a read batch: lets a waiting thread take the lock first.
    @inline(__always) func handOffIfContended() {
        guard waiters.load(ordering: .relaxed) > 0 else { return }
        var spins = 0
        while spins < JustLiveTreeLock.handoffLimit, owner.load(ordering: .relaxed) == 0,
              waiters.load(ordering: .relaxed) > 0 {
            spins += 1
        }
    }

    /// True while this thread holds the lock.
    @inline(__always) var isHeldByCurrentThread: Bool { owner.load(ordering: .relaxed) == Self.me }

    /// Takes the lock (this thread must not hold it) as a read batch.
    @inline(__always) func beginBatch() { lock() }
    /// Ends the batch `beginBatch` started; a waiting thread gets the lock first.
    @inline(__always) func endBatch() {
        unlock()
        handOffIfContended()
    }

    /// Releases every level this thread holds (it must hold the lock); returns what `relock` restores.
    func releaseAll() -> Int {
        let held = depth
        depth = 0
        owner.store(0, ordering: .relaxed)
        release()
        return held
    }
    /// Takes the lock again at the depth `releaseAll` returned.
    func relock(_ held: Int) {
        acquire()
        owner.store(Self.me, ordering: .relaxed)
        depth = held
    }

    private func acquire() {
        if tryAcquire() { return }
        waiters.wrappingAdd(1, ordering: .relaxed)
        defer { waiters.wrappingSubtract(1, ordering: .relaxed) }
        var spins = 0
        while spins < JustLiveTreeLock.spinLimit {
            if owner.load(ordering: .relaxed) == 0, tryAcquire() { return }
            spins += 1
        }
#if canImport(Darwin)
        os_unfair_lock_lock(word)
#else
        pthread_mutex_lock(word)
#endif
    }
    @inline(__always) private func tryAcquire() -> Bool {
#if canImport(Darwin)
        return os_unfair_lock_trylock(word)
#else
        return pthread_mutex_trylock(word) == 0
#endif
    }
    @inline(__always) private func release() {
#if canImport(Darwin)
        os_unfair_lock_unlock(word)
#else
        pthread_mutex_unlock(word)
#endif
    }
}

/// The identity cache's weak entry (see HOST NODES).
nonisolated struct JustLiveHostRef { weak var node: JustLiveHostNode? }

nonisolated public final class JustLiveTree: @unchecked Sendable {

    // MARK: state (all behind `treeLock`)

    private let treeLock = JustLiveTreeLock()
    private let sink = JustSimpleAtomSink()
    private let arena: JustArena
    private var mutatorStorage: JustMutator?
    private var matcherStorage: JustSelectorMatcher?
    private let shadow: JustShadow
    private let versionCounter = Atomic<UInt64>(1)
    private var documentID: JustLiveID = .none
    private var holds = Set<UInt64>()
    private var interaction = JustLiveInteraction()
    private var targetAtom: UInt32 = 0
    fileprivate var definedAtoms = Set<UInt32>()
    /// FORM-FACTS: the page's control state for the form pseudo-classes, installed for one selector call by
    /// `withFormFacts` (the realm's forms state; nil = the content attributes).
    fileprivate var formFacts: ((JustLiveID, UInt32) -> Int32)?
    // Read caches, valid for `cacheVersion` (the arena version they were built at).
    private var cacheVersion: UInt64 = 0
    private var positions: [UInt64: (index: Int, elementIndex: Int, elementCount: Int)] = [:]
    // Class tokens depend on attributes only: valid for `classCacheVersion` (the arena's attribute version), so
    // child-list and text writes keep them (`JUST_LIVETREE_ATTR_VERSION_LEGACY=1`: dropped on every write).
    private var classCacheVersion: UInt64 = 0
    private var classCache: [UInt64: [String]] = [:]
    private var lowerNames: [UInt32: String] = [:]
    // Synthetic links (see SYNTHETIC LINKS): node raw -> parent (`.none` = linked to no parent) / children.
    // A node with an entry carries `syntheticParentFlag` / `syntheticKidsFlag`, so the readers of every other node
    // skip the dictionary (`JUST_LIVETREE_SYNTH_FLAGS_LEGACY=1`: always look it up).
    private var syntheticParents: [UInt64: JustLiveID] = [:]
    private var syntheticKids: [UInt64: [JustLiveID]] = [:]
    static let syntheticParentFlag = JustNodeFlag.userFlagA
    static let syntheticKidsFlag = JustNodeFlag.userFlagB
    static let synthFlagsLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_LIVETREE_SYNTH_FLAGS_LEGACY"] == "1"
        if on { print("[JustLiveTree] synthetic links: dictionary lookup per read (JUST_LIVETREE_SYNTH_FLAGS_LEGACY=1)") }
        return on
    }()
    /// May `n` have a synthetic parent entry? (false: it has none; true: look it up.)
    @inline(__always) private func mayHaveSyntheticParent(_ n: JustNodeRef) -> Bool {
        if syntheticParents.isEmpty { return false }
        return JustLiveTree.synthFlagsLegacy || n.has(JustLiveTree.syntheticParentFlag)
    }
    @inline(__always) private func mayHaveSyntheticKids(_ n: JustNodeRef) -> Bool {
        if syntheticKids.isEmpty { return false }
        return JustLiveTree.synthFlagsLegacy || n.has(JustLiveTree.syntheticKidsFlag)
    }
    // Host nodes (see HOST NODES) and the side tables the DOM host API needs; entries go when the node dies.
    private var hostCache: [UInt64: JustLiveHostRef] = [:]
    private var elementPrefixes: [UInt64: String] = [:]
    private var attributeMeta: [UInt64: [String: JustHostAttribute]] = [:]   // qualified name -> (ns, prefix, local)
    private var documentInfo: [UInt64: (url: String, contentType: String)] = [:]
    private var mutationHookStorage: ((JustLiveMutation) -> Void)?
    private var embedderStorageValue: AnyObject?
    private var handleStorage: JustLiveTreeHandle?
    private var geometryStorage: ((JustLiveID, JustLiveGeometryQuery) -> [JustLayoutRect])?

    /// Random per tree: embedders derive process-unique node identities from it and a `JustLiveID`.
    public let instanceID = UInt64.random(in: 1 ... .max)

    @inline(__always) private var mutator: JustMutator { mutatorStorage.unsafelyUnwrapped }
    @inline(__always) private var matcher: JustSelectorMatcher { matcherStorage.unsafelyUnwrapped }

    public init() {
        arena = JustArena.create(sink: sink)
        arena.setWillFree(ctx: nil, justLiveWillFree)
        shadow = JustShadow(arena: arena)
        mutatorStorage = JustMutator(arena: arena)
        matcherStorage = JustSelectorMatcher(arena: arena)
        arena.setWillFree(ctx: Unmanaged.passUnretained(self).toOpaque(), justLiveWillFree)
        handleStorage = JustLiveTreeHandle(self)
    }

    /// This tree's liveness handle (one per tree; see `JustLiveTreeHandle`). Hold it instead of `weak var tree`.
    public var handle: JustLiveTreeHandle { handleStorage.unsafelyUnwrapped }

    deinit {
        handleStorage?.markDead()
        treeLock.lock()
        arena.setWillFree(ctx: nil, justLiveWillFree)   // the side tables go with the object
        holds.removeAll()             // destroy() frees every node, held or not
        matcherStorage = nil
        mutatorStorage = nil          // releases the template-contents documents (needs the arena)
        arena.destroy()               // finalizes every node still live (willFree runs for each)
        treeLock.unlock()
    }

    // MARK: locking and versions

    /// Runs `body` with the tree's lock held (recursive: the tree's own calls nest inside).
    @inline(__always)
    public func withLock<T>(_ body: () throws -> T) rethrows -> T {
        treeLock.lock()
        defer { treeLock.unlock() }
        return try body()
    }

    /// Runs `body` as one read batch: the tree's calls inside it re-enter a lock this thread already holds instead of
    /// each taking it. For a reader that makes many short calls in a row (a renderer's per-box work). `body` must
    /// not write to the tree and must not block on another thread. Another thread waits for the whole batch (keep
    /// batches short; `outsideReadBatch` for long work that does not read); when one waits as the batch ends, the
    /// lock can be handed to it before this thread takes it again (`JUST_LIVETREE_HANDOFF`, off by default). Letting a waiter in
    /// between a batch's calls was measured and dropped: under a contending reader it made a 7800-command
    /// display-list build 3-8x slower.
    @inline(__always)
    public func withReadBatch<T>(_ body: () throws -> T) rethrows -> T {
        if treeLock.isHeldByCurrentThread { return try body() }
        treeLock.beginBatch()
        defer { treeLock.endBatch() }
        return try body()
    }

    /// Runs `body` with this thread's hold of the lock given up (a read batch's work that does not touch the tree,
    /// such as text shaping, so other threads may read meanwhile); the hold is taken back after. A plain call when
    /// the thread does not hold the lock. Only for a batch's own code: whatever the thread read before may have
    /// changed after.
    public func outsideReadBatch<T>(_ body: () throws -> T) rethrows -> T {
        guard treeLock.isHeldByCurrentThread else { return try body() }
        let d = treeLock.releaseAll()
        defer { treeLock.relock(d) }
        return try body()
    }

    /// Increases on every write to this tree.
    public var version: UInt64 { versionCounter.load(ordering: .acquiring) }

    /// Increases on every attribute write to this tree (set, replace, remove; parsers and clones included) and on
    /// nothing else: a cache of attribute-derived values per node (keyed by the node's id, so a reused slot never
    /// hits) stays valid while it is unchanged. Read under the lock to pair it with the reads it validates.
    public var attributeVersion: UInt64 { withLock { arena.attrVersion } }

    /// Increases on every write to any tree in the process (a cache stamp for renderers).
    public static var globalEpoch: UInt64 { justLiveGlobalEpoch.load(ordering: .acquiring) }
    /// Moves `globalEpoch` for a change the trees cannot see (host state a cache depends on).
    public static func bumpGlobalEpoch() { justLiveGlobalEpoch.wrappingAdd(1, ordering: .releasing) }
    /// True once any tree has (or may have) a shadow root: until then the flat tree is the DOM tree everywhere.
    public static var anyShadowRoots: Bool { justLiveAnyShadowRoots.load(ordering: .acquiring) }

    /// After every write, still under the lock.
    @inline(__always) private func wrote() {
        versionCounter.wrappingAdd(1, ordering: .releasing)
        justLiveGlobalEpoch.wrappingAdd(1, ordering: .releasing)
    }

    /// Reports a write to `mutationHook` (under the lock, after the write). The lists are built only with a hook set.
    @inline(__always) private func notify(_ kind: JustLiveMutation.Kind, _ target: JustLiveID,
                                          added: @autoclosure () -> [JustLiveID] = [],
                                          removed: @autoclosure () -> [JustLiveID] = [], attribute: String? = nil) {
        guard let hook = mutationHookStorage else { return }
        hook(JustLiveMutation(kind: kind, target: target, addedNodes: added(), removedNodes: removed(), attributeName: attribute))
    }

    /// Called after every write to this tree, still under the tree's lock (so it may read the tree, and must not
    /// block on another thread). Every writer is reported: script through `JustLiveHostNode`, the embedder, a
    /// renderer. Parsing a detached fragment or document, the factories, `release` and synthetic links are not writes
    /// to anything attached and are not reported.
    public var mutationHook: ((JustLiveMutation) -> Void)? {
        get { withLock { mutationHookStorage } }
        set { withLock { mutationHookStorage = newValue } }
    }

    /// An object the embedder keeps with this tree (a renderer's per-tree read caches). Just never looks inside it;
    /// it is released with the tree (its deinit must not call the tree). Read and written under the tree's lock, so an embedder that reads and fills its
    /// own caches inside `withLock { ... }` serializes them with every tree read and write.
    public var embedderStorage: AnyObject? {
        get { withLock { embedderStorageValue } }
        set { withLock { embedderStorageValue = newValue } }
    }

    @inline(__always) private func ref(_ id: JustLiveID) -> JustNodeRef? {
        id.raw == 0 ? nil : arena.node(JustNodeID(raw: id.raw))
    }
    @inline(__always) private func lid(_ r: JustNodeRef) -> JustLiveID { JustLiveID(raw: r.id.raw) }
    @inline(__always) private func lid(_ r: JustNodeRef?) -> JustLiveID? { r.map { JustLiveID(raw: $0.id.raw) } }

    /// Drops the read caches when the arena changed since they were filled.
    @inline(__always) private func validateCaches() {
        let v = arena.version
        if cacheVersion != v {
            positions.removeAll(keepingCapacity: true)
            if JustLiveTree.attrVersionLegacy { classCache.removeAll(keepingCapacity: true) }
            cacheVersion = v
        }
    }
    /// Drops the class-token cache when an attribute changed since it was filled (or, with
    /// `JUST_LIVETREE_ATTR_VERSION_LEGACY=1`, on any write, through `validateCaches`). Also bounds it: dead nodes'
    /// entries (their ids never resolve again) go when it outgrows the live nodes.
    @inline(__always) private func validateClassCache() {
        validateCaches()
        let v = arena.attrVersion
        if classCacheVersion != v || classCache.count > 2 * arena.liveNodes + 64 {
            classCache.removeAll(keepingCapacity: true)
            classCacheVersion = v
        }
    }
    static let attrVersionLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_LIVETREE_ATTR_VERSION_LEGACY"] == "1"
        if on { print("[JustLiveTree] class-token cache dropped on every write (JUST_LIVETREE_ATTR_VERSION_LEGACY=1)") }
        return on
    }()

    // MARK: diagnostics

    /// Nodes alive in the arena.
    public var liveNodeCount: Int { withLock { arena.liveNodes } }
    /// Nodes the tree currently holds (see RETENTION).
    public var heldCount: Int { withLock { holds.count } }
    public func isHeld(_ id: JustLiveID) -> Bool { withLock { holds.contains(id.raw) && ref(id) != nil } }

    // MARK: parsing

    /// The document of the last `parseDocument` (or `setDocument`); `.none` before.
    public var document: JustLiveID { withLock { documentID } }

    /// Parses a whole document into the arena and makes it `document` (the previous document is released: its nodes
    /// die unless held). `declarativeShadowRoots`: `<template shadowrootmode>` becomes a shadow root (HTML §13.2.6.4.1).
    @discardableResult
    public func parseDocument(_ html: String, scriptingEnabled: Bool = true, declarativeShadowRoots: Bool = true) -> JustLiveID {
        withLock {
            let doc = JustHTMLParser.parse(arena: arena, html,
                                           options: JustHTMLParseOptions(scriptingEnabled: scriptingEnabled,
                                                                         allowDeclarativeShadowRoots: declarativeShadowRoots))
            if declarativeShadowRoots, Self.mayDeclareShadowRoot(html) { justLiveAnyShadowRoots.store(true, ordering: .releasing) }
            let id = lid(doc)
            holds.insert(id.raw)                      // the parser's +1
            let old = documentID
            documentID = id
            if !old.isNone, old != id { releaseLocked(old) }
            wrote()
            notify(.document, id)
            return id
        }
    }

    /// Makes an existing document node (`createDocument`, or a parsed one) the tree's `document`. False when `id` is
    /// not a live document. The tree keeps it alive while it is `document`.
    @discardableResult
    public func setDocument(_ id: JustLiveID) -> Bool {
        withLock {
            guard let d = ref(id), d.isDocument else { return false }
            if documentID == id { return true }
            if !holds.contains(id.raw) { d.retain(); holds.insert(id.raw) }
            let old = documentID
            documentID = id
            if !old.isNone { releaseLocked(old) }
            wrote()
            notify(.document, id)
            return true
        }
    }

    private static func mayDeclareShadowRoot(_ html: String) -> Bool {
        var s = html
        return s.withUTF8 { b -> Bool in
            let needle = Array("shadowrootmode".utf8)
            guard b.count >= needle.count else { return false }
            var i = 0
            outer: while i + needle.count <= b.count {
                for k in 0..<needle.count {
                    var c = b[i + k]
                    if c >= 0x41 && c <= 0x5A { c += 32 }
                    if c != needle[k] { i += 1; continue outer }
                }
                return true
            }
            return false
        }
    }

    /// The innerHTML fragment algorithm with `context` (an element of this tree) as the context element: a held,
    /// parentless DocumentFragment (`.none` when `context` is not a live element). Scripts in it are marked already
    /// started (they never run).
    public func parseFragment(_ html: String, context: JustLiveID) -> JustLiveID {
        withLock {
            guard let ctx = ref(context), ctx.isElement else { return .none }
            let frag = JustHTMLParser.parseFragment(arena: arena, html, context: ctx,
                                                    options: JustHTMLParseOptions(scriptingEnabled: !mutator.isInert(ctx),
                                                                                  allowDeclarativeShadowRoots: false))
            let id = lid(frag)
            holds.insert(id.raw)
            wrote()
            return id
        }
    }

    /// The fragment algorithm with a synthesized context element (`contextLocalName` in `contextNamespaceURI`).
    public func parseFragment(_ html: String, contextLocalName: String = "body",
                              contextNamespaceURI: String? = nil) -> JustLiveID {
        withLock {
            let frag = JustHTMLParser.parseFragment(arena: arena, html, contextName: contextLocalName,
                                                    contextNS: Self.nsCode(contextNamespaceURI))
            let id = lid(frag)
            holds.insert(id.raw)
            wrote()
            return id
        }
    }

    // MARK: reads: kind and names

    public func isAlive(_ id: JustLiveID) -> Bool { withLock { ref(id) != nil } }

    public func nodeType(_ id: JustLiveID) -> JustLiveNodeType {
        withLock { ref(id).map { JustLiveNodeType(rawValue: $0.type) ?? JustLiveNodeType.none } ?? JustLiveNodeType.none }
    }

    /// Element local name as the parser gave it (lowercase HTML, authored-case foreign names); nil for non-elements.
    public func localName(_ id: JustLiveID) -> String? {
        withLock {
            guard let n = ref(id), n.isElement else { return nil }
            return sink.name(of: n.tag) ?? ""
        }
    }

    /// `localName` lowercased (case-insensitive HTML type selectors on authored-case names).
    public func lowercasedLocalName(_ id: JustLiveID) -> String? {
        withLock {
            guard let n = ref(id), n.isElement else { return nil }
            let name = sink.name(of: n.tag) ?? ""
            guard n.has(JustNodeFlag.tagHasUpper) || name.utf8.contains(where: { $0 >= 0x80 }) else { return name }
            if let l = lowerNames[n.tag] { return l }
            let l = name.lowercased()
            lowerNames[n.tag] = l
            return l
        }
    }

    /// Element namespace URI (HTML: the XHTML namespace); nil for non-elements.
    public func namespaceURI(_ id: JustLiveID) -> String? {
        withLock {
            guard let n = ref(id), n.isElement else { return nil }
            switch n.ns {
            case JustNS.html: return JustNS.htmlURI
            case JustNS.svg: return JustNS.svgURI
            case JustNS.mathml: return JustNS.mathmlURI
            default:
                let a = n.ext?.pointee.nsAtom ?? 0
                return a == 0 ? nil : sink.name(of: a)
            }
        }
    }

    /// True for an element in the HTML namespace.
    public func isHTMLElement(_ id: JustLiveID) -> Bool { withLock { ref(id).map { $0.isElement && $0.isHTML } ?? false } }

    public func doctypeName(_ id: JustLiveID) -> String { doctypeField(id, arena.wk.name) }
    public func doctypePublicId(_ id: JustLiveID) -> String { doctypeField(id, arena.wk.publicId) }
    public func doctypeSystemId(_ id: JustLiveID) -> String { doctypeField(id, arena.wk.systemId) }
    private func doctypeField(_ id: JustLiveID, _ atom: UInt32) -> String {
        withLock {
            guard let n = ref(id), n.isDocumentType else { return "" }
            return n.attribute(atom)?.toString() ?? ""
        }
    }

    /// The document's DocumentType child (`document.doctype`).
    public func doctype(_ id: JustLiveID) -> JustLiveID? {
        withLock {
            guard let d = ref(id), d.isDocument else { return nil }
            var c = d.firstChild
            while let x = c { if x.isDocumentType { return lid(x) }; c = x.nextSibling }
            return nil
        }
    }

    public func quirksMode(_ id: JustLiveID) -> JustLiveQuirksMode {
        withLock { ref(id).map { JustLiveQuirksMode(rawValue: $0.quirksMode) ?? .noQuirks } ?? .noQuirks }
    }

    /// DOM "node document" (nil for a document, a dead node, or a node made without one).
    public func ownerDocument(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.ownerDocument) } } }

    /// Shadow-including connectedness (the tree's root is a document).
    public func isConnected(_ id: JustLiveID) -> Bool { withLock { ref(id)?.isConnected ?? false } }

    // MARK: reads: tree links

    /// The parent. `crossingShadowRoot`: a shadow root answers its host (the shadow-including parent) instead of nil.
    public func parent(_ id: JustLiveID, crossingShadowRoot: Bool = false) -> JustLiveID? {
        withLock {
            guard let n = ref(id) else { return nil }
            if let p = n.parent { return lid(p) }
            if crossingShadowRoot, n.isShadowRoot { return lid(n.shadowHost) }
            return nil
        }
    }
    public func firstChild(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.firstChild) } } }
    public func lastChild(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.lastChild) } } }
    public func nextSibling(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.nextSibling) } } }
    public func previousSibling(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.previousSibling) } } }
    public func childCount(_ id: JustLiveID) -> Int { withLock { ref(id)?.childCount ?? 0 } }
    public func hasChildren(_ id: JustLiveID) -> Bool { withLock { ref(id)?.hasChildren ?? false } }

    /// The children in order (a snapshot).
    public func children(_ id: JustLiveID) -> [JustLiveID] {
        withLock {
            guard let n = ref(id) else { return [] }
            var out: [JustLiveID] = []
            out.reserveCapacity(n.childCount)
            var c = n.firstChild
            while let x = c { out.append(lid(x)); c = x.nextSibling }
            return out
        }
    }

    /// The element children in order (a snapshot).
    public func childElements(_ id: JustLiveID) -> [JustLiveID] {
        withLock {
            guard let n = ref(id) else { return [] }
            var out: [JustLiveID] = []
            var c = n.firstElementChild()
            while let x = c { out.append(lid(x)); c = x.nextElementSibling() }
            return out
        }
    }

    /// The nearest following (`forward`) or preceding element sibling.
    public func elementSibling(_ id: JustLiveID, forward: Bool) -> JustLiveID? {
        withLock {
            guard let n = ref(id) else { return nil }
            return lid(forward ? n.nextElementSibling() : n.previousElementSibling())
        }
    }

    /// The sibling `offset` places away (any node type; 0 = the node itself).
    public func sibling(_ id: JustLiveID, offset: Int) -> JustLiveID? {
        withLock {
            guard let n = ref(id), n.parent != nil else { return nil }
            return lid(n.sibling(offset: offset))
        }
    }

    /// Position among the parent's children: (index, index among elements, element count). nil without a parent
    /// (a shadow root has none). Cached per parent until the next write, so a walk over n siblings is O(n).
    public func siblingPosition(_ id: JustLiveID) -> (index: Int, elementIndex: Int, elementCount: Int)? {
        withLock {
            guard let n = ref(id), let p = n.parent else { return nil }
            validateCaches()
            if let hit = positions[id.raw] { return hit }
            var total = 0
            var c = p.firstChild
            while let x = c { if x.isElement { total += 1 }; c = x.nextSibling }
            var i = 0, ei = 0
            c = p.firstChild
            while let x = c {
                positions[x.id.raw] = (i, ei, total)
                if x.isElement { ei += 1 }
                i += 1
                c = x.nextSibling
            }
            return positions[id.raw]
        }
    }

    /// Descendant elements in tree order (light tree only: shadow trees and template contents are not entered).
    public func descendantElements(_ id: JustLiveID) -> [JustLiveID] {
        withLock {
            guard let root = ref(id) else { return [] }
            var out: [JustLiveID] = []
            var n = root.nextInPreOrder(root: root)
            while let c = n { if c.isElement { out.append(lid(c)) }; n = c.nextInPreOrder(root: root) }
            return out
        }
    }

    /// The top of the node's tree (itself when parentless). `composed`: climbs through shadow hosts.
    public func root(_ id: JustLiveID, composed: Bool = false) -> JustLiveID? {
        withLock { ref(id).map { lid(JustShadow.rootNode($0, composed: composed)) } }
    }

    /// Tree order of two nodes of one tree: -1 `a` first, 1 `b` first, 0 same (arbitrary but consistent across trees).
    public func compareTreeOrder(_ a: JustLiveID, _ b: JustLiveID) -> Int {
        withLock {
            guard let x = ref(a), let y = ref(b) else { return 0 }
            return x.compareTreeOrder(y)
        }
    }

    /// True when `ancestor` is a strict ancestor of `id` in the light tree.
    public func isDescendant(_ id: JustLiveID, of ancestor: JustLiveID) -> Bool {
        withLock {
            guard let n = ref(id), let a = ref(ancestor) else { return false }
            return n.isDescendant(of: a)
        }
    }

    // MARK: reads: attributes

    public func attributeCount(_ id: JustLiveID) -> Int {
        withLock { ref(id).map { $0.isElement ? $0.attributeCount : 0 } ?? 0 }
    }

    /// (qualified name, value) in attribute-list order. Elements and doctypes (name / publicId / systemId).
    public func attributes(_ id: JustLiveID) -> [(name: String, value: String)] {
        withLock {
            guard let n = ref(id) else { return [] }
            let k = n.attributeCount
            var out: [(name: String, value: String)] = []
            out.reserveCapacity(k)
            for i in 0..<k { out.append((sink.name(of: n.attributeName(at: i)) ?? "", n.attributeValue(at: i).toString())) }
            return out
        }
    }

    /// Attribute names in attribute-list order.
    public func attributeNames(_ id: JustLiveID) -> [String] {
        withLock {
            guard let n = ref(id) else { return [] }
            return (0..<n.attributeCount).map { sink.name(of: n.attributeName(at: $0)) ?? "" }
        }
    }

    /// The value of the attribute named exactly `name`. `ignoringASCIICase`: when no exact match exists, the first
    /// attribute whose name equals `name` ASCII-case-insensitively (`viewbox` finds `viewBox`).
    public func attribute(_ id: JustLiveID, _ name: String, ignoringASCIICase: Bool = false) -> String? {
        withLock {
            guard let n = ref(id) else { return nil }
            return attributeLocked(n, name, ignoringASCIICase)?.toString()
        }
    }

    public func hasAttribute(_ id: JustLiveID, _ name: String, ignoringASCIICase: Bool = false) -> Bool {
        withLock {
            guard let n = ref(id) else { return false }
            return attributeLocked(n, name, ignoringASCIICase) != nil
        }
    }

    private func attributeLocked(_ n: JustNodeRef, _ name: String, _ ignoringCase: Bool) -> JustDOMStr? {
        if let a = sink.existingAtom(name), let v = n.attribute(a) { return v }
        guard ignoringCase else { return nil }
        for i in 0..<n.attributeCount {
            if let s = sink.name(of: n.attributeName(at: i)), Self.asciiCaseInsensitiveEqual(s, name) {
                return n.attributeValue(at: i)
            }
        }
        return nil
    }

    static func asciiCaseInsensitiveEqual(_ a: String, _ b: String) -> Bool {
        var x = a.utf8.makeIterator(), y = b.utf8.makeIterator()
        while true {
            switch (x.next(), y.next()) {
            case (nil, nil): return true
            case (var p?, var q?):
                if p >= 0x41 && p <= 0x5A { p += 32 }
                if q >= 0x41 && q <= 0x5A { q += 32 }
                if p != q { return false }
            default: return false
            }
        }
    }

    /// The `id` attribute ("" when present and empty; nil when absent).
    /// A non-empty id is answered from its interned atom (the arena keeps it in step with every `id` write), so no
    /// string is built per call (`JUST_LIVETREE_ID_ATOM_LEGACY=1`: converted from the attribute value each time).
    public func idAttribute(_ id: JustLiveID) -> String? {
        withLock {
            guard let n = ref(id), n.isElement else { return nil }
            if !JustLiveTree.idAtomLegacy, n.has(JustNodeFlag.hasID) {
                let a = n.idAtom
                if a != 0, let s = sink.name(of: a) { return s }
            }
            return n.attribute(arena.wk.id)?.toString()
        }
    }
    static let idAtomLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_LIVETREE_ID_ATOM_LEGACY"] == "1"
        if on { print("[JustLiveTree] idAttribute converts the value per call (JUST_LIVETREE_ID_ATOM_LEGACY=1)") }
        return on
    }()

    /// Class tokens (ASCII-whitespace split, de-duplicated, in order). Cached until the next write.
    public func classNames(_ id: JustLiveID) -> [String] {
        withLock {
            guard let n = ref(id), n.isElement, n.has(JustNodeFlag.hasClass) else { return [] }
            validateClassCache()
            if let hit = classCache[id.raw] { return hit }
            let t = n.classTokens()
            let names = t.map { sink.name(of: $0) ?? "" }
            classCache[id.raw] = names
            return names
        }
    }

    /// `classList.contains(name)`: an integer compare, no allocation.
    public func hasClass(_ id: JustLiveID, _ name: String) -> Bool {
        withLock {
            guard let n = ref(id), n.isElement, n.has(JustNodeFlag.hasClass), let a = sink.existingAtom(name) else { return false }
            return n.hasClass(a)
        }
    }

    /// The first element with this id in the tree of `root` (a document or shadow root; tree order).
    public func elementByID(_ id: String, in root: JustLiveID) -> JustLiveID? {
        withLock {
            guard let r = ref(root), r.isDocument || r.isShadowRoot, let a = sink.existingAtom(id) else { return nil }
            return lid(arena.getElementById(root: r, atom: a))
        }
    }

    // MARK: reads: text

    /// Character data of a text, comment or processing instruction node; nil for anything else.
    public func data(_ id: JustLiveID) -> String? { withLock { ref(id)?.data?.toString() } }

    /// DOM `textContent`: character data for text / comment / PI, the concatenated descendant Text data for an
    /// element / fragment / shadow root, nil for a document, doctype or dead node.
    public func textContent(_ id: JustLiveID) -> String? {
        withLock {
            guard let n = ref(id) else { return nil }
            if let d = n.data { return d.toString() }
            guard n.isElement || n.isFragment || n.isShadowRoot else { return nil }
            return descendantTextLocked(n, skipping: [])
        }
    }

    /// The concatenated Text data under `id` in tree order, not entering elements whose local name is in
    /// `skippingElementsNamed` (exact names). A Text node answers its own data; anything else with no text "".
    public func descendantText(_ id: JustLiveID, skippingElementsNamed: Set<String> = []) -> String {
        withLock {
            guard let n = ref(id) else { return "" }
            if n.isText { return n.data?.toString() ?? "" }
            guard n.isElement || n.isDocument || n.isFragment || n.isShadowRoot else { return "" }
            return descendantTextLocked(n, skipping: skippingElementsNamed)
        }
    }

    /// The concatenated Text data under `root` in tree order (elements named in `skipping` and their subtrees left
    /// out). Each Latin-1 piece is converted once (`JustDOMStr.toString`, straight to UTF-8) and appended (any UTF-16
    /// piece: the unit buffer); a single Text child is returned as is. `JUST_LIVETREE_TEXT_UNITS_LEGACY=1`: the old UTF-16 unit buffer.
    private func descendantTextLocked(_ root: JustNodeRef, skipping: Set<String>) -> String {
        if JustLiveTree.textUnitsLegacy { return descendantTextUnitsLocked(root, skipping: skipping) }
        if let only = root.firstChild, only.nextSibling == nil, only.isText, let d = only.data { return d.toString() }
        var out = ""
        var n = root.nextInPreOrder(root: root)
        while let c = n {
            if c.isText, let d = c.data {
                // UTF-16 pieces join unit by unit (a surrogate pair split across Text nodes stays one character).
                if d.isWide { return descendantTextUnitsLocked(root, skipping: skipping) }
                if d.count > 0 { if out.isEmpty { out = d.toString() } else { out += d.toString() } }
            } else if c.isElement, !skipping.isEmpty, let name = sink.name(of: c.tag), skipping.contains(name) {
                n = c.nextSkippingChildren(root: root)
                continue
            }
            n = c.nextInPreOrder(root: root)
        }
        return out
    }
    static let textUnitsLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_LIVETREE_TEXT_UNITS_LEGACY"] == "1"
        if on { print("[JustLiveTree] descendant text through a UTF-16 buffer (JUST_LIVETREE_TEXT_UNITS_LEGACY=1)") }
        return on
    }()
    private func descendantTextUnitsLocked(_ root: JustNodeRef, skipping: Set<String>) -> String {
        var units: [UInt16] = []
        var n = root.nextInPreOrder(root: root)
        while let c = n {
            if c.isText, let d = c.data {
                if d.isWide { units.append(contentsOf: UnsafeBufferPointer(start: d.utf16, count: d.count)) }
                else { for i in 0..<d.count { units.append(UInt16(d.latin1[i])) } }
            } else if c.isElement, !skipping.isEmpty, let name = sink.name(of: c.tag), skipping.contains(name) {
                n = c.nextSkippingChildren(root: root)
                continue
            }
            n = c.nextInPreOrder(root: root)
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// The language that applies (HTML §3.2.6.2): the nearest inclusive shadow-including ancestor's `lang` (or
    /// `xml:lang`) value, lowercased; "" when that value is empty; nil when none declares one.
    public func language(_ id: JustLiveID) -> String? {
        withLock {
            var cur = ref(id)
            while let c = cur {
                if c.isElement, c.has(JustNodeFlag.hasLang) {
                    if let v = c.attribute(arena.wk.lang) ?? c.attribute(arena.wk.xmlLang) { return v.toString().lowercased() }
                }
                cur = c.parent ?? (c.isShadowRoot ? c.shadowHost : nil)
            }
            return nil
        }
    }

    // MARK: reads: script flags

    /// HTML "already started" on a `<script>`.
    public func scriptAlreadyStarted(_ id: JustLiveID) -> Bool { withLock { ref(id)?.has(JustNodeFlag.scriptAlreadyStarted) ?? false } }
    /// HTML "non-blocking" on a `<script>` (set on scripts made by `createElement`; the parser leaves it unset).
    public func scriptNonBlocking(_ id: JustLiveID) -> Bool { withLock { ref(id)?.has(JustNodeFlag.scriptNonBlocking) ?? false } }

    // MARK: reads: shadow DOM, templates, the flat tree

    /// The shadow root attached to a host (open or closed).
    public func shadowRoot(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.shadowRoot) } } }
    /// The host of a shadow root (nil for anything else).
    public func shadowHost(_ id: JustLiveID) -> JustLiveID? {
        withLock { ref(id).flatMap { $0.isShadowRoot ? lid($0.shadowHost) : nil } }
    }
    /// A shadow root's record (nil for anything else).
    public func shadowInfo(_ id: JustLiveID) -> JustLiveShadowInfo? {
        withLock {
            guard let r = ref(id), r.isShadowRoot else { return nil }
            let f = JustShadow.flags(r)
            return JustLiveShadowInfo(host: lid(r.shadowHost) ?? JustLiveID.none, open: f & JustShadowFlag.open != 0,
                                      delegatesFocus: f & JustShadowFlag.delegatesFocus != 0,
                                      manualAssignment: f & JustShadowFlag.manual != 0,
                                      clonable: f & JustShadowFlag.clonable != 0,
                                      serializable: f & JustShadowFlag.serializable != 0,
                                      declarative: f & JustShadowFlag.declarative != 0)
        }
    }
    /// A `<template>`'s contents fragment.
    public func templateContent(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid($0.templateContent) } } }

    /// True for an HTML `<slot>` element.
    public func isSlot(_ id: JustLiveID) -> Bool { withLock { ref(id).map { shadow.isSlot($0) } ?? false } }

    /// A slot's assigned nodes (DOM "find slottables"); `flatten` = "find flattened slottables".
    public func assignedNodes(_ slot: JustLiveID, flatten: Bool = false) -> [JustLiveID] {
        withLock {
            guard let s = ref(slot) else { return [] }
            return shadow.assignedNodes(s, flatten: flatten).map { lid($0) }
        }
    }

    /// The slot a slottable is assigned to (DOM "find a slot"; any mode unless `openOnly`).
    public func assignedSlot(_ id: JustLiveID, openOnly: Bool = false) -> JustLiveID? {
        withLock { ref(id).flatMap { lid(shadow.findSlot($0, openOnly: openOnly)) } }
    }

    /// Children in the flat tree (CSS Scoping 1 §2.1): a host's shadow root's children, a slot's assigned nodes (its
    /// children as fallback), everything else its children.
    public func flatTreeChildren(_ id: JustLiveID) -> [JustLiveID] {
        withLock {
            guard let n = ref(id) else { return [] }
            var it = shadow.flatTreeChildren(of: n)
            var out: [JustLiveID] = []
            while let c = it.next() { out.append(lid(c)) }
            return out
        }
    }

    /// Flat-tree parent: the host for the top of a shadow tree, the slot for an assigned light child, nil for an
    /// unassigned light child of a host and for a shadow root.
    public func flatTreeParent(_ id: JustLiveID) -> JustLiveID? { withLock { ref(id).flatMap { lid(shadow.flatTreeParent(of: $0)) } } }

    /// A light child of a shadow host that no slot takes (it has no box).
    public func isUnslottedLightChild(_ id: JustLiveID) -> Bool { withLock { ref(id).map { shadow.isUnslottedLightChild($0) } ?? false } }

    // MARK: reads: markup

    /// `innerHTML` (element, document, fragment, shadow root; a template serializes its contents).
    public func innerHTML(_ id: JustLiveID) -> String {
        withLock {
            guard let n = ref(id) else { return "" }
            let s = mutator.innerHTML(of: n.isElement ? (n.templateContent ?? n) : n)
            defer { s.release() }
            return s.toString()
        }
    }

    /// `outerHTML` (any node: text is escaped, a document serializes its children).
    public func outerHTML(_ id: JustLiveID) -> String {
        withLock {
            guard let n = ref(id) else { return "" }
            let s = n.isDocument ? mutator.innerHTML(of: n) : mutator.outerHTML(of: n)
            defer { s.release() }
            return s.toString()
        }
    }

    // MARK: writes: factories (results are held: see RETENTION)

    private func hold(_ r: JustNodeRef) -> JustLiveID {
        let id = lid(r)
        holds.insert(id.raw)
        wrote()
        return id
    }
    private var ownerForNew: JustNodeRef? { ref(documentID) }
    /// The node document for a factory: `owner` when it is a live document, else `document`.
    private func owner(_ owner: JustLiveID?) -> JustNodeRef? {
        if let o = owner, let d = ref(o), d.isDocument { return d }
        return ownerForNew
    }

    public func createDocument() -> JustLiveID { withLock { hold(arena.createDocument()) } }
    /// The factories below make nodes whose node document is `ownerDocument` (default: the tree's `document`).
    public func createFragment(ownerDocument: JustLiveID? = nil) -> JustLiveID {
        withLock { hold(arena.createFragment(ownerDocument: owner(ownerDocument))) }
    }
    public func createText(_ data: String, ownerDocument: JustLiveID? = nil) -> JustLiveID {
        withLock { hold(arena.createText(data, ownerDocument: owner(ownerDocument))) }
    }
    public func createComment(_ data: String, ownerDocument: JustLiveID? = nil) -> JustLiveID {
        withLock { hold(arena.createComment(data, ownerDocument: owner(ownerDocument))) }
    }
    public func createDocumentType(name: String, publicId: String = "", systemId: String = "",
                                   ownerDocument: JustLiveID? = nil) -> JustLiveID {
        withLock {
            let a = arena.string(name), b = arena.string(publicId), c = arena.string(systemId)
            defer { a.release(); b.release(); c.release() }
            return hold(arena.createDoctype(name: a, publicId: b, systemId: c, ownerDocument: owner(ownerDocument)))
        }
    }

    /// An element. HTML (`namespaceURI` nil or the XHTML namespace): the name is ASCII-lowercased unless
    /// `preservingCase`; other namespaces keep the name exactly; "" is the null namespace. A `<script>` starts
    /// non-blocking; a `<template>` gets its contents fragment (owned by the inert template-contents document).
    /// `prefix` is the namespace prefix `createElementNS` split off (the local name is stored without it).
    public func createElement(_ localName: String, namespaceURI: String? = nil, preservingCase: Bool = false,
                              prefix: String? = nil, ownerDocument: JustLiveID? = nil) -> JustLiveID {
        withLock {
            let ns = Self.nsCode(namespaceURI)
            let name = ns == JustNS.html && !preservingCase ? Self.asciiLowercased(localName) : localName
            let doc = owner(ownerDocument)
            let el = arena.createElement(tag: arena.atom(name), ns: ns, mixedCase: name.utf8.contains { $0 >= 0x41 && $0 <= 0x5A },
                                         ownerDocument: doc)
            if ns == JustNS.other, let uri = namespaceURI, !uri.isEmpty { el.ensureExt().pointee.nsAtom = arena.atom(uri) }
            if ns == JustNS.html && name == "script" { el.set(JustNodeFlag.scriptNonBlocking, true) }
            if ns == JustNS.html && name == "template" {
                let f = arena.createFragment(ownerDocument: doc.map { mutator.inertDocument(for: $0) })
                arena.setTemplateContent(host: el, fragment: f)
                f.release()
            }
            if let p = prefix, !p.isEmpty { elementPrefixes[el.id.raw] = p }
            return hold(el)
        }
    }

    /// The namespace prefix of an element made by `createElement(prefix:)`; nil otherwise.
    public func elementPrefix(_ id: JustLiveID) -> String? {
        withLock { elementPrefixes.isEmpty || ref(id) == nil ? nil : elementPrefixes[id.raw] }
    }

    /// Parses a document WITHOUT making it the tree's `document` (DOMParser, `createHTMLDocument`): a held document.
    /// Scripting is disabled by default; declarative shadow roots are not attached; a leading U+FEFF is text (string
    /// input, as WebKit's DOMParser).
    public func parseDetachedDocument(_ html: String, scriptingEnabled: Bool = false) -> JustLiveID {
        withLock {
            let doc = JustHTMLParser.parse(arena: arena, html,
                                           options: JustHTMLParseOptions(scriptingEnabled: scriptingEnabled,
                                                                         allowDeclarativeShadowRoots: false,
                                                                         skipsLeadingBOM: false))
            let id = lid(doc)
            holds.insert(id.raw)                      // the parser's +1
            wrote()
            return id
        }
    }

    /// DOM "adopt" of a parentless node (its subtree, shadow trees and template contents) into `document`. No-op for
    /// a parented node, a document, or when `document` is not a live document.
    public func adopt(_ id: JustLiveID, into document: JustLiveID) {
        withLock {
            guard let n = ref(id), n.parent == nil, !n.isDocument, let d = ref(document), d.isDocument else { return }
            mutator.adopt(n, into: d)
            wrote()
        }
    }

    // MARK: document metadata (URL, content type) and layout geometry

    /// Records the URL and content type of a document (the tree's `document`, or one from `createDocument` /
    /// `parseDetachedDocument`). nil `url` forgets both. Not a write (no version move).
    public func setDocumentURL(_ document: JustLiveID, _ url: String?, contentType: String = "text/html") {
        withLock {
            guard ref(document)?.isDocument == true else { return }
            if let url { documentInfo[document.raw] = (url, contentType) } else { documentInfo.removeValue(forKey: document.raw) }
        }
    }
    public func documentURL(_ document: JustLiveID) -> String? { withLock { ref(document) == nil ? nil : documentInfo[document.raw]?.url } }
    public func documentContentType(_ document: JustLiveID) -> String? {
        withLock { ref(document) == nil ? nil : documentInfo[document.raw]?.contentType }
    }
    /// The document base URL (HTML §2.4.1): the first `<base href>` in tree order resolved against the document URL,
    /// else the document URL; nil without a recorded URL.
    public func documentBaseURL(_ document: JustLiveID) -> String? {
        withLock {
            guard let url = documentURL(document) else { return nil }
            guard let base = querySelector(document, "base[href]"), let href = attribute(base, "href"),
                  let resolved = WHATWGURL.parse(href, base: url)?.href else { return url }
            return resolved
        }
    }

    /// The embedder's layout, asked by `layoutRects` (getBoundingClientRect / getClientRects). Called WITHOUT the
    /// tree's lock, on the thread that asks.
    public var geometryProvider: ((JustLiveID, JustLiveGeometryQuery) -> [JustLayoutRect])? {
        get { withLock { geometryStorage } }
        set { withLock { geometryStorage = newValue } }
    }
    /// The node's boxes from `geometryProvider` ([] without one).
    public func layoutRects(_ id: JustLiveID, _ query: JustLiveGeometryQuery) -> [JustLayoutRect] {
        let provider = geometryProvider
        return provider?(id, query) ?? []
    }

    // MARK: attributes with namespaces (the DOM host API)

    private static let xlinkURI = "http://www.w3.org/1999/xlink"
    private static let xmlURI = "http://www.w3.org/XML/1998/namespace"
    private static let xmlnsURI = "http://www.w3.org/2000/xmlns/"

    /// An attribute record from the stored qualified name and the parser's namespace id (HTML §13.2.6.1 "adjust
    /// foreign attributes": xlink / xml / xmlns).
    private static func attributeRecord(_ name: String, _ value: String, flags: UInt32) -> JustHostAttribute {
        let uri: String
        switch flags {
        case JustAttrNS.xlink: uri = xlinkURI
        case JustAttrNS.xml: uri = xmlURI
        case JustAttrNS.xmlns: uri = xmlnsURI
        default: return JustHostAttribute(name, value)
        }
        guard let colon = name.firstIndex(of: ":") else { return JustHostAttribute(namespaceURI: uri, localName: name, value: value) }
        return JustHostAttribute(namespaceURI: uri, prefix: String(name[..<colon]),
                                 localName: String(name[name.index(after: colon)...]), value: value)
    }

    private func hostAttributesLocked(_ n: JustNodeRef) -> [JustHostAttribute] {
        let k = n.attributeCount
        guard k > 0 else { return [] }
        let meta = attributeMeta.isEmpty ? nil : attributeMeta[n.id.raw]
        var out: [JustHostAttribute] = []
        out.reserveCapacity(k)
        for i in 0..<k {
            let name = sink.name(of: n.attributeName(at: i)) ?? ""
            let value = n.attributeValue(at: i).toString()
            if var m = meta?[name] { m.value = value; out.append(m); continue }
            out.append(Self.attributeRecord(name, value, flags: n.attributeFlags(at: i)))
        }
        return out
    }

    /// The element's attributes in attribute-list order, with namespace, prefix and local name.
    public func hostAttributes(_ id: JustLiveID) -> [JustHostAttribute] {
        withLock {
            guard let n = ref(id), n.isElement else { return [] }
            return hostAttributesLocked(n)
        }
    }

    /// The attribute with this expanded name (namespace nil = no namespace).
    public func hostAttribute(_ id: JustLiveID, namespaceURI: String?, localName: String) -> JustHostAttribute? {
        withLock {
            guard let n = ref(id), n.isElement else { return nil }
            if namespaceURI == nil, attributeMeta.isEmpty || attributeMeta[id.raw] == nil {
                // Fast path: a no-namespace attribute's qualified name is its local name.
                guard let a = sink.existingAtom(localName), let i = arena.attrIndex(n.p, a) else { return nil }
                if n.attributeFlags(at: i) == JustAttrNS.none { return JustHostAttribute(localName, n.attributeValue(at: i).toString()) }
            }
            return hostAttributesLocked(n).first { $0.namespaceURI == namespaceURI && $0.localName == localName }
        }
    }

    /// Sets `attribute` (name already case-processed by the caller): an attribute with the same (namespace, local
    /// name) changes in place, else it is appended. One under another prefix is replaced (it moves to the end).
    public func setHostAttribute(_ id: JustLiveID, _ attribute: JustHostAttribute) {
        withLock {
            guard let n = ref(id), n.isElement else { return }
            let qname = attribute.name
            if attribute.namespaceURI != nil,
               let older = hostAttributesLocked(n).first(where: {
                   $0.namespaceURI == attribute.namespaceURI && $0.localName == attribute.localName && $0.name != qname }),
               let a = sink.existingAtom(older.name) {
                mutator.removeAttribute(n, name: a)
                attributeMeta[id.raw]?.removeValue(forKey: older.name)
            }
            let flags: UInt32
            switch attribute.namespaceURI {
            case nil: flags = JustAttrNS.none
            case Self.xlinkURI? where attribute.prefix != nil: flags = JustAttrNS.xlink
            case Self.xmlURI? where attribute.prefix != nil: flags = JustAttrNS.xml
            case Self.xmlnsURI? where attribute.prefix != nil || attribute.localName == "xmlns": flags = JustAttrNS.xmlns
            default: flags = JustAttrNS.none
            }
            let v = arena.string(attribute.value)
            mutator.setAttribute(n, name: arena.atom(qname), value: v, flags: flags)
            v.release()
            if flags == JustAttrNS.none, attribute.namespaceURI != nil || attribute.prefix != nil {
                var m = attribute; m.value = ""
                attributeMeta[id.raw, default: [:]][qname] = m
            } else if !attributeMeta.isEmpty {
                attributeMeta[id.raw]?.removeValue(forKey: qname)
            }
            wrote()
            notify(.attributes, id, attribute: qname)
        }
    }

    /// Removes the attribute with this expanded name. True if it existed.
    @discardableResult
    public func removeHostAttribute(_ id: JustLiveID, namespaceURI: String?, localName: String) -> Bool {
        withLock {
            guard let n = ref(id), n.isElement,
                  let name = hostAttributesLocked(n).first(where: { $0.namespaceURI == namespaceURI && $0.localName == localName })?.name,
                  let a = sink.existingAtom(name), mutator.removeAttribute(n, name: a) else { return false }
            if !attributeMeta.isEmpty { attributeMeta[id.raw]?.removeValue(forKey: name) }
            wrote()
            notify(.attributes, id, attribute: name)
            return true
        }
    }

    // MARK: host nodes (identity cache; see HOST NODES)

    /// The one `JustLiveHostNode` of a live node (the same object while any reference to it exists); nil for a dead
    /// or unknown id. The host node keeps the node alive (one reference) while it lives.
    public func hostNode(for id: JustLiveID) -> JustLiveHostNode? {
        withLock {
            guard let n = ref(id) else { return nil }
            return hostNodeLocked(n)
        }
    }

    private func hostNodeLocked(_ n: JustNodeRef) -> JustLiveHostNode {
        let raw = n.id.raw
        if let h = hostCache[raw]?.node { return h }
        n.retain()                                    // the host node's reference (released in its deinit)
        let h = JustLiveHostNode(tree: self, id: JustLiveID(raw: raw))
        hostCache[raw] = JustLiveHostRef(node: h)
        return h
    }

    /// The host node of a node the tree holds (a factory or parser result), the tree's hold ending: the host node is
    /// then its only owner (it dies with its last reference, as an unreferenced node does in a browser).
    func hostNodeTakingHold(_ id: JustLiveID) -> JustLiveHostNode? {
        withLock {
            guard let n = ref(id) else { return nil }
            let h = hostNodeLocked(n)
            releaseLocked(id)
            return h
        }
    }

    /// A host node's deinit: forgets its cache entry (unless a new host node already replaced it) and drops its
    /// reference on the node.
    func hostNodeDidDeinit(_ id: JustLiveID) {
        withLock {
            if let e = hostCache[id.raw], e.node == nil { hostCache.removeValue(forKey: id.raw) }
            ref(id)?.release()
        }
    }

    /// Host nodes alive now (diagnostics, tests).
    public var hostNodeCount: Int { withLock { hostCache.values.reduce(0) { $0 + ($1.node == nil ? 0 : 1) } } }

    /// The arena's `willFree` for this tree: drops the side-table entries of a dying node (under the lock).
    fileprivate func nodeWillFree(_ raw: UInt64) {
        if !hostCache.isEmpty { hostCache.removeValue(forKey: raw) }
        if !elementPrefixes.isEmpty { elementPrefixes.removeValue(forKey: raw) }
        if !attributeMeta.isEmpty { attributeMeta.removeValue(forKey: raw) }
        if !documentInfo.isEmpty { documentInfo.removeValue(forKey: raw) }
    }

    private static func nsCode(_ uri: String?) -> UInt8 {
        switch uri {
        case nil, JustNS.htmlURI?: return JustNS.html
        case JustNS.svgURI?: return JustNS.svg
        case JustNS.mathmlURI?: return JustNS.mathml
        default: return JustNS.other
        }
    }

    static func asciiLowercased(_ s: String) -> String {
        guard s.utf8.contains(where: { $0 >= 0x41 && $0 <= 0x5A }) else { return s }
        return String(decoding: s.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }, as: UTF8.self)
    }

    // MARK: writes: retention

    /// Ends the tree's hold on `id` (it dies unless it is in a tree or referenced by one). No-op when not held.
    public func release(_ id: JustLiveID) { withLock { releaseLocked(id) } }

    private func releaseLocked(_ id: JustLiveID) {
        guard holds.remove(id.raw) != nil, let n = ref(id) else { return }
        if documentID == id { documentID = .none }
        n.release()
        wrote()
    }

    /// Ends the hold of every held node that is still parentless (except `document`). Returns how many were released.
    /// Call at a safe point: every detached handle the caller did not insert somewhere becomes dead.
    @discardableResult
    public func releaseDetached() -> Int {
        withLock {
            var drop: [UInt64] = []
            for raw in holds where raw != documentID.raw {
                guard let n = arena.node(JustNodeID(raw: raw)) else { drop.append(raw); continue }
                if n.parent == nil, syntheticParents[raw] == nil, syntheticKids[raw] == nil { drop.append(raw) }
            }
            // Forget the links of nodes that died.
            syntheticParents = syntheticParents.filter { arena.node(JustNodeID(raw: $0.key)) != nil }
            syntheticKids = syntheticKids.filter { arena.node(JustNodeID(raw: $0.key)) != nil }
            for raw in drop { releaseLocked(JustLiveID(raw: raw)) }   // also forgets holds of dead ids
            return drop.count
        }
    }

    /// A node that just got a parent no longer needs the tree's hold.
    @inline(__always) private func dropHoldIfParented(_ n: JustNodeRef) {
        if n.parent != nil, holds.remove(n.id.raw) != nil { n.release() }
    }

    // MARK: synthetic links

    /// Gives `id` a synthetic parent (nil: linked to no parent) seen only through `linkedParent`. Nothing in the
    /// real tree changes; only `globalEpoch` moves.
    public func setSyntheticParent(_ id: JustLiveID, _ parent: JustLiveID?) {
        withLock {
            guard let n = ref(id) else { return }
            syntheticParents[id.raw] = parent ?? JustLiveID.none   // explicit: `.none` here would be Optional.none
            n.set(JustLiveTree.syntheticParentFlag, true)
            JustLiveTree.bumpGlobalEpoch()
        }
    }

    /// Gives `id` a synthetic child list seen only through `linkedChildren` (the children keep their real parents).
    public func setSyntheticChildren(_ id: JustLiveID, _ children: [JustLiveID]) {
        withLock {
            guard let n = ref(id) else { return }
            syntheticKids[id.raw] = children
            n.set(JustLiveTree.syntheticKidsFlag, true)
            JustLiveTree.bumpGlobalEpoch()
        }
    }

    /// Removes both synthetic links of `id`.
    public func clearSyntheticLinks(_ id: JustLiveID) {
        withLock {
            let a = syntheticParents.removeValue(forKey: id.raw) != nil
            let b = syntheticKids.removeValue(forKey: id.raw) != nil
            if let n = ref(id) {
                n.set(JustLiveTree.syntheticParentFlag, false)
                n.set(JustLiveTree.syntheticKidsFlag, false)
            }
            if a || b { JustLiveTree.bumpGlobalEpoch() }
        }
    }

    /// True when `id` (alive) has a synthetic parent or child list.
    public func hasSyntheticLinks(_ id: JustLiveID) -> Bool {
        withLock {
            guard let n = ref(id) else { return false }
            return (mayHaveSyntheticParent(n) && syntheticParents[id.raw] != nil)
                || (mayHaveSyntheticKids(n) && syntheticKids[id.raw] != nil)
        }
    }

    /// The synthetic parent link: nil = none set; `.some(nil)` = linked to no parent (or to a dead node).
    public func syntheticParent(_ id: JustLiveID) -> JustLiveID?? {
        withLock {
            guard let n = ref(id), mayHaveSyntheticParent(n), let p = syntheticParents[id.raw] else { return nil }
            let target: JustLiveID? = ref(p) != nil ? p : nil
            return Optional<JustLiveID?>.some(target)
        }
    }

    /// The synthetic child list (dead entries dropped); nil when none is set.
    public func syntheticChildren(_ id: JustLiveID) -> [JustLiveID]? {
        withLock {
            guard let n = ref(id), mayHaveSyntheticKids(n), let k = syntheticKids[id.raw] else { return nil }
            return k.filter { ref($0) != nil }
        }
    }

    /// The parent a renderer walks: the synthetic parent when set, else the shadow-including parent.
    public func linkedParent(_ id: JustLiveID) -> JustLiveID? {
        withLock {
            guard let n = ref(id) else { return nil }
            if mayHaveSyntheticParent(n), let p = syntheticParents[id.raw] { return ref(p) != nil ? p : nil }
            if let p = n.parent { return lid(p) }
            return n.isShadowRoot ? lid(n.shadowHost) : nil
        }
    }

    /// The children a renderer walks: the synthetic child list when set, else the children.
    public func linkedChildren(_ id: JustLiveID) -> [JustLiveID] {
        withLock {
            guard let n = ref(id) else { return [] }
            if mayHaveSyntheticKids(n), let k = syntheticChildren(id) { return k }
            var out: [JustLiveID] = []
            out.reserveCapacity(n.childCount)
            var c = n.firstChild
            while let x = c { out.append(lid(x)); c = x.nextSibling }
            return out
        }
    }

    /// Calls `body` with each child a renderer walks (as `linkedChildren`, in order), under the lock, without building
    /// an array; returns the number of children. `body` must not write to the tree.
    @discardableResult
    public func forEachLinkedChild(_ id: JustLiveID, _ body: (JustLiveID) -> Void) -> Int {
        withLock {
            guard let n = ref(id) else { return 0 }
            var count = 0
            if mayHaveSyntheticKids(n), let k = syntheticKids[id.raw] {
                for c in k where ref(c) != nil { body(c); count += 1 }   // dead entries dropped, no array copy
                return count
            }
            var c = n.firstChild
            while let x = c { body(lid(x)); count += 1; c = x.nextSibling }
            return count
        }
    }

    /// `linkedChildren(id).count` without building the list.
    public func linkedChildCount(_ id: JustLiveID) -> Int {
        withLock {
            guard let n = ref(id) else { return 0 }
            if mayHaveSyntheticKids(n), let k = syntheticKids[id.raw] { return k.reduce(0) { ref($1) != nil ? $0 + 1 : $0 } }
            return n.childCount
        }
    }

    // MARK: writes: tree

    /// DOM pre-insert: `child` (a fragment contributes its children) into `parent` before `before` (nil = append).
    /// False when the DOM refuses it (HierarchyRequestError / NotFoundError) or a handle is dead.
    @discardableResult
    public func insert(_ child: JustLiveID, into parent: JustLiveID, before: JustLiveID? = nil) -> Bool {
        withLock {
            guard let c = ref(child), let p = ref(parent) else { return false }
            var r: JustNodeRef?
            if let b = before, !b.isNone { guard let x = ref(b) else { return false }; r = x }
            let moved: [JustNodeRef] = c.isFragment ? childRefs(c) : [c]
            do { try mutator.preInsert(c, into: p, before: r) } catch { return false }
            for m in moved { dropHoldIfParented(m) }
            wrote()
            notify(.childList, parent, added: moved.map { lid($0) })
            return true
        }
    }

    private func childRefs(_ n: JustNodeRef) -> [JustNodeRef] {
        var out: [JustNodeRef] = []
        var c = n.firstChild
        while let x = c { out.append(x); c = x.nextSibling }
        return out
    }

    @discardableResult
    public func appendChild(_ child: JustLiveID, to parent: JustLiveID) -> Bool { insert(child, into: parent, before: nil) }

    /// Takes `id` out of its parent. `hold` (default): the tree holds it (it stays usable until released); otherwise
    /// it dies unless something else references it. No-op without a parent.
    public func remove(_ id: JustLiveID, hold: Bool = true) {
        withLock {
            guard let n = ref(id), let p = n.parent else { return }
            let from = lid(p)
            n.retain()
            mutator.remove(n)
            if hold, !holds.contains(id.raw) { holds.insert(id.raw) } else { n.release() }
            wrote()
            notify(.childList, from, removed: [id])
        }
    }

    /// DOM `replaceChild`: `old` (a child of `parent`) is replaced by `new` (a fragment contributes its children).
    /// `old` is then held. False when refused.
    @discardableResult
    public func replaceChild(_ old: JustLiveID, with new: JustLiveID, in parent: JustLiveID) -> Bool {
        withLock {
            guard let o = ref(old), let n = ref(new), let p = ref(parent) else { return false }
            let moved: [JustNodeRef] = n.isFragment ? childRefs(n) : [n]
            o.retain()
            do { try mutator.replaceChild(o, with: n, in: p) } catch { o.release(); return false }
            if o.parent == nil, !holds.contains(old.raw) { holds.insert(old.raw) } else { o.release() }
            for m in moved { dropHoldIfParented(m) }
            wrote()
            notify(.childList, parent, added: moved.map { lid($0) }, removed: [old])
            return true
        }
    }

    /// Removes every child of `id` (one "replace all"). `hold`: the tree holds each removed child.
    public func removeAllChildren(_ id: JustLiveID, hold: Bool = false) {
        withLock {
            guard let n = ref(id), n.hasChildren else { return }
            let kids = childRefs(n)
            let removedIDs = mutationHookStorage == nil ? [] : kids.map { lid($0) }
            if hold { for k in kids { k.retain() } }
            mutator.replaceAll(with: nil, in: n)
            if hold {
                for k in kids {
                    // Our +1 becomes the hold; a child that is somehow still parented (or already held) drops it.
                    if k.parent == nil, !holds.contains(k.id.raw) { holds.insert(k.id.raw) } else { k.release() }
                }
            }
            wrote()
            notify(.childList, id, removed: removedIDs)
        }
    }

    // MARK: writes: attributes and data

    /// `setAttribute`: an HTML element's name is ASCII-lowercased unless `preservingCase`; foreign elements keep the
    /// name exactly. No-op on a non-element.
    public func setAttribute(_ id: JustLiveID, _ name: String, _ value: String, preservingCase: Bool = false) {
        withLock {
            guard let n = ref(id), n.isElement else { return }
            let key = n.isHTML && !preservingCase ? Self.asciiLowercased(name) : name
            let v = arena.string(value)
            mutator.setAttribute(n, name: arena.atom(key), value: v)
            v.release()
            if !attributeMeta.isEmpty { attributeMeta[id.raw]?.removeValue(forKey: key) }
            wrote()
            notify(.attributes, id, attribute: key)
        }
    }

    /// `removeAttribute` (same name rule as `setAttribute`). True if it existed.
    @discardableResult
    public func removeAttribute(_ id: JustLiveID, _ name: String, preservingCase: Bool = false) -> Bool {
        withLock {
            guard let n = ref(id), n.isElement else { return false }
            let key = n.isHTML && !preservingCase ? Self.asciiLowercased(name) : name
            guard let a = sink.existingAtom(key), mutator.removeAttribute(n, name: a) else { return false }
            if !attributeMeta.isEmpty { attributeMeta[id.raw]?.removeValue(forKey: key) }
            wrote()
            notify(.attributes, id, attribute: key)
            return true
        }
    }

    /// Replaces the data of a text, comment or PI node.
    public func setData(_ id: JustLiveID, _ data: String) {
        withLock {
            guard let n = ref(id), n.data != nil else { return }
            mutator.setData(n, data)
            wrote()
            notify(.characterData, id)
        }
    }

    /// DOM `textContent = s`: character data replaces its data; an element / fragment / shadow root replaces all its
    /// children with one Text node (none when `s` is empty). Removed children die unless held.
    public func setTextContent(_ id: JustLiveID, _ s: String) {
        withLock {
            guard let n = ref(id) else { return }
            let isData = n.data != nil
            let removedIDs = mutationHookStorage == nil || isData ? [] : childRefs(n).map { lid($0) }
            mutator.setTextContent(n, s)
            wrote()
            if isData { notify(.characterData, id) }
            else { notify(.childList, id, added: children(id), removed: removedIDs) }
        }
    }

    /// `innerHTML = html` on an element (a template: its contents) or shadow root. Removed children die unless held.
    public func setInnerHTML(_ id: JustLiveID, _ html: String) {
        withLock {
            guard let n = ref(id) else { return }
            let target = n.isElement && n.isHTML ? (n.templateContent ?? n) : n
            let removedIDs = mutationHookStorage == nil ? [] : childRefs(target).map { lid($0) }
            mutator.setInnerHTML(n, html)
            wrote()
            notify(.childList, lid(target), added: children(lid(target)), removed: removedIDs)
        }
    }

    public func setQuirksMode(_ id: JustLiveID, _ mode: JustLiveQuirksMode) {
        withLock {
            guard let n = ref(id), n.isDocument else { return }
            n.quirksMode = mode.rawValue
            wrote()
        }
    }

    public func setScriptAlreadyStarted(_ id: JustLiveID, _ on: Bool) {
        withLock { guard let n = ref(id) else { return }; n.set(JustNodeFlag.scriptAlreadyStarted, on); wrote() }
    }
    public func setScriptNonBlocking(_ id: JustLiveID, _ on: Bool) {
        withLock { guard let n = ref(id) else { return }; n.set(JustNodeFlag.scriptNonBlocking, on); wrote() }
    }

    // MARK: writes: shadow DOM

    /// DOM "attach a shadow root". nil when the host cannot have one (NotSupportedError). A declarative root of the
    /// same mode is reused (its children removed). The host owns the root (no hold).
    @discardableResult
    public func attachShadow(_ host: JustLiveID, _ options: JustShadowOptions) -> JustLiveID? {
        withLock {
            guard let h = ref(host) else { return nil }
            guard case .ok(let root) = shadow.attachShadow(host: h, options: options) else { return nil }
            justLiveAnyShadowRoots.store(true, ordering: .releasing)
            wrote()
            notify(.shadowRoot, host)
            return lid(root)
        }
    }

    /// `slot.assign(...nodes)` (manual slot assignment). Nodes other than elements and text are ignored.
    public func assignSlot(_ slot: JustLiveID, _ nodes: [JustLiveID]) {
        withLock {
            guard let s = ref(slot) else { return }
            shadow.assign(slot: s, nodes: nodes.compactMap { ref($0) })
            wrote()
            notify(.slotAssignment, slot)
        }
    }

    // MARK: selectors (Just's matcher)

    /// The interaction state the selector calls below match against. Ids of other trees are ignored.
    public func setInteraction(_ state: JustLiveInteraction) {
        withLock {
            guard state != interaction else { return }
            if state.definedCustomElements != interaction.definedCustomElements {
                definedAtoms = Set(state.definedCustomElements.map { arena.atom(Self.asciiLowercased($0)) })
            }
            targetAtom = state.targetFragment.map { $0.isEmpty ? 0 : arena.atom($0) } ?? 0
            interaction = state
            matcher.invalidateCaches()
        }
    }

    /// Resolves the stored interaction ids (a dead id matches nothing) into the matcher before a selector call.
    private func applyInteraction() {
        let m = matcher
        var s = m.interaction
        let hovered = ref(interaction.hovered)?.p, active = ref(interaction.active)?.p, focused = ref(interaction.focused)?.p
        let target = targetAtom
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let wantsDefined = !definedAtoms.isEmpty
        let definedSet = s.isDefinedCustom != nil
        let wantsForms = formFacts != nil
        let formsSet = s.formState != nil
        guard s.hovered != hovered || s.active != active || s.focused != focused || s.focusVisible != interaction.focusVisible
                || s.targetFragment != target || s.hookContext != ctx || wantsDefined != definedSet
                || wantsForms != formsSet else { return }
        s.hovered = hovered; s.active = active; s.focused = focused; s.focusVisible = interaction.focusVisible
        s.targetFragment = target
        s.hookContext = ctx
        s.isDefinedCustom = wantsDefined ? { context, atom in
            // Runs inside a selector call, under the tree's lock.
            guard let context else { return false }
            return Unmanaged<JustLiveTree>.fromOpaque(context).takeUnretainedValue().definedAtoms.contains(atom)
        } : nil
        s.formState = wantsForms ? { context, node, query in
            // Runs inside a selector call, under the tree's lock.
            guard let context else { return -1 }
            let tree = Unmanaged<JustLiveTree>.fromOpaque(context).takeUnretainedValue()
            guard let facts = tree.formFacts else { return -1 }
            let r = JustNodeRef(node.assumingMemoryBound(to: JustNode.self))
            return facts(JustLiveID(raw: r.id.raw), query)
        } : nil
        m.interaction = s
    }

    /// FORM-FACTS: runs `body` (selector calls on this tree) with the form pseudo-classes (`:checked`,
    /// `:placeholder-shown`, `:indeterminate`) answered by `facts` (1 / 0, or -1 for the content attribute), as WebKit
    /// matches them against a control's checkedness, selectedness and value rather than its attributes. The page's
    /// DOM calls pass its forms state (DOM/Impl/CoreHost.swift). `JUST_LIVETREE_FORM_FACTS_LEGACY=1`: not installed.
    public func withFormFacts<T>(_ facts: @escaping (JustLiveID, UInt32) -> Int32, _ body: () throws -> T) rethrows -> T {
        try withLock {
            let previous = formFacts
            formFacts = facts
            // The state is not in the arena: a memo kept from an earlier call may hold an answer from older state.
            matcher.invalidateCaches()
            defer { formFacts = previous }
            return try body()
        }
    }

    static let formFactsLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_LIVETREE_FORM_FACTS_LEGACY"] == "1"
        if on { print("[JustLiveTree] form pseudo-classes read content attributes (JUST_LIVETREE_FORM_FACTS_LEGACY=1)") }
        return on
    }()
    static let formFactsDebug = ProcessInfo.processInfo.environment["JUST_LIVETREE_FORM_FACTS_DEBUG"] == "1"

    /// `querySelector`: the first descendant element of `root` matching (tree order). nil when none or the selector
    /// does not parse.
    public func querySelector(_ root: JustLiveID, _ selector: String) -> JustLiveID? {
        withLock {
            guard let r = ref(root) else { return nil }
            applyInteraction()
            let p = matcher.compile(selector)
            guard p.isValid else { return nil }
            return lid(matcher.querySelector(p, r))
        }
    }

    /// `querySelectorAll`: descendant elements of `root` matching, in tree order ([] when the selector does not parse).
    public func querySelectorAll(_ root: JustLiveID, _ selector: String) -> [JustLiveID] {
        withLock {
            guard let r = ref(root) else { return [] }
            applyInteraction()
            let p = matcher.compile(selector)
            guard p.isValid else { return [] }
            var out = JustNodeList()
            defer { out.free() }
            matcher.querySelectorAll(p, r, into: &out)
            var ids: [JustLiveID] = []
            ids.reserveCapacity(out.count)
            for i in 0..<out.count { ids.append(lid(JustNodeRef(out[i]))) }
            return ids
        }
    }

    /// `Element.matches`: nil when the selector does not parse; false for a non-element or dead node. `:scope` is
    /// `scope` when given, else the element.
    public func matches(_ id: JustLiveID, _ selector: String, scope: JustLiveID? = nil) -> Bool? {
        withLock {
            applyInteraction()
            let p = matcher.compile(selector)
            guard p.isValid else { return nil }
            guard let n = ref(id) else { return false }
            return matcher.matches(p, n, scope: scope.flatMap { ref($0) })
        }
    }

    /// `Element.closest`: the nearest inclusive ancestor element matching (stops at a shadow root).
    public func closest(_ id: JustLiveID, _ selector: String) -> JustLiveID? {
        withLock {
            guard let n = ref(id) else { return nil }
            applyInteraction()
            let p = matcher.compile(selector)
            guard p.isValid else { return nil }
            return lid(matcher.closest(p, from: n))
        }
    }

    /// True when the selector list parses.
    public func isValidSelector(_ selector: String) -> Bool { withLock { matcher.compile(selector).isValid } }
}

// MARK: - Streaming parser hook (API/LiveTreeWrite.swift)

nonisolated extension JustLiveTree {
    /// `JustLiveDocumentWriter`'s access to the arena; call only with the lock held (`withLock`).
    var streamArena: JustArena { arena }
    /// The arena node behind `id` (lock held).
    func streamNode(_ id: JustLiveID) -> JustNodeRef? { ref(id) }
    /// After the streaming parser changed `document`'s subtree (lock held): bumps the versions and reports one
    /// `.childList` mutation on the document.
    func streamDidWrite(_ document: JustLiveID, mayDeclareShadowRoots: Bool) {
        if mayDeclareShadowRoots { justLiveAnyShadowRoots.store(true, ordering: .releasing) }
        wrote()
        notify(.childList, document)
    }
}
