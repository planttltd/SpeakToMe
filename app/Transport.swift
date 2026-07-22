import SwiftUI
import AppKit
import Combine

/// Floating transport pill - appears next to the cursor, non-activating so it never steals
/// focus. Layout: animated waveform docked left, transport controls locked to the center,
/// speed docked right behind a hairline. Shows/hides off `engine.isActive`.
@MainActor
final class TransportOverlay {
    private let engine: SpeechEngine
    private var panel: NSPanel?
    private var bag: Set<AnyCancellable> = []
    private let size = NSSize(width: 272, height: 52)

    init(engine: SpeechEngine) {
        self.engine = engine
        engine.$isActive.removeDuplicates()
            .sink { [weak self] active in active ? self?.show() : self?.hide() }
            .store(in: &bag)
    }

    private func show() {
        if panel == nil { panel = makePanel() }
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? .zero
        var x = mouse.x - size.width / 2
        var y = mouse.y - size.height - 22                  // just below the cursor
        x = min(max(x, vis.minX + 8), vis.maxX - size.width - 8)
        y = min(max(y, vis.minY + 8), vis.maxY - size.height - 8)
        panel.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        panel.orderFrontRegardless()
    }

    private func hide() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true                     // lets the speed menu open without stealing focus
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = glassContainer(TransportView(engine: engine))
        return p
    }

    /// Wrap the content in real Liquid Glass (NSGlassEffectView, macOS 26+); fall back to a
    /// vibrancy material on older systems.
    private func glassContainer(_ root: TransportView) -> NSView {
        let host = NSHostingView(rootView: root)
        host.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = size.height / 2
            glass.tintColor = NSColor.white.withAlphaComponent(0.12)   // lift it off pure-black on dark desktops
            host.frame = glass.bounds
            glass.contentView = host
            return glass
        } else {
            let ve = NSVisualEffectView()
            ve.material = .hudWindow; ve.state = .active; ve.blendingMode = .behindWindow
            ve.wantsLayer = true; ve.layer?.cornerRadius = size.height / 2; ve.layer?.masksToBounds = true
            host.frame = ve.bounds
            ve.addSubview(host)
            return ve
        }
    }
}

private struct TransportView: View {
    @ObservedObject var engine: SpeechEngine
    @State private var editingSpeed = false
    @State private var rewindAngle = 0.0                       // accumulates on tap → interruptible spin
    @State private var forwardAngle = 0.0
    private func fmt(_ r: Float) -> String { String(format: "%g×", r) }

    // No SwiftUI background here - the glass comes from the NSGlassEffectView wrapper.
    var body: some View {
        ZStack {
            if editingSpeed { speedSlider.transition(.blurReplace) }
            else { controls.transition(.blurReplace) }
        }
        .font(.system(size: 18, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 18)
        .frame(width: 272, height: 52)
        .animation(.bouncy(duration: 0.5, extraBounce: 0.18), value: editingSpeed)
    }

    private var controls: some View {
        ZStack {
            HStack(spacing: 13) {                                   // locked, centered
                Button {
                    engine.skip(-15)
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { rewindAngle -= 360 }
                } label: {
                    Image(systemName: "gobackward.15").rotationEffect(.degrees(rewindAngle))
                }
                .accessibilityLabel("Back 15 seconds")
                Button { engine.togglePause() } label: {
                    if engine.isLoading {
                        ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 22)
                    } else {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))               // play ↔ pause morph
                            .frame(width: 22)
                    }
                }
                .font(.system(size: 20, weight: .semibold))
                .accessibilityLabel(engine.isPlaying ? "Pause" : "Play")
                Button {
                    engine.skip(15)
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { forwardAngle += 360 }
                } label: {
                    Image(systemName: "goforward.15").rotationEffect(.degrees(forwardAngle))
                }
                .accessibilityLabel("Forward 15 seconds")
            }
            .buttonStyle(SoftButtonStyle())                        // hover highlight + press spring

            HStack(spacing: 0) {                                    // waveform left · speed right (text only)
                Waveform(engine: engine).frame(width: 34, height: 22)
                Spacer(minLength: 0)
                Text(fmt(engine.rate))
                    .font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit()
                    .contentShape(Rectangle())
                    .onTapGesture { editingSpeed = true }
            }
        }
    }

    private var speedSlider: some View {
        HStack(spacing: 14) {
            Text(fmt(engine.rate))
                .font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit().frame(width: 46)
            Slider(value: Binding(get: { Double(engine.rate) },
                                  set: { engine.rate = Float(($0 / 0.25).rounded() * 0.25) }),
                   in: 0.75...2, step: 0.25,
                   onEditingChanged: { editing in                       // release = confirm → morph back
                       if !editing { withAnimation(.bouncy(duration: 0.5, extraBounce: 0.18)) { editingSpeed = false } }
                   })
        }
    }
}

/// Transport button: soft circular hover highlight + a spring press (recreates Apple's
/// Music/Podcasts control feel - `.buttonStyle(.glass)` renders heavy boxes, not this).
private struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { HoverLabel(configuration: configuration) }

    private struct HoverLabel: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            configuration.label
                .frame(width: 30, height: 30)                          // hit area only - no background shape
                .opacity(configuration.isPressed ? 0.55 : 1)
                .scaleEffect(configuration.isPressed ? 0.8 : (hover ? 1.18 : 1))
                .animation(.spring(response: 0.3, dampingFraction: 0.55), value: configuration.isPressed)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hover)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

/// Staggered amplitude bars: each bar tracks the smoothed voice level, delayed 200ms per bar
/// from its left neighbor, so the level ripples rightward across the bars.
private struct Waveform: View {
    @ObservedObject var engine: SpeechEngine
    private let n = 5
    @State private var bars = Array(repeating: CGFloat(0), count: 5)
    @State private var timer: Timer?

    var body: some View {
        GeometryReader { geo in
            let bw = geo.size.width / (CGFloat(n) * 2.6)          // thinner
            HStack(spacing: bw * 0.7) {                            // bars closer together
                ForEach(0..<n, id: \.self) { i in
                    Capsule().frame(width: bw, height: max(2.5, bars[i] * geo.size.height))
                }
            }
            .foregroundStyle(.primary)                            // inherit like the icons → fully opaque, not vibrancy-translucent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.11), value: bars)
        }
        .onAppear {
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                bars.insert(CGFloat(engine.level), at: 0); bars.removeLast()   // shift the ripple right
            }
        }
        .onDisappear { timer?.invalidate(); timer = nil }
    }
}
