import XCTest
@testable import Just

nonisolated private final class CanvasTestHost: JustCanvasHost {
    var commands: [JustCanvasCommand] = []
    var pixelRect: (x: Int, y: Int, width: Int, height: Int)?
    var imageCoordinates: [[Double]] = []
    var measuredStyle: JustCanvasTextStyle?
    var encodedDataURL: String?
    var encodingRequests: [(String, Double?)] = []

    func canvasColor(_ value: String) -> String? {
        switch value {
        case "red": "#ff0000"
        case "green": "#008000"
        case "blue": "#0000ff"
        default: nil
        }
    }
    func canvasDraw(_ canvas: JustHostNode, _ command: JustCanvasCommand) { commands.append(command) }
    func canvasPixels(_ canvas: JustHostNode, x: Int, y: Int, width: Int, height: Int) -> [UInt8]? {
        pixelRect = (x, y, width, height)
        return [255, 0, 0, 255]
    }
    func canvasDataURL(_ canvas: JustHostNode, type: String, quality: Double?) -> String? {
        encodingRequests.append((type, quality))
        return encodedDataURL ?? "data:\(type);base64,bitmap"
    }
    func canvasFont(_ value: String) -> String? { value == "bold 18px serif" ? value : nil }
    func canvasMeasureText(_ text: String, style: JustCanvasTextStyle) -> [Double]? {
        measuredStyle = style
        return [28, 14, 14, 9, 3, 8, 2, 9, 3, 7, 0, -3]
    }
    func canvasDrawImage(_ canvas: JustHostNode, source: JustHostNode, coordinates: [Double]) -> JustCanvasImageResult {
        imageCoordinates.append(coordinates)
        return .drawn(originClean: source.justLocalName != "img")
    }
}

nonisolated private final class CanvasGLTestHost: JustCanvasWebGLHost {
    var resizes = 0
    var encodedDataURL: String?

    func makeContext(in context: JustContext, canvas: JustValue, version: Int, options: JustValue) -> JustValue {
        let id = context.get(canvas, "id")
        defer { context.release(id) }
        guard context.string(of: id) != "unavailable" else { return context.null }
        if let existing = context.readOwnData(canvas, "fixtureGL") { return existing }
        if options.isObject {
            let alpha = context.get(options, "alpha")
            if alpha.isException { return alpha }
            context.release(alpha)
        }
        let result = context.makeObject()
        context.set(canvas, "fixtureGL", context.retain(result))
        return result
    }

    func dataURL(in context: JustContext, canvas: JustValue, type: String, quality: Double?) -> JustValue {
        context.string(encodedDataURL ?? "data:\(type);base64,gl")
    }

    func canvasResized(_ node: JustHostNode) { resizes += 1 }
}

final class CanvasTests: XCTestCase {
    func testToBlobSnapshotsBytesAndCallsBackAfterMicrotasks() {
        withPage { ctx, host in
            host.encodedDataURL = "data:image/png;base64,iVBORw0KGgo="
            let wake = DispatchSemaphore(value: 0)
            ctx.canvasSerializationWake = { wake.signal() }
            XCTAssertEqual(evaluate(ctx, """
                const canvas = document.createElement('canvas');
                const order = [];
                let image, receiver, argc;
                Promise.resolve().then(() => order.push('microtask'));
                const ret = canvas.toBlob(function(blob) {
                    'use strict';
                    image = blob; receiver = this; argc = arguments.length;
                    order.push('callback');
                    blob.bytes().then(bytes => order.push([...bytes].join(',')));
                }, 'image/not-supported');
                canvas.width = 0;
                order.push('returned');
                [ret === undefined, canvas.toBlob.length, order.join('|')].join(';')
                """), "true;1;returned")
            // The host captured the first image while the canvas still had its original dimensions.
            host.encodedDataURL = "data:image/png;base64,AQID"
            ctx.sweepDOMWrappers()
            ctx.owner.collectGarbage()
            _ = ctx.owner.drainMicrotasks()
            XCTAssertEqual(wake.wait(timeout: .now() + 2), .success)
            XCTAssertGreaterThan(ctx.owner.pendingTaskCount, 0)
            _ = ctx.owner.runLoop()
            XCTAssertEqual(evaluate(ctx, """
                [image instanceof Blob, image.type, image.size, receiver === undefined, argc, ...order].join('|')
                """), "true|image/png|8|true|1|returned|microtask|callback|137,80,78,71,13,10,26,10")
            XCTAssertEqual(host.encodingRequests.map { $0.0 }, ["image/not-supported"])
        }
    }

