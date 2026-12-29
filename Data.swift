import Foundation
typealias Object = [String:Any]
func obj(_ value:Any?) -> Object { value as? Object ?? [:] }
let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
    return f
}()
private let plainISO = ISO8601DateFormatter()

// Decode one record per pool so Foundation objects from large transcripts
// cannot accumulate until the asynchronous scan finishes.
private func forEachRecord(_ data:Data, _ body:(Object)->Void) {
    var start=data.startIndex
    while start<data.endIndex {
        let end=data[start...].firstIndex(of:10) ?? data.endIndex
        if end>start {
            autoreleasepool {
                if let record=try? JSONSerialization.jsonObject(with:data[start..<end]) as? Object { body(record) }
            }
        }
        start=end+1
    }
}

struct Limit: Codable {
    let minutes:Int, left:Double, reset:Date?
    var label:String {
        if minutes == 10080 { return "每周" }
        if minutes == 0 { return "账户" }
        return minutes % 60 == 0 ? "\(minutes/60) 小时" : "\(minutes) 分钟"
    }
    var expired:Bool { (reset ?? .distantFuture) <= Date() }
    var percent:String { expired ? "待更新" : String(format:"%.0f%%",left) }
}
struct Session:Identifiable,Codable {
    // The transient UI receives values for display only. Keep log offsets, raw
    // quota samples, message identifiers and path inference in the scanner.
    enum CodingKeys:String,CodingKey {
        case id, claude, source, projectPath, contextWarning, activity, question, fault, waiting
        case days, rounds, turn, title, model, start, last, status, total, context, capacity, limits, sample
    }
    let id:String, claude:Bool
    var source:Source = .codex
    var workspace:URL?
    var projectPath = ""
    var projectEvidence = ProjectEvidence()
    var contextWarning:Notice?
    var activity = "分析中"
    var question:Date?, questionID:String?, fault:Notice?
    var samples:[QuotaSample] = []
    var waiting:Date?
    // Only the scanner needs routing metadata. It never executes an approval.
    var approvalRoute = ApprovalRoute()
    var days:[Date:Int] = [:]
    var messageDays:[String:Date] = [:]
    var rounds = 0
    var turn:Date?
    var timerStart:Date { turn ?? start }
    var title = "", model = "", start = Date.distantFuture, last = Date.distantPast
    var status = "未知", total = 0, context = 0, capacity = 0
    var limits:[Limit] = [], sample = Date.distantPast, skip = false
    var active:Bool { waiting != nil || (question.map{Date().timeIntervalSince($0) < 86400} ?? false) || status == "进行中" && Date().timeIntervalSince(last) < 600 }
    var state:String { notice?.kind.title ?? (status == "进行中" && !active ? "暂无更新" : status) }
    var elapsed:String {
        if source == .copilot { return "\(rounds) 次提问" }
        let n = max(0,Int((active ? Date() : last).timeIntervalSince(timerStart)))
        if n >= 86400 { return "跨天记录" }
        if n >= 3600 { return "\(n/3600)h \(n/60%60)m" }
        return "\(n/60)m \(n%60)s"
    }
    mutating func consume(_ d:Object, usage:inout [String:Int]) {
        guard let type = d["type"] as? String, let str = d["timestamp"] as? String,
              let time = iso.date(from:str) ?? plainISO.date(from:str) else { return }
        let p = obj(d["payload"])
        if claude {
            source = .claude
            if d["isApiErrorMessage"] as? Bool == true || type == "error" {
                fail(d,at:time); last = time; return
            }
            guard ["user","assistant"].contains(type) else { return }
            if d["isSidechain"] as? Bool == true { skip = true; return }
            let msg = obj(d["message"]), u = obj(msg["usage"])
            if type == "user" {
                let blocks = msg["content"] as? [Object] ?? []
                if !blocks.contains(where:{$0["type"] as? String == "tool_result"}) { begin(time) }
                else {
                    if blocks.contains(where:{($0["tool_use_id"] as? String) == questionID}) { question = nil; questionID = nil }
                    activity = "分析中"
                }
            }
            model = msg["model"] as? String ?? model
            if let path = d["cwd"] as? String {
                // Claude can change directories mid-conversation. Keep the launch root.
                if projectPath.isEmpty { projectPath = ProjectEvidence.canonical(path) }
                title = URL(fileURLWithPath:path).lastPathComponent
            }
            if !u.isEmpty {
                context = ["input_tokens","output_tokens","cache_creation_input_tokens","cache_read_input_tokens"].reduce(0){$0 + (u[$1] as? Int ?? 0)}
            }
            if type == "assistant", let key = msg["id"] as? String, !u.isEmpty {
                let day = messageDays[key] ?? Calendar.current.startOfDay(for:time)
                messageDays[key] = day
                days[day,default:0] += context - (usage[key] ?? 0)
                total += context - (usage[key] ?? 0)
                usage[key] = context
            }
            let calls = (msg["content"] as? [Object] ?? []).filter{$0["type"] as? String == "tool_use"}
            if type == "user" || msg["stop_reason"] as? String == "tool_use" || !calls.isEmpty {
                status = "进行中"; fault = nil
                for call in calls {
                    identify(call["name"] as? String ?? "",input:obj(call["input"])["command"] as? String ?? "",at:time,id:call["id"] as? String)
                }
            } else { end("已回复",at:time) }
        } else if type == "response_item" {
            guard status == "进行中" else { return }
            response(p,at:time); return
        } else if type == "session_meta" {
            skip = obj(p["source"])["subagent"] != nil
            if let path = p["cwd"] as? String {
                projectPath = ProjectEvidence.canonical(path)
                title = URL(fileURLWithPath:path).lastPathComponent
            }
        } else if type == "compacted" {
            context = 0
            contextWarning = nil
        } else if type == "turn_context" {
            approvalRoute.update(p)
            if projectPath.isEmpty, let path = p["cwd"] as? String {
                projectPath = ProjectEvidence.canonical(path)
            }
            model = p["model"] as? String ?? model
            skip = model.contains("auto-review")
        } else if type == "event_msg" {
            switch p["type"] as? String {
            case "thread_settings_applied":
                if let thread = p["thread_id"] as? String, thread.lowercased() != id.lowercased() { return }
                approvalRoute.update(obj(p["thread_settings"]))
                return
            case "item_completed":
                projectEvidence.record(obj(p["item"]),root:projectPath)
                return
            case "task_started","user_message": begin(time)
            case "request_user_input","user_input_requested": question = time
            case "user_input_response","user_input_received": question = nil; questionID = nil
            case "task_failed","error","turn_failed": fail(p,at:time)
            case "stream_error": activity = "重新连接"
            case "exec_command_begin": activity = "运行命令"
            case "patch_apply_begin": activity = "修改代码"
            case "web_search_begin": activity = "查找资料"
            case "task_complete":
                if p["status"] as? String == "failed" { fail(p,at:time) }
                else if fault == nil { end("已完成",at:time) }
            case "turn_aborted","task_cancelled":
                if fault == nil { end("已中止",at:time) }
            case "token_count":
                let info = obj(p["info"]), r = obj(p["rate_limits"])
                if let next = obj(info["total_token_usage"])["total_tokens"] as? Int {
                    days[Calendar.current.startOfDay(for:time),default:0] += max(0,next-total)
                    total = next
                }
                context = obj(info["last_token_usage"])["total_tokens"] as? Int ?? context
                capacity = info["model_context_window"] as? Int ?? capacity
                if (r["limit_id"] as? String ?? "codex") == "codex" && time >= sample {
                    let values = ["primary","secondary"].compactMap { key -> Limit? in
                        let item = obj(r[key])
                        guard let used = item["used_percent"] as? Double else { return nil }
                        return Limit(minutes:item["window_minutes"] as? Int ?? 0,left:min(100,max(0,100-used)),reset:(item["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:)))
                    }
                    if !values.isEmpty {
                        limits = values; sample = time
                        if time.timeIntervalSinceNow >= -86400 {
                            samples.append(contentsOf:values.map{QuotaSample(time:time,limit:$0)})
                            if samples.count > 4096 { samples.removeFirst(1024) }
                        }
                    }
                }
            default: return
            }
        } else { return }
        start = min(start,time)
        last = max(last,time)
    }
}
final class Reader {
    var usage:[String:Int] = [:]
    var offset:UInt64 = 0
    private var modified:Date?
    private var previousSize = -1
    private var inode:Int?
    var session:Session
    init(_ url:URL,_ claude:Bool) {
        session = Session(id:String(url.deletingPathExtension().lastPathComponent.suffix(36)),claude:claude)
    }
    func update(_ url:URL, date:Date, size:Int, fileID:Int?) {
        if modified == date && size == previousSize && inode == fileID { return }
        if modified != nil && (size <= previousSize || inode != fileID) {
            offset = 0
            usage.removeAll()
            session = Session(id:session.id,claude:session.claude)
        }
        guard !session.skip, let file = try? FileHandle(forReadingFrom:url) else { return }
        defer { try? file.close() }
        do {
            if size == offset { return }
            try file.seek(toOffset:offset)
            var data = Data()
            while let chunk = try autoreleasepool(invoking:{try file.read(upToCount:262144)}), !chunk.isEmpty {
                // Search only newly read bytes. Keep one partial record across
                // chunk boundaries and commit offsets only at complete newlines.
                var start = chunk.startIndex
                while let end = chunk[start...].firstIndex(of:10) {
                    autoreleasepool {
                        let record:Data
                        if data.isEmpty {
                            record = chunk[start..<end]
                        } else {
                            data.append(chunk[start..<end])
                            record = data
                            data = Data()
                        }
                        offset += UInt64(record.count+1)
                        if let d = try? JSONSerialization.jsonObject(with:record) as? Object {
                            session.consume(d,usage:&usage)
                        }
                    }
                    if session.skip { return }
                    start = end+1
                }
                if start<chunk.endIndex { data.append(chunk[start...]) }
            }
            modified = date
            previousSize = size
            inode = fileID
        } catch { return }
    }
}
final class Store {
    let vs = VSHistory()
    private var names:[String:String] = [:]
    private var indexDate:Date?
    var readers:[URL:Reader] = [:]
    let home = FileManager.default.homeDirectoryForCurrentUser
    let codex = ProcessInfo.processInfo.environment["CODEX_HOME"].map{URL(fileURLWithPath:$0)} ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    func scan(_ enabled:Set<Source> = [.codex,.claude,.copilot]) -> [Session] {
        let indexURL = codex.appendingPathComponent("session_index.jsonl")
        if enabled.contains(.codex),
           let date = try? indexURL.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
           date != indexDate, let index = try? Data(contentsOf:indexURL,options:.mappedIfSafe) {
            names.removeAll(keepingCapacity:true)
            indexDate = date
            forEachRecord(index) { d in
                if let id = d["id"] as? String { names[id] = d["thread_name"] as? String }
            }
        }
        if !enabled.contains(.codex) { names = [:]; indexDate = nil }
        if !enabled.contains(.copilot) { vs.cache = [:] }
        // Keep incremental offsets only for readers needed by this scan.
        // Dropped logs can be replayed if their modification date changes.
        var activeReaders:[URL:Reader] = [:]
        var result = enabled.contains(.copilot) ? vs.load(home) : []
        for (base,claude) in [(codex.appendingPathComponent("sessions"),false),(home.appendingPathComponent(".claude/projects"),true)] {
            guard enabled.contains(claude ? .claude : .codex) else { continue }
            let keys:Set<URLResourceKey> = [.contentModificationDateKey,.fileSizeKey,.fileIdentifierKey]
            guard let files = FileManager.default.enumerator(at:base,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles]) else { continue }
            var urls:[(URL,Date,Int,Int?)] = []
            for case let url as URL in files where url.pathExtension == "jsonl" && !url.pathComponents.contains("subagents") {
                if let meta = try? url.resourceValues(forKeys:keys), let date = meta.contentModificationDate, let size = meta.fileSize {
                    urls.append((url,date,size,meta.fileIdentifier.map{Int(truncatingIfNeeded:$0)}))
                }
            }
            var grouped:[String:[String:Int]] = [:]
            var accepted = 0
            urls.sort(by:{$0.1 > $1.1})
            for (url,date,size,fileID) in urls {
                if accepted >= 40 { break }
                let reader = readers[url] ?? Reader(url,claude)
                activeReaders[url] = reader
                autoreleasepool { reader.update(url,date:date,size:size,fileID:fileID) }
                var s = reader.session
                if s.skip || s.last == .distantPast { continue }
                if !claude {
                    s.title = names[s.id] ?? s.title
                    s.projectPath = s.projectEvidence.preferredPath ?? s.projectPath
                }
                if claude {
                    if let i = result.firstIndex(where:{$0.source == .claude && $0.id == s.id}) {
                        let previous = result[i]
                        var merged = previous.last >= s.last ? previous : s
                        merged.start = min(previous.start,s.start)
                        merged.messageDays = previous.messageDays.merging(s.messageDays,uniquingKeysWith:min)
                        grouped[s.id,default:[:]].merge(reader.usage,uniquingKeysWith:max)
                        merged.days = [:]
                        for (key,n) in grouped[s.id] ?? [:] {
                            if let date = merged.messageDays[key] { merged.days[date,default:0] += n }
                        }
                        merged.total = grouped[s.id,default:[:]].values.reduce(0,+)
                        result[i] = merged
                        continue
                    }
                    grouped[s.id] = reader.usage
                }
                result.append(s)
                accepted += 1
            }
        }
        readers = activeReaders
        // Per-message IDs are only needed while merging duplicate log files.
        for i in result.indices where result[i].claude { result[i].messageDays = [:] }
        return result.sorted { $0.active != $1.active ? $0.active : $0.last > $1.last }
    }
}

enum Source:String, CaseIterable, Codable {
    case all = "全部", codex = "Codex", claude = "Claude", copilot = "Copilot"
}

// Only replay changes affecting session metadata. Ignore response bodies and tool output.
func copilotSession(_ data:Data, log:Bool, id:String) -> Session? {
    var header:Object = [:], requests:[Object] = []
    let fields:Set<String> = ["modelId","timestamp","agent","isCanceled"]
    let headerKeys:Set<String> = ["customTitle","creationDate","lastMessageDate"]
    func metadata(_ request:Object) -> Object {
        var fieldsOnly = request.filter { fields.contains($0.key) }
        if let id = obj(request["agent"])["id"] as? String { fieldsOnly["agent"] = ["id":id] }
        else { fieldsOnly["agent"] = nil }
        return fieldsOnly
    }
    func reset(_ value:Object) {
        header = value.filter { headerKeys.contains($0.key) }
        requests = (value["requests"] as? [Object] ?? []).map(metadata)
    }
    if log {
        forEachRecord(data) { e in
            guard let kind = e["kind"] as? Int else { return }
            if kind == 0 { reset(obj(e["v"])); return }
            guard let path = e["k"] as? [Any], let key = path.first as? String else { return }
            if key == "requests" {
                if path.count == 1 {
                    let values = (e["v"] as? [Object] ?? []).map(metadata)
                    if kind == 2 {
                        if let i = e["i"] as? Int, (0...requests.count).contains(i) { requests.removeSubrange(i...) }
                        requests += values
                    } else { requests = values }
                } else if let i = path[1] as? Int, requests.indices.contains(i) {
                    if path.count == 2 { requests[i] = metadata(obj(e["v"])) }
                    if path.count == 3, let field = path[2] as? String, fields.contains(field) { requests[i][field] = e["v"] }
                }
            } else if path.count == 1, headerKeys.contains(key) { header[key] = e["v"] }
        }
    } else {
        autoreleasepool { reset(obj(try? JSONSerialization.jsonObject(with:data))) }
    }
    guard let q = requests.last, let date = header["creationDate"] as? Double else { return nil }
    let model = q["modelId"] as? String ?? ""
    guard model.lowercased().hasPrefix("copilot/") || (obj(q["agent"])["id"] as? String ?? "").lowercased().hasPrefix("github.copilot") else { return nil }
    var s = Session(id:"vs-"+id,claude:false)
    s.source = .copilot
    s.title = header["customTitle"] as? String ?? "VS Code · "+String(id.prefix(6))
    s.start = Date(timeIntervalSince1970:date/1000)
    s.last = Date(timeIntervalSince1970:max(date,header["lastMessageDate"] as? Double ?? 0,q["timestamp"] as? Double ?? 0)/1000)
    s.status = q["isCanceled"] as? Bool == true ? "已中止" : "历史记录"
    s.model = model.isEmpty ? "VS Code" : model
    for request in requests {
        if let timestamp = request["timestamp"] as? Double {
            let day = Calendar.current.startOfDay(for:Date(timeIntervalSince1970:timestamp/1000))
            s.days[day,default:0] += 1
        }
    }
    s.rounds = requests.count
    return s
}
final class VSHistory {
    var cache:[URL:(Date,Session?)] = [:]
    func load(_ home:URL) -> [Session] {
        let root = home.appendingPathComponent("Library/Application Support/Code/User")
        let dirs = (try? FileManager.default.contentsOfDirectory(at:root.appendingPathComponent("workspaceStorage"),includingPropertiesForKeys:nil)) ?? []
        var files:[String:(URL,Date)] = [:]
        for dir in dirs.map({$0.appendingPathComponent("chatSessions")}) + [root.appendingPathComponent("globalStorage/emptyWindowChatSessions")] {
            for u in (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.contentModificationDateKey])) ?? [] where ["json","jsonl"].contains(u.pathExtension) {
                let key = u.deletingPathExtension().lastPathComponent
                if let d = try? u.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate, d >= (files[key]?.1 ?? .distantPast) { files[key] = (u,d) }
            }
        }
        let recent = files.sorted{$0.value.1 > $1.value.1}.prefix(40)
        let keep = Set(recent.map { $0.value.0 })
        if cache.keys.contains(where:{ !keep.contains($0) }) { cache = cache.filter { keep.contains($0.key) } }
        return recent.compactMap { id,pair in
            let (url,date) = pair
            if cache[url]?.0 != date {
                autoreleasepool {
                    guard let data = try? Data(contentsOf:url,options:.mappedIfSafe) else {return}
                    var session = copilotSession(data,log:url.pathExtension == "jsonl",id:id)
                    let workspace = url.deletingLastPathComponent().deletingLastPathComponent()
                    session?.workspace = workspace
                    session?.projectPath = ProjectEvidence.vsPath(workspace)
                    cache[url] = (date,session)
                }
            }
            return cache[url]?.1
        }
    }
}

