import Foundation
import Translation

enum PageTranslator {
    typealias BatchTranslate = ([String]) async throws -> [String]

    static func translate(_ passages: [Passage], local: LocalModel = .shared,
                          receive: @escaping @MainActor (Int, String?) -> Void) async throws {
        let groups = Dictionary(grouping: passages, by: \.language).values.sorted {
            ($0.first?.id ?? 0) < ($1.first?.id ?? 0)
        }
        let target = Locale.Language(identifier: "zh-Hans")
        let pageText = passages.map(\.source).joined(separator: "\n")
        let extraTerms = Glossary.contextualTerms(for: pageText)
        let glossary = (Glossary.matches(in: pageText) + extraTerms).map { "\($0.english) = \($0.chinese)" }
        var cache: [String: String] = [:]
        for group in groups {
            try Task.checkCancellation()
            let source = Locale.Language(identifier: group[0].language)
            let installed = await LanguageAvailability().status(from: source, to: target) == .installed
            let session = installed ? TranslationSession(installedSource: source, target: target) : nil
            let perform: BatchTranslate = { strings in
                try Task.checkCancellation()
                if let session {
                    let requests = strings.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
                    do {
                        let responses = try await session.translations(from: requests)
                        var ordered = Array<String?>(repeating: nil, count: requests.count)
                        for item in responses {
                            if let id = item.clientIdentifier.flatMap(Int.init), ordered.indices.contains(id) { ordered[id] = item.targetText }
                        }
                        if ordered.allSatisfy({ $0 != nil }) { return ordered.compactMap { $0 } }
                    } catch { try Task.checkCancellation() }
                }
                return try await local.translate(strings, context: glossary)
            }
            var i = 0
            while i < group.count {
                try Task.checkCancellation()
                var batch: [Passage] = [], length = 0
                while i < group.count, batch.count < 6, batch.isEmpty || length + group[i].source.count < 900 {
                    let item = group[i]; i += 1
                    if let previous = cache[item.language + "\n" + item.source] {
                        await receive(item.id, previous); continue
                    }
                    if let label = StudyText.quantityLabel(item.source) {
                        await receive(item.id, label); continue
                    }
                    if session == nil, item.source.count <= 1400 {
                        try Task.checkCancellation()
                        let hints = Glossary.matches(in: item.source) + extraTerms.filter { item.source.matches(Glossary.pattern($0)) }
                        if let raw = try? await local.translatePassage(item.source, terms: hints) {
                            let natural = StudyText.chineseSpacing(raw)
                            cache[item.language + "\n" + item.source] = natural
                            await receive(item.id, natural); continue
                        }
                    }
                    batch.append(item); length += item.source.count
                }
                guard !batch.isEmpty else { continue }
                let masks = batch.map { ProtectedText($0.source, pinTerms: true, extraTerms: extraTerms) }
                var results: [String] = []
                if masks.allSatisfy({ $0.parts.allSatisfy { $0.fixed || $0.text.clean.isEmpty } }) {
                    results = masks.map(\.masked)
                } else {
                    do { results = try await perform(masks.map(\.masked)) }
                    catch { try Task.checkCancellation() }
                }
                for (offset, item) in batch.enumerated() {
                    try Task.checkCancellation()
                    let mask = masks[offset]
                    var translated = results.indices.contains(offset) ? mask.restore(results[offset]) : nil
                    if translated == nil {
                        // Some translators spell out placeholders. Reassemble translated prose around exact source values.
                        do { translated = try await translateParts(mask, perform: perform) }
                        catch { try Task.checkCancellation() }
                    }
                    translated = translated.map(StudyText.chineseSpacing)
                    if let translated { cache[item.language + "\n" + item.source] = translated }
                    await receive(item.id, translated)
                }
            }
        }
    }

    private static func translateParts(_ mask: ProtectedText, perform: BatchTranslate) async throws -> String? {
        var runs: [String] = [], slots: [Int: [Int]] = [:]
        for (i, part) in mask.parts.enumerated() where !part.fixed && part.text.matches(#"\p{L}"#) {
            // Long unbroken OCR paragraphs still fit the local model's context and output limits.
            var remaining = part.text[...]
            while !remaining.isEmpty {
                let prefix = remaining.prefix(550)
                let end: String.Index
                if prefix.count < remaining.count, let boundary = prefix.lastIndex(where: { ".!?。！？；; ".contains($0) }) {
                    end = remaining.index(after: boundary)
                } else { end = prefix.endIndex }
                slots[i, default: []].append(runs.count)
                runs.append(String(remaining[..<end])); remaining = remaining[end...]
            }
        }
        var values = [String](), start = 0
        while start < runs.count {
            var end = start + 1
            while end < runs.count, end - start < 6, runs[start...end].reduce(0, { $0 + $1.count }) < 900 { end += 1 }
            let translated = try await perform(Array(runs[start..<end]))
            guard translated.count == end - start, translated.allSatisfy({ !$0.clean.isEmpty }) else { return nil }
            values += translated; start = end
        }
        return mask.parts.enumerated().map { i, part in
            if let ids = slots[i] { return ids.map { values[$0].clean }.joined() }
            return part.replacement
        }.joined().clean
    }
}
