import AppKit

func checkFeatures(_ snapshot:[Session]) throws {
    for s in snapshot {
        guard let url = Jump.destination(s) else { fatalError("Missing session route") }
        if s.source == .copilot {
            precondition(url.scheme == "vscode-chat-session" && url.host == "local")
            precondition(Data(base64Encoded:url.lastPathComponent) == Data(s.id.dropFirst(3).utf8))
        } else {
            precondition(NSWorkspace.shared.urlForApplication(toOpen:url) != nil)
            if s.claude { print("Claude route",url.host ?? "-") }
            else { precondition(url.lastPathComponent == s.id && url.host == "threads") }
        }
    }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:scratch) }
    let now = Date()
    var s = Session(id:UUID().uuidString.lowercased(),claude:false)
    s.status = "进行中"; s.start = now.addingTimeInterval(-30); s.last = s.start
    let file = scratch.appendingPathComponent("codex-"+s.id)
    try Data().write(to:file)
    let marked = Approval.pending([s],directory:scratch,now:now.addingTimeInterval(Approval.confirmationDelay+1))
    precondition(marked.first?.state == "待授权")
    precondition(MenuStatus(items:marked).text.contains("待授权"))
    try FileManager.default.removeItem(at:file)
    precondition(Approval.pending([s],directory:scratch).first?.waiting == nil)
    // Reuse the approval routing read from real logs with throwaway markers.
    // No files are sent to the running app or the provider.
    let automatic = snapshot.filter { $0.source == .codex && !$0.approvalRoute.canAskUser }
    for var session in automatic {
        let marker = scratch.appendingPathComponent("codex-"+session.id.lowercased())
        session.begin(now.addingTimeInterval(-10))
        try Data().write(to:marker)
        let replay = Approval.pending([session],directory:scratch,now:now.addingTimeInterval(120))
        precondition(replay[0].waiting == nil)
        try FileManager.default.removeItem(at:marker)
    }
    print("Local Codex routes with no manual review:",automatic.count,"of",snapshot.filter{$0.source == .codex}.count,"(isolated markers)")
    let c = Calendar.current
    let monday = c.date(from:DateComponents(year:2026,month:12,day:28))!
    let sunday = c.date(byAdding:.day,value:-1,to:monday)!
    s.days = [sunday:40,monday:60]
    precondition(buckets([s],weekly:true,now:monday).map(\.value).suffix(2) == [40,60])
    precondition(buckets([s],weekly:false,now:monday).map(\.value).suffix(2) == [40,60])
    var test = Session(id:"test",claude:false)
    var seen:[String:Int] = [:]
    for (stamp,count) in [("2026-12-23T00:00:00.000Z",25),("2026-12-24T00:00:00.000Z",60),("2026-12-24T00:00:05.000Z",60)] {
        test.consume(["type":"event_msg","timestamp":stamp,"payload":["type":"token_count","info":["total_token_usage":["total_tokens":count]]]],usage:&seen)
    }
    precondition(test.days.values.sorted() == [25,35])
    print("Routes, approval and day/week checks passed")
}

