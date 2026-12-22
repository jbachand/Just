// The bytecode keeps only cooked/raw string atoms. Each realm owns the frozen arrays it has used.
nonisolated struct JustTemplateElement {
    let cooked: JustAtom                  // JA.null for a malformed escape in a tagged template
    let raw: JustAtom
}

nonisolated struct JustTemplateSite {
    let elements: UnsafePointer<JustTemplateElement>
    let count: Int
}

nonisolated private final class JustTemplateCache {
    var values: [UnsafePointer<JustTemplateSite>: UInt64] = [:]
}

nonisolated private func justTemplateArray(_ h: JustHeapPtr, _ atoms: [JustAtom]) -> JustValue {
    let values = atoms.map { $0 == JA.null ? JustValue.undefined : justAtomToValue(h, $0) }
    return values.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}

nonisolated func justTemplateObject(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>, _ index: Int) -> JustValue {
    let realm = h.pointee.realm
    let cache: JustTemplateCache
    if let rawCache = realm.pointee.templateCache {
        cache = Unmanaged<JustTemplateCache>.fromOpaque(rawCache).takeUnretainedValue()
    } else {
        cache = JustTemplateCache()
        realm.pointee.templateCache = Unmanaged.passRetained(cache).toOpaque()
    }
    let site = UnsafePointer(code.pointee.info.templateSites! + index)
    if let bits = cache.values[site] { return justDupped(JustValue(bits: bits)) }

    let elements = UnsafeBufferPointer(start: site.pointee.elements, count: site.pointee.count)
    let cooked = justTemplateArray(h, elements.map(\.cooked))
    let raw = justTemplateArray(h, elements.map(\.raw))
    _ = justSetIntegrity(h, raw.objPtr, .frozen)
    if justDefineValue(h, cooked.objPtr, JA.raw, raw, flags: JP.throwFlag) < 0 {
        justFree(h, cooked)
        return .exception
    }
    _ = justSetIntegrity(h, cooked.objPtr, .frozen)
    cache.values[site] = cooked.bits
    return justDupped(cooked)
}

nonisolated func justTemplateRealmFree(_ h: JustHeapPtr, _ realm: JustRealmPtr) {
    guard let rawCache = realm.pointee.templateCache else { return }
    realm.pointee.templateCache = nil
    let cache = Unmanaged<JustTemplateCache>.fromOpaque(rawCache).takeRetainedValue()
    for bits in cache.values.values { justFree(h, JustValue(bits: bits)) }
}
