import AppKit
import SwiftUI

// Private socketpair inherited by the helper as stdin. No files, published
// endpoints or process arguments carry session data. EOF closes either side.
final class PanelLink {
    private let handle: FileHandle
    private let source: DispatchSourceRead
    private let writer = DispatchQueue(label:"AIWatch.panel.send")
    private var pending = Data()
    private var receive: ((Data) -> Bool)?
    private var disconnected: (() -> Void)?

    init(_ handle: FileHandle) throws {
        self.handle = handle
        let fd = handle.fileDescriptor
        var yes: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        source = DispatchSource.makeReadSource(fileDescriptor:fd, queue:.main)
        // Keep the descriptor alive until dispatch stops reading it.
        source.setCancelHandler { shutdown(handle.fileDescriptor, SHUT_RDWR) }
        source.setEventHandler { [weak self] in self?.read() }
        source.resume()
    }

    static func launch() throws -> PanelLink {
        var fds: [Int32] = [-1,-1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let local = FileHandle(fileDescriptor:fds[0],closeOnDealloc:true)
        let remote = FileHandle(fileDescriptor:fds[1],closeOnDealloc:true)
        defer { try? remote.close() }
        let link = try PanelLink(local)
        let task = Process()
        task.executableURL = Bundle.main.executableURL
        task.arguments = ["--panel"]
        task.standardInput = remote
        try task.run()
        return link
    }

    func listen<T: Decodable>(_ type: T.Type, onMessage: @escaping (T) -> Void, onEnd: @escaping () -> Void) {
        disconnected = onEnd
        receive = { data in
            guard let value = try? JSONDecoder().decode(type, from:data) else { return false }
            onMessage(value)
            return true
        }
    }

    // A second click may have closed the session during AppKit startup or
    // synchronous SwiftUI layout. Peek without consuming a pending update.
    var peerClosed: Bool {
        var byte: UInt8 = 0
        return source.isCancelled || recv(handle.fileDescriptor,&byte,1,MSG_PEEK | MSG_DONTWAIT) == 0
    }

    private func read() {
        var bytes = [UInt8](repeating:0,count:16384)
        let count = Darwin.read(handle.fileDescriptor,&bytes,bytes.count)
        if count < 0 && errno == EINTR { return }
        guard count > 0 else { close(); return }
        pending.append(contentsOf:bytes.prefix(count))
        while let end = pending.firstIndex(of:10) {
            let line = pending[..<end]
            pending.removeSubrange(...end)
            guard receive?(line) == true else { close(); return }
        }
        if pending.count > 8 * 1024 * 1024 { close() }
    }

    func send<T: Encodable>(_ value:T) {
        // A busy panel cannot block the sampling timer.
        writer.async { [weak self,handle] in
            do {
                var data = try JSONEncoder().encode(value)
                data.append(10)
                try handle.write(contentsOf:data)
            } catch {
                DispatchQueue.main.async { [weak self] in self?.close() }
            }
        }
    }

    func afterSending(_ completion:@escaping () -> Void) {
        writer.async { DispatchQueue.main.async(execute:completion) }
    }

    func close() {
        source.cancel()
        let end = disconnected
        disconnected = nil
        receive = nil
        end?()
    }
    deinit { source.cancel() }
}

enum WatchAction: Codable {
    case refresh, clearRecent, quit
    case navigate(PanelPage,Source,String)
    case open(Source,String)
}

private struct WatchState: Codable {
    let items:[Session]
    let tools:Set<Source>
    let healthWarning:Bool
    let board:ReminderBoard
    let forecasts:[Int:Forecast]
    let page:PanelPage
    let source:Source
    let selected:String
    init(_ m:Model) {
        items = m.items
        tools = m.tools
        healthWarning = m.healthWarning
        board = m.board
        page = m.page
        source = m.source
        selected = m.selected
        var estimates = [Int:Forecast]()
        let account = items.filter { !$0.limits.isEmpty }.max { $0.sample < $1.sample }
        for limit in account?.limits ?? [] {
            estimates[limit.minutes] = Forecast.estimate(limit,sessions:items)
        }
        forecasts = estimates
    }
}

private enum WatchMessage: Codable {
    case state(WatchState)
    case show(CGRect,PanelPage)
    case preview(HoverSnapshot,CGRect)
}

@MainActor final class WatchPanels {
    private let model:Model
    private let refresh:()->Void
    private weak var button:NSStatusBarButton?
    private var hints:MenuPanelHints?
    private var link:PanelLink?
    private var dwell:Timer?
    private var expiry:Timer?
    private var previewing = false
    private(set) var visible = false

