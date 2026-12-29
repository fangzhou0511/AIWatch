import Foundation

struct QuotaSample {
    let time:Date
    let limit:Limit
}

struct Forecast: Codable {
    let label:String
    let detail:String
    static func estimate(_ limit:Limit, sessions:[Session], now:Date = Date()) -> Forecast {
        let unknown = Forecast(label:"估算中",detail:"需要同一周期内至少 10 分钟的活跃记录和 2 个百分点的消耗。")
        guard let reset = limit.reset, reset > now else { return Forecast(label:"待更新",detail:"等待新的额度记录") }
        if limit.left == 0 { return Forecast(label:"已用完",detail:"等待额度重置") }
        let samples = sessions.flatMap(\.samples).filter {
            $0.limit.reset == reset && $0.limit.minutes == limit.minutes &&
            $0.time <= now && now.timeIntervalSince($0.time) < 86400
        }.sorted{$0.time > $1.time}
        guard let latest = samples.first else { return unknown }
        guard now.timeIntervalSince(latest.time) < 1800 else {
            return Forecast(label:"待更新",detail:"最近半小时没有新的额度记录")
        }
        var elapsed = 0.0, spent = 0.0
        var recent = latest
        for old in samples.dropFirst() {
            let dt = recent.time.timeIntervalSince(old.time)
            // Sum signed differences so small out-of-order account readings cancel.
            if dt > 900 || old.limit.left < recent.limit.left - 2 {
                if elapsed >= 600 && spent >= 2 { break }
            } else if dt > 0 {
                spent += old.limit.left - recent.limit.left
                elapsed += dt
            }
            recent = old
            if elapsed >= 3600 { break }
        }
        guard elapsed >= 600, spent >= 2 else { return unknown }
        let seconds = limit.left * elapsed / spent
        let minutes = max(1,Int((seconds/60).rounded()))
        let duration = minutes < 60 ? "\(minutes) 分钟" : "\(minutes/60) 小时"+(minutes%60 == 0 ? "" : " \(minutes%60) 分")
        let label = seconds >= reset.timeIntervalSince(now) ? "预计可用至重置" : "约可用 "+duration
        return Forecast(label:label,detail:String(format:"按过去 24 小时内最近 %.0f 分钟活跃记录估算，平均每小时消耗 %.1f%%。持续以此速度使用时有效。",elapsed/60,spent*3600/elapsed))
    }
}

enum Attention:Int,CaseIterable,Codable {
    case approval, reply, failed, disconnected, stalled, criticalContext, lowContext
    var title:String {
        switch self {
        case .approval:return "待授权"
        case .reply:return "待回复"
        case .failed:return "任务失败"
        case .disconnected:return "连接中断"
        case .stalled:return "暂无进展"
        case .criticalContext:return "上下文告急"
        case .lowContext:return "上下文偏低"
        }
    }
    var symbol:String {
        switch self {
        case .approval:return "hand.raised.fill"
        case .reply:return "bubble.left.fill"
        case .failed:return "exclamationmark.triangle.fill"
        case .disconnected:return "wifi.exclamationmark"
        case .stalled:return "clock.badge.exclamationmark"
        case .criticalContext,.lowContext:return "gauge.with.dots.needle.0percent"
        }
    }
    var subtitle:String {
        switch self {
        case .approval:return "打开会话查看请求"
        case .reply:return "打开会话回答问题"
        case .stalled:return "10 分钟没有新记录，点击查看"
        case .criticalContext:return "上下文约剩 5% 以内，建议整理交接"
        case .lowContext:return "上下文约剩 15% 以内"
        default:return "打开会话查看原因"
        }
    }
}

struct Notice:Equatable,Codable {
    let kind:Attention
    let date:Date
}

