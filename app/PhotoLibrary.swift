import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// The Pictures / LARGAN Chameleon folder: saves pictures there and never saves the same one twice.
///
/// Two fingerprints (SHA-256) are written into each JPEG's Exif comment:
///   raw  the picture data exactly as the camera sent it. Automatic saving goes by this one.
///   pix  the finished picture, pixel by pixel. Save goes by this one, so a rotated copy still counts as new.
/// Raw fingerprints are also kept in a list, so a picture that was deleted or moved out of the folder
/// does not come back by itself the next time the camera is plugged in.
///
/// Every camera picture saved here also gets an untouched copy in the folder's "Untouched" subfolder,
/// whatever look is chosen: a PNG without any correction, and the camera's own data (.raw).
final class PhotoLibrary {
    static let shared = PhotoLibrary()

    struct Item {
        let image: CGImage
        let name: String
        var raw: Data? = nil
    }

    enum AutoResult { case saved, duplicate, failed }

    private let queue = DispatchQueue(label: "chameleon.library", qos: .userInitiated)
    private var savedRaw: Set<String>?       // loaded when first needed
    private var savedUntouched: Set<String>?

    private static let listURL = supportFile("saved-pictures.txt")
    private static let untouchedListURL = supportFile("saved-untouched.txt")

    private static func supportFile(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("LARGAN Chameleon", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    // MARK: fingerprints

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Only the picture itself counts: the camera pads each one with bytes that differ between downloads.
    /// nil if part of the picture is missing.
    static func rawFingerprint(_ data: Data) -> String? {
        var offset = 0
        var length = 0
        let r: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return cc_picture_range(p, raw.count, &offset, &length)
        }
        guard r == 0 else { return nil }
        return hex(SHA256.hash(data: data.dropFirst(offset).prefix(length)))
    }

    private static func pixelFingerprint(_ image: CGImage) -> String? {
        guard let pixels = image.dataProvider?.data else { return nil }
        var h = SHA256()
        h.update(data: Data("\(image.width)x\(image.height) ".utf8))
        h.update(data: pixels as Data)
        return hex(h.finalize())
    }

    private static func tag(raw: String?, pix: String?) -> String {
        "LARGAN Chameleon raw=\(raw ?? "-") pix=\(pix ?? "-")"
    }

    /// Fingerprints of the pictures that are in the folder now.
    private func scanFolder() -> (raw: Set<String>, pix: [String: URL]) {
        var raws = Set<String>()
        var pixels: [String: URL] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: Imaging.picturesFolder,
                                                                 includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension.lowercased() == "jpg" {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
                  let comment = exif[kCGImagePropertyExifUserComment] as? String,
                  comment.hasPrefix("LARGAN Chameleon ") else { continue }
            for part in comment.split(separator: " ") {
                if part.hasPrefix("raw=") { raws.insert(String(part.dropFirst(4))) }
                if part.hasPrefix("pix=") { pixels[String(part.dropFirst(4))] = url }
            }
        }
        raws.remove("-")
        pixels["-"] = nil
        return (raws, pixels)
    }

    // MARK: the list of saved pictures (library queue only)

    private func knownRaw() -> Set<String> {
        if let s = savedRaw { return s }
        let text = (try? String(contentsOf: Self.listURL, encoding: .utf8)) ?? ""
        let s = Set(text.split(separator: "\n").map(String.init)).union(scanFolder().raw)
        savedRaw = s
        return s
    }

    private func remember(_ raw: String) {
        if knownRaw().contains(raw) { return }
        savedRaw?.insert(raw)
        Self.append(raw, to: Self.listURL)
    }

    private static func append(_ fingerprint: String, to list: URL) {
        let line = Data((fingerprint + "\n").utf8)
        if let f = try? FileHandle(forWritingTo: list) {
            _ = try? f.seekToEnd()
            try? f.write(contentsOf: line)
            try? f.close()
        } else {
            try? line.write(to: list)
        }
    }

    // MARK: untouched copies (library queue only)

    /// A picture whose end is missing has no raw fingerprint; it goes by all of its data.
    private static func untouchedKey(_ data: Data) -> String {
        rawFingerprint(data) ?? hex(SHA256.hash(data: data))
    }

    /// Fingerprints of the untouched copies that are in the folder now.
    private func scanUntouched() -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(at: Imaging.untouchedFolder,
                                                                 includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension.lowercased() == "raw" }
            .compactMap { try? Data(contentsOf: $0) }.map { Self.untouchedKey($0) })
    }

    /// Writes the untouched copy, unless its fingerprint is in `present`. false = could not be written.
    private func keepUntouched(_ data: Data, name: String, present: inout Set<String>) -> Bool {
        let key = Self.untouchedKey(data)
        if present.contains(key) { return true }
        guard let image = Imaging.decode(data, look: .untouched) else { return false }
        let folder = Imaging.untouchedFolder
        // one free name for both files
        var base = name + " untouched"
        var n = 2
        while ["png", "raw"].contains(where: {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(base).\($0)").path)
        }) {
            base = "\(name) untouched \(n)"
            n += 1
        }
        let png = folder.appendingPathComponent(base + ".png")
        guard Imaging.write(image, to: png) else { return false }
        do {
            // written last: the .raw file is what marks the copy as complete
            try data.write(to: folder.appendingPathComponent(base + ".raw"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: png)      // the one just made; it is made again next time
            return false
        }
        present.insert(key)
        if savedUntouched?.insert(key).inserted ?? true { Self.append(key, to: Self.untouchedListURL) }
        return true
    }

    private func knownUntouched() -> Set<String> {
        if let s = savedUntouched { return s }
        let text = (try? String(contentsOf: Self.untouchedListURL, encoding: .utf8)) ?? ""
        let s = Set(text.split(separator: "\n").map(String.init)).union(scanUntouched())
        savedUntouched = s
        return s
    }

    // MARK: saving

    /// Saves a complete picture that has just come from the camera, unless it was saved before.
    /// `done` is called on the library queue.
    func autoSave(_ item: Item, stamp: String, done: @escaping (AutoResult) -> Void) {
        queue.async {
            guard let data = item.raw, let raw = Self.rawFingerprint(data) else { done(.failed); return }
            let name = Imaging.pictureName("Chameleon", stamp: stamp, number: item.name)
            // also for pictures that were saved before the app kept untouched copies
            var present = self.knownUntouched()
            let kept = self.keepUntouched(data, name: name, present: &present)
            if self.knownRaw().contains(raw) { done(kept ? .duplicate : .failed); return }
            let url = Imaging.uniqueURL(in: Imaging.picturesFolder, base: name, ext: "jpg")
            guard Imaging.write(item.image, to: url,
                                comment: Self.tag(raw: raw, pix: Self.pixelFingerprint(item.image)))
            else { done(.failed); return }
            self.remember(raw)
            done(kept ? .saved : .failed)
        }
    }

    /// Save / Save All: writes the pictures that are not in the folder yet.
    func save(_ items: [Item], base: String) -> (saved: [URL], already: [URL], failed: Int) {
        queue.sync {
            let stamp = Imaging.timestamp()
            var present = scanFolder().pix
            var untouched = scanUntouched()
            var saved: [URL] = []
            var already: [URL] = []
            var failed = 0
            for item in items {
                let name = Imaging.pictureName(base, stamp: stamp, number: item.name)
                if let data = item.raw, !keepUntouched(data, name: name, present: &untouched) { failed += 1 }
                let pix = Self.pixelFingerprint(item.image)
                if let p = pix, let url = present[p] { already.append(url); continue }
                let raw = item.raw.flatMap { Self.rawFingerprint($0) }
                let url = Imaging.uniqueURL(in: Imaging.picturesFolder, base: name, ext: "jpg")
                guard Imaging.write(item.image, to: url, comment: Self.tag(raw: raw, pix: pix)) else {
                    failed += 1
                    continue
                }
                saved.append(url)
                if let p = pix { present[p] = url }
                if let r = raw { remember(r) }
            }
            return (saved, already, failed)
        }
    }

    /// Fingerprint for a picture saved some other way (video snapshots), so Save All recognizes it.
    static func comment(for image: CGImage) -> String { tag(raw: nil, pix: pixelFingerprint(image)) }

    /// Wait for saves that are still being written (on quit).
    func finish() { queue.sync {} }
}
