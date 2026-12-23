import AppKit

/// Windows 2000 "classic" look, drawn natively with AppKit.
enum Win2k {
    static let face = NSColor(srgbRed: 0xD4 / 255.0, green: 0xD0 / 255.0, blue: 0xC8 / 255.0, alpha: 1)
    static let hilite = NSColor.white
    static let light = face
    static let shadow = NSColor(srgbRed: 0x80 / 255.0, green: 0x80 / 255.0, blue: 0x80 / 255.0, alpha: 1)
    static let dkShadow = NSColor(srgbRed: 0x40 / 255.0, green: 0x40 / 255.0, blue: 0x40 / 255.0, alpha: 1)
    static let navy = NSColor(srgbRed: 0x0A / 255.0, green: 0x24 / 255.0, blue: 0x6A / 255.0, alpha: 1)
    static let captionEnd = NSColor(srgbRed: 0xA6 / 255.0, green: 0xCA / 255.0, blue: 0xF0 / 255.0, alpha: 1)
    static let inactiveStart = NSColor(srgbRed: 0x80 / 255.0, green: 0x80 / 255.0, blue: 0x80 / 255.0, alpha: 1)
    static let inactiveEnd = NSColor(srgbRed: 0xC0 / 255.0, green: 0xC0 / 255.0, blue: 0xC0 / 255.0, alpha: 1)
    static let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    static func font(_ size: CGFloat = 11, bold: Bool = false) -> NSFont {
        if L.lang.isCJK {
            let name: String
            switch L.lang {
            case .japanese: name = bold ? "HiraginoSans-W6" : "HiraginoSans-W3"
            case .simpChinese: name = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
            default: name = bold ? "PingFangTC-Semibold" : "PingFangTC-Regular"
            }
            if let f = NSFont(name: name, size: size) { return f }
        }
        let names = bold ? ["Tahoma-Bold", "MicrosoftSansSerif"] : ["Tahoma", "MicrosoftSansSerif", "Verdana"]
        for n in names { if let f = NSFont(name: n, size: size) { return f } }
        return bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
    }

    /// TPanel-style bevel inside `r` (flipped coordinates).
    static func bevel(_ r: NSRect, raised: Bool, width: Int = 1) {
        let tl = raised ? hilite : shadow
        let br = raised ? shadow : hilite
        for i in 0..<width {
            let f = CGFloat(i)
            tl.setFill()
            NSRect(x: r.minX + f, y: r.minY + f, width: r.width - 2 * f, height: 1).fill()
            NSRect(x: r.minX + f, y: r.minY + f, width: 1, height: r.height - 2 * f).fill()
            br.setFill()
            NSRect(x: r.minX + f, y: r.maxY - 1 - f, width: r.width - 2 * f, height: 1).fill()
            NSRect(x: r.maxX - 1 - f, y: r.minY + f, width: 1, height: r.height - 2 * f).fill()
        }
    }

    /// Classic 3D button frame (2 px), up or pushed.
    static func buttonFrame(_ r: NSRect, down: Bool) {
        if down {
            dkShadow.setFill(); NSBezierPath(rect: r).fill()
            shadow.setFill(); NSBezierPath(rect: r.insetBy(dx: 1, dy: 1)).fill()
            face.setFill(); NSBezierPath(rect: r.insetBy(dx: 2, dy: 2)).fill()
            return
        }
        face.setFill(); NSBezierPath(rect: r).fill()
        hilite.setFill()
        NSRect(x: r.minX, y: r.minY, width: r.width - 1, height: 1).fill()
        NSRect(x: r.minX, y: r.minY, width: 1, height: r.height - 1).fill()
        dkShadow.setFill()
        NSRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1).fill()
        NSRect(x: r.maxX - 1, y: r.minY, width: 1, height: r.height).fill()
        shadow.setFill()
        NSRect(x: r.minX + 1, y: r.maxY - 2, width: r.width - 2, height: 1).fill()
        NSRect(x: r.maxX - 2, y: r.minY + 1, width: 1, height: r.height - 2).fill()
    }

    static func drawText(_ s: String, in r: NSRect, font: NSFont, color: NSColor = .black,
                         align: NSTextAlignment = .center) {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        let h = font.ascender - font.descender
        let tr = NSRect(x: r.minX, y: r.midY - h / 2 - 1, width: r.width, height: h + 2)
        (s as NSString).draw(in: tr, withAttributes: attrs)
    }
}

/// Flipped view with a classic gray background.
class Win2kPanel: NSView {
    var raised = true
    var bevelWidth = 1
    var drawsBevel = true
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Win2k.face.setFill()
        bounds.fill()
        if drawsBevel { Win2k.bevel(bounds, raised: raised, width: bevelWidth) }
    }
}

