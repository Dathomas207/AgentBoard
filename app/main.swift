// Agentboard: an always-on desk display for coding agents, calendar, mail and tasks.
//
// This file is the native half: the window, the calendar store, Apple Mail, the agent
// feed and saved data. The screen itself is web/, shown in a WKWebView. The two talk
// through one message handler ("board") and one push function (window.receive).

import AppKit
import EventKit
import ServiceManagement
import WebKit

let support: URL = {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Agentboard")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()

// MARK: - Running commands

struct Output {
    var code: Int32
    var out: String
    var err: String
}

/// Runs a program off the main thread and calls back on it.
func run(_ path: String, _ args: [String], input: String? = nil, environment: [String: String]? = nil,
         timeout: TimeInterval = 30, done: @escaping (Output) -> Void) {
    DispatchQueue.global().async {
        let process = Process(), out = Pipe(), err = Pipe(), stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.currentDirectoryURL = support
        if let environment = environment { process.environment = environment }
        process.standardOutput = out
        process.standardError = err
        process.standardInput = stdin
        do { try process.run() } catch {
            let message = error.localizedDescription
            DispatchQueue.main.async { done(Output(code: -1, out: "", err: message)) }
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
        }
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if let input = input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try? stdin.fileHandleForWriting.close()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        let result = Output(code: process.terminationStatus,
                            out: String(decoding: outData, as: UTF8.self),
                            err: String(decoding: errData, as: UTF8.self))
        DispatchQueue.main.async { done(result) }
    }
}

// MARK: - Calendars (every account in System Settings > Internet Accounts)

final class Calendars {
    let store = EKEventStore()
    var changed: ([String: Any]) -> Void = { _ in }
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func start() {
        guard timer == nil else { return publish() }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) {
            [weak self] _ in self?.publish()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.store.refreshSourcesIfNecessary()
            self?.publish()
        }
        if allowed { return publish() }
        changed(["error": "asking"])
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async { self?.publish() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }

    func publish() {
        guard timer != nil else { return }
        guard allowed else { return changed(["error": "access"]) }
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start)!
        let calendars = store.calendars(for: .event).filter { $0.type != .birthday }
        var events: [[String: Any]] = []
        if !calendars.isEmpty {
            let match = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            for event in store.events(matching: match) {
                if let item = describe(event) { events.append(item) }
            }
        }
        let accounts = Set(calendars.filter { $0.type != .subscription }.compactMap { $0.source?.title })
        let writable: [[String: Any]] = calendars.filter { $0.allowsContentModifications }.map {
            ["id": $0.calendarIdentifier, "name": "\($0.title), \($0.source?.title ?? "")"]
        }
        changed(["events": events, "accounts": accounts.sorted(), "writable": writable])
    }

    private func describe(_ event: EKEvent) -> [String: Any]? {
        if event.status == .canceled { return nil }
        let mine = event.attendees?.first(where: { $0.isCurrentUser })?.participantStatus
        if mine == .declined { return nil }
        let unsure = mine == .pending || mine == .tentative || event.status == .tentative
        var item: [String: Any] = [:]
        item["id"] = event.eventIdentifier ?? ""
        item["name"] = event.title ?? "Untitled"
        item["start"] = event.startDate.timeIntervalSince1970 * 1000
        item["end"] = event.endDate.timeIntervalSince1970 * 1000
        item["all"] = event.isAllDay
        item["free"] = event.availability == .free
        item["away"] = event.availability == .unavailable
        item["maybe"] = unsure
        item["account"] = event.calendar?.source?.title ?? ""
        item["join"] = joinLink(event)
        return item
    }

    private func joinLink(_ event: EKEvent) -> String {
        let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        let pattern = "https://[^\\s<>\"]*(teams\\.microsoft|zoom\\.us|meet\\.google|webex)[^\\s<>\"]*"
        guard let range = text.range(of: pattern, options: .regularExpression) else { return "" }
        return String(text[range])
    }

    /// Adds a block, or changes the one with this id. Returns the event's id.
    func save(id: String?, title: String, start: Double, minutes: Double, calendar: String?) throws -> String {
        guard allowed else { throw Problem("Calendar access is off.") }
        let event: EKEvent
        if let id = id, !id.isEmpty {
            guard let found = store.event(withIdentifier: id) else {
                throw Problem("That calendar block no longer exists.")
            }
            event = found
        } else {
            event = EKEvent(eventStore: store)
            let chosen = calendar.flatMap { store.calendar(withIdentifier: $0) }
            guard let target = chosen ?? store.defaultCalendarForNewEvents else {
                throw Problem("There is no calendar that can be written to.")
            }
            event.calendar = target
        }
        event.title = title
        event.startDate = Date(timeIntervalSince1970: start / 1000)
        event.endDate = event.startDate.addingTimeInterval(minutes * 60)
        try store.save(event, span: .thisEvent, commit: true)
        return event.eventIdentifier ?? ""
    }

    func remove(id: String) throws {
        if let event = store.event(withIdentifier: id) {
            try store.remove(event, span: .thisEvent, commit: true)
        }
    }
}

