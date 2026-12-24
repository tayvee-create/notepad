# <img src="Icon/Notepad-1024.png" width="48" align="top" alt=""> Notepad

A simple, Windows-style Notepad for macOS: plain text, Courier New, word wrap, tabs, line numbers and a status bar. Native Swift + AppKit, no dependencies.

- **Markdown and HTML viewer**: a live, formatted preview beside the text (⇧⌘V)
- **Formatting toolbar**: bold, italic, headings, lists and checklists in one click, written as Markdown; **Copy as Rich Text** pastes it formatted into Mail, Pages or Word
- **Line Up Tables**: see Markdown tables in neat columns while you build them, without changing the text
- **Dictate**: click the microphone and speak, using the Mac's own dictation
- **Tabs that come back**: every tab, unsaved text included, reopens at launch
- **Notes sidebar**: your notes as cards with name, date and first lines; **search every note** (⇧⌘F), and right-click to rename, duplicate or trash
- **iCloud Drive folder**, **autosave** (new notes are saved and named for you), and **live reload** when other apps change a file
- **Zoom** with ⌘+/⌘−, a trackpad pinch, or ⌘ + scroll as in Word
- **Light, Dark or Auto**: choose in View › Appearance
- **Keeps files exactly as they were**: UTF-8, UTF-16 and ANSI, original line endings

