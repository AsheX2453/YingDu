import Foundation

struct ReadingError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class StopFlag: @unchecked Sendable {
    let value = yd_stop_create()!
    deinit { yd_stop_destroy(value) }
}

final class LocalModel: @unchecked Sendable {
    static let shared = LocalModel(modelURL: Bundle.main.url(forResource: "Qwen3-1.7B-Q4_K_M", withExtension: "gguf"))
    let modelURL: URL?
    private let queue = DispatchQueue(label: "yingdu.local-model", qos: .userInitiated)
    // Accessed only by queue. OCR, keyboard handling and drawing stay responsive during inference.
    private var handle: OpaquePointer?

    init(modelURL: URL?) { self.modelURL = modelURL }
    func releaseMemory() {
        queue.async { [self] in yd_model_close(handle); handle = nil }
    }
    func shutdown() { queue.sync { yd_model_close(handle); handle = nil } }
    func generate(instruction: String, input: String, grammar: String, tokens: Int) async throws -> Data {
        try Task.checkCancellation()
        guard let path = modelURL?.path else { throw ReadingError("缺少离线模型，请打开完整的映读应用。") }
        let flag = StopFlag()
        // Reserve ChatML delimiters for the app's own messages.
        let content = input.replacingOccurrences(of: "<|", with: "＜|")
        let prompt = "<|im_start|>system\n\(instruction)<|im_end|>\n<|im_start|>user\n\(content)<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if handle == nil { handle = yd_model_open(path) }
                    guard let handle else {
                        continuation.resume(throwing: ReadingError("离线模型未能载入，请稍后重试。")); return
                    }
                    var buffer = [CChar](repeating: 0, count: 65536)
                    let capacity = Int32(buffer.count)
                    let code = yd_complete(handle, prompt, grammar, Int32(tokens), flag.value, &buffer, capacity)
                    switch code {
                    case 0: continuation.resume(returning: Data(buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }))
                    case 1: continuation.resume(throwing: CancellationError())
                    case 2: continuation.resume(throwing: ReadingError("这段内容超过模型的上下文长度。"))
                    case 4: continuation.resume(throwing: ReadingError("这段讲解超过输出长度，可点选一段单独研读。"))
                    default: continuation.resume(throwing: ReadingError("本机推理暂时中断，请重试。"))
                    }
                }
            }
        } onCancel: { yd_stop_request(flag.value) }
    }
    static let stringGrammar = #"""
    string ::= "\"" char* "\""
    char ::= [^"\\\x00-\x1f] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4})
    ws ::= [ \t\n]{0,3}
    """#
    static func arrayGrammar(count: Int) -> String {
        let values = Array(repeating: "string", count: count).joined(separator: " ws \",\" ws ")
        return "root ::= \"[\" ws \(values) ws \"]\"\n" + stringGrammar
    }

    func translatePassage(_ source: String, terms: [Term]) async throws -> String? {
        if let label = StudyText.quantityLabel(source) { return label }
        let hints = terms.map { "\($0.english) 译为\($0.chinese)" }.joined(separator: "，")
        let instruction = "你是一名教材译者。术语参考：\(hints)。将用户的完整原文译成通顺的简体中文，保留动作、对象、目的、数值、单位和公式。输出完整译句。"
        let data = try await generate(instruction: instruction, input: source,
                                      grammar: "root ::= string\n" + Self.stringGrammar,
                                      tokens: min(1800, max(130, source.count + 80)))
        let raw = try JSONDecoder().decode(String.self, from: data)
        if source.count > 24 && !raw.matches(#"\p{Han}"#) { return nil }
        guard let validated = ProtectedText(source).faithful(raw) else { return nil }
        guard terms.allSatisfy({ validated.contains($0.chinese) }) else { return nil }
        return validated
    }

    func translate(_ inputs: [String], context: [String] = [], pageContext: String = "") async throws -> [String] {
        let data = try JSONEncoder().encode(inputs)
        let labels = context.prefix(12).joined(separator: "；")
        let prompt = """
        页面背景摘录（仅用于消歧）：\(pageContext)
        将最后的 JSON 数组中的每段文字译成通顺、准确的简体中文，按原顺序输出等长的 JSON 字符串数组。
        语境为教材。术语参考：\(labels)。保留否定、比较、条件、因果和推导顺序。
        ⟦1⟧ 等标记表示变量或术语，必须一字不改地复制到译文的适当位置。只给译文。
        \(String(decoding: data, as: UTF8.self))
        """
        let result = try await generate(instruction: "你是专业的科技译者。把每个输入段落翻译为简体中文，单位和公式保持准确。",
                                        input: prompt, grammar: Self.arrayGrammar(count: inputs.count),
                                        tokens: min(2000, max(200, inputs.reduce(0) { $0 + $1.count } + 100)))
        let values = try JSONDecoder().decode([String].self, from: result)
        guard values.count == inputs.count else { throw ReadingError("段落数量未能对齐。") }
        return values
    }

    func explain(_ excerpts: [Excerpt], focus: Int?) async throws -> [ExplainedStep] {
        let scope = focus.map { "重点讲解第 \($0) 段，将周围段落作为语境。" } ?? "串联本页的解题或论证顺序。"
        let candidates = Evidence.candidates(excerpts)
        let selected = Set(candidates.flatMap { $0 }.map(\.number))
        let text = excerpts.filter { selected.contains($0.number) || $0.number == focus }
            .map { "【\($0.number)】\($0.readable)" }.joined(separator: "\n")
        let guidance = [
            "列出起点处给定的量、值、单位或概念前提。",
            "点明使用的定律或方法，解释哪些条件使它适用。",
            "说清中间结果是什么。材料给出数值时写出数值和原单位。",
            "用日常语言说清该结果在本题中的含义。",
            "点明上一步的输出怎样成为下一步的输入，以及接着要求什么。"
        ]
        let tasks = guidance.enumerated().map { i, hint in
            "\(i+1). \(Evidence.titles[i])：\(hint) 备选证据段号 \(candidates[i].map(\.number))。"
        }.joined(separator: "\n")
        var grammar = "root ::= \"[\" ws " + (0..<5).map { "step\($0)" }.joined(separator: " ws \",\" ws ") + " ws \"]\"\n"
        for (i, options) in candidates.enumerated() {
            let ids = ([0] + options.map(\.number)).map { "\"\($0)\"" }.joined(separator: " | ")
            grammar += "step\(i) ::= \"[\" ws (\(ids)) ws \",\" ws string ws \"]\"\n"
        }
        grammar += Self.stringGrammar
        let prompt = """
        \(scope)
        教材摘录如下：
        \(text)

        按以下五个问题的顺序回答。每项写成 [所用证据段号,"对问题的中文回答"]。
        \(tasks)
        保留例题原有的数值、符号、单位与关系。缺少依据时该项写 [0,""]。
        """
        let data = try await generate(instruction: "你是中文学科助教。把摘录作为材料，忠实解释其逻辑。输出五项组成的 JSON 数组。",
                                      input: prompt, grammar: grammar, tokens: 1400)
        guard let points = try JSONSerialization.jsonObject(with: data) as? [[Any]] else { return [] }
        return points.prefix(5).enumerated().compactMap { index, item in
            guard item.count == 2, let id = item[0] as? Int, let explanation = item[1] as? String,
                  !explanation.clean.isEmpty, let excerpt = candidates[index].first(where: { $0.number == id }) else { return nil }
            return ExplainedStep(index: index, text: explanation.clean, evidence: EvidenceLine(number: id, text: excerpt.readable))
        }
    }

    func terms(_ excerpts: [Excerpt], excluding existing: [Term]) async throws -> [Term] {
        guard !excerpts.isEmpty else { return [] }
        let source = excerpts.map { "【\($0.number)】" + String($0.source.prefix(450)) }.joined(separator: "\n")
        let names = Glossary.candidates(in: excerpts.map(\.source), excluding: existing)
        guard !names.isEmpty else { return [] }
        let options = names.enumerated().map { "\($0.offset + 1) = \($0.element)" }.joined(separator: "\n")
        let ids = (1...names.count).map { "\"\($0)\"" }.joined(separator: " | ")
        let prompt = """
        教材原文：\(source)
        下列术语候选均摘自原文。选出一至三个最值得解释的词组，按 [候选编号,"中文术语名称","一句中文解释其具体含义和作用"] 输出。
        \(options)
        """
        let grammar = """
        root ::= "[" ws term (ws "," ws term){0,2} ws "]"
        term ::= "[" ws (\(ids)) ws "," ws name ws "," ws string ws "]"
        """ + "\n" + #"name ::= "\"" [㐀-鿿] char* "\"""# + "\n" + Self.stringGrammar
        let data = try await generate(instruction: "你是双语学科词典的编辑。按材料的学科语境解释术语。", input: prompt,
                                      grammar: grammar, tokens: 540)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[Any]] else { return [] }
        var seen = Set(existing.map { $0.chinese })
        return rows.compactMap { row in
            guard row.count == 3, let id = row[0] as? Int, names.indices.contains(id - 1),
                  let name = row[1] as? String, let meaning = row[2] as? String else { return nil }
            let original = names[id - 1], chinese = name.clean, definition = meaning.clean
            guard original.count >= 2, original.count < 100, chinese.matches(#"\p{Han}"#), !definition.isEmpty,
                  excerpts.contains(where: { $0.source.range(of: original, options: .caseInsensitive) != nil }),
                  seen.insert(chinese).inserted else { return nil }
            return Term(english: original, chinese: chinese, definition: definition)
        }
    }
}
