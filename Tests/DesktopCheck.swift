import AppKit
import Carbon
import SwiftUI

// Runs in a test bundle containing only the packaged lesson. The screenshot path is never invoked.
@main struct DesktopCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let desktop = Desktop()
        app.delegate = desktop
        DispatchQueue.main.async {
            Task { @MainActor in
                do {
                    try await run(desktop)
                    print("PASS menu-bar startup, Option-Q registration/dispatch, original view, inspector, Escape and cancel")
                    NSApp.terminate(nil)
                } catch {
                    fputs("UI CHECK: \(error.localizedDescription)\n", stderr)
                    LocalModel.shared.shutdown(); exit(1)
                }
            }
        }
        withExtendedLifetime(desktop) { app.run() }
    }
    @MainActor static func run(_ desktop: Desktop) async throws {
        func check(_ ok: @autoclosure () -> Bool, _ why: String) throws {
            if !ok() { throw ReadingError(why) }
        }
        func reader() -> (NSWindow, ReadingPage)? {
            for win in NSApp.windows {
                if let view = win.contentView as? NSHostingView<OverlayView> { return (win, view.rootView.page) }
            }
            return nil
        }
        // Let the normal application delegate finish setting up its menu and shortcut.
        try await Task.sleep(nanoseconds: 350_000_000)
        try check(desktop.hotKeyWorks, "Option + Q is already occupied or did not register")
        desktop.demo()
        guard let (window, page) = reader() else { throw ReadingError("Missing demo overlay") }
        // The test uses its own synthetic foreground window. Hide it immediately during inference.
        window.alphaValue = 0; window.ignoresMouseEvents = true
        let deadline = Date().addingTimeInterval(100)
        while page.busy && Date() < deadline { try await Task.sleep(nanoseconds: 180_000_000) }
        try check(!page.busy && !page.failed && !page.painted.isEmpty, "Demo did not produce translated glyphs")
        let translated = page.passages.first { !$0.keepPixels && $0.source.count > 45 && $0.chinese != nil }!
        let frame = window.frame
        page.original = true
        try check(window.frame == frame, "Original view moved the page")
        page.original = false
        page.inspect?(translated.id)
        guard let side = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<InspectorView> }),
              let host = side.contentView as? NSHostingView<InspectorView> else { throw ReadingError("Missing inspector") }
        side.alphaValue = 0; side.ignoresMouseEvents = true
        try check(page.highlighted == translated.id && window.frame == frame, "Inspecting a paragraph changed its position")
        host.rootView.study.showSource(translated.id)
        try check(host.rootView.study.originalCrop != nil, "No original screenshot evidence")
        // Post Escape into this app's own event queue. The normal local monitor handles it.
        if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: side.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53) { NSApp.postEvent(esc, atStart: false) }
        try await Task.sleep(nanoseconds: 200_000_000)
        try check(reader() == nil && !side.isVisible, "Esc did not close both reading windows")
        desktop.demo()
        guard let (again, _) = reader() else { throw ReadingError("Cannot reopen") }
        again.alphaValue = 0; again.ignoresMouseEvents = true
        var event: EventRef?
        try check(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event) == noErr, "Cannot create hotkey event")
        var id = EventHotKeyID(signature: 0x59445551, id: 1)
        SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
        let handled = SendEventToEventTarget(event, GetApplicationEventTarget())
        ReleaseEvent(event)
        try await Task.sleep(nanoseconds: 200_000_000)
        try check(handled == noErr && reader() == nil, "Hotkey did not cancel the active capture session")
    }
}
