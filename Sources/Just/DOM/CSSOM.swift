// Pseudo-element normalization for Window.getComputedStyle.

/// Pseudo-elements the host may be asked about.
nonisolated let justCSSOMPseudoElements: Set<String> = [
    "::before", "::after", "::marker", "::first-line", "::first-letter", "::placeholder", "::selection", "::backdrop",
    "::file-selector-button", "::cue", "::grammar-error", "::spelling-error", "::highlight", "::view-transition",
]

/// getComputedStyle's pseudoElt normalized: `.some(nil)` = the element, `.some("::x")` = that pseudo-element,
/// nil = not a valid pseudo-element (an empty declaration).
nonisolated func justCSSOMPseudoElement(_ s: String?) -> String?? {
    guard let s, s.hasPrefix(":") else { return .some(nil) }
    let l = s.lowercased()
    if ["before", "after", "first-line", "first-letter"].contains(String(l.dropFirst())) { return .some(":" + l) }
    if justCSSOMPseudoElements.contains(l) { return .some(l) }
    return nil
}
