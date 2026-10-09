import AppKit

/// Backs the "Send to Katus" item of the Services menu.
final class ServiceProvider: NSObject {
    var onText: ((String) -> Void)?

    @objc func sendToKatus(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        onText?(text)
    }
}
