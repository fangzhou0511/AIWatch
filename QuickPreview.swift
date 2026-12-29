import SwiftUI
import AppKit

// Retain only display strings. The default snapshot never contains session or project names.
struct HoverSnapshot: Equatable, Codable {
    struct Row: Equatable, Codable {
        let source:String
        let phase:String
        let elapsed:String
        let detail:String?
        let attention:Attention?
    }
    let rows:[Row]
    let overflow:Int
    let period:String?
    let percent:String?
    let remaining:Double?

    init(items:[Session], prefs:ProjectPreferences, titles:Bool) {
        let account = items.filter{$0.source == .codex && !$0.limits.isEmpty}.max{$0.sample < $1.sample}
        let limit = account?.limits.filter{!$0.expired}.min{$0.left < $1.left}
        remaining = limit?.left
        period = limit.map { ($0.minutes == 10080 ? "本周" : $0.label)+"剩余" }
        percent = limit?.percent
        let visible = items.filter{$0.active || $0.notice != nil}.sorted { a,b in
            let left = a.notice?.kind.rawValue ?? 99, right = b.notice?.kind.rawValue ?? 99
            if left != right { return left < right }
            return prefs.isPinned(a) && !prefs.isPinned(b)
        }
        overflow = max(0,visible.count - 3)
        rows = visible.prefix(3).map { s in
            Row(source:s.source.rawValue,phase:s.notice == nil ? s.displayActivity : s.attentionTitle,
                elapsed:s.compactElapsed(), detail:titles ? prefs.name(s)+" · "+prefs.title(s) : nil,attention:s.notice?.kind)
        }
    }
}

private struct HoverCard:View {
    let snapshot:HoverSnapshot
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let period = snapshot.period, let percent = snapshot.percent {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text("Codex").fontWeight(.semibold)
                    Text(period).foregroundStyle(.secondary)
                    Spacer()
                    Text(percent).font(.system(size:15,weight:.semibold)).monospacedDigit()
                }
                GeometryReader { proxy in
                    let fraction = min(1,max(0,(snapshot.remaining ?? 0)/100))
                    Capsule().fill(.quaternary).overlay(alignment:.leading) {
                        Capsule().fill(fraction <= 0.15 ? Color.orange : .blue)
                            .frame(width:proxy.size.width*fraction)
                    }
                }.frame(height:4)
            }
            if snapshot.rows.isEmpty { Text("暂无进行中的任务").foregroundStyle(.secondary) }
            ForEach(snapshot.rows.indices,id:\.self) { index in
                let row = snapshot.rows[index]
                HStack(spacing:7) {
                    Group {
                        if let alert = row.attention { Image(systemName:alert.symbol).foregroundStyle(alert.tint) }
                        else { Circle().fill(.green).frame(width:6,height:6) }
                    }.frame(width:14)
                    VStack(alignment:.leading,spacing:3) {
                        HStack(spacing:6) {
                            Text(row.source).fontWeight(.medium)
                            Text(row.phase).foregroundStyle(.secondary)
                            Spacer(minLength:2)
                            Text(row.elapsed).font(.system(size:11)).monospacedDigit().foregroundStyle(.secondary)
                        }.lineLimit(1).minimumScaleFactor(0.9)
                        if let detail = row.detail {
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
            }
            if snapshot.overflow > 0 {
                Text("另有 \(snapshot.overflow) 项").font(.caption).foregroundStyle(.secondary)
            }
        }.font(.system(size:12)).frame(width:215,alignment:.leading).padding(13)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:14,style:.continuous))
    }
}

@MainActor final class QuickPreview:NSObject {
    var onEnter:(()->Void)?
    var onLeave:(()->Void)?
    var forward:((HoverSnapshot,NSRect)->Void)?
    private weak var button:NSStatusBarButton?
    private weak var model:Model?
    private var allowed:()->Bool = { false }
    private var tracking:NSTrackingArea?
    private var timer:Timer?
    private var snapshot:HoverSnapshot?
    fileprivate var panel:NSPanel?
    private var seenAt:TimeInterval = 0

