import AppKit

// MARK: - Retry mark

/// The small "!" in the corner of a picture of which only a part arrived (both looks).
private func retryMark(in picture: NSRect) -> NSRect {
    NSRect(x: picture.maxX - 19, y: picture.minY + 3, width: 16, height: 16)
}

private extension Photo {
    /// Is this a click on "try again"? Without a picture that is the whole tile, otherwise only the mark.
    func wantsRetry(at p: NSPoint, picture: NSRect) -> Bool {
        needsRetry && !PhotoStore.shared.fromFiles
            && (thumb == nil ? picture : retryMark(in: picture)).contains(p)
    }
}

// MARK: - Classic thumbnail pages (LARGAN Chameleon Digital Camera, as in the manual)

/// "Page1 / Page2" tabs with a 5 x 4 grid of beveled thumbnails per page.
final class ClassicPhotoGrid: NSView {
    static let cols = 5, rows = 4
    // sizes from the original program: 90 x 85 panels, 80 x 60 pictures, 92 / 87 spacing
    static let tileW: CGFloat = 90, tileH: CGFloat = 85, stepX: CGFloat = 92, stepY: CGFloat = 87
    static let tabH: CGFloat = 20
    var page = 0 { didSet { needsDisplay = true } }
    var onOpen: (Int) -> Void = { _ in }
    var onRetry: (Int) -> Void = { _ in }
    private var store: PhotoStore { PhotoStore.shared }
    private var perPage: Int { Self.cols * Self.rows }
    private var pages: Int { max(1, (store.count + perPage - 1) / perPage) }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func tabRects() -> [NSRect] {
        var x: CGFloat = 2
        var out: [NSRect] = []
        let font = Win2k.font(11)
        for p in 0..<pages {
            let w = (L.pageLabel(p + 1) as NSString).size(withAttributes: [.font: font]).width + 14
            out.append(NSRect(x: x, y: 2, width: w, height: Self.tabH - 2))
            x += w
        }
        return out
    }

    private func tileRect(_ k: Int) -> NSRect {
        let col = k % Self.cols, row = k / Self.cols
        return NSRect(x: 5 + CGFloat(col) * Self.stepX, y: Self.tabH + 4 + CGFloat(row) * Self.stepY,
                      width: Self.tileW, height: Self.tileH)
    }

    override func draw(_ dirtyRect: NSRect) {
        Win2k.face.setFill()
        bounds.fill()
        // sheet
        let sheet = NSRect(x: 0, y: Self.tabH, width: bounds.width, height: bounds.height - Self.tabH)
        Win2k.buttonFrame(sheet, down: false)
        Win2k.face.setFill()
        sheet.insetBy(dx: 2, dy: 2).fill()
        // tabs
        let font = Win2k.font(11)
        for (p, r0) in tabRects().enumerated() {
            let sel = p == page
            let r = sel ? NSRect(x: r0.minX - 2, y: r0.minY - 2, width: r0.width + 4, height: r0.height + 3) : r0
            Win2k.face.setFill()
            r.fill()
            Win2k.hilite.setFill()
            NSRect(x: r.minX, y: r.minY + 2, width: 1, height: r.height - 2).fill()
            NSRect(x: r.minX + 2, y: r.minY, width: r.width - 4, height: 1).fill()
            NSRect(x: r.minX + 1, y: r.minY + 1, width: 1, height: 1).fill()
            Win2k.dkShadow.setFill()
            NSRect(x: r.maxX - 1, y: r.minY + 2, width: 1, height: r.height - 2).fill()
            Win2k.shadow.setFill()
            NSRect(x: r.maxX - 2, y: r.minY + 1, width: 1, height: r.height - 1).fill()
            Win2k.drawText(L.pageLabel(p + 1), in: r, font: font)
        }
        // thumbnails
        let first = page * perPage
        for k in 0..<perPage {
            let n = first + k
            if n >= store.count { break }
            let r = tileRect(k)
            let sel = store.selected.contains(n)
            Win2k.bevel(r, raised: !sel, width: 3)   // selected = sunken, like the original
            let ir = Self.pictureRect(r)
            let photo = store.photos[n]
            if let t = store.photos[n].thumb {
                NSGraphicsContext.current?.imageInterpolation = .high
                Imaging.nsImage(t).draw(in: ir, from: .zero, operation: .copy, fraction: 1,
                                        respectFlipped: true, hints: nil)
            } else {
                Win2k.shadow.setStroke()
                NSBezierPath(rect: ir.insetBy(dx: 0.5, dy: 0.5)).stroke()
                if photo.needsRetry {
                    let half = ir.height / 2
                    Win2k.drawText(L.t("notRead"), in: NSRect(x: ir.minX, y: ir.minY + 6, width: ir.width, height: half - 6),
                                   font: Win2k.font(11), color: Win2k.red)
                    if !store.fromFiles {
                        let b = NSRect(x: ir.minX + 8, y: ir.minY + half + 2, width: ir.width - 16, height: 20)
                        Win2k.buttonFrame(b, down: false)
                        Win2k.drawText(L.t("retry"), in: b, font: Win2k.font(11))
                    }
                } else if photo.state != .waiting {
                    Win2k.drawText(L.t("loading"), in: ir, font: Win2k.font(11), color: Win2k.shadow)
                }
            }
            if photo.thumb != nil && photo.needsRetry {
                let m = retryMark(in: ir)
                Win2k.face.setFill()
                m.fill()
                Win2k.buttonFrame(m, down: false)
                Win2k.drawText("!", in: m, font: Win2k.font(11, bold: true), color: Win2k.red)
            }
            Win2k.drawText(store.photos[n].name, in: NSRect(x: r.minX, y: r.minY + 65, width: r.width, height: 16),
                           font: Win2k.font(13), color: sel ? Win2k.red : .black)
        }
    }

