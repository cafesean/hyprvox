import AVFoundation
import Foundation
import HyprVoxKit

/// Owner 2027-01-01 ("I spoke for about 3-5 minutes ... it failed, so I basically have to speak again"): a take whose
/// text could not be made is kept as audio in the App Group (Takes/), newest `keep` only, so what was said is not lost.
enum TakeStore {
    static var folder: URL { AppGroup.containerURL.appendingPathComponent("Takes", isDirectory: true) }
    /// Takes kept at most (16 kHz mono float, about 3.8 MB a minute).
    static let keep = 20

    /// Writes the samples as 16 kHz mono audio; nil when nothing could be written.
    static func save(_ samples: [Float], seq: Int, now: Date = Date()) -> URL? {
        guard !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { p in
            if let base = p.baseAddress { channel.update(from: base, count: samples.count) }
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("take-\(Int(now.timeIntervalSince1970))-\(seq).caf")
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            prune()
            return url
        } catch {
            NSLog("HyprVox: keeping the take failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    /// The kept samples (16 kHz mono float), nil when the file is gone or unreadable.
    static func load(_ name: String) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url(name), commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let channel = buffer.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    static func remove(_ name: String) { try? FileManager.default.removeItem(at: url(name)) }

    private static func prune() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let sorted = items.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(keep) { try? fm.removeItem(at: old) }
    }
}
