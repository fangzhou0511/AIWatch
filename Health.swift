import SwiftUI
import Foundation

private struct HealthRow: Identifiable {
    let id: String
    let ok: Bool
    let note: String
}

private struct HealthAudit {
    let home: URL
    let codex: URL
    let claude: URL
    let bundled: URL
    var helper: URL { home.appendingPathComponent("Library/Application Support/AIWatch/AIWatchSignal") }

    static var local: Self {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let app = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL :
            URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("AIWatch.app")
        return Self(home:home,
                    codex:env["CODEX_HOME"].map{URL(fileURLWithPath:$0)} ?? home.appendingPathComponent(".codex"),
                    claude:env["CLAUDE_CONFIG_DIR"].map{URL(fileURLWithPath:$0)} ?? home.appendingPathComponent(".claude"),
                    bundled:app.appendingPathComponent("Contents/MacOS/AIWatchSignal"))
    }

    // Inspect the declarations only. A trust entry does not prove a live host has loaded the hook.
    func config(_ isCodex: Bool) -> HealthRow {
        let provider = isCodex ? "codex" : "claude"
        let label = isCodex ? "Codex" : "Claude Code"
        let file = isCodex ? codex.appendingPathComponent("hooks.json") : claude.appendingPathComponent("settings.json")
        let missing = HealthRow(id:label,ok:false,note:"检查 \(file.lastPathComponent) 中的 AIWatchSignal 配置")
        guard let data = try? Data(contentsOf:file),
              let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let groups = root["hooks"] as? [String:Any] else { return missing }
        if root["disableAllHooks"] as? Bool == true {
            return HealthRow(id:label,ok:false,note:"钩子已关闭，请检查工具设置")
        }
        let events = ["PermissionRequest","PostToolUse","Stop"] + (isCodex ? ["Interrupt"] : ["PostToolUseFailure","PermissionDenied"])
        let keys = ["permission_request","post_tool_use","stop","interrupt"]
        let command = "'" + helper.path.replacingOccurrences(of:"'",with:"'\"'\"'") + "' " + provider
        let configText = isCodex ? (try? String(contentsOf:codex.appendingPathComponent("config.toml"),encoding:.utf8)) ?? "" : ""
        var section = "", trusted = Set<String>()
        for line in configText.split(separator:"\n") {
            let text = line.trimmingCharacters(in:.whitespaces)
            if text.hasPrefix("[") { section = text }
            if section == "[features]" && text.replacingOccurrences(of:" ",with:"").split(separator:"#").first == "hooks=false" {
                return HealthRow(id:label,ok:false,note:"请检查 config.toml 中的 hooks 开关")
            }
            if text.hasPrefix("trusted_hash"), let value = text.split(separator:"=",maxSplits:1).last,
               value.trimmingCharacters(in:.whitespaces).count > 2, text.contains("=") { trusted.insert(section) }
        }
        var matches = 0, trust = 0
        for (index,event) in events.enumerated() {
            let list = groups[event] as? [[String:Any]] ?? []
            var linked = false, approved = false
            for (i,group) in list.enumerated() {
                guard let actions = group["hooks"] as? [[String:Any]] else { continue }
                for (j,action) in actions.enumerated() {
                    guard action["type"] as? String == "command", action["command"] as? String == command else { continue }
                    linked = true
                    if isCodex && trusted.contains("[hooks.state.\"\(file.path):\(keys[index]):\(i):\(j)\"]") { approved = true }
                }
            }
            if linked { matches += 1 }
            if approved { trust += 1 }
        }
        if matches != events.count {
            return HealthRow(id:label,ok:false,note:"已识别 \(matches)/\(events.count) 项，请检查 \(file.lastPathComponent)")
        }
        if isCodex && trust != events.count {
            return HealthRow(id:label,ok:false,note:"信任记录 \(trust)/4，请在 /hooks 中核对")
        }
        return HealthRow(id:label,ok:true,note:isCodex ? "4 项配置均有信任记录" : "已识别 5 项提醒配置")
    }

    func rows() -> [HealthRow] {
        let fm = FileManager.default
        let executable = fm.isExecutableFile(atPath:helper.path) && fm.isExecutableFile(atPath:bundled.path)
        let same = executable && fm.contentsEqual(atPath:helper.path,andPath:bundled.path)
        let dir = helper.deletingLastPathComponent().appendingPathComponent("Waiting")
        let writable = fm.isWritableFile(atPath:dir.path)
        let note = !executable ? "请检查 AIWatchSignal 是否已安装并可执行" :
            !same ? "程序版本不一致，请核对已安装的信号程序" :
            !writable ? "请检查 Waiting 目录的写入权限" : "程序版本一致，信号目录可写"
        return [config(true), config(false), HealthRow(id:"信号程序",ok:same && writable,note:note)]
    }

