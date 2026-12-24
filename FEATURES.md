# Notepad features

One list for every version of Notepad, so they stay in step. Update it in the same commit as the feature.

- **Done**: works in the released or current code
- **Core**: the shared logic is ready in `NotepadCore`; that version still needs its own screens
- **Planned**: wanted, not started
- **n/a**: doesn't make sense there (the reason is in the notes)

There is no iPad or iPhone app yet. How each feature behaves in detail is in the [README](README.md#features).

| Feature | Mac | iPad | iPhone | Notes |
|---|---|---|---|---|
| Open, edit and save text files | Done | Planned | Planned | |
| Encodings and line endings kept exactly | Done | Core | Core | A file must save back byte for byte |
| Markdown preview | Done | Core | Core | iPhone: text or preview, one at a time |
| HTML preview | Done | Core | Core | Page scripts off; files only from the page's own folder |
| Formatting commands and toolbar | Done | Core | Core | |
| Copy as Rich Text | Done | Core | Core | Copying itself is separate on each |
| Line Up Tables | Done | Core | Core | Display only: the text never changes |
| Notes list with first lines | Done | Core | Core | iPhone: the opening screen |
| Search all notes | Done | Core | Core | Ignores capitals and accents |
| Rename, duplicate, delete a note | Done | Core | Core | |
| Autosave, new notes named from first line | Done | Core | Core | Only the naming is shared so far |
| Reload when another app changes a file | Done | Core | Core | |
| iCloud Drive notes folder | Done | Planned | Planned | iOS: you choose the folder once |
| Tabs that come back, unsaved text included | Done | Planned | n/a | iPhone shows one note, but must never lose unsaved text |
| Zoom | Done | Planned | Planned | |
| Light, Dark or Auto | Done | Planned | Planned | |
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
