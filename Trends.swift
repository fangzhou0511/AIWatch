import SwiftUI

struct Bucket:Identifiable {
    let id:Date
    let value:Int
    var label:String {
        let c = Calendar.current
        return "\(c.component(.month,from:id))/\(c.component(.day,from:id))"
    }
}
func buckets(_ items:[Session], weekly:Bool, now:Date = Date()) -> [Bucket] {
    var c = Calendar.current
    c.firstWeekday = 2
    let unit:Calendar.Component = weekly ? .weekOfYear : .day
    let anchor = c.dateInterval(of:unit,for:now)!.start
    var totals:[Date:Int] = [:]
    for item in items {
        for (day,n) in item.days {
            let key = c.dateInterval(of:unit,for:day)!.start
            totals[key,default:0] += n
        }
    }
    return (0..<(weekly ? 8 : 7)).reversed().map { offset in
        let date = c.date(byAdding:unit,value: -offset,to:anchor)!
        return Bucket(id:date,value:totals[date] ?? 0)
    }
}

struct Trends:View {
    @ObservedObject var m:Model
    @State var weekly = false
    @State var selected:Date?
    @State var source:Source = .all
    let back:()->Void
    var body:some View {
        let scope = source == .all ? m.source : source
        let items = m.items.filter{scope == .all ? $0.source != .copilot : $0.source == scope}
        let data = buckets(items,weekly:weekly)
        let peak = max(1,data.map(\.value).max() ?? 1)
        let focus = data.first{$0.id == selected} ?? data.last!
        let unit = scope == .copilot ? "次提问" : "Token"
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Button(action:back) { Image(systemName:"chevron.left").fontWeight(.semibold) }.buttonStyle(.plain).help("返回")
                Text("使用趋势").font(.system(size:15,weight:.semibold))
                Spacer()
                if m.tools.count > 1 && m.source == .all {
                    Picker("工具",selection:$source) {
                        ForEach(m.tabs,id:\.self){ Text($0 == .all ? "合计" : $0.rawValue).tag($0) }
                    }.labelsHidden().frame(width:102)
                } else { Text(scope.rawValue).foregroundStyle(.secondary) }
            }
            Picker("统计周期",selection:$weekly) {
                Text("每日").tag(false)
                Text("每周").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            HStack(alignment:.firstTextBaseline) {
                Text(countText(focus.value)).font(.system(size:25,weight:.semibold)).monospacedDigit().help(focus.value.formatted())
                Text(unit).foregroundStyle(.secondary)
                Spacer()
                Text(focus.id == data.last?.id ? (weekly ? "本周" : "今天") : focus.label+(weekly ? " 起的一周" : "")).foregroundStyle(.secondary)
            }
            HStack(alignment:.bottom,spacing:2) {
                ForEach(data) { b in
                    let chosen = b.id == focus.id
                    Button { selected = b.id } label:{
                        VStack(spacing:6) {
                            ZStack(alignment:.bottom) {
                                RoundedRectangle(cornerRadius:4).fill(Color.primary.opacity(0.035))
                                RoundedRectangle(cornerRadius:4).fill(Color.blue.opacity(chosen ? 1 : 0.42))
                                    .frame(height:b.value > 0 ? max(2,88*Double(b.value)/Double(peak)) : 0)
                            }.frame(width:18,height:88)
                            Text(b.label).font(.system(size:10)).foregroundStyle(chosen ? .primary : .secondary)
                        }.frame(maxWidth:.infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(b.label+" · "+b.value.formatted()+" "+unit)
                }
            }
            Divider()
            HStack {
                Text(weekly ? "近 8 周" : "近 7 天")
                Spacer()
                Text(countText(data.reduce(0){$0+$1.value})+" "+unit).fontWeight(.medium)
            }
            Text((weekly ? "周一开始 · " : "")+(scope == .copilot ? "按本地提问时间统计" : "含缓存用量") + " · 各工具最近 40 个会话"+(scope == .all ? "\n合计仅含 Codex 和 Claude Code" : "")).font(.caption).foregroundStyle(.secondary)
        }.padding(18).frame(width:322)
        .onChange(of:weekly){_,_ in selected = nil}
        .onChange(of:m.tools){_,_ in source = .all; if m.tools.isEmpty { back() }}
    }
}