    func testToBlobFormatsQualityEmptyPixelsAndTaintedCanvas() {
        withPage { ctx, host in
            host.encodedDataURL = "data:image/jpeg;base64,/9j/2Q=="
            XCTAssertEqual(evaluate(ctx, """
                const canvas=document.createElement('canvas');
                const result=[];
                for (const quality of [.25,'0.5',NaN,2,{valueOf(){throw 'unexpected coercion'}}]) {
                    canvas.toBlob(b=>result.push(b.type+':'+b.size),'IMAGE/JPEG',quality);
                }
                canvas.getContext('2d').drawImage(document.createElement('img'),0,0);
                let security='';
                try { canvas.toBlob(()=>result.push('tainted')); } catch (e) { security=e.name; }
                canvas.width=0;
                canvas.toBlob(b=>result.push(b===null?'empty':'unexpected bitmap'));
                let invalid='';
                try { canvas.toBlob(null); } catch (e) { invalid=e.name; }
                security+'|'+invalid+'|'+result.length
                """), "SecurityError|TypeError|0")
            _ = ctx.owner.runLoop()
            XCTAssertEqual(evaluate(ctx, "result.sort().join('|')"),
                           "empty|image/jpeg:4|image/jpeg:4|image/jpeg:4|image/jpeg:4|image/jpeg:4")
            XCTAssertEqual(host.encodingRequests.map { $0.0 }, Array(repeating: "image/jpeg", count: 5))
            XCTAssertEqual(host.encodingRequests.map { $0.1 }, [0.25, nil, nil, nil, nil])
        }
    }

    func testToBlobDropsObsoletePageCallbacksAndReportsCallbackErrors() {
        withPage { ctx, host in
            host.encodedDataURL = "data:image/png;base64,AQID"
            _ = evaluate(ctx, """
                let calls=0;
                document.createElement('canvas').toBlob(()=>calls++);
                """)
            ctx.attachDocument(FakeNode.document())
            _ = ctx.owner.runLoop()
            XCTAssertEqual(evaluate(ctx, "String(calls)"), "0")
            var errorMessages: [String] = []
            ctx.owner.onError = { value in errorMessages.append(ctx.errorText(value) ?? "") }
            _ = evaluate(ctx, """
                const canvas=document.createElement('canvas');
                canvas.toBlob(()=>{throw new Error('toBlob callback')});
                canvas.toBlob(()=>calls++);
                """)
            _ = ctx.owner.runLoop()
            XCTAssertEqual(evaluate(ctx, "String(calls)"), "1")
            XCTAssertTrue(errorMessages.first?.contains("toBlob callback") == true)
            ctx.owner.onError = nil
        }
    }

    func testToBlobUsesTheWebGLDrawingBufferEncoder() {
        withPage { ctx, host in
            let gl = CanvasGLTestHost()
            gl.encodedDataURL = "data:image/png;base64,iVBORw0KGgo="
            ctx.canvasWebGLHost = gl
            withExtendedLifetime(gl) {
                XCTAssertEqual(evaluate(ctx, """
                    const canvas=document.createElement('canvas');
                    if (!canvas.getContext('webgl2')) throw new Error('No WebGL context');
                    let result='pending';
                    canvas.toBlob(blob=>{result=blob.type+'|'+blob.size});
                    result
                    """), "pending")
                _ = ctx.owner.runLoop()
                XCTAssertEqual(evaluate(ctx, "result"), "image/png|8")
                XCTAssertTrue(host.encodingRequests.isEmpty)
            }
        }
    }

