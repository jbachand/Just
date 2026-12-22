// ImportMap.swift — BRG-17: import maps (HTML 8.1.5.3 "parse an import map string", "merge existing and new import
// maps", 8.1.5.5 "resolve a module specifier" with its resolved module set). Pure Swift over Net/WHATWGURL.swift, no
// engine values: the realm's loader (Host/ModuleLoader.swift) owns one `JustImportMap` per global.
//
// Ported from the host app's import-map code (a page's runtime `<script type="importmap">` of blob: shims)
// with its error texts; what it skipped is done here: the resolved module set rule of the merge (a new rule that
// would change an already resolved specifier is dropped with a warning), integrity, URL parsing by the WHATWG parser
// (Foundation's URL resolves `./a` against `blob:` / `data:` differently). Keys / prefixes are matched in descending
// code-unit order (the spec's "sorted").

import Foundation

/// A parsed import map (HTML "import map" struct): specifier maps hold nil for a blocked ("null") entry.
nonisolated struct JustImportMap {
    typealias SpecifierMap = [String: WHATWGURL?]
    var imports: SpecifierMap = [:]
    var scopes: [String: SpecifierMap] = [:]
    var integrity: [String: String] = [:]
    var isEmpty: Bool { imports.isEmpty && scopes.isEmpty && integrity.isEmpty }

    /// One entry of the global's resolved module set.
    struct Resolved {
        var serializedBaseURL: String
        var specifier: String
        var asURLIsNullOrSpecial: Bool
    }

    /// What a parse / resolution failure throws (HTML: an exception of `type` with `message`).
    struct Failure: Error, Equatable {
        enum Kind { case syntaxError, typeError }
        var kind: Kind
        var message: String
    }

    // MARK: parse

    /// "parse an import map string": the map, or the error to rethrow. `warn` gets the spec's console warnings.
    static func parse(_ text: String, baseURL: WHATWGURL, warn: (String) -> Void = { _ in }) -> Result<JustImportMap, Failure> {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return .failure(Failure(kind: .syntaxError, message: "import map is not valid JSON"))
        }
        guard let object = json as? [String: Any] else {
            return .failure(Failure(kind: .typeError, message: "import map JSON must be an object"))
        }
        var map = JustImportMap()
        if let imports = object["imports"] {
            guard let o = imports as? [String: Any] else {
                return .failure(Failure(kind: .typeError, message: "import map \"imports\" must be an object"))
            }
            map.imports = sortAndNormalize(o, baseURL: baseURL, warn: warn)
        }
        if let scopes = object["scopes"] {
            guard let o = scopes as? [String: Any] else {
                return .failure(Failure(kind: .typeError, message: "import map \"scopes\" must be an object"))
            }
            for prefix in o.keys.sorted(by: codeUnitsDescending) {
                guard let scopeImports = o[prefix] as? [String: Any] else {
                    return .failure(Failure(kind: .typeError, message: "import map scope \"\(prefix)\" must be an object"))
                }
                guard let prefixURL = WHATWGURL.parse(prefix, base: baseURL) else {
                    warn("import map scope prefix \"\(prefix)\" is not a valid URL"); continue
                }
                map.scopes[prefixURL.href] = sortAndNormalize(scopeImports, baseURL: baseURL, warn: warn)
            }
        }
        if let integrity = object["integrity"] {
            guard let o = integrity as? [String: Any] else {
                return .failure(Failure(kind: .typeError, message: "import map \"integrity\" must be an object"))
            }
            for (key, value) in o {
                guard let url = resolveURLLike(key, baseURL: baseURL) else {
                    warn("import map integrity key \"\(key)\" is not a valid URL"); continue
                }
                guard let s = value as? String else {
                    warn("import map integrity value for \"\(key)\" must be a string"); continue
                }
                map.integrity[url.href] = s
            }
        }
        for key in object.keys where key != "imports" && key != "scopes" && key != "integrity" {
            warn("import map has an unknown top-level key \"\(key)\"")
        }
        return .success(map)
    }

    /// "sort and normalize a module specifier map" (the sort is applied when matching).
    static func sortAndNormalize(_ object: [String: Any], baseURL: WHATWGURL, warn: (String) -> Void) -> SpecifierMap {
        var out: SpecifierMap = [:]
        for key in object.keys.sorted(by: codeUnitsDescending) {
            guard !key.isEmpty else { warn("import map specifier keys may not be empty"); continue }
            let normalizedKey = resolveURLLike(key, baseURL: baseURL)?.href ?? key
            guard let address = object[key] as? String else {
                warn("import map address for \"\(key)\" must be a string"); out[normalizedKey] = .some(nil); continue
            }
            guard let addressURL = resolveURLLike(address, baseURL: baseURL) else {
                warn("import map address \"\(address)\" for \"\(key)\" is not a valid URL"); out[normalizedKey] = .some(nil); continue
            }
            if key.hasSuffix("/"), !addressURL.href.hasSuffix("/") {
                warn("import map address \"\(address)\" for \"\(key)\" must end with \"/\""); out[normalizedKey] = .some(nil); continue
            }
            out[normalizedKey] = .some(addressURL)
        }
        return out
    }

    // MARK: merge

    /// "merge existing and new import maps": rules already in `self` win; a new rule that would change a specifier
    /// in `resolved` is dropped (each drop is warned).
    mutating func merge(_ new: JustImportMap, resolved: [Resolved], warn: (String) -> Void = { _ in }) {
        for (prefix, scopeImports0) in new.scopes {
            var scopeImports = scopeImports0
            for r in resolved where prefix == r.serializedBaseURL || (prefix.hasSuffix("/") && r.serializedBaseURL.hasPrefix(prefix)) {
                for key in Array(scopeImports.keys) {
                    if key == r.specifier || (key.hasSuffix("/") && r.specifier.hasPrefix(key) && r.asURLIsNullOrSpecial) {
                        warn("import map rule for \"\(key)\" in scope \"\(prefix)\" was ignored: \"\(r.specifier)\" is already resolved")
                        scopeImports[key] = nil
                    }
                }
            }
            if let old = scopes[prefix] { scopes[prefix] = Self.mergeSpecifierMaps(scopeImports, old, warn) }
            else { scopes[prefix] = scopeImports }
        }
        for (url, value) in new.integrity {
            if integrity[url] != nil { warn("import map integrity for \"\(url)\" is already defined"); continue }
            integrity[url] = value
        }
        var newImports = new.imports
        for r in resolved {
            for key in Array(newImports.keys) where key.hasPrefix(r.specifier) {
                warn("import map rule for \"\(key)\" was ignored: \"\(r.specifier)\" is already resolved")
                newImports[key] = nil
            }
        }
        imports = Self.mergeSpecifierMaps(newImports, imports, warn)
    }

    static func mergeSpecifierMaps(_ new: SpecifierMap, _ old: SpecifierMap, _ warn: (String) -> Void) -> SpecifierMap {
        var merged = old
        for (key, value) in new {
            if old[key] != nil { warn("import map rule for \"\(key)\" is already defined"); continue }
            merged[key] = value
        }
        return merged
    }

    // MARK: resolve

    /// "resolve a module specifier" against `baseURL` (the referring script's base URL, or the document's): the URL,
    /// or the TypeError to throw. `resolved` (the resolved module set) is appended to on success.
    func resolve(_ specifier: String, baseURL: WHATWGURL, resolved: inout [Resolved]) -> Result<WHATWGURL, Failure> {
        let serializedBase = baseURL.href
        let asURL = Self.resolveURLLike(specifier, baseURL: baseURL)
        let normalized = asURL?.href ?? specifier
        var result: WHATWGURL?
        do {
            for prefix in scopes.keys.sorted(by: Self.codeUnitsDescending)
            where prefix == serializedBase || (prefix.hasSuffix("/") && serializedBase.hasPrefix(prefix)) {
                if let r = try Self.importsMatch(normalized, asURL: asURL, map: scopes[prefix] ?? [:], specifier: specifier) {
                    result = r; break
                }
            }
            if result == nil { result = try Self.importsMatch(normalized, asURL: asURL, map: imports, specifier: specifier) }
        } catch let f as Failure {
            return .failure(f)
        } catch { return .failure(Self.notResolved(specifier)) }
        if result == nil { result = asURL }
        guard let url = result else { return .failure(Self.notResolved(specifier)) }
        let special = asURL.map { WHATWGURL.isSpecialScheme($0.scheme) } ?? true
        if !resolved.contains(where: { $0.serializedBaseURL == serializedBase && $0.specifier == normalized }) {
            resolved.append(Resolved(serializedBaseURL: serializedBase, specifier: normalized, asURLIsNullOrSpecial: special))
        }
        return .success(url)
    }

    /// "resolve a module integrity metadata": the integrity string for `url` ("" = none).
    func integrity(for url: WHATWGURL) -> String { integrity[url.href] ?? "" }

    /// The TypeError of a specifier that does not resolve (JeffJS / the app quote WebKit's text).
    static func notResolved(_ specifier: String) -> Failure {
        Failure(kind: .typeError, message: "Module name, '\(specifier)' does not resolve to a valid URL.")
    }

    /// "resolve an imports match".
    static func importsMatch(_ normalized: String, asURL: WHATWGURL?, map: SpecifierMap, specifier: String) throws -> WHATWGURL? {
        for key in map.keys.sorted(by: codeUnitsDescending) {
            let value = map[key] ?? nil
            if key == normalized {
                guard let value else { throw notResolved(specifier) }
                return value
            }
            if key.hasSuffix("/"), normalized.hasPrefix(key), asURL.map({ WHATWGURL.isSpecialScheme($0.scheme) }) ?? true {
                guard let value else { throw notResolved(specifier) }
                let after = String(normalized.utf16.dropFirst(key.utf16.count)) ?? ""
                guard let url = WHATWGURL.parse(after, base: value), url.href.hasPrefix(value.href) else {
                    throw notResolved(specifier)
                }
                return url
            }
        }
        return nil
    }

    /// "resolve a URL-like module specifier": `/`, `./`, `../` are relative to `baseURL`; anything else must parse
    /// as an absolute URL.
    static func resolveURLLike(_ specifier: String, baseURL: WHATWGURL) -> WHATWGURL? {
        if specifier.hasPrefix("/") || specifier.hasPrefix("./") || specifier.hasPrefix("../") {
            return WHATWGURL.parse(specifier, base: baseURL)
        }
        return WHATWGURL.parse(specifier, base: nil as WHATWGURL?)
    }

    /// Descending code-unit order (the spec's "code unit less than", reversed).
    static func codeUnitsDescending(_ a: String, _ b: String) -> Bool {
        a.utf16.lexicographicallyPrecedes(b.utf16) == false && a != b
    }
}
