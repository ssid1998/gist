// gist: the meeting app. A Dock app with one main window, Settings, standard menus and a menu bar item,
// in front of the local gist set up in ~/gist-local.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppController: NSObject, ObservableObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let config = AppConfig.load()
    lazy var client = GistClient(config: config)
    lazy var store = GistStore(config: config, client: client)
    lazy var join = JoinModel(app: self)
    @Published var snapshot = Snapshot()
    @Published var busy: String?             // title of the running operation
    @Published var addingMeeting = false
    @Published var renaming = false
    @Published var settingsTab = SettingsTab.general
    @Published var searchRequest = 0
    private var log = ""
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var timer: Timer?
    private var refreshing = false
    private var menuKey = ""
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var logWindow: NSWindow?

    var windowVisible: Bool { mainWindow?.isVisible ?? false }
    var canStart: Bool { busy == nil && (snapshot.state == .stopped || snapshot.state == .dockerOff) }
    var statusLine: String { busy.map { $0 + "…" } ?? snapshot.title }

    var wordListToImport: URL {
        #if TESTHOOKS
        return config.home.appendingPathComponent("enviouswispr-words.json")
        #else
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/EnviousWispr/custom-words.json")
        #endif
    }

    // MARK: start

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if TESTHOOKS
        if let name = ProcessInfo.processInfo.environment["GIST_MENU_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
        }
        if let folder = ProcessInfo.processInfo.environment["GIST_MENU_ICONS"] { renderIcons(into: URL(fileURLWithPath: folder)) }
        if let folder = ProcessInfo.processInfo.environment["GIST_MENU_DIALOGS"] {  // which fonts the windows really use
            let used = [("title", Typeface.heading(TypeSize.title), "Client demo"), ("section", Typeface.heading(TypeSize.section), "Summary"),
                        ("body", Typeface.text(TypeSize.body), "Client demo"), ("hindi body", Typeface.text(TypeSize.body), "शुक्रवार"),
                        ("hindi title", Typeface.heading(TypeSize.title), "लॉन्च की तैयारी")].map { name, font, text -> String in
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
                let faces = (CTLineGetGlyphRuns(line) as! [CTRun]).map { run -> String in
                    CTFontCopyPostScriptName((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont) as String
                }
                return "\(name): \(faces.joined(separator: ",")) \((CTFontCopyVariation(font) as NSDictionary?) ?? [:])"
            }
            try? used.joined(separator: "\n").write(toFile: folder + "/fonts.txt", atomically: true, encoding: .utf8)
        }
        #endif
        NSApp.mainMenu = mainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
        statusItem.menu = statusMenu
        rebuild()
        showMain(activate: true)
        timer = Timer(timeInterval: 6, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        RunLoop.main.add(timer!, forMode: .common)
        Task { await refresh() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMain(activate: true)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func refresh() async {
        if refreshing { return }
        refreshing = true
        defer { refreshing = false }
        let fresh = await client.snapshot()
        if fresh != snapshot { snapshot = fresh }
        rebuild()
        // Unknown (nil) while containers run but do not answer: then nothing is treated as finished.
        let up: Bool? = fresh.isUp ? true : (fresh.state == .stopped || fresh.state == .dockerOff ? false : nil)
        await store.sync(up: up)
        rebuild()
    }

    // MARK: menus

    private func item(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                      _ action: (() -> Void)? = nil, enabled: (() -> Bool)? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        if let action {
            item.representedObject = Block(action, enabled)
            item.target = self
            item.action = #selector(runBlock(_:))
        } else {
            item.isEnabled = false
        }
        return item
    }

    @objc private func runBlock(_ sender: NSMenuItem) { (sender.representedObject as? Block)?.run() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { (menuItem.representedObject as? Block)?.enabled?() ?? true }

    private func system(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private var typing: Bool { NSApp.keyWindow?.firstResponder is NSTextView }
    private var canDelete: Bool { windowVisible && !typing && store.entry != nil && store.entry?.isActive == false }

    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        add("gist", [
            system("About gist", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            item("Settings…", ",", .command, { [weak self] in self?.showSettings() }), .separator(),
            system("Hide gist", #selector(NSApplication.hide(_:)), "h"),
            system("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            system("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""), .separator(),
            system("Quit gist", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("File", [
            item("Add gist to a Meeting…", "n", .command, { [weak self] in self?.showAdd() }), .separator(),
            item("Export Notes…", "e", .command, { [weak self] in self?.exportNotes() }, enabled: { [weak self] in self?.store.notes != nil }),
            item("Export Transcript…", "e", [.command, .shift], { [weak self] in self?.exportTranscript() }, enabled: { [weak self] in self?.store.lines.isEmpty == false }),
            .separator(),
            item("Delete Meeting…", "\u{8}", .command, { [weak self] in if let id = self?.store.selection { self?.deleteMeeting(id) } },
                 enabled: { [weak self] in self?.canDelete ?? false }),
            .separator(),
            system("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        add("Edit", [
            system("Undo", Selector(("undo:")), "z"), system("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            system("Cut", #selector(NSText.cut(_:)), "x"), system("Copy", #selector(NSText.copy(_:)), "c"),
            system("Paste", #selector(NSText.paste(_:)), "v"), system("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
            item("Find in Meetings", "f", .command, { [weak self] in self?.showMain(activate: true); self?.searchRequest += 1 }),
            item("Copy Transcript", "c", [.command, .shift], { [weak self] in self?.copyTranscript() }, enabled: { [weak self] in self?.store.lines.isEmpty == false }),
        ])
        add("View", [
            item("Notes", "1", .command, { [weak self] in self?.store.tab = .notes; self?.showMain(activate: true) }),
            item("Transcript", "2", .command, { [weak self] in self?.store.tab = .transcript; self?.showMain(activate: true) }),
        ])
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        add("Meeting", [
            item("Rename…", "r", .command, { [weak self] in self?.store.tab = .notes; self?.renaming = true }, enabled: { [weak self] in self?.store.entry?.saved != nil }),
            item("Retry Notes", "", .command, { [weak self] in self?.store.retryNotes() }, enabled: { [weak self] in
                if case .failed = self?.store.progress ?? NotesProgress.none { return true }
                return false
            }),
            .separator(),
            item("Previous Meeting", up, [.command, .option], { [weak self] in self?.step(-1) }),
            item("Next Meeting", down, [.command, .option], { [weak self] in self?.step(1) }),
            .separator(),
            item("Remove gist from Meeting…", "", .command, { [weak self] in if let bot = self?.snapshot.bots.first { self?.confirmRemove(bot) } },
                 enabled: { [weak self] in self?.snapshot.bots.isEmpty == false && self?.busy == nil }),
            .separator(),
            item("Start Transcription", "", .command, { [weak self] in self?.startTranscription() }, enabled: { [weak self] in self?.canStart ?? false }),
            item("Stop Transcription", "", .command, { [weak self] in self?.stopTranscription(quitDocker: false) },
                 enabled: { [weak self] in self?.busy == nil && self?.snapshot.isUp == true }),
        ])
        add("Window", [
            system("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), system("Zoom", #selector(NSWindow.performZoom(_:)), ""),
            .separator(), item("gist", "0", .command, { [weak self] in self?.showMain(activate: true) }),
        ])
        add("Help", [
            item("gist Guide", "", .command, { [weak self] in self?.openGuide() }),
            item("Activity Log", "", .command, { [weak self] in self?.showLog() }),
        ])
        NSApp.windowsMenu = main.item(withTitle: "Window")?.submenu
        NSApp.helpMenu = main.item(withTitle: "Help")?.submenu
        return main
    }

    func menuWillOpen(_ menu: NSMenu) { Task { await refresh() } }

    /// The menu bar item: a short remote.
    private func rebuild() {
        guard statusItem != nil else { return }
        let inMeeting = !snapshot.bots.isEmpty
        let image = AppController.statusImage(inMeeting: inMeeting, dimmed: !snapshot.isUp && busy == nil && snapshot.state != .checking)
        let description = inMeeting ? "gist: in a meeting" : "gist: " + statusLine
        image.accessibilityDescription = description
        statusItem.button?.image = image
        statusItem.button?.toolTip = description
        let key = "\(snapshot)|\(busy ?? "")"
        if key == menuKey { return }
        menuKey = key
        statusMenu.removeAllItems()
        let idle = busy == nil
        statusMenu.addItem(item(statusLine))
        for bot in snapshot.bots {
            statusMenu.addItem(item("In the \(bot.platformName) meeting: \(bot.statusName)"))
            let remove = item("Remove gist from Meeting…", "", .command, { [weak self] in self?.confirmRemove(bot) })
            remove.isEnabled = idle
            statusMenu.addItem(remove)
        }
        statusMenu.addItem(.separator())
        let add = item("Add gist to a Meeting…", "", .command, { [weak self] in self?.showAdd() })
        add.isEnabled = idle
        statusMenu.addItem(add)
        statusMenu.addItem(item("Open gist", "", .command, { [weak self] in self?.showMain(activate: true) }))
        statusMenu.addItem(.separator())
        if snapshot.isUp || snapshot.state == .notReady {
            let stop = item("Stop Transcription", "", .command, { [weak self] in self?.stopTranscription(quitDocker: false) })
            stop.isEnabled = idle
            statusMenu.addItem(stop)
        } else {
            let start = item("Start Transcription", "", .command, { [weak self] in self?.startTranscription() })
            start.isEnabled = canStart
            statusMenu.addItem(start)
        }
        statusMenu.addItem(item("Settings…", "", .command, { [weak self] in self?.showSettings() }))
        statusMenu.addItem(.separator())
        statusMenu.addItem(item("Quit gist", "", .command, { NSApp.terminate(nil) }))
        #if TESTHOOKS
        mirrorForTesting()
        #endif
    }

    #if TESTHOOKS
    // Test builds repeat the status menu in the app's main menu, so a test can choose items
    // without opening anything on screen.
    private func mirrorForTesting() {
        guard let main = NSApp.mainMenu else { return }
        if let old = main.item(withTitle: "Mirror") { main.removeItem(old) }
        let holder = NSMenuItem(title: "Mirror", action: nil, keyEquivalent: "")
        let copy = statusMenu.copy() as! NSMenu
        copy.title = "Mirror"
        copy.autoenablesItems = false
        holder.submenu = copy
        main.addItem(holder)
    }

    /// Writes the menu bar images, as drawn on a light and a dark bar, for a visual check.
    private func renderIcons(into folder: URL) {
        for (mode, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for (state, inMeeting, dimmed) in [("ready", false, false), ("meeting", true, false), ("off", false, true)] {
                guard let appearance = NSAppearance(named: mode),
                      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 208, pixelsHigh: 176, bitsPerSample: 8,
                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                bitmap.size = NSSize(width: 26, height: 22)
                appearance.performAsCurrentDrawingAppearance {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                    (name == "light" ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.15, alpha: 1)).setFill()
                    NSRect(x: 0, y: 0, width: 26, height: 22).fill()
                    let image = AppController.statusImage(inMeeting: inMeeting, dimmed: dimmed)
                    let rect = NSRect(x: 4, y: 2, width: 18, height: 18)
                    if image.isTemplate {
                        // the menu bar tints a template image like this
                        let tinted = NSImage(size: rect.size, flipped: false) { bounds in
                            image.draw(in: bounds)
                            NSColor.labelColor.set(); bounds.fill(using: .sourceAtop)
                            return true
                        }
                        tinted.draw(in: rect)
                    } else {
                        image.draw(in: rect)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
                try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("menubar-\(name)-\(state).png"))
            }
        }
    }
    #endif

    /// The supplied 18 pt template image, as it is. In a meeting it sits dark on a filled yellow square,
    /// which reads on a light and on a dark menu bar.
    static func statusImage(inMeeting: Bool, dimmed: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        // image(forResource:) picks up MenuBar.png and MenuBar@2x.png as one image
        let base = (Bundle.main.image(forResource: "MenuBar")?.copy() as? NSImage)
            ?? NSImage(systemSymbolName: "note.text", accessibilityDescription: "gist")!
        base.size = size
        base.isTemplate = true
        if !inMeeting && !dimmed { return base }
        let image = NSImage(size: size, flipped: false) { bounds in
            let box = inMeeting ? bounds.insetBy(dx: 2, dy: 2) : bounds
            let tinted = NSImage(size: box.size, flipped: false) { inner in
                base.draw(in: inner)
                (inMeeting ? Ink.onIcon : NSColor.labelColor).set()
                inner.fill(using: .sourceAtop)
                return true
            }
            if inMeeting {
                Ink.iconYellow.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: Radius.row, yRadius: Radius.row).fill()
            }
            tinted.draw(in: box, from: .zero, operation: .sourceOver, fraction: inMeeting ? 1 : 0.4)
            return true
        }
        image.isTemplate = false
        return image
    }

    // MARK: actions

    private func operate(_ title: String, _ arguments: [String], progress: ((String) -> Void)? = nil) async throws -> ScriptResult {
        if let busy { throw GistError("Still working: \(busy). Try again in a moment.") }
        busy = title
        rebuild()
        let result = await config.script(arguments) { line in
            Task { @MainActor in progress?(line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "gist", with: "gist")) }
        }
        busy = nil
        let stamp = Date().formatted(date: .omitted, time: .standard)
        log = String((log + "\n\(stamp)  \(arguments.joined(separator: " "))\n\(result.output)").suffix(20000))
        await refresh()
        if !result.succeeded { throw GistError(result.problem) }
        return result
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { alert("That did not work", error.localizedDescription) }
        }
    }

    private func noteFallback(_ result: ScriptResult) {
        if result.usedFallback {
            alert("Using the fallback", "The chosen speech engine could not start, so Whisper small is running.\n\(result.problem)")
        }
    }

    func startTranscription() {
        perform { [self] in noteFallback(try await operate("Starting transcription", ["start"])) }
    }

    /// What "Add" needs: a status read now, and the control script.
    func freshSnapshot() async -> Snapshot {
        snapshot = await client.snapshot()
        rebuild()
        return snapshot
    }

    func control(_ arguments: [String]) async throws -> ScriptResult {
        var title = "Starting transcription"
        if arguments.first == "engine", let engine = arguments.last.flatMap(Engine.init(rawValue:)) { title = "Switching to \(engine.title)" }
        if arguments.first == "privacy" { title = "Checking privacy settings" }
        return try await operate(title, arguments)
    }

    func stopTranscription(quitDocker: Bool) {
        perform { [self] in
            snapshot = await client.snapshot()
            if !snapshot.bots.isEmpty || (snapshot.isUp && !snapshot.botsKnown) {
                let who = snapshot.botsKnown ? "gist is in a meeting. " : "gist could not check whether it is in a meeting. "
                guard confirm("Stop anyway?", who + "Stopping ends live transcription.", "Stop") else { return }
                for bot in snapshot.bots { try await client.removeBot(bot) }
                if !snapshot.bots.isEmpty { try await Task.sleep(nanoseconds: 5_000_000_000) }
            }
            // keep the last words before the service goes away
            await store.sync(up: snapshot.isUp ? true : nil)
            _ = try await operate("Stopping transcription", quitDocker ? ["stop", "--quit-docker"] : ["stop"])
        }
    }

    func confirmRemove(_ meeting: Meeting) {
        guard confirm("Remove gist from the meeting?", "\(meeting.platformName): gist leaves and the transcript ends here.", "Remove") else { return }
        perform { [self] in
            try await client.removeBot(meeting)
            try await Task.sleep(nanoseconds: 2_000_000_000)
            await refresh()
        }
    }

    func chooseEngine(_ value: Engine) {
        if value.rawValue == snapshot.preferred || busy != nil || !snapshot.bots.isEmpty { return }
        if snapshot.isUp {
            guard confirm("Switch to \(value.label)?", "Transcription restarts for about half a minute. Meetings and notes are kept.", "Switch") else { return }
        }
        perform { [self] in
            noteFallback(try await operate("Switching to \(value.title)", ["engine", value.rawValue]))
            snapshot = await client.snapshot()
        }
    }

    func deleteMeeting(_ id: String) {
        guard let target = store.rows.first(where: { $0.id == id }), !target.isActive else { return }
        guard confirm("Delete this meeting?",
                      "“\(target.shortTitle())” (\(target.platformAndDay())): its transcript and notes are removed from gist. The transcription service keeps its own database copy.",
                      "Delete") else { return }
        store.delete(id)
    }

    private func step(_ offset: Int) {
        guard let index = store.rows.firstIndex(where: { $0.id == store.selection }) else { return }
        let next = min(max(index + offset, 0), store.rows.count - 1)
        store.select(store.rows[next].id)
        showMain(activate: true)
    }

    private func fileName(_ suffix: String) -> String {
        let title = store.entry.map { $0.shortTitle(speakers: store.speakers) + ($0.start.map { " - " + GistText.day($0) } ?? "") } ?? "meeting"
        return String(title.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression).prefix(90)) + suffix
    }

    func exportNotes() {
        guard let text = store.markdown, let target = chooseSavePlace(fileName(".md"), type: .plainText, message: "") else { return }
        do { try text.write(to: target, atomically: true, encoding: .utf8) } catch { alert("Export", error.localizedDescription) }
    }

    func exportTranscript() {
        guard !store.lines.isEmpty, let target = chooseSavePlace(fileName(" transcript.txt"), type: .plainText, message: "") else { return }
        do { try store.transcriptText.write(to: target, atomically: true, encoding: .utf8) } catch { alert("Export", error.localizedDescription) }
    }

    func copyTranscript() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.transcriptText, forType: .string)
    }

    private func openGuide() {
        if !NSWorkspace.shared.open(config.guide) { alert("Guide", "The guide is at \(config.guide.path)") }
    }

    // MARK: windows and dialogs

    /// Brings the app forward after a choice. Test builds can stay in the background.
    private func comeForward() {
        #if TESTHOOKS
        if ProcessInfo.processInfo.environment["GIST_MENU_QUIET"] != nil { return }
        #endif
        NSApp.activate(ignoringOtherApps: true)
    }

    private func paperWindow(_ title: String, _ view: some View, resizable: Bool) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            : [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Ink.bg
        window.toolbar = NSToolbar()           // empty: it only gives the window buttons a 40 pt bar
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    func showMain(activate: Bool) {
        if mainWindow == nil {
            let window = paperWindow("gist", MainView(app: self, store: store), resizable: true)
            window.setContentSize(NSSize(width: 1080, height: 720))
            window.center()
            #if !TESTHOOKS
            window.setFrameAutosaveName("gist.main")
            #endif
            mainWindow = window
        }
        if activate { comeForward() }
        let first = mainWindow?.isVisible == false
        mainWindow?.makeKeyAndOrderFront(nil)
        // nothing is being typed until the user clicks into something
        if first { DispatchQueue.main.async { [weak self] in self?.mainWindow?.makeFirstResponder(nil) } }
    }

    func showAdd() {
        showMain(activate: true)
        join.reset()
        addingMeeting = true
    }

    /// After a bot is sent: close the add sheet and put the meeting that just started in front. The row may
    /// appear a moment later, so the store keeps the request until its next refresh.
    func finishJoin(_ meeting: Meeting?) {
        addingMeeting = false
        join.message = ""
        if let meeting { store.focus(live: meeting) }
        Task { await refresh() }
    }

    func showSettings() {
        if settingsWindow == nil { settingsWindow = paperWindow("gist Settings", SettingsView(app: self, store: store), resizable: false) }
        comeForward()
        settingsWindow?.makeKeyAndOrderFront(nil)
        Task { await refresh() }
    }

    private func showLog() {
        logWindow?.close()
        let text = log.isEmpty ? "Nothing has been run from this app yet." : log
        let view = ScrollView { Text(text).font(.gist(12)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12) }.frame(width: 620, height: 380)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "gist Activity Log"
        window.isReleasedWhenClosed = false
        window.center()
        logWindow = window
        comeForward()
        window.makeKeyAndOrderFront(nil)
    }

    /// Asks where to save a file; it is the user's choice every time.
    func chooseSavePlace(_ name: String, type: UTType, message: String) -> URL? {
        #if TESTHOOKS
        if let folder = ProcessInfo.processInfo.environment["GIST_MENU_DIALOGS"] {
            _ = scriptedAnswer("Save place: \(name)", message)
            return URL(fileURLWithPath: folder).appendingPathComponent("saved-" + name)
        }
        #endif
        comeForward()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.message = message
        panel.allowedContentTypes = [UTType(filenameExtension: (name as NSString).pathExtension) ?? type]
        return panel.runModal() == .OK ? panel.url : nil
    }

    #if TESTHOOKS
    /// Test builds can answer dialogs from a file instead of showing them (title and answer are logged).
    func scriptedAnswer(_ title: String, _ text: String) -> Bool? {
        guard let folder = ProcessInfo.processInfo.environment["GIST_MENU_DIALOGS"] else { return nil }
        let answer = (try? String(contentsOfFile: folder + "/answer", encoding: .utf8))?.hasPrefix("yes") ?? false
        let path = folder + "/dialogs.log"
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + "\(title) | \(text.replacingOccurrences(of: "\n", with: " ")) -> \(answer ? "yes" : "no")\n")
            .write(toFile: path, atomically: true, encoding: .utf8)
        return answer
    }
    #endif

    func alert(_ title: String, _ text: String) {
        #if TESTHOOKS
        if scriptedAnswer(title, text) != nil { return }
        #endif
        comeForward()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    func confirm(_ title: String, _ text: String, _ action: String) -> Bool {
        #if TESTHOOKS
        if let answer = scriptedAnswer(title, text) { return answer }
        #endif
        comeForward()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }
}

private final class Block: NSObject {
    let run: () -> Void
    let enabled: (() -> Bool)?
    init(_ run: @escaping () -> Void, _ enabled: (() -> Bool)? = nil) { self.run = run; self.enabled = enabled }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    if let id = Bundle.main.bundleIdentifier,
       NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
        NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?.activate()
        exit(0)  // already running
    }
    let controller = AppController()
    app.delegate = controller
    app.setActivationPolicy(.regular)
    withExtendedLifetime(controller) { app.run() }
}
