import AVFoundation

/// Both capture outputs deliver 48 kHz float PCM on the recording queue.
/// A short delay lets samples from different devices arrive out of order.
final class AudioMixer {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
    ])
    private let blockSize = 1024
    private let gain: Float
    private var blocks: [Int: AVAudioPCMBuffer] = [:]
    private var flushed = 0
    private var origin: CMTime?

    init(mixBoth: Bool) {
        gain = mixBoth ? 0.5 : 1
        input.expectsMediaDataInRealTime = true
    }

    func append(_ sample: CMSampleBuffer, at time: CMTime, start: CMTime, muted: Bool) throws {
        guard let desc = sample.formatDescription else { throw DeviceError.audio }
        let format = AVAudioFormat(cmAudioFormatDescription: desc)
        guard format.commonFormat == .pcmFormatFloat32, format.sampleRate == 48_000,
              (1...2).contains(format.channelCount), sample.numSamples > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { throw DeviceError.audio }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                          into: buffer.mutableAudioBufferList) == noErr,
              let source = buffer.floatChannelData else { throw DeviceError.audio }
        origin = start
        let offset = Int((time - start).convertScale(48_000, method: .roundHalfAwayFromZero).value)
        var i = max(0, flushed - offset)
        while i < sample.numSamples {
            let position = offset + i
            let index = position / blockSize
            let local = position % blockSize
            let count = min(blockSize - local, sample.numSamples - i)
            if blocks[index] == nil {
                guard let block = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(blockSize))
                else { throw DeviceError.audio }
                block.frameLength = block.frameCapacity
                for channel in 0..<2 { block.floatChannelData![channel].initialize(repeating: 0, count: blockSize) }
                blocks[index] = block
            }
            // Retain timing during mute without writing the muted source.
            if muted { i += count; continue }
            let target = blocks[index]!.floatChannelData!
            for channel in 0..<2 {
                let src = source[min(channel, Int(format.channelCount) - 1)]
                for j in 0..<count {
                    target[channel][local + j] += src[(i + j) * buffer.stride] * gain
                }
            }
            i += count
        }
        try flush(before: offset - 12_000)
    }

    func flush(before limit: Int = .max) throws {
        guard let origin else { return }
        for index in blocks.keys.sorted() where (index + 1) * blockSize <= limit {
            let block = blocks.removeValue(forKey: index)!
            flushed = (index + 1) * blockSize
            guard input.isReadyForMoreMediaData else { continue }
            let pts = origin + CMTime(value: Int64(index * blockSize), timescale: 48_000)
            var sample: CMSampleBuffer?
            guard CMAudioSampleBufferCreateWithPacketDescriptions(
                allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: Self.format.formatDescription,
                sampleCount: blockSize, presentationTimeStamp: pts, packetDescriptions: nil,
                sampleBufferOut: &sample) == noErr, let sample,
                CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil, flags: 0, bufferList: block.audioBufferList) == noErr,
                input.append(sample) else { throw DeviceError.audio }
        }
    }
}
