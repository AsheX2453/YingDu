import AppKit
import CoreText

struct FittedLine { let text: String; let rect: CGRect; let font: NSFont }

enum Typesetting {
    static func fit(_ text: String, into rects: [CGRect], bold: Bool) -> [FittedLine] {
        guard let height = rects.map(\.height).min(), height > 0 else { return [] }
        let original = text as NSString
        func arrange(_ pointSize: CGFloat, balanced: Bool) -> ([FittedLine], Int) {
            let font = NSFont(name: bold ? "PingFangSC-Semibold" : "PingFangSC-Regular", size: pointSize)
                ?? NSFont.systemFont(ofSize: pointSize, weight: bold ? .semibold : .regular)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            let setter = CTTypesetterCreateWithAttributedString(attr)
            let capacity = rects.reduce(0) { $0 + $1.width }
            let ratio = balanced ? min(1, attr.size().width / max(1, capacity) * 1.06) : 1
            var offset = 0, result: [FittedLine] = []
            for (i, rect) in rects.enumerated() {
                let width = max(0, rect.width - 0.5) * (i == rects.count - 1 ? 1 : ratio)
                var count = offset < original.length ? CTTypesetterSuggestLineBreak(setter, offset, width) : 0
                if count > 0 {
                    let line = CTTypesetterCreateLine(setter, CFRange(location: offset, length: count))
                    if CTLineGetTypographicBounds(line, nil, nil, nil) > rect.width + 0.01 {
                        count = CTTypesetterSuggestClusterBreak(setter, offset, width)
                    }
                }
                let part = original.substring(with: NSRange(location: offset, length: count))
                result.append(FittedLine(text: part, rect: rect, font: font))
                offset += count
            }
            return (result, offset)
        }
        let upper = max(1, height * 0.90)
        var low = min(upper, max(5, min(9, height * 0.60))), high = upper
        let largest = arrange(high, balanced: true)
        if largest.1 == original.length { return largest.0 }
        for _ in 0..<8 {
            let middle = (low + high) / 2
            if arrange(middle, balanced: false).1 == original.length { low = middle } else { high = middle }
        }
        var (result, offset) = arrange(low, balanced: false)
        if offset < original.length, let last = result.popLast() {
            var tail = last.text
            while !tail.isEmpty && ((tail + "…") as NSString).size(withAttributes: [.font: last.font]).width > last.rect.width {
                tail.removeLast()
            }
            result.append(FittedLine(text: tail + "…", rect: last.rect, font: last.font))
        }
        return result
    }
}

struct LineInk {
    let paper: CGColor
    let letters: CGColor

    static let standard = LineInk(paper: CGColor(gray: 1, alpha: 1), letters: CGColor(gray: 0.1, alpha: 1))
}

final class PagePalette {
    private let bitmap: CGContext
    init?(_ image: CGImage) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        self.bitmap = bitmap
    }

    func ink(in normalized: CGRect) -> LineInk {
        let w = bitmap.width, h = bitmap.height
        guard let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return .standard }
        let box = PageGeometry.rect(normalized, in: CGSize(width: w, height: h))
        let x0 = max(0, Int(floor(box.minX))), x1 = min(w, Int(ceil(box.maxX)))
        let y0 = max(0, h - Int(ceil(box.maxY))), y1 = min(h, h - Int(floor(box.minY)))
        guard x0 < x1, y0 < y1 else { return .standard }
        struct Bucket {
            var count = 0, red = 0, green = 0, blue = 0
            var rgb: [Double] { [red, green, blue].map { Double($0) / Double(max(1, count) * 255) } }
        }
        var colors = [Int: Bucket]()
        for y in stride(from: y0, to: y1, by: max(1, (y1 - y0) / 22)) {
            for x in stride(from: x0, to: x1, by: max(1, (x1 - x0) / 110)) {
                let p = y * bitmap.bytesPerRow + x * 4
                let r = Int(bytes[p]), g = Int(bytes[p+1]), b = Int(bytes[p+2])
                let key = (r >> 4) * 256 + (g >> 4) * 16 + (b >> 4)
                var bucket = colors[key, default: Bucket()]
                bucket.count += 1; bucket.red += r; bucket.green += g; bucket.blue += b
                colors[key] = bucket
            }
        }
        let ranked = colors.values.sorted { $0.count > $1.count }
        guard let background = ranked.first else { return .standard }
        let bg = background.rgb
        func distance(_ color: [Double]) -> Double { zip(color, bg).reduce(0) { $0 + pow($1.0 - $1.1, 2) } }
        let candidate = ranked.prefix(16).filter { $0.count > 1 }.map(\.rgb).max { distance($0) < distance($1) }
        let neutral = bg[0] * 0.213 + bg[1] * 0.715 + bg[2] * 0.072 > 0.55 ? 0.09 : 0.97
        let fg = candidate.flatMap { distance($0) > 0.22 ? $0 : nil } ?? [neutral, neutral, neutral]
        func color(_ rgb: [Double]) -> CGColor { CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1) }
        return LineInk(paper: color(bg), letters: color(fg))
    }
}

