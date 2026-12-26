// Node.swift (DOM-00)
// The plain-memory node record and its side records. See Arena.swift for the
// full API contract (header comment); this file is layout only.
//
//   JustNode      96 bytes, fixed layout, trivially copyable (no Swift refs).
//   JustNodeExt   on-demand record for the rare state (shadow root, template
//                 contents, id map, opaque host slots for DOM-0x packages).
//   JustAttrs     malloc'd attribute array (insertion order) + id/class caches.
//   JustNodeID    UInt64 handle: generation << 32 | arena index (D85).

import Foundation

typealias JustNodePtr = UnsafeMutablePointer<JustNode>

/// Node kinds. Values are the DOM nodeType numbers where one exists, so the
/// IDL boundary is the identity; `shadowRoot` is internal (IDL nodeType 11).
nonisolated enum JustNodeType {
    static let free: UInt8 = 0            // slot is unused
    static let element: UInt8 = 1
    static let text: UInt8 = 3
    static let processingInstruction: UInt8 = 7
    static let comment: UInt8 = 8
    static let document: UInt8 = 9
    static let doctype: UInt8 = 10
    static let fragment: UInt8 = 11
    static let shadowRoot: UInt8 = 12

    /// The DOM `nodeType` number (shadow roots report 11).
    @inline(__always) static func domNodeType(_ t: UInt8) -> Int { t == shadowRoot ? 11 : Int(t) }
}

/// Element namespaces: HTML, SVG and MathML are one byte on the node; any
/// other namespace keeps its atom in the ext (`JustNodeExt.nsAtom`).
nonisolated enum JustNS {
    static let html: UInt8 = 0
    static let svg: UInt8 = 1
    static let mathml: UInt8 = 2
    static let other: UInt8 = 3
    static let htmlURI = "http://www.w3.org/1999/xhtml"
    static let svgURI = "http://www.w3.org/2000/svg"
    static let mathmlURI = "http://www.w3.org/1998/Math/MathML"
}

/// `JustNode.flags` bits. Bits maintained by the arena are marked (A); the
/// rest are set and cleared by the owning package through `JustNodeRef`.
nonisolated enum JustNodeFlag {
    static let connected: UInt16 = 1 << 0         // (A) root is a Document (shadow-including, via setShadowRoot)
    static let hasID: UInt16 = 1 << 1             // (A) element has a non-empty `id`
    static let hasClass: UInt16 = 1 << 2          // (A) element has a non-empty `class`
    static let hasLang: UInt16 = 1 << 3           // (A) element has `lang` or `xml:lang`
    static let hasShadow: UInt16 = 1 << 4         // (A) ext.shadowRoot set
    static let tagHasUpper: UInt16 = 1 << 5       // (A) tag atom preserves case (foreign content); see lowercasedTag
    static let inIDScope: UInt16 = 1 << 6         // (A) every node whose tree root is a Document/ShadowRoot (ids of hasID elements are in that root's map)
    static let wrapperStrong: UInt16 = 1 << 7     // node owns a +1 on its wrapper (D84 promotion); set by the wrapper layer
    static let scriptAlreadyStarted: UInt16 = 1 << 8
    static let scriptNonBlocking: UInt16 = 1 << 9 // initially set on <script> by the parser's factory
    static let inertTemplate: UInt16 = 1 << 10
    static let dirtyValue: UInt16 = 1 << 11       // textarea/input dirty value flag
    static let dirtyChecked: UInt16 = 1 << 12
    static let hasAttrs: UInt16 = 1 << 13         // (A) attrs record allocated and non-empty
    static let userFlagA: UInt16 = 1 << 14        // JustLiveTree: node has a synthetic parent entry (API/LiveTree.swift)
    static let userFlagB: UInt16 = 1 << 15        // JustLiveTree: node has a synthetic child list entry
}

/// Handle that survives arena slot reuse. 0 is "no node".
nonisolated struct JustNodeID: Hashable {
    var raw: UInt64
    @inline(__always) init(raw: UInt64) { self.raw = raw }
    @inline(__always) init(index: UInt32, generation: UInt32) { raw = UInt64(generation) << 32 | UInt64(index) }
    @inline(__always) var index: UInt32 { UInt32(truncatingIfNeeded: raw) }
    @inline(__always) var generation: UInt32 { UInt32(truncatingIfNeeded: raw >> 32) }
    static let none = JustNodeID(raw: 0)
    @inline(__always) var isNone: Bool { raw == 0 }
}

