# Contributing to Decant

Compatibility reports, documentation fixes and Swift changes are welcome. To report a Windows app, use the **App compatibility** issue form. Include the version, macOS release, CPU, Wine build and how far you got. Creating a DMG, launching the program and using its features are separate results.

## Build locally

Use macOS 14 or later with Swift 6 from Xcode 16 or later, or the matching Apple Command Line Tools. The source checkout includes empty resource folders. You can build and open the UI before adding Wine.

### Terminal

From the repository root, run the following commands.

```sh
make
open build/Decant.app
```

The Makefile builds for the current CPU, copies resources, applies a local ad-hoc signature and verifies it.

### Xcode

1. Open `Decant.xcodeproj`. Choose the **Decant** scheme and **My Mac**.
2. Check the deployment target is macOS 14.0 and the Swift language version is 6.
3. Under **Signing & Capabilities**, select **Sign to Run Locally**. Keep **App Sandbox** disabled. If present, remove the capability and check that `ENABLE_APP_SANDBOX` is `NO` for Debug and Release. The packager and its child processes need access to the selected files, staging directory and output location.
4. Under **Build Phases → Copy Bundle Resources**, check for `Decant.icns`, `wine_template` and `Fonts`. Keep the last two as folder references so their contents retain their layout.
5. Press **⌘R** to run the Debug build.

## Provide a Wine runtime

Packaging requires a relocatable macOS WoW64 runtime with an executable `bin/wine`. Keep `bin/`, `lib/`, `share/` and their relative symlinks together. Running the Intel runtime on Apple silicon requires Rosetta 2.

The reference build is `wine-stable-11.0_1-macos-x64.tar.xz` from [Gcenx macOS Wine builds 11.0_1](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.0_1). Its SHA-256 is `b50dc50ec7f41d58b115a6b685d4d1315ba3c797bd3aa0f49213f2703cb82388`. After extraction, the runtime is inside `Wine Stable.app/Contents/Resources/wine`.

- **External runtime.** Select the folder containing `bin/wine` in the Wine template picker. Decant remembers the path and uses it when a bundled runtime is unavailable.
- **Bundled runtime.** Copy the runtime into the empty template folder with `ditto`. Replace the source path below with your local path. When changing versions, move the previous runtime out first to avoid mixing files.

```sh
/usr/bin/ditto "/path/to/Wine Stable.app/Contents/Resources/wine" "Decant/Resources/wine_template"
"Decant/Resources/wine_template/bin/wine" --version
```

To test font injection, select a local `.ttf`, `.otf` or font directory in the advanced options. To bundle fonts, place them directly in `Decant/Resources/Fonts/`. Rebuild after changing resources. In Xcode, use **Product → Clean Build Folder** before running again.

## Test your change

Choose checks relevant to the change.

- **Single file.** Open a trusted EXE with **⌘O**. Check the name, bundle identifier and icon. An installer starts its setup wizard each time. For direct launch, use a portable app.
- **Folder.** Drop a folder containing DLLs and multiple EXEs. Select a nested executable and check that the packaged app keeps the directory layout and launches the selected file.
- **Packaging.** Check the six stages and live log. Try ULFO and UDZO. Cancel during compression using a disposable existing DMG as the destination and confirm its checksum stays the same.
- **Output.** Mount a completed DMG, check its Applications link and verify the app with `codesign --verify --deep --strict "/path/to/Example.app"`. Use a fresh bundle identifier to test first launch. Wine creates the prefix in `~/Library/Application Support/<BundleIdentifier>`.

## Submit a pull request

Fork the repository, create a focused branch and describe what changed, how to reproduce it and which checks passed. Include a screenshot for visible UI changes. Review the staged files for build products, Wine binaries, fonts and Windows payloads. Keep those local, preserve the resource folder placeholders and redact personal paths from screenshots and logs.
