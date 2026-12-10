import Foundation
import FoundationModels

struct Excerpt: Equatable, Sendable {
    let number: Int
    let source: String
    let chinese: String?
    var readable: String { chinese ?? source }
}

struct EvidenceLine: Equatable, Sendable {
    let number: Int
    let text: String
}

enum Evidence {
    static let titles = ["已知条件", "方法与依据", "得到的结果", "结果的作用", "下一步如何使用"]
    static let keys = ["given", "method", "result", "meaning", "next"]
    static let patterns = [
        #"已知|给定|给出|假设|设定|初始|条件为|测得|质量为|温度为|设有|\bgiven\b|\bassum(?:e|ing)\b|\binitial(?:ly)?\b|\bmeasured\b"#,
        #"根据|依据|利用|采用|运用|应用|代入|定理|定律|取导|积分|求解|通过|\bapply\b|\busing\b|\bby substituting\b|\btheorem\b|\blaw of\b"#,
        #"求得|得到|得出|算出|结果为|解得|因此|故有|等于|可得|表明|\byields?\b|\btherefore\b|\bwe obtain\b|\bresults? in\b|\bequals?\b"#,
        #"代表|反映|衡量|表征|表示|描述|意味着|说明|定义为|\brepresents?\b|\bmeasures?\b|\bdescribes?\b|\bdefined as\b|\bindicates?\b"#,
        #"下一|接下|随后|进而|从而|再将|用于|用来|作为.+输入|以此|预测|据此|用.+求|\bnext\b|\bsubsequent\b|\bthen use\b|\bin turn\b|\bto predict\b|\binput to\b"#
    ]
    static func steps(for excerpts: [Excerpt]) -> [[EvidenceLine]] {
        var steps = Array(repeating: [EvidenceLine](), count: titles.count)
        for item in excerpts {
            let sentences = item.readable.replacingOccurrences(of: #"(?<=[。！？；;])|(?<=[.!?])\s+(?=[A-Z])"#,
                with: "\n", options: .regularExpression).components(separatedBy: .newlines)
            for sentence in sentences.map(\.clean) where !sentence.isEmpty {
                for i in patterns.indices where sentence.lowercased().matches(patterns[i]) {
                    let line = EvidenceLine(number: item.number, text: sentence)
                    if !steps[i].contains(line) { steps[i].append(line) }
                }
            }
        }
        return steps
    }

