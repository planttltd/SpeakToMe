import SwiftUI
import AppKit
import ApplicationServices

/// First-launch setup window. Menu-bar apps are `.accessory`, so we briefly switch to
/// `.regular` to show a real, focusable window, then switch back.
@MainActor
final class Onboarding {
    private var window: NSWindow?
    private let onDone: () -> Void
    init(onDone: @escaping () -> Void) { self.onDone = onDone }

    func show() {
        NSApp.setActivationPolicy(.regular)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "SpeakToMe"
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.center()
        w.contentView = NSHostingView(rootView: OnboardingView { [weak self] in self?.finish() })
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    private func finish() {
        window?.close(); window = nil
        NSApp.setActivationPolicy(.accessory)
        onDone()
    }
}

private struct OnboardingView: View {
    let finish: () -> Void
    @ObservedObject private var boot = Bootstrap.shared
    @State private var trusted = AXIsProcessTrusted()
    @State private var poll: Timer?

    private var ready: Bool { boot.phase == .ready && trusted }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform").font(.system(size: 42, weight: .semibold)).foregroundStyle(.tint)
            Text("Welcome to SpeakToMe").font(.title2.bold())
            Text("Offline read-aloud. Select text anywhere, press ⌥Esc.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)

            Divider().padding(.vertical, 4)

            step(done: boot.phase == .ready, title: "Voice engine") {
                switch boot.phase {
                case .idle:
                    Button("Install") { Task { await boot.run() } }.buttonStyle(.borderedProminent)
                case .failed(let e):
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Setup failed").foregroundStyle(.red)
                        Text(e).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        Button("Retry") { Task { await boot.run() } }
                    }
                case .ready:
                    Text("Ready").foregroundStyle(.secondary)
                default:
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(phaseLabel) }
                        Text(boot.line).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading)
                    }
                }
            }

            step(done: trusted, title: "Accessibility permission") {
                if trusted { Text("Granted").foregroundStyle(.secondary) }
                else {
                    Button("Open Settings…") {
                        _ = AXIsProcessTrustedWithOptions(
                            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }

            Spacer()
            if ready {
                Label("All set", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.headline)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(28)
        .frame(width: 460, height: 440)
        .animation(.bouncy, value: ready)
        .onAppear {
            if boot.isReady && boot.phase == .idle { boot.phase = .ready }   // engine already installed
            poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                trusted = AXIsProcessTrusted() }
        }
        .onChange(of: ready) { _, isReady in                                // auto-close once everything's granted
            if isReady { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { finish() } }
        }
        .onDisappear { poll?.invalidate() }
    }

    private var phaseLabel: String {
        switch boot.phase {
        case .env: return "Preparing Python…"
        case .deps: return "Installing dependencies…"
        case .model: return "Downloading voice model…"
        default: return ""
        }
    }

    @ViewBuilder private func step<C: View>(done: Bool, title: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 6) { Text(title).font(.headline); content() }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
