import AppKit
import Carbon
import ImageIO
import ScreenCaptureKit
import SwiftUI

final class GlobalShortcut {
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let perform: () -> Void
    init(action: @escaping () -> Void) { perform = action }

    func register() -> Bool {
        if let registration { UnregisterEventHotKey(registration); self.registration = nil }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
                guard let event, let user else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == 0x59445551, id.id == 1 else { return OSStatus(eventNotHandledErr) }
                let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(user).takeUnretainedValue()
                DispatchQueue.main.async { shortcut.perform() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard result == noErr else { return false }
        }
        let id = EventHotKeyID(signature: 0x59445551, id: 1)
        return RegisterEventHotKey(Self.keyCodeForQ(), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &registration) == noErr
    }
    private static func keyCodeForQ() -> UInt32 {
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return UInt32(kVK_ANSI_Q) }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        return CFDataGetBytePtr(data).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            for key in UInt16(0)..<UInt16(128) {
                var dead: UInt32 = 0, actual = 0, chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &actual, &chars)
                if status == noErr, actual == 1, chars[0] == 113 { return UInt32(key) }
            }
            return UInt32(kVK_ANSI_Q)
        }
    }
    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}

private final class ScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    // A borderless macOS window would otherwise be constrained below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    private var item: NSStatusItem!
    private var shortcut: GlobalShortcut!
    private var welcome: NSWindow?
    private var overlay: ScreenWindow?
    private var side: NSPanel?
    private var study: StudyInspector?
    private var page: ReadingPage?
    private var previousApp: NSRunningApplication?
    private var capture: Task<Void, Never>?
    private var captureID = UUID()
    private var keyMonitor: Any?
    @Published var hotKeyWorks = true
    @Published var allowed = false
    @Published var asked = UserDefaults.standard.bool(forKey: "hasRequestedScreen")
    @Published var message: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "映读")
        icon?.isTemplate = true
        item.button?.image = icon; item.button?.toolTip = "映读 · ⌥ Q 翻译当前屏幕"
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "") {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key); entry.target = self
        }
        add("翻译当前屏幕    ⌥ Q", #selector(toggle))
        add("试读教材示例", #selector(demo))
        menu.addItem(.separator())
        add("使用说明与权限…", #selector(showWelcome))
        add("退出映读", #selector(quit), "q")
        item.menu = menu
        shortcut = GlobalShortcut { [weak self] in self?.toggle() }
        hotKeyWorks = shortcut.register()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, overlay != nil || capture != nil else { return event }
            if event.keyCode == 53 { stop(); return nil }
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(inputSourceChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        allowed = CGPreflightScreenCaptureAccess()
        if !UserDefaults.standard.bool(forKey: "introduced") || !allowed || !hotKeyWorks {
            UserDefaults.standard.set(true, forKey: "introduced"); showWelcome()
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) { allowed = CGPreflightScreenCaptureAccess() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if overlay == nil { showWelcome() }
        return true
    }
    @objc private func inputSourceChanged() { hotKeyWorks = shortcut.register() }
    @objc private func screenChanged() { if page != nil || capture != nil { stop(restore: false) } }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        stop(restore: false)
        LocalModel.shared.shutdown()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
    private var pointedScreen: NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main
    }

    @objc func showWelcome() {
        if page != nil || capture != nil { stop(restore: false) }
        allowed = CGPreflightScreenCaptureAccess()
        if welcome == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 448, height: 358),
                               styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            win.title = "映读"; win.titleVisibility = .hidden; win.titlebarAppearsTransparent = true
            win.isMovableByWindowBackground = true; win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: WelcomeView(app: self))
            win.center(); welcome = win
        }
        NSApp.activate(); welcome?.makeKeyAndOrderFront(nil)
    }
    func permissionAction() {
        if CGPreflightScreenCaptureAccess() { allowed = true; message = nil; welcome?.orderOut(nil); return }
        if !asked {
            asked = true; UserDefaults.standard.set(true, forKey: "hasRequestedScreen")
            allowed = CGRequestScreenCaptureAccess()
            if allowed { message = nil; welcome?.orderOut(nil); return }
        }
        message = "在录屏权限列表里开启「映读」。如果 macOS 提示重新打开，请按系统提示操作。"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggle() {
        if page != nil || capture != nil { stop(); return }
        guard CGPreflightScreenCaptureAccess() else {
            message = "先允许截屏，再回到教材按 ⌥ Q。"; showWelcome(); return
        }
        guard let screen = pointedScreen, let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        welcome?.orderOut(nil); message = nil
        let token = UUID(); captureID = token
        capture = Task {
            do {
                // Give a menu-initiated capture time to dismiss the menu.
                try await Task.sleep(nanoseconds: 100_000_000)
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else {
                    throw ReadingError("显示器已变更，请重新截屏。")
                }
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                filter.includeMenuBar = true
                let config = SCStreamConfiguration()
                config.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
                config.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
                config.showsCursor = false; config.capturesAudio = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                try Task.checkCancellation()
                guard captureID == token else { return }
                capture = nil
                present(image, on: screen)
            } catch {
                guard captureID == token, !Task.isCancelled else { return }
                capture = nil; message = "截屏未成功。\(error.localizedDescription)"; showWelcome()
            }
        }
    }

    @objc func demo() {
        stop(restore: false)
        guard let screen = pointedScreen, let url = Bundle.main.url(forResource: "Lesson", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        welcome?.orderOut(nil)
        // Letterbox the fixture to the display so the example keeps the same aspect ratio as its source.
        let size = screen.frame.size, scale = min(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        let factor = screen.backingScaleFactor
        let w = Int((size.width * factor).rounded()), h = Int((size.height * factor).rounded())
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        c.setFillColor(CGColor(gray: 0.12, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let drawn = CGSize(width: CGFloat(image.width)*scale*factor, height: CGFloat(image.height)*scale*factor)
        c.draw(image, in: CGRect(x: (CGFloat(w)-drawn.width)/2, y: (CGFloat(h)-drawn.height)/2, width: drawn.width, height: drawn.height))
        if let demoImage = c.makeImage() { present(demoImage, on: screen) }
    }
    private func present(_ image: CGImage, on screen: NSScreen) {
        let reader = ReadingPage(image, size: screen.frame.size)
        reader.inspect = { [weak self] in self?.openStudy(focus: $0) }
        reader.dismiss = { [weak self] in self?.stop() }
        let win = ScreenWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.isOpaque = true; win.hasShadow = false; win.isReleasedWhenClosed = false
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.backgroundColor = .black; win.animationBehavior = .none
        win.contentView = NSHostingView(rootView: OverlayView(page: reader))
        win.setFrame(screen.frame, display: true)
        overlay = win; page = reader
        NSApp.activate(); win.makeKeyAndOrderFront(nil); reader.start()
    }
    private func openStudy(focus: Int?) {
        guard let page, let overlay, let screen = overlay.screen else { return }
        closeStudy()
        let model = StudyInspector(excerpts: page.excerpts(), focus: focus)
        model.highlight = { [weak page] in page?.highlighted = $0 }
        model.crop = { [weak page] id in
            guard let page, let block = page.passages.first(where: { $0.id == id }) else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: page.image.width, height: page.image.height)
            let r = PageGeometry.rect(block.wholeBox, in: bounds.size)
            let topLeft = CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
            guard let crop = page.image.cropping(to: topLeft.insetBy(dx: -4, dy: -4).integral.intersection(bounds)) else { return nil }
            return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
        }
        if let focus { model.selectSource(focus) }
        let visible = screen.visibleFrame
        let width = min(412, visible.width - 24), height = min(660, visible.height - 38)
        let selected = page.passages.first { $0.id == focus }?.wholeBox
        let left = (selected?.midX ?? 0) > 0.5
        let frame = NSRect(x: left ? visible.minX + 16 : visible.maxX - width - 16,
                           y: max(visible.minY + 12, visible.midY - height/2), width: width, height: height)
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "映读 · 学科研读"; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: overlay.level.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: 325, height: 310)
        panel.contentView = NSHostingView(rootView: InspectorView(study: model))
        panel.delegate = self; study = model; side = panel
        page.highlighted = focus
        panel.makeKeyAndOrderFront(nil); model.start()
    }
    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === side {
            closeStudy(); overlay?.makeKeyAndOrderFront(nil)
        }
    }
    private func closeStudy() {
        study?.close(); study = nil
        side?.delegate = nil; side?.orderOut(nil); side?.contentView = nil; side = nil
        page?.highlighted = nil
    }
    private func stop(restore: Bool = true) {
        captureID = UUID(); capture?.cancel(); capture = nil
        closeStudy(); page?.close(); page = nil
        overlay?.orderOut(nil); overlay?.contentView = nil; overlay = nil
        LocalModel.shared.releaseMemory()
        if restore, NSApp.isActive, let previousApp, previousApp != .current { previousApp.activate() }
        previousApp = nil
    }
}

private struct WelcomeView: View {
    @ObservedObject var app: Desktop
    private let green = Color(red: 0.12, green: 0.36, blue: 0.31)
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("映读").font(.system(size: 25, weight: .semibold))
                    Text("屏幕翻译与学科研读").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 7) {
                ForEach(["⌥ option", "Q"], id: \.self) { key in
                    Text(key).font(.system(size: 17, weight: .medium, design: .rounded)).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.background, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.16)))
                }
                Text("翻译指针所在的屏幕").font(.headline).padding(.leading, 4)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(green.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            Text("中文显示在原文位置。点一段查看术语和推导，或选「整页思路」串起各步。按 Esc 回到教材。")
                .font(.callout).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            if !app.hotKeyWorks {
                Text("⌥ Q 已被占用。可从菜单栏翻译，或释放组合键后重新打开映读。").font(.caption).foregroundStyle(.orange)
            }
            if let message = app.message { Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(app.allowed ? "开始使用" : (app.asked ? "打开录屏权限" : "允许截屏")) { app.permissionAction() }
                    .buttonStyle(.borderedProminent).tint(green).controlSize(.large)
                Button("试读一页") { app.demo() }.controlSize(.large)
                Spacer()
            }
            Text("截屏、翻译和分析均在本机完成。").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 18).frame(width: 448)
    }
}
