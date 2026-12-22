// Classic scripts share a declarative environment alongside the global object's properties.
// Eval and modules create their own lexical scopes.

nonisolated struct JustScriptBindings {
    struct Lexical {
        var name: JustAtom
        var writable: Bool
    }

    var lexicals: [Lexical] = []
    var functions: [JustAtom] = []
    var vars: [JustAtom] = []

    func install(on code: UnsafeMutablePointer<JustCode>) {
        guard !lexicals.isEmpty || !functions.isEmpty || !vars.isEmpty else { return }
        let p = UnsafeMutablePointer<Self>.allocate(capacity: 1)
        p.initialize(to: self)
        code.pointee.info.scriptBindings = p
    }
}

/// Invalidate exactly the sites that may have bound this atom to an object property before
/// it was shadowed. The ordinary global hit path keeps its existing shape guard.
nonisolated func justInvalidateGlobalBinding(_ h: JustHeapPtr, _ name: JustAtom) {
    for cache in h.pointee.globalBindingCaches.removeValue(forKey: name) ?? [] { cache.pointee.shape = nil }
    h.pointee.shadowableGlobals.insert(name)
}

nonisolated func justWatchGlobalBinding(_ h: JustHeapPtr, _ name: JustAtom, _ cache: UnsafeMutablePointer<JustIC>) -> Bool {
    // A code record can be run in multiple realms. An object-global cache cannot
    // subsequently warm for a name once any realm may have shadowed it.
    guard !h.pointee.shadowableGlobals.contains(name) else { return false }
    // Global-variable ICs don't have polymorphic entries. Record each site's address just once.
    if cache.pointee.polyCount == 0 {
        cache.pointee.polyCount = 1
        h.pointee.globalBindingCaches[name, default: []].append(cache)
    }
    return true
}

@inline(never) nonisolated func justScriptDeclare(_ h: JustHeapPtr, _ bindings: JustScriptBindings) -> Bool {
    let r = h.pointee.realm
    let lex = r.pointee.globalLex, g = r.pointee.global
    let lexShape = lex.pointee.shape
    var newLexicals: Set<JustAtom> = []
    func redeclaration(_ name: JustAtom) -> Bool {
        _ = justThrow(h, .syntaxError, "Can't create duplicate variable: '\(justAtomToSwiftString(h, name))'")
        return false
    }

    for entry in bindings.lexicals {
        let name = entry.name
        guard newLexicals.insert(name).inserted, justShapeFind(lexShape, name) < 0 else { return redeclaration(name) }
        var descriptor = JustPropDesc()
        let found = justGetOwn(h, g, name, &descriptor)
        defer { justFreePropDesc(h, &descriptor) }
        if found < 0 { return false }
        if found > 0 && descriptor.flags & JP.configurable == 0 {
            _ = justThrow(h, .syntaxError,
                          "Can't create duplicate variable that shadows a global property: '\(justAtomToSwiftString(h, name))'")
            return false
        }
    }
    for name in bindings.functions + bindings.vars {
        if newLexicals.contains(name) || justShapeFind(lexShape, name) >= 0 { return redeclaration(name) }
    }
    let extensible = justIsExtensible(h, g) == 1
    for name in bindings.functions {
        var descriptor = JustPropDesc()
        let found = justGetOwn(h, g, name, &descriptor)
        defer { justFreePropDesc(h, &descriptor) }
        if found < 0 { return false }
        let allowed = found == 0 ? extensible :
            descriptor.flags & JP.configurable != 0 ||
            (descriptor.flags & (JP.hasGet | JP.hasSet) == 0 &&
                descriptor.flags & (JP.writable | JP.enumerable) == JP.writable | JP.enumerable)
        if !allowed {
            _ = justThrow(h, .typeError, justJscGlobalFunctionText(justAtomToSwiftString(h, name)))
            return false
        }
    }
    for name in bindings.vars {
        if !extensible && justHasOwn(h, g, name) == 0 {
            _ = justThrow(h, .typeError, justJscGlobalVarText(justAtomToSwiftString(h, name)))
            return false
        }
    }

    for entry in bindings.lexicals {
        justShapeAddOwn(h, lex, entry.name, entry.writable ? UInt8(JP.writable) : 0, .uninitialized)
        justInvalidateGlobalBinding(h, entry.name)
    }
    return true
}

nonisolated func justRealmResetGlobalLexicals(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    let old = r.pointee.globalLex
    guard old.pointee.shape.pointee.count > 0 else { return }
    r.pointee.globalLex = justNewObjectOnShape(h, r.pointee.nullRoot, classID: JustClass.object.rawValue)
    justFree(h, .obj(old))
}
