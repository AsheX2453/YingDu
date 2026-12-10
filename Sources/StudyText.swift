import CoreGraphics
import Foundation
import NaturalLanguage

struct PageLine {
    let text: String
    let box: CGRect        // Vision coordinates, normalized with a bottom-left origin.
    var isTitle = false
    var anchors: [InlineAnchor] = []
}
struct InlineAnchor { let text: String; let box: CGRect }

struct Passage: Identifiable {
    let id: Int
    let lines: [PageLine]
    let source: String
    let language: String
    let keepPixels: Bool
    var chinese: String?
    var wholeBox: CGRect { lines.reduce(CGRect.null) { $0.union($1.box) } }
}

enum PageGeometry {
    static func rect(_ unit: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
               width: unit.width * size.width, height: unit.height * size.height)
    }
}

extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func matches(_ expression: String) -> Bool { range(of: expression, options: .regularExpression) != nil }
}

enum StudyText {
    static func join(_ lines: [String]) -> String {
        lines.map(\.clean).filter { !$0.isEmpty }.reduce("") { preceding, next in
            guard !preceding.isEmpty else { return next }
            if preceding.hasSuffix("\u{ad}") { return String(preceding.dropLast()) + next }
            if preceding.hasSuffix("-") || (preceding.matches(#"[\p{Han}\p{Hiragana}\p{Katakana}，。；：、]$"#) &&
                next.matches(#"^[\p{Han}\p{Hiragana}\p{Katakana}]"#)) { return preceding + next }
            return preceding + " " + next
        }
    }

    static func isVerbatim(_ text: String) -> Bool {
        let t = text.clean
        if !t.matches(#"\p{L}"#) { return true }
        if t.matches(#"^(?:https?://|www\.|\S+@\S+\.)\S+$"#) { return true }
        if t.matches(#"^[-+±−]?\d[\d,.:−–/%\s]*(?:(?:kg|mg|[µμ]m|mm|cm|km|ms|k?Hz|MHz|GHz|[kM]?Pa|kN|mA|mV|kW|kJ|mol|rad|rpm|°[CF]|[Ω°℃%mgsNAJVWFKL])(?:[/·][a-zA-Zµμ]+)?[²³⁰¹⁴-⁹⁻23]*)?$"#) { return true }
        let words = t.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 2 }
        let functions: Set<String> = ["sin","cos","tan","log","exp","lim","max","min","det","ln","sqrt","sum"]
        let hasMath = t.matches(#"[=≈≠≤≥∑∫√∂∇×÷^+*/²³₀-₉α-ωΑ-Ω→]"#)
        if hasMath && !t.matches(#"[\p{Han}\p{Hiragana}\p{Hangul}]"#) &&
            words.filter({ !functions.contains($0.lowercased()) }).isEmpty { return true }
        return t.count == 1 && !t.matches(#"[\p{Han}\p{Hiragana}\p{Hangul}]"#)
    }

    // A baseline 2/3 is a common OCR rendering of a printed exponent in these unit expressions.
    // Never infer the exponent from the surrounding subject ("acceleration", for example).
    static func unitTypography(_ string: String) -> String {
        var value = string.replacingOccurrences(of: #"(\d[ \t]*)(N|V|A|W)(?=acts\b|is\b|was\b|across\b|along\b)"#,
            with: "$1$2 ", options: .regularExpression)
        for (digit, raised) in [("2","²"),("3","³")] {
            value = value.replacingOccurrences(of: #"(?<=m/s)"# + digit + #"(?![\p{L}\d])"#,
                with: raised, options: .regularExpression)
        }
        return value
    }
    static func quantityLabel(_ source: String) -> String? {
        let ns = source as NSString
        let rule = try! NSRegularExpression(pattern: #"(?i)^(time|velocity|speed|acceleration|mass|force|distance|frequency|temperature|pressure|voltage|current|length)\s*\(([^\p{Han}()]{1,12})\)$"#)
        guard let match = rule.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let key = ns.substring(with: match.range(at: 1)).lowercased()
        let names = ["time":"时间","velocity":"速度","speed":"速率","acceleration":"加速度","mass":"质量","force":"力",
                     "distance":"距离","frequency":"频率","temperature":"温度","pressure":"压力","voltage":"电压",
                     "current":"电流","length":"长度"]
        let unit = ns.substring(with: match.range(at: 2))
        return names[key].map { $0 + " (" + (key == "time" && unit == "S" ? "s" : unit) + ")" }
    }
    static func chineseSpacing(_ value: String) -> String {
        value.replacingOccurrences(of: #"(?<=[\p{Han}，。；：、])[ \t]+(?=[\p{Han}，。；：、])"#,
                                   with: "", options: .regularExpression)
    }

    static func language(_ text: String, page: String) -> String {
        if text.matches(#"[\p{Hiragana}\p{Katakana}]"#) { return "ja" }
        if text.matches(#"[\p{Hangul}]"#) { return "ko" }
        if text.matches(#"[\p{Han}]"#) {
            let id = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? "zh-Hans"
            if id == "ja" || (page == "ja" && !text.matches(#"[\p{Latin}]"#)) { return "ja" }
            if id == "zh-Hant" { return id }
            if id.hasPrefix("zh") || !text.matches(#"[A-Za-z]{4,}.*[A-Za-z]{4,}"#) { return "zh-Hans" }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let best = recognizer.languageHypotheses(withMaximum: 1).first
        if let best, best.value >= 0.55, text.count > 13 { return best.key.rawValue }
        if text.matches(#"[A-Za-z]"#) && (page.hasPrefix("zh") || page == "ja" || page == "ko") { return "en" }
        return page
    }
}

struct Term {
    let english: String
    let chinese: String
    let definition: String
}

enum Glossary {
    // Context-independent compound terms. Single ambiguous words such as "work" are left to the translator.
    static let terms: [Term] = [
        .init(english: "Newton's second law", chinese: "牛顿第二定律", definition: "在惯性参考系、质量恒定时，物体所受合力等于质量与加速度的乘积。"),
        .init(english: "net force", chinese: "合力", definition: "作用在同一物体上的各个力的矢量和。"),
        .init(english: "angular velocity", chinese: "角速度", definition: "描述转动的快慢和方向。在平面转动中，其大小为转角对时间的变化率。"),
        .init(english: "angular momentum", chinese: "角动量", definition: "质点对参考点的位置矢量与其动量的叉积。"),
        .init(english: "moment of inertia", chinese: "转动惯量", definition: "衡量物体绕给定轴改变转动状态的难易，与质量相对转轴的分布有关。"),
        .init(english: "kinetic energy", chinese: "动能", definition: "物体由于运动而具有的能量。"),
        .init(english: "potential energy", chinese: "势能", definition: "系统因相对位置或构型而具有的能量，其差值与保守力做功有关。"),
        .init(english: "transfer function", chinese: "传递函数", definition: "线性时不变系统在零初始条件下，输出与输入的拉普拉斯变换之比。"),
        .init(english: "steady-state error", chinese: "稳态误差", definition: "系统进入稳态后，参考输入与反馈量之间的误差。"),
        .init(english: "state vector", chinese: "状态向量", definition: "由一组能表征系统当前状态的变量构成的向量。"),
        .init(english: "forward kinematics", chinese: "正运动学", definition: "由关节变量求末端执行器的位置和姿态。"),
        .init(english: "inverse kinematics", chinese: "逆运动学", definition: "由目标位姿求可实现该位姿的关节变量。"),
        .init(english: "Jacobian matrix", chinese: "雅可比矩阵", definition: "由向量函数的一阶偏导数组成，描述输入微小变化与输出微小变化之间的关系。"),
        .init(english: "boundary condition", chinese: "边界条件", definition: "在研究区域边界上给定的约束，用于从方程的可能解中确定满足约束的解。"),
        .init(english: "partial derivative", chinese: "偏导数", definition: "保持其他自变量不变时，函数对某一个自变量的变化率。"),
        .init(english: "eigenvalue", chinese: "特征值", definition: "在线性变换作用下，特征向量被缩放的倍数。"),
        .init(english: "eigenvector", chinese: "特征向量", definition: "经线性变换后等于自身某个标量倍数的非零向量。"),
        .init(english: "standard deviation", chinese: "标准差", definition: "方差的平方根，与原变量同单位，用于衡量数据的离散程度。"),
        .init(english: "conditional probability", chinese: "条件概率", definition: "在已知某个事件发生的条件下，另一个事件发生的概率。"),
        .init(english: "confidence interval", chinese: "置信区间", definition: "由样本得到的区间估计。置信水平描述重复抽样时这种构造方法覆盖真值的比例。"),
        .init(english: "sample mean", chinese: "样本均值", definition: "样本观测值之和除以样本量，常用于估计总体均值。"),
        .init(english: "gradient descent", chinese: "梯度下降", definition: "沿目标函数梯度的反方向更新参数，逐步寻找较小的函数值。"),
        .init(english: "loss function", chinese: "损失函数", definition: "把预测结果与目标之间的差异转换成供优化使用的数值。"),
        .init(english: "voltage drop", chinese: "电压降", definition: "沿选定参考方向，元件两端电势的降低量。"),
        .init(english: "electric field", chinese: "电场", definition: "用单位正试探电荷在某点所受的电场力表征该点的电场强度。"),
        .init(english: "activation energy", chinese: "活化能", definition: "在阿伦尼乌斯关系中表征反应速率常数随温度变化的能量参数。"),
        .init(english: "opportunity cost", chinese: "机会成本", definition: "做出选择时放弃的最佳替代方案所能带来的收益。")
    ]
    static func pattern(_ term: Term) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: term.english)
            .replacingOccurrences(of: "'", with: "['’]")
        return "(?i)(?<![A-Za-z])" + escaped + "(?:s)?(?![A-Za-z])"
    }
    static func matches(in text: String) -> [Term] {
        terms.filter { text.contains($0.chinese) || text.matches(pattern($0)) }
    }
    static func contextualTerms(for page: String) -> [Term] {
        guard page.lowercased().matches(#"\b(mechanics|net force|newton['’]s|kinematics|momentum)\b|牛顿第二定律|运动学"#) else { return [] }
        let mechanics: [Term] = [
            .init(english: "force", chinese: "力", definition: "描述物体之间的相互作用。在惯性系中，合力决定物体动量的变化率。"),
            .init(english: "cart", chinese: "小车", definition: "力学模型中沿轨道运动的物体。"),
            .init(english: "mass", chinese: "质量", definition: "在牛顿动力学中，质量衡量物体的惯性。"),
            .init(english: "acceleration", chinese: "加速度", definition: "速度对时间的变化率，方向与速度变化的方向相同。"),
            .init(english: "velocity", chinese: "速度", definition: "位移对时间的变化率，同时包含大小与方向。")
        ]
        return mechanics.filter { page.matches(pattern($0)) || page.contains($0.chinese) }
    }

    static func candidates(in sources: [String], excluding terms: [Term]) -> [String] {
        let ignored = Set(["a","an","the","this","that","figure","example","result","page","method","part","thing","we","it","的","情况","结果","本页","方法"])
        let existing = Set(terms.flatMap { [$0.english.lowercased(), $0.chinese] })
        var ranked: [(String, Int, Int)] = [], seen = Set<String>()
        func add(_ raw: String, weight: Int) {
            let name = raw.clean
            guard (2...70).contains(name.count), name.matches(#"\p{L}"#) else { return }
            let key = name.lowercased()
            guard !ignored.contains(key), !existing.contains(key), seen.insert(key).inserted else { return }
            ranked.append((name, weight, ranked.count))
        }
        for source in sources {
            let s = String(source.prefix(560)), tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = s
            guard !s.isEmpty else { continue }
            var phrase: Range<String.Index>?, length = 0
            func flush() {
                if let phrase { add(String(s[phrase]), weight: min(length, 3) * 2) }
                phrase = nil; length = 0
            }
            tagger.enumerateTags(in: s.startIndex..<s.endIndex, unit: .word, scheme: .lexicalClass,
                                options: [.omitWhitespace]) { tag, range in
                let word = String(s[range])
                guard tag == .noun || tag == .adjective || tag == .otherWord else { flush(); return true }
                if length >= 4 { flush() }
                phrase = (phrase?.lowerBound ?? range.lowerBound)..<range.upperBound; length += 1
                if tag == .noun { add(word, weight: 1) }
                return true
            }
            flush()
            // Definition subjects also cover specialist names that a POS tagger treats as verbs.
            let pattern = #"(?i)(?:^|[.;]\s*)(?:(?:the|a|an)\s+)?([A-Z][\p{L}-]*(?:\s+[\p{L}-]+){0,3}?)\s+(?:is|represents|denotes|describes|measures|refers)\b"#
            if let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let range = Range(match.range(at: 1), in: s) { add(String(s[range]), weight: 9) }
        }
        ranked.sort { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }
        return ranked.prefix(16).map(\.0)
    }
}

struct ProtectedText {
    struct Part { let text: String; let fixed: Bool; let replacement: String }
    let parts: [Part]
    let prefix: String
    init(_ text: String, pinTerms: Bool = false, extraTerms: [Term] = []) {
        var prefix = "⟦"
        while text.contains(prefix) { prefix += "⟦" }
        self.prefix = prefix
        let source = text as NSString
        var hits: [(NSRange, String)] = []
        func collect(_ pattern: String, as replacement: String? = nil) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                hits.append((match.range, replacement ?? source.substring(with: match.range)))
            }
        }
        // Preserve inline equations, numeric values with units, and indexed variables.
        collect(#"(?<![A-Za-z])(?:[A-Za-zα-ωΑ-Ω][₀-₉⁰-⁹\d]*)(?:\([a-zA-Z]\))?\s*[=≈≤≥]\s*(?:[A-Za-zα-ωΑ-Ω\d.⁰-⁹₀-₉]+)(?:[ \t]*[*/×÷+−^·-][ \t]*[A-Za-zα-ωΑ-Ω\d.⁰-⁹₀-₉]+)*"#)
        collect(#"(?<![\p{L}\d])[-+−]?\d+(?:[.,]\d+)*(?:[eE][+−-]?\d+)?(?:[ \t]*(?:kg|mg|µm|μm|mm|cm|km|ms|µs|Hz|kHz|MHz|GHz|kPa|MPa|Pa|kN|mA|mV|kW|kJ|mol|rad|rpm|°C|°F|Ω|[mgsNAJVWFKL])(?:[/·][a-zA-Zµμ]+)?[²³⁰¹⁴-⁹⁻23]*(?![a-zA-Z])|[ \t]*[%°])?"#)
        collect(#"(?<!\p{L})[A-Za-zα-ωΑ-Ω][₀-₉⁰¹²³⁴-⁹]+|[α-ωΑ-Ω]"#)
        if pinTerms { for term in Glossary.terms + extraTerms { collect(Glossary.pattern(term), as: term.chinese) } }
        hits.sort { $0.0.location == $1.0.location ? $0.0.length > $1.0.length : $0.0.location < $1.0.location }
        var pieces: [Part] = [], end = 0
        func plain(_ start: Int, _ finish: Int) {
            guard finish > start else { return }
            let value = source.substring(with: NSRange(location: start, length: finish - start))
            pieces.append(Part(text: value, fixed: false, replacement: value))
        }
        for (range, replacement) in hits where range.location >= end {
            plain(end, range.location)
            pieces.append(Part(text: source.substring(with: range), fixed: true, replacement: replacement))
            end = NSMaxRange(range)
        }
        plain(end, source.length)
        self.parts = pieces
    }
    func marker(_ index: Int) -> String { "\(prefix)\(index + 1)⟧" }
    var masked: String {
        var index = 0
        return parts.map { part in
            guard part.fixed else { return part.text }
            defer { index += 1 }
            return marker(index)
        }.joined()
    }
    func restore(_ output: String) -> String? {
        var result = output.clean
        guard !result.isEmpty else { return nil }
        for (index, part) in parts.filter(\.fixed).enumerated() {
            let token = marker(index)
            guard result.components(separatedBy: token).count == 2 else { return nil }
            result = result.replacingOccurrences(of: token, with: part.replacement)
        }
        guard !result.contains(prefix) else { return nil }
        return result
    }
    // Keep the sentence intact during natural translation. Normalize equivalent written-out units
    // back to the page's notation, and refuse to drop, invent or silently change a protected value.
    func faithful(_ raw: String) -> String? {
        let unitNames: [String: [String]] = [
            "kg":["千克","公斤"], "g":["克"], "N":["牛顿","牛"], "s":["秒钟","秒"], "ms":["毫秒"],
            "m":["米"], "cm":["厘米"], "mm":["毫米"], "km":["千米","公里"], "m/s":["米/秒","米每秒"],
            "m/s²":["米/秒²","米/秒平方","m/s^2","m/s2"], "m/s³":["米/秒³","m/s^3","m/s3"],
            "V":["伏特","伏"], "A":["安培","安"], "J":["焦耳","焦"], "W":["瓦特","瓦"], "Hz":["赫兹"]
        ]
        var value = StudyText.unitTypography(raw.clean)
        let originals = parts.filter(\.fixed)
        for (index, part) in originals.enumerated() {
            let token = part.text
            var expression: String
            if let number = token.range(of: #"^[-+−]?\d+(?:[.,]\d+)*(?:[eE][+−-]?\d+)?"#, options: .regularExpression) {
                let n = NSRegularExpression.escapedPattern(for: String(token[number]))
                let unit = String(token[number.upperBound...]).clean
                let aliases = ([unit] + (unitNames[unit] ?? [])).filter { !$0.isEmpty }
                let unitRule = aliases.map(NSRegularExpression.escapedPattern).joined(separator: "|")
                expression = "(?<![0-9.⟦])" + n + (unitRule.isEmpty ? "" : "[ \\t]*(?:" + unitRule + ")") + "(?![0-9²³⟧])"
            } else {
                expression = token.filter { !$0.isWhitespace }.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s*"#)
            }
            guard let hit = value.range(of: expression, options: .regularExpression) else { return nil }
            value.replaceSubrange(hit, with: marker(index))
        }
        // No additional numerical quantities may appear outside the matched slots.
        var unprotected = value
        for i in originals.indices { unprotected = unprotected.replacingOccurrences(of: marker(i), with: "") }
        let remainingSource = parts.filter { !$0.fixed }.map(\.text).joined()
        // Chinese classifiers and ordinal names such as 一辆 and 第二定律 are ordinary prose.
        if unprotected.matches("[0-9]") && !remainingSource.matches("[0-9]") { return nil }
        return restore(value)
    }
}
