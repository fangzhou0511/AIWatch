import SwiftUI
import AppKit

func verifyWaiting(_ provider:String) throws {
    let helper = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AIWatch/AIWatchSignal")
    let id = UUID().uuidString.lowercased()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = root.appendingPathComponent("Library/Application Support/AIWatch/Waiting")
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    var s = Session(id:id,claude:provider == "claude")
    s.source = s.claude ? .claude : .codex
    s.title = "AI Watch Test"
    s.status = "进行中"
    s.start = Date().addingTimeInterval(-60)
    s.last = s.start
    let banner = Banner()
    func fire(_ event:String) throws {
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = helper; p.arguments = [provider]
        p.environment = ["HOME":root.path,"CFFIXED_USER_HOME":root.path]
        p.standardInput = input; p.standardOutput = output
        try p.run()
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject:["hook_event_name":event,"session_id":id,"tool_name":"Bash"]))
        input.fileHandleForWriting.closeFile()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0 && output.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }
    let watcher = ApprovalWatcher(directory:directory)
    defer { withExtendedLifetime(watcher) {} }
    var observed = [Bool]()
    watcher.start {
        let current = Approval.pending([s],directory:directory)
        observed.append(current[0].waiting != nil)
    }
    try fire("PermissionRequest")
    precondition(Approval.pending([s],directory:directory)[0].waiting == nil)
    RunLoop.main.run(until:Date().addingTimeInterval(0.6))
    try fire("PostToolUse")
    RunLoop.main.run(until:Date().addingTimeInterval(0.15))
    precondition(observed.isEmpty)
    try fire("PermissionRequest")
    RunLoop.main.run(until:Date().addingTimeInterval(Approval.confirmationDelay+0.3))
    let pending = Approval.pending([s],directory:directory)
    precondition(observed == [true])
    let status = MenuStatus(items:pending)
    precondition(status.text.contains("待授权") && status.icon != nil)
    banner.update(pending,visible:false)
    RunLoop.main.run(until:Date().addingTimeInterval(0.6))
    precondition(banner.window?.isVisible == true)
    let view = banner.window!.contentView!
    let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
    view.cacheDisplay(in:view.bounds,to:rep)
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Tests/"+provider+"-test.png"))
    try fire("PostToolUse")
    let final = Approval.revalidate(pending,directory:directory)
    banner.update(final,visible:false)
    RunLoop.main.run(until:Date().addingTimeInterval(0.2))
    precondition(observed == [true,false])
    precondition(final[0].waiting == nil && banner.window == nil)
    print(provider,"permission -> banner -> cleared OK")
}
func integration() throws {
    try checkApprovalRouting()
    checkApprovalFrequency()
    checkLoginItem()
    checkQuiet()
    try MainActor.assumeIsolated {
        try verifyCompactPanel()
        verifyMotion()
        try checkQuickPreview()
        verifyQuietBanners()
        try verifyNewViews()
    }
    checkReminders()
    try checkHealth()
    try checkProjects()
    checkInsights()
    try checkAlerts()
    try replayPrompts()
    let items = Store().scan()
    try checkFeatures(items)
    if CommandLine.arguments.contains("--open-copilot"), let session = items.first(where:{$0.source == .copilot}) {
        let dir = Approval.folder.deletingLastPathComponent().appendingPathComponent("Copilot")
        let result = dir.appendingPathComponent(String(session.id.dropFirst(3))+".result")
        try Jump.openCopilot(session)
        RunLoop.main.run(until:Date().addingTimeInterval(5))
        precondition(!FileManager.default.fileExists(atPath:result.path))
        print("Copilot launch request sent")
    }
    for provider in ["codex","claude"] { try verifyWaiting(provider) }
    for src in [Source.codex,.claude,.copilot] {
        let sessions = items.filter{$0.source == src}
        for weekly in [false,true] {
            let data = buckets(sessions,weekly:weekly)
            let sum = sessions.flatMap{$0.days}.filter{$0.key >= data.first!.id && $0.key <= Date()}.reduce(0){$0+$1.value}
            precondition(data.count == (weekly ? 8 : 7) && data.reduce(0){$0+$1.value} == sum)
            print(src.rawValue,weekly ? "weekly":"daily",sum)
        }
    }
}

