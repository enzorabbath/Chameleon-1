import AVFoundation
import CoreVideo
import QuartzCore

/// Writes live video frames to an H.264 .mp4 file (plays in QuickTime, Photos, iMovie).
final class Recorder {
    let url: URL
    let width: Int, height: Int
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let queue = DispatchQueue(label: "chameleon.recorder")
    private var start: CFTimeInterval?
    private var last: CMTime = .invalid
    private var finished = false
    private(set) var frames = 0

    init?(url: URL, width: Int, height: Int) {
        self.url = url
        self.width = width
        self.height = height
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 6],
        ]
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        inp.expectsMediaDataInRealTime = true
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: attrs)
        guard w.canAdd(inp) else { return nil }
        w.add(inp)
        guard w.startWriting() else { return nil }
        w.startSession(atSourceTime: .zero)
        writer = w
        input = inp
        adaptor = ad
    }

    func append(_ image: CGImage) {
        queue.async {
            guard !self.finished, self.input.isReadyForMoreMediaData,
                  let pool = self.adaptor.pixelBufferPool else { return }
            let now = CACurrentMediaTime()
            if self.start == nil { self.start = now }
            let t = CMTime(seconds: now - (self.start ?? now), preferredTimescale: 600)
            if self.last.isValid && CMTimeCompare(t, self.last) <= 0 { return }
            var pbOut: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut) == kCVReturnSuccess,
                  let pb = pbOut else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: self.width, height: self.height,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                   space: Imaging.sRGB,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: self.width, height: self.height))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            if self.adaptor.append(pb, withPresentationTime: t) {
                self.last = t
                self.frames += 1
            }
        }
    }

    func finish(_ done: @escaping (URL?) -> Void) {
        queue.async {
            self.finished = true
            self.input.markAsFinished()
            if self.last.isValid { self.writer.endSession(atSourceTime: self.last) }
            self.writer.finishWriting {
                let ok = self.writer.status == .completed && self.frames > 0
                DispatchQueue.main.async { done(ok ? self.url : nil) }
            }
        }
    }
}
