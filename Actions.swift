import SwiftUI
import AppKit

enum Jump {
    // The scanner owns the editor URLs, active-session evidence, and asynchronous
    // Copilot result watcher. The panel only sends a selection from its snapshot.
    static var relay: ((Session)->Void)?
    static func destination(_ s:Session) -> URL? {
        let raw = s.source == .copilot ? String(s.id.dropFirst(3)) : s.id
        guard UUID(uuidString:raw) != nil else { return nil }
        switch s.source {
        case .codex: return URL(string:"codex://threads/"+raw)
        case .claude:
            let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
            if let files = FileManager.default.enumerator(at:base,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles]) {
                for case let url as URL in files where url.pathExtension == "json" && url.lastPathComponent.hasPrefix("local_") {
                    guard let data = try? Data(contentsOf:url), let d = try? JSONSerialization.jsonObject(with:data) as? Object,
                          let local = d["sessionId"] as? String, local.hasPrefix("local_"), UUID(uuidString:String(local.dropFirst(6))) != nil else { continue }
                    if d["cliSessionId"] as? String == raw || (d["priorCliSessionIds"] as? [String] ?? []).contains(raw) {
                        return URL(string:"claude://code/continue?session="+local)
                    }
                }
            }
            return URL(string:"claude://resume?session="+raw)
        case .copilot:
            let token = Data(raw.utf8).base64EncodedString().replacingOccurrences(of:"=",with:"")
            return URL(string:"vscode-chat-session://local/"+token)
        case .all: return nil
        }
    }
    static func open(_ s:Session) {
        if let relay { relay(s); return }
        guard let url = destination(s) else { failure(s); return }
        if s.source == .copilot {
            do { try openCopilot(s) } catch { failure(s) }
        } else if NSWorkspace.shared.open(url) { QuietDetector.didOpen(s) }
        else { failure(s) }
    }
    static func openCopilot(_ s:Session) throws {
        guard let root = s.workspace, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.microsoft.VSCode"),
              let meta = try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("workspace.json"))) as? Object,
              let workspace = (meta["folder"] ?? meta["workspace"]) as? String,
              let target = URL(string:workspace), target.isFileURL, FileManager.default.fileExists(atPath:target.path),
              UUID(uuidString:String(s.id.dropFirst(3))) != nil else { throw CocoaError(.fileNoSuchFile) }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AIWatch/Copilot")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let id = String(s.id.dropFirst(3))
        let request = dir.appendingPathComponent(root.lastPathComponent+".request")
        let result = dir.appendingPathComponent(id+".result")
        try? FileManager.default.removeItem(at:result)
        try Data(id.utf8).write(to:request,options:.atomic)
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/Resources/app/bin/code")
        process.arguments = [meta["folder"] != nil ? "--folder-uri" : "--file-uri",target.absoluteString]
        do { try process.run() } catch { try? FileManager.default.removeItem(at:request); throw error }
        DispatchQueue.global(qos:.utility).async {
            for _ in 0..<120 {
                if let response = try? String(contentsOf:result,encoding:.utf8) {
                    try? FileManager.default.removeItem(at:result)
                    if response != "opened" { DispatchQueue.main.async { failure(s) } }
                    return
                }
                Thread.sleep(forTimeInterval:0.2)
            }
            if (try? String(contentsOf:request,encoding:.utf8)) == id { try? FileManager.default.removeItem(at:request) }
            DispatchQueue.main.async { failure(s) }
        }
    }
    static func failure(_ s:Session) {
        let alert = NSAlert()
        alert.messageText = "无法打开 "+s.source.rawValue+" 会话"
        alert.informativeText = s.title+"\n"+s.id
        alert.runModal()
    }
}

// Codex can emit PermissionRequest even when its own reviewer makes the
// decision. Use the effective session settings, never a global preference.
struct ApprovalRoute {
    private var automatic = false
    private var never = false
    var canAskUser:Bool { !automatic && !never }

