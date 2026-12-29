import AppKit

// A frontmost editor alone is not enough. Only suppress an alert when a recent
// route from the current application instance identifies that exact session.
final class QuietDetector {
    private static let codex = "com.openai.codex"
    private static let claude = "com.anthropic.claudefordesktop"
    private static let maxAge: TimeInterval = 120
    private static let lock = NSLock()
    private static var opened: [String: (id:String, date:Date)] = [:]

    static func didOpen(_ session:Session) {
        guard session.source == .codex || session.source == .claude else { return }
        let app = session.source == .codex ? codex : claude
        lock.lock()
        opened[app] = (session.id, Date())
        lock.unlock()
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var lastWindow: (pid:pid_t, number:Int)?
    private var changedAt = Date.distantPast
    fileprivate struct Candidate {
        let id:String, pid:pid_t, source:Source
        let time:Date

        func stillFront(pid:pid_t?, now:Date, items:[Session]) -> String? {
            guard pid == self.pid, QuietDetector.matches(id:id,routeDate:time,now:now,notBefore:.distantPast,
                jump:QuietDetector.lastOpen(for:source),source:source,items:items) else { return nil }
            return id
        }
    }
    private var candidate:Candidate?

    private static func lastOpen(for source:Source) -> (id:String,date:Date)? {
        lock.lock()
        defer { lock.unlock() }
        return opened[source == .codex ? codex : claude]
    }

    // Called serially by the background scanner. No accessibility or capture API.
    func viewedSession(in items:[Session]) -> String? {
        candidate = nil
        guard let host = NSWorkspace.shared.frontmostApplication,
              let bundle = host.bundleIdentifier, host.isActive, !host.isHidden,
              bundle == Self.codex || bundle == Self.claude else { return nil }
        let source:Source = bundle == Self.codex ? .codex : .claude
        guard items.contains(where:{$0.source == source && $0.notice != nil}) else { return nil }
        let now = Date(), pid = host.processIdentifier
        guard let number = Self.singleWindow(pid) else { changedAt = now; return nil }
        if let old = lastWindow, old.pid == pid, old.number != number { changedAt = now }
        lastWindow = (pid,number)
        guard let file = source == .codex ? codexLog(pid,now) : home.appendingPathComponent("Library/Logs/Claude/main.log"),
              let data = Self.tail(file), let route = Self.route(data,source:source) else { return nil }
        let id = source == .codex ? route.id : claudeCLI(route.id)
        guard let id, let launch = host.launchDate, Self.matches(id:id, routeDate:route.time, now:now,
              notBefore:max(changedAt,launch), jump:Self.lastOpen(for:source), source:source, items:items) else { return nil }
        candidate = Candidate(id:id,pid:pid,source:source,time:route.time)
        return id
    }

    // Main-thread check just before the banner is presented. Does not read files.
    func stillFront(_ id:String?, in items:[Session]) -> String? {
        guard let id, let c = candidate, c.id == id, let front = NSWorkspace.shared.frontmostApplication,
              front.isActive, !front.isHidden else { return nil }
        return c.stillFront(pid:front.processIdentifier,now:Date(),items:items)
    }

    fileprivate static func matches(id:String, routeDate:Date, now:Date, notBefore:Date,
                                    jump:(id:String,date:Date)?, source:Source, items:[Session]) -> Bool {
        guard routeDate >= notBefore, (0...maxAge).contains(now.timeIntervalSince(routeDate)) else { return false }
        if let jump, jump.id != id && jump.date > routeDate { return false }
        return items.contains{$0.id == id && $0.source == source && $0.notice != nil}
    }

    private static func singleWindow(_ pid:pid_t) -> Int? {
        // Use only PID, bounds, layer and number. Window names and pixels aren't needed.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID)
        return singleWindow(pid,in:list as? [[String:Any]] ?? [])
    }

    fileprivate static func singleWindow(_ pid:pid_t, in list:[[String:Any]]) -> Int? {
        let windows = list.filter {
            guard $0["kCGWindowOwnerPID"] as? pid_t == pid,
                  $0["kCGWindowLayer"] as? Int == 0,
                  let b = $0["kCGWindowBounds"] as? [String:Any] else { return false }
            return (b["Width"] as? Double ?? 0) >= 260 && (b["Height"] as? Double ?? 0) >= 180
        }
        return windows.count == 1 ? windows.first?["kCGWindowNumber"] as? Int : nil
    }

    private func codexLog(_ pid:pid_t, _ now:Date) -> URL? {
        var utc = Calendar(identifier:.gregorian)
        utc.timeZone = TimeZone(secondsFromGMT:0)!
        let root = home.appendingPathComponent("Library/Logs/com.openai.codex")
        var newest: (url:URL,time:Date)?
        for delta in [0,-1] {
            guard let day = utc.date(byAdding:.day,value:delta,to:now) else { continue }
            let d = utc.dateComponents([.year,.month,.day],from:day)
            let base = root.appendingPathComponent(String(format:"%04d/%02d/%02d",d.year!,d.month!,d.day!))
            let files = try? FileManager.default.contentsOfDirectory(at:base,includingPropertiesForKeys:[.contentModificationDateKey])
            for url in files ?? [] where url.lastPathComponent.contains("-\(pid)-t0-") && url.pathExtension == "log" {
                guard let date = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                      date > (newest?.time ?? now.addingTimeInterval(-Self.maxAge)) else { continue }
                newest = (url,date)
            }
        }
        return newest?.url
    }

    private static func tail(_ file:URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom:file) else { return nil }
        defer { try? handle.close() }
        do {
            let end = try handle.seekToEnd()
            let limit:UInt64 = 512 * 1024
            try handle.seek(toOffset:end > limit ? end-limit : 0)
            return try handle.read(upToCount:Int(limit))
        } catch { return nil }
    }

