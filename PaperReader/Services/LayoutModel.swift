import CoreML
import CoreGraphics
import Foundation

/// One detected layout region in **rendered-page pixel space** (origin top-left,
/// same convention as the `diag_assemble` prototype's `LayoutBox`).
struct LayoutRegion {
    let label: String        // canonical Docling label, e.g. "Text", "Section-header"
    let confidence: Double
    let l: CGFloat
    let t: CGFloat
    let r: CGFloat
    let b: CGFloat
}

/// On-device document-layout detector wrapping the converted `HeronLayout` CoreML
/// model (docling-layout-heron, RT-DETR v2, apache-2.0).
///
/// Contract mirrors the validated prototype pipeline exactly:
///   input  : a CGImage of the rendered page (any size; resized to 640×640 here)
///   output : raw regions in the page image's pixel space — NO thresholding beyond
///            the confidence floor, NO header/footer dropping. The assembly layer
///            (PDFReflowEngine) owns "what to keep, how to order", just like the
///            prototype's Swift side did.
///
/// The model emits `logits (1,300,17)` and `pred_boxes (1,300,4)` (cxcywh, [0,1]);
/// postprocessing is sigmoid → per-query argmax → threshold → cxcywh→xyxy scaled to
/// the page pixel size → canonical label. This matches the Python parity check that
/// showed exact agreement with the PyTorch model (max|Δbox|=0px).
final class LayoutModel {

    static let shared = LayoutModel()

    /// Raw model class index (argmax over 17 classes) → canonical Docling label.
    /// Equivalent to LayoutPredictor's `shifted_canonical_categories()[i+1]`
    /// (the +1 there only reserves index 0 for "Background"), so these strings
    /// match `layout_boxes.json` and the prototype's label routing verbatim.
    static let labels: [String] = [
        "Caption",            // 0
        "Footnote",           // 1
        "Formula",            // 2
        "List-item",          // 3
        "Page-footer",        // 4
        "Page-header",        // 5
        "Picture",            // 6
        "Section-header",     // 7
        "Table",              // 8
        "Text",               // 9
        "Title",              // 10
        "Document Index",     // 11
        "Code",               // 12
        "Checkbox-Selected",  // 13
        "Checkbox-Unselected",// 14
        "Form",               // 15
        "Key-Value Region",   // 16
    ]

    static let inputSize = 640
    static let confidenceFloor: Double = 0.55

    private let model: MLModel?

