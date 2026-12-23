import AppKit
import QuartzCore

/// Shows live frames (GPU-scaled layer) with an overlay label.
final class VideoView: NSView {
    private let overlay = NSTextField(labelWithString: "")
    private let flashLayer = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .linear
        flashLayer.backgroundColor = NSColor.white.cgColor
        flashLayer.opacity = 0
        layer?.addSublayer(flashLayer)
        overlay.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        overlay.textColor = .white
        overlay.wantsLayer = true
        overlay.shadow = {
            let s = NSShadow()
            s.shadowColor = .black
            s.shadowBlurRadius = 2
            s.shadowOffset = NSSize(width: 0, height: -1)
            return s
        }()
        overlay.frame = NSRect(x: 8, y: frame.height - 26, width: 400, height: 20)
        overlay.autoresizingMask = [.minYMargin, .maxXMargin]
        addSubview(overlay)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        flashLayer.frame = bounds
    }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
    }

    func setOverlay(_ s: String, color: NSColor = .white) {
        overlay.stringValue = s
        overlay.textColor = color
    }

    func flash() {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0.85
        a.toValue = 0
        a.duration = 0.35
        flashLayer.add(a, forKey: "flash")
    }
}

struct VideoSettings {
    var brightness: Float = 0
    var contrast: Float = 1
    var saturation: Float = 1
    var rotate = false
    var mirror = false
}

