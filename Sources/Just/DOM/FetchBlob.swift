// DOM/FetchBlob.swift — BRG-09: Blob, File, FormData (fetchtypes.idl) and the multipart/form-data and
// application/x-www-form-urlencoded codecs the Body mixin uses. Header of FetchTypes.swift has the model.
//
// WebKit facts (Golden/fetchtypes*.webkit.txt): a Blob's `type` is lowercased, "" when any unit is outside
// U+0020..U+007E; `endings: "native"` turns CRLF / CR into LF; text() skips a UTF-8 BOM; a FormData Blob value
// becomes a File named "blob" (a File without a filename argument is kept as is, same object); multipart field
// names normalize newlines to CRLF then escape `"` CR LF as %22 %0D %0A, filenames are escaped only; string values
// normalize newlines to CRLF; a file part without a type says application/octet-stream; the boundary is
// "----WebKitFormBoundary" + 16 characters.

import Foundation

// MARK: - Blob data

/// The payload of a Blob / File wrapper. Immutable.
nonisolated final class JustBlobData {
    let bytes: [UInt8]
    let type: String
    let name: String?          // non-nil = a File
    let lastModified: Int64
    init(bytes: [UInt8], type: String, name: String? = nil, lastModified: Int64 = 0) {
        self.bytes = bytes; self.type = type; self.name = name; self.lastModified = lastModified
    }
}

@inline(__always) nonisolated func justBlobDataOf(_ o: UnsafeMutablePointer<JustObject>) -> JustBlobData {
    justFetchPayload(o, JustBlobData.self)
}
/// The Blob data of `v` when it is a Blob (or File) wrapper.
nonisolated func justBlobDataIfBlob(_ h: JustHeapPtr, _ v: JustValue) -> JustBlobData? {
    guard v.isObj, let id = justIDLInterfaceId(h, "Blob"), justIDLImplements(h, v, id) else { return nil }
    return justBlobDataOf(v.objPtr)
}
/// A new Blob (or File when `d.name` is set) wrapper. Owned.
nonisolated func justNewBlobValue(_ h: JustHeapPtr, _ d: JustBlobData, newTarget: JustValue = .undefined) -> JustValue {
    justFetchNewWrapper(h, d.name == nil ? "Blob" : "File", d, newTarget: newTarget)
}

/// Milliseconds since the epoch (File's default lastModified).
nonisolated func justFetchNowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }

/// "Convert line endings to native" (LF on Apple platforms).
nonisolated func justFetchNativeEndings(_ b: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []; out.reserveCapacity(b.count)
    var i = 0
    while i < b.count {
        if b[i] == 0x0D { out.append(0x0A); if i + 1 < b.count && b[i + 1] == 0x0A { i += 1 } }
        else { out.append(b[i]) }
        i += 1
    }
    return out
}
/// Newline normalization to CRLF (multipart string values and field names).
nonisolated func justFetchCRLF(_ s: String) -> String {
    var out = ""
    var prevCR = false
    for u in s.unicodeScalars {
        if u == "\r" { out += "\r\n"; prevCR = true; continue }
        if u == "\n" { if !prevCR { out += "\r\n" }; prevCR = false; continue }
        prevCR = false
        out.unicodeScalars.append(u)
    }
    return out
}

/// "Process blob parts": strings (UTF-8, endings), buffer sources (a copy), Blobs (their bytes).
nonisolated func justFetchBlobParts(_ h: JustHeapPtr, _ parts: JustValueList?, native: Bool) -> [UInt8] {
    var out: [UInt8] = []
    guard let l = parts, let p = l.ptr else { return out }
    for i in 0..<l.count {
        let v = p[i]
        if v.isString {
            let b = Array(justFetchSwift(h, v).utf8)
            out += native ? justFetchNativeEndings(b) : b
        } else if let d = justBlobDataIfBlob(h, v) {
            out += d.bytes
        } else if let raw = justIDLBufferBytes(v) {
            out += Array(UnsafeRawBufferPointer(raw))
        }
    }
    return out
}

// MARK: Generated impl contract: Blob

