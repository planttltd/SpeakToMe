// Renders SpeakToMe's app icon: a glassy black rounded-rect with a white waveform.
// The menu-bar icon is the SF Symbol "waveform" used directly in code (no file needed).
// Outputs: AppIcon.iconset (legacy .icns) + speaker-layer.png (the .icon glass layer).
// Usage: swift make_icons.swift <output-dir>
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let fm = FileManager.default

func glyph(_ pt: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSImage {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: weight)
    return NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)!
        .withSymbolConfiguration(cfg)!
}

func tint(_ image: NSImage, _ color: NSColor) -> NSImage {
    let out = NSImage(size: image.size)
    out.lockFocus()
    color.set()
    let r = NSRect(origin: .zero, size: image.size)
    image.draw(in: r)
    r.fill(using: .sourceAtop)
    out.unlockFocus()
    return out
}

func newRep(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    return rep
}

func draw(_ rep: NSBitmapImageRep, _ body: (CGFloat) -> Void) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    body(CGFloat(rep.pixelsWide))
    NSGraphicsContext.restoreGraphicsState()
}

func save(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

// Flat icon (legacy .icns fallback for < macOS 26): black rounded rect + white waveform.
func appIcon(_ px: Int) -> NSBitmapImageRep {
    let rep = newRep(px)
    draw(rep) { size in
        NSColor.clear.set(); NSRect(x: 0, y: 0, width: size, height: size).fill()
        let inset = size * 0.10
        let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
        let radius = rect.width * 0.2237
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let sym = tint(glyph(size * 0.34), .white)
        let w = size * 0.56, h = w * (sym.size.height / sym.size.width)
        sym.draw(in: NSRect(x: (size - w) / 2, y: (size - h) / 2, width: w, height: h))
    }
    return rep
}

// The .icon glass layer: white waveform on transparent (the system adds the glass + fill).
func waveformLayer(_ px: Int) -> NSBitmapImageRep {
    let rep = newRep(px)
    draw(rep) { size in
        NSColor.clear.set(); NSRect(x: 0, y: 0, width: size, height: size).fill()
        let sym = tint(glyph(size * 0.34), .white)
        let w = size * 0.58, h = w * (sym.size.height / sym.size.width)
        sym.draw(in: NSRect(x: (size - w) / 2, y: (size - h) / 2, width: w, height: h))
    }
    return rep
}

// Menu-bar template: thick waveform bars (opaque black; the system tints it). Full control
// over thickness, unlike the hairline SF Symbol "waveform".
func menuBar(_ px: Int) -> NSBitmapImageRep {
    let rep = newRep(px)
    draw(rep) { size in
        NSColor.clear.set(); NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSColor.black.setFill()
        let heights: [CGFloat] = [0.34, 0.62, 1.0, 0.74, 0.46]
        let n = CGFloat(heights.count)
        let barW = size * 0.135
        let gap = (size - n * barW) / (n + 1)
        for (i, h) in heights.enumerated() {
            let bh = size * h * 0.80
            let x = gap + CGFloat(i) * (barW + gap)
            let r = NSRect(x: x, y: (size - bh) / 2, width: barW, height: bh)
            NSBezierPath(roundedRect: r, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
    }
    return rep
}
save(menuBar(36), "\(outDir)/menubar.png")

let iconset = "\(outDir)/AppIcon.iconset"
try? fm.createDirectory(atPath: iconset, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256),
    ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes { save(appIcon(px), "\(iconset)/\(name).png") }
save(waveformLayer(1024), "\(outDir)/speaker-layer.png")   // name kept for build.sh/icon.json
save(appIcon(1024), "\(outDir)/AppIcon-1024.png")
print("icons written to \(outDir)")