    private static func pictureRect(_ tile: NSRect) -> NSRect {
        NSRect(x: tile.minX + 5, y: tile.minY + 4, width: 80, height: 60)
    }

    private func hit(_ p: NSPoint) -> Int? {
        let first = page * perPage
        for k in 0..<perPage where tileRect(k).contains(p) {
            let n = first + k
            return n < store.count ? n : nil
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y < Self.tabH + 2 {
            for (i, r) in tabRects().enumerated() where r.contains(p) { page = i }
            return
        }
        guard let n = hit(p) else { return }
        let ir = Self.pictureRect(tileRect(n - page * perPage))
        if store.photos[n].wantsRetry(at: p, picture: ir) { onRetry(n); return }
        if event.clickCount == 2 {
            guard store.photos[n].image != nil else { return }
            store.selected = [n]
            store.anchor = n
            onOpen(n)
            return
        }
        store.classicClick(n, shift: event.modifierFlags.contains(.shift))
    }

    func showPage(of index: Int) {
        let p = index / perPage
        if p != page { page = p }
    }
}

// MARK: - Mac thumbnail grid

final class MacPhotoGrid: NSView {
    static let thumbW: CGFloat = 160, thumbH: CGFloat = 120, cellW: CGFloat = 184, cellH: CGFloat = 162
    var onOpen: (Int) -> Void = { _ in }
    var onRetry: (Int) -> Void = { _ in }
    private var store: PhotoStore { PhotoStore.shared }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var columns: Int { max(1, Int((bounds.width - 16) / Self.cellW)) }

    private func cellRect(_ i: Int) -> NSRect {
        let cols = columns
        let used = CGFloat(cols) * Self.cellW
        let margin = max(8, (bounds.width - used) / 2)
        return NSRect(x: margin + CGFloat(i % cols) * Self.cellW, y: 12 + CGFloat(i / cols) * Self.cellH,
                      width: Self.cellW, height: Self.cellH)
    }

    func neededHeight(forWidth w: CGFloat) -> CGFloat {
        let cols = max(1, Int((w - 16) / Self.cellW))
        let rows = (store.count + cols - 1) / cols
        return CGFloat(rows) * Self.cellH + 24
    }

    override func setFrameSize(_ newSize: NSSize) {
        let minH = enclosingScrollView?.contentSize.height ?? newSize.height
        super.setFrameSize(NSSize(width: newSize.width, height: max(minH, neededHeight(forWidth: newSize.width))))
    }