/// The node record. 96 bytes. Links are raw pointers: `parent` is non-owning;
/// the tree edge (parent -> child) owns +1 on the child.
nonisolated struct JustNode {
    var rc: UInt32                    // creator/host refs + 1 per tree edge + 1 per owned ext slot
    var type: UInt8
    var ns: UInt8
    var flags: UInt16
    var index: UInt32                 // arena index (stable while allocated)
    var gen: UInt32                   // bumped on free: stale JustNodeIDs fail to resolve
    var parent: JustNodePtr?
    var firstChild: JustNodePtr?
    var lastChild: JustNodePtr?
    var prev: JustNodePtr?
    var next: JustNodePtr?            // (also the free-list / destroy-queue link while rc == 0)
    var tag: UInt32                   // local-name atom (elements)
    var ownerDoc: UInt32              // arena index of the node document (0 = none), see ownerDocGen
    /// element/doctype: `UnsafeMutablePointer<JustAttrs>?`; text/comment/PI: a `JustDOMStr` handle (h pointer).
    var payload: UnsafeMutableRawPointer?
    /// Weak back pointer to the JS wrapper (a JustObject*). The wrapper layer owns the protocol
    /// (cleared from its finalizer; `wrapperStrong` marks promotion). The arena never dereferences it.
    var wrapper: UnsafeMutableRawPointer?
    var ext: UnsafeMutablePointer<JustNodeExt>?
    var childCount: UInt32
    var ifaceID: UInt16               // generated WebIDL interface index (set by the creator; 0 = unset)
    var ownerDocGen: UInt16           // low 16 bits of the owner document's generation (staleness guard)
}

/// The rare state; allocated on first use (`JustNodeRef.ensureExt`). Pointers that say "owned" hold a
/// node refcount released when the node is freed; "host" slots are opaque to the arena and are the owning
/// package's to free from `willFree` (Arena.swift).
nonisolated struct JustNodeExt {
    var shadowRoot: JustNodePtr?          // owned (+1), set by setShadowRoot
    var shadowHost: JustNodePtr?          // on a shadow root: unowned host
    var templateContent: JustNodePtr?     // owned (+1), set by setTemplateContent
    var idMap: UnsafeMutablePointer<JustIDMap>?   // documents and shadow roots: id -> element (arena-owned)
    var nsAtom: UInt32 = 0                // namespace atom when ns == JustNS.other
    var langID: UInt32 = 0                // interned :lang() cache id (DOM-04)
    var quirks: UInt8 = 0                 // document: 0 no-quirks, 1 quirks, 2 limited-quirks
    var shadowFlags: UInt8 = 0            // shadow root: mode/delegatesFocus/slotAssignment bits (DOM-05)
    var pending: UInt16 = 0               // pendingDetailsToggle etc.
    var scrollX: Float = 0
    var scrollY: Float = 0
    // Host slots (opaque to the arena).
    var classList: UnsafeMutableRawPointer?
    var relList: UnsafeMutableRawPointer?
    var styleObject: UnsafeMutableRawPointer?
    var dataset: UnsafeMutableRawPointer?
    var inlineStyle: UnsafeMutableRawPointer?
    var listeners: UnsafeMutableRawPointer?        // dom_b EventTarget table
    var mutationRegs: UnsafeMutableRawPointer?     // MutationObserver registrations (DOM-06)
    var formState: UnsafeMutableRawPointer?        // value/checkedness/selectedness (D86)
    var extraWrappers: UnsafeMutableRawPointer?    // rare extra-realm wrappers (D93)
    var shadowData: UnsafeMutableRawPointer?       // DOM-05 slot assignment record
}

/// Attribute list header; `count` entries of `JustDOMAttr` follow in the same allocation.
nonisolated struct JustAttrs {
    var count: UInt32
    var cap: UInt32
    var idAtom: UInt32                // 0 when no/empty id
    var classCount: UInt32            // valid iff classAtoms != nil
    var classAtoms: UnsafeMutablePointer<UInt32>?   // lazily built, de-duplicated, in order; nil = stale
}

nonisolated struct JustDOMAttr {
    var name: UInt32                  // atom (HTML elements: lowercased by the caller; foreign: exact)
    var flags: UInt32                 // attribute namespace/prefix id (DOM-02/03), 0 = none
    var value: UnsafeMutablePointer<JustDOMStrHeader>   // JustDOMStr.h, owned (+1)
}

/// Per-root id map (open addressing, duplicates allowed, tombstones). Keys are id atoms.
nonisolated struct JustIDMap {
    var slots: UnsafeMutablePointer<JustIDSlot>
    var cap: UInt32                   // power of two
    var used: UInt32                  // live + tombstones
    var live: UInt32
}

nonisolated struct JustIDSlot {
    var atom: UInt32                  // 0 empty, 0xFFFF_FFFF tombstone
    var pad: UInt32
    var node: JustNodePtr?
}
