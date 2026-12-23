import AppKit
import ServiceManagement
import SwiftUI

/// Preferences shown in the main window and mirrored in the menu.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private static let menuBarKey = "showInMenuBar"

    /// Called whenever the menu bar preference changes.
    var menuBarChanged: ((Bool) -> Void)?

    @Published var showInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showInMenuBar, forKey: Self.menuBarKey)
            menuBarChanged?(showInMenuBar)
        }
    }
    @Published private(set) var opensAtLogin = false

    private init() {
        UserDefaults.standard.register(defaults: [Self.menuBarKey: true])
        showInMenuBar = UserDefaults.standard.bool(forKey: Self.menuBarKey)
        refresh()
    }

    /// The login item can also be changed in System Settings, so always reread it.
    func refresh() { opensAtLogin = SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert(error: error)
            NSApp.activate()
            alert.runModal()
        }
        refresh()
    }
}

struct MainAction: Identifiable {
    let title: String
    let icon: String
    var shortcut: String?
    let run: () -> Void
    var id: String { icon }
}

/// The app has no main menu, so ⌘W has to be handled by the window itself.
private final class MainWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Opened from the menu or by launching Recorte again while it runs in the background.
@MainActor
final class MainWindowController {
    static let shared = MainWindowController()
    private var window: NSWindow?

    func show(captures: [MainAction], tools: [MainAction], timer: @escaping (Int) -> Void) {
        Settings.shared.refresh()
        let view = MainView(captures: captures, tools: tools, timer: timer) { [weak self] action in
            self?.closeThen(action)
        }
        let isNew = window == nil
        let w = window ?? MainWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                                     backing: .buffered, defer: false)
        window = w
        let host = NSHostingView(rootView: view)
        w.title = "Recorte"
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = host
        w.setContentSize(host.fittingSize)
        if isNew { w.center() }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    /// Waits for the window to leave the screen so it never shows up in the capture.
    private func closeThen(_ action: @escaping () -> Void) {
        window?.orderOut(nil)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            action()
            Focus.giveBack()
        }
    }
}

private struct MainView: View {
    let captures: [MainAction]
    let tools: [MainAction]
    let timer: (Int) -> Void
    let perform: (@escaping () -> Void) -> Void
    @ObservedObject private var settings = Settings.shared

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Capturar") {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(captures) { action in
                        Button { perform(action.run) } label: { tile(action) }
                            .buttonStyle(.plain)
                    }
                }
            }
            section("Ferramentas") {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(tools) { action in
                        Button { perform(action.run) } label: {
                            Label(action.title, systemImage: action.icon).frame(maxWidth: .infinity)
                        }
                    }
                    Menu {
                        ForEach([3, 5, 10], id: \.self) { s in
                            Button("\(s) segundos") { perform { timer(s) } }
                        }
                    } label: { Label("Temporizador", systemImage: "timer") }
                }
                .controlSize(.large)
            }
            section("Ajustes") {
                VStack(alignment: .leading, spacing: 12) {
                    setting("Mostrar na barra de menu",
                            "Sem o ícone, o Recorte continua em segundo plano e os atalhos funcionam. Para voltar aqui, abra o Recorte pelos Aplicativos.",
                            isOn: $settings.showInMenuBar)
                    Divider()
                    setting("Iniciar com o Mac", "Abre em segundo plano quando você inicia a sessão.",
                            isOn: Binding(get: { settings.opensAtLogin },
                                          set: { settings.setOpensAtLogin($0) }))
                }
                .padding(14)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack {
                Text("Fechar esta janela não encerra o Recorte.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Sair do Recorte") { NSApp.terminate(nil) }
            }
        }
        .padding(20)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    private func tile(_ action: MainAction) -> some View {
        VStack(spacing: 6) {
            Image(systemName: action.icon).font(.system(size: 22)).frame(height: 26)
            Text(action.title).font(.callout)
            Text(action.shortcut ?? " ").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private func setting(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}