    init(model:Model, refresh:@escaping ()->Void) {
        self.model = model
        self.refresh = refresh
    }

    func attach(_ button:NSStatusBarButton) {
        self.button = button
        hints = MenuPanelHints(prepare:{ [weak self] _ in self?.prepare() },
                               cancel:{ [weak self] in self?.leave() })
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.link?.close() }
        }
    }

    func enter() {
        guard !visible else {return}
        dwell?.invalidate()
        dwell = Timer.scheduledTimer(withTimeInterval:0.065,repeats:false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,let b = self.button,let w = b.window,
                      w.convertToScreen(b.convert(b.visibleRect,to:nil)).contains(NSEvent.mouseLocation) else {return}
                self.prepare()
            }
        }
    }

    private func stopTimers() {
        dwell?.invalidate()
        expiry?.invalidate()
        dwell = nil
        expiry = nil
    }

    func leave() {
        stopTimers()
        if !visible { link?.close() }
    }

    private func prepare() {
        guard !visible, link == nil else {return}
        do {
            let task = try PanelLink.launch()
            link = task
            task.listen(WatchAction.self,onMessage:{ [weak self] in self?.receive($0) },onEnd:{ [weak self] in
                guard let self else {return}
                self.stopTimers()
                self.link = nil
                self.previewing = false
                if self.visible {
                    self.visible = false
                    UserDefaults.standard.synchronize()
                    self.model.projects.reload()
                }
            })
            task.send(WatchMessage.state(WatchState(model)))
            expiry = Timer.scheduledTimer(withTimeInterval:2,repeats:false) { [weak self] _ in
                MainActor.assumeIsolated { self?.leave() }
            }
        } catch {
            NSLog("AI Watch panel launch failed: %@",error.localizedDescription)
        }
    }

    func preview(_ data:HoverSnapshot,_ anchor:CGRect) {
        guard !visible else {return}
        prepare()
        guard let link else {return}
        previewing = true
        stopTimers()
        link.send(WatchMessage.preview(data,anchor))
    }
    func hidePreview() {
        if previewing { leave() }
    }

    func toggle() -> Bool {
        let requested = hints?.takeAnchor()
        if visible {link?.close(); return false}
        guard let b = button, let w = b.window else {return false}
        if link?.peerClosed == true {link?.close()}
        prepare()
        guard let link else {return false}
        let anchor = requested?.1 ?? w.convertToScreen(b.convert(b.bounds,to:nil))
        stopTimers()
        visible = true
        previewing = false
        link.send(WatchMessage.show(anchor,model.page))
        return true
    }

    func update() {
        link?.send(WatchMessage.state(WatchState(model)))
    }

    private func receive(_ action:WatchAction) {
        guard visible else {return}
        switch action {
        case .refresh:
            UserDefaults.standard.synchronize()
            model.projects.reload()
            refresh()
        case .navigate(let page,let source,let selected):
            model.page = page
            if model.tabs.contains(source) {model.source = source}
            model.selected = selected
        case .clearRecent:
            model.board.clearRecent()
            update()
        case .quit:
            NSApp.terminate(nil)
        case .open(let source,let id):
            let entries = model.board.pending + model.board.recent
            if let s = (model.items + entries.map(\.session)).first(where:{$0.source == source && $0.id == id}) {
                Jump.open(s)
            }
        }
    }
}