    fileprivate static func route(_ data:Data, source:Source) -> (id:String,time:Date)? {
        let marker = source == .codex ? " [electron-message-handler] IAB_LIFECYCLE received browser sidebar owner sync " :
            " [CCD] LocalSessions.setFocusedSession: sessionId="
        // Only inspect the latest sync event; a null focus or settings page supersedes old routes.
        guard let range = data.range(of:Data(marker.utf8),options:.backwards) else { return nil }
        let start = data[..<range.lowerBound].lastIndex(of:10).map{$0+1} ?? data.startIndex
        let end = data[range.upperBound...].firstIndex(of:10) ?? data.endIndex
        guard end-start < 1500, let line = String(data:data[start..<end],encoding:.utf8) else { return nil }
        if source == .codex {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
            guard let stamp = line.split(separator:" ").first, let time = iso.date(from:String(stamp)),
                  let field = line.split(separator:" ").last(where:{$0.hasPrefix("ownerRoutePath=")}),
                  field.hasPrefix("ownerRoutePath=/local/") else { return nil }
            let id = String(field.dropFirst("ownerRoutePath=/local/".count))
            guard UUID(uuidString:id) != nil else { return nil }
            return (id,time)
        }
        let df = DateFormatter()
        df.locale = Locale(identifier:"en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let value = line.components(separatedBy:marker).last ?? ""
        guard let time = df.date(from:String(line.prefix(19))), value.hasPrefix("local_"),
              UUID(uuidString:String(value.dropFirst(6))) != nil else { return nil }
        return (value,time)
    }

    private func claudeCLI(_ local:String) -> String? {
        struct Pair:Decodable { let sessionId:String; let cliSessionId:String }
        let base = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        let fm = FileManager.default
        let accounts = (try? fm.contentsOfDirectory(at:base,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        for account in accounts {
            let roots = (try? fm.contentsOfDirectory(at:account,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
            for root in roots {
                let file = root.appendingPathComponent(local+".json")
                guard let data = try? Data(contentsOf:file), let pair = try? JSONDecoder().decode(Pair.self,from:data),
                      pair.sessionId == local, UUID(uuidString:pair.cliSessionId) != nil else { continue }
                return pair.cliSessionId
            }
        }
        return nil
    }
}

func checkQuiet() {
    let id = UUID().uuidString.lowercased()
    let other = UUID().uuidString.lowercased()
    let head = "2026-12-27T22:19:56.923Z info [electron-message-handler] IAB_LIFECYCLE received browser sidebar owner sync ownerRoutePath="
    let first = head+"/local/"+id+" windowId=1\n"
    let time = QuietDetector.route(Data(first.utf8),source:.codex)!.time
    let next = first+head+"/local/"+other+" windowId=1\n"
    precondition(QuietDetector.route(Data(next.utf8),source:.codex)?.id == other)
    precondition(QuietDetector.route(Data((next+head+"/settings").utf8),source:.codex) == nil)
    let focus = "2026-12-28 06:03:07 [info] [CCD] LocalSessions.setFocusedSession: sessionId="
    let claude = focus+"local_"+other+"\n"
    precondition(QuietDetector.route(Data(claude.utf8),source:.claude)?.id == "local_"+other)
    precondition(QuietDetector.route(Data((claude+focus+"null").utf8),source:.claude) == nil)
    var s = Session(id:id,claude:false)
    s.waiting = Date()
    func matches(_ id:String, _ age:Double, _ cutoff:Double = -1, _ source:Source = .codex, _ jump:(String,Date)? = nil) -> Bool {
        QuietDetector.matches(id:id,routeDate:time,now:time.addingTimeInterval(age),notBefore:time.addingTimeInterval(cutoff),
                              jump:jump,source:source,items:[s])
    }
    precondition(matches(id,10) && !matches(other,10) && !matches(id,121) && !matches(id,-2))
    precondition(!matches(id,10,1) && !matches(id,10,-1,.claude))
    precondition(!matches(id,10,-1,.codex,(other,time.addingTimeInterval(1))))
    let c = QuietDetector.Candidate(id:id,pid:10,source:.codex,time:time)
    precondition(c.stillFront(pid:10,now:time,items:[s]) == id)
    precondition(c.stillFront(pid:11,now:time,items:[s]) == nil)
    precondition(c.stillFront(pid:nil,now:time,items:[s]) == nil)
    precondition(c.stillFront(pid:10,now:time,items:[]) == nil)
    let normal:[String:Any] = ["kCGWindowOwnerPID":pid_t(10),"kCGWindowLayer":0,"kCGWindowNumber":7,
                               "kCGWindowBounds":["Width":900.0,"Height":640.0]]
    var helper = normal
    helper["kCGWindowBounds"] = ["Width":64.0,"Height":64.0]
    precondition(QuietDetector.singleWindow(10,in:[helper,normal]) == 7)
    precondition(QuietDetector.singleWindow(10,in:[helper]) == nil)
    precondition(QuietDetector.singleWindow(10,in:[normal,normal]) == nil)
    precondition(QuietDetector.singleWindow(11,in:[normal]) == nil)
    precondition(QuietDetector().stillFront(id,in:[s]) == nil)
    print("Quiet detector: focus, route change, app mismatch, stale/invalid routes and uncertain windows passed")
}
