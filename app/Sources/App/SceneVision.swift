import ImageIO
import UIKit
import Vision

/// Local, transient scene cues. Never return a face location or a raw model label.
enum SceneVision {
    // Only ordinary objects and surroundings. No people, attributes, activities,
    // named places, document types, or text extracted from the image.
    private static let allowed = Set("""
        backpack bag handbag suitcase luggage wallet umbrella watch glasses sunglasses eyeglasses
        shoe shoes clothing jacket hat shirt furniture table desk chair sofa couch bed
        shelf bookshelf book books notebook paper pen pencil whiteboard lamp window door wall ceiling
        computer laptop monitor screen keyboard mouse television display camera smartphone phone
        headphones speaker microphone projector cable bottle cup mug glass plate bowl spoon fork
        food fruit vegetable bread sandwich pizza cake coffee tea water kitchen room office classroom
        kitchen_counter living_room dining_room restaurant cafe store shop building architecture
        street road sidewalk pavement bridge parking_lot traffic_light vehicle car bus truck train
        bicycle motorcycle airplane boat tree trees flower plant grass garden forest park mountain
        beach ocean sea river lake sky cloud clouds snow landscape nature outdoors indoors
        """.split(whereSeparator: { $0.isWhitespace }).map { $0.replacingOccurrences(of: "_", with: " ") })

    static func analyze(_ image: UIImage) async -> (faces: Int, largestFace: Double, labels: [String]) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = autoreleasepool { inspect(image) }
                continuation.resume(returning: result)
            }
        }
    }

    /// Whole-frame brightness and a dominant hue, independent of Vision's labels.
    static func appearance(_ image: UIImage) async -> (light: String, color: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let cues = autoreleasepool { sample(image) }
                continuation.resume(returning: cues)
            }
        }
    }

    private static func sample(_ image: UIImage) -> (String, String) {
        let side = 32
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard image.size.width > 0, image.size.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: space, bitmapInfo: format),
              let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return ("", "") }
        defer { withExtendedLifetime(ctx) {} }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))
        ctx.clear(rect)
        ctx.interpolationQuality = .high
        UIGraphicsPushContext(ctx)
        image.draw(in: rect)
        UIGraphicsPopContext()
        ctx.flush()

        var count = 0, luma = 0.0
        var hues = [String: Int]()
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let alpha = Double(pixels[i + 3])
            guard alpha >= 128 else { continue }
            let r = Double(pixels[i]) / alpha
            let g = Double(pixels[i + 1]) / alpha
            let b = Double(pixels[i + 2]) / alpha
            count += 1
            luma += 0.2126 * r + 0.7152 * g + 0.0722 * b
            let high = max(r, g, b), delta = high - min(r, g, b)
            // Ignore shadows and near-neutral surfaces with unstable hue.
            guard high >= 0.30, delta >= 0.18, delta / high >= 0.38 else { continue }
            let sector: Double
            if high == r { sector = (g - b) / delta }
            else if high == g { sector = 2 + (b - r) / delta }
            else { sector = 4 + (r - g) / delta }
            let degrees = (sector < 0 ? sector + 6 : sector) * 60
            let name: String
            switch degrees {
            case 15..<45: name = high < 0.65 ? "brown" : "orange"
            case 45..<70: name = "yellow"
            case 70..<165: name = "green"
            case 165..<195: name = "teal"
            case 195..<255: name = "blue"
            case 255..<300: name = "purple"
            case 300..<345: name = "pink"
            default: name = "red"
            }
            hues[name, default: 0] += 1
        }
        guard count > 0 else { return ("", "") }
        let mean = luma / Double(count)
        let light = mean < 0.20 ? "dark" : mean < 0.38 ? "dim" : mean >= 0.74 ? "bright" : "balanced"
        let ranked = hues.sorted { $0.value > $1.value }
        guard let top = ranked.first, top.value * 5 >= count,
              top.value * 2 >= (ranked.dropFirst().first?.value ?? 0) * 3 else { return (light, "") }
        return (light, top.key)
    }

    private static func inspect(_ image: UIImage) -> (Int, Double, [String]) {
        // Platform.swift maps all eight UIImage orientations, including mirrored selfies.
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        let handler: VNImageRequestHandler
        if let cg = image.cgImage {
            handler = VNImageRequestHandler(cgImage: cg, orientation: orientation)
        } else if let ci = image.ciImage {
            handler = VNImageRequestHandler(ciImage: ci, orientation: orientation)
        } else {
            // Drawing a vector-backed UIImage applies its orientation exactly once.
            let size = image.size
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else {
                return (0, 0, [])
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(1, 2048 / max(size.width, size.height))
            let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let cg = rendered.cgImage else { return (0, 0, []) }
            handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
        }

        // A classification failure must not erase a successful face count.
        let detect = VNDetectFaceRectanglesRequest()
        let classify = VNClassifyImageRequest()
        try? handler.perform([detect])
        try? handler.perform([classify])
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let areas = (detect.results ?? []).compactMap { face -> Double? in
            let box = face.boundingBox.intersection(unit)
            guard !box.isEmpty else { return nil }
            return Double(box.width * box.height)
        }
        let generic: Set<String> = ["indoors", "outdoors", "nature", "landscape", "architecture",
                                    "room", "building", "vehicle", "clothing", "furniture", "food"]
        var labels = [String](), broad = [String]()
        for item in (classify.results ?? []).sorted(by: { $0.confidence > $1.confidence }) {
            guard item.confidence >= 0.5 else { break }
            let label = item.identifier.lowercased().replacingOccurrences(of: "_", with: " ")
            guard allowed.contains(label), !labels.contains(label), !broad.contains(label) else { continue }
            if generic.contains(label) { broad.append(label) } else { labels.append(label) }
            if labels.count == 3 { break }
        }
        return (areas.count, areas.max() ?? 0, Array((labels + broad).prefix(3)))
    }
}