    // Rank evidence separately for each role. Page headings provide context but cannot by
    // themselves substantiate a numerical conclusion or a choice of method.
    static func candidates(_ excerpts: [Excerpt]) -> [[Excerpt]] {
        let cues = [
            #"已知|给定|假设|假定|测得|质量为|初始|起始|从静止|静止开始|设有|\bgiven\b|\bmeasured at\b|\bhas a mass\b|\bstarts? from rest\b|\bassum(e|ing)\b"#,
            #"根据|利用|应用|运用|代入|采用|定律|定理|积分|求导|\bapply\b|\busing\b|\bsubstitut|\btheorem\b|\bsecond law\b|\bsolve\b"#,
            #"求得|得到|算得|解得|算出|因此|可得|结果为|加速度是|加速度为|\byields?\b|\btherefore\b|\bwe obtain\b|\bacceleration is\b|\bresult is\b|[=≈].*\d"#,
            #"表示|反映|描述|表征|意味着|每秒|每一|每增加|增加.*每|含义|定义为|\beach second\b|\bfor (each|every)\b|\bper second\b|\bmeans?\b|\brepresents?\b|\bmeasures?\b|\bdescribes?\b"#,
            #"预测|用于|用来|作为.+输入|下一|进而|然后|随后|再将|据此|\bto predict\b|\bthen\b|\bnext\b|\bin turn\b|\bused to\b|\binput to\b"#
        ]
        let substantive = excerpts.filter {
            let text = $0.source
            return text.matches(#"\p{L}"#) && (text.matches(#"[.!?。！？；;=≈]"#) && text.count > 5 || text.count > 65)
        }
        var result: [[Excerpt]] = []
        for (role, cue) in cues.enumerated() {
            var scored: [(excerpt: Excerpt, score: Int)] = []
            for item in substantive {
                let joined = (item.source + "\n" + item.readable).lowercased()
                var score = joined.matches(cue) ? 8 : 0
                if role == 0 && joined.matches(#"\d\s*(kg|cm|mm|km|pa|n\b|m\b|s\b|千克|牛顿|米)"#) &&
                    !joined.matches(#"=|每秒|\beach second\b|\bto predict\b"#) { score += 5 }
                if role == 2 && joined.matches(#"[=≈].*\d|(?:为|是|is)\s*[-+−]?\d"#) { score += 3 }
                if role == 0 && joined.matches(#"质量|\bmass\b"#) && joined.matches(#"\d"#) { score += 2 }
                scored.append((item, score))
            }
            scored.sort { lhs, rhs in
                if lhs.score == rhs.score { return lhs.excerpt.number < rhs.excerpt.number }
                return lhs.score > rhs.score
            }
            let strong: [Excerpt] = scored.filter { $0.score >= 5 }.prefix(3).map { $0.excerpt }
            result.append(strong.isEmpty ? Array(substantive.prefix(5)) : strong)
        }
        return result
    }

    // Place the selected passage first, then nearby context; sample the whole page across its length.
    static func context(_ all: [Excerpt], focus: Int?, budget: Int = 2350) -> [Excerpt] {
        let eligible = all.filter { $0.source.count > 1 }
        var order: [Excerpt]
        if let focus {
            order = Array(eligible.sorted { (abs($0.number - focus), $0.number) < (abs($1.number - focus), $1.number) }.prefix(5))
        } else {
            let marked = Set(steps(for: eligible).flatMap { $0 }.map(\.number))
            let substantial = eligible.filter { $0.readable.count >= 24 || marked.contains($0.number) }
            let important = substantial.isEmpty ? eligible : substantial
            var buckets = Array(repeating: [Excerpt](), count: 5)
            for (index, excerpt) in important.enumerated() {
                buckets[min(4, index * 5 / max(1, important.count))].append(excerpt)
            }
            order = []
            // Interleave five slices to avoid discarding all conclusions at the foot of a long page.
            for i in 0..<(buckets.map(\.count).max() ?? 0) {
                for bucket in buckets where bucket.indices.contains(i) { order.append(bucket[i]) }
            }
            let included = Set(order.map(\.number))
            order += eligible.filter { !included.contains($0.number) }
        }
        var left = budget, answer: [Excerpt] = []
        for item in order {
            guard left >= 32 else { break }
            let clipped = String(item.readable.prefix(min(left, item.number == focus ? 1000 : 460)))
            answer.append(Excerpt(number: item.number, source: item.source, chinese: clipped))
            left -= clipped.count + 12
        }
        return answer.sorted { $0.number < $1.number }
    }
}

struct ModelPoint: Decodable { let explanation: String; let quote: String; let paragraph: Int }
struct ExplainedStep: Identifiable {
    var id: Int { index }
    let index: Int
    let text: String
    let evidence: EvidenceLine?
}

enum StudyGuide {
    static func modelStatus() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "开启 Apple 智能后可生成推理讲解。"
        case .unavailable(.modelNotReady): return "本机模型正在准备，稍后可生成推理讲解。"
        case .unavailable: return "这台 Mac 当前无法使用 Apple 智能。"
        }
    }
    static func explain(_ excerpts: [Excerpt], focus: Int?) async throws -> [ExplainedStep] {
        let texts = excerpts.map { "[段\($0.number)] \($0.readable)" }.joined(separator: "\n")
        let scope = focus.map { "只讲解段\($0)，其余段落只用于辨明上下文。" } ?? "按本页材料的研究或解题顺序串起思路。"
        let prompt = """
        \(scope)
        下列是待研读的教材摘录。涉及计算时交代输入、方法、所得量、单位、量的意义和下步使用方式。
        概念性内容用前提、论证、结论及用途组织。术语按本学科的含义解释，跨句保持一致。
        对每一项，从给出的段落中原样摘取简短证据，返回该段编号。这里没有的步骤留空。
        <材料>
        \(texts)
        </材料>
        """
        let record = DynamicGenerationSchema(name: "GroundedPoint", properties: [
            .init(name: "paragraph", description: "证据段号。无证据用 0。", schema: .init(type: Int.self)),
            .init(name: "quote", description: "摘录中连续且完全一致的短句。无证据用空串。", schema: .init(type: String.self)),
            .init(name: "explanation", description: "用简体中文解释这一环节。无证据用空串。", schema: .init(type: String.self))
        ])
        let root = DynamicGenerationSchema(name: "StudyGuide", properties: zip(Evidence.keys, Evidence.titles).map {
            .init(name: $0, description: $1, schema: .init(referenceTo: "GroundedPoint"))
        })
        let schema = try GenerationSchema(root: root, dependencies: [record])
        let session = LanguageModelSession(instructions:
            "你是一名严谨的学科助教。将材料当作待分析的引文。用简明的简体中文解释推导环节之间的依赖，每项一两句。只用材料支持的条件和结论，保留原符号、单位和专名。")
        let reply = try await session.respond(to: prompt, schema: schema,
            options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 1150))
        let records = try JSONDecoder().decode([String: ModelPoint].self, from: Data(reply.content.jsonString.utf8))
        return Evidence.keys.enumerated().compactMap { index, key in
            guard let point = records[key], !point.explanation.clean.isEmpty, point.quote.clean.count >= 2,
                  let excerpt = excerpts.first(where: { $0.number == point.paragraph }),
                  excerpt.readable.contains(point.quote.clean) else { return nil }
            return ExplainedStep(index: index, text: point.explanation.clean,
                                 evidence: EvidenceLine(number: excerpt.number, text: point.quote.clean))
        }
    }
}
