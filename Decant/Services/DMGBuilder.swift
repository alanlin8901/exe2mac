import Foundation

actor DMGBuilder {
    private let files = FileManager.default
    private let resources: URL

    init(resources: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL) {
        self.resources = resources
    }

    func build(_ config: BuildConfig, onEvent: @escaping @Sendable (BuildEvent) -> Void) async throws {
        let log: @Sendable (String) -> Void = { onEvent(.log($0)) }
        func begin(_ step: BuildStep) throws {
            try Task.checkCancellation()
            onEvent(.step(step))
        }

        try begin(.prepare)
        let work = files.temporaryDirectory.appending(path: "decant-\(UUID().uuidString)", directoryHint: .isDirectory)
        try validate(config, work: work)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        defer { clean(work, log: log) }

        let staging = work.appending(path: "dmg_staging", directoryHint: .isDirectory)
        let app = staging.appending(component: "\(config.name).app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let macOS = contents.appending(path: "MacOS", directoryHint: .isDirectory)
        let assets = contents.appending(path: "Resources", directoryHint: .isDirectory)
        let wine = contents.appending(path: "SharedSupport/wine", directoryHint: .isDirectory)
        let payload = contents.appending(path: "SharedSupport/app_payload", directoryHint: .isDirectory)
        for folder in [macOS, assets, wine, payload] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        try begin(.copy)
        try await copy(config.wineTemplate.resolvingSymlinksInPath(), to: wine, log: log)
        try Task.checkCancellation()
        try checkRuntime(wine)
        let executable = payload.appending(path: config.entry, directoryHint: .notDirectory)
        if config.source.isFolder {
            try await copy(config.source.url, to: payload, log: log)
        } else {
            log("Copying \(config.entry)")
            try files.copyItem(at: config.source.url, to: executable)
        }
        guard contains(executable, in: payload), try executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw BuildError.invalidInput("Main executable not found after copying. Please reselect the source.") }
        if config.includeFonts {
            try installFonts(from: config.fontLocation, into: wine, log: log)
        }

        try begin(.icon)
        let fallback = try Data(contentsOf: resources.appending(path: "Decant.icns"))
        try await PEIconExtractor.writeIcon(
            executable: executable, customIcon: config.customIcon, fallback: fallback,
            temporaryDirectory: work, destination: assets.appending(path: "AppIcon.icns"), log: log
        )

        try begin(.launcher)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let info = AppInfo(CFBundleName: config.name, CFBundleDisplayName: config.name,
                           CFBundleIdentifier: config.identifier)
        try encoder.encode(info).write(to: contents.appending(path: "Info.plist"))
        let launcher = macOS.appending(path: "launcher")
        try Self.launcher(config).write(to: launcher, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        try begin(.sign)
        try await ProcessRunner.run(
            "/usr/bin/codesign", arguments: ["--force", "--deep", "--sign", "-", app.path], log: log
        )

        try begin(.image)
        try files.createSymbolicLink(atPath: staging.appending(path: "Applications").path,
                                     withDestinationPath: "/Applications")
        // Keep the old image intact until hdiutil succeeds. A sibling directory ensures same-volume rename.
        let parent = config.output.deletingLastPathComponent()
        let scratch = parent.appending(path: ".decant-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { clean(scratch, log: log) }
        let image = scratch.appending(path: "image.dmg")
        try await ProcessRunner.run(
            "/usr/bin/hdiutil",
            arguments: ["create", "-volname", config.name, "-srcfolder", staging.path,
                        "-ov", "-format", config.compression.rawValue, image.path],
            log: log
        )
        try Task.checkCancellation()
        guard rename(image.path, config.output.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        log("Saved \(config.output.path)")
    }

    private func clean(_ directory: URL, log: @Sendable (String) -> Void) {
        do {
            try files.removeItem(at: directory)
        } catch {
            log("Failed to remove temporary directory: \(directory.path) · \(error.localizedDescription)")
        }
    }

    private func contains(_ file: URL, in root: URL) -> Bool {
        file.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(
            with: root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        )
    }

    private func checkRuntime(_ root: URL) throws {
        let wine = root.appending(path: "bin/wine")
        guard files.isExecutableFile(atPath: wine.path), contains(wine, in: root),
              try wine.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw BuildError.invalidInput("Wine template must contain an executable bin/wine whose target stays inside the template.") }
    }

    private func validate(_ config: BuildConfig, work: URL) throws {
        if let message = BuildConfig.validationMessage(name: config.name, identifier: config.identifier) {
            throw BuildError.invalidInput(message)
        }
        let parts = config.entry.components(separatedBy: "/")
        guard config.source.entries.contains(config.entry),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              config.entry.lowercased().hasSuffix(".exe"),
              config.output.isFileURL, config.output.pathExtension.lowercased() == "dmg" else {
            throw BuildError.invalidInput("Check the main executable and output filename.")
        }
        try checkRuntime(config.wineTemplate)
        if contains(work, in: config.wineTemplate) || (config.source.isFolder && contains(work, in: config.source.url)) {
            throw BuildError.invalidInput("Select a smaller source folder that does not contain the temporary working directory.")
        }
    }

    private func copy(_ source: URL, to destination: URL, log: @escaping @Sendable (String) -> Void) async throws {
        try await ProcessRunner.run("/usr/bin/ditto", arguments: [source.path, destination.path], log: log)
    }

    private func installFonts(from location: URL?, into wine: URL, log: @Sendable (String) -> Void) throws {
        func fonts(at url: URL) throws -> [URL] {
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            let items = isDirectory ? try files.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
            ) : [url]
            return try items.filter {
                guard ["ttf", "otf"].contains($0.pathExtension.lowercased()) else { return false }
                return try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            }
        }

        var sources: [URL]
        if let location {
            sources = try fonts(at: location)
        } else {
            sources = try fonts(at: resources)
            let bundled = resources.appending(path: "Fonts")
            if files.fileExists(atPath: bundled.path) { sources += try fonts(at: bundled) }
        }
        guard !sources.isEmpty else {
            log("No .ttf or .otf fonts found; skipping font injection.")
            return
        }

        var destination = wine
        for component in ["share", "wine", "fonts"] {
            destination.appendPathComponent(component, isDirectory: true)
            if (try? files.destinationOfSymbolicLink(atPath: destination.path)) != nil {
                throw BuildError.invalidInput("Wine's fonts directory contains a symbolic link. Use a real directory instead.")
            }
            try files.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        for font in sources {
            try Task.checkCancellation()
            let target = destination.appending(component: font.lastPathComponent)
            if files.fileExists(atPath: target.path) {
                log("Skipping existing font \(font.lastPathComponent)")
                continue
            }
            try files.copyItem(at: font, to: target)
            log("Added font \(font.lastPathComponent)")
        }
    }

    private static func launcher(_ config: BuildConfig) -> String {
        // Escape every special character inside the double-quoted Bash argument.
        let entry = config.entry
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "\u{60}", with: "\\\u{60}")
        let overrides = config.disableDownloads ? #"export WINEDLLOVERRIDES="mscoree,mshtml=""# : ""
        return #"""
        #!/bin/bash
        set -e
        if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)" == 1 ]] && ! /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
            /usr/bin/osascript -e 'display alert "Rosetta 2 Required" message "Run the following command in Terminal, then reopen this app after installation completes." & return & return & "softwareupdate --install-rosetta" as warning'
            exit 1
        fi

        CONTENTS="$(cd -P "$(/usr/bin/dirname "$0")/.." && pwd)"
        WINE_BIN="$CONTENTS/SharedSupport/wine/bin"
        PAYLOAD_DIR="$CONTENTS/SharedSupport/app_payload"
        export PATH="$WINE_BIN:$PATH"
        export WINEPREFIX="$HOME/Library/Application Support/\#(config.identifier)"
        export WINEDEBUG=-all
        export LANG="en_US.UTF-8"
        \#(overrides)
        /bin/mkdir -p "$WINEPREFIX"
        cd "$PAYLOAD_DIR"
        exec "$WINE_BIN/wine" "$PAYLOAD_DIR/\#(entry)" "$@"

        """#
    }
}

private struct AppInfo: Encodable {
    let CFBundleName: String
    let CFBundleDisplayName: String
    let CFBundleIdentifier: String
    let CFBundleExecutable = "launcher"
    let CFBundleIconFile = "AppIcon"
    let CFBundlePackageType = "APPL"
    let CFBundleVersion = "1"
    let CFBundleShortVersionString = "1.0"
    let CFBundleInfoDictionaryVersion = "6.0"
    let NSHighResolutionCapable = true
}
