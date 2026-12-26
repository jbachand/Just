// DOM/FileReader.swift — FILE-READER: the File API's FileReader (§6.3, file-reader.idl) over a Blob's bytes.
// A read sets readyState LOADING synchronously and queues one task (kind `justFileReaderTaskKind`) that fires
// loadstart (loaded 0), progress (all bytes, still LOADING), then sets the result, DONE, load and loadend, as
// WebKit does for an in-memory blob. readAsText decodes with the Encoding Standard (the label, else the blob type's
// charset, else UTF-8; a BOM wins); readAsDataURL uses `application/octet-stream` for a blob without a type.
// abort() while LOADING fires abort + loadend synchronously and drops the queued task's result. A second read while
// LOADING throws InvalidStateError. The reader stays rooted while a read is queued, so it fires even when the page
// dropped it. `JUST_FILE_READER_LEGACY=1` = no FileReader interface; `JUST_FILE_READER_DEBUG=1` prints each read.

import Foundation

nonisolated let justFileReaderLegacy = ProcessInfo.processInfo.environment["JUST_FILE_READER_LEGACY"] == "1"
nonisolated private let justFileReaderDebug = ProcessInfo.processInfo.environment["JUST_FILE_READER_DEBUG"] == "1"

nonisolated let justFileReaderTaskKind: UInt16 = 0x0815

nonisolated final class JustFileReaderImpl: JustEventTargetImpl {
    enum Kind { case arrayBuffer, binaryString, text(String?), dataURL }
    var readyState: UInt16 = 0
    var result: JustValue = .null
    var generation: UInt64 = 0

    override func release(_ h: JustHeapPtr) {
        super.release(h)
        justFree(h, result)
        result = .null
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, result)
    }

    func setResult(_ h: JustHeapPtr, _ v: JustValue) {
        justFree(h, result)
        result = v
    }
}

nonisolated final class JustFileReaderTask {
    let realm: UInt8
    let reader: JustFileReaderImpl
    let generation: UInt64
    let data: JustBlobData
    let kind: JustFileReaderImpl.Kind
    init(realm: UInt8, reader: JustFileReaderImpl, generation: UInt64, data: JustBlobData, kind: JustFileReaderImpl.Kind) {
        self.realm = realm; self.reader = reader; self.generation = generation; self.data = data; self.kind = kind
    }
}

nonisolated func justImpl_FileReader_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "FileReader", JustFileReaderImpl(), newTarget: newTarget)
}

nonisolated private func justFileReaderStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ blob: JustValue,
                                             _ kind: JustFileReaderImpl.Kind) {
    let reader = justImplOf(o, JustFileReaderImpl.self)
    guard reader.readyState != 1 else { _ = justThrowDOMException(h, "InvalidStateError", "The object is in an invalid state."); return }
    guard let data = justBlobDataIfBlob(h, blob) else { return }
    reader.readyState = 1
    reader.setResult(h, .null)
    reader.generation &+= 1
    reader.root(h)
    if justFileReaderDebug { print("[JustFileReader] read \(kind) \(data.bytes.count) bytes") }
    justSetTaskHandler(h, kind: justFileReaderTaskKind, justFileReaderTaskHandler)
    let task = JustFileReaderTask(realm: h.pointee.realm.pointee.index, reader: reader, generation: reader.generation,
                                  data: data, kind: kind)
    justPostTask(h, kind: justFileReaderTaskKind, payload: Unmanaged.passRetained(task).toOpaque())
}

