import SwiftUI
import AVFoundation

@MainActor
final class RecordingControls: ObservableObject {
    enum Phase { case ready, starting, live, paused, saving }
    @Published var phase = Phase.ready
    @Published var options = RecordingOptions()
    @Published var micMuted = false
    @Published var systemMuted = false
    @Published var cameras: [AVCaptureDevice] = []
    @Published var microphones: [AVCaptureDevice] = []
    let screen: NSScreen
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    var start: () -> Void = {}
    var cancel: () -> Void = {}
    var pause: () -> Void = {}
    var stop: () -> Void = {}
    var mute: (Bool, Bool) -> Void = { _, _ in }

    init(screen: NSScreen) {
        self.screen = screen
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: ControlView(model: self))
        refresh()
        resize(compact: false)
        let area = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 40))
        panel.orderFrontRegardless()
    }

    func refresh() {
        cameras = RecordingOptions.cameras
        microphones = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                       mediaType: .audio, position: .unspecified).devices
    }

    func resize(compact: Bool) {
        let frame = panel.frame
        let size = compact ? NSSize(width: 400, height: 62) : NSSize(width: 440, height: 300)
        panel.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.minY,
                              width: size.width, height: size.height), display: true)
    }

    func dismiss() {
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

private struct ControlView: View {
    @ObservedObject var model: RecordingControls

    var body: some View {
        Group {
            if model.phase == .ready || model.phase == .starting {
                setup.disabled(model.phase == .starting)
            } else {
                toolbar.disabled(model.phase == .saving)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)))
    }

    var setup: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("Gravar tela em 4K", systemImage: "record.circle").font(.headline)
                Spacer()
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Atualizar dispositivos")
                Button("Cancelar", action: model.cancel)
            }
            Text(model.screen.localizedName).foregroundStyle(.secondary).lineLimit(1)
            Picker("Câmera (PiP)", selection: $model.options.cameraID) {
                Text("Sem câmera").tag(nil as String?)
                ForEach(model.cameras, id: \.uniqueID) { device in
                    Text(device.localizedName).tag(Optional(device.uniqueID))
                }
            }
            HStack {
                Toggle("Microfone", isOn: $model.options.microphone)
                Picker("Entrada", selection: $model.options.microphoneID) {
                    Text("Padrão do Mac").tag(nil as String?)
                    ForEach(model.microphones, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(Optional(device.uniqueID))
                    }
                }.labelsHidden().disabled(!model.options.microphone)
            }
            Toggle("Áudio do sistema", isOn: $model.options.systemAudio)
            Divider()
            HStack {
                Text("Os controles ficam fora do vídeo.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.phase == .starting ? "Iniciando…" : "Iniciar gravação", action: model.start)
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
            }
        }.padding(20)
    }

    var toolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            Circle().fill(model.phase == .paused ? Color.orange : Color.red).frame(width: 9, height: 9)
            Button {
                model.micMuted.toggle()
                model.mute(model.micMuted, model.systemMuted)
            } label: {
                Image(systemName: model.micMuted || !model.options.microphone ? "mic.slash" : "mic.fill")
            }.disabled(!model.options.microphone).help("Silenciar ou reativar o microfone")
            Button {
                model.systemMuted.toggle()
                model.mute(model.micMuted, model.systemMuted)
            } label: {
                Image(systemName: model.systemMuted || !model.options.systemAudio ? "speaker.slash" : "speaker.wave.2.fill")
            }.disabled(!model.options.systemAudio).help("Silenciar ou reativar o som do Mac")
            Button(action: model.pause) {
                Label(model.phase == .paused ? "Retomar" : "Pausar",
                      systemImage: model.phase == .paused ? "play.fill" : "pause.fill")
            }
            Button(action: model.stop) {
                Label(model.phase == .saving ? "Salvando" : "Parar", systemImage: "stop.fill")
            }.buttonStyle(.borderedProminent).tint(.red)
        }.controlSize(.regular)
    }
}