/// The live "LARGAN Chameleon Video Camera" window.
final class VideoWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private(set) var window: NSWindow!
    private var videoView: VideoView!
    private var classicButtons: [String: Win2kButton] = [:]
    private var classicStatus: Win2kStatusBar?
    private var macStatus: NSTextField?
    private var recordItem: NSToolbarItem?
    weak var app: AppController?

    static let formats: [(Int, Int)] = [(320, 240), (640, 480), (800, 592)]
    private(set) var format: (Int, Int)
    private var running = false

    // frame pipeline
    private let lock = NSLock()
    private var pending: Data?
    private var busy = false
    private var settings = VideoSettings()
    private let decodeQueue = DispatchQueue(label: "chameleon.decode", qos: .userInteractive)
    private var recorder: Recorder?
    private var recordStart: Date?
    private(set) var lastFrame: CGImage?
    private var shown = 0
    private var fps: Double = 0
    private var fpsTimer: Timer?
    private var snapshots = 0
    private var sourcePanel: VideoSourcePanel?

    init(app: AppController) {
        self.app = app
        let w = UserDefaults.standard.integer(forKey: "videoWidth")
        let h = UserDefaults.standard.integer(forKey: "videoHeight")
        format = VideoWindowController.formats.first(where: { $0.0 == w && $0.1 == h }) ?? (320, 240)
        super.init()
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild),
                                               name: .languageChanged, object: nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    // MARK: windows

    @objc func rebuild() {
        let wasVisible = isVisible
        let frame = window?.frame
        window?.delegate = nil
        window?.orderOut(nil)
        build()
        if let f = frame { window.setFrameTopLeftPoint(NSPoint(x: f.minX, y: f.maxY)) }
        if wasVisible { window.makeKeyAndOrderFront(nil) }
        if let img = lastFrame { videoView.show(img) }
    }

    private var displaySize: NSSize {
        let (w, h) = format
        if Skin.current == .classic { return NSSize(width: w, height: h) }   // 1:1, like video.exe
        return w <= 320 ? NSSize(width: CGFloat(w) * 1.5, height: CGFloat(h) * 1.5) : NSSize(width: w, height: h)
    }

    private func build() {
        classicButtons = [:]
        classicStatus = nil
        macStatus = nil
        recordItem = nil
        if Skin.current == .classic { buildClassic() } else { buildMac() }
        window.delegate = self
        updateStatus()
    }

    private func buildClassic() {
        // video.exe Form1: BorderWidth 2, Panel3 110 px wide with 104 x 25 buttons, picture beside it.
        // (Mirror and Record are additions; the rest are the original buttons in the original order.)
        let ds = displaySize
        let cx: CGFloat = 4, cy: CGFloat = 23
        let colW: CGFloat = 110
        let keys = ["videoFormat", "videoSource", "vSnapshot", "rotate", "mirror", "record", "vExit"]
        let colH = CGFloat(keys.count) * 25 + 5
        let clientW = colW + ds.width + 4, clientH = max(ds.height + 4, colH)
        let W = clientW + 2 * cx, H = cy + clientH + 4
        let w = ClassicWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                              styleMask: [.borderless, .miniaturizable], backing: .buffered, defer: false)
        w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.title = L.t("videoTitle")
        let root = Win2kPanel(frame: NSRect(x: 0, y: 0, width: W, height: H))
        root.bevelWidth = 2
        w.contentView = root

        let cap = Win2kCaption(title: L.t("videoTitle"))
        cap.icon = NSApp.applicationIconImage
        cap.onClose = { [weak self] in self?.exitVideo() }
        cap.frame = NSRect(x: 3, y: 3, width: W - 6, height: 18)
        root.addSubview(cap)

        let col = Win2kPanel(frame: NSRect(x: cx, y: cy, width: colW, height: colH))
        root.addSubview(col)
        for (i, key) in keys.enumerated() {
            let action = key == "vSnapshot" ? "snapshot" : key == "vExit" ? "exit" : key
            let b = Win2kButton(L.t(key)) { [weak self] in self?.classicAction(action) }
            b.frame = NSRect(x: 3, y: 3 + CGFloat(i) * 25, width: 104, height: 25)
            col.addSubview(b)
            classicButtons[action] = b
        }

        let frameView = Win2kPanel(frame: NSRect(x: cx + colW, y: cy, width: ds.width + 4, height: ds.height + 4))
        frameView.raised = false
        frameView.bevelWidth = 2
        root.addSubview(frameView)
        let vv = VideoView(frame: NSRect(x: 2, y: 2, width: ds.width, height: ds.height))
        frameView.addSubview(vv)
        videoView = vv

        w.center()
        window = w
    }

    private func buildMac() {
        let ds = displaySize
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ds.width, height: ds.height + 28),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = L.t("videoTitle")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 360, height: 300)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: ds.width, height: ds.height + 28))
        content.autoresizingMask = [.width, .height]
        w.contentView = content
        let vv = VideoView(frame: NSRect(x: 0, y: 28, width: ds.width, height: ds.height))
        vv.autoresizingMask = [.width, .height]
        content.addSubview(vv)
        videoView = vv
        let st = NSTextField(labelWithString: "")
        st.frame = NSRect(x: 10, y: 6, width: ds.width - 20, height: 16)
        st.autoresizingMask = [.width, .maxYMargin]
        st.font = NSFont.systemFont(ofSize: 12)
        st.textColor = .secondaryLabelColor
        content.addSubview(st)
        macStatus = st

        let tb = NSToolbar(identifier: "VideoToolbar")
        tb.delegate = self
        tb.displayMode = .iconAndLabel
        w.toolbar = tb
        if #available(macOS 11.0, *) { w.toolbarStyle = .unified }
        w.center()
        window = w
    }

    private let tbItems: [(String, String)] = [
        ("snapshot", "camera"), ("record", "record.circle"), ("videoFormat", "rectangle.expand.vertical"),
        ("videoSource", "slider.horizontal.3"), ("rotate", "rotate.right"), ("mirror", "arrow.left.and.right.righttriangle.left.righttriangle.right"),
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids = tbItems.prefix(2).map { NSToolbarItem.Identifier($0.0) }
        ids.append(.flexibleSpace)
        ids.append(contentsOf: tbItems.suffix(4).map { NSToolbarItem.Identifier($0.0) })
        return ids
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        tbItems.map { NSToolbarItem.Identifier($0.0) } + [.flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let def = tbItems.first(where: { $0.0 == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = L.t(def.0)
        item.paletteLabel = L.t(def.0)
        item.toolTip = L.t(def.0)
        if #available(macOS 11.0, *) {
            item.image = NSImage(systemSymbolName: def.1, accessibilityDescription: L.t(def.0))
                ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
        }
        item.target = self
        item.action = #selector(toolbarAction(_:))
        if def.0 == "record" { recordItem = item }
        return item
    }

    @objc private func toolbarAction(_ sender: NSToolbarItem) {
        let key = sender.itemIdentifier.rawValue
        if key == "videoFormat" {
            showFormatMenu(at: nil)
        } else {
            classicAction(key)
        }
    }

    private func classicAction(_ key: String) {
        switch key {
        case "videoFormat": showFormatMenu(at: classicButtons["videoFormat"])
        case "videoSource": showSourcePanel()
        case "snapshot": snapshot()
        case "rotate": lock.lock(); settings.rotate.toggle(); lock.unlock()
        case "mirror": lock.lock(); settings.mirror.toggle(); lock.unlock()
        case "record": toggleRecording()
        case "exit": exitVideo()
        default: break
        }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: streaming

    func start() {
        guard !running else { return }
        running = true
        videoView?.setOverlay("…")
        CameraService.shared.startVideo(width: format.0, height: format.1, onFrame: { [weak self] d in
            self?.ingest(d)
        }, done: { [weak self] ok in
            guard let self = self else { return }
            if !ok {
                self.running = false
                self.videoView.setOverlay(L.t("notReady"), color: .systemRed)
            } else {
                self.videoView.setOverlay("")
            }
        })
        fpsTimer?.invalidate()
        fpsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.fps = Double(self.shown)
            self.shown = 0
            self.updateStatus()
        }
    }

    func stop(_ done: (() -> Void)? = nil) {
        fpsTimer?.invalidate()
        fpsTimer = nil
        if recorder != nil { stopRecording() }
        guard running else { done?(); return }
        running = false
        CameraService.shared.stopVideo(done)
    }

    private func ingest(_ d: Data) {            // USB thread
        lock.lock()
        if busy {
            pending = d
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        decodeQueue.async { [weak self] in self?.process(d) }
    }

    private func process(_ first: Data) {       // decode queue
        var next: Data? = first
        while let d = next {
            render(d)
            lock.lock()
            next = pending
            pending = nil
            if next == nil { busy = false }
            lock.unlock()
        }
    }

    private func render(_ d: Data) {
        guard var dec = Imaging.decodeRGBA(d, colorFix: Prefs.colorFixAmount) else { return }
        lock.lock()
        let s = settings
        let rec = recorder
        lock.unlock()
        let w = Int32(dec.width), h = Int32(dec.height)
        dec.pixels.withUnsafeMutableBufferPointer { p in
            cc_adjust(p.baseAddress, w, h, s.brightness, s.contrast, s.saturation)
            if s.rotate { cc_rotate180(p.baseAddress, w, h) }
            if s.mirror { cc_mirror(p.baseAddress, w, h) }
        }
        guard let img = Imaging.cgImage(rgba: dec.pixels, width: dec.width, height: dec.height) else { return }
        if let r = rec, r.width == dec.width, r.height == dec.height { r.append(img) }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lastFrame = img
            self.shown += 1
            self.videoView.show(img)
        }
    }

    // MARK: actions

    func snapshot() {
        guard let img = lastFrame else { NSSound.beep(); return }
        let url = Imaging.uniqueURL(in: Imaging.picturesFolder, base: "Snapshot \(Imaging.timestamp())", ext: "jpg")
        if Imaging.write(img, to: url, comment: PhotoLibrary.comment(for: img)) {
            snapshots += 1
            videoView.flash()
            NSSound(named: NSSound.Name("Tink"))?.play()
            updateStatus()
            CaptureStore.shared.add(img, name: String(format: "%03ld", CaptureStore.shared.count + 1))
            app?.showCaptureBrowser(beside: window)
        }
    }

    func toggleRecording() {
        if recorder != nil { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        guard let img = lastFrame else { NSSound.beep(); return }
        let url = Imaging.uniqueURL(in: Imaging.picturesFolder, base: "Video \(Imaging.timestamp())", ext: "mp4")
        guard let r = Recorder(url: url, width: img.width, height: img.height) else { NSSound.beep(); return }
        lock.lock()
        recorder = r
        lock.unlock()
        recordStart = Date()
        updateRecordUI()
    }

    /// Stop recording; `done` is called when the file is finished (nil if nothing was recorded).
    func stopRecording(_ done: ((URL?) -> Void)? = nil) {
        lock.lock()
        let r = recorder
        recorder = nil
        lock.unlock()
        recordStart = nil
        updateRecordUI()
        guard let rec = r else { done?(nil); return }
        rec.finish { url in
            if let done = done { done(url) } else if let url = url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    var isRecording: Bool { recorder != nil }

    private func updateRecordUI() {
        let rec = recorder != nil
        if let b = classicButtons["record"] {
            b.title = rec ? L.t("stop") : L.t("record")
            b.titleColor = rec ? Win2k.red : .black
        }
        recordItem?.label = rec ? L.t("stop") : L.t("record")
        if #available(macOS 11.0, *) {
            recordItem?.image = NSImage(systemSymbolName: rec ? "stop.circle.fill" : "record.circle",
                                        accessibilityDescription: nil)
        }
        updateStatus()
    }

    private func updateStatus() {
        let (w, h) = format
        var rec = ""
        if let t0 = recordStart {
            let s = Int(Date().timeIntervalSince(t0))
            rec = String(format: "● %@ %ld:%02ld", L.t("recording"), s / 60, s % 60)
        }
        videoView?.setOverlay(rec, color: .systemRed)
        let fpsText = String(format: "%ldx%ld  %.0f %@", w, h, fps, L.t("fps"))
        let snaps = snapshots > 0 ? "\(L.t("snapshot")): \(snapshots)" : ""
        classicStatus?.texts = [fpsText, snaps, rec]
        macStatus?.stringValue = [fpsText, snaps, rec].filter { !$0.isEmpty }.joined(separator: "   ·   ")
    }

    func showFormatMenu(at view: NSView?) {
        let menu = NSMenu()
        for (i, f) in Self.formats.enumerated() {
            let title = "\(f.0) x \(f.1)" + (f.0 == 800 ? "  (experimental)" : "")
            let item = NSMenuItem(title: title, action: #selector(pickFormat(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = (f.0 == format.0 && f.1 == format.1) ? .on : .off
            menu.addItem(item)
        }
        if let v = view {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height + 2), in: v)
        } else if let v = window.contentView {
            let p = v.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            _ = menu.popUp(positioning: nil, at: p, in: v)
        }
    }

    @objc func pickFormat(_ sender: NSMenuItem) {
        let f = Self.formats[sender.tag]
        if f.0 == format.0 && f.1 == format.1 { return }
        setFormat(f)
    }

    func setFormat(_ f: (Int, Int)) {
        let wasRunning = running
        stop { [weak self] in
            guard let self = self else { return }
            self.format = f
            UserDefaults.standard.set(f.0, forKey: "videoWidth")
            UserDefaults.standard.set(f.1, forKey: "videoHeight")
            self.rebuild()
            if wasRunning { self.start() }
        }
    }

    func showSourcePanel() {
        if sourcePanel == nil {
            lock.lock()
            let s = settings
            lock.unlock()
            sourcePanel = VideoSourcePanel(initial: s) { [weak self] b, c, sat in
                guard let self = self else { return }
                self.lock.lock()
                self.settings.brightness = b
                self.settings.contrast = c
                self.settings.saturation = sat
                self.lock.unlock()
            }
        }
        sourcePanel?.show(near: window)
    }

    func rotate() { classicAction("rotate") }
    func mirror() { classicAction("mirror") }

    func exitVideo() {
        stop()
        window.orderOut(nil)
        sourcePanel?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        exitVideo()
        return false
    }
}

/// "Video Source": brightness / contrast / colour sliders.
final class VideoSourcePanel: NSObject {
    private let panel: NSPanel
    private var sliders: [NSSlider] = []
    private let onChange: (Float, Float, Float) -> Void

    init(initial: VideoSettings, onChange: @escaping (Float, Float, Float) -> Void) {
        self.onChange = onChange
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 170),
                        styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        panel.title = L.t("videoSource")
        panel.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 170))
        let rows: [(String, Double, Double, Double)] = [
            ("brightness", -0.5, 0.5, Double(initial.brightness)),
            ("contrast", 0.3, 2.0, Double(initial.contrast)),
            ("saturation", 0.0, 2.0, Double(initial.saturation)),
        ]
        for (i, r) in rows.enumerated() {
            let y = CGFloat(130 - i * 36)
            let lab = NSTextField(labelWithString: L.t(r.0))
            lab.frame = NSRect(x: 14, y: y, width: 80, height: 18)
            v.addSubview(lab)
            let s = NSSlider(value: r.3, minValue: r.1, maxValue: r.2, target: self, action: #selector(changed))
            s.frame = NSRect(x: 96, y: y - 2, width: 190, height: 22)
            s.isContinuous = true
            v.addSubview(s)
            sliders.append(s)
        }
        let reset = NSButton(title: L.t("default"), target: self, action: #selector(resetAll))
        reset.frame = NSRect(x: 96, y: 12, width: 90, height: 28)
        reset.bezelStyle = .rounded
        v.addSubview(reset)
        let ok = NSButton(title: L.t("ok"), target: self, action: #selector(close))
        ok.frame = NSRect(x: 196, y: 12, width: 90, height: 28)
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        v.addSubview(ok)
        panel.contentView = v
    }

    @objc private func changed() {
        onChange(Float(sliders[0].doubleValue), Float(sliders[1].doubleValue), Float(sliders[2].doubleValue))
    }

    @objc private func resetAll() {
        sliders[0].doubleValue = 0
        sliders[1].doubleValue = 1
        sliders[2].doubleValue = 1
        changed()
    }

    @objc func close() { panel.orderOut(nil) }

    func show(near w: NSWindow?) {
        if let w = w, !panel.isVisible {
            panel.setFrameTopLeftPoint(NSPoint(x: w.frame.maxX + 8, y: w.frame.maxY))
        }
        panel.makeKeyAndOrderFront(nil)
    }
}
