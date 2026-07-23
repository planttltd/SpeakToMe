import Foundation

/// User settings, backed by UserDefaults. A namespace, not an object - the Preferences view
/// binds straight to @AppStorage, and the engine/daemon just read the current value.
enum Prefs {
    static let voiceKey = "voice"
    static let idleKey  = "idleIndex"

    static let defaultVoice = "am_michael"
    static let defaultIdleIndex = 5          // 30 min

    /// Idle-shutdown stops. `.infinity` = keep the engine loaded (and warm it at launch).
    static let idleChoices: [(label: String, seconds: TimeInterval)] = [
        ("10 sec", 10), ("30 sec", 30), ("1 min", 60), ("5 min", 300),
        ("15 min", 900), ("30 min", 1800), ("1 hour", 3600), ("Keep on", .infinity),
    ]

    /// Kokoro's English voices. First letter: a = American, b = British; second: m/f.
    static let voices: [(id: String, name: String)] = [
        ("am_michael", "Michael - American male"),
        ("am_fenrir",  "Fenrir - American male, deeper"),
        ("am_adam",    "Adam - American male"),
        ("am_echo",    "Echo - American male, softer"),
        ("am_eric",    "Eric - American male"),
        ("am_liam",    "Liam - American male"),
        ("am_onyx",    "Onyx - American male, low"),
        ("am_puck",    "Puck - American male, bright"),
        ("af_heart",   "Heart - American female"),
        ("af_bella",   "Bella - American female"),
        ("af_nicole",  "Nicole - American female, soft"),
        ("af_nova",    "Nova - American female"),
        ("af_sarah",   "Sarah - American female"),
        ("af_sky",     "Sky - American female, light"),
        ("bm_george",  "George - British male, gravitas"),
        ("bm_daniel",  "Daniel - British male"),
        ("bm_fable",   "Fable - British male, warm"),
        ("bm_lewis",   "Lewis - British male"),
        ("bf_emma",    "Emma - British female"),
        ("bf_alice",   "Alice - British female"),
        ("bf_isabella", "Isabella - British female"),
        ("bf_lily",    "Lily - British female, light"),
    ]

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [voiceKey: defaultVoice, idleKey: defaultIdleIndex])
    }

    static var voice: String { UserDefaults.standard.string(forKey: voiceKey) ?? defaultVoice }

    static var idleSeconds: TimeInterval {
        let i = UserDefaults.standard.integer(forKey: idleKey)
        return idleChoices[min(max(i, 0), idleChoices.count - 1)].seconds
    }

    /// "Keep on" also means: have the voice loaded before the first ⌥Esc of the session.
    static var keepEngineWarm: Bool { !idleSeconds.isFinite }
}