func checkAlerts() throws {
    let now = Date()
    var sample = Session(id:"test",claude:false)
    sample.start = now
    sample.last = now
    let banner = Banner()
    sample.begin(now)
    sample.waiting = now
    banner.update([sample],visible:false)
    sample.waiting = nil
    sample.question = now
    banner.update([sample],visible:false)
    precondition(banner.shown[sample.id]?.kind == .reply)
    banner.update([],visible:false)
    print("Approval to reply transition passed")
    for kind in [Attention.reply,.failed,.disconnected,.stalled] {
        sample.begin(now)
        sample.last = now
        if kind == .reply { sample.question = now }
        else if kind == .stalled { sample.last = now.addingTimeInterval(-610) }
        else { sample.end(kind.title,at:now,issue:kind) }
        banner.update([sample],visible:false)
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        guard let window = banner.window else { fatalError("No banner") }
        precondition(window.isVisible && window.level == .statusBar)
        let view = window.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Tests/alert-\(kind.rawValue).png"))
        banner.hide()
        banner.update([sample],visible:false)
        precondition(banner.window == nil)
        sample.begin(now)
        sample.last = now
        banner.update([sample],visible:false)
        precondition(banner.shown.isEmpty)
        print("Banner, dismissal and recovery OK",kind.title)
    }
}
func replayPrompts() throws {
    let files = FileManager.default.enumerator(at:Store().codex.appendingPathComponent("sessions"),includingPropertiesForKeys:nil)!
    var prompts = 0, replies = 0
    for case let url as URL in files where url.pathExtension == "jsonl" {
        var session = Session(id:"test",claude:false)
        var usage:[String:Int] = [:]
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        guard data.range(of:Data("request_user_input_async".utf8)) != nil else {continue}
        for line in data.split(separator:10) {
            guard let d = try? JSONSerialization.jsonObject(with:line) as? Object else { continue }
            let p = obj(d["payload"])
            let before = session.question
            session.consume(d,usage:&usage)
            if session.skip { break }
            if p["name"] as? String == "request_user_input_async" {
                precondition(session.question != nil); prompts += 1
            }
            if before != nil && p["role"] as? String == "user" {
                precondition(session.question == nil); replies += 1
            }
        }
    }
    print("Replayed historical prompt calls",prompts,"and replies",replies)
}

@MainActor func verifyNewViews() throws {
    let now = Date(), boardModel = Model()
    boardModel.sync([.claude,.codex])
    var tracker = ContextTracker()
    var a = Session(id:"sample1",claude:false)
    a.title = "整理收藏列表"
    a.projectPath = "/demo/随手盒"
    a.last = now; a.start = now.addingTimeInterval(-450); a.begin(a.start)
    a.capacity = 1000; a.context = 850
    var b = Session(id:"sample2",claude:true)
    b.title = "修复耗电统计"; b.source = .claude; b.last = now; b.start = now
    b.projectPath = "/demo/BatteryLens"; b.question = now
    var c = Session(id:"sample3",claude:false)
    c.last = now; c.start = now; c.waiting = now
    c.title = "同步快捷键设置"; c.projectPath = "/demo/随手盒"
    let single = tracker.update([a],now:now)
    let banner = Banner()
    banner.openInbox = { boardModel.page = .inbox }
    banner.update(single,visible:false)
    guard let lowBanner = banner.window else { fatalError("No low-context alert") }
    precondition(lowBanner.isVisible)
    banner.update(tracker.update([a],now:now.addingTimeInterval(1)),visible:false)
    precondition(banner.window === lowBanner)
    a.context = 960
    let critical = tracker.update([a],now:now.addingTimeInterval(2))
    banner.update(critical,visible:false)
    precondition(banner.window !== lowBanner && banner.window?.isVisible == true)
    banner.hide()
    for (tick,used) in [940,950,849,850].enumerated() {
        a.context = used
        banner.update(tracker.update([a],now:now.addingTimeInterval(3+Double(tick))),visible:false)
        precondition(banner.window == nil)
    }
    a.context = 240
    banner.update(tracker.update([a],now:now.addingTimeInterval(8)),visible:false)
    a.context = 960
    banner.update(tracker.update([a],now:now.addingTimeInterval(9)),visible:false)
    precondition(banner.window?.isVisible == true)
    print("Threshold jitter, context recovery and rearming passed")
    let items = tracker.update([a,b,c])
    boardModel.items = items
    boardModel.board.update(items)
    banner.update(items,visible:false)
    guard let groupBanner = banner.window else { fatalError("No grouped banner") }
    precondition(groupBanner.isVisible && banner.shown.count == 3)
    banner.update(items.reversed(),visible:false)
    precondition(groupBanner === banner.window)
    banner.update(items,visible:true)
    banner.update(items,visible:false)
    precondition(banner.window == nil)
    let suite = "AIWatch.ui."+UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite) }
    let prefs = ProjectPreferences(defaults:defaults)
    RenameTarget(session:a,project:true).save("收纳",to:prefs)
    RenameTarget(session:a,project:false).save("收藏",to:prefs)
    prefs.togglePin(b)
    let groups = ProjectSection.sections(items,grouped:true,prefs:prefs)
    precondition(groups.count == 2 && groups[0].rows.first?.id == b.id && groups[1].rows.count == 2)
    precondition(prefs.name(c) == "收纳" && prefs.title(a) == "收藏")
    precondition(ProjectSection.sections(items,grouped:false,prefs:prefs).count == 1)
    precondition(ProjectPreferences(defaults:defaults).isPinned(b))
    for page in [PanelPage.inbox,.health,.home] {
        boardModel.page = page
        let prefix = page == .inbox ? "inbox" : page == .health ? "health" : "grouped"
        for dark in [true,false] {
            let content = Panel(m:boardModel,refresh:{}).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,dark ? .dark : .light)
            let view = NSHostingView(rootView:content)
            view.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            view.frame.size = view.fittingSize
            let window = NSWindow(contentRect:view.frame,styleMask:.borderless,backing:.buffered,defer:false)
            window.appearance = view.appearance
            window.contentView = view
            window.display()
            precondition(view.frame.width >= 320 && view.frame.width <= 324)
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Tests/"+prefix+(dark ? "-dark" : "")+".png"))
        }
    }
    print("Single and grouped banner lifecycle, UI rename/pin actions and light/dark panel sizes passed")
}

