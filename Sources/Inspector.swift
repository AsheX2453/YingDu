import AppKit
import SwiftUI

@MainActor
final class StudyInspector: ObservableObject {
    enum Tab: String, CaseIterable { case logic = "思路", terms = "术语", text = "原文对照" }
    @Published var tab = Tab.logic
    @Published var points: [ExplainedStep] = []
    @Published var working = true
    @Published var note = ""
    @Published var selectedSource: Int?
    @Published var originalCrop: NSImage?
    let focus: Int?
    let excerpts: [Excerpt]
    let evidence: [[EvidenceLine]]
    @Published var terms: [Term]
    @Published var readingTerms = false
    @Published var termNote: String?
    let context: [Excerpt]
    var highlight: ((Int) -> Void)?
    var crop: ((Int) -> NSImage?)?
    private var task: Task<Void, Never>?
    private var termTask: Task<Void, Never>?

    init(excerpts: [Excerpt], focus: Int?) {
        self.excerpts = excerpts; self.focus = focus
        self.context = Evidence.context(excerpts, focus: focus)
        let scope = focus.map { id in excerpts.filter { $0.number == id } } ?? excerpts
        self.evidence = Evidence.steps(for: scope)
        let source = scope.map { $0.source + "\n" + $0.readable }.joined(separator: "\n")
        self.terms = Glossary.matches(in: source) + Glossary.contextualTerms(for: source)
    }
    func start() {
        task?.cancel()
        working = true; points = []; note = ""
        task = Task {
            do {
                var result: [ExplainedStep] = [], engine = "本地研读模型"
                if StudyGuide.modelStatus() == nil {
                    do { result = try await StudyGuide.explain(context, focus: focus); engine = "Apple 智能" }
                    catch { try Task.checkCancellation() }
                }
                if result.isEmpty {
                    try Task.checkCancellation()
                    result = try await LocalModel.shared.explain(context, focus: focus)
                    engine = "本地研读模型"
                }
                try Task.checkCancellation()
                points = result
                note = result.isEmpty ? "已按原文中的条件、推导和用途提取线索。" : "\(engine) · 参考 \(context.count) 段"
            } catch {
                guard !Task.isCancelled else { return }
                note = "暂用原文线索 · \(error.localizedDescription)"
            }
            working = false
        }
    }
    func loadTerms() {
        guard termTask == nil else { return }
        readingTerms = true
        termTask = Task {
            do {
                let selected = focus.map { id in context.filter { $0.number == id } } ?? context
                let extra = try await LocalModel.shared.terms(selected, excluding: terms)
                try Task.checkCancellation()
                terms += extra
            } catch {
                guard !Task.isCancelled else { return }
                termNote = "拓展释义暂时不可用。"
            }
            readingTerms = false
        }
    }
    func close() { task?.cancel(); termTask?.cancel(); task = nil; termTask = nil; highlight = nil; crop = nil }
    func selectSource(_ id: Int) { selectedSource = id; originalCrop = crop?(id); highlight?(id) }
    func showSource(_ id: Int) { selectSource(id); tab = .text }
}

private let accent = Color(red: 0.08, green: 0.43, blue: 0.36)

struct InspectorView: View {
    @ObservedObject var study: StudyInspector
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "book.pages.fill").font(.system(size: 22)).foregroundStyle(accent)
                Text(study.focus.map { "第 \($0) 段研读" } ?? "整页研读").font(.system(size: 20, weight: .semibold))
                Spacer()
            }.padding(.horizontal, 20).padding(.top, 15)
            Picker("查看内容", selection: $study.tab) {
                ForEach(StudyInspector.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 18).padding(.vertical, 13)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch study.tab {
                        case .logic: logic
                        case .terms: terms
                        case .text: sources
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
                .onChange(of: study.selectedSource) { _, id in
                    if let id { DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) } }
                }
                .onChange(of: study.tab) { _, tab in
                    if tab == .terms { study.loadTerms() }
                    if tab == .text, let id = study.selectedSource ?? study.focus {
                        DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) }
                    }
                }
            }
        }.frame(minWidth: 315, minHeight: 260)
    }
    @ViewBuilder private var logic: some View {
        if study.working {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在结合上下文梳理…").font(.caption) }
        } else {
            Text(study.note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        ForEach(Evidence.titles.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 6) {
                Text(Evidence.titles[index]).font(.headline)
                if let point = study.points.first(where: { $0.index == index }) {
                    Text(point.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let anchor = point.evidence { sourceButton(anchor) }
                } else if !study.evidence[index].isEmpty {
                    ForEach(Array(study.evidence[index].prefix(3).enumerated()), id: \.offset) { _, line in
                        Text(line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        sourceButton(line)
                    }
                } else {
                    Text(study.working ? "正在核对材料…" : "所选材料中未找到明确依据。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if index != Evidence.titles.count - 1 { Divider() }
        }
    }
    private func sourceButton(_ line: EvidenceLine) -> some View {
        Button { study.showSource(line.number) } label: {
            Label("查看第 \(line.number) 段依据", systemImage: "arrow.up.left.square").font(.caption)
        }.buttonStyle(.plain).foregroundStyle(accent).help(line.text)
    }
    @ViewBuilder private var terms: some View {
        if study.readingTerms {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在按本页语境释义…").font(.caption) }
        }
        if let note = study.termNote { Text(note).font(.caption).foregroundStyle(.secondary) }
        if study.terms.isEmpty && !study.readingTerms {
            Text("这段材料未提取到专业术语，可在原文对照中查看完整句子。")
                .foregroundStyle(.secondary)
        } else {
            ForEach(study.terms, id: \.english) { term in
                VStack(alignment: .leading, spacing: 4) {
                    Text(term.chinese).font(.headline)
                    Text(term.english).font(.callout).foregroundStyle(accent)
                    Text(term.definition).font(.callout).padding(.top, 3)
                }.textSelection(.enabled)
                Divider()
            }
        }
    }
    @ViewBuilder private var sources: some View {
        ForEach(study.excerpts, id: \.number) { excerpt in
            VStack(alignment: .leading, spacing: 5) {
                Button { study.selectSource(excerpt.number) } label: {
                    Label("第 \(excerpt.number) 段", systemImage: "scope").font(.caption)
                }.buttonStyle(.plain).foregroundStyle(accent)
                if (study.selectedSource ?? study.focus) == excerpt.number, let crop = study.originalCrop {
                    Image(nsImage: crop).resizable().scaledToFit().frame(maxHeight: 130)
                        .accessibilityLabel("原文截图")
                }
                Text(excerpt.source).textSelection(.enabled)
                if let translation = excerpt.chinese, translation != excerpt.source {
                    Text(translation).textSelection(.enabled).font(.callout).foregroundStyle(.secondary)
                }
            }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                .background((study.selectedSource ?? study.focus) == excerpt.number ? accent.opacity(0.09) : .clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .id(excerpt.number)
        }
    }
}
