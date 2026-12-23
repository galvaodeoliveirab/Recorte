import AppKit
import Carbon.HIToolbox
import ServiceManagement
import ScreenCaptureKit

@main
@MainActor
enum RecorteApp {
    static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

extension Notification.Name {
    static let recorteNewCapture = Notification.Name("recorteNewCapture")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let hotKeys = HotKeyCenter()

    private enum VideoState: String {
        case idle = "Gravar tela em 4K"
        case starting = "Iniciando gravação…"
        case recording = "Parar gravação"
        case saving = "Salvando gravação…"
    }

    private var controls: RecordingControls?
    private var recording: Recording?
    private var interruption: Error?
    private var quitting = false
    private var videoState = VideoState.idle {
        didSet { updateStatusIcon() }
    }

    private func updateStatusIcon() {
        let active = videoState != .idle
        let symbol = NSImage(systemSymbolName: active ? "stop.circle.fill" : "camera.viewfinder",
                             accessibilityDescription: active ? videoState.rawValue : "Recorte")
        statusItem.button?.image = symbol?.withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        statusItem.button?.contentTintColor = active ? .systemRed : nil
        statusItem.button?.toolTip = active ? videoState.rawValue : "Recorte"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Store.ensureFolder()
        Focus.startTracking()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        statusItem.isVisible = Settings.shared.showInMenuBar
        Settings.shared.menuBarChanged = { [weak self] in self?.statusItem.isVisible = $0 }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        buildMenu(menu)

        let mods = cmdKey | shiftKey
        hotKeys.register(id: 1, keyCode: kVK_ANSI_4, modifiers: mods) { CaptureController.shared.startSelection() }
        hotKeys.register(id: 2, keyCode: kVK_ANSI_3, modifiers: mods) { CaptureController.shared.captureFullScreen() }
        hotKeys.register(id: 4, keyCode: kVK_ANSI_7, modifiers: mods) { CaptureController.shared.startSelection(purpose: .text) }
        hotKeys.register(id: 5, keyCode: kVK_ANSI_8, modifiers: mods) { CaptureController.shared.startSelection(windowMode: true) }
        hotKeys.register(id: 6, keyCode: kVK_ANSI_0, modifiers: mods) { CaptureController.shared.startSelection(purpose: .scroll) }
        hotKeys.register(id: 3, keyCode: kVK_ANSI_9, modifiers: mods) { HistoryWindowController.shared.show() }

        hotKeys.register(id: 7, keyCode: kVK_ANSI_R, modifiers: mods) { [weak self] in self?.toggleRecording() }
        // ⌘⇧3/4/5 iguais aos do macOS: o Recorte substitui o print do sistema
        // (desligue os atalhos de captura em Ajustes > Teclado > Atalhos de Teclado).
        hotKeys.register(id: 8, keyCode: kVK_ANSI_5, modifiers: mods) { [weak self] in self?.toggleRecording() }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }

        // Opened by the user: show the window. Started at login or to open a file: stay quiet.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        let isDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if isDefault && !atLogin { openMainWindow() }
    }

