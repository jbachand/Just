// Geometry Interfaces rectangles over the same CSS pixel values reported by the layout host.
import Foundation

nonisolated private final class JustDOMRectRecord {
    var rect: JustLayoutRect
    init(_ rect: JustLayoutRect) { self.rect = rect }
}

nonisolated func justNewDOMRect(
    _ h: JustHeapPtr, _ rect: JustLayoutRect, mutable: Bool = false, newTarget: JustValue = .undefined
) -> JustValue {
    guard let id = justIDLInterfaceId(h, mutable ? "DOMRect" : "DOMRectReadOnly") else { return .undefined }
    let cls = justIDLWrapperClass(h, id, finalize: justDOMSwiftPayloadFinalize)
    let payload = Unmanaged.passRetained(JustDOMRectRecord(rect) as AnyObject).toOpaque()
    let value = justIDLNewWrapper(h, id, payload: payload, cls: cls, newTarget: newTarget)
    if value.isException { Unmanaged<AnyObject>.fromOpaque(payload).release() }
    return value
}

nonisolated private func justRectRecord(_ o: JustHTMLElementObject) -> JustDOMRectRecord? {
    guard let payload = justHostPayload(o) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(payload).takeUnretainedValue() as? JustDOMRectRecord
}

nonisolated private func justRectOrZero(_ o: JustHTMLElementObject) -> JustLayoutRect {
    justRectRecord(o)?.rect ?? JustLayoutRect(x: 0, y: 0, width: 0, height: 0)
}

nonisolated func justImpl_DOMRectReadOnly_constructor(
    _ h: JustHeapPtr, _ newTarget: JustValue, _ x: Double, _ y: Double, _ width: Double, _ height: Double
) -> JustValue {
    justNewDOMRect(h, JustLayoutRect(x: x, y: y, width: width, height: height), newTarget: newTarget)
}

nonisolated func justImpl_DOMRect_constructor(
    _ h: JustHeapPtr, _ newTarget: JustValue, _ x: Double, _ y: Double, _ width: Double, _ height: Double
) -> JustValue {
    justNewDOMRect(h, JustLayoutRect(x: x, y: y, width: width, height: height), mutable: true, newTarget: newTarget)
}

nonisolated func justImpl_DOMRectReadOnly_static_fromRect(
    _ h: JustHeapPtr, _ values: JustIDLDict_DOMRectInit
) -> JustValue {
    justNewDOMRect(h, JustLayoutRect(x: values.x, y: values.y, width: values.width, height: values.height))
}

nonisolated func justImpl_DOMRect_static_fromRect(
    _ h: JustHeapPtr, _ values: JustIDLDict_DOMRectInit
) -> JustValue {
    justNewDOMRect(h, JustLayoutRect(x: values.x, y: values.y, width: values.width, height: values.height), mutable: true)
}

nonisolated private func justRectEdge(_ start: Double, _ length: Double, upper: Bool) -> Double {
    let end = start + length
    if start.isNaN || end.isNaN { return .nan }
    return upper ? max(start, end) : min(start, end)
}

nonisolated func justImpl_DOMRectReadOnly_toJSON(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> JustValue {
    let rect = justRectOrZero(o)
    let object = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    let fields: [(StaticString, Double)] = [
        ("x", rect.x), ("y", rect.y), ("width", rect.width), ("height", rect.height),
        ("top", justRectEdge(rect.y, rect.height, upper: false)),
        ("right", justRectEdge(rect.x, rect.width, upper: true)),
        ("bottom", justRectEdge(rect.y, rect.height, upper: true)),
        ("left", justRectEdge(rect.x, rect.width, upper: false))
    ]
    for (key, value) in fields {
        _ = justDefineValue(h, object.objPtr, justStaticAtom(h, key), .double(value), flags: JP.cwe)
    }
    return object
}

nonisolated func justImpl_DOMRectReadOnly_get_x(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return r.x
}

nonisolated func justImpl_DOMRect_get_x(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justImpl_DOMRectReadOnly_get_x(h, o)
}

nonisolated func justImpl_DOMRect_set_x(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) {
    justRectRecord(o)?.rect.x = value
}

nonisolated func justImpl_DOMRectReadOnly_get_y(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return r.y
}

nonisolated func justImpl_DOMRect_get_y(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justImpl_DOMRectReadOnly_get_y(h, o)
}

nonisolated func justImpl_DOMRect_set_y(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) {
    justRectRecord(o)?.rect.y = value
}

nonisolated func justImpl_DOMRectReadOnly_get_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return r.width
}

