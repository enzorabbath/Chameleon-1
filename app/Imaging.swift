import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// How photos are developed (View > Photo Look). Raw values = CC_LOOK_... in chameleon_core.h.
enum Look: Int32, CaseIterable {
    case natural = 1, vivid = 2, film = 3, blackWhite = 4, untouched = 0

    var title: String {
        switch self {
        case .natural: return L.t("lookNatural")
        case .vivid: return L.t("lookVivid")
        case .film: return L.t("lookFilm")
        case .blackWhite: return L.t("lookBW")
        case .untouched: return L.t("lookUntouched")
        }
    }
}

/// Picture decoding and file helpers (decoding itself is done by chameleon_core.c).
enum Imaging {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Size stored in the picture header, or nil if the data is not a picture.
    static func size(of data: Data) -> (Int, Int)? {
        var w: Int32 = 0
        var h: Int32 = 0
        let r: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return cc_frame_size(p, raw.count, &w, &h)
        }
        return r == 0 ? (Int(w), Int(h)) : nil
    }

    /// Decode a video frame to an RGBA byte buffer.
    static func decodeRGBA(_ data: Data, colorFix: Float) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let sz = size(of: data) else { return nil }
        let w = sz.0, h = sz.1
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let r: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return pixels.withUnsafeMutableBufferPointer { out -> Int32 in
                cc_decode(p, raw.count, out.baseAddress, Int32(w), Int32(h), colorFix)
            }
        }
        return r == 0 ? (pixels, w, h) : nil
    }

    /// Decode a photo; if part of it is missing, show the part that arrived.
    static func decode(_ data: Data, look: Look) -> CGImage? {
        guard let sz = size(of: data) else { return nil }
        let w = sz.0, h = sz.1
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let r: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return pixels.withUnsafeMutableBufferPointer { out -> Int32 in
                cc_decode_look(p, raw.count, out.baseAddress, Int32(w), Int32(h), look.rawValue)
            }
        }
        return r == 0 ? cgImage(rgba: pixels, width: w, height: h) : nil
    }

    static func cgImage(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        let cfdata = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: cfdata) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// Smaller copy for thumbnails; keeps the picture's shape (upright pictures get transparent sides).
    static func thumbnail(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let s = min(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
        let w = CGFloat(image.width) * s, h = CGFloat(image.height) * s
        ctx.draw(image, in: CGRect(x: (CGFloat(width) - w) / 2, y: (CGFloat(height) - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }

    /// The picture turned by quarter turns (1 = 90 degrees clockwise).
    static func rotated(_ image: CGImage, turns: Int) -> CGImage? {
        let t = ((turns % 4) + 4) % 4
        if t == 0 { return image }
        let w = image.width, h = image.height
        let ow = t % 2 == 1 ? h : w, oh = t % 2 == 1 ? w : h
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: -CGFloat(t) * .pi / 2)          // negative = clockwise on screen
        ctx.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }

    static func nsImage(_ cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Write JPEG / PNG / TIFF depending on the file extension. `comment` goes into the Exif user comment.
    @discardableResult
    static func write(_ image: CGImage, to url: URL, comment: String? = nil) -> Bool {
        let ext = url.pathExtension.lowercased()
        let type: UTType = ext == "png" ? .png : (ext == "tif" || ext == "tiff") ? .tiff : .jpeg
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { return false }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let c = comment {
            props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: c] as [CFString: Any]
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    /// A file name in `folder` that does not exist yet ("name.jpg", "name 2.jpg", ...).
    static func uniqueURL(in folder: URL, base: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    static var picturesFolder: URL {
        let base = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        let url = base.appendingPathComponent("LARGAN Chameleon", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Untouched copies of the camera's pictures, apart from the finished ones.
    static var untouchedFolder: URL {
        let url = picturesFolder.appendingPathComponent("Untouched", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// File name for a picture: "Chameleon 2026-12-22 at 14.05.09 - 001". The camera does not store when
    /// a photo was taken, so this is the time of saving; it keeps separate downloads apart.
    static func pictureName(_ base: String, stamp: String, number: String) -> String {
        "\(base) \(stamp) - \(number)".replacingOccurrences(of: "/", with: "-")
    }

    static var tempFolder: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LARGAN Chameleon", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")     // same digits and calendar on every Mac
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: Date())
    }
}
