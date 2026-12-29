import SwiftUI
import AppKit

func countText(_ n:Int) -> String { n > 999999 ? String(format:"%.2fM",Double(n)/1e6) : n > 999 ? String(format:"%.1fK",Double(n)/1000) : "\(n)" }
func stamp(_ d:Date) -> String { d.formatted(.dateTime.month(.twoDigits).day().hour().minute().locale(Locale(identifier:"zh_CN"))) }
struct RunningTools {
    var enabled:Set<Source> = []
    var vscodeStart:Date?
    init() {
        for app in NSWorkspace.shared.runningApplications {
            switch app.bundleIdentifier {
            case "com.openai.codex": enabled.insert(.codex)
            case "com.anthropic.claudefordesktop": enabled.insert(.claude)
            case "com.microsoft.VSCode": enabled.insert(.copilot); vscodeStart = app.launchDate ?? Date()
            default: break
            }
        }
        var ids = [pid_t](repeating:0,count:max(64,Int(proc_listallpids(nil,0))+128))
        let size = Int32(ids.count * MemoryLayout<pid_t>.stride)
        let count = Int(proc_listallpids(&ids,size))
        var buf = [CChar](repeating:0,count:128)
        for pid in ids.prefix(max(0,count)) where pid > 0 && proc_name(pid,&buf,128) > 0 {
            switch String(cString:buf) {
            case "codex": enabled.insert(.codex)
            case "claude": enabled.insert(.claude)
            default: break
            }
        }
    }
    func available(_ sessions:[Session]) -> Set<Source> {
        var result = enabled
        if let start = vscodeStart, !sessions.contains(where:{$0.source == .copilot && $0.last >= start}) {
            result.remove(.copilot)
        }
        return result
    }
}
final class Model:ObservableObject {
    var send:((WatchAction)->Void)?
    var navigationChanged:(()->Void)?
    var forecasts = [Int:Forecast]()
    @Published var tools:Set<Source> = []
    var tabs:[Source] { Source.allCases.filter{$0 == .all || tools.contains($0)} }
    func sync(_ next:Set<Source>) {
        if next == tools { return }
        tools = next
        if next.count <= 1 || !tabs.contains(source) {
            source = next.count == 1 ? next.first! : .all
            selected = ""
        } else if source != .all && selected.isEmpty { source = .all }
    }
    let projects = ProjectPreferences()
    @Published var page:PanelPage = .home { didSet { if oldValue != page { navigationChanged?() } } }
    @Published var board = ReminderBoard()
    @Published var healthWarning = false
    @Published var items:[Session] = []
    @Published var selected = "" { didSet { if oldValue != selected { navigationChanged?() } } }
    @Published var source:Source = .all { didSet { if oldValue != source { navigationChanged?() } } }
    var visible:[Session] { source == .all ? items : items.filter{$0.source == source} }
    var account:Session? { visible.filter{!$0.limits.isEmpty}.max{$0.sample < $1.sample} }
    var current:Session? { visible.first{$0.id == selected} ?? visible.first }
}
extension Limit {
    var countdown:String {
        guard let r = reset, !expired else { return "等待更新" }
        let n = max(1,Int(ceil(r.timeIntervalSinceNow/60)))
        if n >= 1440 { return "\(n/1440) 天 \(n/60%24) 小时后重置" }
        if n >= 60 { return "\(n/60) 小时 \(n%60) 分后重置" }
        return "\(n) 分钟后重置"
    }
}