    func relayout() {
        setFrameSize(NSSize(width: enclosingScrollView?.contentSize.width ?? bounds.width, height: 0))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12),
                                                     .foregroundColor: NSColor.secondaryLabelColor]
        let labelSel: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                        .foregroundColor: NSColor.white]
        for i in 0..<store.count {
            let c = cellRect(i)
            if !c.intersects(dirtyRect) { continue }
            let img = Self.pictureRect(c)
            let photo = store.photos[i]
            let sel = store.selected.contains(i)
            if sel {
                NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: img.insetBy(dx: -6, dy: -6), xRadius: 8, yRadius: 8).fill()
            }
            if let t = store.photos[i].thumb {
                NSGraphicsContext.current?.imageInterpolation = .high
                let path = NSBezierPath(roundedRect: img, xRadius: 4, yRadius: 4)
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                Imaging.nsImage(t).draw(in: img, from: .zero, operation: .copy, fraction: 1,
                                        respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(roundedRect: img, xRadius: 4, yRadius: 4).fill()
                if photo.needsRetry {
                    centered(L.t("notRead"), in: img, dy: store.fromFiles ? 0 : -10, color: .secondaryLabelColor)
                    if !store.fromFiles { centered("↻ " + L.t("retry"), in: img, dy: 10, color: .linkColor) }
                } else if photo.state != .waiting {
                    centered(L.t("loading"), in: img, dy: 0, color: .secondaryLabelColor)
                }
            }
            if photo.thumb != nil && photo.needsRetry {
                let m = retryMark(in: img)
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: m).fill()
                centered("!", in: m, dy: 0, color: .white)
            }
            let name = store.photos[i].name as NSString
            let attrs = sel ? labelSel : label
            let sz = name.size(withAttributes: attrs)
            let lr = NSRect(x: c.midX - sz.width / 2 - 8, y: img.maxY + 8, width: sz.width + 16, height: sz.height + 2)
            if sel {
                NSColor.selectedContentBackgroundColor.setFill()
                NSBezierPath(roundedRect: lr, xRadius: lr.height / 2, yRadius: lr.height / 2).fill()
            }
            name.draw(at: NSPoint(x: lr.minX + 8, y: lr.minY + 1), withAttributes: attrs)
        }
        if store.count == 0 {
            let s = (L.t("plugIn") as NSString)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15),
                                                        .foregroundColor: NSColor.secondaryLabelColor]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: max(10, (bounds.width - sz.width) / 2), y: 80), withAttributes: attrs)
        }
    }

    private static func pictureRect(_ cell: NSRect) -> NSRect {
        NSRect(x: cell.midX - thumbW / 2, y: cell.minY + 8, width: thumbW, height: thumbH)
    }

    private func centered(_ s: String, in r: NSRect, dy: CGFloat, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                    .foregroundColor: color]
        let sz = (s as NSString).size(withAttributes: attrs)
        (s as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2 + dy), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        var hitIndex: Int? = nil
        for i in 0..<store.count where cellRect(i).contains(p) { hitIndex = i; break }
        guard let i = hitIndex else {
            if !event.modifierFlags.contains(.command) { store.unselectAll() }
            return
        }
        if store.photos[i].wantsRetry(at: p, picture: Self.pictureRect(cellRect(i))) { onRetry(i); return }
        if event.clickCount == 2 {
            if store.photos[i].image != nil { onOpen(i) }
            return
        }
        store.macClick(i, command: event.modifierFlags.contains(.command),
                       shift: event.modifierFlags.contains(.shift))
    }

    override func keyDown(with event: NSEvent) {
        guard store.count > 0 else { return super.keyDown(with: event) }
        let cur = store.anchor ?? -1
        var next: Int? = nil
        switch event.keyCode {
        case 123: next = max(0, cur - 1)                           // left
        case 124: next = min(store.count - 1, cur + 1)             // right
        case 125: next = min(store.count - 1, cur + columns)       // down
        case 126: next = max(0, cur - columns)                     // up
        case 36, 49: if cur >= 0 { onOpen(cur) }; return           // return / space
        default: super.keyDown(with: event); return
        }
        if let n = next {
            store.macClick(n, command: false, shift: event.modifierFlags.contains(.shift))
            scrollToVisible(cellRect(n))
        }
    }
}

// MARK: - Window controller

