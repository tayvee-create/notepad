# Notepad

A plain-text editor with a Markdown and HTML preview. The Mac app exists; an iPad and iPhone app is planned from the same project.

## Layout

- `Sources/NotepadCore`: everything not tied to one kind of device (encodings, line endings, formatting commands, Markdown to HTML, preview page server, table layout, line index, listing, searching and naming notes). It must build for macOS 13 and iOS 16. Where AppKit and UIKit differ, use `#if canImport(UIKit)` as `Platform.swift` does.
- `Sources/Notepad`: the Mac app (AppKit, some SwiftUI): windows, menus, toolbar, tabs, settings.
- `Tests/NotepadCoreTests`: how a note must behave on every device.
- `FEATURES.md`: what each version has.

## Rules

- Logic that another version would need goes in `NotepadCore`; each app holds only its own screens and system features.
- Update `FEATURES.md` in the same commit as any feature added, changed or removed, and the README's Features list for users.
- Never quietly change a file's contents: encodings and line endings are kept exactly, and display features (tables, invisibles, zoom) never edit the text.
- New core behaviour gets a test.

## Before committing

    swift test
    xcodebuild build -scheme NotepadCore -destination 'generic/platform=iOS Simulator'
    scripts/build-app.sh

Test runs of the app must not use the user's own notes, settings or clipboard: see Testing in the README. `scripts/build-app.sh --install` replaces the copy in /Applications.

The repository is public: no keys, certificates, personal paths or personal notes.
