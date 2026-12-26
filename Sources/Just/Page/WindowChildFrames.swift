// Page/WindowChildFrames.swift: a window's child navigables (HTML 7.2.4 "the WindowProxy's indexed properties"):
// `window.length`, `window[i]` / `frames[i]`, and the same two members on a cross-origin window view.
//
// The document-tree child navigables of a window are the `<iframe>` / `<frame>` elements of its document in tree order
// (each connected one has a content navigable). `window[i]` is the i-th one's window as the current realm may hold it:
// the global for a window of the same origin, else the current realm's cross-origin view of it (one view per frame
// element, so `frames[0] === iframe.contentWindow === event.source` holds). The index getter lives on the
// WindowProperties object (Page/WindowNamedProperties.swift), the first exotic on the global's prototype chain, so the
// global's own properties still win. `JUST_WINDOW_INDEXED_FRAMES_LEGACY=1`: `length` is 0, `window[i]` is undefined and
// a cross-origin view refuses indices (before 2026-12-26); `JUST_WINDOW_INDEXED_FRAMES_DEBUG=1` prints each rebuild.

import Foundation

nonisolated let justWindowIndexedFramesLegacy = ProcessInfo.processInfo.environment["JUST_WINDOW_INDEXED_FRAMES_LEGACY"] == "1"
nonisolated let justWindowIndexedFramesDebug = ProcessInfo.processInfo.environment["JUST_WINDOW_INDEXED_FRAMES_DEBUG"] == "1"

/// The child navigable containers of `realm`'s document, in tree order. Not cached: a host's parser can insert nodes
/// without a DOM version change, so the host's selector query answers (one locked arena query on a live tree), else
/// one walk.
nonisolated func justWindowChildFrameElements(_ h: JustHeapPtr, _ realm: JustRealmPtr) -> [JustHostNode] {
    guard !justWindowIndexedFramesLegacy, let page = justHostStateIfAny(realm)?.page, let document = page.document else { return [] }
    var out: [JustHostNode] = []
    if case .nodes(let found) = document.justQuerySelectorAll("iframe, frame", firstOnly: false) {
        out = found.filter { justDOMIsHTML($0) }
    } else {
        justDOMForEachDescendant(document) { n in
            guard n.justKind == .element, justDOMIsHTML(n) else { return }
            let tag = n.justLocalName
            if tag == "iframe" || tag == "frame" { out.append(n) }
        }
    }
    if justWindowIndexedFramesDebug { print("[JustWindowFrames] \(out.count) child frame(s)") }
    return out
}

/// The window of frame `element` (in `embedder`'s document) as the current realm may hold it (owned); null when the
/// frame has no window script can reach.
nonisolated func justWindowOfFrame(_ h: JustHeapPtr, _ element: JustHostNode, embedder: JustRealmPtr) -> JustValue {
    let viewer = h.pointee.realm
    guard let host = justHostStateIfAny(embedder)?.page?.frameHost else { return .null }
    if let context = host.sameOriginContext(for: element) ?? host.crossOriginContext(for: element),
       context.h == h, !context.runtime.isTornDown {
        return justWindowReference(h, viewer: viewer, target: context.realm)
    }
    guard host.isCrossOriginFrame(element) else { return .null }
    let top = justHostWindow(embedder).frameEmbedding?.top ?? embedder.pointee.index
    return justCrossOriginWindowView(h, element: element, top: top)
}

/// `window[i]` of `realm`'s window (owned); uninitialized: no such child.
nonisolated func justWindowIndexedFrame(_ h: JustHeapPtr, _ realm: JustRealmPtr, _ i: UInt32) -> JustValue {
    let frames = justWindowChildFrameElements(h, realm)
    guard Int(i) < frames.count else { return .uninitialized }
    return justWindowOfFrame(h, frames[Int(i)], embedder: realm)
}

nonisolated func justImpl_Window_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    guard let realm = h.pointee.realms[Int(p0.pointee.realm)] else { return 0 }
    return UInt32(justWindowChildFrameElements(h, realm).count)
}

/// WindowProperties' indexed getter: the realm that owns the object is the window's.
nonisolated let justWindowIndexedGet: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> UInt64 = { hp, op, i in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    guard let realm = h.pointee.realms[Int(o.pointee.realm)] else { return JustValue.uninitialized.bits }
    return justWindowIndexedFrame(h, realm, i).bits
}

nonisolated let justWindowIndexedLength: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> UInt32 = { hp, op in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    guard let realm = h.pointee.realms[Int(o.pointee.realm)] else { return 0 }
    return UInt32(justWindowChildFrameElements(h, realm).count)
}
