import AppKit
import ImageIO
import UniformTypeIdentifiers

@main struct LessonCheck {
    static func require(_ ok: @autoclosure () -> Bool, _ message: String) throws {
        if !ok() { throw ReadingError("CHECK FAILED: " + message) }
    }
    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        let url = URL(fileURLWithPath: arguments[1])
        let local = LocalModel(modelURL: URL(fileURLWithPath: arguments[2]))
        defer { local.shutdown() }
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        var passages = try await PageOCR.read(image)
        try require(passages.count > 8, "OCR should find the lesson")
        try require(passages.contains { $0.source.contains("cart") }, "OCR should read the example")
        try require(!passages.contains { $0.source.contains("Known quantities") && $0.source.contains("result tells") },
                    "Headings in separate columns must be separate passages")
        let lines = passages.flatMap(\.lines)
        for (i, line) in lines.enumerated() {
            for other in lines.dropFirst(i + 1) {
                let overlap = line.box.intersection(other.box)
                if overlap.isNull { continue }
                let portion = overlap.width * overlap.height / max(line.box.width*line.box.height, other.box.width*other.box.height)
                try require(portion < 0.78, "A recognized line may only be painted once")
            }
        }
        let pending = passages.filter { !$0.keepPixels && $0.chinese == nil }
        print("OCR:", passages.count, "passages;", pending.count, "to translate")
        try await PageTranslator.translate(pending, local: local) { id, translated in
            let index = passages.firstIndex { $0.id == id }!
            passages[index].chinese = translated
        }
        try require(pending.allSatisfy { p in passages.first(where: { $0.id == p.id })?.chinese != nil },
                    "Translate every prose passage")
        let chinese = passages.compactMap(\.chinese).joined(separator: "\n")
        try require(chinese.contains("加速度") && chinese.contains("合力"), "Use consistent technical terms")
        let size = CGSize(width: image.width, height: image.height)
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        let before = Data(bytes: ctx.data!, count: ctx.bytesPerRow * image.height)
        let palette = PagePalette(image)!
        for passage in passages {
            guard !passage.keepPixels, let translation = passage.chinese, translation != passage.source else { continue }
            for line in PagePainter.lines(for: passage, translation: translation, size: size, palette: palette) { line.draw(in: ctx) }
        }
        let after = Data(bytes: ctx.data!, count: before.count)
        func samePixels(x: Range<Int>, y: Range<Int>) -> Bool {
            y.allSatisfy { row in
                let start = (image.height - 1 - row) * ctx.bytesPerRow + x.lowerBound * 4
                let range = start..<(start + x.count * 4)
                return before[range] == after[range]
            }
        }
        try require(before != after, "Draw real translated glyphs")
        try require(samePixels(x: 195..<330, y: 163..<235), "Keep the cart diagram pixel-identical")
        try require(samePixels(x: 90..<195, y: 306..<339), "Keep the displayed equation pixel-identical")
        try require(samePixels(x: 743..<1298, y: 208..<213), "Keep the table rule pixel-identical")
        try require(samePixels(x: 1024..<1052, y: 104..<126), "Keep the numeric table cell pixel-identical")
        try require(chinese.contains("m/s²"), "Keep the printed acceleration unit in textual explanations")
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[3]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        try require(CGImageDestinationFinalize(dest), "Write the rendered fixture")
        let excerpts = passages.map { Excerpt(number: $0.id, source: $0.source, chinese: $0.chinese) }
        let context = Evidence.context(excerpts, focus: nil)
        let steps = try await local.explain(context, focus: nil)
        try require(steps.count >= 3, "Produce a linked study guide with verified source quotes")
        for step in steps { print(Evidence.titles[step.index], step.text, "←", step.evidence!.number) }
        try require(steps.first(where: { $0.index == 0 })?.evidence?.text.contains("2") == true, "Conditions should point to the values, not the subject heading")
        try require(steps.first(where: { $0.index == 1 })?.text.contains("牛顿") == true, "Name the method that links the force to acceleration")
        try require(steps.first(where: { $0.index == 4 })?.text.contains("速度") == true, "Carry acceleration forward to the velocity calculation")
        let signal = Excerpt(number: 1, source: "The Fourier transform represents a signal by its frequency components.",
                             chinese: "傅里叶变换用频率分量表示信号。")
        let terms = try await local.terms([signal], excluding: [])
        try require(!terms.isEmpty && terms.allSatisfy { signal.source.localizedCaseInsensitiveContains($0.english) },
                    "Explain terms from a second subject and verify each original against its source")
        print("Contextual terms:", terms.map(\.chinese).joined(separator: "、"))
        print("PASS native OCR, translation, protected artwork and cited analysis:", steps.count, "steps")
    }
}
