import SwiftUI
import AppKit

private struct Quota:View {
    let limit:Limit
    let forecast:Forecast
    let sample:Date
    @AppStorage("absoluteReset") var absolute = false

    var estimate:String {
        if Date().timeIntervalSince(sample) > 3600 { return "记录于 " + stamp(sample) }
        return forecast.label.hasPrefix("约可用") ? "按当前速度" + forecast.label : forecast.label
    }
    var resetInfo:String {
        guard let date = limit.reset else { return "" }
        let duration = date.timeIntervalSinceNow
        let daily = duration > 86400 ? String(format:" · 日均可用 %.1f%%",limit.left*86400/duration) : ""
        return stamp(date) + " 重置 · " + limit.countdown + daily
    }
    var body:some View {
        VStack(spacing:9) {
            HStack(alignment:.firstTextBaseline,spacing:6) {
                Text("Codex").fontWeight(.semibold)
                Text(limit.minutes == 10080 ? "本周剩余" : limit.label+"剩余").foregroundStyle(.secondary)
                Spacer()
                Text(limit.percent).font(.system(size:21,weight:.semibold)).monospacedDigit()
            }
            if !limit.expired {
                GeometryReader { g in
                    Capsule().fill(.quaternary).overlay(alignment:.leading) {
                        Capsule().fill(limit.left <= 15 ? Color.orange : Color.accentColor)
                            .frame(width:g.size.width*min(1,max(0,limit.left/100)))
                    }
                }.frame(height:5).accessibilityHidden(true)
                HStack(spacing:5) {
                    Text(estimate).help(forecast.detail).lineLimit(1)
                    Spacer(minLength:2)
                    if let reset = limit.reset {
                        let days = Int(reset.timeIntervalSinceNow/86400)
                        Button { absolute.toggle() } label:{
                            Text(absolute ? stamp(reset)+" 重置" : days > 0 ? "\(days) 天后重置" : limit.countdown)
                        }.buttonStyle(.plain).help(resetInfo+"\n点击切换重置时间与倒计时").fixedSize()
                    }
                }.font(.system(size:11.5)).foregroundStyle(.secondary)
            }
        }
    }
}

extension Session {
    func compactElapsed(at now:Date = Date()) -> String {
        if source == .copilot { return "\(rounds) 次提问" }
        let elapsed = (active ? now : last).timeIntervalSince(timerStart)
        guard elapsed >= 0 else { return "—" }
        if elapsed >= 86400 { return "跨天记录" }
        let n = Int(elapsed)
        if n >= 3600 { return String(format:"%d:%02d:%02d",n/3600,n/60%60,n%60) }
        return String(format:"%d:%02d",n/60,n%60)
    }
}

struct SessionRow:View {
    let s:Session
    let multiple:Bool
    let showProject:Bool
    let expanded:Bool
    @ObservedObject var prefs:ProjectPreferences
    let rename:()->Void
    let action:()->Void
    @State var hover = false

