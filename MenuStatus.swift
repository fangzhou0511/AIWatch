import SwiftUI
import AppKit

struct Completions {
    private var until:[String:Date] = [:]
    mutating func clear() { until.removeAll() }
    mutating func update(previous:[Session], items:[Session], now:Date = Date()) -> [Session] {
        let running = Set(previous.filter(\.active).map(\.id))
        let done = items.filter { ["已完成","已回复"].contains($0.state) }
        let ids = Set(done.map(\.id))
        until = until.filter { ids.contains($0.key) && $0.value > now }
        for item in done where running.contains(item.id) {
            until[item.id] = now.addingTimeInterval(45)
        }
        return done.filter { until[$0.id] != nil }
    }
}

struct MenuStatus {
    let text:String
    let hint:String
    let icon:NSImage?
    static let font = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.medium)

    init(items:[Session], finished:[Session] = [], timer:Bool = false, titles:Bool = false, prefs:ProjectPreferences? = nil) {
        let running = items.filter(\.active)
        let account = items.filter{$0.source == .codex && !$0.limits.isEmpty}.max{$0.sample < $1.sample}
        let limits = account?.limits.filter{!$0.expired} ?? []
        let lowest = limits.min{$0.left < $1.left}
        let order = Source.allCases.filter{$0 != .all}
        let active = order.filter{src in running.contains{$0.source == src}}
        let completed = order.filter{src in finished.contains{$0.source == src}}
        let shown = active.isEmpty ? completed : active
        var labels = shown.map { src -> String in
            let sessions = running.filter{$0.source == src}
            var label = src.rawValue
            if sessions.count > 1 { label += " ×\(sessions.count)" }
            if src == .codex { label += " "+(lowest?.percent ?? "—") }
            if timer, let start = sessions.map(\.timerStart).min() {
                label += " \(max(0,Int(Date().timeIntervalSince(start)/60)))m"
            }
            return label
        }
        if shown.isEmpty, let l = lowest { labels = [l.percent] }
        if !active.isEmpty && !completed.isEmpty { labels.append("✓") }
        if shown.contains(.codex) || shown.isEmpty, let lowest, lowest.left <= 15 {
            if let i = labels.firstIndex(where:{$0.contains("%")}) { labels[i] += "!" }
        }
        let alerts = items.compactMap{$0.notice?.kind}
        let priority = alerts.min{$0.rawValue < $1.rawValue}
        if let priority {
            let affected = order.filter{src in items.contains{$0.source == src && $0.notice?.kind == priority}}
            let provider = affected.map(\.rawValue).joined(separator:" · ")
            let quota = affected.contains(.codex) ? lowest.map{" "+$0.percent} ?? "" : ""
            if alerts.count > 1 {
                let name = Set(alerts).count == 1 ? priority.title : "待查看"
                let prefix = affected.count == 1 && Set(alerts).count == 1 ? provider+" " : ""
                text = prefix+"\(alerts.count) "+name+(prefix.isEmpty || priority.isContext ? "" : quota)
            } else if priority.isContext {
                // Never label the remaining account allowance as a context percentage.
                text = provider+" "+priority.title
            } else { text = provider+" "+priority.title+quota }
            icon = NSImage(systemSymbolName:priority.symbol,accessibilityDescription:priority.title)
        } else {
        text = labels.joined(separator:" · ")
        if !active.isEmpty {
            icon = NSImage(systemSymbolName:"waveform",accessibilityDescription:"正在工作")
        } else if !completed.isEmpty {
            icon = NSImage(systemSymbolName:"checkmark.circle.fill",accessibilityDescription:"已完成")
        } else {
            icon = meterIcon(lowest?.left)
        }
        }
        var lines = active.map { src in
            let count = running.filter{$0.source == src}.count
            return src.rawValue+" · \(count) 个任务进行中"+(src == .claude ? "（状态推测，额度未知）" : "")
        }
        for kind in Attention.allCases.reversed() {
            let count = alerts.filter{$0 == kind}.count
            if count > 0 { lines.insert("\(kind.title) · \(count) 个任务",at:0) }
        }
        if let lowest {
            let forecast = Forecast.estimate(lowest,sessions:items)
            lines.append("Codex · "+forecast.label)
        }
        if !titles {
            for src in active {
                let phases = Set(running.filter{$0.source == src && $0.notice == nil}.map(\.displayActivity))
                if !phases.isEmpty { lines.append(src.rawValue+" · "+phases.sorted().joined(separator:"、")) }
            }
        }
        if active.isEmpty { lines.append("AI Watch · 暂无运行中的任务") }
        if !completed.isEmpty { lines.append(completed.map(\.rawValue).joined(separator:"、")+" 有任务完成") }
        if titles {
            for s in (running + finished).prefix(5) {
                let displayName = prefs?.title(s) ?? s.title
                let name = displayName.isEmpty ? s.source.rawValue : String(displayName.prefix(40)).replacingOccurrences(of:"\n",with:" ")
                lines.append((s.active ? "• " : "✓ ")+name+" · "+s.displayActivity+" · "+s.elapsed)
            }
        }
        if let account {
            for l in limits { lines.append("Codex "+l.label+"剩余 "+l.percent+" · "+l.countdown) }
            lines.append("额度记录于 "+stamp(account.sample))
        }
        if shown.contains(.codex) && lowest == nil { lines.append("Codex 额度待更新") }
        hint = lines.joined(separator:"\n")
    }
}