    // Never execute the command string read from user settings. Give the bundled
    // helper a temporary home and a unique ID that cannot match a real session.
    func probe() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:temp) }
        let dir = temp.appendingPathComponent("Library/Application Support/AIWatch/Waiting")
        for provider in ["codex","claude"] {
            let id = UUID().uuidString.lowercased()
            var s = Session(id:id,claude:provider == "claude")
            s.start = Date().addingTimeInterval(-10)
            s.status = "进行中"
            for event in ["PermissionRequest","PostToolUse"] {
                let process = Process(), input = Pipe(), output = Pipe()
                process.executableURL = bundled
                process.environment = ["HOME":temp.path,"CFFIXED_USER_HOME":temp.path]
                process.arguments = [provider]
                process.standardInput = input
                process.standardOutput = output
                try process.run()
                let packet = try JSONSerialization.data(withJSONObject:["session_id":id,"hook_event_name":event])
                try input.fileHandleForWriting.write(contentsOf:packet)
                try input.fileHandleForWriting.close()
                process.waitUntilExit()
                let result = Approval.pending([s],directory:dir,now:Date().addingTimeInterval(Approval.confirmationDelay+1))
                guard process.terminationStatus == 0, output.fileHandleForReading.readDataToEndOfFile().isEmpty,
                      (result.first?.waiting != nil) == (event == "PermissionRequest") else {
                    throw CocoaError(.fileReadUnknown)
                }
            }
        }
    }
}

struct HealthView: View {
    let back: () -> Void
    @State private var rows = HealthAudit.local.rows()
    @State private var testing = false
    @State private var passed: Bool?
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Button(action:back) { Image(systemName:"chevron.left").fontWeight(.semibold) }
                    .buttonStyle(.plain).help("返回")
                Text("授权提醒检查").font(.system(size:15,weight:.semibold))
                Spacer()
                Button {
                    rows = HealthAudit.local.rows()
                    passed = nil
                } label:{ Image(systemName:"arrow.clockwise") }.buttonStyle(.plain).help("重新检查").disabled(testing)
            }
            ForEach(rows) { row in
                HStack(alignment:.top,spacing:10) {
                    Image(systemName:row.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(row.ok ? Color.green : Color.orange).frame(width:16)
                    VStack(alignment:.leading,spacing:3) {
                        Text(row.id).fontWeight(.medium)
                        Text(row.note).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
            }
            Divider()
            HStack {
                if testing { ProgressView().controlSize(.small) }
                else if let passed {
                    Text(passed ? "模拟收发通过" : "自检失败，请检查信号程序").font(.system(size:12))
                        .foregroundStyle(passed ? Color.secondary : Color.orange)
                } else { Text("本地信号收发").foregroundStyle(.secondary) }
                Spacer()
                Button(testing ? "检测中" : "运行自检") {
                    testing = true
                    let audit = HealthAudit.local
                    Task {
                        let result = await Task.detached(priority:.utility) { (try? audit.probe()) != nil }.value
                        rows = audit.rows()
                        passed = result
                        testing = false
                    }
                }.disabled(testing)
            }
            Text("Codex 自动审核时不提醒。授权请求持续 \(Int(Approval.confirmationDelay)) 秒后提醒，同一会话每分钟最多弹出一次。自检仅模拟本地信号。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(18).frame(width:322)
    }
}

func checkHealth() throws {
    let live = HealthAudit.local
    for row in live.rows() { print(row.id,row.ok ? "OK" : "检查",row.note) }
    try live.probe()
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:temp,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:temp) }
    let test = HealthAudit(home:temp,codex:temp,claude:temp,bundled:live.bundled)
    precondition(test.rows().allSatisfy{!$0.ok})
    let file = temp.appendingPathComponent("hooks.json")
    let events = ["PermissionRequest","PostToolUse","Stop","Interrupt"]
    let action = ["type":"command","command":"'\(test.helper.path)' codex"]
    let hooks = Dictionary(uniqueKeysWithValues:events.map{($0,[["hooks":[action]]])})
    try JSONSerialization.data(withJSONObject:["hooks":hooks]).write(to:file)
    precondition(!test.config(true).ok)
    let trust = ["permission_request","post_tool_use","stop","interrupt"].map{
        "[hooks.state.\"\(file.path):\($0):0:0\"]\ntrusted_hash = \"fixture\""
    }.joined(separator:"\n")
    try trust.write(to:temp.appendingPathComponent("config.toml"),atomically:true,encoding:.utf8)
    precondition(test.config(true).ok)
    try Data("{}".utf8).write(to:file)
    precondition(!test.config(true).ok)
    print("Hook configuration, missing trust and isolated two-provider signal checks passed")
}

// Safe for periodic checks. The helper is launched only by an explicit self-test.
func healthNeedsAttention() -> Bool {
    HealthAudit.local.rows().contains { !$0.ok }
}
