import Foundation

/// Owns the Kokoro voice daemon: spawns it on first use (as a child of this app, not a
/// Terminal), and kills it after a few minutes idle so sitting in the background costs
/// nothing but RAM we've already released. Paths are injected at build time (Info.plist).
@MainActor
final class DaemonManager {
    static let shared = DaemonManager()
    private let port = 8765
    private var proc: Process?
    private var idleTimer: Timer?

    /// Ensure the daemon is up and answering. Spawns + waits if needed. Returns false on failure.
    func ensureReady() async -> Bool {
        idleTimer?.invalidate(); idleTimer = nil
        if await health() { return true }
        spawn()
        for _ in 0..<600 {                              // up to ~30s for cold model load
            if await health() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)   // fine-grained: a 250ms tick wasted ~125ms of the wait
        }
        return false
    }

    /// Unload the voice after the idle period set in Preferences (cancelled if used again first).
    /// The trade is RAM for latency, not battery: loaded it costs ~600MB and no CPU (uvicorn parks
    /// in kqueue, no timers), unloaded the next read pays ~1.5s to warm up again.
    func scheduleIdleShutdown() {
        idleTimer?.invalidate(); idleTimer = nil
        let seconds = Prefs.idleSeconds
        guard seconds.isFinite else { return }                 // "Keep on"
        idleTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.terminate() }
        }
    }

    func terminate() {
        idleTimer?.invalidate(); idleTimer = nil
        proc?.terminate(); proc = nil
    }

    private func spawn() {
        if let p = proc, p.isRunning { return }
        let py = Bootstrap.shared.venvPython
        let serve = Bootstrap.shared.servePath
        guard FileManager.default.isExecutableFile(atPath: py.path) else {
            NSLog("SpeakToMe: python env not ready"); return
        }
        let p = Process()
        p.executableURL = py
        p.arguments = [serve.path]
        var env = ProcessInfo.processInfo.environment
        env["HF_HOME"] = Bootstrap.shared.support.appendingPathComponent(".hf").path   // same model cache as setup
        // The weights are already cached (Bootstrap runs --warmup), so skip HuggingFace's
        // revision check: ~255ms of network per spawn, and on a captive portal it can stall
        // the whole launch. An offline app shouldn't be phoning home anyway.
        env["HF_HUB_OFFLINE"] = "1"
        p.environment = env
        // Log to a file, not /dev/null - when synthesis breaks on someone's machine this
        // is the only forensics there is.
        let logDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
        let logURL = logDir.appendingPathComponent("SpeakToMe-daemon.log")
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)   // truncate per spawn
        let log = (try? FileHandle(forWritingTo: logURL)) ?? FileHandle.nullDevice
        p.standardOutput = log
        p.standardError = log
        do { try p.run(); proc = p } catch { NSLog("SpeakToMe: daemon spawn failed: \(error)") }
    }

    private func health() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}