    private init() {
        // Xcode compiles the bundled HeronLayout.mlpackage to HeronLayout.mlmodelc.
        // Test seam: a CLI reproduction driver (no app bundle) can point at a
        // compiled .mlmodelc via HERON_MLMODELC_PATH. Never set on device.
        let url: URL?
        if let bundleURL = Bundle.main.url(forResource: "HeronLayout", withExtension: "mlmodelc") {
            url = bundleURL
        } else if let envPath = ProcessInfo.processInfo.environment["HERON_MLMODELC_PATH"] {
            url = URL(fileURLWithPath: envPath)
        } else {
            url = nil
        }
        guard let url else {
            self.model = nil
            return
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.model = try? MLModel(contentsOf: url, configuration: config)
    }

    var isAvailable: Bool { model != nil }

    /// Detect layout regions on a rendered page image. Returns `nil` if the model
    /// is unavailable or inference fails, so the caller can fall back to geometry.
    /// Regions are filtered to `>= confidenceFloor` but otherwise raw.
    func detect(pageImage cgImage: CGImage) -> [LayoutRegion]? {
        guard let model else { return nil }
        let pageW = CGFloat(cgImage.width)
        let pageH = CGFloat(cgImage.height)
        guard pageW > 0, pageH > 0 else { return nil }

        guard let pixelBuffer = Self.makeSquarePixelBuffer(from: cgImage, side: Self.inputSize) else {
            return nil
        }

        let input: MLFeatureProvider
        do {
            input = try MLDictionaryFeatureProvider(dictionary: [
                "image": MLFeatureValue(pixelBuffer: pixelBuffer)
            ])
        } catch {
            return nil
        }

        guard let out = try? model.prediction(from: input),
              let logits = out.featureValue(for: "logits")?.multiArrayValue,
              let boxes = out.featureValue(for: "pred_boxes")?.multiArrayValue
        else { return nil }

        return Self.postprocess(logits: logits, boxes: boxes, pageW: pageW, pageH: pageH)
    }

    // MARK: - Postprocessing

    /// logits: shape (1, 300, 17); boxes: shape (1, 300, 4) cxcywh normalized.
    static func postprocess(logits: MLMultiArray, boxes: MLMultiArray,
                            pageW: CGFloat, pageH: CGFloat) -> [LayoutRegion] {
        let numQueries = logits.shape[1].intValue
        let numClasses = logits.shape[2].intValue
        guard numClasses == labels.count, boxes.shape[1].intValue == numQueries else { return [] }

        // Strides for fast flat indexing (avoids per-element NSNumber subscripting).
        let lStrideQ = logits.strides[1].intValue
        let lStrideC = logits.strides[2].intValue
        let bStrideQ = boxes.strides[1].intValue
        let bStrideC = boxes.strides[2].intValue

        let lPtr = logits.dataPointer.bindMemory(to: Float32.self, capacity: logits.count)
        let bPtr = boxes.dataPointer.bindMemory(to: Float32.self, capacity: boxes.count)

        var out: [LayoutRegion] = []
        out.reserveCapacity(32)

        for q in 0..<numQueries {
            let lBase = q * lStrideQ
            // argmax over classes on the raw logit (sigmoid is monotonic, so argmax
            // of logit == argmax of score; compute the sigmoid only for the winner).
            var bestC = 0
            var bestLogit = -Float.greatestFiniteMagnitude
            for c in 0..<numClasses {
                let v = lPtr[lBase + c * lStrideC]
                if v > bestLogit { bestLogit = v; bestC = c }
            }
            let score = 1.0 / (1.0 + exp(-Double(bestLogit)))
            if score < confidenceFloor { continue }

            let bBase = q * bStrideQ
            let cx = CGFloat(bPtr[bBase + 0 * bStrideC])
            let cy = CGFloat(bPtr[bBase + 1 * bStrideC])
            let bw = CGFloat(bPtr[bBase + 2 * bStrideC])
            let bh = CGFloat(bPtr[bBase + 3 * bStrideC])

            let l = (cx - bw / 2) * pageW
            let t = (cy - bh / 2) * pageH
            let r = (cx + bw / 2) * pageW
            let b = (cy + bh / 2) * pageH

            out.append(LayoutRegion(label: labels[bestC], confidence: score,
                                    l: l, t: t, r: r, b: b))
        }
        out.sort { $0.confidence > $1.confidence }
        // NOTE: region-overlap NMS was evaluated here and removed. Over the 25-paper
        // corpus RT-DETR never emitted true near-duplicate boxes (IoU>0.55 never
        // fired → a safe IoU NMS was a verified no-op), and the only variant that
        // changed any output (a containment>0.80 rule) silently dropped text-bearing
        // sub-boxes, losing chars in 4 files. The assembly layer owns keep/order, so
        // raw confidence-sorted regions are returned unfiltered here.
        return out
    }

    // MARK: - Image preprocessing

    /// Render `cgImage` into a `side`×`side` 32BGRA CVPixelBuffer (CoreML extracts
    /// RGB per the ImageType color layout). Non-square inputs are stretched to fill,
    /// matching the training/parity preprocessing (PIL `resize((640,640))`, no
    /// aspect-preserving pad).
    static func makeSquarePixelBuffer(from cgImage: CGImage, side: Int) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, side, side,
                                         kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary, &pb)
        guard status == kCVReturnSuccess, let buffer = pb else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: base,
            width: side, height: side,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return buffer
    }
}
