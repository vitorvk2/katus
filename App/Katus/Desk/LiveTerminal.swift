import KatusCore
import SwiftTerm
import SwiftUI

/// A terminal of the job, running in the engine. The view replays what it printed so far,
/// then follows its live output; keystrokes and size changes go back to the engine in order.
struct LiveTerminal: NSViewRepresentable {
    let terminalID: String
    @Environment(AppModel.self) private var model

    func makeNSView(context: Context) -> TerminalView {
        let view = TerminalSurface.make()
        let coordinator = context.coordinator
        coordinator.attach(view, terminalID: terminalID, model: model)
        view.terminalDelegate = coordinator
        return view
    }

    func updateNSView(_ view: TerminalView, context: Context) {}

    static func dismantleNSView(_ view: TerminalView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate {
        private weak var view: TerminalView?
        private var terminalID = ""
        private var model: AppModel?
        private var token: UUID?
        /// The last output chunk already on screen; older live chunks are part of the replay.
        private var shown = -1
        /// Live chunks that arrived while the replay was loading.
        private var waiting: [(Int, [UInt8])] = []
        private var input: AsyncStream<[UInt8]>.Continuation?
        private var sizes: AsyncStream<(cols: Int, rows: Int)>.Continuation?
        /// Set once the view had a real size; a replay before that would be laid out at zero width.
        private var sized = false
        private var replaying = false

        func attach(_ view: TerminalView, terminalID: String, model: AppModel) {
            self.view = view
            self.terminalID = terminalID
            self.model = model
            token = TerminalStreams.shared.attach(terminalID, sink: { [weak self] sequence, bytes in
                self?.receive(sequence, bytes)
            }, reset: { [weak self] in
                self?.restart()
            })
            // One sender for all keystrokes keeps them in the order they were typed.
            let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
            input = continuation
            Task {
                for await bytes in stream { await model.send(bytes, toTerminal: terminalID) }
            }
            // Sizes go out one at a time too, and only the latest waiting one: dragging a window goes
            // through many, and one sent earlier must never land last.
            let (resizes, sizer) = AsyncStream<(cols: Int, rows: Int)>.makeStream(bufferingPolicy: .bufferingNewest(1))
            sizes = sizer
            Task {
                for await size in resizes { await model.resize(terminal: terminalID, cols: size.cols, rows: size.rows) }
            }
        }

        /// Prints what the terminal printed so far, then the live chunks that came meanwhile.
        private func replay() {
            guard sized, !replaying, let model, let view else { return }
            replaying = true
            shown = -1
            let terminalID = terminalID
            Task {
                // The view went through a zero size while SwiftUI laid it out, which leaves the
                // emulator unable to draw until it is reset.
                view.feed(text: "\u{1B}c")
                if let (bytes, sequence) = await model.replay(terminal: terminalID) {
                    view.feed(byteArray: bytes[...])
                    shown = sequence
                } else {
                    shown = 0
                }
                for (sequence, bytes) in waiting where sequence > shown {
                    view.feed(byteArray: bytes[...])
                    shown = sequence
                }
                waiting.removeAll()
                replaying = false
            }
        }

        /// The stream broke, so live chunks may be missing: start over from the engine's copy.
        private func restart() {
            waiting.removeAll()
            replay()
        }

        func detach() {
            if let token { TerminalStreams.shared.detach(terminalID, token: token) }
            input?.finish()
            sizes?.finish()
        }

        private func receive(_ sequence: Int, _ bytes: [UInt8]) {
            guard shown >= 0 else {
                waiting.append((sequence, bytes))
                // A replay that never comes must not hold every chunk forever.
                if waiting.count > 4000 { waiting.removeFirst(waiting.count - 4000) }
                return
            }
            guard sequence > shown else { return }
            // A chunk went missing: the screen would be wrong from here on.
            guard sequence == shown + 1 else { return restart() }
            view?.feed(byteArray: bytes[...])
            shown = sequence
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            input?.yield(Array(data))
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            guard newCols >= 20, newRows >= 4 else { return }
            sizes?.yield((newCols, newRows))
            if !sized {
                sized = true
                replay()
            }
        }

        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        }
        func bell(source: TerminalView) { NSSound.beep() }
        func clipboardCopy(source: TerminalView, content: Data) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