// All SwiftUI panel resources live here, including the hover card. Closing
// the popover terminates this helper while scanning and reminders keep running.
@MainActor final class WatchUI:NSObject,NSApplicationDelegate,NSPopoverDelegate {
    private let model = Model()
    private let pop = NSPopover()
    private let preview = QuickPreview()
    private var host:NSPanel?
    private var link:PanelLink?
    private var closing = false

    func applicationDidFinishLaunching(_ notification:Notification) {
        guard let channel = try? PanelLink(.standardInput) else {NSApp.terminate(nil);return}
        link = channel
        pop.behavior = .transient
        pop.animates = false
        pop.delegate = self
        model.send = {channel.send($0)}
        model.navigationChanged = { [weak self] in
            guard let self,self.pop.isShown else {return}
            channel.send(WatchAction.navigate(self.model.page,self.model.source,self.model.selected))
        }
        Jump.relay = { channel.send(WatchAction.open($0.source,$0.id)) }
        channel.listen(WatchMessage.self,onMessage:{ [weak self] in self?.apply($0) },
                       onEnd:{ [weak self] in self?.finish() })
    }

    private func apply(_ message:WatchMessage) {
        guard !closing,link?.peerClosed == false else {finish();return}
        switch message {
        case .state(let s):
            model.sync(s.tools)
            model.healthWarning = s.healthWarning
            model.forecasts = s.forecasts
            model.items = s.items
            model.board = s.board
            if pop.contentViewController == nil {
                model.page = s.page
                model.source = s.source
                model.selected = s.selected
                let controller = NSHostingController(rootView:Panel(m:model,refresh:{[weak self] in
                    guard let self,self.pop.isShown else {return}
                    UserDefaults.standard.synchronize()
                    self.link?.send(WatchAction.refresh)
                }))
                controller.sizingOptions = [.preferredContentSize]
                pop.contentViewController = controller
                // Resolve SwiftUI layout without ordering a window on screen.
                _ = controller.view.fittingSize
            } else {
                if !model.tabs.contains(model.source) || model.tools.count <= 1 { model.source = s.source }
                if !model.selected.isEmpty && !model.items.contains(where:{$0.id == model.selected}) {
                    model.selected = ""
                }
            }
        case .show(let anchor,let page):
            preview.hide()
            if model.page != page { model.page = page }
            show(from:anchor)
        case .preview(let data,let anchor):
            if !pop.isShown,let screen = NSScreen.screens.first(where:{$0.frame.intersects(anchor)}) {
                preview.display(data,anchor:anchor,screen:screen)
            }
        }
    }

    private func show(from anchor:CGRect) {
        guard !pop.isShown, pop.contentViewController != nil else {return}
        var rect = anchor
        if !NSScreen.screens.contains(where:{$0.frame.intersects(rect)}),let screen = NSScreen.main {
            rect = CGRect(x:screen.visibleFrame.maxX-88,y:screen.visibleFrame.maxY,width:32,height:NSStatusBar.system.thickness)
        }
        let panel = NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        panel.setAccessibilityElement(false)
        let view = NSView(frame:CGRect(origin:.zero,size:rect.size))
        panel.contentView = view
        host = panel
        guard link?.peerClosed == false else {finish();return}
        panel.orderFrontRegardless()
        pop.show(relativeTo:view.bounds,of:view,preferredEdge:.minY)
        guard pop.isShown else { finish(); return }
        // Match the menu level expected by hosts tracking the helper's window.
        pop.contentViewController?.view.window?.level = .popUpMenu
    }

    func popoverDidClose(_ notification:Notification) { finish() }

    private func finish() {
        guard !closing else {return}
        closing = true
        preview.hide()
        host?.orderOut(nil)
        host = nil
        if pop.isShown {pop.close()}
        UserDefaults.standard.synchronize()
        link?.send(WatchAction.navigate(model.page,model.source,model.selected))
        link?.afterSending { NSApp.terminate(nil) }
    }
}
