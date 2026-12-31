import AppKit
import Carbon.HIToolbox
import IOKit.ps
import IOKit.pwr_mgt
import WebKit

// MARK: Jobs
struct Application: Codable { var id: String; var date: Date; var company: String; var role: String; var url: String }

/// Works out the company and role from a job page's title and address.
/// `sure` is true only on sites whose titles have a known shape.
func parseJob(title raw: String, url: String) -> (company: String, role: String, sure: Bool) {
    let title = raw.replacingOccurrences(of: #"^\(\d+\+?\)\s*"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    let u = URL(string: url), host = (u?.host ?? "").lowercased(), path = (u?.pathComponents ?? []).filter { $0 != "/" }
    func on(_ d: String) -> Bool { host == d || host.hasSuffix("." + d) }
    func nice(_ s: String) -> String {
        s.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
    func cut(_ s: String, _ sep: String, last: Bool = false) -> (String, String)? {
        guard let r = s.range(of: sep, options: last ? [.backwards, .caseInsensitive] : .caseInsensitive) else { return nil }
        let a = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces), b = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return a.isEmpty || b.isEmpty ? nil : (a, b)
    }
    if on("greenhouse.io") {
        let t = title.replacingOccurrences(of: "Job Application for ", with: "")
        if let (r, c) = cut(t, " at ", last: true) { return (c, r, true) }
        return (nice(path.first ?? ""), t, path.contains("jobs"))
    }
    if on("lever.co"), let slug = path.first {
        if let (c, r) = cut(title, " - ") { return (c, r, path.count > 1) }
        return (nice(slug), title, path.count > 1)
    }
    if on("ashbyhq.com"), let slug = path.first {
        if let (r, c) = cut(title, " @ ", last: true) { return (c, r, path.count > 1) }
        return (nice(slug), title, path.count > 1)
    }
    if on("myworkdayjobs.com") { return (nice(host.components(separatedBy: ".")[0]), title, path.contains("job")) }
    if on("linkedin.com") || on("joinhandshake.com") {
        var p = title.components(separatedBy: " | ")
        if let l = p.last, ["linkedin", "handshake"].contains(l.lowercased()) { p.removeLast() }
        if p.count >= 2 { return (p[1], p[0], path.contains("jobs") || path.contains("job")) }
        return ("", p.first ?? "", false)
    }
    if on("indeed.com") { return ("", title.components(separatedBy: " - ").first ?? title, false) }
    let labels = host.components(separatedBy: ".").filter { !["www", "careers", "jobs", "apply", "com", "co", "io", "org", "net", "ai"].contains($0) }
    let site = nice(labels.last ?? "")
    if let (r, c) = cut(title, " at ", last: true) { return (c.components(separatedBy: CharacterSet(charactersIn: "|–-")).first!.trimmingCharacters(in: .whitespaces), r, false) }
    let first = title.components(separatedBy: " | ").first!.components(separatedBy: " - ").first!.components(separatedBy: " – ").first!
    return (site, first, false)
}

/// Finds the open YouTube tab that matches a song and returns its video id.
func youtubeID(song: String, tabs: [[String]]) -> String? {
    func plain(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: #"^\(\d+\+?\)\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*[-–|]\s*youtube( music)?$"#, with: "", options: .regularExpression).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    func id(_ url: String) -> String? {
        guard let u = URLComponents(string: url), let h = u.host?.lowercased(), h == "youtube.com" || h.hasSuffix(".youtube.com") else { return nil }
        let p = u.path.split(separator: "/").map(String.init)
        let v = u.path == "/watch" ? u.queryItems?.first { $0.name == "v" }?.value : p.count == 2 && ["shorts", "live"].contains(p[0]) ? p[1] : nil
        return v.flatMap { $0.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) == nil ? nil : $0 }
    }
    let want = plain(song), found = tabs.compactMap { t in t.count == 2 ? id(t[1]).map { (plain(t[0]), $0) } : nil }
    guard !want.isEmpty else { return nil }
    // YouTube Music puts more than the song name in its tab title, so a partial match counts when nothing matches exactly.
    return (found.first { $0.0 == want } ?? (want.count >= 4 ? found.first { $0.0.contains(want) } : nil))?.1
}

