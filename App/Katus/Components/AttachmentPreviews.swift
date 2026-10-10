import QuickLook
import SwiftUI

/// The files sent with a message, in the timeline: images as pictures, other files by name. A click
/// opens the file in Quick Look.
struct AttachmentPreviews: View {
    let files: [URL]
    @State private var previewing: URL?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(files, id: \.self) { file in
                    Button { previewing = file } label: { AttachmentPreview(file: file) }
                        .buttonStyle(.plain)
                        .help(file.path)
                        .accessibilityLabel("Open \(file.lastPathComponent)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .quickLookPreview($previewing, in: files)
    }
}

private struct AttachmentPreview: View {
    let file: URL
    @State private var image: CGImage?
    @State private var missing = false

    var body: some View {
        if let image {
            Image(decorative: image, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 240, maxHeight: 180, alignment: .leading)
                .clipShape(.rect(cornerRadius: 8))
        } else {
            Label(file.lastPathComponent, systemImage: missing ? "questionmark.folder" : "doc")
                .font(.callout)
                .foregroundStyle(missing ? .secondary : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
                .task(id: file) {
                    missing = !FileManager.default.fileExists(atPath: file.path)
                    image = await Thumbnail.image(of: file, maxPixels: 480)
                }
        }
    }
}
