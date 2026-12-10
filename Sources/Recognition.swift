import Foundation
import NaturalLanguage
import Vision

enum PageOCR {
    private static let unitPage = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func read(_ image: CGImage) async throws -> [Passage] {
        var document = RecognizeDocumentsRequest()
        document.textRecognitionOptions.minimumTextHeightFraction = 0.002
        document.textRecognitionOptions.automaticallyDetectLanguage = true
        document.textRecognitionOptions.customWords = Glossary.terms.map(\.english)
        document.barcodeDetectionOptions.enabled = false
        var groups: [[PageLine]] = []
        var seen: [PageLine] = []
        func consume(_ observations: [RecognizedTextObservation], exclude regions: [CGRect] = []) {
            var paragraph: [PageLine] = []
            func flush() {
                if !paragraph.isEmpty { groups.append(paragraph); paragraph.removeAll(keepingCapacity: true) }
            }
            for observation in observations {
                guard let best = observation.topCandidates(1).first else { continue }
                let box = observation.boundingBox.cgRect.intersection(unitPage)
                let text = best.string.clean
                guard !text.isEmpty, box.width > 0, box.height > 0 else { continue }
                let center = CGPoint(x: box.midX, y: box.midY)
                if regions.contains(where: { $0.contains(center) }) { flush(); continue }
                if seen.contains(where: { previous in
                    let overlap = previous.box.intersection(box)
                    guard !overlap.isNull else { return false }
                    let area = overlap.width * overlap.height
                    let priorArea = previous.box.width * previous.box.height, currentArea = box.width * box.height
                    // Multiple Vision containers can describe the identical row with slightly
                    // different punctuation or whitespace. Draw that physical row exactly once.
                    if area / max(priorArea, currentArea) > 0.76 { return true }
                    let earlier = previous.text.filter { !$0.isWhitespace }
                    let newer = text.filter { !$0.isWhitespace }
                    return area / min(priorArea, currentArea) > 0.86 && (earlier.contains(newer) || newer.contains(earlier))
                }) { flush(); continue }
                let line = PageLine(text: StudyText.unitTypography(text), box: box, isTitle: observation.isTitle,
                                    anchors: inlineAnchors(best, inside: box))
                seen.append(line)
                if StudyText.isVerbatim(text) { flush(); groups.append([line]); continue }
                let pieces = fragments(of: best, line: line, aspect: Double(image.width) / Double(image.height))
                if pieces.count > 1 { flush(); groups += pieces.map { [$0] }; continue }
                if observation.isTitle {
                    flush(); groups.append([line]); continue
                }
                if let last = paragraph.last {
                    let sameRow = abs(last.box.midY - box.midY) < min(last.box.height, box.height) * 0.55
                    let jumpsColumn = box.maxY > last.box.maxY + box.height * 0.4 ||
                        box.maxX < last.box.minX || box.minX > last.box.maxX
                    let verticalGap = last.box.minY - box.maxY
                    if sameRow || jumpsColumn || verticalGap > max(last.box.height, box.height) * 1.15 { flush() }
                }
                paragraph.append(line)
            }
            flush()
        }
        func visit(_ container: DocumentObservation.Container) {
            var reserved: [CGRect] = []
            for table in container.tables {
                for row in table.rows {
                    for cell in row {
                        for part in cell.content.paragraphs { consume(part.lines) }
                        for line in cell.content.text.lines { consume([line]) }
                    }
                }
                if !table.rows.isEmpty { reserved.append(table.boundingRegion.boundingBox.cgRect) }
            }
            for list in container.lists {
                for item in list.items {
                    for part in item.content.paragraphs { consume(part.lines) }
                    consume(item.content.text.lines)
                }
            }
            if let title = container.title { consume(title.lines, exclude: reserved) }
            for part in container.paragraphs { consume(part.lines, exclude: reserved) }
            for line in container.text.lines { consume([line], exclude: reserved) }
        }
        do {
            let results = try await document.perform(on: image)
            for result in results { try Task.checkCancellation(); visit(result.document) }
        } catch is CancellationError { throw CancellationError() }
        catch { /* Dense application interfaces can fail document segmentation. Use line OCR below. */ }
        try Task.checkCancellation()
        if groups.isEmpty {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            request.minimumTextHeightFraction = 0.002
            let results = try await request.perform(on: image)
            for observation in results { consume([observation]) }
        }
        if groups.joined().contains(where: { needsSecondReading($0.text) }) {
            var numbers = RecognizeTextRequest()
            numbers.recognitionLevel = .accurate
            numbers.usesLanguageCorrection = false
            numbers.minimumTextHeightFraction = 0.002
            if let alternatives = try? await numbers.perform(on: image) {
                groups = groups.map { paragraph in paragraph.map {
                    refine($0, alternatives: alternatives)
                } }
            }
        }
        try Task.checkCancellation()
        // Use spatial reading order for independent regions. Multi-line paragraphs and cells are already grouped.
        groups = readingOrder(groups)
        let sample = groups.flatMap { $0 }.filter { !StudyText.isVerbatim($0.text) }.map(\.text).joined(separator: " ")
        let pageLanguage = NLLanguageRecognizer.dominantLanguage(for: String(sample.prefix(5000)))?.rawValue ?? "en"
        return groups.enumerated().map { index, lines in
            let source = StudyText.join(lines.map(\.text))
            let fixed = lines.allSatisfy { StudyText.isVerbatim($0.text) }
            let language = StudyText.language(source, page: pageLanguage)
            var chinese: String?
            if language.hasPrefix("zh") {
                chinese = source.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? source
            }
            return Passage(id: index + 1, lines: lines, source: source, language: language,
                           keepPixels: fixed, chinese: fixed ? source : chinese)
        }
    }