// MARK: Notch
final class Notch: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let store: Store, changed: () -> Void
    let panel: NotchPanel, web: NotchWebView
    let testing: Bool, testMusic = ProcessInfo.processInfo.environment["DESKWIDGETS_MUSIC"] != nil
    private var loaded = false, open = false, editing = false, tab = "home"
    private var hoverTimer: Timer?, pendingOpen: DispatchWorkItem?, outside = 0
    private let trigger = TriggerPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let mask = CAShapeLayer()
    private var shape = "idle", wanted = "idle", fullScreen = false
    /// A window that isn't allowed in full screen. When it's missing from the current space, an app is full screen.
    private let probe = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

    init(store: Store, testing: Bool, changed: @escaping () -> Void) {
        self.store = store; self.changed = changed; self.testing = testing
        web = NotchWebView(frame: .zero, configuration: WKWebViewConfiguration())
        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 232), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        web.configuration.userContentController.add(self, name: "notch")
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.owner = self
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        // The page only draws what's inside. The black shape is a layer mask, so the graphics system animates it on its own.
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 232))
        box.wantsLayer = true; box.layer?.backgroundColor = .black
        web.frame = box.bounds; web.autoresizingMask = [.width, .height]; box.addSubview(web)
        mask.frame = box.bounds; mask.path = Notch.path("idle"); box.layer?.mask = mask
        panel.contentView = box
        probe.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        probe.alphaValue = 0; probe.ignoresMouseEvents = true; probe.hidesOnDeactivate = false; probe.isReleasedWhenClosed = false
        trigger.level = NSWindow.Level(rawValue: panel.level.rawValue + 1); trigger.collectionBehavior = panel.collectionBehavior
        trigger.onEnter = { [weak self] in self?.hoverStarted() }
        trigger.onExit = { [weak self] in self?.pendingOpen?.cancel() }
        trigger.onClick = { [weak self] in self?.pendingOpen?.cancel(); self?.setOpen(true) }
        loadApplications(); loadLinks()
        place()
        if !testing { probe.orderFrontRegardless(); panel.orderFrontRegardless(); trigger.orderFrontRegardless(); spaceChanged() }
        let html = Bundle.main.url(forResource: "notch", withExtension: "html")!
        web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        if testMusic { startMedia() }
        guard !testing else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for (n, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.screenAsleep = asleep; self?.poll() }
        }
        registerHotKey(); startMedia()
    }
    @objc func place() {
        guard let f = NSScreen.screens.first?.frame else { return }
        panel.setFrame(NSRect(x: f.midX - 330, y: f.maxY - 232, width: 660, height: 232), display: true)
        placeTrigger()
        mask.contentsScale = NSScreen.screens.first?.backingScaleFactor ?? 2
    }
    /// In full screen only the very top edge opens the notch, so it never covers your tabs or video controls.
    private func placeTrigger() {
        guard let f = NSScreen.screens.first?.frame else { return }
        let h: CGFloat = fullScreen ? 2 : 32
        trigger.setFrame(NSRect(x: f.midX - 120, y: f.maxY - h, width: 240, height: h), display: true)
    }
    @objc private func spaceChanged() {
        checkFullScreen()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.checkFullScreen() }   // once the slide has settled
    }
    private func checkFullScreen() {
        let now = !probe.isOnActiveSpace
        guard now != fullScreen else { return }
        fullScreen = now; pendingOpen?.cancel()
        placeTrigger(); setShape(wanted)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded = true; push(force: true); sendArt() }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loaded = false; w.reload() }

    // MARK: Sending state to the page
    private func js(_ fn: String, _ args: Any...) {
        guard loaded, let d = try? JSONSerialization.data(withJSONObject: args), let s = String(data: d, encoding: .utf8) else { return }
        web.evaluateJavaScript("\(fn)(...\(s));0")
    }
    private var lastState: NSDictionary?
    func push(force: Bool = false) {
        guard loaded else { return }
        let d = store.today
        let state = ["applied": d.applied, "minutes": d.studyMinutes ?? 0, "awake": awake,
                     "job": ["key": jobKey, "status": jobStatus, "company": jobCompany, "role": jobRole, "dup": duplicate(), "logged": loggedID != nil],
                     "focus": ["len": focusLen, "left": focusLeft, "end": focusEnd.map { $0.timeIntervalSince1970 * 1000 } ?? 0],
                     "song": song ?? NSNull(), "links": links.mapValues { !$0.isEmpty }, "prompt": !prompt.isEmpty] as [String: Any]
        guard force || lastState?.isEqual(to: state) != true else { return }
        lastState = state as NSDictionary
        js("state", state)
    }

    // MARK: Opening and closing
    /// The notch outline, with the small curves where it meets the top of the screen. Every shape has the same parts, so any two can blend.
    static func path(_ name: String) -> CGPath {
        let (w, h, r): (CGFloat, CGFloat, CGFloat) = ["play": (236, 32, 13), "focus": (236, 32, 13), "logged": (290, 32, 13), "peek": (330, 76, 24), "open": (624, 214, 36)][name] ?? (228, 32, 13)
        let l = 330 - w / 2, m = 330 + w / 2, t: CGFloat = name == "hidden" ? 274 : 232, b = t - h, e: CGFloat = 9, k: CGFloat = 0.4477, p = CGMutablePath()
        p.move(to: CGPoint(x: l - e, y: t))
        p.addCurve(to: CGPoint(x: l, y: t - e), control1: CGPoint(x: l - e * k, y: t), control2: CGPoint(x: l, y: t - e * k))
        p.addLine(to: CGPoint(x: l, y: b + r))
        p.addCurve(to: CGPoint(x: l + r, y: b), control1: CGPoint(x: l, y: b + r * k), control2: CGPoint(x: l + r * k, y: b))
        p.addLine(to: CGPoint(x: m - r, y: b))
        p.addCurve(to: CGPoint(x: m, y: b + r), control1: CGPoint(x: m - r * k, y: b), control2: CGPoint(x: m, y: b + r * k))
        p.addLine(to: CGPoint(x: m, y: t - e))
        p.addCurve(to: CGPoint(x: m + e, y: t), control1: CGPoint(x: m, y: t - e * k), control2: CGPoint(x: m + e * k, y: t))
        p.closeSubpath()
        return p
    }
    private func setShape(_ asked: String) {
        wanted = asked
        // Full screen only shows the notch when you open it, or for a moment when it has something to say.
        let name = fullScreen && !["open", "logged"].contains(asked) ? "hidden" : asked
        guard name != shape else { return }
        shape = name
        if name != "hidden" { if !panel.isVisible, !testing { panel.orderFrontRegardless() } }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in   // out of the way, so it costs nothing
            if let self, self.shape == "hidden", !self.open { self.panel.orderOut(nil) }
        } }
        let new = Notch.path(name), a = CASpringAnimation(keyPath: "path")
        a.fromValue = mask.presentation()?.path ?? mask.path   // start from wherever it is, so reversing halfway stays smooth
        a.toValue = new; a.mass = 1; a.stiffness = 560; a.damping = name == "open" ? 41 : 47; a.duration = a.settlingDuration
        CATransaction.begin(); CATransaction.setDisableActions(true)
        mask.path = new
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { mask.add(a, forKey: "shape") }
        CATransaction.commit()
    }
    private func hoverStarted() {
        pendingOpen?.cancel()
        // A short pause, so passing through on the way to a menu doesn't open it.
        let w = DispatchWorkItem { [weak self] in self?.setOpen(true) }
        pendingOpen = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (fullScreen ? 0.18 : 0.08), execute: w)
    }
    private func checkMouse() {
        let p = NSEvent.mouseLocation, f = panel.frame
        let inside = abs(p.x - f.midX) <= 320 && p.y >= f.maxY - 222 && p.y <= f.maxY + 1
        outside = inside || editing || NSEvent.pressedMouseButtons != 0 ? 0 : outside + 1
        if outside >= 2 { setOpen(false) }
    }
    func setOpen(_ o: Bool) {
        guard o != open else { return }
        open = o; panel.ignoresMouseEvents = !o; trigger.ignoresMouseEvents = o; outside = 0
        if o { setShape("open") }
        js("setOpen", o)
        hoverTimer?.invalidate(); hoverTimer = nil
        if o {
            let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.checkMouse() }
            RunLoop.main.add(t, forMode: .common); hoverTimer = t
            poll(); push()
            if tab == "apply" { readJob() }
        } else {
            editing = false
            if panel.isKeyWindow {   // hand the keyboard back to the app you were in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard let self, !self.open else { return }
                    self.panel.orderOut(nil); if self.shape != "hidden" { self.panel.orderFrontRegardless() }; self.trigger.orderFrontRegardless()
                }
            }
        }
    }

    // MARK: Clicks
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any], let a = b["a"] as? String else { return }
        let v = b["v"] as? String ?? ""
        switch a {
        case "shape": if (v == "open") == open { setShape(v) }
        case "tab": tab = v; if v == "apply" { readJob() }
        case "more": store.today.applied += 1; changed()
        case "awake": setAwake(!awake)
        case "copy":
            if let l = links[b["n"] as? String ?? ""], !l.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(l, forType: .string) }
        case "prompt":
            if prompt.isEmpty { editPrompt() } else { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(prompt, forType: .string) }
        case "link":
            if let n = b["n"] as? String, ["LinkedIn", "GitHub"].contains(n), !v.isEmpty { links[n] = v.contains("://") ? v : "https://" + v; saveLinks(); push() }
        case "job": jobEdited = true; jobCompany = b["co"] as? String ?? ""; jobRole = b["role"] as? String ?? ""; loggedID = nil; push()
        case "log": log(company: b["co"] as? String ?? "", role: b["role"] as? String ?? "", url: jobURL, count: true); changed()
        case "undo": undo()
        case "list":
            // Your own tracker if links.json has one, otherwise the list saved here.
            if let t = links["Tracker"], let u = URL(string: t), ["https", "http"].contains(u.scheme?.lowercased()) {
                if testing { print("would open", u) } else { NSWorkspace.shared.open(u); setOpen(false) }
            } else { openList() }
        case "len": if let n = b["v"] as? Int, [15, 25, 50].contains(n) { focusLen = n; focusLeft = n * 60; focusEnd = nil; updateTicker(); push() }
        case "focus": focusEnd == nil ? startFocus() : pauseFocus()
        case "reset": focusLeft = focusLen * 60; focusEnd = nil; updateTicker(); push()
        case "media": media(v, (b["p"] as? NSNumber)?.doubleValue)
        case "edit": editing = b["v"] as? Bool ?? false; if editing { panel.makeKey() }
        case "finish" where testing: finishFocus()
        case "close": editing = false; setOpen(false)
        default: break
        }
    }

    // MARK: Applications
    private(set) var applications: [Application] = []
    private var jobKey = "", jobStatus = "", jobCompany = "", jobRole = "", jobURL = "", jobTitle = "", jobEdited = false, loggedID: String?, chromeAllowed = false
    private var appsFile: URL { store.dir.appendingPathComponent("applications.json") }
    private func loadApplications() {
        guard let d = try? Data(contentsOf: appsFile) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let a = try? dec.decode([Application].self, from: d) { applications = a }
        else { try? FileManager.default.moveItem(at: appsFile, to: store.dir.appendingPathComponent("applications-unreadable-\(Int(Date().timeIntervalSince1970)).json")) }
    }
    private func saveApplications() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try enc.encode(applications).write(to: appsFile, options: .atomic) } catch { NSLog("DeskWidgets: could not save applications: \(error)") }
    }
    private func plain(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[,.]?\s+(inc|llc|ltd|corp|corporation|co)\.?$"#, with: "", options: .regularExpression).filter { $0.isLetter || $0.isNumber }
    }
    private func duplicate() -> String {
        let c = plain(jobCompany)
        guard !c.isEmpty, let last = applications.last(where: { plain($0.company) == c && $0.id != loggedID }) else { return "" }
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMd")
        return f.string(from: last.date)
    }
    private func log(company: String, role: String, url: String, count: Bool) {
        guard !company.isEmpty else { return }
        let a = Application(id: UUID().uuidString, date: now(), company: String(company.prefix(200)), role: String(role.prefix(300)), url: url)
        applications.append(a); saveApplications()
        jobCompany = company; jobRole = role; loggedID = a.id
        if count { store.today.applied += 1 }
    }
    private func undo() {
        guard let id = loggedID, let i = applications.firstIndex(where: { $0.id == id }) else { return }
        applications.remove(at: i); saveApplications(); loggedID = nil
        store.today.applied = max(0, store.today.applied - 1); changed()
    }
    /// Asks Chrome for the front tab's title and address. Only runs when the Apply tab is open or the shortcut is used.
    private func chromeTab(_ done: @escaping (_ status: String, _ title: String, _ url: String) -> Void) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else { return done("none", "", "") }
        let script = "const w=Application('com.google.Chrome').windows; if(!w.length||w[0].mode()==='incognito')'';else{const t=w[0].activeTab;JSON.stringify([t.title(),t.url()])}"
        DispatchQueue.global().async {
            let (out, err) = Notch.run(["-l", "JavaScript", "-e", script])
            DispatchQueue.main.async {
                if err.contains("-1743") || err.localizedCaseInsensitiveContains("not authorized") { return done("denied", "", "") }
                guard let d = out.data(using: .utf8), let a = try? JSONDecoder().decode([String].self, from: d), a.count == 2, a[1].hasPrefix("http") else { return done("none", "", "") }
                done("ok", a[0], a[1])
            }
        }
    }
    func readJob() {
        guard !testing else { return }
        if jobKey.isEmpty { jobStatus = "loading"; push() }
        chromeTab { [weak self] status, title, url in
            guard let self, !self.editing else { return }
            self.jobStatus = status; self.chromeAllowed = status == "ok"
            if status == "ok", url != self.jobURL || (title != self.jobTitle && !self.jobEdited && self.loggedID == nil) { self.showJob(title: title, url: url) }
            self.push()
        }
    }
    func showJob(title: String, url: String) {
        let j = parseJob(title: title, url: url)
        jobKey = url + " " + title; jobURL = url; jobTitle = title; jobEdited = false; jobCompany = j.company; jobRole = j.role; jobStatus = "ok"; loggedID = nil
    }
    private func openList() {
        // Page titles come from the web, so stop spreadsheets from treating them as formulas.
        func cell(_ s: String) -> String {
            let t = s.first.map { "=+-@\t\r".contains($0) } == true ? "'" + s : s
            return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        let rows = applications.reversed().map { [f.string(from: $0.date), $0.company, $0.role, $0.url].map(cell).joined(separator: ",") }
        let file = store.dir.appendingPathComponent("applications.csv")
        try? ("\u{FEFF}Date,Company,Role,Link\n" + rows.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        if !testing { NSWorkspace.shared.open(file) }
    }

    // MARK: Links
    private var links: [String: String] = [:]
    private var linksFile: URL { store.dir.appendingPathComponent("links.json") }
    private func loadLinks() { links = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: linksFile))) ?? [:] }
    private func saveLinks() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? enc.encode(links).write(to: linksFile, options: .atomic)
    }
    @objc func editLinks() { saveLinks(); NSWorkspace.shared.open([linksFile], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration()) }
    /// The prompt is a plain text file next to your data, so you can change it without touching the app.
    private var promptFile: URL { store.dir.appendingPathComponent("prompt.txt") }
    private var prompt: String { ((try? String(contentsOf: promptFile, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    @objc func editPrompt() {
        if !FileManager.default.fileExists(atPath: promptFile.path) { try? Data().write(to: promptFile) }
        guard !testing else { return }
        NSWorkspace.shared.open([promptFile], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
    }
    @objc func menuList() { openList() }

    // MARK: Caffeinate
    private(set) var awake = false
    private var assertion: IOPMAssertionID = 0
    func setAwake(_ on: Bool) {
        guard on != awake else { return }
        if on { awake = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Desk Widgets Caffeinate" as CFString, &assertion) == kIOReturnSuccess }
        else { IOPMAssertionRelease(assertion); awake = false }
        updateTicker(); push()
    }
    /// Battery percent, or nil when plugged in.
    private func batteryLeft() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any], d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue else { continue }
            return d[kIOPSCurrentCapacityKey] as? Int
        }
        return nil
    }

    // MARK: Focus timer
    private var focusLen = 25, focusLeft = 1500, focusEnd: Date?, ticks = 0
    private func startFocus() { if focusLeft <= 0 { focusLeft = focusLen * 60 }; focusEnd = Date().addingTimeInterval(Double(focusLeft)); updateTicker(); push() }
    private func pauseFocus() { if let e = focusEnd { focusLeft = max(1, Int(e.timeIntervalSinceNow.rounded(.up))); focusEnd = nil; updateTicker(); push() } }
    @objc private func willSleep() { pauseFocus() }   // time asleep isn't time studied
    private var ticker: Timer?
    private func updateTicker() {
        let needed = focusEnd != nil || awake
        if needed, ticker == nil, !testing {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.1; RunLoop.main.add(t, forMode: .common); ticker = t
        } else if !needed { ticker?.invalidate(); ticker = nil }
    }
    func tick() {
        ticks += 1
        if let e = focusEnd, e.timeIntervalSinceNow <= 0 { finishFocus() }
        if awake, ticks % 30 == 0, let b = batteryLeft(), b < 20 { setAwake(false); js("flash", "Caffeinate off", "battery \(b)%") }
    }
    func finishFocus() {
        focusEnd = nil; focusLeft = focusLen * 60; updateTicker()
        var d = store.today; d.studied = true; d.studyMinutes = (d.studyMinutes ?? 0) + focusLen; store.today = d
        js("flash", "Study done", "\(focusLen) min")
        if !testing { NSSound(named: "Glass")?.play() }
        changed()
    }

    // MARK: Shortcut (Control + Option + A)
    private func registerHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)), ref: EventHotKeyRef?
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            Unmanaged<Notch>.fromOpaque(me!).takeUnretainedValue().shortcut(); return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        let r = RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4E544348, id: 1), GetApplicationEventTarget(), 0, &ref)
        if r != noErr { NSLog("DeskWidgets: shortcut unavailable (\(r))") }
    }
    private func shortcut() {
        store.today.applied += 1; changed()
        js("flash", "Logged", "\(store.today.applied) today")
        // Save the job too, but only from a page that is clearly a job post and only once you've allowed Chrome.
        guard chromeAllowed, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome" else { return }
        chromeTab { [weak self] status, title, url in
            guard let self, status == "ok", parseJob(title: title, url: url).sure else { return }
            self.showJob(title: title, url: url)
            self.log(company: self.jobCompany, role: self.jobRole, url: url, count: false)
            self.js("flash", "Logged \(self.jobCompany)", "\(self.store.today.applied) today"); self.push()
        }
    }

    // MARK: Music
    private var song: [String: Any]?, artwork = "", helper: Process?, buffer = Data(), lastLine = Data(), failures = 0
    private var toHelper: FileHandle?, nextPoll: Timer?, screenAsleep = false
    private static var script: String { Bundle.main.path(forResource: "media", ofType: "js")! }
    private func startMedia() {
        let p = Process(), pipe = Pipe(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-l", "JavaScript", Notch.script]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = input
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.received(d) }
        }
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self else { return }
                if p.terminationStatus == 0 { self.toHelper = nil; self.buffer = Data(); self.startMedia(); return }   // its normal hourly restart
                self.toHelper = nil; self.song = nil; self.lastLine = Data(); self.buffer = Data(); self.push(); self.failures += 1
                if self.failures <= 5 { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.startMedia() } }
            }
        }
        do { try p.run(); helper = p; toHelper = input.fileHandleForWriting; poll() } catch { NSLog("DeskWidgets: music unavailable: \(error)") }
    }
    private func tell(_ line: String) { try? toHelper?.write(contentsOf: Data((line + "\n").utf8)) }
    /// Asks what's playing, then again in a second, or in two when nothing is happening.
    private func poll() {
        nextPoll?.invalidate(); nextPoll = nil
        guard toHelper != nil, !screenAsleep else { return }
        tell("poll")
        let t = Timer(timeInterval: open || (song?["r"] as? Double ?? 0) > 0 ? 1 : 2, repeats: false) { [weak self] _ in self?.poll() }
        t.tolerance = 0.2; RunLoop.main.add(t, forMode: .common); nextPoll = t
    }
    func stopMedia() { helper?.terminationHandler = nil; helper?.terminate() }
    private func received(_ d: Data) {
        buffer.append(d)
        while let i = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<i]); buffer = Data(buffer[(i + 1)...])
            guard line != lastLine else { continue }
            lastLine = line
            var o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
            let art = o?.removeValue(forKey: "art") as? String
            if let t = o?["t"] as? String, t.isEmpty { o = nil }
            song = o; push()
            if let o, let art {
                let key = "\(o["t"] ?? "")|\(o["a"] ?? "")"
                if !art.isEmpty { artKey = key; artwork = art; sendArt() }
                else if key != artKey { artKey = key; artwork = ""; sendArt(); findThumbnail(song: o["t"] as? String ?? "", key: key, tries: 3) }
            }
        }
    }
    private var artKey = ""
    /// Chrome often leaves out the picture. If the song is an open YouTube tab, get that video's thumbnail instead.
    private func findThumbnail(song: String, key: String, tries: Int) {
        guard !testing || testMusic, !song.isEmpty, !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else { return }
        let script = """
        const r=[];for(const w of Application('com.google.Chrome').windows()){if(w.mode()==='incognito')continue;\
        const t=w.tabs.title(),u=w.tabs.url();u.forEach((x,i)=>{if(/^https:\\/\\/([a-z]+\\.)?youtube\\.com\\//.test(x))r.push([t[i],x])})}JSON.stringify(r)
        """
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (out, err) = Notch.run(["-l", "JavaScript", "-e", script])
            let tabs = out.data(using: .utf8).flatMap { try? JSONDecoder().decode([[String]].self, from: $0) }
            DispatchQueue.main.async {
                guard let self, self.artKey == key else { return }   // the song changed meanwhile
                guard let tabs else { NSLog("DeskWidgets: could not read Chrome tabs for the thumbnail: \(err.prefix(200))"); return }
                guard let id = youtubeID(song: song, tabs: tabs) else {
                    // The tab's title can lag behind the video for a few seconds.
                    if tries > 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self.artKey == key { self.findThumbnail(song: song, key: key, tries: tries - 1) } } }
                    else { NSLog("DeskWidgets: no matching YouTube tab among \(tabs.count)") }
                    return
                }
                self.download(id, key: key)
            }
        }
    }
    private static let pictures = URLSession(configuration: .ephemeral)
    private func download(_ id: String, key: String) {
        Notch.pictures.dataTask(with: URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg")!) { [weak self] d, r, e in
            DispatchQueue.main.async {
                guard let self, self.artKey == key else { return }
                guard let d, (r as? HTTPURLResponse)?.statusCode == 200, d.count < 2_000_000, NSImage(data: d) != nil else { NSLog("DeskWidgets: thumbnail unavailable \(e?.localizedDescription ?? "")"); return }
                self.artwork = d.base64EncodedString(); self.sendArt()
                NSLog("DeskWidgets: thumbnail loaded")
            }
        }.resume()
    }
    private func sendArt() { js("art", artwork) }
    private func media(_ cmd: String, _ pos: Double?) {
        guard !testing || testMusic, ["toggle", "next", "prev", "seek"].contains(cmd) else { return }
        tell(cmd + (pos.map { " \($0)" } ?? ""))
        // The page already shows the change. Look again soon, then make sure it matches what really happened.
        for s in [0.15, 0.4, 0.8] { DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.tell("poll") } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.push(force: true) }
    }
    private static func run(_ args: [String]) -> (String, String) {
        let p = Process(), o = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = args
        p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return ("", "\(error)") }
        let out = o.fileHandleForReading.readDataToEndOfFile(), err = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), String(decoding: err, as: UTF8.self))
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    // Without a menu bar of its own, the app has to handle copy and paste itself.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let k = e.charactersIgnoringModifiers {
            let a: Selector? = ["v": #selector(NSText.paste(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)), "a": #selector(NSText.selectAll(_:))][k]
            if let a, NSApp.sendAction(a, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: e)
    }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }   // allow it over the menu bar
}

final class NotchWebView: WKWebView {
    weak var owner: Notch?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
        for (t, s) in [("Open Applications List", #selector(Notch.menuList)), ("Edit Prompt", #selector(Notch.editPrompt)), ("Edit Links", #selector(Notch.editLinks))] {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: ""); i.target = owner; menu.addItem(i)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Desk Widgets", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }
}

/// An invisible strip over the closed notch. macOS tells it when the mouse arrives, so nothing has to follow the mouse around.
final class TriggerPanel: NSPanel {
    var onEnter = {}, onExit = {}, onClick = {}
    override init(contentRect r: NSRect, styleMask s: NSWindow.StyleMask, backing b: NSWindow.BackingStoreType, defer d: Bool) {
        super.init(contentRect: r, styleMask: s, backing: b, defer: d)
        isOpaque = false; backgroundColor = NSColor.black.withAlphaComponent(0.02); hasShadow = false
        hidesOnDeactivate = false; isReleasedWhenClosed = false; ignoresMouseEvents = false
        let v = NSView(frame: r); contentView = v
        v.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with e: NSEvent) { onEnter() }
    override func mouseExited(with e: NSEvent) { onExit() }
    override func mouseDown(with e: NSEvent) { onClick() }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}
