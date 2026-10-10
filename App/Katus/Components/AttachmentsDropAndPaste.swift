import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Files and images dropped on a composer, or pasted into it, become attachments.
struct AttachmentsDropAndPaste: ViewModifier {
    @Binding var attachments: [URL]
    /// The composer's text field. ⌘V there goes to the field itself, which pastes a copied file's name
    /// as text and nothing for an image, so the key is caught first when the clipboard holds either.
    var focused: FocusState<Bool>.Binding
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                load(providers)
                return true
            }
            .onPasteCommand(of: [.fileURL, .image], perform: load)
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    pasteKey(event) ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }

    private func pasteKey(_ event: NSEvent) -> Bool {
        guard focused.wrappedValue, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers == "v" else { return false }
        let pasted = PastedAttachments.read(.general)
        add(pasted)
        return !pasted.isEmpty
    }

    private func add(_ urls: [URL]) {
        attachments.append(contentsOf: urls.filter { !attachments.contains($0) })
    }

    private func load(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? item as? URL
                    guard let url else { return }
                    DispatchQueue.main.async { add([url]) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let image = data.flatMap(NSImage.init(data:)), let url = PastedAttachments.save(image) else { return }
                    DispatchQueue.main.async { add([url]) }
                }
            }
        }
    }
}

extension View {
    func attachmentsDropAndPaste(attachments: Binding<[URL]>, focused: FocusState<Bool>.Binding) -> some View {
        modifier(AttachmentsDropAndPaste(attachments: attachments, focused: focused))
    }
}
