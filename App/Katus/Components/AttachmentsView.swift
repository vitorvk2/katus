import AppKit
import ImageIO
import SwiftUI

/// The files attached to a message before it is sent, each with a thumbnail and a button to take it out.
struct AttachmentsView: View {
    @Binding var attachments: [URL]

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(attachments, id: \.self) { url in
                        AttachmentChip(url: url) { attachments.removeAll { $0 == url } }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 50)
            .padding(.bottom, 4)
        }
    }
}

private struct AttachmentChip: View {
    let url: URL
    let remove: () -> Void
    @State private var thumbnail: CGImage?

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "doc.fill").font(.title2)
                }
            }
            .frame(width: 40, height: 40)
            .background(.secondary.opacity(0.1))
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityHidden(true)
            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 100, alignment: .leading)
                .help(url.path)
            Button("Remove \(url.lastPathComponent)", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .padding(.trailing, 4)
        }
        .padding(4)
        .background(.secondary.opacity(0.1), in: .rect(cornerRadius: 8))
        // Decoded once and small: a whole photo decoded again on every keystroke slows typing down.
        .task(id: url) { thumbnail = await Self.thumbnail(of: url) }
    }

    private nonisolated static func thumbnail(of url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 120,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
