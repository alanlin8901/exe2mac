import AppKit
import Observation
import UniformTypeIdentifiers

private actor SourceReader {
    func scan(_ url: URL) throws -> ProgramSource {
        try ProgramSource.scan(url)
    }

    func preview(_ executable: URL, custom: URL?) -> Data? {
        PEIconExtractor.imageData(executable: executable, customIcon: custom)
    }

    func template(savedPath: String) -> URL? {
        if let bundled = Bundle.main.resourceURL?.appending(path: "wine_template"),
           FileManager.default.isExecutableFile(atPath: bundled.appending(path: "bin/wine").path) {
            return bundled
        }
        return savedPath.isEmpty ? nil : URL(fileURLWithPath: savedPath, isDirectory: true)
    }
}

@MainActor @Observable
final class ConverterViewModel {
    struct LogLine: Identifiable {
        let id: Int
        let text: String
    }

    private(set) var source: ProgramSource?
    private(set) var entry = ""
    private(set) var preview: NSImage?
    private(set) var customIcon: URL?
    var name = "" {
        didSet {
            if !identifierEdited { identifier = BuildConfig.suggestedIdentifier(for: name) }
        }
    }
    private(set) var identifier = ""
    var wineTemplate: URL?
    var disableDownloads = true
    var includeFonts = true
    var fontLocation: URL?
    var compression = Compression.ulfo

    private(set) var scanning = false
    private(set) var step: BuildStep?
    private(set) var cancelling = false
    private(set) var cancelled = false
    private(set) var output: URL?
    private(set) var errorMessage: String?
    private(set) var log: [LogLine] = []
    var logExpanded = false
    private(set) var buildTask: Task<Void, Never>?

    private let reader = SourceReader()
    private let builder = DMGBuilder()
    @ObservationIgnored private var identifierEdited = false
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var nextLine = 0

    var building: Bool { buildTask != nil }
    var validationMessage: String? {
        guard source != nil else { return nil }
        return BuildConfig.validationMessage(name: name, identifier: identifier)
    }
    var ready: Bool {
        !scanning && !building && source != nil && !entry.isEmpty && wineTemplate != nil && validationMessage == nil
    }

    func loadTemplate(savedPath: String) async {
        let detected = await reader.template(savedPath: savedPath)
        if wineTemplate == nil { wineTemplate = detected }
    }

    func editIdentifier(_ text: String) {
        identifier = text
        identifierEdited = text != BuildConfig.suggestedIdentifier(for: name)
    }

    func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data, .folder]
        panel.prompt = "Choose Source"
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.selectSource(url) }
        }
    }

    func acceptDrop(_ urls: [URL]) -> Bool {
        guard !building else { return false }
        guard urls.count == 1, let url = urls.first, url.isFileURL else {
            errorMessage = "Drop a single .exe file or a single program folder at a time."
            return false
        }
        selectSource(url)
        return true
    }

    func selectSource(_ url: URL) {
        guard !building else { return }
        readTask?.cancel()
        resetResult()
        scanning = true
        readTask = Task {
            do {
                let selection = try await reader.scan(url)
                try Task.checkCancellation()
                source = selection
                scanning = false
                customIcon = nil
                if let first = selection.entries.first { selectEntry(first) }
            } catch {
                guard !Task.isCancelled else { return }
                scanning = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func selectEntry(_ path: String) {
        guard let source, source.entries.contains(path), !building else { return }
        entry = path
        identifierEdited = false
        name = source.executable(path).deletingPathExtension().lastPathComponent
        resetResult()
        refreshIcon(customIcon)
    }

    func chooseIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .icns]
        panel.prompt = "Use Icon"
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.refreshIcon(url) }
        }
    }

    func refreshIcon(_ custom: URL?) {
        guard !building, !scanning, let executable = source?.executable(entry) else { return }
        readTask?.cancel()
        customIcon = custom
        preview = nil
        resetResult()
        readTask = Task {
            let data = await reader.preview(executable, custom: custom)
            guard !Task.isCancelled else { return }
            preview = data.flatMap(NSImage.init(data:))
            if preview == nil, custom != nil {
                errorMessage = "Unable to read this icon. Please select a valid PNG or ICNS file."
            }
        }
    }

    func save() {
        guard ready else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "dmg") ?? .diskImage]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(name).dmg"
        panel.prompt = "Package"
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.build(to: url) }
        }
    }

    func build(to destination: URL) {
        guard ready, let source, let wineTemplate else { return }
        let config = BuildConfig(
            source: source, entry: entry, name: name, identifier: identifier, wineTemplate: wineTemplate,
            customIcon: customIcon, disableDownloads: disableDownloads, includeFonts: includeFonts,
            fontLocation: fontLocation, compression: compression, output: destination
        )
        readTask?.cancel()
        resetResult()
        log.removeAll(keepingCapacity: true)
        step = .prepare
        buildTask = Task {
            // Both pipe readers and the builder write to one ordered stream. Only the consumer touches UI state.
            let (events, continuation) = AsyncStream.makeStream(of: BuildEvent.self)
            let consumer = Task {
                for await event in events { receive(event) }
            }
            let result: Result<Void, Error>
            do {
                try await builder.build(config) { continuation.yield($0) }
                result = .success(())
            } catch {
                result = .failure(error)
            }
            continuation.finish()
            await consumer.value
            switch result {
            case .success:
                append("Packaging complete")
                output = destination
            case .failure(let error) where error is CancellationError || Task.isCancelled:
                cancelled = true
                append("Packaging cancelled")
            case .failure(let error):
                errorMessage = error.localizedDescription
                append("Error: \(error.localizedDescription)")
                logExpanded = true
            }
            step = nil
            cancelling = false
            buildTask = nil
        }
    }

    func cancel() {
        guard let buildTask else { return }
        cancelling = true
        buildTask.cancel()
    }

    func resetResult() {
        errorMessage = nil
        output = nil
        cancelled = false
    }

    private func receive(_ event: BuildEvent) {
        switch event {
        case .step(let current):
            step = current
            append("[\(current.rawValue)/\(BuildStep.allCases.count)] \(current.title)")
        case .log(let line):
            append(line)
        }
    }

    private func append(_ line: String) {
        if log.count >= 2_000 { log.removeFirst(200) }
        log.append(LogLine(id: nextLine, text: line))
        nextLine += 1
    }
}
