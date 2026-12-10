import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `simpane record`, and the conversions it makes of a recording.
enum RecordCommand {
    /// `simpane record`: records for `duration` seconds (or until Ctrl+C) into `output` (.mp4, .mov or .gif).
    static func run(device: Device, duration: Double?, output: URL) throws {
        let ext = output.pathExtension.lowercased()
        guard ["mp4", "mov", "gif"].contains(ext) else { throw Failure("--output must end in .mp4, .mov or .gif") }
        // Both recorders write a QuickTime movie; .mp4 and .gif are made from it afterwards.
        let recording = try device.startRecording()
        let movie = recording.movie
        let interrupted = Locked(false)
        signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { interrupted.set(true) }
        source.resume()
        FileHandle.standardError.write(Data("Recording\(duration.map { " for \(Int($0)) s" } ?? "")… Ctrl+C stops and saves.\n".utf8))
        let end = duration.map { Date().addingTimeInterval($0) }
        while !interrupted.get(), end.map({ Date() < $0 }) ?? true { Thread.sleep(forTimeInterval: 0.05) }
        guard recording.stop() else { throw Failure("the recording did not finish") }
        defer { try? FileManager.default.removeItem(at: movie) }
        switch ext {
        case "gif": try GIF.convert(movie: movie, to: output)
        case "mp4": try rewrap(movie: movie, asMP4: output)
        default:
            try? FileManager.default.removeItem(at: output)
            try FileManager.default.moveItem(at: movie, to: output)
        }
        print(output.path)
    }
}

/// Puts the recording's video, untouched, into an MPEG-4 file.
private func rewrap(movie: URL, asMP4 output: URL) throws {
    try? FileManager.default.removeItem(at: output)
    guard let export = AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPresetPassthrough) else { throw Failure("Cannot convert the recording to .mp4") }
    let semaphore = DispatchSemaphore(value: 0)
    var failure: Error?
    Task {
        do { try await export.export(to: output, as: .mp4) } catch { failure = error }
        semaphore.signal()
    }
    semaphore.wait()
    if let failure { throw Failure("Cannot convert the recording to .mp4: \(failure.localizedDescription)") }
}

enum GIF {
    /// Converts a movie to an animated GIF at `fps`, no wider than `maxWidth` pixels.
    static func convert(movie: URL, to output: URL, fps: Double = 12, maxWidth: CGFloat = 480) throws {
        let asset = AVURLAsset(url: movie)
        let semaphore = DispatchSemaphore(value: 0)
        var seconds = 0.0
        Task { seconds = (try? await asset.load(.duration).seconds) ?? 0; semaphore.signal() }
        semaphore.wait()
        guard seconds > 0 else { throw Failure("The recording is empty") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth * 4)
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        let count = max(1, Int(seconds * fps))
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw Failure("Cannot write \(output.path)") }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        for index in 0..<count {
            let time = CMTime(seconds: Double(index) / fps, preferredTimescale: 600)
            if let image = try? generator.copyCGImage(at: time, actualTime: nil) { CGImageDestinationAddImage(destination, image, frame) }
        }
        guard CGImageDestinationFinalize(destination) else { throw Failure("Cannot write \(output.path)") }
    }
}