    func testCanvasKeepsItsContextAndSavedGradientThroughCollection() {
        withPage { ctx, _ in
            _ = evaluate(ctx, """
                const canvas = document.createElement('canvas');
                (() => {
                    const paint = canvas.getContext('2d');
                    paint.marker = 'context';
                    const gradient = paint.createLinearGradient(0, 0, 4, 0);
                    gradient.marker = 'gradient';
                    paint.fillStyle = gradient;
                    paint.save();
                    paint.fillStyle = 'red';
                })();
                """)
            ctx.sweepDOMWrappers()
            ctx.owner.collectGarbage()
            XCTAssertEqual(evaluate(ctx, """
                const restored = canvas.getContext('2d');
                restored.restore();
                [restored.marker, restored.fillStyle.marker].join('|')
                """), "context|gradient")
        }
    }

    func testCanvasRediscoveredFromAnyTreeOrItsContextKeepsIdentity() {
        withPage { ctx, _ in
            _ = evaluate(ctx, """
                (() => {
                    const canvas = document.createElement('canvas');
                    canvas.id = 'connected';
                    document.body.appendChild(canvas);
                    canvas.getContext('2d').marker = 'connected';
                })();
                const container = document.createElement('div');
                container.appendChild(document.createElement('canvas')).getContext('2d').marker = 'tree';
                let detachedContext = document.createElement('canvas').getContext('2d');
                detachedContext.marker = 'detached';
                """)
            ctx.sweepDOMWrappers()
            ctx.owner.collectGarbage()
            XCTAssertEqual(evaluate(ctx, """
                const rediscovered = detachedContext.canvas;
                detachedContext = null;
                const fromDocument = document.getElementById('connected').getContext('2d');
                const fromContainer = container.firstChild.getContext('2d');
                [fromDocument.marker, fromContainer.marker, rediscovered.getContext('2d').marker].join('|')
                """), "connected|tree|detached")
        }
    }

