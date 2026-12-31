import Foundation

struct Application: Codable { var id: String; var date: Date; var company: String; var role: String; var url: String }

/// What a page turned out to be. `unsure` means the page's own job label is worth a look.
struct Page { var kind = "none", company = "", role = "", unsure = false }   // kind: intern, job, none, or list for a job shown beside search results

private func has(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
private func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
private func nice(_ s: String) -> String { s.split { "-_ ".contains($0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }

/// Matches intern and internship, but not internal or international.
func soundsLikeInternship(_ s: String) -> Bool {
    has(s, #"\b(intern(ship)?s?|co-?ops?|summer (analyst|associate|student)|(summer|fall|autumn|spring|winter) 20\d\d|student (developer|engineer|researcher|programmer|trainee)|working student)\b"#)
}

/// Addresses that are always one single job post.
private let posts = [
    #"greenhouse\.io/.*jobs/\d+"#, #"greenhouse\.io/embed/job_app"#, #"lever\.co/[^/]+/[0-9a-f-]{36}"#, #"ashbyhq\.com/[^/]+/[0-9a-f-]{36}"#,
    #"myworkday(jobs|site)\.com/.*/?job/"#, #"linkedin\.com/jobs/view/"#, #"joinhandshake\.com/(stu/|job-search/|emp/)?(jobs/)?\d+"#,
    #"indeed\.com/(m/)?(viewjob|rc/clk)"#, #"glassdoor\.[a-z.]+/job-listing/"#, #"smartrecruiters\.com/[^/]+/\d+"#, #"icims\.com/jobs/\d+"#,
    #"workable\.com/(.*/)?j/"#, #"rippling\.com/.*jobs/[0-9a-f-]{36}"#, #"jobvite\.com/.*job/"#, #"oraclecloud\.com/.*/job/\d+"#, #"builtin[a-z]*\.(com|org)/job/"#,
    #"wellfound\.com/jobs/\d+"#, #"simplify\.jobs/p/"#, #"workatastartup\.com/jobs/\d+"#, #"bamboohr\.com/careers/\d+"#, #"breezy\.hr/p/"#,
    #"recruitee\.com/o/"#, #"teamtailor\.com/jobs/\d+"#, #"eightfold\.ai/careers/job"#, #"usajobs\.gov/job/\d+"#,
]
/// Job sites. Anything on them that isn't one of the posts above is a list or a search.
private let boards = #"(^|\.)(greenhouse\.io|lever\.co|ashbyhq\.com|myworkday(jobs|site)\.com|linkedin\.com|joinhandshake\.com|indeed\.com|glassdoor\.com|smartrecruiters\.com|icims\.com|workable\.com|jobvite\.com|builtin[a-z]*\.(com|org)|wellfound\.com|simplify\.jobs|workatastartup\.com|usajobs\.gov|ziprecruiter\.com)$"#
/// Places that talk about internships without being a job post.
private let chatter = #"(^|\.)(google\.com/search|docs\.google\.com|mail\.google\.com|reddit\.com|youtube\.com|github\.com|medium\.com|quora\.com|wikipedia\.org|x\.com|twitter\.com|facebook\.com|instagram\.com|tiktok\.com|discord\.com|notion\.so|claude\.ai|chatgpt\.com|levels\.fyi|teamblind\.com)(/|$)"#

/// Decides what a page is from its title and address alone.
func checkPage(title raw: String, url: String) -> Page {
    guard let u = URLComponents(string: url), let host = u.host?.lowercased(), !host.isEmpty else { return Page() }
    let title = trim(raw.replacingOccurrences(of: #"^\(\d+\+?\)\s*"#, with: "", options: .regularExpression))
    let place = host + u.path.lowercased(), path = u.path.split(separator: "/").map(String.init)
    if has(place, chatter) { return Page() }

    if posts.contains(where: { has(place, #"^([a-z0-9-]+\.)*"# + $0) }) {
        let (company, role) = readTitle(title, host: host, path: path)
        let intern = soundsLikeInternship(role) || soundsLikeInternship(title)
        return Page(kind: intern ? "intern" : "job", company: company, role: role, unsure: !intern || company.isEmpty || role.isEmpty)
    }
    // Some searches show a job beside the list. The page doesn't say which one, so it needs its own tab.
    if has(host, #"(^|\.)(linkedin|indeed)\.com$"#), u.queryItems?.contains(where: { ["currentJobId", "vjk"].contains($0.name) }) == true { return Page(kind: "list") }
    if has(host, boards) { return Page() }

    // A company's own site.
    let jobID = u.queryItems?.contains { ["gh_jid", "ashby_jid", "jobid", "job_id"].contains($0.name.lowercased()) } ?? false
    let careers = has(host, #"(^|\.)(careers?|jobs?)\."#) || has(u.path, #"/(careers?|jobs?|positions?|openings?|vacanc(y|ies)|opportunit(y|ies)|join-us|work-with-us|internships?)(/|$)"#)
    guard jobID || careers, !has(u.path, #"/(blog|news|articles?|advice|stories|events?|guides?|faqs?)(/|$)"#) else { return Page() }
    let (company, role) = readTitle(title, host: host, path: path)
    // One job, or a page listing many?
    let last = path.last ?? "", list = has(role, #"\b(jobs|careers|internships|openings|opportunities|positions|roles|programs?|search)\b"#)
    let single = jobID || (path.count >= 2 && (has(u.path, #"\d{4,}|[0-9a-f]{8}-[0-9a-f]{4}"#) || last.contains("-")))
    if !single { return Page() }
    if list { return Page(unsure: true) }
    let intern = soundsLikeInternship(role)
    return Page(kind: intern ? "intern" : jobID ? "job" : "none", company: company, role: role, unsure: true)
}

/// Splits a page title into company and role.
private func readTitle(_ title: String, host: String, path: [String]) -> (company: String, role: String) {
    func on(_ d: String) -> Bool { host == d || host.hasSuffix("." + d) }
    func cut(_ s: String, _ sep: String, last: Bool = false) -> (String, String)? {
        guard let r = s.range(of: sep, options: last ? [.backwards, .caseInsensitive] : .caseInsensitive) else { return nil }
        let a = trim(String(s[..<r.lowerBound])), b = trim(String(s[r.upperBound...]))
        return a.isEmpty || b.isEmpty ? nil : (a, b)
    }
    func head(_ s: String) -> String { trim(s.components(separatedBy: " | ")[0].components(separatedBy: " - ")[0].components(separatedBy: " – ")[0].components(separatedBy: " — ")[0]) }
    let slug = nice(path.first ?? "")
    if on("greenhouse.io") {
        let t = title.replacingOccurrences(of: "Job Application for ", with: "")
        if let (r, c) = cut(t, " at ", last: true) { return (c, r) }
        return (slug == "Embed" ? "" : slug, t)
    }
    if on("lever.co") { return cut(title, " - ") ?? (slug, title) }
    if on("ashbyhq.com") { return cut(title, " @ ", last: true).map { ($1, $0) } ?? (slug, title) }
    if on("myworkdayjobs.com") { return (nice(host.components(separatedBy: ".")[0]), title) }
    if on("linkedin.com") || on("joinhandshake.com") {
        var p = title.components(separatedBy: " | ")
        if let l = p.last, ["linkedin", "handshake"].contains(l.lowercased()) { p.removeLast() }
        return (p.count > 1 ? p[1] : "", p.first ?? "")
    }
    if on("indeed.com") { return ("", head(title)) }
    let title = title.replacingOccurrences(of: #"\s[-|–—]\sCareers at "#, with: " at ", options: .regularExpression)
    if let (r, c) = cut(title, " @ ", last: true) ?? cut(title, " at ", last: true) { return (head(c), r) }
    if ["smartrecruiters.com", "workable.com", "rippling.com", "jobvite.com"].contains(where: on) { return (slug, head(title)) }
    if has(host, boards) { return ("", head(title)) }
    let site = host.components(separatedBy: ".").dropLast().filter { !["www", "careers", "career", "jobs", "job", "apply", "co", "com"].contains($0) }.last ?? ""
    return (nice(site), head(title))
}

// MARK: The page's own label
/// Many job pages carry a hidden JobPosting label for search engines, with the exact title, company and type.
/// Pages with several are lists, so those don't count.
func readLabel(_ html: String) -> Page? {
    var found: [[String: Any]] = []
    func walk(_ x: Any) {
        if let a = x as? [Any] { a.forEach(walk) }
        guard let d = x as? [String: Any] else { return }
        if (d["@type"] as? String == "JobPosting") || (d["@type"] as? [String])?.contains("JobPosting") == true { found.append(d) } else { d.values.forEach(walk) }
    }
    let r = try! NSRegularExpression(pattern: #"<script[^>]*application/ld\+json[^>]*>(.*?)</script>"#, options: [.dotMatchesLineSeparators, .caseInsensitive])
    for m in r.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
        guard let s = Range(m.range(at: 1), in: html), let j = try? JSONSerialization.jsonObject(with: Data(html[s].utf8)) else { continue }
        walk(j)
    }
    func plain(_ x: Any?) -> String {
        var s = x as? String ?? ""
        for (a, b) in [("&#39;", "'"), ("&quot;", "\""), ("&nbsp;", " "), ("&#8211;", "–"), ("&amp;", "&")] { s = s.replacingOccurrences(of: a, with: b) }
        return trim(s)
    }
    guard Set(found.map { plain($0["title"]) }).count == 1, let d = found.first else { return nil }
    let role = plain(d["title"]), org = d["hiringOrganization"], type = (d["employmentType"] as? [String])?.joined(separator: " ") ?? d["employmentType"] as? String ?? ""
    guard !role.isEmpty else { return nil }
    return Page(kind: soundsLikeInternship(role) || has(type, #"\bintern"#) ? "intern" : "job", company: plain((org as? [String: Any])?["name"] ?? org), role: role)
}

/// The address to look at, without tracking or sign-in details. Nil for anything that isn't a plain public website,
/// and for the big job sites, which only answer real browsers.
func labelAddress(_ url: String) -> URL? {
    guard var u = URLComponents(string: url), u.scheme == "https", let h = u.host?.lowercased(), h.contains("."), u.port == nil, u.user == nil,
          !has(h, #"^[\d.]+$|:|\.(local|internal|lan|home|corp|test)$|(^|\.)(linkedin|indeed|glassdoor|joinhandshake)\.com$"#) else { return nil }
    let keep = u.queryItems?.filter { ["gh_jid", "ashby_jid", "jobid", "job_id"].contains($0.name.lowercased()) } ?? []
    u.queryItems = keep.isEmpty ? nil : keep; u.fragment = nil
    return u.url
}

/// Small one-off downloads: no cookies, nothing saved, and no mention of this app.
let downloads: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 5; c.timeoutIntervalForResource = 8; c.httpShouldSetCookies = false; c.urlCache = nil
    c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"]
    return URLSession(configuration: c)
}()

private var checked: [String: Page] = [:]
/// Checks a page. `first` gets the instant answer, `done` the final one, which can take a moment when the label is needed.
func identify(title: String, url: String, first: (Page) -> Void = { _ in }, done: @escaping (Page) -> Void) {
    let key = url + " " + title
    if let p = checked[key] { return done(p) }
    let guess = checkPage(title: title, url: url)
    guard guess.unsure, let address = labelAddress(url) else { return done(guess) }
    first(guess)
    downloads.dataTask(with: address) { d, r, _ in
        var p = guess; p.unsure = false
        let ok = (r as? HTTPURLResponse)?.statusCode == 200
        if ok, let d, d.count < 5_000_000, let l = readLabel(String(decoding: d, as: UTF8.self)) {
            p = l; if p.company.isEmpty { p.company = guess.company }
            if guess.kind == "intern" { p.kind = "intern" }
        }
        DispatchQueue.main.async {
            if ok { if checked.count > 50 { checked = [:] }; checked[key] = p }
            done(p)
        }
    }.resume()
}
