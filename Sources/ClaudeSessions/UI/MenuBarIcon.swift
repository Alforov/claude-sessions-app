import AppKit

/// The status-item image: an SF Symbol and the session count drawn as one
/// image. A template image (adapts to the menu bar) normally; orange when a
/// session needs attention.
enum MenuBarIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(count: Int, attention: Bool) -> NSImage {
        let key = "\(count)-\(attention)"
        if let cached = cache[key] { return cached }

        let color: NSColor = attention ? .systemOrange : .black
        let symbolName = attention ? "terminal.fill" : "terminal"
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)

        let text = "\(count)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: color,
        ]
        let textSize = text.size(withAttributes: attributes)
        let symbolSize = symbol?.size ?? NSSize(width: 16, height: 13)
        let spacing: CGFloat = 4
        let height: CGFloat = 18
        let size = NSSize(width: ceil(symbolSize.width + spacing + textSize.width), height: height)

        let image = NSImage(size: size, flipped: false) { _ in
            symbol?.draw(in: NSRect(
                x: 0,
                y: ((height - symbolSize.height) / 2).rounded(),
                width: symbolSize.width,
                height: symbolSize.height
            ))
            text.draw(
                at: NSPoint(x: symbolSize.width + spacing, y: ((height - textSize.height) / 2).rounded()),
                withAttributes: attributes
            )
            return true
        }
        image.isTemplate = !attention
        image.accessibilityDescription = attention
            ? "Claude Sessions: \(count) sessions, one needs attention"
            : "Claude Sessions: \(count) sessions"
        cache[key] = image
        return image
    }
}
