import AppKit

/// Drop-in receiver for menu bar apps. These optional hints are not commands.
/// Only a real button action or keyboard shortcut may reveal a window.
final class MenuPanelHints: NSObject {
    private let prepare: (Int) -> Void
    private let cancel: () -> Void
    private let bundle: String
    private var pending: (source: Int32, token: String)?
    private var expiry: Timer?
    private var lastBegin = -Double.infinity
    private var anchor: (time: Double, rect: CGRect)?
    private let center = DistributedNotificationCenter.default()

    init(prepare: @escaping (Int) -> Void, cancel: @escaping () -> Void) {
        self.prepare = prepare
        self.cancel = cancel
        bundle = Bundle.main.bundleIdentifier ?? ""
        super.init()
        guard !bundle.isEmpty else { return }
        center.addObserver(self, selector:#selector(warm(_:)),
            name:.init("local.jeochen.MenuPanel.prepare.v1"),object:bundle,suspensionBehavior:.deliverImmediately)
        center.addObserver(self, selector:#selector(position(_:)),
            name:.init("local.jeochen.SuishouBox.anchor.v1"),object:bundle,suspensionBehavior:.deliverImmediately)
    }

    deinit { center.removeObserver(self); expiry?.invalidate() }

    private func recent(_ note:Notification) -> [AnyHashable:Any]? {
        guard let data = note.userInfo, (data["pid"] as? NSNumber)?.int32Value == getpid(),
              let time = data["time"] as? Double, time.isFinite,
              (0...0.8).contains(ProcessInfo.processInfo.systemUptime - time) else { return nil }
        return data
    }

    @objc private func warm(_ note:Notification) {
        guard let data = recent(note), let token = data["token"] as? String, UUID(uuidString:token) != nil,
              let source = (data["source"] as? NSNumber)?.int32Value, source > 1, source != getpid(),
              let phase = data["phase"] as? String else { return }
        if phase == "cancel" {
            if pending?.source == source && pending?.token == token { expire() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard phase == "begin", pending == nil, now-lastBegin > 1.5,
              let index = data["index"] as? Int, (0...255).contains(index),
              NSRunningApplication(processIdentifier:source)?.isTerminated == false else { return }
        lastBegin = now
        pending = (source,token)
        expiry = Timer.scheduledTimer(withTimeInterval:2,repeats:false) { [weak self] _ in self?.expire() }
        prepare(index)
    }

    private func expire() {
        guard pending != nil else { return }
        expiry?.invalidate()
        expiry = nil
        pending = nil
        cancel()
    }

    @objc private func position(_ note:Notification) {
        guard let data = recent(note), let time = data["time"] as? Double,
              let x = data["x"] as? Double, let y = data["y"] as? Double,
              let w = data["width"] as? Double, let h = data["height"] as? Double,
              [x,y,w,h].allSatisfy({$0.isFinite}), (8...120).contains(w), (16...60).contains(h) else { return }
        let rect = CGRect(x:x,y:y,width:w,height:h)
        guard screen(for:rect) != nil else { return }
        anchor = (time,rect)
        if let token = data["request"] as? String, UUID(uuidString:token) != nil {
            center.postNotificationName(.init("local.jeochen.MenuPanel.anchorReceived.v1"),
                object:token,userInfo:["pid":getpid()],deliverImmediately:true)
        }
    }

    private func screen(for rect:CGRect) -> NSScreen? {
        NSScreen.screens.first { screen in
            let right = screen.auxiliaryTopRightArea ?? screen.frame
            return rect.minX >= right.minX && rect.maxX <= screen.frame.maxX+1 &&
                abs(rect.maxY-screen.frame.maxY) < 3
        }
    }

    /// Call on actual activation, even if using the default window position.
    func takeAnchor() -> (NSScreen,CGRect)? {
        lastBegin = -Double.infinity
        pending = nil
        expiry?.invalidate()
        expiry = nil
        defer { anchor = nil }
        guard let hint = anchor, (0...0.8).contains(ProcessInfo.processInfo.systemUptime-hint.time),
              let screen = screen(for:hint.rect) else { return nil }
        return (screen,hint.rect)
    }
}
