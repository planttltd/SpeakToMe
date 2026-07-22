import SwiftUI
import ServiceManagement
import ApplicationServices

// SpeakToMe - offline read-aloud. ⌥Esc reads the selection (press again to stop).
// Menu-bar agent only (LSUIElement=1). The Kokoro daemon is spawned/killed by this app.

@main
struct SpeakToMeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            Button("Read Selection  ⌥⎋") { delegate.toggle() }
            Divider()
            Toggle("Launch at Login", isOn: Binding(
                get: { SMAppService.mainApp.status == .enabled },
                set: { on in
                    do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                    catch { NSLog("SpeakToMe login item: \(error.localizedDescription)") }
                }))
            Divider()
            Button("Quit SpeakToMe") { NSApp.terminate(nil) }
        } label: {
            Image(nsImage: AppDelegate.menuIcon())
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let capture = TextCapture()
    private let engine = SpeechEngine()
    private lazy var transport = TransportOverlay(engine: engine)
    private var highlight: HighlightOverlay?
    private var hotkey: Hotkey?
    private var onboarding: Onboarding?

    private var flatWords: [(loc: Int, len: Int)] = []   // all words, absolute UTF-16 ranges
    private var rectCache: [Int: CGRect] = [:]           // word index → AX screen rect (per read)

    func applicationDidFinishLaunching(_ n: Notification) {
        if Bootstrap.shared.isReady && AXIsProcessTrusted() {
            start()
        } else {
            onboarding = Onboarding { [weak self] in self?.start() }   // first-run UI
            onboarding?.show()
        }
    }

    private func start() {
        _ = transport                                      // start observing engine.isActive
        highlight = HighlightOverlay(engine: engine)
        hotkey = Hotkey { [weak self] in self?.toggle() }  // ⌥Esc - armed now that we're trusted
    }

    func applicationWillTerminate(_ n: Notification) {
        DaemonManager.shared.terminate()
    }

    /// ⌥Esc: reading → stop + hide; idle → read the selection.
    func toggle() {
        if engine.isActive { engine.stop(); return }
        guard let sel = capture.capture(), !sel.text.isEmpty else { NSSound.beep(); return }
        let (sentences, words) = Self.plan(sel.text, base: sel.baseUTF16 ?? 0)
        flatWords = words.flatMap { $0 }
        rectCache = [:]
        configureFollowAlong(sel)
        engine.speak(sentences, words: words)
    }

    /// Follow-along highlight, best rung the source app supports:
    ///   1. words have screen bounds → continuous gliding underline (best)
    ///   2. selection is settable → set it per word (native in-place highlight)
    ///   3. neither → read without follow-along
    private func configureFollowAlong(_ sel: CapturedSelection) {
        guard let el = sel.element else { engine.onReadingPosition = nil; return }
        let hasBounds = flatWords.first.flatMap { capture.bounds(el, location: $0.loc, length: $0.len) } != nil
        if hasBounds {
            engine.onReadingPosition = { [weak self] pos in self?.glideUnderline(el, pos.word, pos.frac) }
        } else if capture.isSelectionSettable(el) {
            var last = -1
            engine.onReadingPosition = { [weak self] pos in
                guard let self, pos.word != last, pos.word < self.flatWords.count else { return }
                last = pos.word
                let w = self.flatWords[pos.word]
                self.capture.highlight(el, location: w.loc, length: w.len)
            }
        } else {
            engine.onReadingPosition = nil
        }
    }

    /// AX word rect, cached per read (cheap: one AX call per word, not per frame).
    private func cachedRect(_ el: AXUIElement, _ i: Int) -> CGRect? {
        if let r = rectCache[i] { return r }
        guard i >= 0, i < flatWords.count else { return nil }
        let w = flatWords[i]
        let r = capture.bounds(el, location: w.loc, length: w.len)
        if let r { rectCache[i] = r }
        return r
    }

    /// Interpolate the underline between the current word and the next by `frac` - but never
    /// across a line break (that's the weird stretch at line ends).
    private func glideUnderline(_ el: AXUIElement, _ i: Int, _ frac: Double) {
        guard let a = cachedRect(el, i) else { return }
        var rect = a
        if let b = cachedRect(el, i + 1), abs(b.origin.y - a.origin.y) < a.height * 0.6 {
            let cx = a.midX + (b.midX - a.midX) * CGFloat(frac)
            let wdt = a.width + (b.width - a.width) * CGFloat(frac)
            rect = CGRect(x: cx - wdt / 2, y: a.origin.y, width: wdt, height: a.height)
        }
        highlight?.place(axRect: rect)
    }

    /// Sentences (trimmed, for synthesis) + each sentence's words as absolute UTF-16 ranges in
    /// the source (base = selection start), for word-level follow-along highlighting.
    static func plan(_ text: String, base: Int) -> (sentences: [String], words: [[(loc: Int, len: Int)]]) {
        var sentences: [String] = []; var words: [[(loc: Int, len: Int)]] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sub, sRange, _, _ in
            guard let sub, case let t = sub.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
            var ws: [(loc: Int, len: Int)] = []
            text.enumerateSubstrings(in: sRange, options: .byWords) { _, wRange, _, _ in
                let ns = NSRange(wRange, in: text)
                ws.append((base + ns.location, ns.length))
            }
            if ws.isEmpty { let ns = NSRange(sRange, in: text); ws = [(base + ns.location, ns.length)] }
            sentences.append(t); words.append(ws)
        }
        if sentences.isEmpty {
            let ns = NSRange(text.startIndex..<text.endIndex, in: text)
            return ([text], [[(base + ns.location, ns.length)]])
        }
        return (sentences, words)
    }

    /// Menu-bar template icon (thick waveform bars) from Resources.
    static func menuIcon() -> NSImage {
        if let path = Bundle.main.path(forResource: "menubar", ofType: "png"),
           let img = NSImage(contentsOfFile: path) {
            img.isTemplate = true
            img.size = NSSize(width: 18, height: 18)
            return img
        }
        let f = NSImage(systemSymbolName: "waveform", accessibilityDescription: "SpeakToMe")!
        f.isTemplate = true
        return f
    }
}