    mutating func update(_ settings:Object) {
        if let reviewer = settings["approvals_reviewer"] as? String {
            automatic = reviewer == "auto_review" || reviewer == "guardian_subagent"
        }
        if let policy = settings["approval_policy"], !(policy is NSNull) {
            never = (policy as? String) == "never"
        }
    }
}

enum Approval {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AIWatch/Waiting")
    static let confirmationDelay:TimeInterval = 3
    static let bannerInterval:TimeInterval = 60
    static let lifetime:TimeInterval = 3600

    private static func key(_ session:Session) -> String {
        (session.claude ? "claude-" : "codex-")+session.id.lowercased()
    }
    fileprivate static func signals(in directory:URL) -> [String:Date] {
        let files = try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey],options:[.skipsHiddenFiles])
        var requests:[String:Date] = [:]
        for file in files ?? [] {
            let name = file.lastPathComponent
            guard name.hasPrefix("codex-") || name.hasPrefix("claude-"),
                  let date = try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate else { continue }
            requests[name] = date
        }
        return requests
    }
    static func pending(_ items:[Session], directory:URL = folder, now:Date = Date()) -> [Session] {
        let requests = signals(in:directory)
        return items.map { original in
            var s = original
            s.waiting = nil
            guard s.source != .copilot, s.claude || s.approvalRoute.canAskUser,
                  let date = requests[key(s)], (confirmationDelay...lifetime).contains(now.timeIntervalSince(date)),
                  s.timerStart <= date, s.status == "进行中" || s.last <= date else { return s }
            s.waiting = date
            return s
        }.sorted { ($0.waiting != nil) && $1.waiting == nil }
    }

    // The tool can finish, or replace the request, between scanning and
    // presentation. Never promote a replacement until its own delay has elapsed.
    static func revalidate(_ items:[Session], directory:URL = folder) -> [Session] {
        guard items.contains(where:{$0.waiting != nil}) else { return items }
        let requests = signals(in:directory)
        return items.map { original in
            var s = original
            if let date = s.waiting, requests[key(s)] != date { s.waiting = nil }
            return s
        }
    }
}

// Wake at the earliest outstanding deadline. A busy second session must
// neither postpone the first nor keep a cleared banner on screen.
final class ApprovalWatcher {
    private var source:DispatchSourceFileSystemObject?
    private var scheduled:DispatchWorkItem?
    private let directory:URL
    private var confirmed:[String:Date] = [:]

    init(directory:URL = Approval.folder) { self.directory = directory }

    private func reconcile(_ refresh:@escaping () -> Void, event:Bool = false) {
        let now = Date()
        let requests = Approval.signals(in:directory)
        if event && directory == Approval.folder {
            UserDefaults.standard.set(now.timeIntervalSince1970,forKey:"lastApprovalChange")
            if !requests.isEmpty { UserDefaults.standard.set(now.timeIntervalSince1970,forKey:"lastApprovalSignal") }
        }
        scheduled?.cancel()
        let ready = requests.filter { now.timeIntervalSince($0.value) >= Approval.confirmationDelay }
        if ready != confirmed { confirmed = ready; refresh() }
        let deadlines = requests.values.map { $0.addingTimeInterval(Approval.confirmationDelay) }
        guard let next = deadlines.filter({ $0 > now }).min() else { scheduled = nil; return }
        let work = DispatchWorkItem { [weak self] in self?.reconcile(refresh) }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline:.now()+next.timeIntervalSince(now)+0.03,execute:work)
    }
    func start(_ refresh:@escaping () -> Void) {
        try? FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let fd = open(directory.path,O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete],queue:.main)
        watcher.setCancelHandler { close(fd) }
        watcher.setEventHandler { [weak self] in
            self?.reconcile(refresh,event:true)
        }
        source = watcher
        watcher.resume()
        reconcile(refresh)
    }
    deinit { source?.cancel(); scheduled?.cancel() }
}

