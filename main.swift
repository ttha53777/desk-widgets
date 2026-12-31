import AppKit
import WebKit

// MARK: Settings
let dayStartHour = 8        // the hours-left tile runs from here...
let dayEndHour = 24         // ...to here (24 is midnight)
let resetHour = 4           // a new day starts at 4 AM, so late nights count for the day before

/// The current time. DESKWIDGETS_NOW (unix seconds) sets a pretend start time for testing.
let timeShift = ProcessInfo.processInfo.environment["DESKWIDGETS_NOW"].flatMap(Double.init).map { $0 - Date().timeIntervalSince1970 } ?? 0
func now() -> Date { Date().addingTimeInterval(timeShift) }

// MARK: State
struct Day: Codable { var applied = 0; var studied = false; var contributions: Int?; var studyMinutes: Int? }

final class Store {
    let file: URL, dir: URL
    private(set) var days: [String: Day] = [:]

    init() {
        let env = ProcessInfo.processInfo.environment["DESKWIDGETS_DATA"]
        dir = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DeskWidgets")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("history.json")
        if let data = try? Data(contentsOf: file) {
            if let d = try? JSONDecoder().decode([String: Day].self, from: data) { days = d }
            else { try? FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("history-unreadable-\(Int(Date().timeIntervalSince1970)).json")) }
        }
    }
    static func start(of now: Date = now()) -> Date {
        let cal = Calendar.current
        let today = cal.date(bySettingHour: resetHour, minute: 0, second: 0, of: now)!
        return now >= today ? today : cal.date(byAdding: .day, value: -1, to: today)!
    }
    static func key(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    var today: Day {
        get { days[Store.key(Store.start())] ?? Day() }
        set { days[Store.key(Store.start())] = newValue; save() }
    }
    // GitHub's days change at midnight, not 4 AM, so contributions go by the calendar date.
    var contributions: Int { days[Store.key(now())]?.contributions ?? 0 }
    func setContributions(_ n: Int, on day: String) {
        guard days[day]?.contributions != n else { return }
        days[day, default: Day()].contributions = n; save()
    }
    private func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try enc.encode(days).write(to: file, options: .atomic) } catch { NSLog("DeskWidgets: could not save: \(error)") }
    }
}

// MARK: Contributions
/// Today's GitHub contributions. The official count can lag, so this also adds up today's
/// commits and new repos, and uses whichever is higher.
final class Contributions {
    private let queue = DispatchQueue(label: "contributions")
    private var last = Date.distantPast
    private let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Calls back with nil when GitHub can't be reached.
    func refresh(force: Bool = false, minAge: Double = 175, done: @escaping (Int?, String) -> Void) {
        queue.async { [self] in
            guard force || Date().timeIntervalSince(last) > minAge else { return }
            last = Date()
            let day = Store.key(now()), iso = ISO8601DateFormatter()
            iso.timeZone = .current
            let from = Calendar.current.startOfDay(for: now())
            let start = iso.string(from: from), end = iso.string(from: Calendar.current.date(byAdding: .day, value: 1, to: from)!.addingTimeInterval(-1))
            let query = """
            {viewer{contributionsCollection(from:"\(start)",to:"\(end)"){contributionCalendar{weeks{contributionDays{date contributionCount}}}}
            repositories(first:20,ownerAffiliations:OWNER,isFork:false,orderBy:{field:CREATED_AT,direction:DESC}){nodes{createdAt}}}}
            """
            var first: [Int]?, commits: [Int]?
            let group = DispatchGroup()
            DispatchQueue.global(qos: .utility).async(group: group) { [self] in
                first = numbers(["api", "graphql", "-f", "query=\(query)", "--jq",
                    "[([.data.viewer.contributionsCollection.contributionCalendar.weeks[].contributionDays[]|select(.date==\"\(day)\").contributionCount]|add // 0),([.data.viewer.repositories.nodes[]|select((.createdAt|fromdate)>=\(Int(from.timeIntervalSince1970)))]|length)]|join(\" \")"])
            }
            commits = numbers(["api", "-X", "GET", "search/commits", "-f", "q=author:@me author-date:>=\(start)", "--jq", ".total_count"])
            group.wait()
            let counts = [first?.first, commits?.first.map { $0 + (first?.last ?? 0) }].compactMap { $0 }
            DispatchQueue.main.async { done(counts.max(), day) }
        }
    }
    private func numbers(_ args: [String]) -> [Int]? { gh.flatMap { run($0, args) }?.split(separator: " ").compactMap { Int($0) } }
    private func run(_ exe: String, _ args: [String]) -> String? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let kill = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: kill)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); kill.cancel()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: Window
