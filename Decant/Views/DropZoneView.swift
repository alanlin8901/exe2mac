import SwiftUI

struct DropZoneView: View {
    let model: ConverterViewModel
    @ViewState private var targeted = false
    @ViewState private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            if model.scanning {
                ProgressView("Scanning for executables…").controlSize(.small)
            } else if let source = model.source {
                selected(source)
            } else {
                Button(action: model.chooseSource) {
                    VStack(spacing: 4) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 72, height: 72)
                            .accessibilityHidden(true)
                        Text("Drop an .exe file or program folder")
                            .font(.system(size: 16, weight: .semibold))
                        Text("or click to choose a source")
                            .foregroundStyle(Color.accentColor)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: model.source == nil ? 158 : 106)
        .background(shape.fill(Color.accentColor.opacity(targeted ? 0.16 : hovered ? 0.09 : 0.045)))
        .overlay {
            shape.strokeBorder(
                Color.accentColor.opacity(targeted ? 1 : 0.48),
                style: StrokeStyle(lineWidth: targeted ? 2 : 1.3, lineCap: .round, dash: [6, 5])
            )
            .allowsHitTesting(false)
        }
        .contentShape(shape)
        .onHover { hovered = $0 }
        .dropDestination(for: URL.self) { urls, _ in
            model.acceptDrop(urls)
        } isTargeted: { targeted = $0 }
        .animation(.easeInOut(duration: 0.15), value: targeted)
        .animation(.easeInOut(duration: 0.15), value: hovered)
    }

    private func selected(_ source: ProgramSource) -> some View {
        HStack(spacing: 18) {
            Button(action: model.chooseIcon) {
                Image(nsImage: model.preview ?? NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 66, height: 66)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .font(.title2)
                            .background(Circle().fill(.white))
                            .shadow(radius: 1)
                    }
            }
            .buttonStyle(.plain)
            .help("Choose a PNG or ICNS icon")
            .accessibilityLabel("Change App Icon")
            .contextMenu {
                Button("Choose Icon…", action: model.chooseIcon)
                Button("Restore Original Icon") { model.refreshIcon(nil) }
                    .disabled(model.customIcon == nil)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(source.url.lastPathComponent)
                    .font(.system(size: 15, weight: .semibold))
                Text(source.url.deletingLastPathComponent().path)
                    .foregroundStyle(.secondary)
                    .help(source.url.path)
                if let icon = model.customIcon {
                    Button("Restore Original Icon") { model.refreshIcon(nil) }
                        .buttonStyle(.link)
                        .help(icon.path)
                } else {
                    Text("Click icon to change").foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .font(.callout)
            Spacer(minLength: 0)
            Button("Change…", action: model.chooseSource)
        }
        .padding(.horizontal, 22)
    }
}