nonisolated func justImpl_Blob_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ parts: JustValueList?,
                                           _ opts: JustIDLDict_BlobPropertyBag) -> JustValue {
    let bytes = justFetchBlobParts(h, parts, native: opts.endings == 1)
    let type = opts.type.isUndefined ? "" : justFetchBlobType(justFetchSwift(h, opts.type))
    return justNewBlobValue(h, JustBlobData(bytes: bytes, type: type), newTarget: newTarget)
}
nonisolated func justImpl_Blob_get_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    UInt64(justBlobDataOf(o).bytes.count)
}
nonisolated func justImpl_Blob_get_type(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewString(h, justBlobDataOf(o).type)
}
nonisolated func justImpl_Blob_slice(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ start: Int64?, _ end: Int64?,
                                     _ contentType: JustValue) -> JustValue {
    let d = justBlobDataOf(o)
    let size = Int64(d.bytes.count)
    func rel(_ x: Int64) -> Int64 { x < 0 ? max(size + x, 0) : min(x, size) }
    let from = rel(start ?? 0), to = rel(end ?? size)
    let span = max(to - from, 0)
    let type = contentType.isUndefined ? "" : justFetchBlobType(justFetchSwift(h, contentType))
    let bytes = span == 0 ? [] : Array(d.bytes[Int(from)..<Int(from + span)])
    return justNewBlobValue(h, JustBlobData(bytes: bytes, type: type))
}
nonisolated func justImpl_Blob_stream(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    // TODO(BRG-20): a ReadableStream over the bytes.
    justNewBufferedByteStream(h, justBlobDataOf(o).bytes)
}
nonisolated func justImpl_Blob_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchResolved(h, justFetchNewString(h, justFetchUTF8Decode(justBlobDataOf(o).bytes)))
}
nonisolated func justImpl_Blob_arrayBuffer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchResolved(h, justFetchNewArrayBuffer(h, justBlobDataOf(o).bytes))
}
nonisolated func justImpl_Blob_bytes(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchResolved(h, justFetchNewUint8Array(h, justBlobDataOf(o).bytes))
}

// MARK: Generated impl contract: File

nonisolated func justImpl_File_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ bits: JustValueList, _ name: JustValue,
                                           _ opts: JustIDLDict_FilePropertyBag) -> JustValue {
    let bytes = justFetchBlobParts(h, bits, native: opts.endings == 1)
    let type = opts.type.isUndefined ? "" : justFetchBlobType(justFetchSwift(h, opts.type))
    let d = JustBlobData(bytes: bytes, type: type, name: justFetchSwift(h, name), lastModified: opts.lastModified ?? justFetchNowMs())
    return justNewBlobValue(h, d, newTarget: newTarget)
}
nonisolated func justImpl_File_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewString(h, justBlobDataOf(o).name ?? "")
}
nonisolated func justImpl_File_get_lastModified(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int64 {
    justBlobDataOf(o).lastModified
}
nonisolated func justImpl_File_get_webkitRelativePath(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewString(h, "")
}

// MARK: - FormData

/// One entry: a USVString value, or an owned File wrapper.
nonisolated enum JustFormDataValue { case string(String), file(JustValue) }

nonisolated final class JustFormDataList {
    var entries: [(name: String, value: JustFormDataValue)] = []
}

nonisolated let justFormDataFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let list = Unmanaged<JustFormDataList>.fromOpaque(p).takeRetainedValue()
    o.pointee.a = 0
    let h = justHeap(hp)
    for e in list.entries { if case .file(let v) = e.value { justFree(h, v) } }
    list.entries.removeAll()
}
nonisolated let justFormDataTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    for e in Unmanaged<JustFormDataList>.fromOpaque(p).takeUnretainedValue().entries {
        if case .file(let v) = e.value { justVisitValue(visit, ctx, v) }
    }
}

@inline(__always) nonisolated func justFormDataOf(_ o: UnsafeMutablePointer<JustObject>) -> JustFormDataList {
    justFetchPayload(o, JustFormDataList.self)
}
/// The entry list of `v` when it is a FormData wrapper.
nonisolated func justFormDataIfFormData(_ h: JustHeapPtr, _ v: JustValue) -> JustFormDataList? {
    guard v.isObj, let id = justIDLInterfaceId(h, "FormData"), justIDLImplements(h, v, id) else { return nil }
    return justFormDataOf(v.objPtr)
}
/// A new FormData wrapper over `list` (whose File values it now owns). Owned.
nonisolated func justNewFormDataValue(_ h: JustHeapPtr, _ list: JustFormDataList, newTarget: JustValue = .undefined) -> JustValue {
    let v = justFetchNewWrapper(h, "FormData", list, newTarget: newTarget, finalize: justFormDataFinalize, trace: justFormDataTrace)
    if v.isException { for e in list.entries { if case .file(let f) = e.value { justFree(h, f) } } }
    return v
}

