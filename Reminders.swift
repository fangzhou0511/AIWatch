import SwiftUI
import AppKit

extension Attention {
    var isContext:Bool { self == .criticalContext || self == .lowContext }
    var tint:Color {
        switch self {
        case .reply: return .blue
        case .failed,.criticalContext: return .red
        default: return .orange
        }
    }
}

extension Session {
    var contextLeft:Int? {
        guard capacity > 0, context > 0 else { return nil }
        return Int((100 * max(0,1 - Double(context)/Double(capacity))).rounded())
    }
    var attentionTitle:String {
        if let kind = notice?.kind, kind.isContext, let left = contextLeft { return "上下文约剩 \(left)%" }
        return notice?.kind.title ?? state
    }
}

// Keep the time of each threshold crossing stable while new usage samples arrive.
struct ContextTracker {
    struct Episode {
        var low:Date
        var critical:Date?
    }
    private var episodes:[String:Episode] = [:]
    mutating func update(_ input:[Session], enabled:Bool = true, now:Date = Date()) -> [Session] {
        let ids = Set(input.map(\.id))
        episodes = episodes.filter{ids.contains($0.key)}
        return input.map { original in
            var s = original
            s.contextWarning = nil
            guard enabled, s.context > 0, s.capacity > 0 else {
                episodes.removeValue(forKey:s.id)
                return s
            }
            let remaining = max(0,Double(s.capacity - s.context)) * 100 / Double(s.capacity)
            if remaining > 15 {
                // Slight changes in a token estimate should not restart banner alerts.
                if remaining >= 18 { episodes.removeValue(forKey:s.id) }
                return s
            }
            guard s.status == "进行中", now.timeIntervalSince(s.last) < 600 else { return s }
            var event = episodes[s.id] ?? Episode(low:now)
            if remaining <= 5 {
                if event.critical == nil { event.critical = now }
                s.contextWarning = Notice(kind:.criticalContext,date:event.critical ?? now)
            } else {
                s.contextWarning = Notice(kind:.lowContext,date:event.low)
            }
            episodes[s.id] = event
            return s
        }
    }
}

struct ReminderEntry:Identifiable,Codable {
    let session:Session
    let signal:Notice
    var id:String { session.id+"-"+String(signal.kind.rawValue)+"-"+String(signal.date.timeIntervalSince1970) }
    var label:String {
        if signal.kind.isContext, let remaining = session.contextLeft { return "上下文约剩 \(remaining)%" }
        return signal.kind.title
    }
    init(_ s:Session,_ signal:Notice) {
        var copy = s
        copy.days = [:]; copy.messageDays = [:]; copy.samples = []; copy.limits = []
        self.session = copy
        self.signal = signal
    }
}

// A row is a task, not a log event. Keep a short in-memory history, never a transcript.
struct ReminderBoard:Codable {
    private(set) var pending:[ReminderEntry] = []
    private(set) var recent:[ReminderEntry] = []
    static func collect(_ items:[Session],at now:Date = Date()) -> [ReminderEntry] {
        items.compactMap{ s in s.notice(at:now).map{ReminderEntry(s,$0)} }.sorted { a,b in
            if a.signal.kind != b.signal.kind { return a.signal.kind.rawValue < b.signal.kind.rawValue }
            if a.signal.date != b.signal.date { return a.signal.date < b.signal.date }
            return a.session.id < b.session.id
        }
    }
    mutating func update(_ items:[Session], now:Date = Date()) {
        let next = Self.collect(items,at:now)
        let ids = Set(next.map(\.id))
        let closed = pending.filter{!ids.contains($0.id)}
        let sources = Set(items.map(\.source))
        var seen = ids
        recent = Array((closed+recent).filter{sources.contains($0.session.source) &&
            now.timeIntervalSince($0.signal.date) <= 86400 && seen.insert($0.id).inserted}.prefix(20))
        pending = next
    }
    mutating func clearRecent() { recent.removeAll() }
}

struct InboxView:View {
    @ObservedObject var m:Model
    @ObservedObject var prefs:ProjectPreferences
    let back:()->Void
    @State var history = false
    var entries:[ReminderEntry] { history ? m.board.recent : m.board.pending }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:10) {
                Button(action:back) { Image(systemName:"chevron.left").fontWeight(.semibold) }.help("返回")
                Text("提醒中心").font(.system(size:15,weight:.semibold))
                Spacer()
                if history && !entries.isEmpty { Button("清空记录") { m.board.clearRecent(); m.send?(.clearRecent) }.font(.caption) }
            }.buttonStyle(.plain)
            Picker("提醒",selection:$history) {
                Text("待查看 \(m.board.pending.count)").tag(false)
                Text("最近").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if entries.isEmpty {
                VStack(spacing:9) {
                    Image(systemName:history ? "clock" : "checkmark.circle").font(.system(size:25,weight:.light))
                    Text(history ? "暂无历史提醒" : "暂无待查看提醒")
                }.frame(maxWidth:.infinity,minHeight:94).foregroundStyle(.secondary)
            } else {
                let rows = VStack(spacing:4) {
                    ForEach(entries) { row in
                        InboxRow(row:row,prefs:prefs,history:history)
                    }
                }
                Group {
                    if entries.count > 5 { ScrollView { rows }.frame(height:286) }
                    else { rows }
                }.padding(.horizontal,-6)
            }
            Divider()
            Text(history ? "仅保留本次运行中最近 24 小时的 20 条记录。" : "点击打开对应会话，状态变化后自动更新。")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(width:286).padding(18)
    }
}

struct InboxRow:View {
    let row:ReminderEntry
    @ObservedObject var prefs:ProjectPreferences
    let history:Bool
    @State var hover = false
    var body:some View {
        let s = row.session
        let kind = row.signal.kind
        Button { Jump.open(s) } label:{
            HStack(spacing:10) {
                Image(systemName:kind.symbol).font(.system(size:15)).foregroundStyle(history ? .secondary : kind.tint).frame(width:19)
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:6) {
                        Text(prefs.title(s)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:2)
                        Text(row.label).font(.system(size:11,weight:.medium)).foregroundStyle(history ? .secondary : kind.tint)
                    }
                    HStack(spacing:5) {
                        Text(s.source.rawValue)
                        Text("·")
                        Text(prefs.name(s)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(row.signal.date,style:.time)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(8).background(.primary.opacity(hover ? 0.06 : 0),in:RoundedRectangle(cornerRadius:8)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover{hover = $0}.help(prefs.title(s)+" · "+kind.subtitle)
    }
}
