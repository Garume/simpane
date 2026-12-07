import Accelerate
import AVFoundation
import CoreVideo
import EmuBridge
import Foundation

/// Records an emulator's screen into an H.264 QuickTime movie, from frames streamed at the display's
/// full size. Unlike `adb shell screenrecord` it has no time limit and stops at once.
final class EmulatorRecording: ScreenRecording, @unchecked Sendable {
    let started = Date()
    let movie: URL
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var call: GRPCChannel.Call?
    // Guarded by `lock`.
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size = (width: 0, height: 0)
    private var firstStamp: UInt64?
    private var last: (buffer: CVPixelBuffer, stamp: UInt64)?
    private var finished = false
    private var failure: String?

    init(link: EmulatorLink) throws {
        movie = FileManager.default.temporaryDirectory.appendingPathComponent("simpane-\(UUID().uuidString).mov")
        let client = try link.connect()
        call = try client.streamScreen(mmap: nil, onFrame: { [weak self] frame in self?.append(frame) }, onEnd: { _ in })
    }

    private func append(_ frame: EmulatorClient.Frame) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, frame.width > 0, frame.height > 0, frame.pixels.count >= frame.width * frame.height * 4 else { return }
        if writer == nil { startWriter(width: frame.width, height: frame.height) }
        // The movie keeps the shape it started with; a turned screen is scaled into it.
        guard let adaptor, let input, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        frame.pixels.withUnsafeBytes { raw in
            var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress!), height: vImagePixelCount(frame.height), width: vImagePixelCount(frame.width), rowBytes: frame.width * 4)
            var target = vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer), height: vImagePixelCount(size.height), width: vImagePixelCount(size.width), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
            if frame.width == size.width && frame.height == size.height {
                // RGBA to BGRA.
                vImagePermuteChannels_ARGB8888(&source, &target, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags))
            } else {
                vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags))
                vImagePermuteChannels_ARGB8888(&target, &target, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags))
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        // The emulator stamps each frame with when it was drawn: use that, so the movie keeps the device's timing.
        let stamp = frame.timestampUs > 0 ? frame.timestampUs : UInt64(Date().timeIntervalSince1970 * 1e6)
        if firstStamp == nil { firstStamp = stamp }
        guard stamp >= (last?.stamp ?? 0), input.isReadyForMoreMediaData else { return }
        let time = CMTime(value: CMTimeValue(stamp - firstStamp!), timescale: 1_000_000)
        if adaptor.append(buffer, withPresentationTime: time) { last = (buffer, stamp) }
    }

    /// Caller holds `lock`.
    private func startWriter(width: Int, height: Int) {
        // H.264 wants even sizes.
        size = (width & ~1, height & ~1)
        do {
            let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
            let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
                                           AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: size.width * size.height * 6, AVVideoExpectedSourceFrameRateKey: 60]]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
            writer.add(input)
            guard writer.startWriting() else { failure = writer.error?.localizedDescription ?? "cannot write the movie"; return }
            writer.startSession(atSourceTime: .zero)
            self.writer = writer; self.input = input; self.adaptor = adaptor
        } catch { failure = error.localizedDescription }
    }

    @discardableResult
    func stop(timeout: Double) -> Bool {
        call?.cancel(); call = nil
        lock.lock()
        guard !finished else { lock.unlock(); return FileManager.default.fileExists(atPath: movie.path) }
        finished = true
        guard let writer, let input, let adaptor, let firstStamp else { lock.unlock(); return false }
        // A still screen sends no frames: hold the last one until now, so the movie lasts as long as the recording did.
        let end = max(last?.stamp ?? firstStamp, firstStamp + UInt64(Date().timeIntervalSince(started) * 1e6))
        if let last, end > last.stamp, input.isReadyForMoreMediaData {
            adaptor.append(last.buffer, withPresentationTime: CMTime(value: CMTimeValue(end - firstStamp), timescale: 1_000_000))
        }
        input.markAsFinished()
        lock.unlock()
        writer.finishWriting { [done] in done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success else { writer.cancelWriting(); return false }
        return writer.status == .completed
    }
}