// Exercise the same menu label and icon combinations without changing running apps.
@MainActor func checkMenu(_ snapshot:[Session]) throws {
    var codex = Session(id:"c",claude:false)
    codex.last = Date()
    codex.start = Date()
    codex.status = "进行中"
    codex.limits = [Limit(minutes:10080,left:53,reset:Date().addingTimeInterval(80000))]
    codex.sample = Date()
    var claude = Session(id:"a",claude:true)
    claude.source = .claude
    claude.status = "进行中"
    claude.last = Date()
    claude.start = Date()
    var idle = codex
    idle.status = "已完成"
    let examples = [
        MenuStatus(items:[codex]),MenuStatus(items:[idle,claude]),
        MenuStatus(items:[codex,claude]),MenuStatus(items:[idle],finished:[idle]),
        MenuStatus(items:[idle])]
    precondition(examples.map(\.text) == ["Codex 53%","Claude","Codex 53% · Claude","Codex 53%","53%"])
    precondition(MenuStatus(items:[codex,codex]).text == "Codex ×2 53%")
    var notices = Completions()
    let now = Date()
    let done = notices.update(previous:[codex],items:[idle],now:now)
    precondition(done.count == 1)
    let expired = notices.update(previous:[idle],items:[idle],now:now.addingTimeInterval(46))
    precondition(expired.isEmpty)
    _ = notices.update(previous:[codex],items:[idle])
    let resumed = notices.update(previous:[idle],items:[codex])
    precondition(resumed.isEmpty)
    codex.title = "Test title"
    precondition(!MenuStatus(items:[codex]).hint.contains(codex.title))
    precondition(MenuStatus(items:[codex],titles:true).hint.contains(codex.title))
    codex.limits = [Limit(minutes:300,left:15,reset:nil)]
    precondition(MenuStatus(items:[codex]).text == "Codex 15%!")
    codex.limits = [Limit(minutes:300,left:20,reset:.distantPast)]
    precondition(MenuStatus(items:[codex]).text == "Codex —")
    print("Live menu:",MenuStatus(items:snapshot).text)
    let panel = VStack(alignment:.leading,spacing:0) {
        ForEach(examples.indices,id:\.self) { i in
            HStack(spacing:5) {
                Image(nsImage:examples[i].icon!).renderingMode(.template).frame(width:18,height:18)
                Text(examples[i].text).font(Font(MenuStatus.font))
            }.frame(height:29)
        }
    }.padding(12).foregroundStyle(.black).background(Color(white:0.95))
    let renderer = ImageRenderer(content:panel)
    renderer.scale = 2
    if let img = renderer.cgImage {
        try NSBitmapImageRep(cgImage:img).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"menu.png"))
    }
}
