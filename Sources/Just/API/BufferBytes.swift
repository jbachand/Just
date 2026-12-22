/// The element type of an ordinary (non-shared) buffer source.
nonisolated public enum JustBufferSourceKind {
    case arrayBuffer, dataView, uint8Clamped, int8, uint8, int16, uint16, int32, uint32, float16, float32, float64, bigInt64, bigUint64
}

public nonisolated extension JustContext {
    /// Borrows the current view range synchronously. The body must not reenter JavaScript or retain the pointer.
    /// Detached, out-of-bounds and shared buffers are unavailable.
    func withBufferSourceBytes<R>(_ value: JustValue,
                                  _ body: (UnsafeRawBufferPointer, JustBufferSourceKind) -> R) -> R? {
        withBufferSourceStorage(value) { bytes, kind in body(UnsafeRawBufferPointer(bytes), kind) }
    }

    /// Borrows a live DataView or typed array's writable range, preserving its offset and length.
    func withMutableBufferViewBytes<R>(_ value: JustValue,
                                       _ body: (UnsafeMutableRawBufferPointer, JustBufferSourceKind) -> R) -> R? {
        guard value.isObj, value.objPtr.pointee.classID != JustClass.arrayBuffer.rawValue else { return nil }
        return withBufferSourceStorage(value, body)
    }

    private func withBufferSourceStorage<R>(_ value: JustValue,
                                            _ body: (UnsafeMutableRawBufferPointer, JustBufferSourceKind) -> R) -> R? {
        live()
        guard value.isObj else { return nil }
        let object = value.objPtr
        let id = object.pointee.classID
        let buffer: UnsafeMutablePointer<JustObject>
        let kind: JustBufferSourceKind
        let offset: Int
        let length: Int
        if id == JustClass.arrayBuffer.rawValue {
            buffer = object
            kind = .arrayBuffer
            offset = 0
            length = justBufferRecord(buffer).pointee.byteLength
        } else if id == JustClass.dataView.rawValue {
            let view = justViewRecord(object).pointee
            buffer = view.buffer
            kind = .dataView
            offset = view.byteOffset
            length = justDVLen(object)
        } else if justIsTypedArrayClass(id) {
            let element = justTAKind(object)
            let kinds: [JustBufferSourceKind] = [.uint8Clamped, .int8, .uint8, .int16, .uint16, .int32, .uint32,
                                                  .float16, .float32, .float64, .bigInt64, .bigUint64]
            let view = justViewRecord(object).pointee
            buffer = view.buffer
            kind = kinds[element]
            offset = view.byteOffset
            let count = justTALen(object)
            guard count >= 0 else { return nil }
            length = count << JustTAKind.shift(element)
        } else {
            return nil
        }
        let record = justBufferRecord(buffer)
        guard buffer.pointee.classID == JustClass.arrayBuffer.rawValue, length >= 0,
              record.pointee.flags & JustBufferFlag.detached == 0 else { return nil }
        let pointer = length == 0 ? nil : record.pointee.data.map { $0 + offset }
        guard length == 0 || pointer != nil else { return nil }
        return body(UnsafeMutableRawBufferPointer(start: pointer, count: length), kind)
    }
}