    /// Selecting Recorte in Applications, Spotlight or Launchpad while it is already running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return false
    }

    @objc private func openMainWindow() {
        MainWindowController.shared.show(captures: [
            MainAction(title: "Área", icon: "viewfinder", shortcut: "⌘⇧4") { [weak self] in self?.captureArea() },
            MainAction(title: "Tela inteira", icon: "camera", shortcut: "⌘⇧3") { [weak self] in self?.captureFull() },
            MainAction(title: "Janela", icon: "macwindow", shortcut: "⌘⇧8") { [weak self] in self?.captureWindow() },
            MainAction(title: "Com rolagem", icon: "arrow.down.to.line", shortcut: "⌘⇧0") { [weak self] in self?.captureScroll() },
            MainAction(title: "Copiar texto (OCR)", icon: "text.viewfinder", shortcut: "⌘⇧7") { [weak self] in self?.captureText() },
            MainAction(title: videoState == .idle ? "Gravar em 4K" : videoState.rawValue,
                       icon: videoState == .idle ? "record.circle" : "stop.circle.fill",
                       shortcut: "⌘⇧5") { [weak self] in self?.toggleRecording() },
        ], tools: [
            MainAction(title: "Histórico", icon: "clock.arrow.circlepath") { [weak self] in self?.openHistory() },
            MainAction(title: "Abrir pasta", icon: "folder") { [weak self] in self?.openFolder() },
            MainAction(title: "Editar imagem…", icon: "pencil") { [weak self] in self?.openInEditor() },
            MainAction(title: "Fixar na tela…", icon: "pin") { [weak self] in self?.pinFromFile() },
            MainAction(title: DesktopCover.shared.isActive ? "Mostrar ícones" : "Esconder ícones",
                       icon: DesktopCover.shared.isActive ? "eye" : "eye.slash") { [weak self] in self?.toggleDesktopIcons() },
        ], timer: { [weak self] in self?.startTimer(seconds: $0) })
    }

    /// `open -a Recorte imagem.png` (or "Abrir com → Recorte") opens the image in the editor.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { EditorWindowController.open(url: $0) }
    }

    private func item(_ title: String, _ action: Selector, key: String = "", shift: Bool = true,
                      icon: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
        i.target = self
        if let icon { i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        return i
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        buildMenu(menu)
    }

    /// Rebuilt every time the menu opens, so "recent captures" is always fresh.
    private func buildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(item("Capturar área", #selector(captureArea), key: "4", icon: "viewfinder"))
        menu.addItem(item("Capturar tela inteira", #selector(captureFull), key: "3", icon: "camera"))
        menu.addItem(item("Capturar janela", #selector(captureWindow), key: "8", icon: "macwindow"))
        menu.addItem(item("Captura com rolagem", #selector(captureScroll), key: "0", icon: "arrow.down.to.line"))
        menu.addItem(item("Copiar texto da tela (OCR)", #selector(captureText), key: "7", icon: "text.viewfinder"))

        let video = item(videoState.rawValue, #selector(toggleRecording), key: "5",
                         icon: videoState == .idle ? "record.circle" : "stop.circle.fill")
        if videoState == .starting || videoState == .saving { video.action = nil }
        menu.addItem(video)
        if videoState == .recording {
            let paused = controls?.phase == .paused
            menu.addItem(item(paused ? "Retomar gravação" : "Pausar gravação",
                              #selector(togglePause), icon: paused ? "play" : "pause"))
        }

        let timer = NSMenuItem(title: "Temporizador", action: nil, keyEquivalent: "")
        timer.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let sub = NSMenu()
        for s in [3, 5, 10] {
            let t = item("\(s) segundos", #selector(selfTimer(_:)))
            t.tag = s
            sub.addItem(t)
        }
        timer.submenu = sub
        menu.addItem(timer)

        menu.addItem(.separator())
        let hide = item("Esconder ícones da mesa", #selector(toggleDesktopIcons), icon: "eye.slash")
        hide.state = DesktopCover.shared.isActive ? .on : .off
        menu.addItem(hide)

        menu.addItem(.separator())
        menu.addItem(item("Abrir no editor…", #selector(openInEditor), icon: "pencil"))
        menu.addItem(item("Fixar na tela…", #selector(pinFromFile), icon: "pin"))

        let recent = Store.recent(limit: 5)
        if !recent.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Capturas recentes", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for url in recent {
                let r = NSMenuItem(title: url.deletingPathExtension().lastPathComponent
                                    .replacingOccurrences(of: "Recorte ", with: ""),
                                   action: #selector(openRecent(_:)), keyEquivalent: "")
                r.target = self
                r.representedObject = url
                r.image = Self.menuThumb(url)
                r.toolTip = "Clique para mostrar as opções (copiar, editar, fixar…)"
                menu.addItem(r)
            }
        }

        menu.addItem(.separator())
        menu.addItem(item("Histórico de capturas…", #selector(openHistory), key: "9", icon: "clock.arrow.circlepath"))
        menu.addItem(item("Abrir pasta de capturas", #selector(openFolder), icon: "folder"))
        menu.addItem(.separator())
        menu.addItem(item("Ajustes…", #selector(openMainWindow), key: ",", shift: false, icon: "gearshape"))
        let loginItem = item("Iniciar com o Mac", #selector(toggleLogin))
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(item("Sair do Recorte", #selector(quit), key: "q", shift: false))
    }

    private static func menuThumb(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 96,
              ] as CFDictionary) else { return nil }
        let box = NSSize(width: 36, height: 24)
        let img = NSImage(size: box, flipped: false) { rect in
            let k = min(rect.width / CGFloat(cg.width), rect.height / CGFloat(cg.height))
            let w = CGFloat(cg.width) * k, h = CGFloat(cg.height) * k
            let r = NSRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h)
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).addClip()
            NSImage(cgImage: cg, size: r.size).draw(in: r)
            return true
        }
        return img
    }

    @objc private func toggleRecording() {
        if videoState == .recording { return stopRecording() }
        guard videoState == .idle else { return }
        if controls != nil { return resetRecording() }
        let panel = RecordingControls(screen: CaptureController.screenUnderMouse())
        controls = panel
        panel.cancel = { [weak self] in self?.resetRecording() }
        panel.start = { [weak self] in self?.startRecording() }
        panel.pause = { [weak self] in self?.togglePause() }
        panel.stop = { [weak self] in self?.stopRecording() }
        panel.mute = { [weak self] mic, system in self?.recording?.mute(microphone: mic, system: system) }
    }

    private func startRecording() {
        guard videoState == .idle, let controls else { return }
        let screen = controls.screen
        let options = controls.options
        videoState = .starting
        controls.phase = .starting
        Task {
            do {
                try await options.authorize()
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                    throw RecordingError.display
                }
                guard let window = content.windows.first(where: { $0.windowID == controls.windowID }) else {
                    throw RecordingError.controls
                }
                Store.ensureFolder()
                let session = try Recording(url: Store.nextURL(extension: "mp4"), options: options) { [weak self] source, error in
                    guard let self, self.recording === source else { return }
                    self.interruption = error
                    self.stopRecording()
                }
                recording = session
                try await session.start(display: display, screenFrame: screen.visibleFrame, controls: window)
                videoState = .recording
                controls.phase = .live
                controls.resize(compact: true)
                if quitting || interruption != nil { stopRecording() }
            } catch {
                if !CGPreflightScreenCaptureAccess() { Permissions.report(error) }
                else { showVideoError(error) }
                resetRecording()
            }
        }
    }

    @objc private func togglePause() {
        guard videoState == .recording, let controls, let recording else { return }
        let pause = controls.phase == .live
        recording.setPaused(pause)
        controls.phase = pause ? .paused : .live
    }

    private func stopRecording() {
        guard videoState == .recording, let recording else { return }
        videoState = .saving
        controls?.phase = .saving
        Task {
            do {
                let url = try await recording.finish()
                if !quitting { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                if let interruption { showVideoError(interruption, saved: true) }
            } catch {
                showVideoError(interruption ?? error)
            }
            resetRecording()
        }
    }

    private func showVideoError(_ error: Error, saved: Bool = false) {
        let alert = NSAlert()
        alert.messageText = saved ? "Gravação interrompida. O vídeo parcial foi salvo." : "Falha na gravação em 4K"
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }

    private func resetRecording() {
        controls?.dismiss()
        controls = nil
        recording = nil
        interruption = nil
        videoState = .idle
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard videoState != .idle else { return .terminateNow }
        quitting = true
        stopRecording()
        return .terminateLater
    }

    @objc private func captureScroll() { CaptureController.shared.startSelection(purpose: .scroll) }
    @objc private func captureWindow() { CaptureController.shared.startSelection(windowMode: true) }

    @objc private func selfTimer(_ sender: NSMenuItem) {
        startTimer(seconds: sender.tag)
    }

    private func startTimer(seconds: Int) {
        Task { @MainActor in
            for left in stride(from: seconds, to: 0, by: -1) {
                Toast.show("Capturando em \(left)…", icon: "timer")
                try? await Task.sleep(for: .seconds(1))
            }
            CaptureController.shared.startSelection()
        }
    }

    @objc private func toggleDesktopIcons() { DesktopCover.shared.toggle() }

    private func pickImage() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.directoryURL = Store.folder
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    @objc private func openInEditor() { if let u = pickImage() { EditorWindowController.open(url: u) } }
    @objc private func pinFromFile() { if let u = pickImage() { PinManager.shared.pin(url: u) } }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let image = NSImage(contentsOf: url) else { return }
        ThumbnailManager.shared.show(url: url, image: image, on: CaptureController.screenUnderMouse())
    }

    @objc private func captureArea() { CaptureController.shared.startSelection() }
    @objc private func captureText() { CaptureController.shared.startSelection(purpose: .text) }
    @objc private func captureFull() { CaptureController.shared.captureFullScreen() }
    @objc private func openHistory() { HistoryWindowController.shared.show() }
    @objc private func openFolder() { NSWorkspace.shared.open(Store.folder) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleLogin() {
        Settings.shared.refresh()
        Settings.shared.setOpensAtLogin(!Settings.shared.opensAtLogin)
    }
}

/// Global hotkeys via Carbon (no Accessibility permission required).
final class HotKeyCenter {
    nonisolated(unsafe) static var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []
    private var installed = false

    func register(id: UInt32, keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let id = hk.id
                DispatchQueue.main.async { HotKeyCenter.handlers[id]?() }
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        HotKeyCenter.handlers[id] = action
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                                         EventHotKeyID(signature: OSType(0x5243_5254), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Recorte: atalho \(id) já está em uso (\(status))") }
        refs.append(ref)
    }
}