    var subtitle:String {
        if !showProject { return s.source.rawValue }
        let project = prefs.name(s)
        return multiple && !s.projectPath.isEmpty ? s.source.rawValue + " · " + project : project
    }
    @ViewBuilder var indicator:some View {
        if let alert = s.notice {
            Image(systemName:alert.kind.isContext ? "exclamationmark.circle.fill" : alert.kind.symbol)
                .foregroundStyle(alert.kind.tint).font(.system(size:15)).accessibilityLabel(alert.kind.title)
        } else if s.active {
            Circle().fill(.green).frame(width:7,height:7).accessibilityLabel("进行中")
        } else {
            Image(systemName:s.status == "已中止" ? "stop.circle" : s.source == .copilot ? "clock" : s.state == "暂无更新" ? "pause.circle" : "checkmark.circle")
                .font(.system(size:13)).foregroundStyle(.secondary)
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:1) {
                Button { Jump.open(s) } label:{
                    HStack(spacing:11) {
                        indicator.frame(width:16)
                        VStack(alignment:.leading,spacing:3) {
                            HStack(spacing:4) {
                                if prefs.isPinned(s) { Image(systemName:"pin.fill").font(.caption).foregroundStyle(.secondary) }
                                Text(prefs.title(s)).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                            }
                            HStack(spacing:5) {
                                Text(subtitle).truncationMode(.middle)
                                Text("·")
                                Text(s.notice != nil ? s.attentionTitle : s.active ? s.displayActivity : s.state).layoutPriority(1)
                            }.font(.system(size:11.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:3)
                        Group {
                            if s.active && s.source != .copilot {
                                TimelineView(.periodic(from:Date(),by:1)) { tick in
                                    Text(s.compactElapsed(at:tick.date))
                                }
                            } else { Text(s.compactElapsed()) }
                        }.monospacedDigit().font(.system(size:12)).foregroundStyle(.secondary).fixedSize()
                    }.frame(height:47).contentShape(Rectangle())
                }.buttonStyle(.plain).help("打开 "+prefs.title(s)+" · "+s.displayActivity+" · "+stamp(s.last))
                Button(action:action) {
                    Image(systemName:expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size:9,weight:.semibold)).foregroundStyle(.tertiary)
                        .frame(width:16,height:47,alignment:.trailing).contentShape(Rectangle())
                }.buttonStyle(.plain).help(expanded ? "收起详情" : "展开详情")
                    .accessibilityLabel(expanded ? "收起详情" : "展开详情")
            }
            if expanded {
                VStack(alignment:.leading,spacing:7) {
                    HStack {
                        Text(s.model.isEmpty ? s.state : s.model).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if s.source != .copilot {
                            Text(s.total > 0 ? countText(s.total)+" Token" : "—").help("累计 \(s.total) Token")
                        }
                        Button(action:rename) { Image(systemName:"pencil").frame(width:16,height:16) }.buttonStyle(.plain).help("重命名会话")
                        Button { prefs.togglePin(s) } label:{
                            Image(systemName:prefs.isPinned(s) ? "pin.slash" : "pin").frame(width:16,height:16)
                        }.buttonStyle(.plain).help(prefs.isPinned(s) ? "取消置顶" : "置顶会话")
                    }
                    if s.capacity > 0 && s.context > 0 {
                        let left = max(0,1-Double(s.context)/Double(s.capacity))
                        HStack(spacing:10) {
                            Text("上下文约剩 \(Int((left*100).rounded()))%")
                            GeometryReader { g in
                                Capsule().fill(.quaternary).overlay(alignment:.leading) {
                                    Capsule().fill(left < 0.051 ? Color.red : left < 0.151 ? Color.orange : Color.secondary.opacity(0.65)).frame(width:g.size.width*left)
                                }
                            }.frame(height:4).help("已用 \(countText(s.context)) / \(countText(s.capacity))")
                        }
                    }
                    if s.claude { Text("最近 \(countText(s.context)) Token · 状态按消息推测") }
                    if !s.active { Text((s.source == .copilot ? "末次活动" : s.state)+" · "+s.last.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier:"zh_CN")))) }
                }.font(.system(size:12)).foregroundStyle(.secondary).padding(.leading,27).padding(.bottom,7)
            }
        }.padding(.horizontal,6).background(.primary.opacity(hover ? 0.055 : 0),in:RoundedRectangle(cornerRadius:7))
        .onHover { hover = $0 }
    }
}

