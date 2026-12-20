import AppKit
import SwiftUI

/// Where new files are saved: an optional default folder, which can be a Notepad folder in
/// iCloud Drive (so files are on your other devices too). Unsaved tabs stay on this Mac.
enum SaveLocation {
    /// iCloud Drive's own folder, present when iCloud Drive is turned on.
    static var iCloudDrive: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : nil
    }

    /// The default folder, if one is set (whether or not it exists right now).
    static var folder: URL? {
        get { Settings.defaultFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { Settings.defaultFolder = newValue?.path }
    }

    /// The default folder if it's set and there; for the Save panel.
    static var usableFolder: URL? {
        guard let folder else { return nil }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) && isDir.boolValue ? folder : nil
    }

    /// Makes iCloud Drive/Notepad (if needed) and makes it the default folder.
    static func useICloudDrive() throws {
        guard let drive = iCloudDrive else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError, userInfo: [
                NSLocalizedDescriptionKey: "iCloud Drive isn't turned on for this Mac.",
                NSLocalizedRecoverySuggestionErrorKey: "Turn it on in System Settings › your name › iCloud › Drive, then try again.",
            ])
        }
        let notepad = drive.appendingPathComponent("Notepad", isDirectory: true)
        try FileManager.default.createDirectory(at: notepad, withIntermediateDirectories: true)
        folder = notepad
    }

    /// How a folder reads to people: "iCloud Drive › Notepad", "~/Documents/Notes".
    static func describe(_ url: URL) -> String {
        if let drive = iCloudDrive?.standardizedFileURL.path, url.standardizedFileURL.path.hasPrefix(drive) {
            let rest = url.standardizedFileURL.path.dropFirst(drive.count).split(separator: "/")
            return (["iCloud Drive"] + rest.map(String.init)).joined(separator: " › ")
        }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// Notepad › Settings… (⌘,).
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        window.title = "Notepad Settings"
        window.styleMask = [.titled, .closable]
        window.isRestorable = false
        super.init(window: window)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @State private var folder = SaveLocation.folder
    @State private var restoreTabs = Settings.restoreTabs
    @State private var autosave = Settings.autosave
    @State private var problem: String?

    private var inICloud: Bool {
        guard let folder, let drive = SaveLocation.iCloudDrive else { return false }
        return folder.standardizedFileURL.path.hasPrefix(drive.standardizedFileURL.path)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("New files are saved in") {
                    if let folder {
                        Text(SaveLocation.describe(folder))
                            .foregroundStyle(SaveLocation.usableFolder == nil ? .red : .primary)
                            .help(folder.path)
                    } else {
                        Text("The last folder you saved in").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(inICloud ? "Using iCloud Drive" : "Use iCloud Drive") { useICloud() }
                        .disabled(inICloud)
                    Button("Choose Folder…") { choose() }
                    if folder != nil {
                        Button("Don't Use a Default") { set(nil) }
                    }
                }
                if let problem {
                    Text(problem).foregroundStyle(.red).font(.callout)
                } else if folder != nil, SaveLocation.usableFolder == nil {
                    Text("This folder can't be found, so the Save panel opens where you last saved.")
                        .foregroundStyle(.red).font(.callout)
                }
            } header: {
                Text("Saving")
            } footer: {
                Text("Where the Save panel starts for a new file; you can still save anywhere. "
                     + "With iCloud Drive, files are in a Notepad folder on all your devices.")
                    .foregroundStyle(.secondary).font(.callout)
            }

            Section {
                Toggle("Save changes automatically", isOn: Binding(get: { autosave }, set: setAutosave))
            } footer: {
                Text(autosave
                     ? "Files are saved a couple of seconds after you stop typing, and when you switch tabs or quit. "
                       + "Undo still works. New notes are saved in the default folder, named after their first line."
                     : "Files change only when you save (⌘S). Unsaved text is still kept safe on this Mac.")
                    .foregroundStyle(.secondary).font(.callout)
            }

            Section {
                Toggle("Reopen tabs at launch", isOn: Binding(get: { restoreTabs }, set: setRestoreTabs))
            } header: {
                Text("Tabs")
            } footer: {
                Text(restoreTabs
                     ? "Quitting keeps every tab, unsaved text included, for next time. Unsaved text stays on this Mac."
                     : "Quitting asks about each tab with unsaved changes.")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func setAutosave(_ on: Bool) {
        autosave = on
        Settings.autosave = on
        // Turning it on saves what's waiting straight away.
        if on { for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.autosaveNow() } }
    }

    private func setRestoreTabs(_ on: Bool) {
        restoreTabs = on
        Settings.restoreTabs = on
        SessionStore.shared.isEnabled = on
        if on { SessionStore.shared.setNeedsSave() } else { SessionStore.shared.clear() }   // off: forget the saved tabs
    }

    private func set(_ url: URL?) {
        SaveLocation.folder = url
        folder = url
        problem = nil
        NotesFolder.shared.update()       // the sidebar shows the new folder
    }

    private func useICloud() {
        do {
            try SaveLocation.useICloudDrive()
            set(SaveLocation.folder)
        } catch {
            problem = [error.localizedDescription, (error as NSError).localizedRecoverySuggestion]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose where new files are saved."
        panel.directoryURL = SaveLocation.usableFolder ?? SaveLocation.iCloudDrive
        if panel.runModal() == .OK, let url = panel.url { set(url) }
    }
}
