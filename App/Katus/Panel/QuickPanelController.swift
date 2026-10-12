import AppKit
import KatusCore
import SwiftUI

/// Owns the Spotlight-like panel: summoning, hold-to-talk, sending.
final class QuickPanelController: NSObject, NSWindowDelegate {
    let session = PanelSession()
    private let model: AppModel
    private let recorder = VoiceRecorder()
    private var panel: KeyablePanel!
    private var holdTask: Task<Void, Never>?
    private var visibleAtPress = false
    /// The panel grows downwards, so its top edge is what stays put.
    private var top: CGFloat = 0
    var openMainWindow: (() -> Void)?

    /// Mirrors the `autoSendVoice` setting (on by default).
    private var autoSendVoice: Bool {
        UserDefaults.standard.object(forKey: "autoSendVoice") as? Bool ?? true
    }

    init(model: AppModel) {
        self.model = model
        super.init()
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: Metrics.panelWidth, height: 80),
                                 styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                                 backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: QuickPanelView(session: session, controller: self).environment(model))
        self.panel = panel
    }

    var isVisible: Bool { panel.isVisible }

    // MARK: Showing

    func show(prefill: String? = nil) {
        let running = session.jobID.flatMap { model.job($0) }?.status == .running
        if !running || prefill != nil {
            let (items, app) = ContextCapture.immediate(recentFolders: model.recentFolders)
            session.startFresh(context: items)
            Task {
                let more = await ContextCapture.deferred(bundleID: app?.bundleIdentifier)
                session.add(more)
            }
        }
        if let prefill {
            session.context.removeAll { $0.kind == .selection }
            session.add([ContextItem(kind: .selection, label: String(prefill.prefix(40)), value: prefill)])
        }
        position()
        panel.makeKeyAndOrderFront(nil)
        session.focusRequest += 1
    }

    #if DEBUG
    /// Shows the panel as it is, without starting a fresh request (UI snapshots only).
    func revealForSnapshot() {
        position()
        panel.orderFrontRegardless()
    }
    #endif

    func hide() {
        guard panel.isVisible else { return }
        if session.phase == .recording { cancelRecording() }
        panel.orderOut(nil)
    }

    func toggle() {
        panel.isVisible ? hide() : show()
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        top = area.maxY - area.height * 0.2
        let height = max(panel.frame.height, 64)
        panel.setFrame(NSRect(x: area.midX - Metrics.panelWidth / 2, y: top - height, width: Metrics.panelWidth, height: height), display: false)
    }

    /// Called by the view whenever its size changes.
    func fit(_ size: CGSize) {
        guard size.height > 0 else { return }
        let frame = NSRect(x: panel.frame.minX, y: top - size.height, width: Metrics.panelWidth, height: size.height)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    func windowDidMove(_ notification: Notification) {
        top = panel.frame.maxY
    }

    func windowDidResignKey(_ notification: Notification) {
        if session.phase != .recording { hide() }
    }

    // MARK: Hot key (tap to type, hold to talk)

    func hotKeyDown() {
        visibleAtPress = panel.isVisible
        if !panel.isVisible { show() }
        holdTask?.cancel()
        holdTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            await startRecording()
        }
    }

    func hotKeyUp() {
        holdTask?.cancel()
        holdTask = nil
        if session.phase == .recording {
            Task { await stopRecording(send: autoSendVoice) }
        } else if visibleAtPress {
            hide()
        }
    }

    // MARK: Voice

    func toggleRecording() {
        switch session.phase {
        case .composing: Task { await startRecording() }
        case .recording: Task { await stopRecording(send: false) }
        case .transcribing: break
        }
    }

    private func startRecording() async {
        guard session.phase == .composing else { return }
        guard await VoiceRecorder.requestPermission() else {
            session.error = "Katus needs the microphone. Allow it in System Settings > Privacy & Security > Microphone."
            return
        }
        recorder.onLevel = { [weak self] level in
            Task { @MainActor in self?.session.level = level }
        }
        do {
            try recorder.start()
            session.phase = .recording
            session.error = nil
        } catch {
            session.error = "The microphone did not start: \(error.localizedDescription)"
        }
    }

    private func stopRecording(send: Bool) async {
        let tooShort = recorder.duration < 0.4
        let wav = recorder.stop()
        session.level = 0
        guard !tooShort else {
            session.phase = .composing
            return
        }
        session.phase = .transcribing
        do {
            let heard = try await model.transcribe(wav)
            session.text = [session.text, heard].filter { !$0.isEmpty }.joined(separator: " ")
            session.phase = .composing
            session.focusRequest += 1
            if send && !heard.isEmpty { self.send() }
        } catch {
            session.phase = .composing
            session.error = "Transcription failed: \(error.localizedDescription)"
        }
    }

    private func cancelRecording() {
        _ = recorder.stop()
        session.phase = .composing
        session.level = 0
    }

    // MARK: Actions

    func send() {
        let typed = session.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !session.isSending else { return }
        let text = ContextItem.compose(typed, with: session.context)
        let continuing = session.jobID
        let destination = session.destination
        let effort = session.effort
        let isPrivate = session.isPrivate
        let folder = session.folder
        session.isSending = true
        session.error = nil
        Task {
            defer { session.isSending = false }
            do {
                let job = try await model.submit(text, continuing: continuing, destination: destination,
                                                 isPrivate: isPrivate, cwd: folder,
                                                 setsEffort: destination?.takesEffort == true, effort: effort, setsDestination: true)
                session.jobID = job.id
                session.destination = job.preferredDestination
                session.text = ""
                session.context = []
            } catch {
                session.error = error.localizedDescription
            }
        }
    }

    func newRequest() {
        session.startFresh(context: [])
    }

    func open(_ jobID: String) {
        model.selection = .job(jobID)
        hide()
        openMainWindow?()
        NSApp.activate()
    }
}