/// Windows 2000 push button. Acts on mouse-up inside, like the original.
final class Win2kButton: NSView {
    var title: String { didSet { needsDisplay = true } }
    var action: () -> Void
    var isEnabled = true { didSet { needsDisplay = true } }
    var titleColor: NSColor = .black { didSet { needsDisplay = true } }
    private var down = false
    private var tracking = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Win2k.buttonFrame(bounds, down: down)
        let off: CGFloat = down ? 1 : 0
        let r = bounds.offsetBy(dx: off, dy: off)
        if isEnabled {
            Win2k.drawText(title, in: r, font: Win2k.font(11), color: titleColor)
        } else {
            Win2k.drawText(title, in: r.offsetBy(dx: 1, dy: 1), font: Win2k.font(11), color: Win2k.hilite)
            Win2k.drawText(title, in: r, font: Win2k.font(11), color: Win2k.shadow)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        tracking = true
        down = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard tracking else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside != down {
            down = inside
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard tracking else { return }
        tracking = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        down = false
        needsDisplay = true
        if inside && isEnabled { action() }
    }
}

/// Borderless window that can still become key (for the classic skin).
final class ClassicWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Windows 2000 caption bar with icon, title, minimise and close buttons. Drag to move.
final class Win2kCaption: NSView {
    var title: String { didSet { needsDisplay = true } }
    var icon: NSImage?
    var onClose: () -> Void = {}
    /// The original windows only had a close box (BorderIcons = [biSystemMenu]).
    var showMinimize = false
    private var closeRect: NSRect { NSRect(x: bounds.width - 20, y: 3, width: 16, height: 14) }
    private var minRect: NSRect { NSRect(x: bounds.width - 38, y: 3, width: 16, height: 14) }
    private var pressed: NSRect? = nil

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSWindow.didResignKeyNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func redraw() { needsDisplay = true }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let active = window?.isKeyWindow ?? true
        let g = NSGradient(starting: active ? Win2k.navy : Win2k.inactiveStart,
                           ending: active ? Win2k.captionEnd : Win2k.inactiveEnd)
        g?.draw(in: bounds, angle: 0)
        var x: CGFloat = 3
        if let icon = icon {
            icon.draw(in: NSRect(x: x, y: 2, width: 16, height: 16), from: .zero, operation: .sourceOver,
                      fraction: 1, respectFlipped: true, hints: nil)
            x += 20
        }
        Win2k.drawText(title, in: NSRect(x: x, y: 0, width: bounds.width - x - (showMinimize ? 44 : 26), height: bounds.height),
                       font: Win2k.font(11, bold: true), color: active ? .white : Win2k.face, align: .left)
        let boxes: [(NSRect, String)] = showMinimize ? [(minRect, "_"), (closeRect, "×")] : [(closeRect, "×")]
        for (r, glyph) in boxes {
            Win2k.buttonFrame(r, down: pressed == r)
            let f = glyph == "×" ? NSFont.boldSystemFont(ofSize: 12) : NSFont.boldSystemFont(ofSize: 10)
            Win2k.drawText(glyph, in: r.offsetBy(dx: 0, dy: glyph == "_" ? -3 : 0), font: f)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if closeRect.contains(p) { pressed = closeRect; needsDisplay = true; return }
        if showMinimize && minRect.contains(p) { pressed = minRect; needsDisplay = true; return }
        window?.performDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let was = pressed
        pressed = nil
        needsDisplay = true
        if was == closeRect && closeRect.contains(p) { onClose() }
        if was == minRect && minRect.contains(p) { window?.miniaturize(nil) }
    }
}

/// Status bar with sunken panels and an optional progress bar in the last panel.
final class Win2kStatusBar: NSView {
    var texts: [String] = ["", "", ""] { didSet { needsDisplay = true } }
    var widths: [CGFloat] = [180, 180]
    var progress: Double = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Win2k.face.setFill()
        bounds.fill()
        var x: CGFloat = 0
        for i in 0..<3 {
            let w = i < widths.count ? widths[i] : bounds.width - x
            let r = NSRect(x: x, y: 2, width: w - 2, height: bounds.height - 3)
            Win2k.bevel(r, raised: false)
            if i == 2 && progress > 0 {
                Win2k.navy.setFill()
                NSRect(x: r.minX + 2, y: r.minY + 2, width: (r.width - 4) * CGFloat(min(1, progress)),
                       height: r.height - 4).fill()
            } else if i < texts.count {
                Win2k.drawText(texts[i], in: r.insetBy(dx: 4, dy: 0), font: Win2k.font(11), align: .left)
            }
            x += w
        }
    }
}

/// Flat Windows 2000 toolbar button (TSpeedButton) showing one of the original 16x16 icons.
final class Win2kToolButton: NSView {
    var image: NSImage?
    var disabledImage: NSImage?
    var action: () -> Void
    var isEnabled = true { didSet { needsDisplay = true } }
    private var down = false
    private var hover = false
    private var area: NSTrackingArea?

    init(image: NSImage?, disabled: NSImage?, tip: String, action: @escaping () -> Void) {
        self.image = image
        self.disabledImage = disabled
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 23, height: 22))
        toolTip = tip
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        Win2k.face.setFill()
        bounds.fill()
        if isEnabled && (down || hover) { Win2k.bevel(bounds, raised: !down) }
        let img = isEnabled ? image : (disabledImage ?? image)
        let off: CGFloat = down ? 1 : 0
        NSGraphicsContext.current?.imageInterpolation = .none
        img?.draw(in: NSRect(x: (bounds.width - 16) / 2 + off, y: (bounds.height - 16) / 2 + off, width: 16, height: 16),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        down = true
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside != down { down = inside; needsDisplay = true }
    }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let was = down
        down = false
        needsDisplay = true
        if was && inside && isEnabled { action() }
    }
}

extension Win2k {
    /// Etched group box frame with a caption, like TGroupBox / TRadioGroup.
    static func groupBox(_ r: NSRect, title: String) {
        let inner = NSRect(x: r.minX, y: r.minY + 6, width: r.width, height: r.height - 6)
        shadow.setStroke()
        NSBezierPath(rect: inner.insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: 0, dy: 0)).stroke()
        hilite.setStroke()
        NSBezierPath(rect: inner.insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: 1, dy: 1)).stroke()
        guard !title.isEmpty else { return }
        let f = font(11)
        let w = (title as NSString).size(withAttributes: [.font: f]).width + 4
        face.setFill()
        NSRect(x: r.minX + 7, y: r.minY, width: w, height: 13).fill()
        drawText(title, in: NSRect(x: r.minX + 8, y: r.minY, width: w, height: 13), font: f, align: .left)
    }

    /// One of the toolbar icons bundled with the app.
    static func icon(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }
}