final class Banner {
    var window:NSPanel?
    var openInbox:(()->Void)?
    var shown:[String:Notice] = [:]
    var current:String?
    private var displayed:[String:Notice] = [:]
    private var lastApproval:[String:(signal:Notice,at:Date)] = [:]
    private var lastContext:[String:Date] = [:]
    func hide() { window?.orderOut(nil); window = nil; current = nil; displayed.removeAll() }
    func update(_ items:[Session],visible:Bool,viewedID:String? = nil,now:Date = Date()) {
        let all = ReminderBoard.collect(items,at:now)
        // Rate-limit just the pop-up, independently per session. A new request
        // stays visible in the menu and inbox while its notification is deferred.
        lastApproval = lastApproval.filter { now.timeIntervalSince($0.value.at) <= Approval.lifetime }
        let pending = all.filter { entry in
            let id = entry.session.id
            guard id != viewedID else { return false }
            guard entry.signal.kind == .approval, let last = lastApproval[id] else { return true }
            if entry.signal == last.signal { return displayed[id] == entry.signal }
            return now.timeIntervalSince(last.at) >= Approval.bannerInterval
        }
        let live = Dictionary(uniqueKeysWithValues:all.map{($0.session.id,$0.signal)})
        let present = Set(items.map(\.id))
        lastContext = lastContext.filter{present.contains($0.key)}
        shown = shown.filter{live[$0.key] == $0.value}
        // The center reflects the current percentage, but an earlier crossing in
        // this same episode must not reappear as a fresh pop-up.
        for (id,notice) in live where notice.kind.isContext && (visible || id != viewedID) {
            if let prior = lastContext[id], prior >= notice.date { shown[id] = notice }
            else { lastContext[id] = notice.date }
        }
        if visible || pending.isEmpty {
            hide()
            if visible { shown = live }
            return
        }
        let grouped = pending.count > 1 && openInbox != nil
        let next = Dictionary(uniqueKeysWithValues:pending.map{($0.session.id,$0.signal)})
        let changed = pending.contains{shown[$0.session.id] != $0.signal}
        guard changed || (window != nil && displayed != next) else { return }
        guard let first = pending.first, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let s = first.session, signal = first.signal
        // A deferred item stays unseen until it has its own chance to alert.
        for entry in pending {
            let id = entry.session.id
            shown[id] = entry.signal
            if entry.signal.kind == .approval && lastApproval[id]?.signal != entry.signal {
                lastApproval[id] = (entry.signal,now)
            }
        }
        hide()
        displayed = next
        let subtitle = grouped ? Attention.allCases.compactMap{ kind -> String? in
            let n = pending.filter{$0.signal.kind == kind}.count
            return n == 0 ? nil : "\(n) "+kind.title
        }.joined(separator:" · ") : (signal.kind.isContext ? "点击打开会话，整理交接内容" : signal.kind.subtitle)
        let p = NSPanel(contentRect:NSRect(x:0,y:0,width:302,height:70),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
        p.hidesOnDeactivate = false
        let view = HStack(spacing:12) {
            Button { [weak self] in
                self?.hide()
                if grouped { self?.openInbox?() } else { Jump.open(s) }
            } label:{
                HStack(spacing:10) {
                    Image(systemName:grouped ? "bell.fill" : signal.kind.symbol).foregroundStyle(signal.kind.tint).font(.title2)
                    VStack(alignment:.leading,spacing:4) {
                        Text(grouped ? "AI Watch · \(pending.count) 个任务待查看" : s.source.rawValue+" · "+first.label).fontWeight(.semibold).lineLimit(1)
                        Text(subtitle).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }
            Button { [weak self] in self?.hide() } label:{ Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
        }.buttonStyle(.plain).padding(16).frame(width:302,height:70).background(.regularMaterial,in:RoundedRectangle(cornerRadius:17))
        p.contentView = NSHostingView(rootView:view)
        p.setFrameTopLeftPoint(NSPoint(x:screen.visibleFrame.maxX-316,y:screen.visibleFrame.maxY-12))
        current = s.id; window = p; p.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self, weak p] in
            guard let p, self?.window === p, p.occlusionState.contains(.visible) else { return }
            UserDefaults.standard.set(Date().timeIntervalSince1970,forKey:signal.kind == .approval ? "lastVisibleApproval" : "lastVisibleActivity")
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+45) { [weak self,weak p] in if self?.window === p { self?.hide() } }
    }
}
