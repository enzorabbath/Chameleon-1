import Foundation

/// Talks to the camera on one background queue and tells the UI what happens.
/// All callbacks arrive on the main thread.
final class CameraService {
    static let shared = CameraService()

    enum Mode { case none, photo, video }

    private let queue = DispatchQueue(label: "chameleon.usb", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var dev: OpaquePointer?
    private var pid: Int32 = 0
    private var paused = false

    private(set) var mode: Mode = .none
    private var announced: Mode = .none      // last mode told to the UI (USB queue only)
    var onModeChange: ((Mode) -> Void)?

    // MARK: monitoring

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(1200))
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    private func poll() {
        if paused { return }
        var found = cc_find()
        // unplugged and quickly plugged back in: the old connection is dead, so start again
        if let d = dev, cc_gone(d) != 0 { found = 0 }
        if found == pid { return }
        if let d = dev {
            cc_close(d)
            dev = nil
        }
        pid = found
        if found != 0 {
            dev = cc_open(found)
            if dev == nil {
                log("open failed: \(String(cString: cc_last_error()))")
                pid = 0          // try again next time
            }
        }
        let m: Mode = pid == Int32(CC_PID_PHOTO) ? .photo : pid == Int32(CC_PID_VIDEO) ? .video : .none
        if m == announced { return }
        announced = m
        log("camera mode -> \(m)")
        DispatchQueue.main.async {
            self.mode = m
            self.onModeChange?(m)
        }
    }

    /// ~/Library/Logs/LARGAN Chameleon: camera.log, and the raw data of pictures that arrived damaged.
    static let logFolder: URL = {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        let url = lib.appendingPathComponent("Logs/LARGAN Chameleon", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    /// Started afresh each time the app opens.
    private let logFile: FileHandle? = {
        let url = CameraService.logFolder.appendingPathComponent("camera.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()
    private var lastLog = ""

    /// Only call on the USB queue.
    private func log(_ s: String) {
        if s == lastLog { return }           // e.g. "open failed" on every poll
        lastLog = s
        let line = Data(("[camera] " + s + "\n").utf8)
        FileHandle.standardError.write(line)
        logFile?.write(line)
    }

    // MARK: photo mode

    func photoCount(_ done: @escaping (Int) -> Void) {
        queue.async {
            let n = self.dev.map { Int(cc_photo_count($0)) } ?? -1
            DispatchQueue.main.async { done(n) }
        }
    }

    /// Downloads one picture (raw camera data). `complete` is false if part of it is missing,
    /// even after the retries in cc_photo_download.
    func download(_ index: Int, _ done: @escaping (_ data: Data?, _ complete: Bool) -> Void) {
        queue.async {
            guard let d = self.dev, self.pid == Int32(CC_PID_PHOTO) else {
                DispatchQueue.main.async { done(nil, false) }
                return
            }
            var ptr: UnsafeMutablePointer<UInt8>? = nil
            var len: Int = 0
            let t0 = Date()
            let r = cc_photo_download(d, Int32(index), &ptr, &len)
            var data: Data? = nil
            if let p = ptr {
                data = Data(bytes: p, count: len)
                free(p)
            }
            if r == 0 {
                self.log(String(format: "picture %ld: %ld bytes in %.2fs", index + 1, len, Date().timeIntervalSince(t0)))
            } else {
                self.log("picture \(index + 1) damaged (\(r)): \(String(cString: cc_last_error()))")
                let name = String(format: "picture-%03ld-damaged.raw", index + 1)
                try? data?.write(to: Self.logFolder.appendingPathComponent(name))
            }
            DispatchQueue.main.async { done(data, r == 0) }
        }
    }

    /// Remote shutter. Result: 0 ok, 1 memory full, -1 failed.
    func takePicture(_ done: @escaping (Int) -> Void) {
        queue.async {
            let r = self.dev.map { Int(cc_take_picture($0)) } ?? -1
            DispatchQueue.main.async { done(r) }
        }
    }

    // MARK: video mode

    private var frameHandler: ((Data) -> Void)?

    /// Starts the live stream; `onFrame` is called on a background thread with compressed frames.
    func startVideo(width: Int, height: Int, onFrame: @escaping (Data) -> Void, done: @escaping (Bool) -> Void) {
        queue.async {
            guard let d = self.dev, self.pid == Int32(CC_PID_VIDEO) else {
                DispatchQueue.main.async { done(false) }
                return
            }
            self.paused = true
            self.frameHandler = onFrame
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            let cb: cc_frame_cb = { frame, len, context in
                guard let frame = frame, let context = context else { return }
                let me = Unmanaged<CameraService>.fromOpaque(context).takeUnretainedValue()
                me.frameHandler?(Data(bytes: frame, count: len))
            }
            let r = cc_video_start(d, Int32(width), Int32(height), cb, ctx)
            if r != 0 { self.log("video start failed: \(String(cString: cc_last_error()))") }
            self.paused = false
            DispatchQueue.main.async { done(r == 0) }
        }
    }

    func stopVideo(_ done: (() -> Void)? = nil) {
        queue.async {
            if let d = self.dev, self.pid == Int32(CC_PID_VIDEO) { cc_video_stop(d) }
            self.frameHandler = nil
            DispatchQueue.main.async { done?() }
        }
    }

    /// Close everything (on quit).
    func shutdown() {
        cc_cancel()
        queue.sync {
            timer?.cancel()
            if let d = dev {
                cc_close(d)
                dev = nil
            }
        }
    }
}