struct Problem: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

// MARK: - Mail (every inbox in Apple Mail)

/// Prints the newest inbox headers as JSON and exits. Runs as its own process
/// (Agentboard --mail) because AppleScript blocks the thread it runs on.
/// Read only: sender, subject, date and read status. Never message text.
func printMail() {
    let source = """
    with timeout of 60 seconds
    tell application id "com.apple.mail"
        set out to {}
        set boxes to {}
        try
            set boxes to mailboxes of inbox
        end try
        if (count of boxes) is 0 then
            repeat with a in accounts
                repeat with n in {"INBOX", "Inbox"}
                    try
                        set end of boxes to (get mailbox (contents of n) of a)
                        exit repeat
                    end try
                end repeat
            end repeat
        end if
        repeat with b in boxes
            try
                set a to account of b
                set n to count of messages of b
                if n > 25 then set n to 25
                if n is 0 then
                    set end of out to {name of a, {}, {}, {}, {}, {}, {}}
                else
                    set h to {}
                    try
                        set h to all headers of messages 1 thru n of b
                    end try
                    set end of out to {name of a, sender of messages 1 thru n of b, subject of messages 1 thru n of b, date received of messages 1 thru n of b, read status of messages 1 thru n of b, message id of messages 1 thru n of b, h}
                end if
            end try
        end repeat
        return out
    end tell
    end timeout
    """
    func list(_ d: NSAppleEventDescriptor?) -> [NSAppleEventDescriptor] {
        guard let d = d, d.descriptorType == typeAEList, d.numberOfItems > 0 else { return [] }
        return (1...d.numberOfItems).compactMap { d.atIndex($0) }
    }
    func finish(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object) {
            FileHandle.standardOutput.write(data)
        }
    }
    var failure: NSDictionary?
    guard let result = NSAppleScript(source: source)?.executeAndReturnError(&failure), failure == nil else {
        let code = failure?[NSAppleScript.errorNumber] as? Int ?? 0
        let text = failure?[NSAppleScript.errorMessage] as? String ?? "Mail did not answer"
        return finish(["error": code == -1743 ? "access" : text])
    }
    var accounts: [String] = []
    var mails: [[String: Any]] = []
    for box in list(result) {
        let name = box.atIndex(1)?.stringValue ?? "Mail"
        if !accounts.contains(name) { accounts.append(name) }
        let senders = list(box.atIndex(2)), subjects = list(box.atIndex(3)), dates = list(box.atIndex(4))
        let read = list(box.atIndex(5)), ids = list(box.atIndex(6)), headers = list(box.atIndex(7))
        let count = [senders.count, subjects.count, dates.count, read.count, ids.count].min() ?? 0
        for i in 0..<count {
            guard let when = dates[i].dateValue else { continue }
            let head = i < headers.count ? (headers[i].stringValue ?? "").lowercased() : ""
            var mail: [String: Any] = [:]
            mail["from"] = senders[i].stringValue ?? ""
            mail["subject"] = subjects[i].stringValue ?? ""
            mail["date"] = when.timeIntervalSince1970 * 1000
            mail["read"] = read[i].booleanValue
            mail["id"] = ids[i].stringValue ?? ""
            mail["bulk"] = head.contains("list-unsubscribe:") || head.contains("precedence: bulk")
            mail["account"] = name
            mails.append(mail)
        }
    }
    finish(["accounts": accounts, "mails": mails])
}

