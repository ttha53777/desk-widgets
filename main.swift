import AppKit
import WebKit

// MARK: Settings
let dayStartHour = 8        // the hours-left tile runs from here...
let dayEndHour = 23         // ...to here
let resetHour = 4           // a new day starts at 4 AM, so late nights count for the day before

// MARK: State
struct Day: Codable { var applied = 0; var studied = false; var contributions: Int? }

final class Store {
    let file: URL
    private(set) var days: [String: Day] = [:]

    init() {
        let env = ProcessInfo.processInfo.environment["DESKWIDGETS_DATA"]
        let dir = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DeskWidgets")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("history.json")
        if let data = try? Data(contentsOf: file) {
            if let d = try? JSONDecoder().decode([String: Day].self, from: data) { days = d }
            else { try? FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("history-unreadable-\(Int(Date().timeIntervalSince1970)).json")) }
        }
    }
    static func start(of now: Date = Date()) -> Date {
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
    var contributions: Int { days[Store.key(Date())]?.contributions ?? 0 }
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
    func refresh(force: Bool = false, done: @escaping (Int?, String) -> Void) {
        queue.async { [self] in
            guard force || Date().timeIntervalSince(last) > 55 else { return }
            last = Date()
            let day = Store.key(Date()), iso = ISO8601DateFormatter()
            iso.timeZone = .current
            let from = Calendar.current.startOfDay(for: Date())
            let start = iso.string(from: from), end = iso.string(from: Calendar.current.date(byAdding: .day, value: 1, to: from)!.addingTimeInterval(-1))
            let query = """
            {viewer{contributionsCollection(from:"\(start)",to:"\(end)"){contributionCalendar{weeks{contributionDays{date contributionCount}}}}
            repositories(first:20,ownerAffiliations:OWNER,isFork:false,orderBy:{field:CREATED_AT,direction:DESC}){nodes{createdAt}}}}
            """
            let official = number(["api", "graphql", "-f", "query=\(query)", "--jq",
                "[.data.viewer.contributionsCollection.contributionCalendar.weeks[].contributionDays[]|select(.date==\"\(day)\").contributionCount]|add // 0"])
            let repos = number(["api", "graphql", "-f", "query=\(query)", "--jq",
                "[.data.viewer.repositories.nodes[]|select((.createdAt|fromdate)>=\(Int(from.timeIntervalSince1970)))]|length"])
            let commits = number(["api", "-X", "GET", "search/commits", "-f", "q=author:@me author-date:>=\(start)", "--jq", ".total_count"])
            let counts = [official, commits.map { $0 + (repos ?? 0) }].compactMap { $0 }
            DispatchQueue.main.async { done(counts.max(), day) }
        }
    }
    private func number(_ args: [String]) -> Int? { gh.flatMap { run($0, args) }.flatMap { Int($0) } }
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

final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    let store = Store(), contributions = Contributions()
    var panel: DeskPanel!, web: DeskWebView!, loaded = false
    let snapshot: [String]? = CommandLine.arguments.firstIndex(of: "--snapshot").map { Array(CommandLine.arguments[($0 + 1)...]) }

    var awake: NSObjectProtocol?
    func applicationDidFinishLaunching(_ n: Notification) {
        // Without this macOS naps the app whenever other windows cover it. The Mac can still sleep.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Keeping the widgets up to date")
        let conf = WKWebViewConfiguration()
        conf.userContentController.add(self, name: "act")
        web = DeskWebView(frame: .zero, configuration: conf)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.onRefresh = { [weak self] in self?.refreshContributions(force: true) }

        panel = DeskPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        // Just above the desktop icons, below every normal window.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.contentView = web
        place()
        panel.orderFrontRegardless()

        let html = Bundle.main.url(forResource: "widgets", withExtension: "html")!
        web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())

        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.push(); self?.refreshContributions() }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        if snapshot == nil { refreshContributions(force: true) }
    }
    @objc func woke() { push(); refreshContributions(force: true) }

    /// Matches the mock: positions are in the wallpaper's 1308 x 736 space.
    @objc func place() {
        guard let s = NSScreen.screens.first else { return }
        let v = s.visibleFrame, k = min(s.frame.width / 1308, v.height * 0.92 / 580)
        let w = 440 * k, h = 650 * k
        panel.setFrame(NSRect(x: v.minX + 40 * k, y: v.midY - h / 2, width: w, height: h), display: true)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        loaded = true; push()
        if snapshot != nil { refreshContributions(force: true) }
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loaded = false; w.reload() }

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
    func refreshContributions(force: Bool = false) {
        contributions.refresh(force: force) { [self] n, day in
            if let n { store.setContributions(n, on: day) }
            push()
            if let s = snapshot, !snapped { snapped = true; takeSnapshot(s) }
        }
    }
    func push() {
        guard loaded else { return }
        let d = store.today, cal = Calendar.current, start = Store.start()
        let open = cal.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: start)!
        let close = cal.date(bySettingHour: dayEndHour, minute: 0, second: 0, of: start)!
        let mins = Int(max(0, close.timeIntervalSince(max(Date(), open))) / 60)
        let hours = mins >= 60 ? mins / 60 : (mins > 0 ? 1 : 0)
        let text = mins >= 60 || mins == 0 ? "\(mins / 60)h" : "\(mins)m"
        web.evaluateJavaScript("update({applied:\(d.applied),contributions:\(store.contributions),study:\(d.studied),hours:\(hours),timeText:'\(text)'})")
    }

    // Test hook: --snapshot out.png [javascript to run first]
    var snapped = false
    func takeSnapshot(_ a: [String]) {
        web.evaluateJavaScript((a.count > 1 ? a[1] : "") + ";0") { _, e in
            if let e { print("js error:", e) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.web.takeSnapshot(with: nil) { img, _ in
                    if let t = img?.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: a[0]))
                    }
                    print("today", self.store.today, "contributions", self.store.contributions); exit(0)
                }
            }
        }
    }
}

let id = Bundle.main.bundleIdentifier ?? "", me = ProcessInfo.processInfo.processIdentifier
if !CommandLine.arguments.contains("--snapshot"), NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != me }) { exit(0) }
let app = NSApplication.shared, delegate = App()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