**[⬇ Download Notepad for Mac](https://github.com/tayvee-create/notepad/releases/latest/download/Notepad.dmg)**: free, signed and notarised, for macOS 13 or later.

<img src="docs/screenshot.png" alt="Notepad with two tabs open, line numbers, a blue title bar and the status bar" width="800">

With the notes sidebar, formatting toolbar and Markdown preview turned on, in Light and Dark:

| Light | Dark |
|---|---|
| <img src="docs/screenshot-light.png" alt="Notepad with the notes sidebar, formatting toolbar and Markdown preview, in Light Mode" width="400"> | <img src="docs/screenshot-dark.png" alt="Notepad with the notes sidebar, formatting toolbar and Markdown preview, in Dark Mode" width="400"> |

## Download

**[⬇ Download Notepad for Mac](https://github.com/tayvee-create/notepad/releases/latest/download/Notepad.dmg)** (always the latest version). It runs on macOS 13 Ventura or later, on Apple silicon and Intel Macs. Release notes and older versions are on the [Releases page](https://github.com/tayvee-create/notepad/releases).

1. Open the `.dmg` and drag Notepad onto the Applications folder.
2. Open Notepad. It's signed and notarised by Apple, so it opens straight away with no security warning.

### Make it your default text editor

Notepad opens `.txt` and `.md` files. To use it for all of them: select a file in Finder, File › Get Info, set "Open with" to Notepad, then click Change All….

## Build from source

Only needed if you want to change the code. Needs macOS 13 or later and the Xcode command line tools (`xcode-select --install`).

Build and run:

    scripts/build-app.sh --run

Install into /Applications (quits any running copy, replaces it, opens the new one):

    scripts/build-app.sh --install

Make the download (universal app for Apple silicon and Intel, packed in `build/Notepad-<version>.dmg`):

    scripts/build-app.sh --dist

The app is built to `build/Notepad.app` (compile cache in `~/Library/Caches/NotepadBuild`).

## Features
- **Markdown and HTML viewer** (View > Markdown Preview, ⇧⌘V; remembered): a live preview beside the text that updates as you type, for any file. Markdown shows formatted: headings, lists, tables, code, quotes, links and pictures from the same folder. `.html` files show as the real page, with their own stylesheets and pictures. Follows Light/Dark Mode and uses Apple's own Markdown parser. For safety, page scripts don't run, and links other than web and email links ask before opening
- Formatting toolbar (the Aa button next to the window buttons, View > Formatting Toolbar, or ⌥⌘T; remembered) and the Format menu: they type the Markdown for you, one undo step each, and pressing one again takes it off. Bold ⌘B, Italic ⌘I, Strikethrough ⇧⌘X, Code ⇧⌘K, Link ⌘K (the address is selected, ready to type over), Heading 1–3 ⌘1–⌘3, Body Text ⌥⌘0, Bulleted List ⇧⌘8, Numbered List ⇧⌘7, Checklist ⇧⌘9, Tick or Untick ⇧⌘U, Quote ⌘'. Heading, list and quote commands work on every selected line
- Line Up Tables (the table button on the toolbar, View > Line Up Tables, or ⌥⌘A; remembered): shows Markdown tables with their columns lined up, adjusting as you type. Display only: no spaces are added, so the file and anything you copy stay as typed, and switching it off shows the table as it was. `:---:` and `---:` columns are centred and right-aligned
- Edit > Copy as Rich Text (⇧⌘C, also on the toolbar): copies the selection, or the whole note, formatted, so it pastes with headings, bold and real lists into Mail, Pages, Word or Messages (plain-text apps get the Markdown)
- Dictate (the microphone button at the end of the toolbar, or Edit > Start Dictation): speak and your words are typed at the cursor. The button stays pressed in, with an orange light beside it, until you click it again, press Esc or macOS stops. It's the Mac's own dictation, set up in System Settings > Keyboard; Notepad never handles the audio
- Plain text only, Courier New 13pt by default (Format > Font… to change; saved in preferences and kept between launches)
- App icon drawn by `Icon/make-icon.swift` (run `swift Icon/make-icon.swift && iconutil -c icns Icon/Notepad.iconset -o Icon/Notepad.icns` to redraw)
- View > Appearance: Auto (Match System, the default; switches when the Mac does), Light or Dark, for the whole app; remembered
- White editing area that follows Light/Dark Mode automatically
- Status bar (View > Status Bar, ⌘/; remembered): Ln/Col, words and characters ("x of y" for a selection), zoom, line ending and encoding — click either of the last two to change how the file saves (⌘Z undoes the change)
- Tabs: tab bar always shown Safari-style with a + button; File > New Tab (⌘N), New Window (⇧⌘N); files opened together join one window
- Title bar painted with the icon's blue gradient (`TitleBarTint.swift`: a view slotted behind the title and buttons, since AppKit has no title bar colour setting); navy in Dark Mode. Tabs stay system grey
- Drag files onto the text to open them in new tabs
- View > Zoom: Zoom In (⌘+ or ⌘=), Zoom Out (⌘−), Actual Size (⌘0), or pinch on the trackpad (in 5% steps), or hold ⌘ or ⌃ and scroll (the mouse wheel, or two fingers up and down on the trackpad; up zooms in), from 10% to 500%. Each tab zooms on its own; the zoom level shows in the status bar, where clicking it offers preset sizes. Printing and the saved file aren't affected
- Notes sidebar (the sidebar button next to the window buttons, View > Notes Sidebar, or ⌃⌘S; on by default; remembered): a card for each text file in your notes folder (the default folder from Settings, e.g. iCloud Drive › Notepad, or else the front file's folder) with its name, date and time, and first lines, newest first. Click a card to open the note (or go to its tab); the open note is highlighted. Updates as files are added, saved or deleted, also by other apps and devices
- Search all notes (the box at the top of the sidebar, or Edit > Search All Notes…, ⇧⌘F): searches the name and text of every note in the folder as you type, ignoring capitals and accents; with several words, a note must contain them all. Each result shows the matching line with the words highlighted; click it (or press Return for the first) to open the note at the first match. Esc clears the search
- Right-click a note card: Open, Rename… (as in Finder: the extension is kept if you leave it off; an open tab follows the new name), Duplicate ("House copy.txt"), Show in Finder, Move to Trash (an open tab closes; asks first if it has unsaved changes)
- View > Line Numbers (⌥⌘L; remembered); a wrapped line gets one number
- View > Show Invisibles (⌥⌘I; remembered): faint · for spaces, → for tabs, ¶ for line breaks
- Spell check: red underlines as you type, right-click for suggestions; Edit > Spelling (⌘; check document, ⌘: panel); auto-correct off by default; both toggles remembered
- Format > Word Wrap (on by default; remembered)
- New / Open / Save / Save As / Print, "unsaved changes" prompt when you close a tab
- Notepad › Settings… (⌘,): choose a default folder for new files (where the Save panel starts; Save As for an existing file still starts in its own folder). "Use iCloud Drive" creates an iCloud Drive › Notepad folder and makes it the default, so your files are on your other devices too. Also the Reopen Tabs at Launch switch
- Autosave (Settings › "Save changes automatically"; on by default): a tab saves itself 2 seconds after you stop typing, and straight away when you switch tabs or quit. Undo still works afterwards. A new note is saved in the default folder, named after its first line ("House.txt", or "House 2.txt" if that's taken); the name follows the first line until you close the tab or pick a name with Save As. With no default folder, new notes stay as drafts until saved once. It never saves over another app's newer change (it asks instead), and if the text won't fit the file's encoding it says so once rather than on every pause
- Notices when another app changes an open file: a tab without unsaved changes reloads straight away, keeping your place; a tab with unsaved changes asks whether to reload or keep your version. Checked as the file changes, when you switch back to Notepad or to the tab, and at launch for restored tabs. A deleted file's tab keeps its text (Save puts the file back)
- Tabs come back, as in Windows 11 Notepad: quitting doesn't ask about unsaved tabs, and the next launch reopens every window and tab with its unsaved text, line ending, encoding, zoom and caret position. Unsaved text is also written to disk a second after you stop typing, so it survives a crash or a forced quit. Kept in `~/Library/Application Support/wales.rowlands.notepad/Session`; turn it off in Notepad › Settings (then quitting asks about unsaved changes again). Unsaved text always stays on this Mac
- Title bar shows "Untitled - Notepad"
- Edit: Undo, Cut, Copy, Copy as Rich Text, Paste, Find (⌘F), Find Next (⌘G), Replace (⌥⌘F), Search All Notes (⇧⌘F), Go To Line (⌘L), Select All, Time/Date (F5)
- Encodings: UTF-8, UTF-8 with BOM, UTF-16 LE/BE (by BOM), ANSI (Windows-1252). Line endings CRLF/LF/CR detected on open and kept exactly as they are, mixed ones included; Return and Paste use the file's own line ending, and choosing a different one in the status bar converts the whole file
- Never quietly damages a file: ANSI files save back byte for byte (all 256 byte values, as Windows does), a file that can't be read shows an error instead of opening blank, and text that won't fit the chosen encoding asks you to switch to UTF-8 rather than dropping characters
- Stays quick in big files: line numbers update only around each edit, and in very large files the word and character counts catch up when you pause typing
- .LOG: a file starting with `.LOG` gets the time and date appended on opening (Windows Notepad trick)

## iPhone and iPad

A first, basic version is in `Apps/iOS`. It isn't on the App Store yet: to try it, open `Apps/iOS/Notepad.xcodeproj` in Xcode and run it on iOS 16 or later.

| iPhone | iPad |
|---|---|
| <img src="docs/ios-iphone.png" alt="The notes list on an iPhone" width="220"> | <img src="docs/ios-ipad.png" alt="The notes list, text and Markdown preview side by side on an iPad" width="560"> |

- Choose your notes folder once, such as iCloud Drive › Notepad, to share notes with your Mac
- Notes list with name, date and first lines, newest first, and search across every note. Notes that are only in iCloud are listed straight away and downloaded
- Swipe a note left to delete it. It goes to Recently Deleted in the Files app, with your latest changes; if something couldn't be recovered from there, it asks first
- iPhone: switch between the text and the preview. iPad: notes, text and preview side by side; the eye button hides the preview
- The same Markdown and HTML preview as the Mac, with page scripts off; links other than web and email links ask first
- Saves by itself 2 seconds after you stop typing, when you leave a note and when you leave the app. Until then your text is also kept on the device, so it survives the app being closed
- Keeps each file's encoding and line endings exactly, as on the Mac. If text won't fit an ANSI file it asks before changing it to UTF-8
- Never saves over a change made by another app or device: it asks which version to keep

[FEATURES.md](FEATURES.md) lists what's still to come.

## How the code is arranged
`Sources/NotepadCore` holds everything that isn't specific to the Mac (encodings, formatting, the Markdown conversion, table layout, note search and naming) and also builds for iOS; `Sources/Notepad` is the Mac app and `Apps/iOS` the iPhone and iPad app. [FEATURES.md](FEATURES.md) lists what each version has.

## Testing
`swift test` checks the shared code, including how the iPhone and iPad app opens, saves and keeps unsaved text. In a simulator, use a folder of sample notes under Files › On My iPhone.

`NOTEPAD_SNAPSHOT=out.png build/Notepad.app/Contents/MacOS/Notepad file.txt` renders the front window to a PNG and quits (no Screen Recording permission needed). Add `NOTEPAD_APPEARANCE=dark` (or `light`) to force an appearance, `NOTEPAD_DUMP=1` to print the window's view tree, `NOTEPAD_RESIZE=1400x700` to resize the window after it opens. Settings can be overridden for one run with arguments, e.g. `-wordWrap '<true/>'` or `-lineNumbers '<false/>'`. Always add `-ApplePersistenceIgnoreState YES` to test runs, or macOS restores your own open windows into the test copy. Snapshot runs leave your saved tabs alone; add `NOTEPAD_SESSION_DIR=/some/folder` to give a test run a session of its own. The README screenshots in `docs/` were made this way.