nonisolated private func justFileReaderResult(_ h: JustHeapPtr, _ data: JustBlobData, _ kind: JustFileReaderImpl.Kind) -> JustValue {
    switch kind {
    case .arrayBuffer:
        return justFetchNewArrayBuffer(h, data.bytes)
    case .binaryString:
        var s = String.UnicodeScalarView()
        s.reserveCapacity(data.bytes.count)
        for b in data.bytes { s.append(Unicode.Scalar(b)) }
        return justNewString(h, String(s))
    case .text(let label):
        var encoding = label
        if encoding == nil || encoding?.isEmpty == true {
            // The blob type's charset parameter (MIME sniffing is not done: WebKit decodes without it too).
            for part in data.type.split(separator: ";").dropFirst() {
                let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2, kv[0].lowercased() == "charset" { encoding = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
        }
        return justDecodeBytes(h, data.bytes, label: encoding)
    case .dataURL:
        let type = data.type.isEmpty ? "application/octet-stream" : data.type
        return justNewString(h, "data:" + type + ";base64," + Data(data.bytes).base64EncodedString())
    }
}

nonisolated private func justFileReaderFire(_ h: JustHeapPtr, _ reader: JustFileReaderImpl, _ type: StaticString,
                                            loaded: UInt64, total: UInt64) {
    guard reader.obj != nil else { return }
    let event = JustProgressEventImpl()
    event.loaded = loaded
    event.total = total
    event.lengthComputable = true
    let name = justNewStringASCII(h, type)
    justEventInit(h, event, type: name, bubbles: false, cancelable: false, trusted: true)
    justFree(h, name)
    let wrapper = justImplNewWrapper(h, "ProgressEvent", event)
    if !wrapper.isException { _ = justDispatchEvent(h, reader, wrapper, event) }
    justFree(h, wrapper)
    if justHasException(h) { justLoopReport(h) }
}

nonisolated let justFileReaderTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let task = Unmanaged<JustFileReaderTask>.fromOpaque(payload).takeRetainedValue()
    let h = justHeap(hp)
    let reader = task.reader
    guard run else { return }
    guard let realm = h.pointee.realms[Int(task.realm)] else { return }
    let saved = h.pointee.realm
    if saved != realm { justEnterRealm(h, realm) }
    defer {
        if reader.generation == task.generation { reader.unroot(h) }
        if h.pointee.realm != saved { justEnterRealm(h, saved) }
    }
    guard reader.generation == task.generation, reader.readyState == 1 else { return }
    let total = UInt64(task.data.bytes.count)
    // WebKit reports a binary-string read's bytes as already loaded at loadstart (its other reads start at 0).
    var startLoaded: UInt64 = 0
    if case .binaryString = task.kind { startLoaded = total }
    justFileReaderFire(h, reader, "loadstart", loaded: startLoaded, total: total)
    guard reader.generation == task.generation, reader.readyState == 1 else { return }
    justFileReaderFire(h, reader, "progress", loaded: total, total: total)
    guard reader.generation == task.generation, reader.readyState == 1 else { return }
    let value = justFileReaderResult(h, task.data, task.kind)
    if value.isException { justLoopReport(h); return }
    reader.setResult(h, value)
    reader.readyState = 2
    justFileReaderFire(h, reader, "load", loaded: total, total: total)
    if reader.readyState != 1 { justFileReaderFire(h, reader, "loadend", loaded: total, total: total) }
}

nonisolated func justImpl_FileReader_readAsArrayBuffer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ blob: UnsafeMutablePointer<JustObject>) {
    justFileReaderStart(h, o, .obj(blob), .arrayBuffer)
}
nonisolated func justImpl_FileReader_readAsBinaryString(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ blob: UnsafeMutablePointer<JustObject>) {
    justFileReaderStart(h, o, .obj(blob), .binaryString)
}
nonisolated func justImpl_FileReader_readAsText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ blob: UnsafeMutablePointer<JustObject>,
                                                _ encoding: JustValue) {
    justFileReaderStart(h, o, .obj(blob), .text(encoding.isUndefined ? nil : justDOMStr(h, encoding)))
}
nonisolated func justImpl_FileReader_readAsDataURL(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ blob: UnsafeMutablePointer<JustObject>) {
    justFileReaderStart(h, o, .obj(blob), .dataURL)
}
nonisolated func justImpl_FileReader_abort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let reader = justImplOf(o, JustFileReaderImpl.self)
    guard reader.readyState == 1 else { return }
    reader.generation &+= 1      // the queued task finds a newer generation and does nothing
    reader.readyState = 2
    reader.setResult(h, .null)
    justFileReaderFire(h, reader, "abort", loaded: 0, total: 0)
    if reader.readyState != 1 { justFileReaderFire(h, reader, "loadend", loaded: 0, total: 0) }
    reader.unroot(h)
}
nonisolated func justImpl_FileReader_get_readyState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    justImplOf(o, JustFileReaderImpl.self).readyState
}
nonisolated func justImpl_FileReader_get_result(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustFileReaderImpl.self).result)
}
nonisolated func justImpl_FileReader_get_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { .null }

nonisolated func justImpl_FileReader_get_onloadstart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustFileReaderImpl.self), "loadstart")
}
nonisolated func justImpl_FileReader_set_onloadstart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustFileReaderImpl.self), "loadstart", v)
}
nonisolated func justImpl_FileReader_get_onprogress(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustFileReaderImpl.self), "progress")
}
nonisolated func justImpl_FileReader_set_onprogress(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustFileReaderImpl.self), "progress", v)
}
nonisolated func justImpl_FileReader_get_onload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustFileReaderImpl.self), "load")
}
nonisolated func justImpl_FileReader_set_onload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustFileReaderImpl.self), "load", v)
}
nonisolated func justImpl_FileReader_get_onabort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustFileReaderImpl.self), "abort")
}
nonisolated func justImpl_FileReader_set_onabort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustFileReaderImpl.self), "abort", v)
}
nonisolated func justImpl_FileReader_get_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustFileReaderImpl.self), "error")
}
nonisolated func justImpl_FileReader_set_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustFileReaderImpl.self), "error", v)
}
nonisolated func justImpl_FileReader_get_onloadend(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustFileReaderImpl.self), "loadend")
}
nonisolated func justImpl_FileReader_set_onloadend(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustFileReaderImpl.self), "loadend", v)
}
