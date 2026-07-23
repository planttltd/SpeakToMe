import SwiftUI
import ServiceManagement

/// The Preferences window: README-style hero, then the three things worth changing -
/// which voice reads, whether it starts at login, and how long the engine stays loaded.
/// Deliberately not a `Form(.grouped)`: that brings its own ScrollView, and this fits in one view.
struct PreferencesView: View {
    @AppStorage(Prefs.voiceKey) private var voice = Prefs.defaultVoice
    @AppStorage(Prefs.idleKey)  private var idleIndex = Prefs.defaultIdleIndex
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 0) {
            hero
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                voiceRow
                Divider()
                loginRow
                Divider()
                idleRow
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        .frame(width: 440)
        .onChange(of: idleIndex) { _, _ in
            // Switching to "Keep on" should warm it now, not at the next launch.
            if Prefs.keepEngineWarm { Task { _ = await DaemonManager.shared.ensureReady() } }
        }
    }

    private var hero: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 72, height: 72)
            Text("SpeakToMe").font(.title2.weight(.semibold))
            Text("Select text anywhere. Press ⌥ Esc.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 20).padding(.bottom, 18).padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }

    private var voiceRow: some View {
        HStack {
            Text("Voice")
            Spacer()
            Picker("", selection: $voice) {
                ForEach(Prefs.voices, id: \.id) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().frame(width: 250)
            .onChange(of: voice) { _, _ in AppDelegate.shared?.previewVoice() }
        }
    }

    private var loginRow: some View {
        HStack {
            Text("Launch at login")
            Spacer()
            Toggle("", isOn: $launchAtLogin)
                .toggleStyle(.switch).labelsHidden()
                .onChange(of: launchAtLogin) { _, on in setLoginItem(on) }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .glassEffect(in: .capsule)                  // same material as the transport pill
        }
    }

    private var idleRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Keep the voice loaded for")
                Spacer()
                Text(Prefs.idleChoices[idleIndex].label).monospacedDigit().bold()
            }
            Slider(value: Binding(get: { Double(idleIndex) },
                                  set: { idleIndex = Int($0.rounded()) }),
                   in: 0...Double(Prefs.idleChoices.count - 1), step: 1)
            HStack {
                Text("10 sec").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Text("Keep on").font(.caption2).foregroundStyle(.tertiary)
            }
            Text(idleFootnote)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 16, alignment: .top)      // fixed so the window doesn't jump per step
        }
    }

    /// The whole trade in one line: loaded = instant, unloaded = memory back.
    private var idleFootnote: String {
        Prefs.keepEngineWarm
            ? "The voice stays loaded, so reading always starts instantly."
            : "After \(Prefs.idleChoices[idleIndex].label) of silence the voice unloads and frees memory."
    }

    private func setLoginItem(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch {
            NSLog("SpeakToMe login item: \(error.localizedDescription)")
            launchAtLogin = SMAppService.mainApp.status == .enabled     // reflect what actually happened
        }
    }
}
