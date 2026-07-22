import AppKit
import ApplicationServices

/// What we grabbed from the frontmost app's focused element.
struct CapturedSelection {
    let element: AXUIElement?   // focused element, for in-place highlight
    let text: String
    let baseUTF16: Int?         // selection start offset; nil if the app doesn't expose ranges
}

/// Reads the highlighted text (and its range) straight through Accessibility — no clipboard.
final class TextCapture {

    @discardableResult
    func ensureAccessibilityPermission() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        return AXIsProcessTrustedWithOptions(opts as CFDictionary)
    }

    /// Selection via AX. Range comes along when the app supports it (native Cocoa apps);
    /// Electron/web apps give text but no range, so highlight is skipped there.
    func capture() -> CapturedSelection? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else {
            if let t = clipboardFallback() { return CapturedSelection(element: nil, text: t, baseUTF16: nil) }
            return nil
        }
        let el = element as! AXUIElement

        var textRef: CFTypeRef?
        let terr = AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &textRef)
        guard terr == .success, let text = textRef as? String, !text.isEmpty else {
            NSLog("SpeakToMe capture: AX selectedText unavailable (err \(terr.rawValue)) → clipboard")
            if let t = clipboardFallback() { return CapturedSelection(element: nil, text: t, baseUTF16: nil) }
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

    /// Highlight one sentence in the source app by setting its selected range. Best-effort:
    /// native text views follow along (and scroll); Electron/web silently ignore it.
    func highlight(_ element: AXUIElement, location: Int, length: Int) {
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return }
        AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
    }

    /// Rung 1 probe: will this element accept a programmatic selection change?
    func isSelectionSettable(_ element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let err = AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable)
        return err == .success && settable.boolValue
    }

    /// Rung 2 probe: screen bounds (top-left origin) of a text range, when the app exposes
    /// geometry even though selection is read-only. nil when unsupported.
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

    private func clipboardFallback() -> String? {
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = pb.pasteboardItems?.map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        } ?? []

        let before = pb.changeCount
        sendCmdC()
        var waited = 0
        while pb.changeCount == before && waited < 400 { usleep(15_000); waited += 15 }   // wait for the copy to land
        let text = pb.string(forType: .string)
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

    private func sendCmdC() {
        // nil source + explicit flags so a physically-held modifier (the ⌥ from ⌥Esc) doesn't
        // leak into the synthetic ⌘C and turn it into ⌘⌥C (which doesn't copy).
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)
        let up   = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: false)
        down?.flags = .maskCommand; up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
    }
}
