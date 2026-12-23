import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - The ArcSoft PhotoImpression "Creative Contents" (frames, greeting cards, fantasy)
//
// The pictures come from the ArcSoft Camera Suite CD and are converted by tools/make_templates.py
// into Contents/Resources/Templates: <id>_over.jpg + <id>_mask.png (what goes over the photo),
// <id>_under.jpg (cards: what goes under it), <id>_thumb.jpg and manifest.json.

struct ArcTemplate: Decodable {
    let id: String
    let group: String
    let name: String
    let w: Int
    let h: Int
    let under: Bool
    let slot: [Int]          // x, y (from the top), width, height of the photo area

    var slotRect: CGRect {   // in canvas units, origin bottom-left (Core Graphics)
        let x = CGFloat(slot.count > 0 ? slot[0] : 0), y = CGFloat(slot.count > 1 ? slot[1] : 0)
        let sw = CGFloat(slot.count > 2 ? slot[2] : w), sh = CGFloat(slot.count > 3 ? slot[3] : h)
        return CGRect(x: x, y: CGFloat(h) - y - sh, width: sw, height: sh)
    }
    var canvas: CGRect { CGRect(x: 0, y: 0, width: w, height: h) }
}

final class TemplateLibrary {
    static let shared = TemplateLibrary()
    static let groups = ["frames", "cards", "roleplay", "sports", "timewarp"]
    let folder: URL?
    let all: [ArcTemplate]

    private init() {
        var f: URL? = nil
        var list: [ArcTemplate] = []
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("Templates"),
           let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
           let decoded = try? JSONDecoder().decode([ArcTemplate].self, from: data) {
            f = dir
            list = decoded
        }
        folder = f
        all = list
    }

    var available: Bool { !all.isEmpty }

    func templates(in group: String) -> [ArcTemplate] { all.filter { $0.group == group } }

