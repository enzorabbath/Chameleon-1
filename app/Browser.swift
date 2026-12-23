import AppKit

/// Snapshots taken in the video window (the original "Image Browser" of video.exe).
final class CaptureStore {
    static let shared = CaptureStore()
    private(set) var items: [(CGImage, String)] = []
    var count: Int { items.count }
    var onChange: (() -> Void)?
    func add(_ img: CGImage, name: String) {
        items.append((img, name))
        onChange?()
    }
    func rotate(_ i: Int, by d: Int) {
        guard i >= 0, i < items.count, let r = Imaging.rotated(items[i].0, turns: d) else { return }
        items[i].0 = r
    }
}

/// "Image Browser": toolbar (Previous, Next, Zoom In, Zoom Out, Save As, Save All), the picture,
/// and a status bar ("Images : n" | name). Used for camera photos and for video snapshots.
final class BrowserWindowController: NSObject, NSWindowDelegate {
    enum Source { case photos, captures }
    let source: Source
    weak var app: AppController?
    private(set) var window: NSWindow!
    private var scroll: NSScrollView!
    private var imageView: NSImageView!
    private var classicStatus: Win2kStatusBar?
    private var macStatus: NSTextField?
    private var index = 0
    private var zoom: CGFloat = 0.5          // the original opened at 320 x 240
    private static let zooms: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4]
    private var observer: UUID?

    init(app: AppController, source: Source) {
        self.app = app
        self.source = source
        super.init()
        build()
        if source == .photos {
            observer = PhotoStore.shared.observe { [weak self] in self?.update(resize: false) }
        } else {
            CaptureStore.shared.onChange = { [weak self] in
                guard let self = self else { return }
                self.index = max(0, CaptureStore.shared.count - 1)
                self.update(resize: false)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .languageChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .skinChanged, object: nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    // MARK: data

    private var count: Int { source == .photos ? PhotoStore.shared.count : CaptureStore.shared.count }

    private func item(_ i: Int) -> (CGImage, String)? {
        if source == .photos {
            let s = PhotoStore.shared
            guard i >= 0, i < s.count, let img = s.photos[i].image else { return nil }
            return (img, s.photos[i].name)
        }
        let c = CaptureStore.shared
        guard i >= 0, i < c.count else { return nil }
        return c.items[i]
    }

    private var allItems: [PhotoLibrary.Item] {
        (0..<count).compactMap { i in
            guard let it = item(i) else { return nil }
            let raw = source == .photos ? PhotoStore.shared.photos[i].raw : nil
            return PhotoLibrary.Item(image: it.0, name: it.1, raw: raw)
        }
    }

    private var title: String { L.t(source == .photos ? "browserTitle" : "captureTitle") }

    // MARK: window

    @objc private func rebuild() {
        let vis = isVisible
        let f = window?.frame
        window?.delegate = nil
        window?.orderOut(nil)
        build()
        if let f = f { window.setFrameTopLeftPoint(NSPoint(x: f.minX, y: f.maxY)) }
        update(resize: true)
        if vis { window.makeKeyAndOrderFront(nil) }
    }

    private func build() {
        classicStatus = nil
        macStatus = nil
        let classic = Skin.current == .classic
        let barH: CGFloat = 30, statusH: CGFloat = classic ? 19 : 24, capH: CGFloat = classic ? 21 : 0
        let start = NSSize(width: 320, height: 240)
        let W = start.width + (classic ? 8 : 0)
        let H = capH + barH + start.height + statusH + (classic ? 4 : 0)
        let w: NSWindow
        let root: NSView
        if classic {
            let cw = ClassicWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                                   styleMask: [.borderless, .miniaturizable, .resizable], backing: .buffered, defer: false)
            cw.hasShadow = true
            let p = Win2kPanel(frame: NSRect(x: 0, y: 0, width: W, height: H))
            p.bevelWidth = 2
            root = p
            w = cw
        } else {
            w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            let v = FlippedView(frame: NSRect(x: 0, y: 0, width: W, height: H))
            root = v
        }
        w.isReleasedWhenClosed = false
        w.title = title
        w.minSize = NSSize(width: 240, height: 200)
        root.autoresizingMask = [.width, .height]
        w.contentView = root
        let inset: CGFloat = classic ? 4 : 0

        if classic {
            let cap = Win2kCaption(title: title)
            cap.icon = NSApp.applicationIconImage
            cap.onClose = { [weak self] in self?.window.orderOut(nil) }
            cap.frame = NSRect(x: 3, y: 3, width: W - 6, height: 18)
            cap.autoresizingMask = [.width]
            root.addSubview(cap)
        }

        // toolbar (video's browser had Save All / Save As first, the photo browser Previous first)
        let order: [String] = source == .captures
            ? ["saveAll", "saveAs", "prev", "next", "zoomIn", "zoomOut", "rotateLeft", "rotateRight"]
            : ["prev", "next", "zoomIn", "zoomOut", "rotateLeft", "rotateRight", "saveAs", "saveAll"]
        let icons = ["prev": "tb_prev", "next": "tb_next", "zoomIn": "tb_zoomin", "zoomOut": "tb_zoomout",
                     "saveAs": "tb_saveas", "saveAll": "tb_saveall", "rotateLeft": "tb_rotl", "rotateRight": "tb_rotr"]
        let symbols = ["prev": "chevron.left", "next": "chevron.right", "zoomIn": "plus.magnifyingglass",
                       "zoomOut": "minus.magnifyingglass", "saveAs": "square.and.arrow.down",
                       "saveAll": "square.and.arrow.down.on.square", "rotateLeft": "rotate.left",
                       "rotateRight": "rotate.right"]
        var x = inset
        for key in order {
            let act: () -> Void = { [weak self] in self?.doAction(key) }
            if classic {
                let b = Win2kToolButton(image: Win2k.icon(icons[key] ?? ""), disabled: Win2k.icon((icons[key] ?? "") + "_disabled"),
                                        tip: L.t(key), action: act)
                b.frame = NSRect(x: x, y: capH + 4, width: 23, height: 22)
                root.addSubview(b)
                x += 23
            } else {
                let b = ClosureButton(title: "", action: act)
                if #available(macOS 11.0, *) {
                    b.image = NSImage(systemSymbolName: symbols[key] ?? "circle", accessibilityDescription: L.t(key))
                }
                b.bezelStyle = .texturedRounded
                b.toolTip = L.t(key)
                b.frame = NSRect(x: x + 6, y: 3, width: 36, height: 24)
                root.addSubview(b)
                x += 38
            }
        }
        if !classic {
            let share = ClosureButton(title: "", action: { [weak self] in self?.share() })
            if #available(macOS 11.0, *) {
                share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: L.t("share"))
            }
            share.bezelStyle = .texturedRounded
            share.toolTip = L.t("share")
            share.frame = NSRect(x: x + 14, y: 3, width: 36, height: 24)
            root.addSubview(share)
        }

        let sv = NSScrollView(frame: NSRect(x: inset, y: capH + barH, width: W - 2 * inset,
                                            height: H - capH - barH - statusH - (classic ? 4 : 0)))
        sv.autoresizingMask = [.width, .height]
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true
        sv.borderType = classic ? .bezelBorder : .noBorder
        sv.backgroundColor = classic ? Win2k.face : .windowBackgroundColor
        let iv = NSImageView(frame: NSRect(origin: .zero, size: start))
        iv.imageScaling = .scaleAxesIndependently
        iv.imageFrameStyle = .none
        sv.documentView = iv
        root.addSubview(sv)
        scroll = sv
        imageView = iv

        if classic {
            let sb = Win2kStatusBar(frame: NSRect(x: inset, y: H - statusH - 4, width: W - 2 * inset, height: statusH))
            sb.widths = [100, 120]
            sb.autoresizingMask = [.width, .minYMargin]
            root.addSubview(sb)
            classicStatus = sb
        } else {
            let st = NSTextField(labelWithString: "")
            st.font = NSFont.systemFont(ofSize: 12)
            st.textColor = .secondaryLabelColor
            st.frame = NSRect(x: 10, y: H - statusH + 4, width: W - 20, height: 16)
            st.autoresizingMask = [.width, .minYMargin]
            root.addSubview(st)
            macStatus = st
        }
        window = w
        w.delegate = self
    }

    // MARK: showing

    func show(at i: Int) {
        index = i
        update(resize: true)
        if window.frame.origin == .zero || !isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    func showLatest(beside other: NSWindow?) {
        index = max(0, count - 1)
        update(resize: true)
        if !isVisible, let o = other {
            window.setFrameTopLeftPoint(NSPoint(x: o.frame.maxX + 8, y: o.frame.maxY))
        }
        window.orderFront(nil)
    }

    private func update(resize: Bool) {
        guard window != nil else { return }
        let n = count
        if index >= n { index = max(0, n - 1) }
        let it = item(index)
        if let current = it {
            let img = current.0
            imageView.image = Imaging.nsImage(img)
            let size = NSSize(width: CGFloat(img.width) * zoom, height: CGFloat(img.height) * zoom)
            imageView.setFrameSize(size)
            if resize { fitWindow(to: size) }
        } else {
            imageView.image = nil
        }
        let name = it?.1 ?? ""
        classicStatus?.texts = [L.t("images") + "\(n)", name.isEmpty ? "" : name + ".jpg", ""]
        macStatus?.stringValue = n > 0 ? "\(name)   (\(index + 1) / \(n))   \(Int(zoom * 100))%" : ""
        window.title = title
    }

    /// Grow or shrink the window so the picture fits (within the screen), as the original did.
    private func fitWindow(to size: NSSize) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let chrome = NSSize(width: window.frame.width - scroll.contentSize.width,
                            height: window.frame.height - scroll.contentSize.height)
        let vis = screen.visibleFrame
        let w = min(vis.width - 40, max(Skin.current == .classic ? 260 : 400, size.width + chrome.width))
        let h = min(vis.height - 40, size.height + chrome.height)
        var f = window.frame
        let top = f.maxY
        f.size = NSSize(width: w, height: h)
        f.origin.y = top - h
        window.setFrame(f, display: true, animate: false)
    }

    private func doAction(_ key: String) {
        switch key {
        case "prev": step(-1)
        case "next": step(1)
        case "zoomIn": setZoom(up: true)
        case "zoomOut": setZoom(up: false)
        case "saveAs": saveAs()
        case "saveAll": app?.saveToPicturesFolder(allItems, base: source == .photos ? "Chameleon" : "Snapshot")
        case "rotateLeft": rotateCurrent(by: -1)
        case "rotateRight": rotateCurrent(by: 1)
        default: break
        }
    }

    /// Turn the picture being viewed (also from the menu: Rotate Left / Right).
    func rotateCurrent(by d: Int) {
        guard index < count else { NSSound.beep(); return }
        if source == .photos { PhotoStore.shared.rotate([index], by: d) }
        else { CaptureStore.shared.rotate(index, by: d) }
        update(resize: true)
    }

    var isKey: Bool { window?.isKeyWindow ?? false }

    private func step(_ d: Int) {
        let n = count
        guard n > 0 else { return }
        index = (index + d + n) % n
        if source == .photos {
            PhotoStore.shared.selected = [index]
            PhotoStore.shared.anchor = index
            app?.revealInMainWindow(index)
        }
        update(resize: false)
    }

    private func setZoom(up: Bool) {
        let z = Self.zooms
        if up { zoom = z.first(where: { $0 > zoom + 0.001 }) ?? zoom }
        else { zoom = z.last(where: { $0 < zoom - 0.001 }) ?? zoom }
        update(resize: true)
    }

    private func saveAs() {
        guard let it = item(index) else { return }
        app?.saveImages([it], from: window)
    }

    private func share() {
        guard let it = item(index), let v = window.contentView else { return }
        app?.shareImages([it], from: v)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

/// NSButton that runs a closure.
final class ClosureButton: NSButton {
    private var handler: () -> Void = {}
    convenience init(title: String, action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        handler = action
        target = self
        self.action = #selector(fire)
    }
    @objc private func fire() { handler() }
}

/// Top-down coordinates (for the Mac-look browser layout).
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