    func testGradientIdentityStopsAndPaintCommands() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const canvas = document.createElement('canvas');
                const paint = canvas.getContext('2d');
                paint.translate(50, 60);
                const gradient = paint.createLinearGradient(0, 1, 10, 2);
                gradient.addColorStop(1, 'blue');
                gradient.addColorStop(0, 'red');
                paint.resetTransform();
                paint.fillStyle = gradient;
                paint.save();
                paint.fillStyle = 'red';
                gradient.addColorStop(0.5, 'green');
                gradient.addColorStop(0.5, 'blue');
                paint.restore();
                const restored = paint.fillStyle === gradient;
                paint.fillRect(0, 0, 10, 8);
                paint.beginPath();
                paint.rect(0, 0, 10, 8);
                paint.fill();
                paint.strokeStyle = gradient;
                paint.stroke();
                paint.strokeText('gradient', 1, 6);
                const identical = paint.strokeStyle === paint.fillStyle;
                canvas.width = canvas.width;
                [gradient instanceof CanvasGradient, restored, identical, paint.fillStyle, paint.strokeStyle].join('|')
                """), "true|true|true|#000000|#000000")
            let gradients = host.commands.compactMap { command -> JustCanvasGradient? in
                switch command {
                case .fillStyleGradient(let gradient), .strokeStyleGradient(let gradient): gradient
                default: nil
                }
            }
            XCTAssertEqual(gradients.count, 3)
            guard let before = gradients.first, let after = gradients.dropFirst().first else { return }
            guard case .linear(let x0, let y0, let x1, let y1) = after.kind else {
                return XCTFail("The original gradient geometry did not reach the host")
            }
            XCTAssertEqual([x0, y0, x1, y1], [0, 1, 10, 2])
            XCTAssertEqual(before.stops.map(\.offset), [0, 1])
            XCTAssertEqual(after.stops.map(\.offset), [0, 0.5, 0.5, 1])
            XCTAssertEqual(after.stops.map(\.color), ["#ff0000", "#008000", "#0000ff", "#0000ff"])
        }
    }

    func testGradientConversionAndCrossCanvasStyles() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const first = document.createElement('canvas').getContext('2d');
                const context = document.createElement('canvas').getContext('2d');
                const reason = call => { try { call(); return '-'; } catch (error) { return error.name; } };
                const radial = first.createRadialGradient(1, 2, 0, 3, 4, 5);
                const conic = first.createConicGradient(0.25, 3, 4);
                radial.addColorStop(0, 'blue');
                context.fillStyle = radial;
                context.fillStyle = 'invalid';
                context.strokeStyle = conic;
                [
                    context.fillStyle === radial && context.strokeStyle === conic,
                    reason(() => new CanvasGradient()),
                    reason(() => first.createLinearGradient(0, 1)),
                    reason(() => first.createLinearGradient(0, 1, Infinity, 2)),
                    reason(() => first.createConicGradient(NaN, 0, 0)),
                    reason(() => first.createRadialGradient(0, 0, -1, 1, 1, 2)),
                    reason(() => radial.addColorStop(-0.01, 'blue')),
                    reason(() => radial.addColorStop(1.01, 'blue')),
                    reason(() => radial.addColorStop(NaN, 'blue')),
                    reason(() => radial.addColorStop(0.5, 'invalid')),
                    reason(() => CanvasGradient.prototype.addColorStop.call({}, 0, 'blue'))
                ].join('|')
                """), "true|TypeError|TypeError|TypeError|TypeError|IndexSizeError|IndexSizeError|IndexSizeError|TypeError|SyntaxError|TypeError")
            guard host.commands.count == 2,
                  case .fillStyleGradient(let fill) = host.commands[0],
                  case .strokeStyleGradient(let stroke) = host.commands[1],
                  case .radial(let x0, let y0, let r0, let x1, let y1, let r1) = fill.kind,
                  case .conic(let angle, let x, let y) = stroke.kind else {
                return XCTFail("Gradient style kinds did not reach the native host")
            }
            XCTAssertEqual([x0, y0, r0, x1, y1, r1], [1, 2, 0, 3, 4, 5])
            XCTAssertEqual([angle, x, y], [0.25, 3, 4])
            XCTAssertTrue(stroke.stops.isEmpty)
        }
    }

    func testTextMetricsAndSavedTextState() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const drawing = document.createElement('canvas').getContext('2d');
                drawing.font = 'bold 18px serif';
                drawing.textAlign = 'center';
                drawing.textBaseline = 'middle';
                drawing.direction = 'rtl';
                drawing.save();
                drawing.textAlign = 'right';
                drawing.textBaseline = 'bottom';
                drawing.direction = 'ltr';
                drawing.restore();
                drawing.font = 'invalid font';
                drawing.textBaseline = 'invalid';
                const m = drawing.measureText('Court');
                drawing.fillText('Court', 7, 9, 20);
                drawing.strokeText('Court', 7, 9);
                drawing.fillText('ignored', 0, Infinity);
                drawing.fillText('ignored', 0, 0, 0);
                [drawing.font, drawing.textAlign, drawing.textBaseline, drawing.direction,
                 m instanceof TextMetrics, m.width, m.actualBoundingBoxAscent, m.ideographicBaseline].join('|')
                """), "bold 18px serif|center|middle|rtl|true|28|8|-3")
            XCTAssertEqual(host.measuredStyle?.alignment, "center")
            XCTAssertEqual(host.measuredStyle?.direction, "rtl")
            let painted = host.commands.compactMap { command -> String? in
                guard case .paintText(let text, let x, let y, let maxWidth, let stroke) = command else { return nil }
                return "\(text) \(x) \(y) \(maxWidth ?? 0) \(stroke)"
            }
            XCTAssertEqual(painted, ["Court 7.0 9.0 20.0 false", "Court 7.0 9.0 0.0 true"])
        }
    }

    func testProceduralCanvasTextureReadbackUsesIts2DBitmap() {
        withPage { ctx, host in
            _ = evaluate(ctx, """
                const source = document.createElement('canvas');
                const copied = document.createElement('canvas');
                source.width = source.height = copied.width = copied.height = 1;
                const paint = source.getContext('2d');
                paint.fillStyle = 'red';
                paint.fillRect(0, 0, 1, 1);
                copied.getContext('2d').drawImage(source, 0, 0);
                """)
            for name in ["source", "copied"] {
                let value = ctx.eval(source: name, filename: "canvas-texture.js")
                defer { ctx.release(value) }
                let node = ctx.hostNode(value)!
                XCTAssertEqual(ctx.canvasTexturePixels(node, width: 1, height: 1), [255, 0, 0, 255])
            }
            XCTAssertEqual(host.pixelRect?.x, 0)
            XCTAssertEqual(host.pixelRect?.y, 0)
            XCTAssertEqual(host.pixelRect?.width, 1)
            XCTAssertEqual(host.pixelRect?.height, 1)
        }
    }

    func testDrawImageOverloadsAndCanvasOriginCleanState() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const source = document.createElement('canvas');
                const target = document.createElement('canvas');
                const original = source.getContext('2d'), drawing = target.getContext('2d');
                drawing.drawImage(source, 1, 2);
                drawing.drawImage(source, 3, 4, 5, 6);
                drawing.drawImage(source, 1, 2, 3, 4, 5, 6, 7, 8);
                drawing.drawImage(source, NaN, 0);
                let errors = [];
                try { drawing.drawImage(document.body, 0, 0); } catch (e) { errors.push(e.name); }
                const previousWidth = source.width;
                source.width = 0;
                try { drawing.drawImage(source, 0, 0); } catch (e) { errors.push(e.name); }
                source.width = previousWidth;
                original.save();
                original.drawImage(document.createElement('img'), 0, 0);
                original.restore();
                drawing.drawImage(source, 0, 0);
                try { drawing.getImageData(0, 0, 1, 1); } catch (e) { errors.push(e.name); }
                try { target.toDataURL(); } catch (e) { errors.push(e.name); }
                target.width = target.width;
                errors.push(target.toDataURL().startsWith('data:image/png'));
                errors.join('|')
                """), "TypeError|InvalidStateError|SecurityError|SecurityError|true")
            XCTAssertEqual(host.imageCoordinates, [[1,2], [3,4,5,6], [1,2,3,4,5,6,7,8], [0,0], [0,0]])
        }
    }

    func testPathCommandSequenceAndInvalidCoordinates() {
        withPage { ctx, host in
            let result = evaluate(ctx, """
                const p=document.createElement('canvas').getContext('2d');
                p.beginPath(); p.moveTo(1,2); p.lineTo(3,4);
                p.quadraticCurveTo(2,3,4,5); p.bezierCurveTo(0,1,2,3,4,5);
                p.arc(3,3,2,0,Math.PI,true); p.closePath(); p.fill('evenodd'); p.stroke();
                p.lineTo(Infinity,0); let reason='';
                try {p.arc(0,0,-1,0,1)} catch (e) {reason=e.name}
                reason
                """)
            XCTAssertEqual(result, "IndexSizeError")
            let paths = host.commands.compactMap { command -> JustCanvasPathCommand? in
                guard case .path(let path, _) = command else { return nil }
                return path
            }
            XCTAssertEqual(paths, [.begin,.moveTo,.lineTo,.quadraticCurveTo,.bezierCurveTo,.arc,.close,.fillEvenOdd,.stroke])
        }
    }

    func testRoundRectRadiusExpansionAndRejection() {
        withPage { ctx, host in
            let result = evaluate(ctx, """
                const p = document.createElement('canvas').getContext('2d');
                p.roundRect(1,2,30,40);
                p.roundRect(1,2,-30,40,7);
                p.roundRect(1,2,30,-40,{x:4,y:5});
                p.roundRect(1,2,30,40,[2,3]);
                p.roundRect(1,2,30,40,[1,{x:2,y:3},4]);
                p.roundRect(1,2,30,40,[1,2,3,4]);
                let calls = 0;
                p.roundRect(Infinity,2,30,40,{get x(){calls++; return 4}});
                p.roundRect(1,2,30,40,[NaN,-1]);
                p.roundRect(1,2,30,40,{x:2,y:Infinity});
                const errors = [[], [1,2,3,4,5], -2, {x:2,y:-1}, [-1,Infinity]].map(r => {
                    try {p.roundRect(1,2,30,40,r); return 'none'} catch (e) {return e.name}
                });
                [p.roundRect.length, calls, ...errors].join('|')
                """)
            XCTAssertEqual(result, "4|1|RangeError|RangeError|RangeError|RangeError|RangeError")
            let paths = host.commands.compactMap { command -> [Double]? in
                guard case .path(.roundRect, let coordinates) = command else { return nil }
                return coordinates
            }
            XCTAssertEqual(paths, [
                [1, 2, 30, 40, 0, 0, 0, 0, 0, 0, 0, 0],
                [1, 2, -30, 40, 7, 7, 7, 7, 7, 7, 7, 7],
                [1, 2, 30, -40, 4, 5, 4, 5, 4, 5, 4, 5],
                [1, 2, 30, 40, 2, 2, 3, 3, 2, 2, 3, 3],
                [1, 2, 30, 40, 1, 1, 2, 3, 4, 4, 2, 3],
                [1, 2, 30, 40, 1, 1, 2, 2, 3, 3, 4, 4],
            ])
        }
    }

    func testRoundRectIteratorConvertsInOrderAndClosesOnThrow() {
        withPage { ctx, host in
            let result = evaluate(ctx, """
                const p = document.createElement('canvas').getContext('2d');
                const seen = [], error = new Error('radius');
                const radii = { get [Symbol.iterator]() {
                    seen.push('iterator');
                    return function () {
                        let i = 0;
                        return {
                            next() {
                                const current = ++i;
                                seen.push('next'+current);
                                return {value: {get x() {
                                    seen.push('x'+current);
                                    if (current === 2) throw error;
                                    return 1;
                                }}};
                            },
                            return() { seen.push('closed'); throw new Error('close'); }
                        };
                    };
                }};
                try {p.roundRect(0,0,8,8,radii)} catch (e) {seen.push(e === error);}
                seen.join(',')
                """)
            XCTAssertEqual(result, "iterator,next1,x1,next2,x2,closed,true")
            XCTAssertTrue(host.commands.isEmpty)
        }
    }

    func testCanvasContextCapabilityAndBrand() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const canvas = document.createElement('canvas');
                const webgl = canvas.getContext('webgl');
                const gl2 = canvas.getContext('webgl2');
                const context = canvas.getContext('2d');
                [canvas instanceof HTMLCanvasElement, canvas.width, canvas.height, webgl === null, gl2 === null,
                 context instanceof CanvasRenderingContext2D, context.canvas === canvas, context === canvas.getContext('2d'),
                 canvas.getContext('bitmaprenderer') === null, 'getContext' in document.createElement('div')].join('|')
                """), "true|300|150|true|true|true|true|true|true|false")
            XCTAssertEqual(evaluate(ctx, """
                (function() { try { HTMLCanvasElement.prototype.getContext.call(document.body, '2d'); }
                  catch (error) { return error.name; } })()
                """), "TypeError")
            XCTAssertTrue(host.commands.isEmpty)
            ctx.canvasHost = nil
            XCTAssertEqual(evaluate(ctx, "String(document.createElement('canvas').getContext('2d'))"), "null")
        }
    }

    func testCanvasModeSelectionPreserves2DAndRoutesResizeAndExport() {
        withPage { ctx, canvasHost in
            let gl = CanvasGLTestHost()
            ctx.canvasWebGLHost = gl
            XCTAssertEqual(evaluate(ctx, """
                const plain = document.createElement('canvas');
                const ordinary = plain.getContext('2d');
                const ok = document.createElement('canvas');
                const unavailable = document.createElement('canvas');
                unavailable.id = 'unavailable';
                const failure = unavailable.getContext('webgl') === null;
                const fallback = unavailable.getContext('2d') instanceof CanvasRenderingContext2D;
                let nestedRetry;
                const graphics = ok.getContext('webgl', {
                    get alpha() { nestedRetry = ok.getContext('2d'); return true; }
                });
                ok.width = ok.width;
                [ordinary instanceof CanvasRenderingContext2D, plain.getContext('webgl') === null,
                 plain.toDataURL(), failure, fallback, nestedRetry === null,
                 graphics === ok.getContext('experimental-webgl'), ok.getContext('2d') === null, ok.toDataURL()].join('|')
                """), "true|true|data:image/png;base64,bitmap|true|true|true|true|true|data:image/png;base64,gl")
            XCTAssertEqual(gl.resizes, 1)
            XCTAssertTrue(canvasHost.commands.isEmpty)
        }
    }

    func testBufferSourceBorrowingUsesLiveViewRange() {
        withPage { ctx, _ in
            let windowed = ctx.eval(source: """
                const backing = new Uint8Array([211, 0, 0, 211]);
                backing.subarray(1, 3)
                """, filename: "canvas-buffer-view.js")
            defer { ctx.release(windowed) }
            XCTAssertEqual(ctx.withBufferSourceBytes(windowed) { bytes, _ in Array(bytes) }, [0, 0])
            let written = ctx.withMutableBufferViewBytes(windowed) { bytes, kind in
                XCTAssertEqual(kind, .uint8)
                bytes.copyBytes(from: [UInt8(7), UInt8(8)])
                return bytes.count
            }
            XCTAssertEqual(written, 2)
            XCTAssertEqual(evaluate(ctx, "Array.from(backing).join()"), "211,7,8,211")
            let detached = ctx.eval(source: """
                const buffer = new ArrayBuffer(4);
                const view = new DataView(buffer, 1, 2);
                buffer.transfer();
                view
                """, filename: "canvas-detached-view.js")
            defer { ctx.release(detached) }
            XCTAssertNil(ctx.withBufferSourceBytes(detached) { bytes, _ in bytes.count })
            XCTAssertNil(ctx.withMutableBufferViewBytes(detached) { bytes, _ in bytes.count })
        }
    }

    func testLiveStateResetPixelsAndExport() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const canvas = document.createElement('canvas');
                const context = canvas.getContext('2d');
                context.fillStyle = 'red';
                context.lineWidth = 2;
                context.save();
                context.globalAlpha = 0.5;
                context.fillRect(1, 2, 3, 4);
                context.restore();
                context.fillStyle = 'invalid';
                const bytes = context.getImageData(4, 5, -1, 1);
                const dataURL = canvas.toDataURL();
                const alpha = context.globalAlpha;
                const color = context.fillStyle;
                canvas.width = canvas.width;
                canvas.height = 0;
                [alpha, color, bytes instanceof ImageData, bytes.data instanceof Uint8ClampedArray,
                 bytes.width, bytes.height, bytes.data.join(), dataURL, context.fillStyle, context.lineWidth,
                 canvas.toDataURL(), canvas.getContext('2d') === context].join('|')
                """), "1|#ff0000|true|true|1|1|255,0,0,255|data:image/png;base64,bitmap|#000000|1|data:,|true")
            XCTAssertEqual(host.pixelRect?.x, 3)
            XCTAssertEqual(host.pixelRect?.y, 5)
            XCTAssertEqual(host.pixelRect?.width, 1)
            XCTAssertEqual(host.pixelRect?.height, 1)
            XCTAssertEqual(host.commands.count, 8)
            if case .fillRect(let rect) = host.commands[4] {
                XCTAssertEqual(rect, JustLayoutRect(x: 1, y: 2, width: 3, height: 4))
            } else { XCTFail("fillRect did not reach the renderer") }
        }
    }

    func testTransformOrderCopiesValidationAndSaveRestore() {
        withPage { ctx, host in
            XCTAssertEqual(evaluate(ctx, """
                const canvas = document.createElement('canvas');
                const context = canvas.getContext('2d');
                const initial = context.getTransform();
                const values = () => {
                    const m = context.getTransform();
                    return [m.a, m.b, m.c, m.d, m.e, m.f].join(',');
                };
                context.setTransform('2', 0, 0, 3, 4, 5);
                context.transform(0, 1, -1, 0, 1, 2);
                const product = values();
                const copy = context.getTransform();
                copy.e = 99;
                context.save();
                context.translate(2, 3);
                context.scale(2, 4);
                const changed = values();
                context.restore();
                const restored = values();
                context.setTransform({ a: 2, m11: 2, m12: 3, c: 4, d: 5, m41: 6, f: 7 });
                const object = values();
                context.setTransform(1, 0, 0, Infinity, 40, 50);
                context.transform(NaN, 0, 0, 1, 0, 0);
                let conflict, arity;
                try { context.setTransform({ e: 1, m41: 2 }); } catch (error) { conflict = error.name; }
                try { context.setTransform(1, 2); } catch (error) { arity = error.name; }
                const unchanged = values();
                context.globalAlpha = 0.25;
                context.resetTransform();
                const reset = context.getTransform().isIdentity && context.globalAlpha === 0.25;
                context.rotate(Math.PI / 2);
                const r = context.getTransform();
                const rotated = Math.abs(r.a) < 1e-10 && r.b === 1 && r.c === -1;
                context.setTransform();
                const defaulted = context.getTransform().isIdentity;
                context.setTransform(r);
                const roundTrip = context.getTransform().b === 1;
                canvas.width = canvas.width;
                [initial instanceof DOMMatrix, initial.isIdentity, product, changed, restored, object, unchanged,
                 conflict, arity, reset, rotated, defaulted, roundTrip, copy.e,
                 context.getTransform().isIdentity, context.globalAlpha].join('|')
                """), "true|true|0,3,-2,0,6,11|0,6,-8,0,0,17|0,3,-2,0,6,11|2,3,4,5,6,7|2,3,4,5,6,7|TypeError|TypeError|true|true|true|true|99|true|1")
            let replaced = host.commands.compactMap { command -> JustCanvasTransform? in
                if case .setTransform(let matrix) = command { return matrix }
                return nil
            }
            XCTAssertEqual(Array(replaced.prefix(4)), [
                .init(a: 2, b: 0, c: 0, d: 3, e: 4, f: 5),
                .init(a: 2, b: 3, c: 4, d: 5, e: 6, f: 7),
                .identity,
                .identity,
            ])
            XCTAssertEqual(replaced.count, 5)
            XCTAssertEqual(replaced.last?.b, 1)
            XCTAssertTrue(host.commands.contains { if case .transform = $0 { return true }; return false })
        }
    }

    private func withPage(_ check: (JustContext, CanvasTestHost) -> Void) {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let rt = JustRuntime(options: options)
        defer { rt.teardown() }
        let ctx = rt.newContext()
        let doc = FakeNode.document()
        let host = CanvasTestHost()
        ctx.attachDocument(doc)
        ctx.canvasHost = host
        withExtendedLifetime(doc) { check(ctx, host) }
    }

    private func evaluate(_ ctx: JustContext, _ source: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let value = ctx.eval(source: source, filename: "canvas-test.js")
        defer { ctx.release(value) }
        if ctx.hasException {
            let error = ctx.takeException()
            defer { ctx.release(error) }
            XCTFail(ctx.errorText(error) ?? "canvas test threw", file: file, line: line)
        }
        return ctx.string(of: value) ?? ""
    }
}
