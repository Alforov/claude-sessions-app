// Draws the app icon (1024×1024 PNG): a stack of terminal "session" cards on a
// warm gradient. Usage: make-icon <output.png>
import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"
let size = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { fatalError("bitmap") }

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Background tile, inset to the macOS icon grid, with a soft drop shadow.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.set()
rgb(0xC8603C).setFill()
tilePath.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: rgb(0xE9875F), ending: rgb(0xB24E2C))!.draw(in: tilePath, angle: -90)

// Three stacked session cards, back to front.
func card(_ rect: NSRect, fill: NSColor) -> NSBezierPath {
    let path = NSBezierPath(roundedRect: rect, xRadius: 46, yRadius: 46)
    fill.setFill()
    path.fill()
    return path
}
_ = card(NSRect(x: 290, y: 560, width: 470, height: 200), fill: NSColor.white.withAlphaComponent(0.30))
_ = card(NSRect(x: 250, y: 470, width: 530, height: 230), fill: NSColor.white.withAlphaComponent(0.55))

let front = NSRect(x: 200, y: 250, width: 624, height: 400)
NSGraphicsContext.saveGraphicsState()
let cardShadow = NSShadow()
cardShadow.shadowBlurRadius = 24
cardShadow.shadowOffset = NSSize(width: 0, height: -8)
cardShadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
cardShadow.set()
_ = card(front, fill: rgb(0xFFFBF7))
NSGraphicsContext.restoreGraphicsState()

// Title-bar dots.
for (i, color) in [rgb(0xE9875F), rgb(0xF2B48F), rgb(0xF6D2BC)].enumerated() {
    color.setFill()
    NSBezierPath(ovalIn: NSRect(x: 248 + CGFloat(i) * 52, y: 576, width: 30, height: 30)).fill()
}

// Prompt: ">_"
let promptColor = rgb(0xB24E2C)
let chevron = NSBezierPath()
chevron.lineWidth = 34
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: 290, y: 492))
chevron.line(to: NSPoint(x: 380, y: 422))
chevron.line(to: NSPoint(x: 290, y: 352))
promptColor.setStroke()
chevron.stroke()

let cursor = NSBezierPath(roundedRect: NSRect(x: 425, y: 335, width: 150, height: 34), xRadius: 17, yRadius: 17)
promptColor.setFill()
cursor.fill()

// Status dot: a session that needs you.
rgb(0x2FA36B).setFill()
NSBezierPath(ovalIn: NSRect(x: 690, y: 330, width: 70, height: 70)).fill()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png") }
try png.write(to: URL(fileURLWithPath: output))
print("wrote \(output)")