@MainActor func verifyQuietBanners() {
    let now = Date(), banner = Banner()
    banner.openInbox = {}
    defer { banner.hide() }
    var a = Session(id:"watch-a",claude:false)
    a.waiting = now
    var b = Session(id:"watch-b",claude:false)
    b.question = now
    var board = ReminderBoard()
    board.update([a,b])
    banner.update([a],visible:false,viewedID:a.id)
    precondition(banner.window == nil && banner.shown.isEmpty)
    banner.update([a,b],visible:false,viewedID:a.id)
    precondition(banner.current == b.id && banner.shown.count == 1 && board.pending.count == 2)
    let original = banner.window
    banner.update([a,b],visible:false,viewedID:a.id)
    precondition(original === banner.window)
    banner.update([a,b],visible:false,viewedID:nil)
    precondition(banner.window !== original && banner.current == a.id && banner.shown.count == 2)
    banner.update([a],visible:false,viewedID:a.id)
    precondition(banner.window == nil)
    banner.update([a],visible:false)
    precondition(banner.window == nil)
    a.waiting = nil
    banner.update([a],visible:false)
    precondition(banner.shown.isEmpty)
    a.begin(now)
    a.last = now
    a.contextWarning = Notice(kind:.lowContext,date:now)
    banner.update([a],visible:false,viewedID:a.id)
    banner.update([a],visible:false,viewedID:a.id)
    precondition(banner.window == nil)
    banner.update([a],visible:false,viewedID:nil)
    precondition(banner.current == a.id)
    banner.update([],visible:false)
    banner.update([b],visible:false,viewedID:b.id)
    banner.update([],visible:false)
    precondition(banner.window == nil && banner.shown.isEmpty)
    print("Quiet banners: viewed and other sessions, deferred approval and context, recovery, deduplication and inbox passed")
}

