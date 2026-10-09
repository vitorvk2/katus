import AppKit

/// Borderless panels refuse key status by default; the quick panel needs it for typing.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
