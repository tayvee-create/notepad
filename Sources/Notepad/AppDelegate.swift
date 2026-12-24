import AppKit
import NotepadCore

/// App-wide settings, remembered between launches.
enum Settings {
    static var wordWrap: Bool {
        get { UserDefaults.standard.object(forKey: "wordWrap") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wordWrap") }
    }
    static var spellCheck: Bool {
        get { UserDefaults.standard.object(forKey: "spellCheck") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "spellCheck") }
    }
    static var autoCorrect: Bool {
        get { UserDefaults.standard.object(forKey: "autoCorrect") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "autoCorrect") }
    }
    static var lineNumbers: Bool {
        get { UserDefaults.standard.object(forKey: "lineNumbers") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "lineNumbers") }
    }
    static var statusBar: Bool {
        get { UserDefaults.standard.object(forKey: "statusBar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "statusBar") }
    }
    static var showInvisibles: Bool {
        get { UserDefaults.standard.object(forKey: "showInvisibles") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "showInvisibles") }
    }
    /// The notes sidebar (thumbnails of the files in the notes folder): on unless turned off.
    static var notesSidebar: Bool {
        get { UserDefaults.standard.object(forKey: "notesSidebar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "notesSidebar") }
    }
    /// Light, Dark, or Auto (follow the Mac's own setting, switching when it does).
    enum Appearance: String, CaseIterable {
        case auto, light, dark
        var title: String { ["auto": "Auto (Match System)", "light": "Light", "dark": "Dark"][rawValue]! }
        var nsAppearance: NSAppearance? {
            switch self {
            case .auto: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }
    }
    static var appearance: Appearance {
        get { UserDefaults.standard.string(forKey: "appearance").flatMap(Appearance.init) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "appearance") }
    }
    /// The formatting toolbar (Format menu commands as buttons, above the text).
    static var formatBar: Bool {
        get { UserDefaults.standard.object(forKey: "formatBar") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "formatBar") }
    }
    /// Show Markdown tables with their columns lined up (display only).
    static var alignTables: Bool {
        get { UserDefaults.standard.object(forKey: "alignTables") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "alignTables") }
    }
    static var markdownPreview: Bool {
        get { UserDefaults.standard.object(forKey: "markdownPreview") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "markdownPreview") }
    }
    /// Reopen last time's tabs, unsaved text included, and quit without asking about unsaved tabs.
    static var restoreTabs: Bool {
        get { UserDefaults.standard.object(forKey: "restoreTabs") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "restoreTabs") }
    }
    /// Tabs save themselves a moment after you stop typing; new notes get a file in the default
    /// folder, named after their first line. On unless turned off.
    static var autosave: Bool {
        get { UserDefaults.standard.object(forKey: "autosave") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autosave") }
    }
    /// Where the Save panel starts for a new file (nil: wherever you last saved).
    static var defaultFolder: String? {
        get { UserDefaults.standard.string(forKey: "defaultFolder") }
        set { UserDefaults.standard.set(newValue, forKey: "defaultFolder") }
    }
    static var font: NSFont {
        get {
            let d = UserDefaults.standard
            let name = d.string(forKey: "fontName") ?? "Courier New"
            let size = d.object(forKey: "fontSize") as? Double ?? 13
            return NSFont(name: name, size: size)
                ?? NSFont.userFixedPitchFont(ofSize: size)
                ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        set {
            UserDefaults.standard.set(newValue.fontName, forKey: "fontName")
            UserDefaults.standard.set(Double(newValue.pointSize), forKey: "fontSize")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = NotepadDocumentController()   // the first one made becomes the shared controller
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.mainMenu = buildMenu()
        NSApp.appearance = Settings.appearance.nsAppearance
        // Testing aid: NOTEPAD_APPEARANCE=dark|light forces an appearance.
        switch ProcessInfo.processInfo.environment["NOTEPAD_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        // Tabs from last time (not in snapshot test runs, unless given a session folder of their own).
        let env = ProcessInfo.processInfo.environment
        let testRun = env["NOTEPAD_SNAPSHOT"] != nil && env["NOTEPAD_SESSION_DIR"] == nil
        SessionStore.shared.isEnabled = Settings.restoreTabs && !testRun
        SessionStore.shared.restore()
    }

    /// Quitting with no unsaved tabs may skip the document review, so save here as well.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        _ = SessionStore.shared.saveForQuit()
        return .terminateNow
    }

    /// Back from another app: check every open file for changes made meanwhile.
    func applicationDidBecomeActive(_ notification: Notification) {
        for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.checkForOutsideChange() }
    }

    /// View › Appearance (not named setAppearance: windows and views already answer to that,
    /// so the menu's command would never reach here). The menu item's tag is the choice's place in `Settings.Appearance.allCases`.
    @objc func chooseAppearance(_ sender: NSMenuItem) {
        let all = Settings.Appearance.allCases
        guard all.indices.contains(sender.tag) else { return }
        Settings.appearance = all[sender.tag]
        NSApp.appearance = Settings.appearance.nsAppearance
        // AppKit may rebuild the title bars for the new look: paint them blue again.
        DispatchQueue.main.async { for window in NSApp.windows { TitleBarTint.apply(to: window) } }
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(chooseAppearance(_:)) {
            menuItem.state = Settings.Appearance.allCases.firstIndex(of: Settings.appearance) == menuItem.tag ? .on : .off
        }
        return true
    }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        // Testing aid: NOTEPAD_SNAPSHOT=/path/out.png renders the front window to a PNG and quits.
        // Testing aid: NOTEPAD_RESIZE=1400x700 resizes the front window after it opens.
        if let size = ProcessInfo.processInfo.environment["NOTEPAD_RESIZE"]?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let w = NSApp.mainWindow ?? NSApp.orderedWindows.first else { return }
                var f = w.frame
                f.origin.y += f.height - size[1]
                f.size = NSSize(width: size[0], height: size[1])
                w.setFrame(f, display: true)
            }
        }
        if let out = ProcessInfo.processInfo.environment["NOTEPAD_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if ProcessInfo.processInfo.environment["NOTEPAD_DUMP"] != nil,
                   let fv = NSApp.orderedWindows.first?.contentView?.superview {
                    func dump(_ v: NSView, _ depth: Int) {
                        let layerInfo = v.layer.map { " layer=\(type(of: $0))" } ?? ""
                        print(String(repeating: "  ", count: depth) + "\(type(of: v)) \(v.frame)\(layerInfo)")
                        for s in v.subviews { dump(s, depth + 1) }
                    }
                    dump(fv, 0)
                }
                let window = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.orderedWindows.first
                guard let frameView = window?.contentView?.superview,
                      let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { exit(0) }
                frameView.cacheDisplay(in: frameView.bounds, to: rep)
                // The Markdown preview draws in another process, so paint its own snapshot on top.
                let doc = window?.windowController?.document as? NotepadDocument
                let finish: (NSImage?, NSRect) -> Void = { image, rect in
                    if let image {
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                        image.draw(in: rect)
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    exit(0)
                }
                if let doc { doc.previewSnapshot(finish) } else { finish(nil, .zero) }
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.documents.isEmpty   // not when tabs came back from last time
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// File > New Window: a new document in its own window rather than a tab.
    @objc func newWindow(_ sender: Any?) {
        let dc = NSDocumentController.shared
        guard let doc = (try? dc.openUntitledDocumentAndDisplay(false)) as? NotepadDocument else { return }
        doc.makeWindowControllers()
        let window = doc.windowControllers.first?.window
        window?.tabbingMode = .disallowed
        doc.showWindows()
        window?.tabbingMode = .preferred
    }

    // MARK: Menu

    private func item(_ title: String, _ action: Selector?, _ key: String = "",
                      _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        return i
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        // App menu
        let appMenu = NSMenu()
        appMenu.addItem(item("About Notepad", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(AppDelegate.showSettings(_:)), ","))
        appMenu.addItem(.separator())
        let services = NSMenu()
        let servicesItem = item("Services", nil)
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(item("Hide Notepad", #selector(NSApplication.hide(_:)), "h"))
        appMenu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        appMenu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit Notepad", #selector(NSApplication.terminate(_:)), "q"))
        add(appMenu, "Notepad", to: main)

        // File
        let file = NSMenu(title: "File")
        file.addItem(item("New Tab", #selector(NSDocumentController.newDocument(_:)), "n"))
        file.addItem(item("New Window", #selector(AppDelegate.newWindow(_:)), "n", [.command, .shift]))
        file.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"))
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = item("Open Recent", nil)
        recentItem.submenu = recent
        file.addItem(recentItem)
        file.addItem(.separator())
        file.addItem(item("Save", #selector(NSDocument.save(_:)), "s"))
        file.addItem(item("Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift]))
        file.addItem(item("Print…", #selector(NSDocument.printDocument(_:)), "p"))
        file.addItem(.separator())
        file.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        add(file, "File", to: main)

        // Edit
        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Copy as Rich Text", #selector(NotepadDocument.copyAsRichText(_:)), "c", [.command, .shift]))
        edit.addItem(item("Paste", #selector(NSTextView.pasteAsPlainText(_:)), "v"))
        edit.addItem(item("Delete", #selector(NSText.delete(_:))))
        edit.addItem(.separator())
        // The find bar (usesFindBar) takes NSTextFinder actions, sent with their raw value as the tag.
        func finder(_ title: String, _ action: NSTextFinder.Action, _ key: String,
                    _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = item(title, #selector(NSResponder.performTextFinderAction(_:)), key, mods)
            i.tag = action.rawValue
            return i
        }
        edit.addItem(finder("Find…", .showFindInterface, "f"))
        edit.addItem(finder("Find Next", .nextMatch, "g"))
        edit.addItem(finder("Find Previous", .previousMatch, "g", [.command, .shift]))
        edit.addItem(finder("Replace…", .showReplaceInterface, "f", [.command, .option]))
        edit.addItem(item("Search All Notes…", #selector(NotepadDocument.searchAllNotes(_:)), "f", [.command, .shift]))
        edit.addItem(item("Go To Line…", #selector(NotepadDocument.goToLine(_:)), "l"))
        edit.addItem(.separator())
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        let spelling = NSMenu(title: "Spelling")
        spelling.addItem(item("Show Spelling…", #selector(NSText.showGuessPanel(_:)), ":"))
        spelling.addItem(item("Check Document Now", #selector(NSText.checkSpelling(_:)), ";"))
        spelling.addItem(.separator())
        spelling.addItem(item("Check Spelling While Typing", #selector(NotepadDocument.toggleSpellCheck(_:))))
        spelling.addItem(item("Correct Spelling Automatically", #selector(NotepadDocument.toggleAutoCorrect(_:))))
        let spellingItem = item("Spelling", nil)
        spellingItem.submenu = spelling
        edit.addItem(spellingItem)
        let timeDate = NSMenuItem(title: "Time/Date", action: #selector(NotepadDocument.insertTimeDate(_:)),
                                  keyEquivalent: String(Character(UnicodeScalar(NSF5FunctionKey)!)))
        timeDate.keyEquivalentModifierMask = []
        edit.addItem(timeDate)
        add(edit, "Edit", to: main)

        // Format
        let format = NSMenu(title: "Format")
        func tagged(_ i: NSMenuItem, _ tag: Int) -> NSMenuItem { i.tag = tag; return i }
        let fm = #selector(NotepadDocument.formatMarkdown(_:))
        format.addItem(tagged(item("Bold", fm, "b"), MarkdownFormat.bold.rawValue))
        format.addItem(tagged(item("Italic", fm, "i"), MarkdownFormat.italic.rawValue))
        format.addItem(tagged(item("Strikethrough", fm, "x", [.command, .shift]), MarkdownFormat.strike.rawValue))
        format.addItem(tagged(item("Code", fm, "k", [.command, .shift]), MarkdownFormat.code.rawValue))
        format.addItem(tagged(item("Link…", fm, "k"), MarkdownFormat.link.rawValue))
        format.addItem(.separator())
        format.addItem(tagged(item("Heading 1", fm, "1"), MarkdownFormat.heading1.rawValue))
        format.addItem(tagged(item("Heading 2", fm, "2"), MarkdownFormat.heading2.rawValue))
        format.addItem(tagged(item("Heading 3", fm, "3"), MarkdownFormat.heading3.rawValue))
        format.addItem(tagged(item("Body Text", fm, "0", [.command, .option]), MarkdownFormat.body.rawValue))
        format.addItem(.separator())
        format.addItem(tagged(item("Bulleted List", fm, "8", [.command, .shift]), MarkdownFormat.bullets.rawValue))
        format.addItem(tagged(item("Numbered List", fm, "7", [.command, .shift]), MarkdownFormat.numbers.rawValue))
        format.addItem(tagged(item("Checklist", fm, "9", [.command, .shift]), MarkdownFormat.tasks.rawValue))
        format.addItem(tagged(item("Tick or Untick", fm, "u", [.command, .shift]), MarkdownFormat.tick.rawValue))
        format.addItem(tagged(item("Quote", fm, "'"), MarkdownFormat.quote.rawValue))
        format.addItem(.separator())
        format.addItem(item("Word Wrap", #selector(NotepadDocument.toggleWordWrap(_:)), ""))
        format.addItem(item("Font…", #selector(NotepadDocument.chooseFont(_:)), "t"))
        add(format, "Format", to: main)

        // View
        let view = NSMenu(title: "View")
        view.addItem(item("Notes Sidebar", #selector(NotepadDocument.toggleNotesSidebar(_:)), "s", [.command, .control]))
        view.addItem(item("Status Bar", #selector(NotepadDocument.toggleStatusBar(_:)), "/"))
        view.addItem(item("Line Numbers", #selector(NotepadDocument.toggleLineNumbers(_:)), "l", [.command, .option]))
        view.addItem(item("Show Invisibles", #selector(NotepadDocument.toggleInvisibles(_:)), "i", [.command, .option]))
        view.addItem(item("Formatting Toolbar", #selector(NotepadDocument.toggleFormatBar(_:)), "t", [.command, .option]))
        view.addItem(item("Line Up Tables", #selector(NotepadDocument.toggleAlignTables(_:)), "a", [.command, .option]))
        view.addItem(item("Markdown Preview", #selector(NotepadDocument.toggleMarkdownPreview(_:)), "v", [.command, .shift]))
        view.addItem(.separator())
        let appearance = NSMenu(title: "Appearance")
        for (i, choice) in Settings.Appearance.allCases.enumerated() {
            let a = item(choice.title, #selector(AppDelegate.chooseAppearance(_:)))
            a.tag = i
            appearance.addItem(a)
            if choice == .auto { appearance.addItem(.separator()) }
        }
        let appearanceItem = item("Appearance", nil)
        appearanceItem.submenu = appearance
        view.addItem(appearanceItem)
        let zoom = NSMenu(title: "Zoom")
        zoom.addItem(item("Zoom In", #selector(NotepadDocument.zoomIn(_:)), "+"))
        let zoomInEquals = item("Zoom In", #selector(NotepadDocument.zoomIn(_:)), "=")   // ⌘= without Shift
        zoomInEquals.isHidden = true
        zoomInEquals.allowsKeyEquivalentWhenHidden = true
        zoom.addItem(zoomInEquals)
        zoom.addItem(item("Zoom Out", #selector(NotepadDocument.zoomOut(_:)), "-"))
        zoom.addItem(item("Actual Size", #selector(NotepadDocument.actualSize(_:)), "0"))
        let zoomItem = item("Zoom", nil)
        zoomItem.submenu = zoom
        view.addItem(zoomItem)
        add(view, "View", to: main)

        // Window
        let window = NSMenu(title: "Window")
        window.addItem(item("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        add(window, "Window", to: main)
        NSApp.windowsMenu = window

        return main
    }

    private func add(_ menu: NSMenu, _ title: String, to main: NSMenu) {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = menu
        main.addItem(i)
    }
}