struct PaintedLine {
    let layout: FittedLine
    let ink: LineInk
    let erase: CGRect
    func draw(in context: CGContext) {
        let rect = layout.rect
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: erase)
        context.setFillColor(ink.paper)
        context.fill(erase)
        context.clip(to: rect)
        guard !layout.text.isEmpty else { return }
        let label = NSAttributedString(string: layout.text, attributes: [
            .font: layout.font, .foregroundColor: NSColor(cgColor: ink.letters) ?? .labelColor
        ])
        let line = CTLineCreateWithAttributedString(label)
        let inkBox = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.minX, y: rect.midY - inkBox.midY)
        CTLineDraw(line, context)
    }
}

enum PagePainter {
    static func lines(for passage: Passage, translation: String, size: CGSize, palette: PagePalette?) -> [PaintedLine] {
        guard !passage.keepPixels, translation != passage.source else { return [] }
        struct Slot { let rect: CGRect; let erase: CGRect; let ink: LineInk }
        var groups: [[Slot]] = [[]], anchors: [String] = []
        for line in passage.lines {
            let rect = PageGeometry.rect(line.box, in: size)
            let ink = palette?.ink(in: line.box) ?? .standard
            let dx = min(2, rect.height * 0.06), dy = min(3, rect.height * 0.09)
            var start = rect.minX
            func add(until end: CGFloat) {
                guard end - start > 0.4 else { return }
                let slot = CGRect(x: start, y: rect.minY, width: end - start, height: rect.height)
                let left = start <= rect.minX + 0.01 ? dx : 0
                let right = end >= rect.maxX - 0.01 ? dx : 0
                let erase = CGRect(x: start - left, y: rect.minY - dy, width: slot.width + left + right, height: rect.height + 2*dy)
                groups[groups.count - 1].append(Slot(rect: slot, erase: erase, ink: ink))
            }
            for anchor in line.anchors {
                let fixed = PageGeometry.rect(anchor.box, in: size)
                add(until: max(start, fixed.minX - 0.4))
                anchors.append(anchor.text); groups.append([])
                start = min(rect.maxX, fixed.maxX + 0.4)
            }
            add(until: rect.maxX)
        }
        var text = translation[...], parts: [String] = []
        for anchor in anchors {
            // Keep the photographed numbers and symbols in their exact positions. If a translation
            // rearranges anchors, its full text remains available from the passage inspector.
            guard let match = text.range(of: anchor, options: .literal) else { return [] }
            parts.append(String(text[..<match.lowerBound])); text = text[match.upperBound...]
        }
        parts.append(String(text))
        var output: [PaintedLine] = []
        for (part, slots) in zip(parts, groups) {
            let content = part.clean
            if slots.isEmpty && content.matches(#"[\p{L}\d]"#) { return [] }
            let fitted = Typesetting.fit(content, into: slots.map(\.rect), bold: passage.lines.first?.isTitle == true)
            for (item, slot) in zip(fitted, slots) { output.append(PaintedLine(layout: item, ink: slot.ink, erase: slot.erase)) }
        }
        return output
    }
}
