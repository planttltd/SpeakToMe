import SwiftUI
import ApplicationServices

// SpeakToMe - offline read-aloud. ⌥Esc reads the selection (press again to stop).
// Menu-bar agent only (LSUIElement=1). The Kokoro daemon is spawned/killed by this app.

@main
struct SpeakToMeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(delegate: delegate)
        } label: {
            Image(nsImage: AppDelegate.menuIcon())
        }
        // A Window rather than a Settings scene: only Window takes .hiddenTitleBar, and the hero
        // reads better running to the top edge with just the traffic lights floating on it.
        Window("SpeakToMe", id: "prefs") { PreferencesView() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultPosition(.center)
    }
}

/// Its own view so it can reach `openWindow` from the environment.
private struct MenuContent: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Read Selection  ⌥⎋") { delegate.toggle() }
        Divider()
        Button("Preferences…") {
            NSApp.activate(ignoringOtherApps: true)   // agent apps open windows behind everything otherwise
            openWindow(id: "prefs")
        }
        Divider()
        Button("Quit SpeakToMe") { NSApp.terminate(nil) }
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

    private var capturing = false                        // guards the run-loop spin in TextCapture
    private var flatWords: [(loc: Int, len: Int)] = []   // all words, absolute UTF-16 ranges
    private var rectCache: [Int: CGRect] = [:]           // word index → AX screen rect (per read)

    static private(set) var shared: AppDelegate?

    func applicationDidFinishLaunching(_ n: Notification) {
        Self.shared = self
        Prefs.registerDefaults()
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
        if Prefs.keepEngineWarm {                          // "Keep on": pay the ~1.5s load now, not on first read
            Task { _ = await DaemonManager.shared.ensureReady() }
        }
    }

    /// Sample the current voice from Preferences, through the normal read path.
    func previewVoice() {
        engine.speak(["This is how I sound."], words: [[(0, 20)]])
    }

    func applicationWillTerminate(_ n: Notification) {
        DaemonManager.shared.terminate()
    }

    /// ⌥Esc: reading → stop + hide; idle (or finished, pill lingering) → read the selection.
    func toggle() {
        if engine.isActive && !engine.isFinished { engine.stop(); return }
        guard !capturing else { return }   // capture spins the run loop; a fast second press must not re-enter
        // Start the engine warming *while* we read the selection - on a cold read the clipboard
        // round-trip (50-600ms) would otherwise be spent waiting, then spent again on the spawn.
        Task { _ = await DaemonManager.shared.ensureReady() }
        capturing = true
        let captured = capture.capture()
        capturing = false
        guard let sel = captured, !sel.text.isEmpty else {
            if engine.isActive { engine.stop() }
            else { NSSound.beep(); DaemonManager.shared.scheduleIdleShutdown() }   // nothing read → re-arm the unload
            return
        }
        let (sentences, words) = Self.plan(sel.text, base: sel.baseUTF16 ?? 0)
        flatWords = words.flatMap { $0 }
        rectCache = [:]
        configureFollowAlong(sel)
        engine.speak(sentences, words: words)
    }

    /// Follow-along underline when the source app exposes text geometry over AX; otherwise
    /// read without it. (Deliberately no selection-mutating fallback: rewriting the user's
    /// selection word-by-word during a read destroys their state in the source document.)
    private func configureFollowAlong(_ sel: CapturedSelection) {
        guard let el = sel.element,
              let first = flatWords.first,
              capture.bounds(el, location: first.loc, length: first.len) != nil else {
            engine.onReadingPosition = nil
            return
        }
        engine.onReadingPosition = { [weak self] pos in self?.glideUnderline(el, pos.word, pos.frac) }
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
