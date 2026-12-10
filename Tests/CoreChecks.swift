import AppKit
import Foundation

@main
struct CoreChecks {
    static func main() throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            guard value() else { fputs("FAIL \(message)\n", stderr); exit(1) }
            checks += 1
        }
        check(StudyText.isVerbatim("F = ma"), "An isolated equation stays in the original pixels")
        check(StudyText.isVerbatim("9.81 m/s²"), "A numeric table entry stays in place")
        check(!StudyText.isVerbatim("The net force is proportional to acceleration."), "Translate prose about a formula")
        check(StudyText.join(["Use the net", "force to find the acceleration."]) ==
              "Use the net force to find the acceleration.", "Translate wrapped prose as one sentence")
        check(StudyText.join(["角速度", "随时间变化。"]) == "角速度随时间变化。", "Join Chinese lines without introducing spaces")
        let protected = ProtectedText("The net force is 6 N for a mass of 2 kg.")
        check(protected.parts.filter(\.fixed).map(\.text) == ["6 N", "2 kg"], "Preserve measured quantities and units")
        check(protected.restore("合力为\(protected.marker(0))，质量为\(protected.marker(1))。") == "合力为6 N，质量为2 kg。", "Restore units after translation")
        check(protected.restore("合力为六，质量为二。") == nil, "Reject a translation which lost protected quantities")
        check(ProtectedText("after 4 s").faithful("4 秒后") == "4 s后", "Preserve source notation when a translator spells out the unit")
        check(ProtectedText("3 m/s²").faithful("3 m/s") == nil, "A velocity cannot replace an acceleration")
        check(StudyText.unitTypography("6 Nacts") == "6 N acts", "Recover joined unit and verb")
        check(ProtectedText("Apply Newton's second law.").faithful("应用牛顿第二定律。") == "应用牛顿第二定律。", "Chinese ordinals do not introduce physical quantities")
        check(ProtectedText("1 and 1").faithful("1 和 1") == "1 和 1", "Repeated values match distinct slots")
        let terms = Glossary.matches(in: "The transfer function and angular velocity are given.")
        check(terms.map(\.chinese).contains("传递函数") && terms.map(\.chinese).contains("角速度"), "Use canonical technical terms")
        let page = [
            Excerpt(number: 1, source: "Given a mass of 2 kg.", chinese: "已知质量为 2 kg。"),
            Excerpt(number: 2, source: "Apply Newton’s second law.", chinese: "应用牛顿第二定律。"),
            Excerpt(number: 3, source: "This yields an acceleration of 3 m/s².", chinese: "由此得到加速度为 3 m/s²。"),
            Excerpt(number: 4, source: "Use that acceleration to predict the next velocity.", chinese: "用这个加速度预测下一时刻的速度。")
        ]
        let outline = Evidence.steps(for: page)
        check(outline[0].contains(where: { $0.number == 1 }), "Anchor the given conditions to evidence")
        check(outline[1].contains(where: { $0.number == 2 }), "Identify the method")
        check(outline[2].contains(where: { $0.number == 3 }), "Identify the intermediate result")
        check(outline[4].contains(where: { $0.number == 4 }), "Connect the result to the next calculation")
        check(Evidence.steps(for: [page[0]])[2].isEmpty, "Do not invent a missing result")
        let box = CGRect(x: 0.1, y: 0.7, width: 0.4, height: 0.05)
        let placed = PageGeometry.rect(box, in: CGSize(width: 1000, height: 800))
        check(placed == CGRect(x: 100, y: 560, width: 400, height: 40), "Keep normalized lower-left bounds on a scaled display")
        let slots = [CGRect(x: 10, y: 70, width: 148, height: 19), CGRect(x: 10, y: 46, width: 95, height: 19)]
        let text = "角速度描述转角随时间的变化率。"
        let fitted = Typesetting.fit(text, into: slots, bold: false)
        check(fitted.map(\.text).joined() == text, "Every translated character fits the original line slots")
        check(zip(fitted, slots).allSatisfy { $0.rect == $1 }, "Retain line geometry")
        print("PASS \(checks) study, terminology and layout checks")
    }
}