nonisolated func justImpl_DOMRect_get_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justImpl_DOMRectReadOnly_get_width(h, o)
}

nonisolated func justImpl_DOMRect_set_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) {
    justRectRecord(o)?.rect.width = value
}

nonisolated func justImpl_DOMRectReadOnly_get_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return r.height
}

nonisolated func justImpl_DOMRect_get_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    justImpl_DOMRectReadOnly_get_height(h, o)
}

nonisolated func justImpl_DOMRect_set_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: Double) {
    justRectRecord(o)?.rect.height = value
}

nonisolated func justImpl_DOMRectReadOnly_get_top(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return justRectEdge(r.y, r.height, upper: false)
}

nonisolated func justImpl_DOMRectReadOnly_get_right(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return justRectEdge(r.x, r.width, upper: true)
}

nonisolated func justImpl_DOMRectReadOnly_get_bottom(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return justRectEdge(r.y, r.height, upper: true)
}

nonisolated func justImpl_DOMRectReadOnly_get_left(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> Double {
    let r = justRectOrZero(o)
    return justRectEdge(r.x, r.width, upper: false)
}

// Snapshot of the host's rendered client boxes (CSSOM View).
nonisolated private final class JustDOMRectListRecord: JustWrapperImpl {
    let rects: [JustLayoutRect]
    var wrappers: [Int: JustValue] = [:]

    init(_ rects: [JustLayoutRect]) { self.rects = rects }

    override func release(_ h: JustHeapPtr) {
        for value in wrappers.values { justFree(h, value) }
        wrappers.removeAll()
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for value in wrappers.values { justVisitValue(visit, ctx, value) }
    }
}

nonisolated func justNewDOMRectList(_ h: JustHeapPtr, _ rects: [JustLayoutRect]) -> JustValue {
    guard let id = justIDLInterfaceId(h, "DOMRectList") else { return .undefined }
    let cls = justIDLWrapperClass(h, id, finalize: justImplFinalize, trace: justImplTrace)
    let record = JustDOMRectListRecord(rects)
    let payload = Unmanaged<JustWrapperImpl>.passRetained(record).toOpaque()
    let value = justIDLNewWrapper(h, id, payload: payload, cls: cls)
    if value.isException { Unmanaged<JustWrapperImpl>.fromOpaque(payload).release() }
    else { record.obj = value.objPtr }
    return value
}

nonisolated private func justRectList(_ o: JustHTMLElementObject) -> JustDOMRectListRecord? {
    guard let payload = justHostPayload(o) else { return nil }
    return Unmanaged<JustWrapperImpl>.fromOpaque(payload).takeUnretainedValue() as? JustDOMRectListRecord
}

nonisolated func justImpl_DOMRectList_get_length(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    UInt32(clamping: justRectList(o)?.rects.count ?? 0)
}

nonisolated func justImpl_DOMRectList_item(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ index: UInt32) -> JustValue {
    guard let list = justRectList(o), let index = Int(exactly: index),
          list.rects.indices.contains(index) else { return .null }
    if let value = list.wrappers[index] { return justDupped(value) }
    let value = justNewDOMRect(h, list.rects[index], mutable: true)
    if value.isObj { list.wrappers[index] = justDupped(value) }
    return value
}

nonisolated func justImpl_DOMRectList_indexedGet(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ index: UInt32) -> JustValue {
    let item = justImpl_DOMRectList_item(h, o, index)
    return item.isNull ? .undefined : item
}

nonisolated func justImpl_DOMRectList_indexedLength(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justImpl_DOMRectList_get_length(h, o)
}