final class Mail {
    var changed: ([String: Any]) -> Void = { _ in }
    private var timer: Timer?
    private var busy = false

    func start() {
        if timer == nil {
            changed(["error": "asking"])
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.read() }
        }
        read()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func openMail() {
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.hides = true
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: options) { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.read() }
        }
    }

    private func read() {
        guard timer != nil, !busy else { return }
        // Asking a closed Mail for its messages would open it again, so only ask while it runs.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty else {
            return changed(["error": "closed"])
        }
        busy = true
        run(Bundle.main.executablePath ?? CommandLine.arguments[0], ["--mail"], timeout: 70) { [weak self] result in
            guard let self = self else { return }
            self.busy = false
            guard self.timer != nil else { return }
            let data = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any]
            self.changed(data ?? ["error": "Mail did not answer"])
        }
    }
}

// MARK: - Agents (hooks in Claude Code and Codex, received by agentfeed.py)

final class Agents {
    var changed: ([String: Any]) -> Void = { _ in }
    private var process: Process?
    private var timer: Timer?
    private let script = Bundle.main.url(forResource: "agentfeed", withExtension: "py")?.path ?? ""
    private let python = "/usr/bin/python3"

    func start() {
        guard process == nil else { return }
        let child = Process(), err = Pipe()
        child.executableURL = URL(fileURLWithPath: python)
        child.arguments = [script, "serve"]
        child.standardError = err
        child.standardOutput = FileHandle.nullDevice
        child.terminationHandler = { [weak self] _ in
            let text = String(decoding: err.fileHandleForReading.availableData, as: UTF8.self)
            DispatchQueue.main.async {
                self?.process = nil
                let busy = text.contains("PORT_IN_USE")
                self?.changed(["error": busy ? "port" : "The agent feed stopped. \(text.suffix(200))"])
            }
        }
        do {
            try child.run()
            process = child
        } catch {
            return changed(["error": "Python 3 could not start: \(error.localizedDescription)"])
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.read() }
        }
    }

    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
    }

    private func read() {
        guard process != nil,
              let data = try? Data(contentsOf: support.appendingPathComponent("state.json")),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let now = state["now"] as? Double, Date().timeIntervalSince1970 - now < 15 else { return }
        changed(state)
    }

    /// `install claude`, `uninstall chatgpt`, `status`...
    func command(_ args: [String], done: @escaping (Output) -> Void) {
        run(python, [script] + args, timeout: 20, done: done)
    }
}

// MARK: - Window