    func image(_ file: String) -> CGImage? {
        guard let url = folder?.appendingPathComponent(file),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    func under(_ t: ArcTemplate) -> CGImage? { t.under ? image(t.id + "_under.jpg") : nil }

    func thumb(_ t: ArcTemplate) -> NSImage? {
        guard let cg = image(t.id + "_thumb.jpg") else { return nil }
        return Imaging.nsImage(cg)
    }

    /// The top picture with its transparency mask joined into one RGBA image.
    func overlay(_ t: ArcTemplate) -> CGImage? {
        guard let rgb = image(t.id + "_over.jpg"), let mask = image(t.id + "_mask.png") else { return nil }
        let w = t.w, h = t.h, n = w * h
        var px = [UInt8](repeating: 0, count: n * 4)
        var m = [UInt8](repeating: 0, count: n)
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let ok1: Bool = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: Imaging.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(rgb, in: rect)
            return true
        }
        let ok2: Bool = m.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(mask, in: rect)
            return true
        }
        guard ok1, ok2 else { return nil }
        px.withUnsafeMutableBufferPointer { p in
            m.withUnsafeBufferPointer { a in
                for i in 0..<n {
                    let al = UInt32(a[i])
                    let j = i * 4
                    p[j] = UInt8((UInt32(p[j]) * al + 127) / 255)
                    p[j + 1] = UInt8((UInt32(p[j + 1]) * al + 127) / 255)
                    p[j + 2] = UInt8((UInt32(p[j + 2]) * al + 127) / 255)
                    p[j + 3] = a[i]
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: Imaging.sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Where the photo sits on the template (canvas units, origin bottom-left).
struct PhotoPlacement {
    var cx: CGFloat
    var cy: CGFloat
    var scale: CGFloat
    var turns: Int

    /// Photo fills the photo area, centred.
    static func fill(_ t: ArcTemplate, photo: CGImage, turns: Int = 0) -> PhotoPlacement {
        let s = t.slotRect
        let odd = turns % 2 != 0
        let pw = CGFloat(odd ? photo.height : photo.width), ph = CGFloat(odd ? photo.width : photo.height)
        let k = max(s.width / max(pw, 1), s.height / max(ph, 1))
        return PhotoPlacement(cx: s.midX, cy: s.midY, scale: k, turns: turns)
    }
}

enum TemplateRenderer {
    /// Draw the whole creation into `ctx`, whose user space is the template canvas (origin bottom-left).
    static func draw(_ t: ArcTemplate, under: CGImage?, overlay: CGImage?, photo: CGImage?,
                     placement p: PhotoPlacement, in ctx: CGContext) {
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(t.canvas)
        if let u = under { ctx.draw(u, in: t.canvas) }
        ctx.saveGState()
        ctx.clip(to: t.slotRect)
        if let ph = photo {
            ctx.interpolationQuality = .high
            ctx.translateBy(x: p.cx, y: p.cy)
            ctx.rotate(by: -CGFloat(p.turns) * .pi / 2)
            ctx.scaleBy(x: p.scale, y: p.scale)
            let w = CGFloat(ph.width), h = CGFloat(ph.height)
            ctx.draw(ph, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        } else {
            ctx.setFillColor(CGColor(gray: 0.8, alpha: 1))
            ctx.fill(t.slotRect)
        }
        ctx.restoreGState()
        if let o = overlay { ctx.draw(o, in: t.canvas) }
    }

    /// Full-size picture of the creation.
    static func render(_ t: ArcTemplate, under: CGImage?, overlay: CGImage?, photo: CGImage?,
                       placement: PhotoPlacement) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: t.w, height: t.h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: Imaging.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        draw(t, under: under, overlay: overlay, photo: photo, placement: placement, in: ctx)
        return ctx.makeImage()
    }
}

// MARK: - Gallery

final class TemplateGalleryController: NSObject, NSWindowDelegate {
    weak var app: AppController?
    private(set) var window: NSWindow!
    private var grid: TemplateGridView!
    private var segment: NSSegmentedControl!
    private static var lastGroup = 0

    init(app: AppController) {
        self.app = app
        super.init()
        build()
    }

    private func build() {
        let W: CGFloat = 820, H: CGFloat = 600
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = L.t("tplTitle")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 480, height: 360)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        w.contentView = root

        let labels = TemplateLibrary.groups.map { L.t("tpl_" + $0) }
        let seg = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: self,
                                     action: #selector(groupChanged(_:)))
        seg.selectedSegment = Self.lastGroup
        seg.sizeToFit()
        seg.frame.origin = NSPoint(x: max(10, (W - seg.frame.width) / 2), y: H - seg.frame.height - 12)
        seg.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        root.addSubview(seg)
        segment = seg

        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: W, height: H - seg.frame.height - 24))
        sv.autoresizingMask = [.width, .height]
        sv.hasVerticalScroller = true
        sv.drawsBackground = true
        sv.backgroundColor = .underPageBackgroundColor
        let g = TemplateGridView(frame: NSRect(x: 0, y: 0, width: sv.contentSize.width, height: 100))
        g.autoresizingMask = [.width]
        g.onPick = { [weak self] t in self?.app?.openTemplate(t) }
        sv.documentView = g
        root.addSubview(sv)
        grid = g
        window = w
        w.delegate = self
        groupChanged(seg)
    }

    @objc private func groupChanged(_ sender: NSSegmentedControl) {
        let i = max(0, sender.selectedSegment)
        Self.lastGroup = i
        grid.templates = TemplateLibrary.shared.templates(in: TemplateLibrary.groups[i])
        grid.scroll(NSPoint(x: 0, y: 0))
    }

    func show() {
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidResize(_ notification: Notification) { grid.relayout() }
}

/// Thumbnails of one group of templates; click one to use it.
final class TemplateGridView: NSView {
    var onPick: ((ArcTemplate) -> Void)?
    var templates: [ArcTemplate] = [] {
        didSet {
            thumbs = templates.map { TemplateLibrary.shared.thumb($0) }
            relayout()
        }
    }
    private var thumbs: [NSImage?] = []
    private var hover = -1
    private let cellW: CGFloat = 160, cellH: CGFloat = 190
    override var isFlipped: Bool { true }

    private var columns: Int { max(1, Int((bounds.width - 10) / cellW)) }

    func relayout() {
        let rows = (templates.count + columns - 1) / columns
        let h = max(CGFloat(rows) * cellH + 20, enclosingScrollView?.contentSize.height ?? 100)
        setFrameSize(NSSize(width: enclosingScrollView?.contentSize.width ?? bounds.width, height: h))
        needsDisplay = true
    }

    private func cell(_ i: Int) -> NSRect {
        let cols = columns
        let x0 = (bounds.width - CGFloat(cols) * cellW) / 2
        return NSRect(x: x0 + CGFloat(i % cols) * cellW, y: 10 + CGFloat(i / cols) * cellH, width: cellW, height: cellH)
    }

    private func index(at p: NSPoint) -> Int {
        for i in 0..<templates.count where cell(i).contains(p) { return i }
        return -1
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11),
                                                    .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        for i in 0..<templates.count {
            let c = cell(i)
            guard c.intersects(dirtyRect) else { continue }
            let box = c.insetBy(dx: 8, dy: 6)
            if i == hover {
                NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
            }
            let imgArea = NSRect(x: box.minX + 6, y: box.minY + 6, width: box.width - 12, height: box.height - 32)
            if let t = thumbs[i] {
                let s = min(imgArea.width / t.size.width, imgArea.height / t.size.height)
                let w = t.size.width * s, h = t.size.height * s
                let r = NSRect(x: imgArea.midX - w / 2, y: imgArea.midY - h / 2, width: w, height: h)
                t.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSColor.black.withAlphaComponent(0.25).setStroke()
                NSBezierPath(rect: r).stroke()
            }
            (templates[i].name as NSString).draw(in: NSRect(x: box.minX + 2, y: box.maxY - 22, width: box.width - 4,
                                                            height: 16), withAttributes: attrs)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                                .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        if i != hover { hover = i; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) { hover = -1; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        if i >= 0 { onPick?(templates[i]) }
    }
}

// MARK: - Editor

final class TemplateEditorController: NSObject, NSWindowDelegate {
    weak var app: AppController?
    let template: ArcTemplate
    private(set) var window: NSWindow!
    private var canvas: TemplateCanvasView!
    private var photos: [(CGImage, String)]
    private var photoIndex: Int
    private var photoLabel: NSTextField!
    var onClose: (() -> Void)?

    init(app: AppController, template: ArcTemplate, photos: [(CGImage, String)], start: Int) {
        self.app = app
        self.template = template
        self.photos = photos
        self.photoIndex = photos.isEmpty ? 0 : min(max(0, start), photos.count - 1)
        super.init()
        build()
    }

    private var currentPhoto: CGImage? { photos.isEmpty ? nil : photos[photoIndex].0 }

    private func build() {
        let t = template
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let maxW = min(900, screen.width - 80), maxH = min(760, screen.height - 160)
        let k = min(maxW / CGFloat(t.w), maxH / CGFloat(t.h), 1)
        let cw = max(CGFloat(t.w) * k, 560), ch = CGFloat(t.h) * k
        let barH: CGFloat = 76
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: cw, height: ch + barH),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = L.t("tplTitle") + " — " + t.name
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 560, height: 360)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: cw, height: ch + barH))
        w.contentView = root