final class PhotoWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private(set) var window: NSWindow!
    private var classicGrid: ClassicPhotoGrid?
    private var macGrid: MacPhotoGrid?
    private var classicStatus: Win2kStatusBar?
    private var caption: Win2kCaption?
    private var classicButtons: [(Win2kButton, String)] = []
    private var macStatus: NSTextField?
    private var macProgress: NSProgressIndicator?
    private var observer: UUID?
    weak var app: AppController?

    init(app: AppController) {
        self.app = app
        super.init()
        observer = PhotoStore.shared.observe { [weak self] in self?.refresh() }
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(languageChanged),
                                               name: .languageChanged, object: nil)
    }

    @objc private func languageChanged() { rebuild() }

    func rebuild() {
        let frame = window?.frame
        window?.orderOut(nil)
        window?.delegate = nil
        build()
        if let f = frame { window.setFrameTopLeftPoint(NSPoint(x: f.minX, y: f.maxY)) }
        show()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func build() {
        classicGrid = nil; macGrid = nil; classicStatus = nil; caption = nil
        macStatus = nil; macProgress = nil; classicButtons = []
        if Skin.current == .classic { buildClassic() } else { buildMac() }
        window.delegate = self
        refresh()
    }

    // ---------------------------------------------------------------- classic

    private func buildClassic() {
        // dsc.exe Form1: client 471 x 465 (pages 372, buttons 69, status bar 25), BorderWidth 2
        let cx: CGFloat = 4, cy: CGFloat = 23
        let W: CGFloat = 471 + 2 * cx, H: CGFloat = cy + 465 + 4
        let w = ClassicWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                              styleMask: [.borderless, .miniaturizable], backing: .buffered, defer: false)
        w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.title = L.t("photoTitle")
        let root = Win2kPanel(frame: NSRect(x: 0, y: 0, width: W, height: H))
        root.raised = true
        root.bevelWidth = 2
        w.contentView = root

        let cap = Win2kCaption(title: L.t("photoTitle"))
        cap.icon = NSApp.applicationIconImage
        cap.onClose = { [weak self] in self?.app?.exitApp() }
        cap.frame = NSRect(x: 3, y: 3, width: W - 6, height: 18)
        root.addSubview(cap)
        caption = cap

        let grid = ClassicPhotoGrid(frame: NSRect(x: cx, y: cy, width: 471, height: 372))
        grid.onOpen = { [weak self] n in self?.app?.openBrowser(at: n) }
        grid.onRetry = { [weak self] n in self?.app?.retryPicture(n) }
        root.addSubview(grid)
        classicGrid = grid

        // Panel3 (top 372): Snapshot SelectAll UnSelectAll / Save Browser Language (124 x 28), Exit (80 x 57)
        let bx = cx + 2, by = cy + 372 + 7
        let defs: [(String, CGFloat, CGFloat, CGFloat, CGFloat, () -> Void)] = [
            ("snapshot", bx, by, 124, 28, { [weak self] in self?.app?.snapshot() }),
            ("selectAll", bx + 128, by, 124, 28, { PhotoStore.shared.selectAll() }),
            ("unselectAll", bx + 256, by, 124, 28, { PhotoStore.shared.unselectAll() }),
            ("save", bx, by + 29, 124, 28, { [weak self] in self?.app?.saveSelected() }),
            ("browser", bx + 128, by + 29, 124, 28, { [weak self] in self?.app?.openBrowser(at: nil) }),
            ("language", bx + 256, by + 29, 124, 28, { [weak self] in self?.app?.chooseLanguage() }),
            ("exit", bx + 384, by, 80, 57, { [weak self] in self?.app?.exitApp() }),
        ]
        for (key, x, y, bwid, bhgt, act) in defs {
            let b = Win2kButton(L.t(key), action: act)
            b.frame = NSRect(x: x, y: y, width: bwid, height: bhgt)
            b.toolTip = L.t(key)
            root.addSubview(b)
            classicButtons.append((b, key))
        }
        let sb = Win2kStatusBar(frame: NSRect(x: cx, y: cy + 440, width: 471, height: 25))
        sb.widths = [138, 138]
        root.addSubview(sb)
        classicStatus = sb

        w.center()
        window = w
    }

    // ---------------------------------------------------------------- mac

    private func buildMac() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = L.t("photoTitle")
        w.minSize = NSSize(width: 480, height: 320)
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("MacPhotoWindow")

        let content = NSView(frame: w.contentLayoutRect)
        content.autoresizingMask = [.width, .height]
        w.contentView = content

        let barH: CGFloat = 30
        let scroll = NSScrollView(frame: NSRect(x: 0, y: barH, width: content.bounds.width,
                                                height: content.bounds.height - barH))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let grid = MacPhotoGrid(frame: NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 400))
        grid.autoresizingMask = [.width]
        grid.onOpen = { [weak self] n in self?.app?.openBrowser(at: n) }
        grid.onRetry = { [weak self] n in self?.app?.retryPicture(n) }
        scroll.documentView = grid
        content.addSubview(scroll)
        macGrid = grid
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 12, y: 7, width: content.bounds.width - 230, height: 16)
        status.autoresizingMask = [.width, .maxYMargin]
        status.font = NSFont.systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        content.addSubview(status)
        macStatus = status

        let prog = NSProgressIndicator(frame: NSRect(x: content.bounds.width - 212, y: 8, width: 200, height: 14))
        prog.autoresizingMask = [.minXMargin, .maxYMargin]
        prog.style = .bar
        prog.isIndeterminate = false
        prog.minValue = 0
        prog.maxValue = 1
        prog.controlSize = .small
        content.addSubview(prog)
        macProgress = prog

        let tb = NSToolbar(identifier: "PhotoToolbar")
        tb.delegate = self
        tb.displayMode = .iconAndLabel
        w.toolbar = tb
        if #available(macOS 11.0, *) { w.toolbarStyle = .unified }

        window = w
        if w.frame.origin == .zero { w.center() }
        grid.relayout()
    }

    @objc private func clipResized() { macGrid?.relayout() }

    // toolbar
    private let items: [(String, String, String)] = [
        ("snapshot", "camera", "snapshot"), ("save", "square.and.arrow.down", "save"),
        ("share", "square.and.arrow.up", "share"), ("browser", "photo", "browser"),
        ("selectAll", "checkmark.circle", "selectAll"), ("create", "wand.and.stars", "create"),
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids = items.prefix(4).map { NSToolbarItem.Identifier($0.0) }
        ids.append(.flexibleSpace)
        ids.append(contentsOf: items.suffix(2).map { NSToolbarItem.Identifier($0.0) })
        return ids
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        items.map { NSToolbarItem.Identifier($0.0) } + [.flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let def = items.first(where: { $0.0 == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = L.t(def.2)
        item.paletteLabel = L.t(def.2)
        item.toolTip = L.t(def.2)
        if #available(macOS 11.0, *) {
            item.image = NSImage(systemSymbolName: def.1, accessibilityDescription: L.t(def.2))
        }
        item.target = self
        item.action = #selector(toolbarAction(_:))
        return item
    }

    @objc private func toolbarAction(_ sender: NSToolbarItem) {
        switch sender.itemIdentifier.rawValue {
        case "snapshot": app?.snapshot()
        case "save": app?.saveSelected()
        case "share":
            if let v = window.contentView { app?.share(from: v) }
        case "browser": app?.openBrowser(at: nil)
        case "selectAll":
            if PhotoStore.shared.selected.count == PhotoStore.shared.count { PhotoStore.shared.unselectAll() }
            else { PhotoStore.shared.selectAll() }
        case "create":
            if let v = window.contentView { app?.showCreateMenu(in: v) }
        default: break
        }
    }

    // ---------------------------------------------------------------- refresh

    func refresh() {
        let s = PhotoStore.shared
        let total = L.t("totalImages") + "\(s.count)"
        let ready = app?.cameraReady == true
        if let sb = classicStatus {
            sb.texts = [total, s.statusRight, ready ? L.t("ready") : L.t("notReady")]
            sb.progress = s.progress
            for (b, key) in classicButtons where key == "snapshot" {
                b.isEnabled = ready && !s.loading && !s.fromFiles
            }
        }
        classicGrid?.needsDisplay = true
        if let g = macGrid {
            g.relayout()
        }
        if let st = macStatus {
            var parts = [total]
            if !s.statusRight.isEmpty { parts.append(s.statusRight) }
            if !s.selected.isEmpty { parts.append("\(s.selected.count) selected") }
            parts.append(ready ? L.t("ready") : L.t("notReady"))
            st.stringValue = parts.joined(separator: "   ·   ")
        }
        if let p = macProgress {
            p.isHidden = s.progress <= 0
            p.doubleValue = s.progress
        }
    }

    func reveal(_ index: Int) { classicGrid?.showPage(of: index) }

    // NSWindowDelegate
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        app?.exitApp()
        return false
    }
}