func meterIcon(_ left:Double?) -> NSImage? {
    guard let left else { return NSImage(systemSymbolName:"gauge.with.dots.needle.67percent",accessibilityDescription:"AI Watch") }
    let icon = NSImage(size:NSSize(width:18,height:18),flipped:false) { _ in
        let track = NSBezierPath(ovalIn:NSRect(x:2,y:2,width:14,height:14))
        track.lineWidth = 2.6
        NSColor.black.withAlphaComponent(0.25).setStroke()
        track.stroke()
        if left > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter:NSPoint(x:9,y:9),radius:7,startAngle:90,endAngle:90-3.6*left,clockwise:true)
            arc.lineCapStyle = .round
            arc.lineWidth = 2.6
            NSColor.black.setStroke()
            arc.stroke()
        }
        return true
    }
    icon.isTemplate = true
    icon.accessibilityDescription = "AI Watch，剩余 "+String(format:"%.0f%%",left)
    return icon
}
final class App:NSObject,NSApplicationDelegate {
    let m = Model(), store = Store()
    @MainActor private lazy var panels = WatchPanels(model:m,refresh:{ [weak self] in self?.refresh() })
    var item:NSStatusItem!
    var busy = false
    var notices = Completions()
    let banner = Banner()
    let quiet = QuietDetector()
    @MainActor private lazy var quickPreview = QuickPreview()
    @MainActor private lazy var motion = MenuMotion()
    var contextTracker = ContextTracker()
    var healthCheckDue = Date.distantPast
    let approvalWatcher = ApprovalWatcher()
    var refreshQueued = false
    func applicationDidFinishLaunching(_ notification:Notification) {
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        let b = item.button!
        b.image = NSImage(systemSymbolName:"gauge.with.dots.needle.67percent",accessibilityDescription:"AI Watch")
        b.imagePosition = .imageLeading
        b.target = self
        b.action = #selector(toggle)
        // A transient popover is owned by another process. Toggle on mouseDown
        // so its automatic dismissal cannot turn this click into a second open.
        b.sendAction(on:.leftMouseDown)
        panels.attach(b)
        b.font = MenuStatus.font
        quickPreview.attach(to:b,model:m) { [weak self] in
            guard let self else { return false }
            return !self.panels.visible && self.banner.window == nil && !UserDefaults.standard.bool(forKey:"disableQuickPreview")
        }
        quickPreview.onEnter = { [weak self] in self?.panels.enter() }
        quickPreview.onLeave = { [weak self] in self?.panels.leave() }
        quickPreview.forward = { [weak self] data,rect in self?.panels.preview(data,rect) }
        banner.openInbox = { [weak self] in
            guard let self else { return }
            self.m.page = .inbox
            if !self.panels.visible { self.toggle() }
        }
        approvalWatcher.start { [weak self] in self?.refresh() }
        refresh()
        Timer.scheduledTimer(withTimeInterval:4,repeats:true){_ in self.refresh()}
    }
    @MainActor @objc func toggle() {
        quickPreview.hide()
        guard panels.toggle() else { return }
        notices.clear()
        banner.hide()
        refresh()
    }
    func refresh() {
        guard !busy else { refreshQueued = true; return }
        busy = true
        DispatchQueue.global(qos:.utility).async {
            let tools = RunningTools()
            let sessions = self.store.scan(tools.enabled)
            let available = tools.available(sessions)
            let raw = Approval.pending(sessions.filter{available.contains($0.source)})
            let scanned = self.contextTracker.update(raw,enabled:!UserDefaults.standard.bool(forKey:"disableContextAlerts"))
            let viewedID = UserDefaults.standard.bool(forKey:"disableQuiet") ? nil : self.quiet.viewedSession(in:scanned)
            let check:Bool? = self.healthCheckDue <= Date() ? healthNeedsAttention() : nil
            if check != nil { self.healthCheckDue = Date().addingTimeInterval(60) }
            DispatchQueue.main.async {
                self.busy = false
                defer { if self.refreshQueued { self.refreshQueued = false; self.refresh() } }
                if let check { self.m.healthWarning = check }
                self.m.sync(available)
                let items = Approval.revalidate(scanned)
                self.m.board.update(items)
                let foreground = self.quiet.stillFront(viewedID,in:items)
                self.banner.update(items,visible:self.panels.visible,viewedID:foreground)
                let quickOff = UserDefaults.standard.bool(forKey:"disableQuickPreview")
                if self.banner.window != nil || quickOff {
                    self.quickPreview.hide()
                    self.panels.hidePreview()
                }
                var finished:[Session] = []
                if !self.panels.visible && !UserDefaults.standard.bool(forKey:"silent") {
                    finished = self.notices.update(previous:self.m.items,items:items)
                } else { self.notices.clear() }
                if self.panels.visible {
                    let rank = self.m.items.map(\.id)
                    self.m.items = items.sorted { (rank.firstIndex(of:$0.id) ?? rank.count) < (rank.firstIndex(of:$1.id) ?? rank.count) }
                } else { self.m.items = items }
                if !items.contains(where:{$0.id == self.m.selected}) && !self.m.selected.isEmpty { self.m.selected = "" }
                self.panels.update()
                let status = MenuStatus(items:items,finished:finished,timer:UserDefaults.standard.bool(forKey:"showTimer"),titles:UserDefaults.standard.bool(forKey:"hoverTitles"),prefs:self.m.projects)
                let button = self.item.button
                if let button { self.motion.update(button,base:status.icon,items:items) }
                let minimal = UserDefaults.standard.bool(forKey:"compact") || status.text.isEmpty
                button?.imagePosition = minimal ? .imageOnly : .imageLeading
                button?.title = minimal ? "" : " "+status.text
                let tip = quickOff ? status.hint : nil
                if button?.toolTip != tip { button?.toolTip = tip }
                button?.setAccessibilityLabel(status.hint)
            }
        }
    }
}
let app = NSApplication.shared
if CommandLine.arguments.dropFirst().first == "--panel" {
    let ui = MainActor.assumeIsolated { WatchUI() }
    app.delegate = ui
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(ui) { app.run() }
    exit(0)
}
if CommandLine.arguments.contains("--check") {
    checkLoginItem()
    checkQuiet()
    try checkReader()
    try checkProjects()
    try checkHealth()
    checkReminders()
    checkInsights()
    for left in [0.0, 53, 100] { precondition(meterIcon(left)?.tiffRepresentation != nil) }
    let model = Model(), store = Store()
    var tracker = ContextTracker()
    model.items = tracker.update(store.scan())
    let fixture = """
    {"kind":0,"v":{"creationDate":1700000000000,"requests":[]}}
    {"kind":2,"k":["requests"],"v":[{"modelId":"copilot/test","timestamp":1700000010000}]}
    {"kind":1,"k":["requests",0,"isCanceled"],"v":true}
    """
    let sample = copilotSession(Data(fixture.utf8),log:true,id:"test")
    precondition(sample?.rounds == 1 && sample?.state == "已中止")
    let snapshot = model.items
    try checkFeatures(snapshot)
    let tools = RunningTools()
    let now = tools.available(snapshot)
    try MainActor.assumeIsolated { try checkMenu(snapshot.filter{now.contains($0.source)}) }
    print("Running",now.map(\.rawValue))
    model.sync([.codex,.claude])
    model.source = .claude
    model.sync([.codex])
    precondition(model.source == .codex && !model.tabs.contains(.claude))
    model.sync([.codex,.claude])
    precondition(model.tabs.contains(.claude))
    model.sync([])
    precondition(model.tabs == [.all])
    precondition(Set(snapshot.map(\.id)).count == snapshot.count)
    for src in Source.allCases {
    let sources:Set<Source> = src == .all ? now : [.codex,.claude,.copilot]
    model.sync(sources)
    model.items = snapshot.filter{sources.contains($0.source)}
    model.board.update(model.items)
    if src != .all { model.source = src }
    if src == .claude || src == .copilot { precondition(model.account == nil) }
    print(model.source.rawValue, model.visible.count,model.visible.reduce(0){$0+$1.total})

    print(model.items.count,model.account?.limits.map{$0.percent} ?? [],model.current?.state ?? "",model.current?.elapsed ?? "")
    for dark in [false,true] {
    for trend in (src == .all ? [0,1,2] : [0]) {
    let content = trend == 0 ? AnyView(Panel(m:model,refresh:{})) : AnyView(Trends(m:model,weekly:trend == 2,back:{}))
    let view = NSHostingView(rootView:content.background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,dark ? .dark : .light))
    view.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
    view.frame.size = view.fittingSize
    let window = NSWindow(contentRect:view.frame,styleMask:.borderless,backing:.buffered,defer:false)
    window.appearance = view.appearance
    window.contentView = view
    window.display()
    let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
    view.cacheDisplay(in:view.bounds,to:rep)
    let name = trend == 0 ? (src == .all ? "preview" : src.rawValue) : (trend == 1 ? "daily" : "weekly")
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name+(dark ? "-dark.png" : ".png")))
    }
    }
    }
    exit(0)
}
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
