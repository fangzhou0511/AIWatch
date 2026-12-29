import AppKit

@MainActor final class MenuMotion {
    // All frames use the same 18 pt template. Only bar heights change.
    private static let frames:[NSImage] = (0..<16).map { index in
        let phase = Double(index) * .pi / 8
        let icon = NSImage(size:NSSize(width:18,height:18),flipped:false) { _ in
            NSColor.black.setFill()
            let heights:[Double] = [5,10,14,10,5]
            for (i, center) in heights.enumerated() {
                let amplitude = i == 2 ? 1.5 : 2.0
                let height = (center + amplitude * sin(phase - Double(i)*1.15)).rounded()
                let rect = NSRect(x:1+Double(i)*3.5,y:9-height/2,width:2,height:height)
                NSBezierPath(roundedRect:rect,xRadius:1,yRadius:1).fill()
            }
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "正在工作"
        return icon
    }
    private weak var button:NSButton?
    private var timer:Timer?
    private(set) var index = 0
    var animating:Bool { timer?.isValid == true }

    func update(_ target:NSButton, base:NSImage?, items:[Session],
                enabled:Bool = !UserDefaults.standard.bool(forKey:"disableMotion"),
                reduceMotion:Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                lowPower:Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) {
        guard enabled, !reduceMotion, !lowPower, items.contains(where:\.active),
              !items.contains(where:{$0.notice != nil}) else {
            timer?.invalidate()
            timer = nil
            button = nil
            target.image = base
            return
        }
        button = target
        guard !animating else { return }
        index = 0
        target.image = Self.frames[0]
        let timer = Timer(timeInterval:0.125,repeats:true) { [weak self] tick in
            MainActor.assumeIsolated {
                guard let self, let button = self.button else { tick.invalidate(); return }
                self.index = (self.index+1) % Self.frames.count
                button.image = Self.frames[self.index]
            }
        }
        timer.tolerance = 0.02
        self.timer = timer
        RunLoop.main.add(timer,forMode:.common)
    }
}