extension Session {
    func notice(at now:Date) -> Notice? {
        if let waiting { return Notice(kind:.approval,date:waiting) }
        if let question, now.timeIntervalSince(question) < 86400 { return Notice(kind:.reply,date:question) }
        if let fault, now.timeIntervalSince(fault.date) < 300 { return fault }
        if status == "进行中", now.timeIntervalSince(last) >= 600, now.timeIntervalSince(last) < 900 {
            return Notice(kind:.stalled,date:last.addingTimeInterval(600))
        }
        if status == "进行中", now.timeIntervalSince(last) < 600 { return contextWarning }
        return nil
    }
    var notice:Notice? { notice(at:Date()) }
    var displayActivity:String {
        guard status == "进行中" else { return state }
        if let n = notice, !n.kind.isContext { return n.kind.title }
        return Date().timeIntervalSince(last) > 90 ? "等待新记录" : activity
    }
    mutating func begin(_ time:Date) {
        turn = time
        status = "进行中"
        fault = nil; question = nil; questionID = nil
        activity = "分析中"
    }
    mutating func end(_ state:String, at time:Date, issue:Attention? = nil) {
        status = state; question = nil; questionID = nil
        fault = issue.map{Notice(kind:$0,date:time)}
    }
    mutating func fail(_ data:Object, at time:Date) {
        let reason = [data["message"],data["error"],data["code"],data["codex_error_info"]]
            .compactMap{$0 as? String}.joined(separator:" ").lowercased()
        if data["retryable"] as? Bool == true || reason.contains("retrying") {
            activity = "正在重试"; return
        }
        let network = ["disconnect","connection lost","network","streamconnection","连接中断"].contains{reason.contains($0)}
        let reasonType:Attention = network ? .disconnected : .failed
        end(reasonType.title,at:time,issue:reasonType)
    }
    mutating func identify(_ name:String, input:String, at time:Date, id:String?) {
        let tool = name.lowercased()
        if ["request_user_input","request_user_input_async","askuserquestion"].contains(tool) {
            question = time; questionID = id; activity = "待回复"
            return
        }
        let command = String(input.prefix(4096)).lowercased()
        func has(_ words:[String]) -> Bool { words.contains{command.contains($0)} }
        switch tool {
        case "apply_patch","edit","write","multiedit","notebookedit": activity = "修改代码"
        case "read","grep","glob","list_dir","read_file","search_files": activity = "查看文件"
        case "websearch","webfetch","web_search": activity = "查找资料"
        case "js","browser","view_image": activity = "检查界面"
        case "task","agent","spawn_agent","wait_agent": activity = "协作中"
        case "wait","sleep","write_stdin": return
        case "exec","exec_command","shell","shell_command","bash":
            if has(["pytest","swift test","npm test","cargo test","--check","xcodebuild test","go test","run test","vitest","tests/run.command"]) { activity = "运行测试" }
            else if has(["apply_patch","cat >","sed -i","write_text(",".write(",".swift <<"]) { activity = "修改代码" }
            else if has(["swiftc ","build.command","xcodebuild","cargo build","npm run build","swift build"]) { activity = "构建项目" }
            else if has(["web_run","web_search","webfetch"]) { activity = "查找资料" }
            else if has(["git diff","git status","git log"]) { activity = "检查改动" }
            else if has(["grep ","cat ","ls ","sed -n","head ","tail ","rg ","read_text("]) { activity = "查看文件" }
            else { activity = "运行工具" }
        default: activity = "运行工具"
        }
    }
    mutating func response(_ p:Object, at time:Date) {
        guard let kind = p["type"] as? String else { return }
        let id = p["call_id"] as? String
        switch kind {
        case "message":
            if p["role"] as? String == "user" {
                question = nil; questionID = nil; activity = "分析中"
            } else { activity = "整理回复" }
        case "function_call","custom_tool_call":
            identify(p["name"] as? String ?? "",input:p["input"] as? String ?? p["arguments"] as? String ?? "",at:time,id:id)
        case "custom_tool_call_output","function_call_output":
            if let id, questionID == id {
                let text = p["output"] as? String ?? ""
                let value = obj(try? JSONSerialization.jsonObject(with:Data(text.utf8)))
                if value["accepted"] as? Bool != true { question = nil; questionID = nil }
            }
            activity = "分析中"
        case "reasoning": activity = "分析中"
        default: return
        }
        last = max(last,time)
    }
}
