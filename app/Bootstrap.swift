import Foundation

/// First-run setup: builds a self-contained Python env in Application Support using the
/// bundled `uv` (which installs its own Python 3.12 - the user needs nothing preinstalled),
/// installs the sidecar deps, and pre-downloads the voice model. Streams progress to the UI.
@MainActor
final class Bootstrap: ObservableObject {
    static let shared = Bootstrap()

    enum Phase: Equatable { case idle, env, deps, model, ready, failed(String) }
    @Published var phase: Phase = .idle
    @Published var line: String = ""            // latest progress line

    var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpeakToMe", isDirectory: true)
    }
    var venvPython: URL { support.appendingPathComponent(".venv/bin/python") }
    var servePath: URL { Bundle.main.url(forResource: "serve", withExtension: "py")! }

    private var uv: URL { Bundle.main.url(forResource: "uv", withExtension: nil)! }
    private var requirements: URL { Bundle.main.url(forResource: "requirements", withExtension: "txt")! }

    /// Bump when requirements.txt or the model changes. A new key makes existing installs see
    /// onboarding once and re-run setup (venv reused, deps upgraded in place); a silent background
    /// upgrade would need its own progress UI.
    private static let envVersion = 2
    private var readyKey: String { "envReady-\(Self.envVersion)" }

    /// Ready = env built and marked complete on a prior run.
    var isReady: Bool {
        FileManager.default.isExecutableFile(atPath: venvPython.path)
            && UserDefaults.standard.bool(forKey: readyKey)
    }

    func run() async {
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let venv = support.appendingPathComponent(".venv").path

            phase = .env
            if !FileManager.default.isExecutableFile(atPath: venvPython.path) {
                try await sh(uv.path, ["venv", "--python", "3.12", venv])       // create only if absent
            }

            phase = .deps
            // VIRTUAL_ENV targets the venv reliably; `--python <venv-symlink>` resolves out to the
            // base interpreter and uv then refuses ("no virtual environment found").
            try await sh(uv.path, ["pip", "install", "-r", requirements.path], extraEnv: ["VIRTUAL_ENV": venv])
            try await sh(venvPython.path, ["-m", "spacy", "download", "en_core_web_sm"])
            // misaki[en] drags in torch via spacy-curated-transformers, but the transformer G2P
            // path is never used (trf=False). Dropping all three cuts ~1s off every daemon start
            // (spaCy stops importing torch while scanning entry points), 166MB of RSS and 500MB
            // of disk. Must remove the spacy plugin too - spaCy imports it even with torch gone.
            try await sh(uv.path, ["pip", "uninstall", "torch", "curated-transformers",
                                   "spacy-curated-transformers"], extraEnv: ["VIRTUAL_ENV": venv])

            phase = .model
            try await sh(venvPython.path, [servePath.path, "--warmup"])

            UserDefaults.standard.set(true, forKey: readyKey)
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Run a process, streaming merged stdout/stderr into `line`. Throws on non-zero exit.
    private func sh(_ exe: String, _ args: [String], extraEnv: [String: String] = [:]) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["UV_CACHE_DIR"] = support.appendingPathComponent(".uv-cache").path
        env["HF_HOME"] = support.appendingPathComponent(".hf").path
        for (k, v) in extraEnv { env[k] = v }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            guard let s = String(data: h.availableData, encoding: .utf8) else { return }
            for raw in s.split(whereSeparator: \.isNewline) where !raw.isEmpty {
                let t = String(raw)
                Task { @MainActor in Bootstrap.shared.line = t }
            }
        }
        try p.run()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in c.resume() }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        if p.terminationStatus != 0 {
            throw NSError(domain: "Bootstrap", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey:
                            "\((exe as NSString).lastPathComponent) failed (\(p.terminationStatus)). Last: \(line)"])
        }
    }
}
