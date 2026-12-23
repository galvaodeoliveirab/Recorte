import AppKit

/// Closing a window leaves an app active even with nothing on screen. Recorte then kept being
/// "the current app", and per-app keyboard tools (Logi Options+) kept using its profile.
/// This hands the focus back to whatever the user was using before.
@MainActor
enum Focus {
    private static var previous: NSRunningApplication?

    static func startTracking() {
        remember(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { remember(app) }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { giveBack() }
        }
    }

    private static func remember(_ app: NSRunningApplication?) {
        if let app, app != .current { previous = app }
    }

    /// Runs on the next turn, when the closing window is already gone. Pins and thumbnails don't count.
    static func giveBack() {
        DispatchQueue.main.async {
            let busy = NSApp.modalWindow != nil || NSApp.windows.contains {
                $0.isVisible && ($0.styleMask.contains(.titled) || $0 is SelectionWindow)
            }
            guard NSApp.isActive, !busy else { return }
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            guard let target = previous.flatMap({ $0.isTerminated ? nil : $0 }) ?? finder else { return }
            NSApp.yieldActivation(to: target)
            target.activate(from: .current)
        }
    }
}