        let cv = TemplateCanvasView(frame: NSRect(x: 0, y: barH, width: cw, height: ch))
        cv.autoresizingMask = [.width, .height]
        cv.template = t
        cv.under = TemplateLibrary.shared.under(t)
        cv.overlay = TemplateLibrary.shared.overlay(t)
        root.addSubview(cv)
        canvas = cv
        setPhoto()

        // row 1: photo chooser and placement
        var x: CGFloat = 12
        func button(_ title: String, _ y: CGFloat, width: CGFloat = 0, _ action: @escaping () -> Void) -> ClosureButton {
            let b = ClosureButton(title: title, action: action)
            b.bezelStyle = .rounded
            b.sizeToFit()
            if width > 0 { b.frame.size.width = width }
            b.frame.origin = NSPoint(x: x, y: y)
            root.addSubview(b)
            x += b.frame.width + 4
            return b
        }
        let y1: CGFloat = 40, y2: CGFloat = 8
        _ = button("◀", y1, width: 36) { [weak self] in self?.stepPhoto(-1) }
        let pl = NSTextField(labelWithString: "")
        pl.frame = NSRect(x: x, y: y1 + 6, width: 120, height: 18)
        pl.alignment = .center
        pl.lineBreakMode = .byTruncatingTail
        root.addSubview(pl)
        photoLabel = pl
        x += 124
        _ = button("▶", y1, width: 36) { [weak self] in self?.stepPhoto(1) }
        x += 12
        _ = button("−", y1, width: 36) { [weak self] in self?.canvas.zoom(by: 1 / 1.15) }
        _ = button("+", y1, width: 36) { [weak self] in self?.canvas.zoom(by: 1.15) }
        _ = button(L.t("rotate"), y1) { [weak self] in self?.canvas.turn() }
        _ = button(L.t("reset"), y1) { [weak self] in self?.canvas.resetPlacement() }

