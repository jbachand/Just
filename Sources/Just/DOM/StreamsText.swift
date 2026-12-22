// Encoding §7.5 and §7.6 over the default TransformStream controllers.

nonisolated final class JustStreamsTextCodec {
    var decoder: JustTextDecoderRecord?
    private var leadSurrogate: UInt16?

    init(decoder: JustTextDecoderRecord? = nil) { self.decoder = decoder }

    func transform(_ h: JustHeapPtr, _ chunk: JustValue) -> JustValue {
        if decoder != nil {
            guard !chunk.isUndefined else { return justThrow(h, .typeError, "Expected a BufferSource chunk") }
            return skipEmptyText(h, justDecodeText(h, &decoder!, chunk, stream: true))
        }
        let text = justToString(h, chunk)
        if text.isException { return text }
        defer { justFree(h, text) }
        let units = justStringUnits(h, text)
        if units.count == 0 { return .undefined }
        let priorLead = leadSurrogate
        let last = units[units.count - 1]
        leadSurrogate = (0xD800...0xDBFF).contains(last) ? last : nil
        if priorLead == nil && leadSurrogate == nil { return justEncodeUTF8(h, text) }

        var combined: [UInt16] = []
        if let priorLead { combined.append(priorLead) }
        let count = leadSurrogate == nil ? units.count : units.count - 1
        for index in 0..<count { combined.append(units[index]) }
        guard !combined.isEmpty else { return .undefined }
        let joined = combined.withUnsafeBufferPointer {
            justNewStringUnitsNarrowing(h, $0.baseAddress!, $0.count)
        }
        defer { justFree(h, joined) }
        return justEncodeUTF8(h, joined)
    }

    func flush(_ h: JustHeapPtr) -> JustValue {
        if decoder != nil { return skipEmptyText(h, justDecodeText(h, &decoder!, .undefined, stream: false)) }
        guard leadSurrogate != nil else { return .undefined }
        leadSurrogate = nil
        let replacement = justNewString(h, "\u{FFFD}")
        defer { justFree(h, replacement) }
        return justEncodeUTF8(h, replacement)
    }

    private func skipEmptyText(_ h: JustHeapPtr, _ text: JustValue) -> JustValue {
        guard text.isString && justStringLength(text) == 0 else { return text }
        justFree(h, text)
        return .undefined
    }
}

nonisolated private func justNewTextStream(_ h: JustHeapPtr, _ brand: StaticString,
                                          _ newTarget: JustValue, _ codec: JustStreamsTextCodec) -> JustValue {
    let state = JustTransformState()
    state.codec = codec
    let cell = justStreamNewCell(h, state)
    if cell.isException { return cell }
    defer { justFree(h, cell) }
    return justBuildTransformStream(h, state, cell, brand, newTarget)
}

nonisolated func justImpl_TextEncoderStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justNewTextStream(h, "TextEncoderStream", newTarget, JustStreamsTextCodec())
}

nonisolated func justImpl_TextEncoderStream_get_encoding(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewStringASCII(h, "utf-8")
}

nonisolated func justImpl_TextEncoderStream_get_readable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_readable(h, o)
}

nonisolated func justImpl_TextEncoderStream_get_writable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_writable(h, o)
}

nonisolated func justImpl_TextDecoderStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ label: JustValue,
                                                        _ options: JustIDLDict_TextDecoderOptions) -> JustValue {
    guard let decoder = justTextDecoderState(h, label, options, interface: "TextDecoderStream") else { return .exception }
    return justNewTextStream(h, "TextDecoderStream", newTarget, JustStreamsTextCodec(decoder: decoder))
}

nonisolated private func justDecoderStreamRecord(_ o: UnsafeMutablePointer<JustObject>) -> JustTextDecoderRecord {
    justImplOf(o, JustTransformWrapper.self).state.codec!.decoder!
}

nonisolated func justImpl_TextDecoderStream_get_encoding(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justTextDecoderEncodingName(h, justDecoderStreamRecord(o))
}

nonisolated func justImpl_TextDecoderStream_get_fatal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDecoderStreamRecord(o).fatal
}

nonisolated func justImpl_TextDecoderStream_get_ignoreBOM(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDecoderStreamRecord(o).ignoreBOM
}

nonisolated func justImpl_TextDecoderStream_get_readable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_readable(h, o)
}

nonisolated func justImpl_TextDecoderStream_get_writable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_writable(h, o)
}
