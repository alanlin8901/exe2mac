# Decant

Turn a Windows utility into a macOS app you can drag into Applications. Drop in a single `.exe` or a folder with DLLs, choose the entry point, and export a DMG. Each app carries its own copy of the Wine runtime you select.

<img src="docs/screenshot.png" width="684" alt="Decant packaging a sample folder with a selected executable and six-stage progress indicator">

**macOS 14+** · [Download source](https://github.com/alanlin8901/decant/archive/refs/heads/main.zip)

## Get started

Build Decant with Swift 6 using Xcode 16+ or the corresponding Apple Command Line Tools. Run these commands in the extracted source folder.

```sh
make
open build/Decant.app
```

1. **Choose Wine.** Download a relocatable macOS WoW64 build. With the [tested Wine 11.0_1 build](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.0_1), extract the archive and select `Wine Stable.app/Contents/Resources/wine` under **Wine Template**. Press **⌘⇧G** in the picker to enter a path inside an app bundle. The source archive contains an empty template folder. [Wine setup and checksum](CONTRIBUTING.md#provide-a-wine-runtime)
2. **Drop in a program.** For a portable app, drop its entire folder so DLLs and data files travel with it. Choose the main program under **Main Executable**. Selecting a setup executable launches the installer each time you open the resulting app.
3. **Check the app name and icon.** Decant extracts the largest usable icon from the EXE. Click the preview to choose a PNG or ICNS instead. Use a distinct bundle identifier for each program to keep its Wine data separate.
4. **Click Package as .dmg** and choose where to save. Mount the finished image and drag the app into Applications. On Apple silicon, the packaged launcher checks for Rosetta 2 before starting Intel Wine.

## Packaging options

- **Advanced Options** controls Mono and Gecko download prompts, optional custom fonts (`.ttf` or `.otf`), and ULFO (LZFSE) or UDZO compression.
- **Build Log** shows tool output during all six stages. Cancelling removes the staging files. An existing destination is replaced only after the new image is ready.
- Each app stores its Wine prefix in `~/Library/Application Support/<BundleIdentifier>`. Including a full runtime can add hundreds of megabytes to a DMG.

## Compatibility

| Windows program | Input | Test environment | Observed result |
| --- | --- | --- | --- |
| Notepad++ 8.9.9.1 x64 | Installer EXE | Apple silicon, Wine 11.0_1 | DMG verified, prefix created, installer process started. Installation and editor use remain untested. |

For direct launch of Notepad++, use a portable folder and choose `notepad++.exe`. Compatibility depends on the program and Wine build. The packager uses local ad-hoc signing. Apps shared between Macs may trigger Gatekeeper prompts.

[Report an app that works or fails](https://github.com/alanlin8901/decant/issues/new?template=app_compatibility.yml) · [Report a bug](https://github.com/alanlin8901/decant/issues/new?template=bug_report.yml) · [Request a feature](https://github.com/alanlin8901/decant/issues/new?template=feature_request.yml)

## Contributing

The app uses Swift Concurrency and the macOS tools `ditto`, `iconutil`, `codesign` and `hdiutil`. Help test macOS 14, improve runtime setup or add language support. [Build and test guide](CONTRIBUTING.md) · [Open issues](https://github.com/alanlin8901/decant/issues)

## License

Decant is distributed under the [MIT License](LICENSE). Wine is a separate runtime under [LGPL-2.1-or-later](https://github.com/wine-mirror/wine/blob/wine-11.0/LICENSE). Thanks to [Gcenx](https://github.com/Gcenx/macOS_Wine_builds) for the macOS builds. Check the terms for your runtime, Windows program and fonts before sharing a generated app.
