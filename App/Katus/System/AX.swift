import ApplicationServices

/// Accessibility reads. Without the permission they quietly return nil.
enum AX {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        // Value of kAXTrustedCheckOptionPrompt; the C global is not concurrency-safe to read.
        let key = "AXTrustedCheckOptionPrompt"
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func selectedText(pid: pid_t) -> String? {
        guard isTrusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let focused = element(attribute(app, kAXFocusedUIElementAttribute)),
              let text = attribute(focused, kAXSelectedTextAttribute) as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func focusedWindowTitle(pid: pid_t) -> String? {
        guard isTrusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)),
              let title = attribute(window, kAXTitleAttribute) as? String, !title.isEmpty else { return nil }
        return title
    }
}