@MainActor func verifyMotion() {
    let button = NSButton(), motion = MenuMotion()
    var task = Session(id:"in-progress",claude:false)
    task.start = Date()
    task.begin(task.start)
    task.last = task.start
    let base = MenuStatus(items:[task]).icon
    func render(_ items:[Session],_ enabled:Bool = true,_ reduced:Bool = false,_ power:Bool = false) {
        motion.update(button,base:base,items:items,enabled:enabled,reduceMotion:reduced,lowPower:power)
    }
    render([])
    precondition(!motion.animating && button.image === base)
    render([task])
    guard let first = button.image else { fatalError("Missing motion frame") }
    precondition(motion.animating && first.isTemplate && first.size == NSSize(width:18,height:18))
    let pixels = first.tiffRepresentation
    RunLoop.main.run(until:Date().addingTimeInterval(0.35))
    precondition(motion.index > 0 && button.image?.size == first.size && button.image?.tiffRepresentation != pixels)
    let index = motion.index
    render([task])
    precondition(motion.index == index)
    render([task],false)
    precondition(!motion.animating && button.image === base)
    render([task],true,true)
    precondition(!motion.animating)
    render([task],true,false,true)
    precondition(!motion.animating)
    render([task])
    precondition(motion.animating)
    var alert = task
    alert.waiting = Date()
    let warning = MenuStatus(items:[alert]).icon
    motion.update(button,base:warning,items:[alert,task],enabled:true,reduceMotion:false,lowPower:false)
    precondition(!motion.animating && button.image === warning)
    task.end("已完成",at:Date())
    render([task])
    precondition(!motion.animating)
    print("Waveform: distinct pixels, constant size, timer reuse, alerts, idle, motion preference and low power passed")
}

@MainActor func verifyCompactPanel() throws {
    let model = Model(), now = Date()
    model.sync([.codex,.claude])
    let texts = [
        ("添加 AI 开发状态面板","AIWatch","运行测试",494),
        ("设置文档不同步","随手盒","整理回复",973),
        ("调研 Windows 操作差异","工具开发","分析中",75),
        ("设计电池使用情况工具","BatteryLens","查看文件",518)
    ]
    var sessions = texts.enumerated().map { index, data in
        var s = Session(id:"ui-\(index)",claude:false)
        s.title = data.0
        s.projectPath = "/demo/"+data.1
        s.start = now.addingTimeInterval(-Double(data.3))
        s.begin(s.start)
        s.last = now
        s.activity = data.2
        return s
    }
    let limit = Limit(minutes:10080,left:12,reset:now.addingTimeInterval(6.3*86400))
    sessions[0].limits = [limit]
    sessions[0].sample = now
    sessions[0].samples = [
        QuotaSample(time:now.addingTimeInterval(-780),limit:Limit(minutes:10080,left:16,reset:limit.reset)),
        QuotaSample(time:now,limit:limit)]
    sessions[0].context = 880
    sessions[0].capacity = 1000
    var old = Session(id:"old",claude:false)
    old.status = "已完成"
    old.start = now.addingTimeInterval(-3604)
    old.last = now
    sessions.append(old)
    var tracker = ContextTracker()
    model.items = tracker.update(sessions,now:now)
    model.board.update(model.items)
    precondition(model.board.pending.count == 1 && model.items[0].attentionTitle == "上下文约剩 12%")
    precondition(Forecast.estimate(limit,sessions:model.items).label == "约可用 39 分钟")
    precondition(model.items.map{$0.compactElapsed(at:now)} == ["8:14","16:13","1:15","8:38","1:00:04"])
    for dark in [false,true] {
        let view = NSHostingView(rootView:Panel(m:model,refresh:{}).background(Color(nsColor:.windowBackgroundColor))
            .environment(\.colorScheme,dark ? .dark : .light))
        view.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        view.frame.size = view.fittingSize
        let window = NSWindow(contentRect:view.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.appearance = view.appearance
        window.contentView = view
        window.display()
        let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:rep)
        let name = dark ? "Tests/compact-dark.png" : "Tests/compact-light.png"
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name))
        print("Compact UI",name,view.frame.size)
        precondition(view.frame.width == 322 && abs(view.frame.height-399) <= 3)
    }
}