final class DeskPanel: NSPanel { override var canBecomeKey: Bool { true } }

final class DeskWebView: WKWebView {
    var onRefresh: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
        let r = NSMenuItem(title: "Refresh Contributions", action: #selector(refresh), keyEquivalent: ""); r.target = self
        menu.addItem(r); menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Desk Widgets", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }
    @objc func refresh() { onRefresh() }
}

/// Puts the web views in one process instead of one each, which saves a lot of memory.
func shareProcess(_ conf: WKWebViewConfiguration, with other: WKWebView?) {
    let s = Selector(("_setRelatedWebView:"))
    guard let other, conf.responds(to: s) else { return }
    conf.processPool = other.configuration.processPool
    conf.perform(s, with: other)
}

final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    let store = Store(), contributions = Contributions()
    var panel: DeskPanel!, web: DeskWebView!, loaded = false
    var clockPanel: DeskPanel!, clock: DeskWebView!, notch: Notch!
    let snapshot: [String]? = CommandLine.arguments.firstIndex(of: "--snapshot").map { Array(CommandLine.arguments[($0 + 1)...]) }

    var awake: NSObjectProtocol?
    func applicationDidFinishLaunching(_ n: Notification) {
        // Without this macOS naps the app whenever other windows cover it. The Mac can still sleep.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Keeping the widgets up to date")
        (panel, web) = makePanel(part: "tiles")
        web.configuration.userContentController.add(self, name: "act")
        web.navigationDelegate = self
        web.onRefresh = { [weak self] in self?.refreshContributions(force: true) }
        (clockPanel, clock) = makePanel(part: "clock")
        clock.navigationDelegate = self
        clockPanel.ignoresMouseEvents = true   // the clock is just print on the wallpaper
        place()
        notch = Notch(store: store, testing: snapshot != nil, sibling: web) { [weak self] in self?.push() }
        let html = Bundle.main.url(forResource: "widgets", withExtension: "html")!
        for (p, w) in [(panel!, web!), (clockPanel!, clock!)] {
            p.orderFrontRegardless()
            w.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        }

        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            guard let self, !self.notch.fullScreen else { return }   // nobody can see the desktop, catch up when it's back
            self.push(); self.refreshContributions()
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        if snapshot == nil { refreshContributions(force: true) }
    }
    func applicationWillTerminate(_ n: Notification) { notch?.stopMedia() }
    @objc func spaceChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.clock.evaluateJavaScript("run(\(!self.notch.fullScreen));0")
            guard !self.notch.fullScreen else { return }
            self.push(); self.refreshContributions(minAge: 55)
        }
    }
    @objc func woke() { push(); refreshContributions(force: true) }

    func makePanel(part: String) -> (DeskPanel, DeskWebView) {
        let conf = WKWebViewConfiguration()
        shareProcess(conf, with: web)
        let js = "window.part='\(part)';window.still=\(snapshot != nil)"
        conf.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let w = DeskWebView(frame: .zero, configuration: conf)
        w.setValue(false, forKey: "drawsBackground")
        let p = DeskPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        // Just above the desktop icons, below every normal window.
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.contentView = w
        return (p, w)
    }
    /// Positions are measured from the top left of a 1440 x 900 screen and scale with the display.
    @objc func place() {
        guard let f = NSScreen.screens.first?.frame else { return }
        let k = min(f.width / 1440, f.height / 900)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: f.minX + x * k, y: f.maxY - (y + h) * k, width: w * k, height: h * k)
        }
        clockPanel.setFrame(rect(0, 40, 680, 320), display: true)
        panel.setFrame(rect(24, 367, 637.5, 400), display: true)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if w === clock, snapshot == nil { spaceChanged() }
        guard w === web else { return }
        loaded = true; push()
        if snapshot != nil { refreshContributions(force: true) }
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { if w === web { loaded = false }; w.reload() }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        var d = store.today
        switch m.body as? String {
        case "more": d.applied += 1
        case "less": d.applied = max(0, d.applied - 1)
        case "study": d.studied.toggle()
        default: return
        }
        store.today = d; push()
    }
    func refreshContributions(force: Bool = false, minAge: Double = 175) {
        contributions.refresh(force: force, minAge: minAge) { [self] n, day in
            if let n { store.setContributions(n, on: day) }
            push()
            if let s = snapshot, !snapped { snapped = true; takeSnapshot(s) }
        }
    }
    func push() {
        notch?.push()
        if snapshot == nil { clock.evaluateJavaScript("tick()") }
        guard loaded else { return }
        let d = store.today, cal = Calendar.current, start = Store.start()
        let midnight = cal.startOfDay(for: start)
        func at(_ h: Int) -> Date { cal.date(bySettingHour: h % 24, minute: 0, second: 0, of: cal.date(byAdding: .day, value: h / 24, to: midnight)!)! }
        let open = at(dayStartHour), close = at(dayEndHour)
        let mins = Int(max(0, close.timeIntervalSince(max(now(), open))) / 60 + 0.999)
        let hours = (mins + 59) / 60   // a window goes dark once its hour is over
        let text = mins >= 60 || mins == 0 ? "\(mins / 60)h" : "\(mins)m"
        let extra = mins >= 60 && mins % 60 > 0 ? "\(mins % 60)m " : ""
        web.evaluateJavaScript("update({applied:\(d.applied),contributions:\(store.contributions),study:\(d.studied),hours:\(hours),timeText:'\(text)',minText:'\(extra)',label:'\(now() < open ? "today" : "left")',night:\(mins == 0)})")
    }

    // Test hook: --snapshot out.png [javascript for the tiles] [for the clock] [for the notch]
    var snapped = false
    func takeSnapshot(_ a: [String]) {
        web.evaluateJavaScript((a.count > 1 ? a[1] : "") + ";0") { _, e in
            if let e { print("js error:", e) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.save(self.web, a[0]) {
                    self.save(self.clock, a[0] + ".clock.png") { self.save(self.notch.web, a[0] + ".notch.png") {
                        print("today", self.store.today, "contributions", self.store.contributions, self.panel.frame, self.clockPanel.frame); exit(0)
                    } }
                }
            }
        }
        if a.count > 3 { notch.web.evaluateJavaScript(a[3]) { r, e in print("notch js:", r ?? "nil", e.map { "\($0)" } ?? "") } }
        if a.count > 2 { clock.evaluateJavaScript(a[2]) { r, e in print("clock js:", r ?? "nil", e.map { "\($0)" } ?? "") } }
    }
    func save(_ w: WKWebView, _ path: String, then: @escaping () -> Void) {
        w.takeSnapshot(with: nil) { img, _ in
            if let t = img?.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            then()
        }
    }
}

// Test hook: --parse <title> <url> [saved page]
if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--parse" {
    let p = checkPage(title: CommandLine.arguments[2], url: CommandLine.arguments[3])
    print(p.kind, "|", p.company, "|", p.role, "|", p.unsure ? "look at \(labelAddress(CommandLine.arguments[3])?.absoluteString ?? "nothing")" : "sure")
    if CommandLine.arguments.count > 4 { print(readLabel((try? String(contentsOfFile: CommandLine.arguments[4], encoding: .utf8)) ?? "").map { "\($0.kind) | \($0.company) | \($0.role)" } ?? "no label") }
    exit(0)
}

// Test hook: --video <song> <tab title> <url>
if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--video" { print(youtubeID(song: CommandLine.arguments[2], tabs: [[CommandLine.arguments[3], CommandLine.arguments[4]]]) ?? "none"); exit(0) }

let id = Bundle.main.bundleIdentifier ?? "", me = ProcessInfo.processInfo.processIdentifier
if !CommandLine.arguments.contains("--snapshot"), NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != me }) { exit(0) }
signal(SIGPIPE, SIG_IGN)   // the music helper closing early should not take the app with it
let app = NSApplication.shared, delegate = App()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
