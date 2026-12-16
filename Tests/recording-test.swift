import AVFoundation
import ScreenCaptureKit

@main
enum RecordingTest {
    static func main() async throws {
        let config = Recording.configuration(for: CGSize(width: 1440, height: 900))
        precondition(config.destinationRect == CGRect(x: 192, y: 0, width: 3456, height: 2160))
        precondition(!config.capturesAudio && config.minimumFrameInterval == CMTime(value: 1, timescale: 30))

        for options in [RecordingOptions(), RecordingOptions(systemAudio: true, microphone: true)] {
            try await verifyMovie(config: config, options: options)
        }
    }

    static func verifyMovie(config: SCStreamConfiguration, options: RecordingOptions) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try Recording(url: url, options: options) { _, error in print(error as NSError) }
        var buffer: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, config.width, config.height, config.pixelFormat,
                                         nil, &buffer) == kCVReturnSuccess)
        let image = buffer!
        let format = try CMVideoFormatDescription(imageBuffer: image)
        let start = CMTime(seconds: 100, preferredTimescale: 600)
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: start, decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(imageBuffer: image, formatDescription: format, sampleTiming: timing)
        session.append(sample)
        let gap = CMTime(seconds: 3, preferredTimescale: 600)
        for index in 0..<94 {
            let elapsed = CMTime(value: Int64(index * 1024), timescale: 48_000)
            let time = start + elapsed + (index >= 47 ? gap : .zero)
            if index == 47 {
                session.setPaused(true, at: start + elapsed)
                let ignored = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time - CMTime(value: 1, timescale: 1), decodeTimeStamp: .invalid)
                session.append(try CMSampleBuffer(copying: sample, withNewTiming: [ignored]))
                session.setPaused(false, at: time)
            }
            if index > 0 && index % 5 == 0 {
                let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
                session.append(try CMSampleBuffer(copying: sample, withNewTiming: [timing]))
            }
            if options.systemAudio {
                for frequency in [440.0, 880.0] {
                    session.appendAudio(try tone(frequency, index, time), at: time, microphone: frequency == 880)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let end = start + gap + CMTime(seconds: 2, preferredTimescale: 600)
        let output = try await session.finish(at: end)
        let asset = AVURLAsset(url: output)
        let tracks = try await asset.load(.tracks)
        let video = tracks.first { $0.mediaType == .video }!
        let audio = tracks.filter { $0.mediaType == .audio }
        precondition(audio.count == (options.systemAudio ? 1 : 0))
        if let track = audio.first {
            let range = try await track.load(.timeRange)
            print("Audio:", range.duration.seconds)
            precondition(range.duration.seconds > 1.95)
            try verifyMix(asset, track)
        }
        let size = try await video.load(.naturalSize)
        let duration = try await asset.load(.duration)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (frame, _) = try await generator.image(at: CMTime(seconds: 1.9, preferredTimescale: 600))
        precondition(frame.width == 3840 && frame.height == 2160)
        print("MP4: \(size), \(duration.seconds) s")
        precondition(size == CGSize(width: 3840, height: 2160))
        precondition(abs(duration.seconds - 2) < 0.01)
    }

    static func tone(_ hz: Double, _ index: Int, _ time: CMTime) throws -> CMSampleBuffer {
        let pcm = AVAudioPCMBuffer(pcmFormat: AudioMixer.format, frameCapacity: 1024)!
        pcm.frameLength = 1024
        for i in 0..<1024 {
            let phase = 2 * Double.pi * hz * Double(index * 1024 + i) / 48_000
            for ch in 0..<2 { pcm.floatChannelData![ch][i] = Float(sin(phase)) * 0.6 }
        }
        var sample: CMSampleBuffer?
        precondition(CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: pcm.format.formatDescription, sampleCount: 1024, presentationTimeStamp: time,
            packetDescriptions: nil, sampleBufferOut: &sample) == noErr)
        precondition(CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr)
        return sample!
    }

    static func verifyMix(_ asset: AVAsset, _ track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: AudioMixer.format.settings)
        reader.add(out)
        precondition(reader.startReading())
        var values: [Float] = []
        while let sample = out.copyNextSampleBuffer() {
            let pcm = AVAudioPCMBuffer(pcmFormat: AudioMixer.format, frameCapacity: AVAudioFrameCount(sample.numSamples))!
            pcm.frameLength = pcm.frameCapacity
            precondition(CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                                      into: pcm.mutableAudioBufferList) == noErr)
            values += UnsafeBufferPointer(start: pcm.floatChannelData![0], count: sample.numSamples)
        }
        precondition(values.count > 90_000)
        for hz in [440.0, 880.0] {
            var x = 0.0, y = 0.0
            for (i, v) in values.enumerated() {
                let phase = 2 * Double.pi * hz * Double(i) / 48_000
                x += cos(phase) * Double(v)
                y += sin(phase) * Double(v)
            }
            let level = hypot(x, y) / Double(values.count)
            print(hz, level)
            precondition(level > 0.09)
        }
    }
}
