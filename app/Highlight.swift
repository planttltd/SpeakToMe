import AppKit
import Combine

/// Click-through follow-along underline. The engine's 60fps tracker calls `place` with a
/// continuously-interpolated word rect, so the thin blue underline glides smoothly under the
/// text like a snake. Never takes focus or clicks; auto-hides when reading stops.
@MainActor
final class HighlightOverlay {
    private var window: NSWindow?
    private var bag: Set<AnyCancellable> = []

    init(engine: SpeechEngine) {
        engine.$isActive.removeDuplicates()
            .sink { [weak self] active in if !active { self?.hide() } }
            .store(in: &bag)
    }

    /// `rect` is AX screen coords (top-left origin) for the word. No animation - called every
    /// frame with an already-interpolated position.
    func place(axRect rect: CGRect) {
        let w = window ?? make(); window = w
        let primaryH = NSScreen.screens.first?.frame.height ?? rect.maxY
        let cocoaY = primaryH - rect.origin.y - rect.height
        w.setFrame(NSRect(x: rect.minX - 2, y: cocoaY - 2, width: rect.width + 4, height: rect.height + 4),
                   display: true)
        if !w.isVisible { w.orderFrontRegardless() }
    }

    func hide() { window?.orderOut(nil) }

    private func make() -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let v = HighlightView()
        v.wantsLayer = true
        w.contentView = v
        return w
    }
}

private final class HighlightView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let barH: CGFloat = 2, inset: CGFloat = 3
        let rect = NSRect(x: inset, y: 2, width: max(0, bounds.width - inset * 2), height: barH)
        let path = NSBezierPath(roundedRect: rect, xRadius: barH / 2, yRadius: barH / 2)
        NSColor.systemBlue.withAlphaComponent(0.9).setFill()
        path.fill()
    }
}