struct Panel:View {
    @ObservedObject var m:Model
    @AppStorage("hoverTitles") var hoverTitles = false
    @AppStorage("compact") var compact = false
    @AppStorage("silent") var silent = false
    @AppStorage("showTimer") var showTimer = false
    @AppStorage("groupProjects") var grouped = true
    @AppStorage("disableContextAlerts") var disableContext = false
    @State var editing:RenameTarget?
    @ObservedObject var prefs:ProjectPreferences
    @State var history = false
    @State var folded = true
    @AppStorage("disableQuickPreview") var disableQuick = false
    @AppStorage("disableQuiet") var disableQuiet = false
    @AppStorage("disableMotion") var disableMotion = false
    let refresh:()->Void
    init(m:Model,refresh:@escaping ()->Void) {
        self.m = m
        self.prefs = m.projects
        self.refresh = refresh
    }
    var summaryCount:Int {
        let values = m.visible.map { m.source == .claude ? $0.total : $0.rounds }
        return values.reduce(0,+)
    }
    var alerts:[Session] {
        m.visible.filter{$0.notice != nil}.sorted{($0.notice?.kind.rawValue ?? 9) < ($1.notice?.kind.rawValue ?? 9)}
    }
    var body:some View {
        if let target = editing {
            RenameView(target:target,prefs:prefs,close:{editing = nil})
        } else if m.page == .trends { Trends(m:m,back:{m.page = .home}) }
        else if m.page == .health { HealthView(back:{m.page = .home}) }
        else if m.page == .inbox { InboxView(m:m,prefs:prefs,back:{m.page = .home}) }
        else { home }
    }
    @ViewBuilder var summary:some View {
        if m.tools.isEmpty {
            Text("等待开发工具启动").foregroundStyle(.secondary)
        } else if m.source == .claude || m.source == .copilot {
            let claude = m.source == .claude
            VStack(alignment:.leading,spacing:8) {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(claude ? "Claude Code" : "GitHub Copilot").fontWeight(.semibold)
                    Text(claude ? "Token" : "次提问").foregroundStyle(.secondary)
                    Spacer()
                    Text(countText(summaryCount)).font(.system(size:21,weight:.semibold)).monospacedDigit()
                }
                HStack {
                    Text(claude ? "含缓存用量 · 账户额度未知" : "仅本地历史 · 无账户额度")
                    Spacer()
                    Text("\(m.visible.count) 个会话")
                }.font(.system(size:11.5)).foregroundStyle(.secondary)
            }
        } else if let a = m.account {
            VStack(spacing:12) {
                ForEach(a.limits.indices,id:\.self) { index in
                    let limit = a.limits[index]
                    Quota(limit:limit,forecast:m.forecasts[limit.minutes] ?? Forecast.estimate(limit,sessions:m.visible),sample:a.sample)
                }
            }
        } else if m.tools.contains(.codex) {
            Text("等待 Codex 额度记录").font(.system(size:12)).foregroundStyle(.secondary)
        }
    }
    var settings:some View {
        Menu {
            Button("刷新",action:refresh)
            if let a = m.account { Text("额度记录于 "+stamp(a.sample)) }
            Divider()
            Toggle("按项目分组",isOn:$grouped)
            Menu("菜单栏") {
                Toggle("仅显示图标",isOn:$compact)
                Toggle("显示本轮时长",isOn:$showTimer).disabled(compact)
                Toggle("工作时显示动态波形",isOn:Binding(get:{!disableMotion},set:{disableMotion = !$0}))
                Toggle("悬停快速预览",isOn:Binding(get:{!disableQuick},set:{disableQuick = !$0}))
                Toggle("悬停显示会话标题",isOn:$hoverTitles)
            }
            Menu("提醒") {
                Toggle("正在查看的会话免打扰",isOn:Binding(get:{!disableQuiet},set:{disableQuiet = !$0}))
                Toggle("上下文提醒（15% 和 5%）",isOn:Binding(get:{!disableContext},set:{disableContext = !$0}))
                Toggle("完成时显示对勾（45 秒）",isOn:Binding(get:{!silent},set:{silent = !$0}))
                Divider()
                Button("授权提醒检查…"){m.page = .health}
            }
            LoginItemControls()
            Divider()
            Button("退出 AI Watch"){ m.send?(.quit) }
        } label:{ Image(systemName:"ellipsis.circle").font(.system(size:15)) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("AI Watch 设置")
    }
    var header:some View {
        HStack(spacing:15) {
            Text("AI Watch").font(.system(size:15,weight:.semibold))
            Spacer()
            Button { m.page = .inbox } label:{
                if let alert = m.board.pending.first {
                    Image(systemName:"bell.badge.fill").symbolRenderingMode(.palette).foregroundStyle(alert.signal.kind.tint,.primary)
                } else { Image(systemName:"bell") }
            }.buttonStyle(.plain).help("提醒中心 · \(m.board.pending.count) 项待查看")
                .accessibilityLabel("提醒中心，\(m.board.pending.count) 项待查看")
            if !m.tools.isEmpty {
                Button { m.page = .trends } label:{ Image(systemName:"chart.bar") }.buttonStyle(.plain).help("使用趋势").accessibilityLabel("使用趋势")
            }
            settings
        }.font(.system(size:15)).padding(.bottom,17)
    }
    var filter:some View {
        Menu {
            Picker("工具",selection:$m.source) {
                ForEach(m.tabs,id:\.self){ Text($0 == .all ? "全部工具" : $0.rawValue).tag($0) }
            }.pickerStyle(.inline).labelsHidden()
        } label:{
            HStack(spacing:5) {
                Text(m.source == .all ? "全部工具" : m.source.rawValue).font(.system(size:12))
                Image(systemName:"chevron.up.chevron.down").font(.system(size:10,weight:.medium))
            }.foregroundStyle(.secondary)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("筛选工具")
    }
    @ViewBuilder var home:some View {
        let running = m.visible.filter{$0.active && $0.notice == nil}
        let active = alerts + running
        let pinned = m.visible.filter{ !$0.active && $0.notice == nil && prefs.isPinned($0) }
        let past = m.visible.filter{ !$0.active && $0.notice == nil && !prefs.isPinned($0) }
        let limit = active.isEmpty ? 2 : 0
        let list = active + pinned + (history ? past : Array(past.prefix(limit)))
        let focused = list.first{$0.id == m.selected} ?? list.first
        VStack(alignment:.leading,spacing:0) {
            header
            if m.healthWarning {
                Button { m.page = .health } label:{
                    Label("授权提醒配置需要检查",systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }.buttonStyle(.plain).padding(.bottom,10)
            }
            summary.padding(.bottom,m.tools.isEmpty ? 0 : 15)
            if !m.tools.isEmpty {
                Divider()
                HStack(spacing:5) {
                    Text(active.isEmpty ? "最近会话" : "进行中").fontWeight(.semibold)
                    if !active.isEmpty { Text("\(active.count)").foregroundStyle(.secondary) }
                    Spacer()
                    if m.tools.count > 1 { filter }
                    else if let tool = m.tools.first { Text(tool.rawValue).font(.system(size:12)).foregroundStyle(.secondary) }
                }.padding(.top,12).padding(.bottom,4)
                if list.isEmpty { Text("暂无会话").foregroundStyle(.secondary).padding(.vertical,9) }
                else {
                    ProjectList(prefs:prefs,list:list,focused:folded ? nil : focused?.id,grouped:grouped,expand:{ s in
                        if focused?.id == s.id { folded.toggle() }
                        else { m.selected = s.id; folded = false }
                    },rename:{editing = $0})
                }
                if past.count > limit || history || !m.selected.isEmpty {
                    Divider().padding(.top,7)
                    HStack(spacing:10) {
                        if past.count > limit || history {
                            Button {
                                history.toggle()
                                if !history { m.selected = ""; folded = true }
                            } label:{
                                HStack(spacing:6) {
                                    Image(systemName:"clock.arrow.circlepath")
                                    Text(history ? "收起历史" : "历史会话")
                                    Spacer()
                                    Image(systemName:history ? "chevron.up" : "chevron.right").font(.system(size:9,weight:.semibold))
                                }.contentShape(Rectangle())
                            }
                        }
                        if !m.selected.isEmpty {
                            Button("自动跟随"){m.selected = ""; folded = false}
                        }
                    }.buttonStyle(.plain).font(.system(size:12)).foregroundStyle(.secondary).padding(.top,12)
                }
            }
        }.font(.system(size:13)).padding(.horizontal,17).padding(.vertical,15).frame(width:322)
        .onChange(of:m.source){_,_ in history = false; folded = true; m.selected = ""; refresh()}
        .onChange(of:compact){_,_ in refresh()}
        .onChange(of:hoverTitles){_,_ in refresh()}
        .onChange(of:showTimer){_,_ in refresh()}
        .onChange(of:m.tools){_,_ in history = false; folded = true}
        .onChange(of:disableContext){_,_ in refresh()}
        .onChange(of:disableQuick){_,_ in refresh()}
        .onChange(of:disableQuiet){_,_ in refresh()}
        .onChange(of:disableMotion){_,_ in refresh()}
    }
}
