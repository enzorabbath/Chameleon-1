import AppKit
import UniformTypeIdentifiers

final class AppController: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var photoWC: PhotoWindowController!
    private(set) var videoWC: VideoWindowController?
    private var photoBrowser: BrowserWindowController?
    private var captureBrowser: BrowserWindowController?
    private var languageWindow: NSWindow?
    private var gallery: TemplateGalleryController?
    private var editors: [TemplateEditorController] = []
    private var splash: NSWindow?
    private var splashStatus: NSTextField?
    private var splashCount: NSTextField?
    private var launched = false
    private var loadGeneration = 0
    private let decodeQueue = DispatchQueue(label: "chameleon.photos", qos: .userInitiated, attributes: .concurrent)
    private var store: PhotoStore { PhotoStore.shared }

    var cameraReady: Bool { CameraService.shared.mode != .none }

    // MARK: launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let cam = CameraService.shared
        cam.onModeChange = { [weak self] m in self?.modeChanged(m) }
        if Skin.current == .classic { showSplash() }
        cam.start()
        let delay = Skin.current == .classic ? 1.8 : 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.finishLaunch() }
    }

    private func finishLaunch() {
        splash?.orderOut(nil)
        splash = nil
        photoWC = PhotoWindowController(app: self)
        launched = true
        photoWC.show()
        applyMode(CameraService.shared.mode, prompt: false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { photoWC?.show() }
        return true
    }

    /// Quitting while recording: finish the video file first (give up after 5 seconds).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let v = videoWC, v.isRecording else { return .terminateNow }
        var answered = false
        let reply: () -> Void = {
            if answered { return }
            answered = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        v.stopRecording { _ in reply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { reply() }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        videoWC?.stop()
        CameraService.shared.shutdown()
        PhotoLibrary.shared.finish()
    }

    /// The start-up panel of dsc.exe: LARGAN Digital logo, "Dual Mode Camera", Total Images / Download.
    private func showSplash() {
        let pw: CGFloat = 304, ph: CGFloat = 116, b: CGFloat = 3
        let W = pw + 2 * b, H = ph + 2 * b
        let w = ClassicWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        w.hasShadow = true
        w.level = .floating
        let root = Win2kPanel(frame: NSRect(x: 0, y: 0, width: W, height: H))
        root.bevelWidth = 3
        w.contentView = root
        let iv = NSImageView(frame: NSRect(x: b + 8, y: b + 8, width: 100, height: 100))
        if let url = Bundle.main.url(forResource: "chlogo", withExtension: "jpg"), let logo = NSImage(contentsOf: url) {
            iv.image = logo
        } else {
            iv.image = NSApp.applicationIconImage
        }
        iv.imageScaling = .scaleAxesIndependently
        root.addSubview(iv)
        func label(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor) -> NSTextField {
            let t = NSTextField(labelWithString: s)
            t.font = font
            t.textColor = color
            t.frame = NSRect(x: b + x, y: b + y, width: pw - x - 4, height: font.pointSize + 6)
            root.addSubview(t)
            return t
        }
        let arial = NSFont(name: "ArialMT", size: 19) ?? NSFont.systemFont(ofSize: 19)
        _ = label(L.t("splash"), 122, 17, arial, .blue)
        splashCount = label(L.t("totalImages"), 149, 52, Win2k.font(11), .black)
        splashStatus = label("…", 149, 77, Win2k.font(11), .black)
        w.center()
        w.makeKeyAndOrderFront(nil)
        splash = w
    }

    // MARK: camera mode

    private func modeChanged(_ m: CameraService.Mode) {
        if let s = splashStatus, splash != nil {
            s.stringValue = m == .none ? L.t("notReady") : L.t("ready")
        }
        guard launched else { return }
        applyMode(m, prompt: Skin.current == .classic)
    }

    private func applyMode(_ m: CameraService.Mode, prompt: Bool) {
        switch m {
        case .photo:
            videoWC?.exitVideo()
            if prompt && !askLaunch() { break }
            guard CameraService.shared.mode == .photo else { return }   // changed while the question was open
            loadFromCamera()
        case .video:
            if prompt && !askLaunch() { break }
            guard CameraService.shared.mode == .video else { return }
            openVideo()
        case .none:
            loadGeneration += 1
            store.loading = false
            store.statusRight = ""
            store.progress = 0
            store.stopWaiting()
            videoWC?.exitVideo()
        }
        photoWC?.refresh()
    }

    /// The original driver's "Chameleon Digital Camera On-Line ! Launch Driver ?" prompt.
    private func askLaunch() -> Bool {
        if MonitorAgent.isInstalled { return true }   // Chameleon Monitor already asked
        let a = NSAlert()
        a.messageText = "LARGAN Digital"
        a.informativeText = L.t("online")
        a.addButton(withTitle: L.t("yes"))
        a.addButton(withTitle: L.t("no"))
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    private func openVideo() {
        if videoWC == nil { videoWC = VideoWindowController(app: self) }
        videoWC?.show()
        videoWC?.start()
    }

    // MARK: photos

    func loadFromCamera() {
        loadGeneration += 1
        let gen = loadGeneration
        store.loading = true
        store.statusRight = L.t("download") + "0"
        photoWC?.refresh()
        CameraService.shared.photoCount { [weak self] n in
            guard let self = self, gen == self.loadGeneration else { return }
            guard n >= 0 else { self.endLoading(L.t("noAnswer")); return }
            self.store.reset(count: n)
            self.loadPictures(Array(0..<n), gen: gen)
        }
    }

    /// One round of downloading (all pictures, a new snapshot, or a retry).
    private final class LoadJob {
        let gen: Int
        let total: Int
        let stamp = Imaging.timestamp()      // the pictures of one round share the time in their names
        let autoSave = Prefs.autoSave
        let work = DispatchGroup()           // pictures still being decoded or saved
        var saved = 0, saveFailed = 0        // main thread
        init(gen: Int, total: Int) {
            self.gen = gen
            self.total = total
        }
    }

    /// Downloads the pictures one by one. The ones that arrive damaged get a second turn at the end.
    private func loadPictures(_ list: [Int], gen: Int) {
        loadNext(list[...], damaged: [], retrying: false, job: LoadJob(gen: gen, total: list.count))
    }

    /// Click on the mark of a picture that did not arrive (whole).
    func retryPicture(_ i: Int) {
        guard CameraService.shared.mode == .photo, !store.loading, !store.fromFiles else { NSSound.beep(); return }
        store.loading = true
        loadPictures([i], gen: loadGeneration)
    }

    private func loadNext(_ list: ArraySlice<Int>, damaged: [Int], retrying: Bool, job: LoadJob) {
        let gen = job.gen, total = job.total
        guard gen == loadGeneration else { return }
        guard let i = list.first else {
            if !retrying && !damaged.isEmpty {
                loadNext(damaged[...], damaged: [], retrying: true, job: job)
                return
            }
            job.work.notify(queue: .main) { [weak self] in
                guard let self = self, gen == self.loadGeneration else { return }
                self.endLoading(self.summary(job, damaged: damaged))
            }
            return
        }
        store.setState(i, .loading)
        CameraService.shared.download(i) { [weak self] data, complete in
            guard let self = self, gen == self.loadGeneration else { return }
            if let data = data {
                let look = Prefs.look
                let name = self.store.name(at: i)
                job.work.enter()
                self.decodeQueue.async {
                    let img = Imaging.decode(data, look: look)
                    DispatchQueue.main.async {
                        guard let img = img, gen == self.loadGeneration else { return }
                        self.store.set(i, raw: data, image: img)
                        if Prefs.look != look, i < self.store.count { self.redecode(self.store.photos[i]) }
                    }
                    guard complete, job.autoSave, let whole = img else { job.work.leave(); return }
                    let item = PhotoLibrary.Item(image: whole, name: name, raw: data)
                    PhotoLibrary.shared.autoSave(item, stamp: job.stamp) { result in
                        DispatchQueue.main.async {
                            if result == .saved { job.saved += 1 }
                            if result == .failed { job.saveFailed += 1 }
                            job.work.leave()
                        }
                    }
                }
            }
            self.store.setState(i, complete ? .ready : !retrying ? .waiting : data == nil ? .failed : .incomplete)
            if !retrying {
                let finished = total - list.count + 1
                self.store.statusRight = L.t("download") + "\(finished)"
                self.store.progress = Double(finished) / Double(total)
            }
            self.photoWC?.refresh()
            self.loadNext(list.dropFirst(), damaged: complete ? damaged : damaged + [i],
                          retrying: retrying, job: job)
        }
    }

    /// What the status bar says after loading.
    private func summary(_ job: LoadJob, damaged: [Int]) -> String {
        if !damaged.isEmpty {
            return L.t("incomplete") + damaged.map { store.name(at: $0) }.joined(separator: ", ")
        }
        if job.saveFailed > 0 { return L.t("saveFailed") + "\(job.saveFailed)" }
        if job.saved > 0 { return L.t("newSaved") + "\(job.saved)" }
        return job.autoSave && job.total > 0 ? L.t("nothingNew") : ""
    }

    /// Decode a picture again with the look that is chosen now.
    private func redecode(_ photo: Photo) {
        guard let raw = photo.raw else { return }
        let look = Prefs.look
        decodeQueue.async {
            let img = Imaging.decode(raw, look: look)
            DispatchQueue.main.async {
                // not if another look was chosen meanwhile, or other pictures were loaded
                guard let img = img, Prefs.look == look, let i = self.store.photos.firstIndex(where: { $0 === photo })
                else { return }
                self.store.set(i, raw: raw, image: img)
            }
        }
    }

    @objc func openRawFiles(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        if let t = UTType(filenameExtension: "raw") { p.allowedContentTypes = [t] }
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        loadGeneration += 1
        let gen = loadGeneration
        let urls = p.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        store.loading = false                // a camera download that was running stops here
        store.statusRight = ""
        store.progress = 0
        store.reset(count: urls.count, fromFiles: true)
        let look = Prefs.look
        for (i, u) in urls.enumerated() {
            store.photos[i].name = u.deletingPathExtension().lastPathComponent
            decodeQueue.async {
                guard let data = try? Data(contentsOf: u), let img = Imaging.decode(data, look: look) else {
                    DispatchQueue.main.async { if gen == self.loadGeneration { self.store.setState(i, .failed) } }
                    return
                }
                DispatchQueue.main.async {
                    guard gen == self.loadGeneration else { return }
                    self.store.set(i, raw: data, image: img)
                    self.store.setState(i, .ready)
                    if Prefs.look != look, i < self.store.count { self.redecode(self.store.photos[i]) }
                }
            }
        }
        photoWC?.refresh()
    }

    // MARK: actions (buttons, toolbar and menus)

    @objc func snapshot() {
        if let v = videoWC, v.isVisible {
            v.snapshot()
            return
        }
        guard CameraService.shared.mode == .photo, !store.loading, !store.fromFiles else { NSSound.beep(); return }
        let before = store.count
        let gen = loadGeneration
        store.loading = true                 // no second snapshot until this one is done
        store.statusRight = L.t("snapshot") + "…"
        photoWC?.refresh()
        CameraService.shared.takePicture { [weak self] r in
            guard let self = self, gen == self.loadGeneration else { return }
            guard r == 0 else {
                self.endLoading()
                self.alert(L.t(r == 1 ? "flashFull" : "snapFail"))
                return
            }
            CameraService.shared.photoCount { n in
                guard gen == self.loadGeneration else { return }
                guard n > before else { self.endLoading(); return }
                for k in before..<n { self.store.append(Photo(index: k)) }
                self.loadPictures(Array(before..<n), gen: gen)
                self.photoWC?.reveal(n - 1)
            }
        }
    }

    private func endLoading(_ status: String = "") {
        store.loading = false
        store.statusRight = status
        store.progress = 0
        photoWC?.refresh()
    }

    /// "Save": the selected pictures go straight into Pictures / LARGAN Chameleon.
    func saveSelected() {
        let sel = store.selectedPhotos.compactMap { p in
            p.image.map { PhotoLibrary.Item(image: $0, name: p.name, raw: p.raw) }
        }
        guard !sel.isEmpty else {
            alert(L.t(store.selected.isEmpty ? "selectOne" : store.loading ? "stillLoading" : "noPicture"))
            return
        }
        saveToPicturesFolder(sel, missing: store.selected.count - sel.count)
    }

    /// "Save As": one picture, any name and place.
    func saveImages(_ items: [(CGImage, String)], from window: NSWindow?) {
        guard let it = items.first else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = Imaging.pictureName("Chameleon", stamp: Imaging.timestamp(), number: it.1) + ".jpg"
        p.allowedContentTypes = [.jpeg, .png, .tiff]
        p.allowsOtherFileTypes = true
        p.directoryURL = Imaging.picturesFolder
        guard p.runModal() == .OK, let url = p.url else { return }
        if Imaging.write(it.0, to: url) { transferDone([url], notes: []) }
        else { alert(L.t("saveFailed") + "1") }
    }

    /// Always the same folder, and names that never replace an earlier download:
    /// "Chameleon <date> at <time> - <picture number>.jpg". Pictures that are already there are skipped.
    func saveToPicturesFolder(_ items: [PhotoLibrary.Item], base: String = "Chameleon", missing: Int = 0) {
        guard !items.isEmpty else { alert(L.t("selectOne")); return }
        let r = PhotoLibrary.shared.save(items, base: base)
        var notes: [String] = []
        if !r.already.isEmpty { notes.append(L.t("alreadySaved") + "\(r.already.count)") }
        if r.failed > 0 { notes.append(L.t("saveFailed") + "\(r.failed)") }
        if missing > 0 { notes.append(L.t("notLoaded") + "\(missing)") }
        if r.saved.isEmpty {
            alert(notes.joined(separator: "\n"))
            if !r.already.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(r.already) }
            return
        }
        transferDone(r.saved, notes: notes)
    }

    private func transferDone(_ urls: [URL], notes: [String]) {
        photoWC?.refresh()
        let place = urls[0].deletingLastPathComponent().lastPathComponent
        alert(([L.t("transferDone"), L.t("images") + "\(urls.count)  →  \(place)"] + notes).joined(separator: "\n"))
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func tempFiles(_ items: [(CGImage, String)]) -> [URL] {
        let folder = Imaging.tempFolder
        return items.compactMap { it in
            let url = folder.appendingPathComponent("Chameleon \(it.1).jpg")
            return Imaging.write(it.0, to: url) ? url : nil
        }
    }

    private var selectedItems: [(CGImage, String)] {
        store.selectedPhotos.compactMap { p in p.image.map { ($0, p.name) } }
    }

    func share(from view: NSView) {
        let items = selectedItems
        guard !items.isEmpty else { alert(L.t("selectOne")); return }
        shareImages(items, from: view)
    }

    func shareImages(_ items: [(CGImage, String)], from view: NSView) {
        let urls = tempFiles(items)
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    @objc func emailSelected(_ sender: Any?) {
        let items = selectedItems
        guard !items.isEmpty else { alert(L.t("selectOne")); return }
        let urls = tempFiles(items)
        if let s = NSSharingService(named: .composeEmail) { s.perform(withItems: urls) }
    }

    @objc func shareMenu(_ sender: Any?) {
        if let v = photoWC?.window.contentView { share(from: v) }
    }

    func openBrowser(at index: Int?) {
        guard store.count > 0 else { return }
        let i = index ?? store.selected.min() ?? 0
        if photoBrowser == nil { photoBrowser = BrowserWindowController(app: self, source: .photos) }
        photoBrowser?.show(at: i)
    }

    /// The video window's Image Browser, which opened beside the video after each snapshot.
    func showCaptureBrowser(beside window: NSWindow?) {
        if captureBrowser == nil { captureBrowser = BrowserWindowController(app: self, source: .captures) }
        captureBrowser?.showLatest(beside: window)
    }

    func revealInMainWindow(_ i: Int) { photoWC?.reveal(i) }

    /// The original Language window: a list of the nine languages, OK / Cancel.
    func chooseLanguage() {
        let a = NSAlert()
        a.messageText = L.t("language")
        let all = Lang.allCases
        let rowH: CGFloat = 22
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: rowH * CGFloat(all.count)))
        var radios: [NSButton] = []
        for (i, l) in all.enumerated() {
            let r = NSButton(radioButtonWithTitle: l.menuName, target: nil, action: nil)
            r.frame = NSRect(x: 0, y: box.frame.height - rowH * CGFloat(i + 1), width: 220, height: rowH)
            r.state = l == L.lang ? .on : .off
            r.target = self
            r.action = #selector(radioPicked(_:))
            box.addSubview(r)
            radios.append(r)
        }
        a.accessoryView = box
        a.addButton(withTitle: L.t("ok"))
        a.addButton(withTitle: L.t("cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if let k = radios.firstIndex(where: { $0.state == .on }) { setLanguage(all[k]) }
    }

    @objc private func radioPicked(_ sender: NSButton) {
        sender.superview?.subviews.forEach { v in
            if let b = v as? NSButton, b !== sender { b.state = .off }
        }
        sender.state = .on
    }

    private func setLanguage(_ l: Lang) {
        guard l != L.lang else { return }
        L.lang = l
        buildMenu()
    }

    @objc func languageMenu(_ sender: NSMenuItem) {
        let all = Lang.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        setLanguage(all[sender.tag])
    }

    // MARK: Chameleon Monitor

    @objc func toggleMonitor(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = L.t("monitor")
        if MonitorAgent.isInstalled {
            MonitorAgent.uninstall()
            a.informativeText = L.t("monitorOff")
        } else {
            MonitorAgent.install()
            a.informativeText = L.t("monitorOn")
        }
        a.addButton(withTitle: L.t("ok"))
        _ = a.runModal()
    }

    func exitApp() {
        let a = NSAlert()
        a.messageText = L.t("app")
        a.informativeText = L.t("exitQuery")
        a.addButton(withTitle: L.t("yes"))
        a.addButton(withTitle: L.t("no"))
        if a.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
    }

    func alert(_ s: String) {
        let a = NSAlert()
        a.messageText = L.t("app")
        a.informativeText = s
        a.addButton(withTitle: L.t("ok"))
        _ = a.runModal()
    }

    // creations
    func showCreateMenu(in view: NSView) {
        let m = NSMenu()
        for (title, sel) in [(L.t("card"), #selector(makeCard)), (L.t("invitation"), #selector(makeInvitation)),
                             (L.t("calendar"), #selector(makeCalendar))] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            m.addItem(item)
        }
        m.addItem(.separator())
        let tpl = NSMenuItem(title: L.t("templates") + "…", action: #selector(showTemplates), keyEquivalent: "")
        tpl.target = self
        m.addItem(tpl)
        let p = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        _ = m.popUp(positioning: nil, at: p, in: view)
    }

    private func creationPhoto() -> (CGImage, String)? {
        if let p = store.selectedPhotos.first, let img = p.image { return (img, p.name) }
        if let v = videoWC, v.isVisible, let img = v.lastFrame { return (img, "video") }
        alert(L.t("selectOne"))
        return nil
    }

    // ArcSoft PhotoImpression frames, cards and fantasy pictures

    @objc func showTemplates() {
        guard TemplateLibrary.shared.available else { alert(L.t("noTemplates")); return }
        if gallery == nil { gallery = TemplateGalleryController(app: self) }
        gallery?.show()
    }

    func openTemplate(_ t: ArcTemplate) {
        var list: [(CGImage, String)] = []
        var start = 0
        let firstSel = store.selected.min()
        for p in store.photos {
            guard let img = p.image else { continue }
            if p.index == firstSel { start = list.count }
            list.append((img, p.name))
        }
        list.append(contentsOf: CaptureStore.shared.items)
        if let v = videoWC, v.isVisible, let img = v.lastFrame {
            if firstSel == nil { start = list.count }
            list.append((img, "video"))
        }
        let ed = TemplateEditorController(app: self, template: t, photos: list, start: start)
        ed.onClose = { [weak self, weak ed] in self?.editors.removeAll { $0 === ed } }
        editors.append(ed)
        ed.show()
    }

    // Rotate pictures (the one in the Image Browser, or the selected ones)

    @objc func rotateLeftMenu(_ sender: Any?) { rotatePictures(-1) }
    @objc func rotateRightMenu(_ sender: Any?) { rotatePictures(1) }

    private func rotatePictures(_ d: Int) {
        if let b = captureBrowser, b.isKey { b.rotateCurrent(by: d); return }
        if let b = photoBrowser, b.isKey { b.rotateCurrent(by: d); return }
        let sel = Array(store.selected)
        guard !sel.isEmpty else { NSSound.beep(); return }
        store.rotate(sel, by: d)
        photoWC?.refresh()
    }

    @objc func makeCard() {
        guard let c = creationPhoto() else { return }
        Creations.make(.card, photo: c.0, name: c.1, parent: photoWC?.window)
    }
    @objc func makeInvitation() {
        guard let c = creationPhoto() else { return }
        Creations.make(.invitation, photo: c.0, name: c.1, parent: photoWC?.window)
    }
    @objc func makeCalendar() {
        guard let c = creationPhoto() else { return }
        Creations.make(.calendar, photo: c.0, name: c.1, parent: photoWC?.window)
    }

    // MARK: menu actions

    @objc func saveMenu(_ sender: Any?) {
        saveSelected()
    }
    @objc func saveAsMenu(_ sender: Any?) {
        let sel = selectedItems
        guard sel.count == 1 else { NSSound.beep(); return }
        saveImages(sel, from: photoWC?.window)
    }
    @objc func selectAllMenu(_ sender: Any?) { store.selectAll() }
    @objc func deselectAllMenu(_ sender: Any?) { store.unselectAll() }
    @objc func snapshotMenu(_ sender: Any?) { snapshot() }
    @objc func browserMenu(_ sender: Any?) { openBrowser(at: nil) }
    @objc func recordMenu(_ sender: Any?) { videoWC?.toggleRecording() }
    @objc func rotateMenu(_ sender: Any?) { videoWC?.rotate() }
    @objc func mirrorMenu(_ sender: Any?) { videoWC?.mirror() }
    @objc func videoSourceMenu(_ sender: Any?) { videoWC?.showSourcePanel() }
    @objc func formatMenu(_ sender: NSMenuItem) {
        let f = VideoWindowController.formats[sender.tag]
        videoWC?.setFormat(f)
    }
    @objc func showPhotoWindow(_ sender: Any?) { photoWC?.show() }
    @objc func showVideoWindow(_ sender: Any?) {
        if CameraService.shared.mode == .video { openVideo() } else { NSSound.beep() }
    }
    @objc func reloadMenu(_ sender: Any?) {
        if CameraService.shared.mode == .photo { loadFromCamera() } else { NSSound.beep() }
    }
    @objc func classicLook(_ sender: Any?) { setSkin(.classic) }
    @objc func macLook(_ sender: Any?) { setSkin(.mac) }
    @objc func toggleColorFix(_ sender: Any?) {
        Prefs.colorFix.toggle()
    }
    @objc func lookMenu(_ sender: NSMenuItem) {
        guard let look = Look(rawValue: Int32(sender.tag)), look != Prefs.look else { return }
        Prefs.look = look
        store.photos.forEach { redecode($0) }
    }
    @objc func toggleAutoSave(_ sender: Any?) { Prefs.autoSave.toggle() }
    @objc func openPicturesFolder(_ sender: Any?) { NSWorkspace.shared.open(Imaging.picturesFolder) }
    @objc func exitMenu(_ sender: Any?) { exitApp() }

    private func setSkin(_ s: Skin) {
        guard s != Skin.current else { return }
        Skin.current = s
        photoWC?.rebuild()
        videoWC?.rebuild()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(classicLook(_:)): item.state = Skin.current == .classic ? .on : .off
        case #selector(macLook(_:)): item.state = Skin.current == .mac ? .on : .off
        case #selector(languageMenu(_:)):
            let all = Lang.allCases
            item.state = (item.tag >= 0 && item.tag < all.count && all[item.tag] == L.lang) ? .on : .off
        case #selector(toggleMonitor(_:)): item.state = MonitorAgent.isInstalled ? .on : .off
        case #selector(toggleAutoSave(_:)): item.state = Prefs.autoSave ? .on : .off
        case #selector(lookMenu(_:)): item.state = Int32(item.tag) == Prefs.look.rawValue ? .on : .off
        case #selector(toggleColorFix(_:)): item.state = Prefs.colorFix ? .on : .off
        case #selector(recordMenu(_:)):
            item.title = videoWC?.isRecording == true ? L.t("stop") : L.t("record")
            return videoWC?.isVisible == true
        case #selector(rotateMenu(_:)), #selector(mirrorMenu(_:)), #selector(videoSourceMenu(_:)):
            return videoWC?.isVisible == true
        case #selector(formatMenu(_:)):
            if let v = videoWC {
                let f = VideoWindowController.formats[item.tag]
                item.state = (f.0 == v.format.0 && f.1 == v.format.1) ? .on : .off
            }
            return videoWC?.isVisible == true
        case #selector(showVideoWindow(_:)): return CameraService.shared.mode == .video
        case #selector(rotateLeftMenu(_:)), #selector(rotateRightMenu(_:)):
            return !store.selected.isEmpty || (photoBrowser?.isKey ?? false) || (captureBrowser?.isKey ?? false)
        case #selector(reloadMenu(_:)): return CameraService.shared.mode == .photo
        case #selector(saveAsMenu(_:)): return store.selected.count == 1
        case #selector(saveMenu(_:)), #selector(emailSelected(_:)), #selector(shareMenu(_:)):
            return !store.selected.isEmpty
        default: break
        }
        return true
    }

    // MARK: menu bar

    func buildMenu() {
        let main = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = [.command], tag: Int = 0) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = sel == nil ? nil : self
            i.tag = tag
            menu.addItem(i)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }

        let appMenu = submenu("LARGAN Chameleon")
        let about = NSMenuItem(title: "About LARGAN Chameleon",
                               action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        add(appMenu, "Open Pictures Folder", #selector(openPicturesFolder(_:)))
        add(appMenu, L.t("monitorAtLogin"), #selector(toggleMonitor(_:)))
        appMenu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide LARGAN Chameleon", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hide)
        appMenu.addItem(NSMenuItem(title: "Quit LARGAN Chameleon", action: #selector(NSApplication.terminate(_:)),
                                   keyEquivalent: "q"))

        let file = submenu("File")
        add(file, L.t("openRaw"), #selector(openRawFiles(_:)), "o")
        add(file, L.t("save"), #selector(saveMenu(_:)), "s")
        add(file, L.t("saveAs") + "…", #selector(saveAsMenu(_:)), "s", [.command, .shift])
        add(file, L.t("email") + "…", #selector(emailSelected(_:)), "e", [.command, .shift])
        add(file, L.t("share") + "…", #selector(shareMenu(_:)))
        file.addItem(.separator())
        let close = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(close)

        let edit = submenu("Edit")
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(.separator())
        add(edit, L.t("selectAll"), #selector(selectAllMenu(_:)), "a")
        add(edit, L.t("unselectAll"), #selector(deselectAllMenu(_:)), "a", [.command, .shift])
        edit.addItem(.separator())
        let left = String(Character(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!))
        let right = String(Character(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!))
        add(edit, L.t("rotateLeft"), #selector(rotateLeftMenu(_:)), left, [.command, .option])
        add(edit, L.t("rotateRight"), #selector(rotateRightMenu(_:)), right, [.command, .option])

        let camera = submenu("Camera")
        add(camera, L.t("snapshot"), #selector(snapshotMenu(_:)), "t")
        add(camera, "Reload Photos", #selector(reloadMenu(_:)), "r", [.command, .shift])
        add(camera, L.t("autoSave"), #selector(toggleAutoSave(_:)))
        add(camera, L.t("browser"), #selector(browserMenu(_:)), "b")
        camera.addItem(.separator())
        add(camera, L.t("record"), #selector(recordMenu(_:)), "r")
        let fm = NSMenuItem(title: L.t("videoFormat"), action: nil, keyEquivalent: "")
        let fsub = NSMenu()
        for (i, f) in VideoWindowController.formats.enumerated() {
            add(fsub, "\(f.0) x \(f.1)" + (f.0 == 800 ? "  (experimental)" : ""), #selector(formatMenu(_:)), "", [], tag: i)
        }
        fm.submenu = fsub
        camera.addItem(fm)
        add(camera, L.t("videoSource") + "…", #selector(videoSourceMenu(_:)))
        add(camera, L.t("rotate"), #selector(rotateMenu(_:)), "]")
        add(camera, L.t("mirror"), #selector(mirrorMenu(_:)), "[")

        let create = submenu(L.t("create"))
        add(create, L.t("card"), #selector(makeCard))
        add(create, L.t("invitation"), #selector(makeInvitation))
        add(create, L.t("calendar"), #selector(makeCalendar))
        create.addItem(.separator())
        add(create, L.t("templates") + "…", #selector(showTemplates), "k", [.command, .shift])

        let view = submenu("View")
        add(view, L.t("classicLook"), #selector(classicLook(_:)), "1")
        add(view, L.t("macLook"), #selector(macLook(_:)), "2")
        view.addItem(.separator())
        let looks = NSMenuItem(title: L.t("photoLook"), action: nil, keyEquivalent: "")
        let looksSub = NSMenu()
        for l in Look.allCases {
            if l == .untouched { looksSub.addItem(.separator()) }
            add(looksSub, l.title, #selector(lookMenu(_:)), "", [], tag: Int(l.rawValue))
        }
        looks.submenu = looksSub
        view.addItem(looks)
        add(view, L.t("colorFix"), #selector(toggleColorFix(_:)))
        let lm = NSMenuItem(title: L.lang == .english ? "Language" : L.t("language") + " / Language",
                            action: nil, keyEquivalent: "")
        let lsub = NSMenu()
        for (i, l) in Lang.allCases.enumerated() {
            add(lsub, l.menuName, #selector(languageMenu(_:)), "", [], tag: i)
        }
        lm.submenu = lsub
        view.addItem(lm)

        let window = submenu("Window")
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        window.addItem(.separator())
        add(window, L.t("photoTitle"), #selector(showPhotoWindow(_:)), "0")
        add(window, L.t("videoTitle"), #selector(showVideoWindow(_:)), "9")
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }
}
