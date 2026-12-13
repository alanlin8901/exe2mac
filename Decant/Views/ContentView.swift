import SwiftUI
import UniformTypeIdentifiers

// Resolve the property wrapper explicitly on SDKs that also offer a @State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

struct ContentView: View {
    @Bindable var model: ConverterViewModel
    @AppStorage("wineTemplatePath") private var savedTemplate = ""
    @ViewState private var showAdvanced = false
    @ViewState private var contentHeight: CGFloat = 460

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DropZoneView(model: model)
                    .disabled(model.building)
                settings
                    .disabled(model.building || model.scanning)
                feedback
                controls
                if model.logExpanded {
                    LogConsoleView(lines: model.log)
                }
            }
            .padding(22)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = ceil($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 640, height: min(contentHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 70))
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await model.loadTemplate(savedPath: savedTemplate) }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                if let source = model.source, source.isFolder {
                    Picker("Main Executable", selection: Binding(get: { model.entry }, set: model.selectEntry)) {
                        ForEach(source.entries, id: \.self) { path in
                            Text(verbatim: path).tag(path)
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.entry)
                }
                TextField("App Name", text: $model.name, prompt: Text("Defaults to executable name"))
                    .disabled(model.source == nil)
                TextField("Bundle Identifier",
                          text: Binding(get: { model.identifier }, set: model.editIdentifier),
                          prompt: Text("com.decant.app"))
                    .disabled(model.source == nil)
                LabeledContent("Wine Template") {
                    HStack {
                        if let url = model.wineTemplate {
                            let bundled = url.deletingLastPathComponent().standardizedFileURL == Bundle.main.resourceURL?.standardizedFileURL
                            Label(bundled ? "Bundled wine_template" : url.path, systemImage: "folder.fill")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(url.path)
                        } else {
                            Text("Select a wine_template folder").foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Choose…", action: chooseTemplate)
                    }
                }
            }
            .formStyle(.columns)
            .textFieldStyle(.roundedBorder)
            Divider()
            DisclosureGroup(isExpanded: $showAdvanced) {
                advanced.padding(.top, 12)
            } label: {
                Text("Advanced Options").fontWeight(.medium)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.quaternary, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Disable Mono / Gecko first-run download prompts", isOn: $model.disableDownloads)
            HStack {
                Toggle("Include custom fonts", isOn: $model.includeFonts)
                Spacer()
                if model.includeFonts {
                    if let url = model.fontLocation {
                        Text(url.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle).help(url.path)
                        Button { model.fontLocation = nil } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reset to bundled fonts")
                    } else {
                        Text("Use bundled fonts").foregroundStyle(.secondary)
                    }
                    Button("Choose…", action: chooseFonts)
                }
            }
            HStack {
                Text("DMG Compression")
                Spacer()
                Picker("DMG Compression", selection: $model.compression) {
                    ForEach(Compression.allCases, id: \.self) { format in
                        Text(format.label).tag(format)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .toggleStyle(.checkbox)
    }

    @ViewBuilder private var feedback: some View {
        if let step = model.step {
            VStack(spacing: 9) {
                HStack {
                    Text(model.cancelling ? "Cancelling and cleaning up temporary files…" : step.title)
                    Spacer()
                    Text("Step \(step.rawValue) / \(BuildStep.allCases.count)")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                HStack(spacing: 5) {
                    ForEach(BuildStep.allCases, id: \.rawValue) { stage in
                        Capsule()
                            .fill(stage.rawValue <= step.rawValue ? Color.accentColor : Color.secondary.opacity(0.2))
                            .frame(height: 5)
                    }
                }
                .accessibilityHidden(true)
            }
        } else if let message = model.errorMessage ?? model.validationMessage {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.primary, .orange)
                .textSelection(.enabled)
        } else if let result = model.output {
            HStack {
                Label(result.lastPathComponent, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.primary, .green)
                    .lineLimit(1).truncationMode(.middle).help(result.path)
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([result])
                }
            }
        } else if model.cancelled {
            Text("Packaging cancelled").foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                model.logExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.logExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 10)
                    Label("Build Log", systemImage: "terminal")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Spacer()
            if model.building {
                ProgressView().controlSize(.small)
                Button("Cancel", role: .cancel, action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.cancelling)
                    .controlSize(.large)
            } else {
                Button(action: model.save) {
                    Label("Package as .dmg", systemImage: "externaldrive.badge.plus")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.ready)
            }
        }
    }

    private func chooseTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Template"
        panel.message = "Select a WoW64 Wine folder containing bin/wine."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            savedTemplate = url.path
            model.wineTemplate = url
            model.resetResult()
        }
    }

    private func chooseFonts() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowedContentTypes = ["ttf", "otf"].compactMap { UTType(filenameExtension: $0) } + [.folder]
        panel.message = "Select a .ttf or .otf font file, or a folder containing fonts."
        panel.prompt = "Use Fonts"
        panel.begin { response in
            if response == .OK, let url = panel.url { model.fontLocation = url }
        }
    }
}
