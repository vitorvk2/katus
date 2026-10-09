import AppKit

/// Owns what lives outside SwiftUI scenes: the quick panel, the hot key, Services and URLs.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private(set) lazy var panel = QuickPanelController(model: model)
    private var hotKey: HotKey?
    private let services = ServiceProvider()

    var openSettingsWindow: (() -> Void)?

    var openMainWindow: (() -> Void)? {
        didSet { panel.openMainWindow = openMainWindow }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        hotKey = HotKey(.standard,
                        onPress: { [weak self] in self?.panel.hotKeyDown() },
                        onRelease: { [weak self] in self?.panel.hotKeyUp() })
        services.onText = { [weak self] text in self?.panel.show(prefill: text) }
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openMainWindow?() }
        return true
    }

    /// `katus://ask?text=...` opens the panel with the text; add `&send=1` to send it right away.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "katus" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #if DEBUG
            if url.host() == "snapshot", let folder = items.first(where: { $0.name == "dir" })?.value {
                if let job = items.first(where: { $0.name == "job" })?.value {
                    model.selection = switch job {
                    case "routing": .routing
                    case "memory": .memory
                    case "new": .newJob
                    default: .job(job)
                    }
                    openMainWindow?()
                }
                if items.contains(where: { $0.name == "panel" }) { panel.revealForSnapshot() }
                if items.contains(where: { $0.name == "settings" }) {
                    openSettingsWindow?()
                }
                let destination = URL(fileURLWithPath: folder)
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    Self.snapshotWindows(to: destination)
                    let state = "connection=\(model.connection) jobs=\(model.jobs.count) decisions=\(model.decisions.count) error=\(model.refreshError ?? "none")"
                    try? state.write(to: destination.appending(path: "state.txt"), atomically: true, encoding: .utf8)
                }
                continue
            }
            #endif
            let text = items.first { $0.name == "text" }?.value ?? ""
            panel.show()
            panel.session.text = text
            if items.contains(where: { $0.name == "send" && $0.value == "1" }) { panel.send() }
        }
    }
}