func checkReader() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:url) }
    let reader = Reader(url,false)
    let start = #"{"type":"event_msg","timestamp":"2026-12-01T00:00:00.000Z","payload":{"type":"task_started"}}"# + "\n"
    let end = #"{"type":"event_msg","timestamp":"2026-12-01T00:00:03.000Z","payload":{"type":"task_complete"}}"#
    func write(_ text:String,_ tick:Double,_ id:Int = 1) throws {
        try Data(text.utf8).write(to:url)
        reader.update(url,date:Date(timeIntervalSince1970:tick),size:text.utf8.count,fileID:id)
    }
    try write(start,1)
    try write(start,1)
    precondition(reader.session.status == "进行中")
    try write(start+end,2)
    precondition(reader.session.status == "进行中" && reader.offset == start.utf8.count)
    try write(start+end+"\n",3)
    precondition(reader.session.status == "已完成" && reader.session.elapsed == "0m 3s")
    try write(start,4)
    precondition(reader.session.status == "进行中")
    try write(end+"\n"+start,5,2)
    precondition(reader.session.last.timeIntervalSince(reader.session.start) == 3)
    // A large complete record may span several reads before an incomplete tail.
    let padded = start+String(repeating:" ",count:530000)+end+"\n"
    try write(padded+start.dropLast(),6,3)
    precondition(reader.offset==padded.utf8.count && reader.session.status=="已完成")
    try write(padded+start,7,3)
    precondition(reader.offset==padded.utf8.count+start.utf8.count && reader.session.status=="进行中")
}
