# Notepad features

One list for every version of Notepad, so they stay in step. Update it in the same commit as the feature.

- **Done**: works in the released or current code
- **Core**: the shared logic is ready in `NotepadCore`; that version still needs its own screens
- **Planned**: wanted, not started
- **n/a**: doesn't make sense there (the reason is in the notes)

The iPad and iPhone app is a first, basic version, not released yet. How each feature behaves in detail is in the [README](README.md#features).

| Feature | Mac | iPad | iPhone | Notes |
|---|---|---|---|---|
| Open, edit and save text files | Done | Done | Done | iOS: the text files in the notes folder |
| Encodings and line endings kept exactly | Done | Done | Done | A file must save back byte for byte |
| Choose a file's encoding or line ending | Done | Planned | Planned | iOS offers UTF-8 only when some text won't fit the file's encoding |
| Markdown preview | Done | Done | Done | iPhone: text or preview, one at a time |
| HTML preview | Done | Done | Done | Page scripts off; files only from the page's own folder |
| Formatting commands and toolbar | Done | Core | Core | |
| Copy as Rich Text | Done | Core | Core | Copying itself is separate on each |
| Line Up Tables | Done | Core | Core | Display only: the text never changes |
| Notes list with first lines | Done | Done | Done | iPhone: the opening screen |
| Search all notes | Done | Done | Done | Ignores capitals and accents |
| Delete a note | Done | Done | Done | Mac: right-click, to the Trash. iOS: swipe left, to Recently Deleted in Files |
| Rename, duplicate a note | Done | Core | Core | |
| Autosave, new notes named from first line | Done | Done | Done | iOS: always on |
| Reload when another app changes a file | Done | Done | Done | Asks first if you have unsaved changes |
| iCloud Drive notes folder | Done | Done | Done | iOS: you choose the folder once. Not yet tried on a real device with iCloud |
| Unsaved text survives a crash or forced quit | Done | Done | Done | Kept on the device until the file is saved |
| Tabs that come back | Done | Planned | n/a | iPhone shows one note at a time |
| Zoom | Done | Planned | Planned | |
| Follows Light and Dark Mode | Done | Done | Done | |
| Choose Light, Dark or Auto in the app | Done | Planned | Planned | |
| Status bar: line, column, counts | Done | Core | Core | |
| Line numbers | Done | Core | Planned | |
| Show invisibles | Done | Planned | Planned | |
| Find and replace, Go To Line | Done | Planned | Planned | |
| Spell check and auto-correct switches | Done | Planned | Planned | |
| Choose the font | Done | Planned | Planned | |
| Time/Date, .LOG files | Done | Core | Core | |
| Print | Done | Planned | Planned | |
| Dictate button | Done | n/a | n/a | The iOS keyboard has its own microphone key |
| Blue title bar | Done | n/a | n/a | iOS has no title bar |