final class BoardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, WKScriptMessageHandlerWithReply, WKNavigationDelegate, NSWindowDelegate {
    let calendars = Calendars(), mail = Mail(), agents = Agents()
    var window: BoardWindow!
    var web: WKWebView!
    var statusItem: NSStatusItem!
    var badgeTimer: Timer?
    var saved: [String: Any] = [:]
    var sessions: [[String: Any]] = []
    var claude: (path: String, environment: [String: String])?
    let savedFile = support.appendingPathComponent("board.json")
    let demo = CommandLine.arguments.firstIndex(of: "--demo").map { i in
        CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "agentboard.png"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if demo != nil { print("Launched") }
        if demo == nil && runningFromDiskImage() { return }
        if let data = try? Data(contentsOf: savedFile),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            saved = object
        }
        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "board")
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 2560, height: 690), configuration: config)
        web.navigationDelegate = self
        web.underPageBackgroundColor = NSColor(red: 0.102, green: 0.102, blue: 0.098, alpha: 1)
        window = BoardWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = "Agentboard"
        window.isReleasedWhenClosed = false
        window.backgroundColor = web.underPageBackgroundColor
        window.contentView = web
        window.delegate = self
        if demo != nil { print("Window ready") }
        buildMenus()

        let page = Bundle.main.resourceURL!.appendingPathComponent("web/index.html").absoluteURL
        if demo != nil {
            var parts = URLComponents(url: page, resolvingAgainstBaseURL: true)!
            parts.fragment = "demo"
            web.loadFileURL(parts.url!, allowingReadAccessTo: page.deletingLastPathComponent())
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                print("The page did not load")
                exit(1)
            }
            return
        }
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        place()
        window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.place() }
        calendars.changed = { [weak self] in self?.push("calendar", $0) }
        mail.changed = { [weak self] in self?.push("mail", $0) }
        agents.changed = { [weak self] in self?.push("agents", $0) }
    }

    /// The agent hooks point at files inside the app, so it has to sit somewhere permanent.
    /// macOS runs a downloaded app from an "AppTranslocation" folder until it is moved.
    func runningFromDiskImage() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return false }
        print("Not in Applications")
        let alert = NSAlert()
        alert.messageText = "Move Agentboard to Applications first"
        alert.informativeText = "Drag the Agentboard icon onto the Applications folder, then open it from there."
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSApp.terminate(nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { agents.stop() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// The screen picked in Settings, or the first very wide one.
    func boardScreen() -> (screen: NSScreen, strip: Bool)? {
        let choice = (saved["settings"] as? [String: Any])?["screen"] as? String ?? "auto"
        if choice == "window" { return nil }
        if let named = NSScreen.screens.first(where: { $0.localizedName == choice }) { return (named, true) }
        let wide = NSScreen.screens.first { $0.frame.width / max($0.frame.height, 1) > 3 }
        return wide.map { ($0, true) }
    }

    /// Fills the strip screen with no frame, or becomes an ordinary window without one.
    func place() {
        if let (screen, _) = boardScreen() {
            window.styleMask = [.borderless]
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenNone]
            window.setFrame(screen.visibleFrame, display: true)
        } else {
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.collectionBehavior = []
            if let main = NSScreen.main?.visibleFrame, window.frame.width > main.width || !main.intersects(window.frame) {
                let width = min(1700, main.width - 40), height = min(520, main.height - 40)
                window.setFrame(NSRect(x: main.midX - width / 2, y: main.midY - height / 2,
                                       width: width, height: height), display: true)
            }
        }
    }

    // MARK: Menus

    func buildMenus() {
        let bar = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        let appMenu = NSMenu(), edit = NSMenu(title: "Edit")
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Agentboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        appItem.submenu = appMenu
        editItem.submenu = edit
        bar.addItem(appItem)
        bar.addItem(editItem)
        NSApp.mainMenu = bar

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "Agentboard")
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// The menu bar menu, rebuilt each time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let words = ["needs": "needs you", "error": "stopped by an error", "quiet": "no activity",
                     "working": "working", "done": "your turn"]
        for session in sessions.prefix(10) {
            let status = session["status"] as? String ?? ""
            let project = session["project"] as? String ?? "Session"
            let item = menu.addItem(withTitle: "\(project): \(words[status] ?? status)",
                                    action: #selector(showBoard), keyEquivalent: "")
            item.state = status == "needs" ? .on : .off
            item.toolTip = session["detail"] as? String
        }
        if sessions.isEmpty { menu.addItem(withTitle: "No agents running", action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        menu.addItem(withTitle: window.isVisible ? "Hide Agentboard" : "Show Agentboard",
                     action: #selector(toggleBoard), keyEquivalent: "")
        let screens = NSMenu(), parent = menu.addItem(withTitle: "Show On", action: nil, keyEquivalent: "")
        let current = (saved["settings"] as? [String: Any])?["screen"] as? String ?? "auto"
        let choices = [("auto", "Widest Strip"), ("window", "Ordinary Window")]
            + NSScreen.screens.map { ($0.localizedName, $0.localizedName) }
        for (value, title) in choices {
            let item = screens.addItem(withTitle: title, action: #selector(chooseScreen(_:)), keyEquivalent: "")
            item.representedObject = value
            item.state = value == current ? .on : .off
        }
        parent.submenu = screens
        menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "").state =
            SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Agentboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func toggleBoard() {
        if window.isVisible { window.orderOut(nil) } else { showBoard() }
    }

    @objc func chooseScreen(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String else { return }
        push("screen", ["value": value]) // the page owns the settings and asks for the move
        window.orderFrontRegardless()
    }

    @objc func toggleLogin() {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() } else {
            try? SMAppService.mainApp.register()
        }
    }

    @objc func showBoard() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings() {
        showBoard()
        push("settings", [:])
    }

    // MARK: Page

    func push(_ kind: String, _ data: [String: Any]) {
        if kind == "agents" { showWaiting(data) }
        web.callAsyncJavaScript("window.receive && window.receive(kind, data)", arguments: ["kind": kind, "data": data],
                                in: nil, in: .page, completionHandler: nil)
    }

    /// The menu bar item counts agents that are waiting for an answer.
    func showWaiting(_ data: [String: Any]) {
        sessions = data["sessions"] as? [[String: Any]] ?? []
        let waiting = sessions.filter { $0["status"] as? String == "needs" }.count
        statusItem.button?.title = waiting > 0 ? " \(waiting)" : ""
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let demo = demo else { return }
        print("Page loaded")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.checkDemo(demo) }
    }

    /// --demo: checks that the screen drew the demo data, saves a picture and quits.
    func checkDemo(_ path: String) {
        let probe = "document.querySelectorAll('.card').length + ' agents, ' + document.querySelectorAll('.ev').length"
            + " + ' events, ' + document.querySelectorAll('#mails li').length + ' emails, '"
            + " + document.querySelectorAll('#list li').length + ' tasks'"
        web.evaluateJavaScript(probe) { value, error in
            let drawn = value as? String ?? "nothing: \(error?.localizedDescription ?? "no answer")"
            print("Drew \(drawn)")
            let good = drawn == "4 agents, 6 events, 4 emails, 4 tasks"
            let options = WKSnapshotConfiguration()
            options.afterScreenUpdates = false
            self.web.takeSnapshot(with: options) { image, _ in
                if let tiff = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                   let png = bitmap.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                    print("Wrote \(path), \(bitmap.pixelsWide) x \(bitmap.pixelsHigh)")
                }
                exit(good ? 0 : 1)
            }
            // A Mac with no screen may never answer the picture request.
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                print("No picture: the screen did not answer")
                exit(good ? 0 : 1)
            }
        }
    }

    /// Only the bundled page loads here. Links open in their own apps.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, !url.isFileURL else { return decisionHandler(.allow) }
        if ["https", "message"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        decisionHandler(.cancel)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let name = body["name"] as? String else {
            return replyHandler(nil, "Bad message")
        }
        let args = body["args"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String { args[key] as? String ?? "" }
        let ok: [String: Any] = [:]
        do {
            switch name {
            case "load":
                replyHandler(saved, nil)
            case "save":
                saved = args
                try JSONSerialization.data(withJSONObject: args, options: [.prettyPrinted, .sortedKeys])
                    .write(to: savedFile, options: .atomic)
                replyHandler(ok, nil)
            case "place":
                place()
                replyHandler(ok, nil)
            case "calendar.start": calendars.start(); replyHandler(ok, nil)
            case "calendar.stop": calendars.stop(); replyHandler(ok, nil)
            case "calendar.save":
                let id = try calendars.save(id: args["id"] as? String, title: text("title"),
                                            start: args["start"] as? Double ?? 0,
                                            minutes: args["minutes"] as? Double ?? 30,
                                            calendar: args["calendar"] as? String)
                replyHandler(["id": id], nil)
            case "calendar.remove":
                try calendars.remove(id: text("id"))
                replyHandler(ok, nil)
            case "mail.start": mail.start(); replyHandler(ok, nil)
            case "mail.stop": mail.stop(); replyHandler(ok, nil)
            case "mail.open": mail.openMail(); replyHandler(ok, nil)
            case "agents.start": agents.start(); replyHandler(ok, nil)
            case "agents":
                let verb = text("verb"), source = text("source")
                guard ["status", "install", "uninstall"].contains(verb),
                      source.isEmpty || ["claude", "chatgpt"].contains(source) else {
                    throw Problem("Unknown agent command")
                }
                agents.command([verb] + (source.isEmpty ? [] : [source])) { result in
                    if result.code == 0 { replyHandler(["out": result.out], nil) } else {
                        let why = (result.err + result.out).trimmingCharacters(in: .whitespacesAndNewlines)
                        replyHandler(nil, String(why.suffix(300)))
                    }
                }
            case "apps":
                replyHandler(["apps": installedApps(), "screens": NSScreen.screens.map { $0.localizedName },
                              "login": SMAppService.mainApp.status == .enabled], nil)
            case "badges":
                badges(args["apps"] as? [String] ?? []) { replyHandler($0, nil) }
            case "open":
                try openThing(app: text("app"), url: text("url"), settings: text("settings"))
                replyHandler(ok, nil)
            case "login":
                if args["on"] as? Bool == true { try SMAppService.mainApp.register() } else {
                    try SMAppService.mainApp.unregister()
                }
                replyHandler(ok, nil)
            case "brief.ready":
                findClaude { replyHandler(["ready": $0], nil) }
            case "brief":
                brief(text("prompt")) { answer, problem in replyHandler(answer, problem) }
            default:
                throw Problem("Unknown message \(name)")
            }
        } catch {
            replyHandler(nil, error.localizedDescription)
        }
    }

    // MARK: Apps

    func installedApps() -> [String] {
        var names = Set<String>()
        for folder in ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"] {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where file.hasSuffix(".app") {
                names.insert(String(file.dropLast(4)))
            }
        }
        return names.sorted()
    }

    func openThing(app: String, url: String, settings: String) throws {
        let panes = ["accounts": "com.apple.Internet-Accounts-Settings.extension",
                     "calendars": "com.apple.preference.security?Privacy_Calendars",
                     "automation": "com.apple.preference.security?Privacy_Automation"]
        if let pane = panes[settings], let link = URL(string: "x-apple.systempreferences:" + pane) {
            NSWorkspace.shared.open(link)
        } else if let link = URL(string: url), ["https", "message"].contains(link.scheme ?? "") {
            NSWorkspace.shared.open(link)
        } else if installedApps().contains(app) {
            run("/usr/bin/open", ["-a", app]) { _ in }
        } else {
            throw Problem("That app was not found.")
        }
    }

    /// The unread count each app shows on its Dock icon, where it sets one.
    func badges(_ apps: [String], done: @escaping ([String: String]) -> Void) {
        var found: [String: String] = [:]
        let group = DispatchGroup()
        for app in apps.prefix(8) {
            group.enter()
            run("/usr/bin/lsappinfo", ["info", "-only", "StatusLabel", app], timeout: 4) { result in
                if let range = result.out.range(of: "\"label\"=\"[^\"]{1,6}\"", options: .regularExpression) {
                    found[app] = String(result.out[range].dropFirst(9).dropLast())
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { done(found) }
    }

    // MARK: Briefing, through the Claude Code command line if it is installed

    func findClaude(done: @escaping (Bool) -> Void) {
        if claude != nil { return done(true) }
        // Apps don't inherit the shell's PATH, so ask a login shell where claude is.
        run("/bin/zsh", ["-ilc", "echo \"::$(command -v claude)::$PATH\""], timeout: 10) { [weak self] result in
            let line = result.out.split(separator: "\n").last { $0.hasPrefix("::/") }
            let parts = (line ?? "").components(separatedBy: "::")
            guard parts.count >= 3, FileManager.default.isExecutableFile(atPath: parts[1]) else { return done(false) }
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = parts[2]
            self?.claude = (parts[1], environment)
            done(true)
        }
    }

    func brief(_ prompt: String, done: @escaping ([String: String]?, String?) -> Void) {
        guard let claude = claude else { return done(nil, "Claude Code was not found.") }
        // No tools, no hooks, no MCP servers: it can only read the prompt and answer.
        let args = ["-p", "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"]
        run(claude.path, args, input: prompt, environment: claude.environment, timeout: 120) { result in
            if result.code == 0 { done(["text": result.out], nil) } else {
                let why = (result.err + result.out).trimmingCharacters(in: .whitespacesAndNewlines)
                done(nil, why.isEmpty ? "Claude Code did not answer." : String(why.suffix(200)))
            }
        }
    }
}

// MARK: - Start

if CommandLine.arguments.contains("--mail") {
    printMail()
    exit(0)
}
// By default macOS hides errors raised while an app starts and leaves it running with no
// window. Stopping with a crash report is easier to notice and to fix.
UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
setvbuf(stdout, nil, _IONBF, 0)
NSSetUncaughtExceptionHandler { print("Stopped: \($0.name.rawValue): \($0.reason ?? "")\n\($0.callStackSymbols.prefix(14).joined(separator: "\n"))") }
let application = NSApplication.shared
let delegate = App()
application.delegate = delegate
application.setActivationPolicy(.accessory) // lives in the menu bar, with no Dock icon
application.run()
