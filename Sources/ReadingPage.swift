import AppKit
import SwiftUI

@MainActor
final class ReadingPage: ObservableObject {
    let image: CGImage
    let size: CGSize
    private(set) var passages: [Passage] = []
    private(set) var painted: [Int: [PaintedLine]] = [:]
    private let palette: PagePalette?
    private var work: Task<Void, Never>?
    private var alive = true
    @Published var revision = 0
    @Published var status = "正在识别页面…"
    @Published var busy = true
    @Published var original = false
    @Published var highlighted: Int?
    @Published var failed = false
    var inspect: ((Int?) -> Void)?
    var dismiss: (() -> Void)?

    init(_ image: CGImage, size: CGSize) {
        self.image = image; self.size = size; self.palette = PagePalette(image)
    }

    func start() {
        work?.cancel()
        passages.removeAll(); painted.removeAll(); highlighted = nil; revision += 1
        failed = false; busy = true; status = "正在识别页面…"
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let found = try await PageOCR.read(image)
                try Task.checkCancellation()
                passages = found
                guard !found.isEmpty else {
                    status = "这张截图里没有识别到文字"; busy = false; return
                }
                for passage in found { if let zh = passage.chinese { paint(passage, translation: zh) } }
                revision += 1
                let pending = found.filter { !$0.keepPixels && $0.chinese == nil }
                var ready = 0, failures = 0
                if !pending.isEmpty {
                    status = "正在翻译 0 / \(pending.count)"
                    try await PageTranslator.translate(pending) { [weak self] id, chinese in
                        guard let self, alive, !Task.isCancelled, let index = passages.firstIndex(where: { $0.id == id }) else { return }
                        if let chinese {
                            passages[index].chinese = chinese
                            paint(passages[index], translation: chinese)
                        } else { failures += 1 }
                        ready += 1; revision += 1
                        status = "正在翻译 \(ready) / \(pending.count)"
                    }
                }
                try Task.checkCancellation()
                busy = false; failed = failures > 0
                let inInspector = painted.values.filter(\.isEmpty).count
                if failures > 0 { status = "有 \(failures) 段待重译" }
                else if inInspector > 0 { status = "简体中文 · \(inInspector) 段点读全文" }
                else { status = pending.isEmpty && painted.isEmpty ? "可点段落研读" : "简体中文" }
            } catch is CancellationError { return }
            catch {
                guard alive, !Task.isCancelled else { return }
                busy = false; failed = true
                status = error.localizedDescription
            }
        }
    }

    private func paint(_ passage: Passage, translation: String) {
        guard !passage.keepPixels, translation != passage.source else { return }
        painted[passage.id] = PagePainter.lines(for: passage, translation: translation, size: size, palette: palette)
    }
    func excerpts() -> [Excerpt] {
        passages.map { Excerpt(number: $0.id, source: $0.source, chinese: $0.chinese) }
    }
    func close() {
        alive = false; work?.cancel(); work = nil
        inspect = nil; dismiss = nil; painted.removeAll()
    }
}

final class PageCanvas: NSView {
    var page: ReadingPage?
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let page, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: bounds.width / page.size.width, y: bounds.height / page.size.height)
        context.draw(page.image, in: CGRect(origin: .zero, size: page.size))
        if !page.original {
            for passage in page.passages {
                for line in page.painted[passage.id] ?? [] { line.draw(in: context) }
            }
        }
        if let id = page.highlighted, let passage = page.passages.first(where: { $0.id == id }) {
            context.setStrokeColor(NSColor.systemTeal.cgColor)
            context.setLineWidth(1.25)
            for line in passage.lines {
                let rect = PageGeometry.rect(line.box, in: page.size).insetBy(dx: -1, dy: -1)
                context.stroke(rect)
            }
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard let page else { return }
        let point = convert(event.locationInWindow, from: nil)
        let unit = CGPoint(x: point.x / bounds.width, y: point.y / bounds.height)
        if let hit = page.passages.first(where: { $0.lines.contains(where: { $0.box.contains(unit) }) }) {
            page.inspect?(hit.id)
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct CanvasHost: NSViewRepresentable {
    @ObservedObject var page: ReadingPage
    func makeNSView(context: Context) -> PageCanvas { let view = PageCanvas(); view.page = page; return view }
    func updateNSView(_ nsView: PageCanvas, context: Context) { nsView.page = page; nsView.needsDisplay = true }
}

struct OverlayView: View {
    @ObservedObject var page: ReadingPage
    var body: some View {
        ZStack(alignment: .bottom) {
            CanvasHost(page: page).frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 12) {
                if page.busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "text.viewfinder").foregroundStyle(Color.mint) }
                Text(page.status).font(.system(size: 12, weight: .medium)).lineLimit(2)
                if page.failed {
                    Button("重试") { page.start() }
                }
                Divider().frame(height: 15)
                Button { page.original.toggle() } label: {
                    Label(page.original ? "看译文" : "看原文", systemImage: "rectangle.on.rectangle")
                }
                Button { page.inspect?(nil) } label: { Label("整页思路", systemImage: "book.pages") }
                    .disabled(page.passages.isEmpty)
                Divider().frame(height: 15)
                Button { page.dismiss?() } label: { Text("退出 Esc").font(.system(size: 11)) }
                    .help("退出译文，回到原页面")
            }
            .buttonStyle(.plain).font(.system(size: 12)).padding(.horizontal, 15).padding(.vertical, 10)
            .foregroundStyle(.white).background(.black.opacity(0.87), in: Capsule())
            .shadow(color: .black.opacity(0.17), radius: 6, y: 2)
            .padding(.horizontal, 12).padding(.bottom, 12)
        }.ignoresSafeArea()
    }
}