/// "Create an entry" for a Blob value: a File as is (no filename), else a new File named filename ?? "blob".
/// Owned File value.
nonisolated func justFormDataFileValue(_ h: JustHeapPtr, _ blob: UnsafeMutablePointer<JustObject>, _ filename: JustValue) -> JustValue {
    let d = justBlobDataOf(blob)
    if d.name != nil && filename.isUndefined { return justDupped(.obj(blob)) }
    let name = filename.isUndefined ? "blob" : justFetchSwift(h, filename)
    let lm = d.name != nil ? d.lastModified : justFetchNowMs()
    return justNewBlobValue(h, JustBlobData(bytes: d.bytes, type: d.type, name: name, lastModified: lm))
}

nonisolated func justFormDataEntryJS(_ h: JustHeapPtr, _ v: JustFormDataValue) -> JustValue {
    switch v {
    case .string(let s): return justFetchNewString(h, s)
    case .file(let f): return justDupped(f)
    }
}

nonisolated private func justFormDataSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue,
                                         _ value: JustFormDataValue, replace: Bool) {
    let list = justFormDataOf(o), n = justFetchSwift(h, name)
    if replace, let i = list.entries.firstIndex(where: { $0.name == n }) {
        var k = list.entries.count - 1
        while k > i {
            if list.entries[k].name == n { if case .file(let f) = list.entries[k].value { justFree(h, f) }; list.entries.remove(at: k) }
            k -= 1
        }
        if case .file(let f) = list.entries[i].value { justFree(h, f) }
        list.entries[i].value = value
        return
    }
    list.entries.append((n, value))
}

// MARK: Generated impl contract: FormData

