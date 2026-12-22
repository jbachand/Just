// HostSelectors.swift — the selector engine for embedders whose tree is not the engine's arena.
//
// Just's matcher (DOM/SelectorMatcher.swift, DOM/Query.swift) reads arena nodes. An embedder with its own
// `JustHostNode` tree and no selector engine (the headless document of the JustSDK package) asks here from its
// `justQuerySelectorAll` / `justMatches`: the tree that holds the node is mirrored into a scratch arena, the real
// matcher runs on the mirror, and the answer is mapped back. The cost is one copy of the tree per call, which suits
// small documents; a host with a large tree should bring its own engine.

import Foundation

nonisolated public enum JustHostSelectors {

    /// `root.querySelectorAll(selectors)` (`querySelector` with `firstOnly`): descendants of `root` in tree order.
    public static func query(_ selectors: String, root: JustHostNode, firstOnly: Bool) -> JustHostQuery {
        var mirror = Mirror(holding: root)
        defer { mirror.destroy() }
        let program = mirror.matcher.compile(selectors)
        guard program.isValid else { return .invalid }
        guard let scope = mirror.arenaNode(for: root) else { return .nodes([]) }
        if firstOnly {
            guard let hit = mirror.matcher.querySelector(program, scope), let node = mirror.hostNode(for: hit) else { return .nodes([]) }
            return .nodes([node])
        }
        var out = JustNodeList()
        defer { out.free() }
        mirror.matcher.querySelectorAll(program, scope, into: &out)
        return .nodes(out.refs.compactMap { mirror.hostNode(for: $0) })
    }

    /// `element.matches(selectors)`. nil when the selector does not parse.
    public static func matches(_ selectors: String, element: JustHostNode) -> Bool? {
        var mirror = Mirror(holding: element)
        defer { mirror.destroy() }
        let program = mirror.matcher.compile(selectors)
        guard program.isValid else { return nil }
        guard let node = mirror.arenaNode(for: element) else { return false }
        return mirror.matcher.matches(program, node)
    }

    /// The arena copy of the tree that holds one host node, with the two-way node map.
    private struct Mirror {
        let arena: JustArena
        let matcher: JustSelectorMatcher
        private var toArena: [ObjectIdentifier: JustNodeRef] = [:]
        private var toHost: [UInt: JustHostNode] = [:]

        init(holding node: JustHostNode) {
            arena = JustArena.create(sink: JustSimpleAtomSink())
            matcher = JustSelectorMatcher(arena: arena)
            let mutator = JustMutator(arena: arena)
            var top = node
            while let parent = top.justParent { top = parent }
            let document: JustNodeRef? = top.justKind == .document ? nil : arena.createDocument()
            func make(_ n: JustHostNode) -> JustNodeRef {
                let made: JustNodeRef
                switch n.justKind {
                case .element:
                    let ns: UInt8
                    switch n.justNamespaceURI {
                    case JustNS.htmlURI: ns = JustNS.html
                    case JustNS.svgURI: ns = JustNS.svg
                    case JustNS.mathmlURI: ns = JustNS.mathml
                    default: ns = JustNS.other
                    }
                    let name = n.justLocalName
                    made = arena.createElement(tag: arena.atom(name), ns: ns,
                                               mixedCase: name != name.lowercased(), ownerDocument: document)
                    for attribute in n.justAttributes {
                        mutator.setAttribute(made, name: attribute.name, value: attribute.value)
                    }
                case .document: made = arena.createDocument()
                case .text, .cdataSection: made = arena.createText(n.justData, ownerDocument: document)
                case .comment, .processingInstruction, .documentType, .attribute:
                    made = arena.createComment(n.justData, ownerDocument: document)
                default: made = n.justShadowHost != nil ? arena.createShadowRoot(ownerDocument: document)
                                                        : arena.createFragment(ownerDocument: document)
                }
                toArena[ObjectIdentifier(n)] = made
                toHost[UInt(bitPattern: made.p)] = n
                return made
            }
            // Iterative: document depth never becomes native stack depth.
            var stack: [(JustHostNode, JustNodeRef)] = [(top, make(top))]
            while let (source, target) = stack.popLast() {
                var child = source.justFirstChild
                while let c = child {
                    let made = make(c)
                    _ = arena.appendChild(target, made)
                    if c.justFirstChild != nil { stack.append((c, made)) }
                    child = c.justNextSibling
                }
            }
        }

        func arenaNode(for node: JustHostNode) -> JustNodeRef? { toArena[ObjectIdentifier(node)] }
        func hostNode(for node: JustNodeRef) -> JustHostNode? { toHost[UInt(bitPattern: node.p)] }
        mutating func destroy() { toArena.removeAll(); toHost.removeAll(); arena.destroy() }
    }
}
