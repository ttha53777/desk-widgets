import AppKit
import WebKit

// MARK: Settings
let dayStartHour = 8        // the hours-left tile runs from here...
let dayEndHour = 23         // ...to here
let resetHour = 4           // a new day starts at 4 AM, so late nights count for the day before
let repoSearchDepth = 4     // how deep under the home folder to look for git repos

// MARK: State
struct Day: Codable { var applied = 0; var studied = false; var commits = 0 }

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
    static var key: String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: start())
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    var today: Day {
        get { days[Store.key] ?? Day() }
        set {
            days[Store.key] = newValue
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            do { try enc.encode(days).write(to: file, options: .atomic) } catch { NSLog("DeskWidgets: could not save: \(error)") }
        }
    }
}

// MARK: Commits
/// Counts today's commits: every local branch plus GitHub, each commit counted once.
final class Commits {
    private let queue = DispatchQueue(label: "commits")
    private var repos: [String] = [], reposAt = Date.distantPast
    private var remote: Set<String> = [], remoteDay = "", remoteAt = Date.distantPast
    private var globalEmail: String?
    private let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }

    func refresh(force: Bool = false, done: @escaping (Int, String) -> Void) {
        queue.async { [self] in
            let env = ProcessInfo.processInfo.environment   // DESKWIDGETS_* are only for testing
            let start = env["DESKWIDGETS_SINCE"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? Store.start(), day = Store.key
            if force || Date().timeIntervalSince(reposAt) > 600 { repos = findRepos(); reposAt = Date() }
            if globalEmail == nil { globalEmail = run("/usr/bin/git", ["config", "--global", "user.email"]) }
            if remoteDay != day { remote = []; remoteDay = day; remoteAt = .distantPast }
            if force || Date().timeIntervalSince(remoteAt) > 300 {
                remoteAt = Date()
                if let r = fetchRemote(since: start) { remote = r }
            }
            let all = repos.reduce(into: remote) { $0.formUnion(local($1, since: start)) }
            DispatchQueue.main.async { done(all.count, day) }
        }
    }
    // Author time + subject survives a rebase, so rewritten commits aren't counted twice.
    private func local(_ repo: String, since: Date) -> Set<String> {
        let mine = Set([globalEmail, run("/usr/bin/git", ["-C", repo, "config", "user.email"])].compactMap { $0?.lowercased() })
        let out = run("/usr/bin/git", ["-C", repo, "log", "--branches", "--remotes", "HEAD", "--no-merges",
                                       "--since=@\(Int(since.timeIntervalSince1970))", "--format=%at%x09%ae%x09%s"]) ?? ""
        return Set(out.split(separator: "\n").compactMap { line in
            let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count == 3, let t = Double(p[0]), t >= since.timeIntervalSince1970, mine.contains(p[1].lowercased()) else { return nil }
            return "\(Int(t)) \(p[2])"
        })
    }
    private func fetchRemote(since: Date) -> Set<String>? {
        guard let gh else { return nil }
        let iso = ISO8601DateFormatter().string(from: since)
        guard let out = run(gh, ["api", "-X", "GET", "search/commits", "-f", "q=author:@me author-date:>=\(iso)", "-f", "per_page=100",
                                 "--jq", #".items[]|select((.parents|length)<2)|"\(.commit.author.date|sub("\\.[0-9]+";""))\t\(.commit.message|split("\n")[0])""#]) else { return nil }
        let f = ISO8601DateFormatter()
        return Set(out.split(separator: "\n").compactMap { line in
            let p = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard p.count == 2, let d = f.date(from: String(p[0])) else { return nil }
            return "\(Int(d.timeIntervalSince1970)) \(p[1])"
        })
    }
    private func findRepos() -> [String] {
        // Skips folders that would make macOS show a permission prompt.
        let skip: Set = ["Library", "Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies", "Public", "Applications", "node_modules"]
        let fm = FileManager.default
        var found: [String] = []
        func walk(_ dir: String, _ depth: Int) {
            if fm.fileExists(atPath: dir + "/.git") { found.append(dir); return }
            guard depth < repoSearchDepth, let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for n in names where !n.hasPrefix(".") && !skip.contains(n) {
                let p = dir + "/" + n
                if (try? fm.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeDirectory { walk(p, depth + 1) }
            }
        }
        walk(ProcessInfo.processInfo.environment["DESKWIDGETS_ROOT"] ?? NSHomeDirectory(), 0)
        return found
    }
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
        let r = NSMenuItem(title: "Refresh Commits", action: #selector(refresh), keyEquivalent: ""); r.target = self
        menu.addItem(r); menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Desk Widgets", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }
    @objc func refresh() { onRefresh() }
}

final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    let store = Store(), commits = Commits()
    var panel: DeskPanel!, web: DeskWebView!, loaded = false
    let snapshot: [String]? = CommandLine.arguments.firstIndex(of: "--snapshot").map { Array(CommandLine.arguments[($0 + 1)...]) }

    func applicationDidFinishLaunching(_ n: Notification) {
        let conf = WKWebViewConfiguration()
        conf.userContentController.add(self, name: "act")
        web = DeskWebView(frame: .zero, configuration: conf)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.onRefresh = { [weak self] in self?.refreshCommits(force: true) }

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
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.push(); self?.refreshCommits() }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
    }
    @objc func woke() { push(); refreshCommits(force: true) }

    /// Matches the mock: positions are in the wallpaper's 1308 x 736 space.
    @objc func place() {
        guard let s = NSScreen.screens.first else { return }
        let v = s.visibleFrame, k = min(s.frame.width / 1308, v.height * 0.92 / 580)
        let w = 440 * k, h = 650 * k
        panel.setFrame(NSRect(x: v.minX + 40 * k, y: v.midY - h / 2, width: w, height: h), display: true)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        loaded = true; push()
        refreshCommits(force: true)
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
    func refreshCommits(force: Bool = false) {
        commits.refresh(force: force) { [self] n, day in
            if day == Store.key, store.today.commits != n { store.today.commits = n }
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
        web.evaluateJavaScript("update({applied:\(d.applied),commits:\(d.commits),study:\(d.studied),hours:\(hours),timeText:'\(text)'})")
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
                    print("frame", self.panel.frame, "today", self.store.today); exit(0)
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
