import SwiftUI
import AppKit

// Standalone design study with example values. No providers or preferences are accessed.
struct Item:View {
    let name:String
    let project:String
    let phase:String
    let elapsed:String
    var warning = false

    var body:some View {
        HStack(spacing:11) {
            Group {
                if warning { Image(systemName:"exclamationmark.circle.fill").foregroundStyle(.orange).font(.system(size:15)) }
                else { Circle().fill(.green).frame(width:7,height:7) }
            }.frame(width:16)
            VStack(alignment:.leading,spacing:3) {
                Text(name).font(.system(size:13,weight:.medium)).lineLimit(1)
                HStack(spacing:5) {
                    Text(project)
                    Text("·")
                    Text(phase)
                }.font(.system(size:11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength:3)
            Text(elapsed).monospacedDigit().font(.system(size:12)).foregroundStyle(.secondary)
            Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold)).foregroundStyle(.tertiary)
        }.frame(height:47)
    }
}

struct PanelSample:View {
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:15) {
                Text("AI Watch").font(.system(size:15,weight:.semibold))
                Spacer()
                Image(systemName:"bell.badge.fill").symbolRenderingMode(.palette).foregroundStyle(.orange,.primary)
                Image(systemName:"chart.bar")
                Image(systemName:"ellipsis.circle")
            }.font(.system(size:15)).padding(.bottom,17)
            VStack(spacing:9) {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text("Codex").fontWeight(.semibold)
                    Text("本周剩余").foregroundStyle(.secondary)
                    Spacer()
                    Text("12%").font(.system(size:21,weight:.semibold)).monospacedDigit()
                }
                GeometryReader { g in
                    Capsule().fill(.quaternary).overlay(alignment:.leading) {
                        Capsule().fill(.orange).frame(width:g.size.width*0.12)
                    }
                }.frame(height:5)
                HStack {
                    Text("按当前速度约可用 39 分钟")
                    Spacer()
                    Text("6 天后重置")
                }.font(.system(size:11.5)).foregroundStyle(.secondary)
            }.padding(.bottom,15)
            Divider()
            HStack(spacing:5) {
                Text("进行中").fontWeight(.semibold)
                Text("4").foregroundStyle(.secondary)
                Spacer()
                Text("全部工具").font(.system(size:12)).foregroundStyle(.secondary)
                Image(systemName:"chevron.up.chevron.down").font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
            }.padding(.top,12).padding(.bottom,4)
            Item(name:"添加 AI 开发状态面板",project:"AIWatch",phase:"上下文约剩 12%",elapsed:"8:14",warning:true)
            Item(name:"设置文档不同步",project:"随手盒",phase:"整理回复",elapsed:"16:13")
            Item(name:"调研 Windows 操作差异",project:"工具开发",phase:"分析中",elapsed:"1:15")
            Item(name:"设计电池使用情况工具",project:"BatteryLens",phase:"查看文件",elapsed:"8:38")
            Divider().padding(.top,7)
            HStack(spacing:6) {
                Image(systemName:"clock.arrow.circlepath")
                Text("历史会话")
                Spacer()
                Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold))
            }.font(.system(size:12)).foregroundStyle(.secondary).padding(.top,12)
        }.font(.system(size:13)).padding(.horizontal,17).padding(.vertical,15).frame(width:322)
        .background(Color(nsColor:.windowBackgroundColor))
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
for dark in [false,true] {
    let host = NSHostingView(rootView:PanelSample().environment(\.colorScheme,dark ? .dark : .light))
    host.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
    host.frame.size = host.fittingSize
    let w = NSWindow(contentRect:host.frame,styleMask:.borderless,backing:.buffered,defer:false)
    w.appearance = host.appearance
    w.contentView = host
    w.display()
    let b = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
    host.cacheDisplay(in:host.bounds,to:b)
    try b.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:dark ? "compact-dark.png" : "compact.png"))
    print(host.frame.size)
}