    private static func needsSecondReading(_ text: String) -> Bool {
        text.matches(#"\d\s*(?:[a-zA-Zμµ]+/[a-zA-Zμµ]+[?23²³]|[A-Z][a-z]{2,})"#)
    }

    private static func refine(_ line: PageLine, alternatives: [RecognizedTextObservation]) -> PageLine {
        guard needsSecondReading(line.text) else { return line }
        let matched = alternatives.compactMap { observation -> (CGFloat, RecognizedText)? in
            let intersection = line.box.intersection(observation.boundingBox.cgRect)
            guard !intersection.isNull, let candidate = observation.topCandidates(1).first else { return nil }
            let union = line.box.union(observation.boundingBox.cgRect)
            let score = intersection.width * intersection.height / (union.width * union.height)
            return score > 0.6 ? (score, candidate) : nil
        }.max(by: { $0.0 < $1.0 })
        guard let candidate = matched?.1 else { return line }
        // Only allow whitespace, punctuation or a corroborated unit exponent to differ.
        func skeleton(_ text: String) -> String {
            StudyText.unitTypography(text).lowercased().replacingOccurrences(of: #"(?<=/s)[²³?]"#, with: "", options: .regularExpression)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        }
        guard skeleton(candidate.string) == skeleton(line.text) else { return line }
        let corrected = StudyText.unitTypography(candidate.string).clean
        guard !corrected.matches(#"/[a-zA-Z]\?"#) else { return line }
        return PageLine(text: corrected, box: line.box, isTitle: line.isTitle, anchors: inlineAnchors(candidate, inside: line.box))
    }

    private static func inlineAnchors(_ best: RecognizedText, inside line: CGRect) -> [InlineAnchor] {
        var position = 0, anchors: [InlineAnchor] = []
        for part in ProtectedText(best.string).parts {
            let length = (part.text as NSString).length
            defer { position += length }
            guard part.fixed, part.text.matches(#"[=≈≤≥]"#),
                  let range = Range(NSRange(location: position, length: length), in: best.string),
                  let observation = best.boundingBox(for: range) else { continue }
            let box = observation.boundingBox.cgRect.intersection(line)
            guard !box.isNull, box.width > 0, box.width < line.width * 0.93,
                  anchors.last.map({ $0.box.maxX < box.minX }) ?? true else { continue }
            anchors.append(InlineAnchor(text: StudyText.unitTypography(part.text), box: box))
        }
        return anchors
    }

    // Split around wide gutters and inline equations only if Vision gives distinct word boxes.
    private static func fragments(of best: RecognizedText, line: PageLine, aspect: Double) -> [PageLine] {
        let string = best.string, ns = string as NSString
        let ranges = (try? NSRegularExpression(pattern: #"\S+"#)).map {
            $0.matches(in: string, range: NSRange(location: 0, length: ns.length)).map(\.range)
        } ?? []
        guard ranges.count >= 2 else { return [line] }
        var boundaries = Set([0, ns.length]), last: CGRect?
        for range in ranges {
            guard let r = Range(range, in: string), let box = best.boundingBox(for: r)?.boundingBox.cgRect else { continue }
            if let previous = last, (box.minX - previous.maxX) * aspect > line.box.height * 1.65 {
                boundaries.insert(range.location)
            }
            last = box
        }
        var position = 0
        for part in ProtectedText(string).parts {
            let length = (part.text as NSString).length
            if part.fixed && part.text.matches(#"[=≈≤≥]"#) {
                boundaries.insert(position); boundaries.insert(position + length)
            }
            position += length
        }
        let cuts = boundaries.sorted()
        guard cuts.count > 2 else { return [line] }
        var pieces: [PageLine] = []
        for (start, end) in zip(cuts, cuts.dropFirst()) {
            var range = NSRange(location: start, length: end - start)
            let part = ns.substring(with: range).clean
            if part.isEmpty { continue }
            range = ns.range(of: part, options: .literal, range: range)
            guard let r = Range(range, in: string), let detected = best.boundingBox(for: r)?.boundingBox.cgRect else { return [line] }
            let box = detected.intersection(line.box)
            guard !box.isNull, box.width > 0, box.height > 0,
                  pieces.last.map({ $0.box.maxX <= box.minX + 0.0003 }) ?? true else { return [line] }
            pieces.append(PageLine(text: part, box: box, isTitle: line.isTitle))
        }
        return pieces.count > 1 ? pieces : [line]
    }

    // Paragraphs in separate columns must be read top-to-bottom within each column.
    // Split on a full-width whitespace band first (headings/footers), then on a vertical gutter.
    static func readingOrder(_ groups: [[PageLine]]) -> [[PageLine]] {
        guard groups.count > 1 else { return groups }
        let boxes = groups.map { $0.reduce(CGRect.null) { $0.union($1.box) } }
        let median = groups.flatMap { $0.map(\.box.height) }.sorted()
        let lineHeight = median.isEmpty ? 0.012 : median[median.count / 2]
        func split(horizontal: Bool, minimum: CGFloat) -> ([Int], [Int])? {
            let sorted = boxes.indices.sorted {
                (horizontal ? -boxes[$0].maxY : boxes[$0].minX) < (horizontal ? -boxes[$1].maxY : boxes[$1].minX)
            }
            var edge = -CGFloat.infinity
            var gapAt: Int?, bestGap = minimum
            for (offset, index) in sorted.enumerated() {
                let begin = horizontal ? -boxes[index].maxY : boxes[index].minX
                let stop = horizontal ? -boxes[index].minY : boxes[index].maxX
                if offset > 0, begin - edge > bestGap { bestGap = begin - edge; gapAt = offset }
                edge = max(edge, stop)
            }
            return gapAt.map { (Array(sorted[..<$0]), Array(sorted[$0...])) }
        }
        if let halves = split(horizontal: false, minimum: max(0.014, lineHeight * 1.15))
            ?? split(horizontal: true, minimum: lineHeight * 0.65) {
            return readingOrder(halves.0.map { groups[$0] }) + readingOrder(halves.1.map { groups[$0] })
        }
        return boxes.indices.sorted {
            let a = boxes[$0], b = boxes[$1]
            let rowA = Int((1 - a.maxY) / max(0.001, lineHeight * 0.65))
            let rowB = Int((1 - b.maxY) / max(0.001, lineHeight * 0.65))
            return (rowA, a.minX, $0) < (rowB, b.minX, $1)
        }.map { groups[$0] }
    }
}
