import SwiftTerm
import SwiftUI

/// An agent run's transcript in a terminal view. The agent runs headless, so the view only shows;
/// messages for the agent go through the tile's field instead.
struct TranscriptTerminal: NSViewRepresentable {
    let transcript: String

    func makeNSView(context: Context) -> TerminalView {
        let view = TerminalSurface.make()
        view.terminalDelegate = context.coordinator
        context.coordinator.transcript = transcript
        return view
    }

    func updateNSView(_ view: TerminalView, context: Context) {
        context.coordinator.transcript = transcript
        context.coordinator.feed(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate {
        var transcript = ""
        /// UTF-8 bytes of the transcript already on screen.
        private var fed = 0
        /// The width the transcript was laid out at. A terminal never rewraps what it printed,
        /// so a new width replays the whole transcript, once the width settles.
        private var width = 0
        private var relayout: DispatchWorkItem?

        /// Feeds what was added since the last update, once the view is wide enough to lay it out.
        func feed(_ view: TerminalView) {
            let cols = view.getTerminal().cols
            guard cols >= 20 else { return }
            let utf8 = transcript.utf8
            if width == 0 || utf8.count < fed {
                replay(view)
                return
            }
            if cols != width {
                // Dragging a window goes through many widths; only the last one is laid out.
                relayout?.cancel()
                let work = DispatchWorkItem { [weak self, weak view] in
                    guard let self, let view else { return }
                    self.replay(view)
                }
                relayout = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
                return
            }
            guard utf8.count > fed else { return }
            view.feed(byteArray: ArraySlice(utf8.dropFirst(fed)))
            fed = utf8.count
        }

        /// Prints the whole transcript again at the view's width.
        private func replay(_ view: TerminalView) {
            relayout = nil
            let cols = view.getTerminal().cols
            guard cols >= 20 else { return }
            // Clear screen and scrollback, then hide the cursor: nobody types into a transcript.
            view.feed(text: "\u{1B}[0m\u{1B}[2J\u{1B}[3J\u{1B}[H\u{1B}[?25l")
            let utf8 = transcript.utf8
            view.feed(byteArray: ArraySlice(utf8))
            fed = utf8.count
            width = cols
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            feed(source)
        }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        }
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