nonisolated func justImpl_FormData_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ form: JustValue, _ submitter: JustValue) -> JustValue {
    if !form.isUndefined {
        return justFormDataFromConstructor(h, newTarget, form, submitter)
    }
    return justNewFormDataValue(h, JustFormDataList(), newTarget: newTarget)
}
nonisolated func justImpl_FormData_append_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    justFormDataSet(h, o, name, .string(justFetchSwift(h, value)), replace: false)
}
nonisolated func justImpl_FormData_append_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue,
                                            _ blob: UnsafeMutablePointer<JustObject>, _ filename: JustValue) {
    let f = justFormDataFileValue(h, blob, filename)
    if f.isException { return }
    justFormDataSet(h, o, name, .file(f), replace: false)
}
nonisolated func justImpl_FormData_set_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    justFormDataSet(h, o, name, .string(justFetchSwift(h, value)), replace: true)
}
nonisolated func justImpl_FormData_set_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue,
                                         _ blob: UnsafeMutablePointer<JustObject>, _ filename: JustValue) {
    let f = justFormDataFileValue(h, blob, filename)
    if f.isException { return }
    justFormDataSet(h, o, name, .file(f), replace: true)
}
nonisolated func justImpl_FormData_delete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) {
    let list = justFormDataOf(o), n = justFetchSwift(h, name)
    for e in list.entries where e.name == n { if case .file(let f) = e.value { justFree(h, f) } }
    list.entries.removeAll { $0.name == n }
}
nonisolated func justImpl_FormData_get(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> JustValue {
    let n = justFetchSwift(h, name)
    guard let e = justFormDataOf(o).entries.first(where: { $0.name == n }) else { return .null }
    return justFormDataEntryJS(h, e.value)
}
nonisolated func justImpl_FormData_getAll(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> JustValue {
    let n = justFetchSwift(h, name)
    return justFetchNewArray(h, justFormDataOf(o).entries.filter { $0.name == n }.map { justFormDataEntryJS(h, $0.value) })
}
nonisolated func justImpl_FormData_has(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> Bool {
    let n = justFetchSwift(h, name)
    return justFormDataOf(o).entries.contains { $0.name == n }
}
nonisolated func justImpl_FormData_pairAt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                          _ k: UnsafeMutablePointer<UInt64>, _ v: UnsafeMutablePointer<UInt64>) -> Int32 {
    let l = justFormDataOf(o)
    if Int(i) >= l.entries.count { return 0 }
    let e = l.entries[Int(i)]
    k.pointee = justFetchNewString(h, e.name).bits
    v.pointee = justFormDataEntryJS(h, e.value).bits
    return 1
}

// MARK: - multipart/form-data

/// A fresh boundary in WebKit's form.
nonisolated func justFetchNewBoundary() -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    var s = "----WebKitFormBoundary"
    for _ in 0..<16 { s.append(alphabet[Int.random(in: 0..<alphabet.count)]) }
    return s
}

nonisolated private func justFetchEscapeMultipart(_ s: String) -> String {
    var out = ""
    for u in s.unicodeScalars {
        switch u {
        case "\"": out += "%22"
        case "\r": out += "%0D"
        case "\n": out += "%0A"
        default: out.unicodeScalars.append(u)
        }
    }
    return out
}

/// The multipart/form-data encoding of `list` with `boundary`.
nonisolated func justFetchMultipartEncode(_ h: JustHeapPtr, _ list: JustFormDataList, boundary: String) -> [UInt8] {
    var out: [UInt8] = []
    for e in list.entries {
        out += Array("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(justFetchEscapeMultipart(justFetchCRLF(e.name)))\"".utf8)
        switch e.value {
        case .string(let s):
            out += Array("\r\n\r\n".utf8) + Array(justFetchCRLF(s).utf8)
        case .file(let f):
            let d = f.isObj ? justBlobDataOf(f.objPtr) : JustBlobData(bytes: [], type: "")
            out += Array("; filename=\"\(justFetchEscapeMultipart(d.name ?? "blob"))\"\r\n".utf8)
            out += Array("Content-Type: \(d.type.isEmpty ? "application/octet-stream" : d.type)\r\n\r\n".utf8)
            out += d.bytes
        }
        out += [0x0D, 0x0A]
    }
    out += Array("--\(boundary)--\r\n".utf8)
    return out
}

nonisolated private func justFetchFind(_ hay: [UInt8], _ needle: [UInt8], from: Int) -> Int? {
    if needle.isEmpty || hay.count < needle.count { return nil }
    var i = from
    let last = hay.count - needle.count
    while i <= last {
        if hay[i] == needle[0] {
            var k = 1
            while k < needle.count && hay[i + k] == needle[k] { k += 1 }
            if k == needle.count { return i }
        }
        i += 1
    }
    return nil
}

/// A `key="value"` or `key=value` parameter of a header value (case-insensitive key).
nonisolated func justFetchHeaderParam(_ value: String, _ key: String) -> String? {
    for part in value.split(separator: ";").dropFirst() {
        guard let eq = part.firstIndex(of: "=") else { continue }
        let k = part[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
        if k != key { continue }
        var v = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if v.count >= 2 && v.hasPrefix("\"") && v.hasSuffix("\"") { v = String(v.dropFirst().dropLast()) }
        return v
    }
    return nil
}

nonisolated private func justFetchUnescapeMultipart(_ s: String) -> String {
    s.replacingOccurrences(of: "%22", with: "\"").replacingOccurrences(of: "%0D", with: "\r").replacingOccurrences(of: "%0A", with: "\n")
}

/// Parses a multipart/form-data body into a new entry list (File values made in the current realm). nil = malformed.
nonisolated func justFetchMultipartParse(_ h: JustHeapPtr, _ body: [UInt8], boundary: String) -> JustFormDataList? {
    let delim = Array("--\(boundary)".utf8)
    let list = JustFormDataList()
    func fail() -> JustFormDataList? {
        for e in list.entries { if case .file(let f) = e.value { justFree(h, f) } }
        return nil
    }
    guard var pos = justFetchFind(body, delim, from: 0) else { return nil }
    pos += delim.count
    let crlf: [UInt8] = [0x0D, 0x0A], sep = Array("\r\n\r\n".utf8), next = [0x0D, 0x0A] + delim
    while true {
        if pos + 1 < body.count && body[pos] == 0x2D && body[pos + 1] == 0x2D { return list }
        guard pos + 1 < body.count, body[pos] == 0x0D, body[pos + 1] == 0x0A else { return fail() }
        pos += 2
        guard let hend = justFetchFind(body, sep, from: pos) else { return fail() }
        let headerText = String(decoding: body[pos..<hend], as: UTF8.self)
        pos = hend + 4
        guard let bend = justFetchFind(body, next, from: pos) else { return fail() }
        let content = Array(body[pos..<bend])
        pos = bend + next.count
        var name: String? = nil, filename: String? = nil, type: String? = nil
        for line in headerText.components(separatedBy: "\r\n") {
            guard let c = line.firstIndex(of: ":") else { continue }
            let key = line[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(line[line.index(after: c)...]).trimmingCharacters(in: .whitespaces)
            if key == "content-disposition" {
                guard val.lowercased().hasPrefix("form-data") else { return fail() }
                name = justFetchHeaderParam(val, "name").map(justFetchUnescapeMultipart)
                filename = justFetchHeaderParam(val, "filename").map(justFetchUnescapeMultipart)
            } else if key == "content-type" {
                type = val
            }
        }
        guard let n = name else { return fail() }
        if let fn = filename {
            let f = justNewBlobValue(h, JustBlobData(bytes: content, type: justFetchBlobType(type ?? "text/plain"), name: fn,
                                                     lastModified: justFetchNowMs()))
            if f.isException { return fail() }
            list.entries.append((n, .file(f)))
        } else {
            list.entries.append((n, .string(justFetchUTF8Decode(content))))
        }
        _ = crlf
    }
}
