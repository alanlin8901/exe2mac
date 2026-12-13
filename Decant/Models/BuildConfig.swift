import Foundation

struct ProgramSource: Sendable {
    let url: URL
    let isFolder: Bool
    /// Paths relative to app_payload, including the file name for a single-file source.
    let entries: [String]

    func executable(_ entry: String) -> URL {
        isFolder ? url.appendingPathComponent(entry) : url
    }

    static func scan(_ input: URL) throws -> ProgramSource {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let values = try url.resourceValues(forKeys: keys)
        if values.isRegularFile == true, url.pathExtension.lowercased() == "exe" {
            return ProgramSource(url: url, isFolder: false, entries: [url.lastPathComponent])
        }
        guard values.isDirectory == true, url.path != "/" else {
            throw BuildError.invalidInput("Please select an .exe file or a program folder containing an .exe.")
        }

        var scanError: Error?
        guard let files = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                scanError = error
                return false
            }
        ) else { throw BuildError.invalidInput("Unable to open folder. Please check read permissions.") }

        var entries: [String] = []
        for case let file as URL in files {
            try Task.checkCancellation()
            guard file.pathExtension.lowercased() == "exe" else { continue }
            let info = try file.resourceValues(forKeys: keys)
            if info.isRegularFile == true, info.isSymbolicLink != true {
                // The enumerator can expand aliases such as /tmp to /private/tmp.
                entries.append(file.pathComponents.suffix(files.level).joined(separator: "/"))
            }
        }
        if let scanError { throw scanError }
        guard !entries.isEmpty else { throw BuildError.invalidInput("No .exe files found in the selected folder.") }
        entries.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return ProgramSource(url: url, isFolder: true, entries: entries)
    }
}

enum Compression: String, CaseIterable, Sendable {
    case ulfo = "ULFO"
    case udzo = "UDZO"

    var label: String {
        switch self {
        case .ulfo: "ULFO (LZFSE, smallest size)"
        case .udzo: "UDZO (older macOS compatibility)"
        }
    }
}

struct BuildConfig: Sendable {
    let source: ProgramSource
    let entry: String
    let name: String
    let identifier: String
    let wineTemplate: URL
    let customIcon: URL?
    let disableDownloads: Bool
    let includeFonts: Bool
    let fontLocation: URL?
    let compression: Compression
    let output: URL

    static func suggestedIdentifier(for name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let ascii = latin.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        let slug = ascii.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "com.decant." + (slug.isEmpty ? "app" : String(slug.prefix(200)))
    }

    static func validationMessage(name: String, identifier: String) -> String? {
        let forbidden = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        if name.isEmpty || name.hasPrefix(".") || name.rangeOfCharacter(from: forbidden) != nil
            || name != name.trimmingCharacters(in: .whitespaces) || name.utf8.count > 251 {
            return "Enter a valid app name without leading dots, leading/trailing spaces, slashes, or colons."
        }
        let parts = identifier.components(separatedBy: ".")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
        if parts.count < 2 || parts.contains(where: \.isEmpty) || identifier.utf8.count > 255
            || identifier.rangeOfCharacter(from: allowed.inverted) != nil {
            return "Bundle Identifier segments must use letters, numbers, or hyphens, separated by periods."
        }
        return nil
    }
}

enum BuildStep: Int, CaseIterable, Sendable {
    case prepare = 1, copy, icon, launcher, sign, image

    var title: String {
        switch self {
        case .prepare: "Preparing app bundle"
        case .copy: "Copying program and Wine runtime"
        case .icon: "Generating app icon"
        case .launcher: "Writing configuration and launcher"
        case .sign: "Signing application"
        case .image: "Compressing disk image"
        }
    }
}

enum BuildEvent: Sendable {
    case step(BuildStep)
    case log(String)
}

enum BuildError: LocalizedError {
    case invalidInput(String)
    case commandFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): message
        case .commandFailed(let command, let code):
            "\(command) failed (exit code \(code)). Check the build log for details."
        }
    }
}
