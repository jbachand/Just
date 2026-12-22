// JSONStringifyFamily.swift — BLT-24: the JSON namespace family (golden: parse, stringify, isRawJSON, rawJSON,
// @@toStringTag) and the rawJSON objects stringify serializes verbatim.
//   * `parse` and `rawJSON` are BLT-23's natives (Builtins/JSONParse.swift); rawJSON calls `justJSONNewRaw` once the
//     text is validated.
//   * `isRawJSON` is real (class check).

import Foundation

/// A frozen null-prototype object `{rawJSON: text}` (enumerable, non-writable, non-configurable) of class `.rawJSON`.
/// `text` consumed. The slot 0 value is what stringify writes.
nonisolated func justJSONNewRaw(_ h: JustHeapPtr, _ text: JustValue) -> JustValue {
    let o = justNewObject(h, proto: nil, class: .rawJSON)
    _ = justDefineValue(h, o, justAtom(h, "rawJSON"), text, flags: JP.enumerable)
    _ = justPreventExtensions(h, o)
    return .obj(o)
}

nonisolated let justJSONIsRawJSON: JustNativeFn = { _, _, argv, argc, _ in
    let v = justArg(argv, argc, 0)
    return JustValue.bool(v.isObj && v.objPtr.pointee.classID == JustClass.rawJSON.rawValue).bits
}

nonisolated let justJSONFamily = JustFamily(
    protoSlot: nil, ctorSlot: .jsonObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil,
    ctor: nil, globalName: .name("JSON"),
    statics: [
        .method(.name("parse"), len: 2, justJSONParse),
        .method(.name("stringify"), len: 3, justJSONStringify),
        .method(.name("isRawJSON"), len: 1, justJSONIsRawJSON),
        .method(.name("rawJSON"), len: 1, justJSONRawJSON),
        .tag("JSON"),
    ],
    protoMembers: [], species: false)
