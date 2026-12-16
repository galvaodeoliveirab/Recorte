import AppKit
import ScreenCaptureKit
import AVFoundation

enum RecordingError: LocalizedError {
    case display, encoder, empty, controls

    var errorDescription: String? {
        switch self {
        case .controls: return "Não foi possível ocultar os controles no vídeo. Abra o painel novamente."
        case .display: return "A tela selecionada não está disponível."
        case .encoder: return "Não foi possível codificar o vídeo em 4K neste Mac."
        case .empty: return "A gravação terminou antes de receber a primeira imagem."
        }
    }
}

final class Recording: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let width = 3840
    static let height = 2160
    static let fps: Int32 = 30

    private static let black = CGColor(gray: 0, alpha: 1)
    private let queue = DispatchQueue(label: "Recorte.video", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let options: RecordingOptions
    private let devices = RecordingDevices()
    private let mixer: AudioMixer?
    private var configuration: SCStreamConfiguration?
    private var stream: SCStream?
    private let interrupted: @MainActor (Recording, Error) -> Void

    // Accessed only on the sample queue.
    private var firstTime: CMTime?
    private var pausedAt: CMTime?
    private var skipped = CMTime.zero
    private var resumedAt = CMTime.negativeInfinity
    private var micMuted = false
    private var systemMuted = false
    private var lastTime: CMTime?
    private var closed = false

    init(url: URL, options: RecordingOptions = RecordingOptions(), interrupted: @escaping @MainActor (Recording, Error) -> Void) throws {
        self.interrupted = interrupted
        self.options = options
        mixer = options.systemAudio || options.microphone ? AudioMixer(mixBoth: options.systemAudio && options.microphone) : nil
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Self.width,
            AVVideoHeightKey: Self.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 30_000_000,
                AVVideoExpectedSourceFrameRateKey: Self.fps
            ]
        ])
        input.expectsMediaDataInRealTime = true
        super.init()
        guard writer.canAdd(input) else { throw RecordingError.encoder }
        writer.add(input)
        if let mixer {
            guard writer.canAdd(mixer.input) else { throw DeviceError.audio }
            writer.add(mixer.input)
        }
        guard writer.startWriting() else { throw writer.error ?? RecordingError.encoder }
    }

    static func configuration(for size: CGSize, systemAudio: Bool = false) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.capturesAudio = systemAudio
        config.sampleRate = 48_000
        config.channelCount = 2
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.backgroundColor = black
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        config.destinationRect = AVMakeRect(aspectRatio: size, insideRect: canvas)
        return config
    }

    func start(display: SCDisplay, screenFrame: CGRect, controls: SCWindow) async throws {
        let filter = SCContentFilter(display: display, excludingWindows: [controls])
        let config = Self.configuration(for: filter.contentRect.size, systemAudio: options.systemAudio)
        configuration = config
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try await devices.start(options: options, screenFrame: screenFrame, delegate: self, queue: queue) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.interrupted(self, DeviceError.disconnected)
                }
            }
            if options.systemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            }
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
            self.stream = stream
        } catch {
            await devices.stop()
            queue.sync {
                closed = true
                writer.cancelWriting()
            }
            throw error
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in interrupted(self, error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        if type == .audio {
            appendAudio(sample, at: sample.presentationTimeStamp)
            return
        }
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                          as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        append(sample)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let clock = devices.session.synchronizationClock else { return }
        let time = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClock.hostTimeClock)
        appendAudio(sample, at: time, microphone: true)
    }

    func mute(microphone: Bool, system: Bool) {
        queue.async {
            self.micMuted = microphone
            self.systemMuted = system
        }
    }

    func setPaused(_ pause: Bool, at time: CMTime = CMClock.hostTimeClock.time) {
        queue.sync {
            if pause {
                if pausedAt == nil { pausedAt = time }
            } else if let start = pausedAt {
                skipped = skipped + (time - start)
                resumedAt = time
                pausedAt = nil
            }
        }
        // Request a fresh frame even if the desktop last changed during the pause.
        if !pause, let stream, let configuration {
            stream.updateConfiguration(configuration) { _ in }
        }
    }

    func appendAudio(_ sample: CMSampleBuffer, at time: CMTime, microphone: Bool = false) {
        guard !closed, pausedAt == nil, let firstTime, sample.isValid, time.isNumeric, time >= resumedAt else { return }
        do {
            let muted = microphone ? micMuted : systemMuted
            try mixer?.append(sample, at: time - skipped, start: firstTime, muted: muted)
        } catch {
            closed = true
            Task { @MainActor in interrupted(self, error) }
        }
    }

    func append(_ sample: CMSampleBuffer) {
        guard !closed, pausedAt == nil, sample.presentationTimeStamp >= resumedAt else { return }
        if writer.status == .writing {
            guard input.isReadyForMoreMediaData else { return }
            let time = sample.presentationTimeStamp - skipped
            if let lastTime, time <= lastTime { return }
            var frame = sample
            if skipped > .zero {
                let timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: time,
                                                decodeTimeStamp: .invalid)
                do { frame = try CMSampleBuffer(copying: sample, withNewTiming: [timing]) }
                catch {
                    closed = true
                    Task { @MainActor in interrupted(self, error) }
                    return
                }
            }
            if lastTime == nil {
                writer.startSession(atSourceTime: time)
                firstTime = time
            }
            if input.append(frame) {
                lastTime = time
                return
            }
        }
        closed = true
        let error = writer.error ?? RecordingError.encoder
        Task { @MainActor in interrupted(self, error) }
    }

    func finish(at time: CMTime = CMClock.hostTimeClock.time) async throws -> URL {
        if let stream {
            try? await stream.stopCapture()
            try? stream.removeStreamOutput(self, type: .screen)
            if options.systemAudio { try? stream.removeStreamOutput(self, type: .audio) }
            self.stream = nil
        }
        await devices.stop()
        try queue.sync {
            closed = true
            guard writer.status == .writing else { throw writer.error ?? RecordingError.encoder }
            guard let lastTime else {
                writer.cancelWriting()
                throw RecordingError.empty
            }
            do { try mixer?.flush() } catch {
                writer.cancelWriting()
                throw error
            }
            mixer?.input.markAsFinished()
            // ScreenCaptureKit may send no more frames while the desktop is static.
            let end = max((pausedAt ?? time) - skipped, lastTime + CMTime(value: 1, timescale: Self.fps))
            writer.endSession(atSourceTime: end)
            input.markAsFinished()
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecordingError.encoder }
        return writer.outputURL
    }
}
