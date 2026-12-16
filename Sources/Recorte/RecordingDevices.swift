import AppKit
import AVFoundation

struct RecordingOptions {
    var systemAudio = false
    var microphone = false
    var microphoneID: String?
    var cameraID: String?

    static var cameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
                                         mediaType: .video, position: .unspecified).devices
    }

    func authorize() async throws {
        if cameraID != nil, !(await AVCaptureDevice.requestAccess(for: .video)) {
            throw DeviceError.permission("Câmera")
        }
        if microphone, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            throw DeviceError.permission("Microfone")
        }
    }
}

enum DeviceError: LocalizedError {
    case permission(String), camera, microphone, audio, disconnected

    var errorDescription: String? {
        switch self {
        case .permission(let name): return "Autorize o Recorte em Ajustes do Sistema → Privacidade e Segurança → \(name)."
        case .camera: return "Câmera indisponível. Escolha outra câmera ou desative o PiP."
        case .microphone: return "Não foi possível usar o microfone padrão do Mac."
        case .audio: return "Não foi possível processar o áudio da gravação."
        case .disconnected: return "A câmera ou o microfone perdeu a conexão durante a gravação."
        }
    }
}

// The display stream includes this window, so dragging the preview also moves it in the MP4.
@MainActor
final class CameraPanel: NSPanel {
    private let boundsOnScreen: CGRect
    private var dragOffset = NSPoint.zero
    private let preview: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession, screenFrame: CGRect) {
        let area = screenFrame.insetBy(dx: 20, dy: 20)
        boundsOnScreen = area
        let width = min(340, area.width * 0.22, area.height * 0.45)
        let frame = CGRect(x: area.maxX - width, y: area.minY, width: width, height: width * 0.75)
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        preview.frame = view.bounds
        preview.videoGravity = .resizeAspectFill
        preview.cornerRadius = 20
        preview.cornerCurve = .continuous
        preview.masksToBounds = true
        preview.borderWidth = 2
        preview.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        view.layer?.addSublayer(preview)
        contentView = view
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown: dragOffset = event.locationInWindow
        case .leftMouseDragged:
            let mouse = NSEvent.mouseLocation
            let x = min(max(mouse.x - dragOffset.x, boundsOnScreen.minX), boundsOnScreen.maxX - frame.width)
            let y = min(max(mouse.y - dragOffset.y, boundsOnScreen.minY), boundsOnScreen.maxY - frame.height)
            setFrameOrigin(NSPoint(x: x, y: y))
        default: super.sendEvent(event)
        }
    }

    func dismiss() {
        orderOut(nil)
        preview.session = nil
    }
}

final class RecordingDevices {
    let session = AVCaptureSession()
    let audio = AVCaptureAudioDataOutput()
    private var observers: [NSObjectProtocol] = []
    @MainActor private var panel: CameraPanel?

    func start(options: RecordingOptions, screenFrame: CGRect,
               delegate: AVCaptureAudioDataOutputSampleBufferDelegate, queue: DispatchQueue,
               onFailure: @escaping () -> Void) async throws {
        guard options.microphone || options.cameraID != nil else { return }
        if let id = options.cameraID {
            try add(RecordingOptions.cameras.first { $0.uniqueID == id }, error: .camera)
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            await MainActor.run { panel = CameraPanel(session: session, screenFrame: screenFrame) }
        }
        if options.microphone {
            let mic = options.microphoneID.map { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio)
            try add(mic, error: .microphone)
            guard session.canAddOutput(audio) else { throw DeviceError.microphone }
            session.addOutput(audio)
            audio.audioSettings = AudioMixer.format.settings
            audio.setSampleBufferDelegate(delegate, queue: queue)
        }
        let center = NotificationCenter.default
        for input in session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }) {
            observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                                object: input.device, queue: nil) { _ in onFailure() })
        }
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: session, queue: nil) { _ in onFailure() })
        session.startRunning()
        guard session.isRunning else { throw DeviceError.disconnected }
        await MainActor.run { panel?.orderFrontRegardless() }
    }

    private func add(_ device: AVCaptureDevice?, error: DeviceError) throws {
        guard let device else { throw error }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw error }
        session.addInput(input)
    }

    func stop() async {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        audio.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        await MainActor.run {
            panel?.dismiss()
            panel = nil
        }
    }
}
