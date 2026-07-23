import AVFoundation
import QuartzCore

/// Sentence-paced TTS with a seekable buffer and a *continuous* reading-position tracker.
///
/// Audio is synthesized one sentence ahead of playback. A 60fps timer estimates the true
/// playhead between audio chunks (reference frame + wall-clock × rate, resynced each chunk),
/// maps it to a global word index + fraction-into-word, and reports it via `onReadingPosition`
/// so the highlight can glide smoothly rather than hop per word. Word timing within a sentence
/// is estimated by character length (Kokoro gives no word timestamps).
@MainActor
final class SpeechEngine: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var level: Float = 0                                   // smoothed amplitude
    @Published var rate: Float = 1.0 { didSet { timePitch.rate = rate; resyncClock() } }

    /// Continuous position: global word index + fraction (0…1) into that word.
    var onReadingPosition: (((word: Int, frac: Double)) -> Void)?

    /// True once playback reached the end (pill lingering before auto-dismiss).
    var isFinished: Bool { endScheduled }

    private let sr: Double = 24_000
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format: AVAudioFormat

    private var samples: [Float] = []
    private var synthesisDone = false
    private var sentenceStartFrame: [Int] = []
    private var wordsBySentence: [[(loc: Int, len: Int)]] = []
    private var wordOffsets: [Int] = []                  // global index of each sentence's first word

    private let chunk = 2_400
    private let queueAhead = 8
    private var scheduledFrame = 0
    private var playedFrame = 0
    private var job: Task<Void, Never>?
    private var gen = 0
    private var playToken = 0
    private var endScheduled = false

    private var clockFrame = 0
    private var clockTime: CFTimeInterval = 0
    private var posTimer: Timer?

    init() {
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr,
                               channels: 1, interleaved: false)!
        engine.attach(player); engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        timePitch.rate = rate
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData else { return }
            let n = Int(buf.frameLength); var s: Float = 0
            for i in 0..<n { s += ch[0][i] * ch[0][i] }
            let rms = n > 0 ? (s / Float(n)).squareRoot() : 0
            Task { @MainActor in self?.pushLevel(min(1, pow(rms * 9, 0.75))) }   // magnified + eased
        }
    }

    /// Smooth the amplitude (EMA) - the waveform view staggers this across its bars.
    private func pushLevel(_ v: Float) {
        level = level * 0.6 + v * 0.4
    }

    // MARK: - control

    func speak(_ sentences: [String], words: [[(loc: Int, len: Int)]]) {
        reset()
        guard !sentences.isEmpty else { return }
        wordsBySentence = words
        wordOffsets = []; var acc = 0
        for ws in words { wordOffsets.append(acc); acc += ws.count }
        gen += 1; playToken += 1; let myGen = gen
        isActive = true; isLoading = true
        job = Task { await run(sentences, myGen) }
    }

    func stop() {
        job?.cancel(); job = nil
        gen += 1; playToken += 1
        stopPosTimer()
        player.stop(); engine.stop()
        isActive = false; isPlaying = false; isLoading = false
        level = 0
        DaemonManager.shared.scheduleIdleShutdown()
    }

    func togglePause() {
        guard isActive, !isLoading else { return }
        if player.isPlaying { player.pause(); isPlaying = false; stopPosTimer() }
        else { player.play(); isPlaying = true; resyncClock(); startPosTimer() }
    }

    func skip(_ seconds: Double) { seek(toFrame: playedFrame + Int(seconds * sr)) }

    // MARK: - pipeline

    private func run(_ sentences: [String], _ myGen: Int) async {
        guard await DaemonManager.shared.ensureReady() else {
            if myGen == gen { stop() }; return
        }
        do {
            try engine.start(); player.play()
            var next: Task<[Float], Error>? = synth(sentences[0])
            for i in sentences.indices {
                guard let pcm = try await next?.value else { break }
                next = (i + 1 < sentences.count) ? synth(sentences[i + 1]) : nil
                try Task.checkCancellation()
                sentenceStartFrame.append(samples.count)
                samples.append(contentsOf: pcm)
                if i == 0 { isLoading = false; isPlaying = true; resyncClock(); startPosTimer() }
                pump()
            }
        } catch is CancellationError {
            return
        } catch {
            NSLog("SpeakToMe speak: \(error.localizedDescription)")
            if myGen == gen { stop() }; return
        }
        synthesisDone = true
    }

    private func synth(_ sentence: String) -> Task<[Float], Error> {
        Task {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:8765/speak")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(["text": sentence, "voice": Prefs.voice])
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let n = data.count - data.count % 4
            var out = [Float](repeating: 0, count: n / 4)
            _ = out.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 0..<n) }
            return out
        }
    }

    private func pump() {
        while scheduledFrame < samples.count && (scheduledFrame - playedFrame) < chunk * queueAhead {
            let end = min(scheduledFrame + chunk, samples.count)
            let n = end - scheduledFrame
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buf.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { src in
                buf.floatChannelData![0].update(from: src.baseAddress!.advanced(by: scheduledFrame), count: n)
            }
            scheduledFrame = end
            let tok = playToken
            player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.chunkDone(n, tok) }
            }
        }
    }

    private func chunkDone(_ frames: Int, _ tok: Int) {
        guard tok == playToken else { return }
        playedFrame += frames
        resyncClock()                                    // correct the 60fps estimate's drift
        pump()
    }

    private func seek(toFrame f: Int) {
        guard isActive, !samples.isEmpty else { return }
        let target = max(0, min(f, samples.count))
        playToken += 1
        endScheduled = false                             // seeking back in cancels a pending end-dismiss
        player.stop()
        playedFrame = target; scheduledFrame = target
        resyncClock()
        pump()
        if isPlaying { player.play() }
    }

    // MARK: - continuous position

    private func resyncClock() { clockFrame = playedFrame; clockTime = CACurrentMediaTime() }

    private func startPosTimer() {
        stopPosTimer()
        posTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }
    private func stopPosTimer() { posTimer?.invalidate(); posTimer = nil }

    private func tick() {
        let est = min(samples.count, clockFrame + Int((CACurrentMediaTime() - clockTime) * sr * Double(rate)))
        if synthesisDone && est >= samples.count {                    // reached the end → dismiss after a short buffer
            if !endScheduled {
                endScheduled = true
                let g = gen
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    // A new read (gen) or a seek back into the audio (endScheduled) cancels this.
                    guard let self, self.gen == g, self.endScheduled else { return }
                    self.stop()
                }
            }
            return
        }
        guard onReadingPosition != nil, !sentenceStartFrame.isEmpty else { return }
        guard let pos = wordPosition(atFrame: max(0, est)) else { return }
        onReadingPosition?(pos)
    }

    private func wordPosition(atFrame f: Int) -> (word: Int, frac: Double)? {
        var si = 0
        while si + 1 < sentenceStartFrame.count && sentenceStartFrame[si + 1] <= f { si += 1 }
        guard si < wordsBySentence.count else { return nil }
        let words = wordsBySentence[si]
        guard !words.isEmpty, si < wordOffsets.count else { return nil }
        let start = sentenceStartFrame[si]
        let end = (si + 1 < sentenceStartFrame.count) ? sentenceStartFrame[si + 1] : max(samples.count, start + 1)
        let fs = end > start ? Double(f - start) / Double(end - start) : 0
        let total = max(1, words.reduce(0) { $0 + $1.len })
        var cum = 0
        for (j, w) in words.enumerated() {
            let lo = Double(cum) / Double(total), hi = Double(cum + w.len) / Double(total)
            if fs < hi || j == words.count - 1 {
                let wf = hi > lo ? min(1, max(0, (fs - lo) / (hi - lo))) : 0
                return (wordOffsets[si] + j, wf)
            }
            cum += w.len
        }
        return nil
    }

    private func reset() {
        job?.cancel(); job = nil
        stopPosTimer()
        player.stop()
        samples.removeAll(); sentenceStartFrame.removeAll(); wordsBySentence.removeAll(); wordOffsets.removeAll()
        synthesisDone = false; endScheduled = false
        scheduledFrame = 0; playedFrame = 0
        level = 0
    }
}
