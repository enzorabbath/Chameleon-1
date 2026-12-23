import AppKit

/// "Chameleon Monitor" (CMonitor.exe): lives in the menu bar, notices when the camera is plugged
/// in and offers to open the app. Runs as a second copy of the app started with --monitor.
final class MonitorController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var lastPid: Int32 = -1
    private var pendingCheck: DispatchWorkItem?
    private var settingsWindow: NSWindow?
    private let usbQueue = DispatchQueue(label: "chameleon.monitor")

    static var prompt: Bool {
        get { UserDefaults.standard.object(forKey: "monitorPrompt") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "monitorPrompt") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let icon = NSApp.applicationIconImage.copy() as? NSImage {
            icon.size = NSSize(width: 18, height: 18)
            statusItem.button?.image = icon
        }
        statusItem.button?.toolTip = LangTables.monitorHint
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.poll() }
        poll()
    }

    /// The monitor shares the app's bundle, so double-clicking the app in Finder while the monitor
    /// is running reaches this process: open the real app window instead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MonitorController.launchMainApp()
        return false
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem(title: LangTables.monitorHint, action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        let open = NSMenuItem(title: L.t("openApp"), action: #selector(openApp), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let pr = NSMenuItem(title: L.t("promptBefore"), action: #selector(togglePrompt), keyEquivalent: "")
        pr.target = self
        pr.state = Self.prompt ? .on : .off
        menu.addItem(pr)
        let win = NSMenuItem(title: "CMonitor…", action: #selector(showSettings), keyEquivalent: "")
        win.target = self
        menu.addItem(win)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: L.t("quitMonitor"), action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func togglePrompt() { Self.prompt.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openApp() { MonitorController.launchMainApp() }

    // MARK: watching the camera

    private func poll() {
        usbQueue.async {
            let pid = cc_find()
            DispatchQueue.main.async { self.changed(pid) }
        }
    }

    private func changed(_ pid: Int32) {
        guard pid != lastPid else { return }
        let first = lastPid == -1
        lastPid = pid
        pendingCheck?.cancel()
        if pid == 0 || first { return }      // nothing on first look: only react to a plug-in
        // original delays: DSCDELAYTIME 1500 ms, VIDEODELAYTIME 4000 ms
        let delay: Double = pid == Int32(CC_PID_VIDEO) ? 4.0 : 1.5
        let work = DispatchWorkItem { [weak self] in self?.offerLaunch(pid) }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func offerLaunch(_ pid: Int32) {
        guard lastPid == pid, !Self.mainAppRunning() else { return }
        if Self.prompt {
            let a = NSAlert()
            a.messageText = LangTables.monitorTitle
            a.informativeText = pid == Int32(CC_PID_VIDEO) ? LangTables.monitorVideoMsg : LangTables.monitorPhotoMsg
            a.alertStyle = .informational
            a.addButton(withTitle: L.t("yes"))
            a.addButton(withTitle: L.t("no"))
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        Self.launchMainApp()
    }

    static func mainAppRunning() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let id = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains {
            $0.processIdentifier != me && $0.activationPolicy == .regular
        }
    }

    static func launchMainApp() {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.activationPolicy == .regular }) {
            running.activate(options: [])
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg, completionHandler: nil)
    }

    // MARK: the original CMonitor window (Parameter: Prompt before Execute, Hide)

    @objc private func showSettings() {
        if settingsWindow == nil {
            let W: CGFloat = 238 + 8, H: CGFloat = 23 + 65 + 4
            let w = ClassicWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            w.hasShadow = true
            w.isReleasedWhenClosed = false
            let root = MonitorPanel(frame: NSRect(x: 0, y: 0, width: W, height: H))
            root.bevelWidth = 2
            w.contentView = root
            let cap = Win2kCaption(title: "CMonitor")
            cap.icon = NSApp.applicationIconImage
            cap.frame = NSRect(x: 3, y: 3, width: W - 6, height: 18)
            cap.onClose = { [weak w] in w?.orderOut(nil) }
            root.addSubview(cap)
            let cb = NSButton(checkboxWithTitle: L.t("promptBefore"), target: self, action: #selector(checkChanged(_:)))
            cb.font = Win2k.font(11)
            cb.state = Self.prompt ? .on : .off
            cb.frame = NSRect(x: 4 + 16, y: 23 + 22, width: 140, height: 18)
            root.addSubview(cb)
            let hide = Win2kButton(L.t("hide")) { [weak w] in w?.orderOut(nil) }
            hide.frame = NSRect(x: 4 + 179, y: 23 + 20, width: 52, height: 25)
            root.addSubview(hide)
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func checkChanged(_ sender: NSButton) { Self.prompt = sender.state == .on }
}

/// Classic panel with the " Parameter " group box of CMonitor.exe.
private final class MonitorPanel: Win2kPanel {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Win2k.groupBox(NSRect(x: 4 + 6, y: 23 + 3, width: 166, height: 57), title: L.t("parameter"))
    }
}

/// Installs / removes the LaunchAgent that starts the monitor at login.
enum MonitorAgent {
    static let label = "local.largan-chameleon.monitor"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func install() {
        guard let exe = Bundle.main.executablePath else { return }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe, "--monitor"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: plistURL)
        }
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
    }

    static func uninstall() {
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    private static func launchctl(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}