func checkInsights() {
    let now = Date()
    var s = Session(id:"activity",claude:false)
    var usage:[String:Int] = [:]
    func send(_ category:String, _ payload:Object) {
        s.consume(["timestamp":iso.string(from:now),"type":category,"payload":payload],usage:&usage)
    }
    func event(_ name:String) { send("event_msg",["type":name]) }
    event("task_started")
    for (body,activity) in [("swift test","运行测试"),("cat file","查看文件"),("apply_patch","修改代码"),("swift build","构建项目")] {
        send("response_item",["type":"custom_tool_call","name":"exec","input":body])
        precondition(s.displayActivity == activity)
    }
    send("response_item",["type":"function_call","name":"request_user_input_async","call_id":"q"])
    send("response_item",["type":"function_call_output","output":#"{"accepted":true}"#,"call_id":"q"])
    event("token_count")
    precondition(s.notice?.kind == .reply && MenuStatus(items:[s]).text.contains("待回复"))
    s.waiting = now
    precondition(s.notice?.kind == .approval)
    s.waiting = nil
    send("response_item",["type":"message","role":"user"])
    precondition(s.notice == nil)
    event("stream_error")
    precondition(s.notice == nil)
    send("event_msg",["type":"error","message":"connection lost"])
    precondition(s.notice?.kind == .disconnected)
    event("task_started")
    precondition(s.notice == nil)
    event("task_failed")
    precondition(s.notice?.kind == .failed && MenuStatus(items:[s]).text.contains("任务失败"))
    event("task_started")
    precondition(s.notice(at:now.addingTimeInterval(601))?.kind == .stalled)
    event("turn_aborted")
    precondition(s.notice == nil)
    s = Session(id:"c",claude:true)
    s.consume(["timestamp":iso.string(from:now),"type":"assistant","message":["content":[["type":"tool_use","name":"AskUserQuestion","id":"q"]]]],usage:&usage)
    precondition(s.notice?.kind == .reply)
    s.consume(["timestamp":iso.string(from:now),"type":"user","message":["content":[["type":"tool_result","tool_use_id":"q"]]]],usage:&usage)
    precondition(s.notice == nil)
    let reset = now.addingTimeInterval(86400)
    func limit(_ n:Double) -> Limit { Limit(minutes:10080,left:n,reset:reset) }
    s = Session(id:"quota",claude:false)
    s.samples = (0...6).map{ i in
        QuotaSample(time:now.addingTimeInterval(Double(i-6)*100),limit:limit(26-Double(i)))
    }
    func estimate() -> String { Forecast.estimate(limit(20),sessions:[s,s],now:now).label }
    precondition(estimate() == "约可用 33 分钟")
    precondition(Forecast.estimate(Limit(minutes:10080,left:20,reset:now.addingTimeInterval(3600)),sessions:[s],now:now).label == "估算中")
    s.samples.removeLast()
    precondition(estimate() == "估算中")
    print("Activity, replies, faults, stalls, retry suppression, forecast and reset checks passed")
}

func checkReminders() {
    var tracker = ContextTracker()
    var s = Session(id:"context",claude:false)
    let now = Date()
    s.start = now; s.last = now; s.status = "进行中"; s.capacity = 1000
    func report(_ used:Int,_ after:TimeInterval = 0) -> Session {
        s.context = used
        return tracker.update([s],now:now.addingTimeInterval(after))[0]
    }
    precondition(report(849).notice == nil)
    let low = report(850)
    precondition(low.notice?.kind == .lowContext && low.contextLeft == 15)
    precondition(report(949,10).notice == low.notice)
    let critical = report(950,20)
    precondition(critical.notice?.kind == .criticalContext && critical.contextLeft == 5)
    precondition(report(998,25).notice == critical.notice)
    precondition(report(0).notice == nil && report(200).notice == nil)
    precondition(report(870,30).notice?.date != low.notice?.date)
    s.status = "已完成"
    precondition(report(990).notice == nil)
    s.capacity = 0; s.status = "进行中"
    precondition(report(990).notice == nil)
    precondition(tracker.update([low],enabled:false)[0].notice == nil)
    var approval = Session(id:"approval",claude:false)
    approval.waiting = now
    var reply = Session(id:"question",claude:true)
    reply.question = now; reply.source = .claude
    var board = ReminderBoard()
    let all = [critical,reply,approval]
    board.update(all); board.update(all)
    precondition(board.pending.map{$0.signal.kind} == [.approval,.reply,.criticalContext] && board.recent.isEmpty)
    precondition(MenuStatus(items:all).text.contains("3 待查看"))
    precondition(MenuStatus(items:[critical]).text.contains("上下文"))
    reply.question = nil
    board.update([critical,reply,approval])
    precondition(board.pending.count == 2 && board.recent.first?.session.id == reply.id)
    board.update([critical,approval])
    precondition(board.recent.isEmpty)
    board.update([low])
    precondition(board.pending.count == 1 && board.recent.count == 2)
    board.clearRecent()
    precondition(board.recent.isEmpty && board.pending.count == 1)
    print("15% / 5% thresholds, no repeats, reset, no capacity, inbox ordering, resolution and history passed")
}
