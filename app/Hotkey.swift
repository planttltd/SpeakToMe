import AppKit

/// Global ⌥Esc listener via a CGEvent tap. Unlike an NSEvent monitor, a tap can *consume*
/// the keystroke - so it both replaces macOS's own ⌥Esc "Speak selection" and fires our
/// toggle. Requires Accessibility (same grant used to read text).
final class Hotkey {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let onTrigger: () -> Void

    private let escKeyCode: Int64 = 53
    private let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    init?(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.tapDisabledByTimeout.rawValue) |
            (1 << CGEventType.tapDisabledByUserInput.rawValue)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                return Unmanaged<Hotkey>.fromOpaque(refcon)
                    .takeUnretainedValue().handle(type, event)
            },
            userInfo: ctx) else { return nil }

        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }   // macOS disables taps; revive
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown,
           event.getIntegerValueField(.keyboardEventKeycode) == escKeyCode,
           event.flags.intersection(relevant) == .maskAlternate {
            // Swallow autorepeat (held key) without re-triggering, or holding ⌥Esc
            // machine-guns start/stop toggles.
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { self.onTrigger() }
            }
            return nil                                                 // swallow → no system TTS
        }
        return Unmanaged.passUnretained(event)
    }

    deinit {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }
}