func checkApprovalRouting() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let id = UUID().uuidString.lowercased()
    let file = dir.appendingPathComponent("codex-"+id)
    try Data().write(to:file)
    let start = try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate!
    var session = Session(id:id,claude:false)
    session.start = start.addingTimeInterval(-45)
    session.begin(session.start)
    session.last = start
    var usage:[String:Int] = [:]
    func apply(_ reviewer:String, _ policy:String = "on-request", viaThread:Bool = false, target:String? = nil) {
        let settings:Object = ["approval_policy":policy,"approvals_reviewer":reviewer,
                               "requested_approvals_reviewer":reviewer == "user" ? "auto_review" : "user"]
        let payload:Object = viaThread ? ["type":"thread_settings_applied","thread_id":target ?? id,"thread_settings":settings] : settings
        session.consume(["timestamp":iso.string(from:start),"type":viaThread ? "event_msg" : "turn_context","payload":payload],usage:&usage)
    }
    func pending(_ seconds:TimeInterval) -> Session {
        Approval.pending([session],directory:dir,now:start.addingTimeInterval(seconds))[0]
    }
    let delay = Approval.confirmationDelay
    precondition(pending(delay-0.01).waiting == nil && pending(delay).waiting == start)
    apply("auto_review")
    for duration in [delay,10,100,1800] {
        let item = pending(duration)
        precondition(item.waiting == nil && ReminderBoard.collect([item]).isEmpty)
        precondition(!MenuStatus(items:[item]).text.contains("待授权"))
    }
    session.question = start
    precondition(pending(15).notice?.kind == .reply)
    session.question = nil
    apply("user",viaThread:true,target:UUID().uuidString)
    precondition(pending(10).waiting == nil)
    apply("user",viaThread:true)
    precondition(pending(10).waiting == start)
    apply("guardian_subagent")
    precondition(pending(10).waiting == nil)
    apply("user","never")
    precondition(pending(10).waiting == nil)
    apply("user")
    let original = pending(10)
    precondition(Approval.revalidate([original],directory:dir)[0].waiting == start)
    try fm.setAttributes([.modificationDate:start.addingTimeInterval(9)],ofItemAtPath:file.path)
    precondition(Approval.revalidate([original],directory:dir)[0].waiting == nil)
    precondition(pending(10).waiting == nil && pending(15).waiting != nil)
    precondition(pending(Approval.lifetime+30).waiting == nil)
    session.begin(start.addingTimeInterval(10))
    precondition(pending(20).waiting == nil)
    print("Approval routing passed: automatic, manual, change of reviewer, independent reply, expiry, turn and replacement")
}

func checkApprovalFrequency() {
    let t = Date()
    let banner = Banner()
    banner.openInbox = {}
    defer { banner.hide() }
    var a = Session(id:"rate-a",claude:false)
    var b = Session(id:"rate-b",claude:true)
    b.source = .claude
    a.waiting = t.addingTimeInterval(-5)
    b.waiting = t.addingTimeInterval(10)
    func update(_ items:[Session],_ after:Double) {
        banner.update(items,visible:false,now:t.addingTimeInterval(after))
    }
    update([a],0)
    precondition(banner.current == a.id)
    let first = banner.window
    update([a],1)
    precondition(first === banner.window)
    banner.hide()
    update([],2)
    update([a],3)
    precondition(banner.window == nil)
    for i in [4,7,10] {
        a.waiting = t.addingTimeInterval(Double(i)-3)
        update([a],Double(i))
        precondition(banner.window == nil)
    }
    var board = ReminderBoard()
    board.update([a])
    precondition(board.pending.count == 1 && MenuStatus(items:[a]).text.contains("待授权"))
    update([a,b],14)
    precondition(banner.current == b.id && banner.shown[a.id] == nil)
    update([a],16)
    precondition(banner.window == nil)
    var reply = a
    reply.waiting = nil
    reply.question = t
    update([reply],17)
    precondition(banner.current == a.id && banner.shown[a.id]?.kind == .reply)
    update([a],Approval.bannerInterval-0.1)
    precondition(banner.window == nil)
    update([a],Approval.bannerInterval)
    precondition(banner.current == a.id)
    banner.hide()
    update([a],2*Approval.bannerInterval+1)
    precondition(banner.window == nil)
    let resolved = Banner()
    resolved.update([a],visible:false,now:t)
    resolved.hide()
    a.waiting = t.addingTimeInterval(5)
    resolved.update([a],visible:false,now:t.addingTimeInterval(10))
    precondition(resolved.window == nil)
    resolved.update([],visible:false,now:t.addingTimeInterval(Approval.bannerInterval+1))
    precondition(resolved.window == nil)
    print("Approval pop-ups passed: repeated signals, other sessions, inbox, reply, deferred reminder, resolution and no replay")
}
