import AppKit
import ApplicationServices

/// What we grabbed from the frontmost app's focused element.
struct CapturedSelection {
    let element: AXUIElement?   // focused element, for in-place highlight
    let text: String
    let baseUTF16: Int?         // selection start offset; nil if the app doesn't expose ranges
}

/// Reads the highlighted text (and its range) straight through Accessibility - no clipboard.
final class TextCapture {

    /// The app that owns the selection. Frontmost is right for the hotkey; when our own menu is
    /// up *we* are frontmost, so remember whoever we interrupted.
    private var lastOther: NSRunningApplication?
    private var observer: NSObjectProtocol?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.processIdentifier != NSRunningApplication.current.processIdentifier else { return }
                self?.lastOther = app
            }
    }
    deinit { if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }

    private var target: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.processIdentifier != NSRunningApplication.current.processIdentifier { return front }
        return lastOther
    }

    /// Selection via AX. Range comes along when the app supports it (native Cocoa apps);
    /// Electron/web apps give text but no range, so highlight is skipped there.
    func capture() -> CapturedSelection? {
        guard AXIsProcessTrusted() else { return nil }
        let target = self.target

        // Ask the owning app directly. The system-wide focused element is flakier (it returns
        // kAXErrorCannotComplete against slow-to-answer apps, and points at *us* while our menu is open).
        var focused: CFTypeRef?
        guard let pid = target?.processIdentifier,
              AXUIElementCopyAttributeValue(
                AXUIElementCreateApplication(pid),
                kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else {
            if let t = clipboardFallback(target) { return CapturedSelection(element: nil, text: t, baseUTF16: nil) }
            return nil
        }
        let el = element as! AXUIElement

        var textRef: CFTypeRef?
        let terr = AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &textRef)
        guard terr == .success, let text = textRef as? String, !text.isEmpty else {
            // Expected for WebKit and Electron: Safari's AXWebArea answers kAXErrorNoValue even with
            // the whole page selected, because WebKit exposes the selection as text markers instead.
            NSLog("SpeakToMe capture: AX selectedText unavailable (err \(terr.rawValue)) → clipboard")
            if let t = clipboardFallback(target) { return CapturedSelection(element: nil, text: t, baseUTF16: nil) }
            return nil
        }
        NSLog("SpeakToMe capture: AX selectedText len \(text.count)")

        var base: Int? = nil
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
                el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rr = rangeRef, CFGetTypeID(rr) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(rr as! AXValue, .cfRange, &r) { base = r.location }
        }
        return CapturedSelection(element: el, text: text, baseUTF16: base)
    }

    /// Screen bounds (top-left origin) of a text range, when the app exposes geometry.
    /// nil when unsupported (Safari pages, Electron) - the underline is skipped there.
    func bounds(_ element: AXUIElement, location: Int, length: Int) -> CGRect? {
        var range = CFRange(location: location, length: length)
        guard let rangeVal = AXValueCreate(.cfRange, &range) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeVal, &result) == .success,
              let r = result, CFGetTypeID(r) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(r as! AXValue, .cgRect, &rect), !rect.isEmpty else { return nil }
        return rect
    }

    // MARK: - clipboard fallback (Electron/web), clipboard-preserving

    private func clipboardFallback(_ target: NSRunningApplication?) -> String? {
        // ⌘C has to reach the app that owns the selection - if our menu took focus, hand it back.
        if let target, !target.isActive {
            target.activate()
            spin(0.15)
        }

        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = pb.pasteboardItems?.map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        } ?? []

        let before = pb.changeCount
        sendCmdC()
        var waited = 0
        while pb.changeCount == before && waited < 600 { spin(0.015); waited += 15 }   // wait for the copy to land

        // Only trust a FRESH copy. If nothing landed, pb still holds the user's old clipboard;
        // reading that would narrate unrelated text. And a Finder "copy" is file URLs, not prose.
        var text: String? = nil
        if pb.changeCount != before, pb.availableType(from: [.fileURL]) == nil {
            text = pb.string(forType: .string)
        }
        NSLog("SpeakToMe clipboard: copied=\(pb.changeCount != before) len=\(text?.count ?? -1) waited=\(waited)ms")

        pb.clearContents()
        let restored = saved.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (t, data) in entry { item.setData(data, forType: t) }
            return item
        }
        if !restored.isEmpty { pb.writeObjects(restored) }
        return (text?.isEmpty == false) ? text : nil
    }

    /// Wait *without* blocking the main run loop. Our own CGEvent tap (Hotkey) is serviced there,
    /// and an active tap must return each event from its callback - so sleeping here stalls the very
    /// ⌘C we just posted until macOS kills the tap ~1s later. That was the beep + late Edit▸Copy
    /// flash in every app that has no AX selection (Safari pages, WhatsApp).
    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: seconds))
    }

    private func sendCmdC() {
        // nil source + explicit flags so a physically-held modifier (the ⌥ from ⌥Esc) doesn't
        // leak into the synthetic ⌘C and turn it into ⌘⌥C (which doesn't copy).
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)
        let up   = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: false)
        down?.flags = .maskCommand; up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
    }
}
