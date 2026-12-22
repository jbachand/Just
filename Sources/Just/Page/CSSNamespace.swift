// CSSOM's "serialize an identifier" works on the input code units, preserving lone surrogates.
nonisolated func justImpl_CSS_static_escape(_ h: JustHeapPtr, _ ident: JustValue) -> JustValue {
    let input = justStringUnits(h, ident)
    guard input.count > 0 else { return justEmptyString(h) }
    var escaped: [UInt16] = []
    for i in 0..<input.count {
        let c = input[i]
        let digit = (48...57).contains(c)
        if c == 0 {
            escaped.append(0xFFFD)
        } else if c < 32 || c == 127 || (digit && (i == 0 || (i == 1 && input[0] == 45))) {
            escaped.append(92)
            escaped.append(contentsOf: String(c, radix: 16).utf16)
            escaped.append(32)
        } else {
            let plain = c >= 128 || digit || (65...90).contains(c) || (97...122).contains(c) ||
                c == 95 || (c == 45 && input.count != 1)
            if !plain { escaped.append(92) }
            escaped.append(c)
        }
    }
    return escaped.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress!, $0.count) }
}

nonisolated func justImpl_CSS_static_supports_0(_ h: JustHeapPtr, _ condition: JustValue) -> Bool {
    justHostWindow(h.pointee.realm).cssSupports?(justWindowString(h, condition), nil) ?? false
}

nonisolated func justImpl_CSS_static_supports_1(_ h: JustHeapPtr, _ property: JustValue, _ value: JustValue) -> Bool {
    justHostWindow(h.pointee.realm).cssSupports?(justWindowString(h, property), justWindowString(h, value)) ?? false
}