    func attach(to button:NSStatusBarButton,model:Model,allowed:@escaping ()->Bool) {
        hide()
        if let tracking { self.button?.removeTrackingArea(tracking) }
        self.button = button
        self.model = model
        self.allowed = allowed
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],
                                  owner:self,userInfo:nil)
        self.tracking = area
        button.addTrackingArea(area)
    }

    @objc func mouseEntered(_ event:NSEvent) {
        guard event.trackingArea === tracking else { return }
        onEnter?()
        guard timer == nil, allowed() else { return }
        schedule { [weak self] in self?.reconcile() }
    }
    @objc func mouseExited(_ event:NSEvent) {
        if event.trackingArea === tracking { hide(); onLeave?() }
    }
    func hide() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        snapshot = nil
    }

    // No event tap or idle polling. Only monitor the local button while it is hovered.
    fileprivate func schedule(delay:TimeInterval = 0.45,_ action:@escaping @MainActor ()->Void) {
        timer?.invalidate()
        let timer = Timer(timeInterval:delay,repeats:false) { _ in
            MainActor.assumeIsolated { action() }
        }
        self.timer = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    private func reconcile() {
        let pointer = NSEvent.mouseLocation
        guard allowed(), NSEvent.pressedMouseButtons == 0,
              let model,let button,let window = button.window,window.isVisible,
              !button.isHiddenOrHasHiddenAncestor,
              let screen = NSScreen.screens.first(where:{$0.frame.contains(pointer)}) else { hide(); onLeave?(); return }
        let anchor = window.convertToScreen(button.convert(button.visibleRect,to:nil))
        guard anchor.contains(pointer) else { hide(); onLeave?(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if snapshot == nil || now - seenAt > 0.9 {
            seenAt = now
            let next = HoverSnapshot(items:model.items,prefs:model.projects,
                                     titles:UserDefaults.standard.bool(forKey:"hoverTitles"))
            if let forward {
                snapshot = next
                forward(next,anchor)
            }
            else { display(next,anchor:anchor,screen:screen) }
        }
        schedule(delay:0.15) { [weak self] in self?.reconcile() }
    }

    fileprivate static func origin(size:NSSize,anchor:NSRect,visible:NSRect) -> NSPoint {
        let safe = visible.insetBy(dx:6,dy:6)
        let x = min(max(anchor.midX-size.width/2,safe.minX),safe.maxX-size.width)
        let y = min(safe.maxY,anchor.minY-5) - size.height
        return NSPoint(x:x.rounded(),y:max(y,safe.minY).rounded())
    }
    func display(_ data:HoverSnapshot,anchor:NSRect,screen:NSScreen) {
        let window:NSPanel
        if let existing = panel { window = existing }
        else {
            window = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],
                             backing:.buffered,defer:false)
            window.backgroundColor = .clear
            window.isOpaque = false
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.level = .statusBar
            window.hasShadow = true
            window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
            window.setAccessibilityElement(false)
            panel = window
        }
        if data != snapshot {
            let card = HoverCard(snapshot:data)
            let content:NSHostingView<HoverCard>
            if let view = window.contentView as? NSHostingView<HoverCard> {
                view.rootView = card
                content = view
            } else {
                content = NSHostingView(rootView:card)
                window.contentView = content
            }
            window.setContentSize(content.fittingSize)
            snapshot = data
        }
        let point = Self.origin(size:window.frame.size,anchor:anchor,visible:screen.visibleFrame)
        window.setFrameOrigin(point)
        if !window.isVisible { window.orderFrontRegardless() }
    }
}

@MainActor func checkQuickPreview() throws {
    let suite = "local.aiwatch.hover-"+UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite) }
    let prefs = ProjectPreferences(defaults:defaults)
    var c = Session(id:"example1",claude:false)
    c.title = "private"; c.projectPath = "/private/example"
    c.start = Date().addingTimeInterval(-120); c.last = Date()
    c.status = "进行中"; c.activity = "运行测试"
    c.limits = [Limit(minutes:10080,left:32,reset:.distantFuture)]
    var b = Session(id:"example2",claude:true)
    b.source = .claude; b.title = "private 2"; b.start = Date().addingTimeInterval(-90)
    b.question = Date(); b.last = Date()
    prefs.rename(c,to:"分类整理")
    prefs.renameProject(c,to:"收藏夹")
    let data = HoverSnapshot(items:[c,b],prefs:prefs,titles:false)
    let expanded = HoverSnapshot(items:[c,b],prefs:prefs,titles:true)
    precondition(data.rows.first?.attention == .reply && data.remaining == 32)
    precondition(data.rows.allSatisfy{$0.detail == nil} && expanded.rows.last?.detail == "收藏夹 · 分类整理")
    precondition(HoverSnapshot(items:[c,c,c,c],prefs:prefs,titles:false).overflow == 1)
    var idle = c
    idle.status = "已完成"
    idle.limits = [Limit(minutes:300,left:12,reset:.distantPast)]
    let empty = HoverSnapshot(items:[idle],prefs:prefs,titles:false)
    precondition(empty.rows.isEmpty && empty.percent == nil)
    var copilot = c
    copilot.source = .copilot
    copilot.rounds = 4
    copilot.waiting = Date()
    let third = HoverSnapshot(items:[idle,c,b,copilot],prefs:prefs,titles:false)
    precondition(third.rows.first?.source == "Copilot" && third.rows.first?.attention == .approval)
    let bounds = NSRect(x:-1600,y:-150,width:1600,height:800)
    let size = NSSize(width:240,height:130)
    for x in [-1600,-1000,-35] {
        let pos = QuickPreview.origin(size:size,anchor:NSRect(x:x,y:650,width:35,height:22),visible:bounds)
        precondition(bounds.contains(NSRect(origin:pos,size:size)))
    }
    guard let screen = NSScreen.main else { throw CocoaError(.featureUnsupported) }
    let anchor = NSRect(x:screen.visibleFrame.maxX-30,y:screen.visibleFrame.maxY,width:30,height:22)
    let controller = QuickPreview()
    controller.schedule(delay:0.05){controller.display(data,anchor:anchor,screen:screen)}
    controller.hide()
    RunLoop.main.run(until:Date().addingTimeInterval(0.08))
    precondition(controller.panel == nil)
    controller.schedule(delay:0.05){controller.display(data,anchor:anchor,screen:screen)}
    precondition(controller.panel == nil)
    RunLoop.main.run(until:Date().addingTimeInterval(0.1))
    guard let window = controller.panel,let view = window.contentView else { throw CocoaError(.fileReadUnknown) }
    precondition(window.isVisible && !window.isKeyWindow && window.ignoresMouseEvents)
    precondition(screen.visibleFrame.contains(window.frame))
    if FileManager.default.fileExists(atPath:"Tests/integration.swift") {
        for dark in [false,true] {
            window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            window.display()
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:dark ? "Tests/hover-dark.png" : "Tests/hover.png"))
        }
    }
    let height = window.frame.height
    controller.display(expanded,anchor:anchor,screen:screen)
    precondition(window.frame.height > height && screen.visibleFrame.contains(window.frame))
    controller.display(empty,anchor:anchor,screen:screen)
    precondition(window.frame.height < height && window.isVisible)
    controller.hide()
    precondition(!window.isVisible)
    print("Hover delay, cancellation, priority, privacy, aliases, edge positioning, non-key panel and dismissal passed")
}