        x = 12
        _ = button(L.t("saveAs") + "…", y2) { [weak self] in self?.save() }
        _ = button(L.t("print"), y2) { [weak self] in self?.printIt() }
        let share = button(L.t("share") + "…", y2) { }
        share.target = self
        share.action = #selector(shareClicked(_:))
        let hint = NSTextField(labelWithString: L.t("tplHint"))
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: x + 8, y: y2 + 6, width: cw - x - 20, height: 16)
        hint.autoresizingMask = [.width]
        root.addSubview(hint)
        updatePhotoLabel()

        window = w
        w.delegate = self
    }

    private func setPhoto() {
        canvas.photo = currentPhoto
        canvas.resetPlacement()
    }

    private func stepPhoto(_ d: Int) {
        guard photos.count > 1 else { NSSound.beep(); return }
        photoIndex = (photoIndex + d + photos.count) % photos.count
        setPhoto()
        updatePhotoLabel()
    }

    private func updatePhotoLabel() {
        photoLabel.stringValue = photos.isEmpty ? "—" : L.t("photo") + " " + photos[photoIndex].1
    }

    private func rendered() -> CGImage? {
        TemplateRenderer.render(template, under: canvas.under, overlay: canvas.overlay, photo: canvas.photo,
                                placement: canvas.placement)
    }

    private var fileBase: String {
        let p = photos.isEmpty ? "" : " " + photos[photoIndex].1
        return template.name.replacingOccurrences(of: "/", with: "-") + p
    }

    func save() {
        guard let img = rendered() else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = fileBase + ".jpg"
        p.allowedContentTypes = [.jpeg, .png, .tiff]
        p.allowsOtherFileTypes = true
        p.directoryURL = Imaging.picturesFolder
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let url = p.url else { return }
            if Imaging.write(img, to: url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    func printIt() {
        guard let img = rendered() else { return }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
        info.orientation = template.w > template.h ? .landscape : .portrait
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        let page = info.imageablePageBounds.size
        let s = min(page.width / CGFloat(img.width), page.height / CGFloat(img.height))
        let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: CGFloat(img.width) * s, height: CGFloat(img.height) * s))
        iv.image = Imaging.nsImage(img)
        iv.imageScaling = .scaleProportionallyUpOrDown
        let op = NSPrintOperation(view: iv, printInfo: info)
        op.showsPrintPanel = true
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    @objc private func shareClicked(_ sender: NSButton) {
        guard let img = rendered() else { return }
        let url = Imaging.tempFolder.appendingPathComponent(fileBase + ".jpg")
        guard Imaging.write(img, to: url) else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

/// Shows the creation; drag to move the photo, scroll / pinch to zoom.
final class TemplateCanvasView: NSView {
    var template: ArcTemplate!
    var under: CGImage?
    var overlay: CGImage?
    var photo: CGImage?
    var placement = PhotoPlacement(cx: 0, cy: 0, scale: 1, turns: 0)
    private var lastDrag: NSPoint?

    /// view point = origin + canvas point * k
    private var fit: (k: CGFloat, ox: CGFloat, oy: CGFloat) {
        guard let t = template else { return (1, 0, 0) }
        let k = min((bounds.width - 16) / CGFloat(t.w), (bounds.height - 16) / CGFloat(t.h))
        return (k, (bounds.width - CGFloat(t.w) * k) / 2, (bounds.height - CGFloat(t.h) * k) / 2)
    }

    func resetPlacement() {
        guard let t = template else { return }
        if let p = photo { placement = PhotoPlacement.fill(t, photo: p) }
        else { placement = PhotoPlacement(cx: t.slotRect.midX, cy: t.slotRect.midY, scale: 1, turns: 0) }
        needsDisplay = true
    }

    func zoom(by f: CGFloat) {
        placement.scale = min(max(placement.scale * f, 0.02), 40)
        needsDisplay = true
    }

    func turn() {
        guard let t = template, let p = photo else { return }
        let cx = placement.cx, cy = placement.cy
        let turns = (placement.turns + 1) % 4
        let fresh = PhotoPlacement.fill(t, photo: p, turns: turns)
        placement = PhotoPlacement(cx: cx, cy: cy, scale: fresh.scale, turns: turns)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let t = template, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = fit
        ctx.saveGState()
        ctx.translateBy(x: f.ox, y: f.oy)
        ctx.scaleBy(x: f.k, y: f.k)
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor(gray: 0, alpha: 0.35))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(t.canvas)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.clip(to: t.canvas)
        TemplateRenderer.draw(t, under: under, overlay: overlay, photo: photo, placement: placement, in: ctx)
        ctx.restoreGState()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        lastDrag = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let l = lastDrag {
            let k = fit.k
            placement.cx += (p.x - l.x) / k
            placement.cy += (p.y - l.y) / k
            needsDisplay = true
        }
        lastDrag = p
    }

    override func mouseUp(with event: NSEvent) {
        if lastDrag != nil { NSCursor.pop() }
        lastDrag = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        zoom(by: max(0.5, min(2, 1 + d)))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: max(0.5, min(2, 1 + event.magnification)))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}
