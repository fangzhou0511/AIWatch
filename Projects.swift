import Foundation
import Combine

// Workspaces may be reached through different symlinks in terminal and desktop tools.
struct ProjectEvidence {
    static func canonical(_ path:String) -> String {
        guard path.hasPrefix("/") else { return "" }
        return URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
            .resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }

    static func vsPath(_ workspace:URL) -> String {
        guard let data = try? Data(contentsOf:workspace.appendingPathComponent("workspace.json")),
              let settings = try? JSONSerialization.jsonObject(with:data) as? Object,
              let raw = (settings["folder"] ?? settings["workspace"]) as? String else { return "" }
        if raw.hasPrefix("/") { return canonical(raw) }
        guard let url = URL(string:raw) else { return "" }
        if url.isFileURL { return canonical(url.path) }
        // Keep remote roots separate from similarly named local folders.
        if url.scheme == "vscode-remote", url.host != nil { return url.absoluteString }
        return ""
    }

    private var completed = 0
    private var counts:[String:Int] = [:]
    private var directories:[String:String] = [:]

    // Only count literal working-directory evidence, never execute or store shell commands.
    mutating func record(_ item:Object, root:String) {
        guard item["type"] as? String == "CommandExecution", item["exit_code"] as? Int == 0,
              !root.isEmpty,root != "/" else { return }
        completed += 1
        if directories.count > 64 { return }
        var dir = root
        if let raw = item["cwd"] as? String {
            if let cached = directories[raw] { dir = cached }
            else {
                if raw.hasPrefix("/") { dir = Self.canonical(raw) }
                else if let url = URL(string:raw), url.isFileURL { dir = Self.canonical(url.path) }
                else { return }
                directories[raw] = dir
            }
        }
        if let command = item["command"] as? [String], let text = command.last, text.hasPrefix("cd "),
           let segment = text.dropFirst(3).split(whereSeparator:{ ";\n&|".contains($0) }).first {
            var path = String(segment).trimmingCharacters(in:.whitespaces)
            if path.count > 1, let quote = path.first, (quote == "'" || quote == "\""), path.last == quote {
                path.removeFirst()
                path.removeLast()
            } else if path.contains(where: { $0.isWhitespace }) { return }
            guard !path.isEmpty, path.utf8.count < 512,
                  !path.contains(where:{ "$~*?\u{60}{}[]'\"\\".contains($0) }) else { return }
            let full = path.hasPrefix("/") ? path : dir+"/"+path
            let resolved = directories[full] ?? Self.canonical(full)
            directories[full] = resolved
            dir = resolved
        }
        guard dir.hasPrefix(root+"/"),
              let child = dir.dropFirst(root.count+1).split(separator:"/").first, !child.hasPrefix(".") else { return }
        counts[root+"/"+child,default:0] += 1
    }

    var preferredPath:String? {
        guard let winner = counts.max(by:{$0.value < $1.value}),
              winner.value >= 3, winner.value*2 >= completed,
              winner.value*10 >= counts.values.reduce(0,+)*7 else { return nil }
        return winner.key
    }
}

extension Session {
    var projectKey:String {
        projectPath.isEmpty ? "unknown:"+source.rawValue : projectPath
    }
    var projectName:String {
        guard !projectPath.isEmpty else { return source.rawValue+" · 未归类" }
        if projectPath.contains("/Claude/scratch-workspaces/") { return "Claude 临时项目" }
        let name = projectPath.hasPrefix("vscode-remote:")
            ? URL(string:projectPath)?.lastPathComponent ?? "VS Code"
            : (projectPath as NSString).lastPathComponent
        return name.hasSuffix(".code-workspace") ? (name as NSString).deletingPathExtension : name
    }
}

final class ProjectPreferences:ObservableObject {
    private let defaults:UserDefaults
    private static let key = "AIWatch.projectPreferences.v1"
    @Published private var entries:[String:String]
    init(defaults:UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.dictionary(forKey:Self.key) as? [String:String] ?? [:]
    }
    func reload() {
        let saved = defaults.dictionary(forKey:Self.key) as? [String:String] ?? [:]
        if entries != saved { entries = saved }
    }
    private func sessionKey(_ s:Session) -> String { s.source.rawValue+":"+s.id }
    private func update(_ key:String, value:String) {
        let cleaned = value.components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespaces)
        entries[key] = cleaned.isEmpty ? nil : cleaned
        defaults.set(entries,forKey:Self.key)
        // The status process may reload preferences as soon as the user closes the panel.
        defaults.synchronize()
    }
    func title(_ s:Session) -> String {
        entries["title:"+sessionKey(s)] ?? (s.title.isEmpty ? String(s.id.suffix(8)) : s.title)
    }
    func name(_ s:Session) -> String { entries["project:"+s.projectKey] ?? s.projectName }
    func rename(_ s:Session,to:String) { update("title:"+sessionKey(s),value:to) }
    func renameProject(_ s:Session,to:String) { update("project:"+s.projectKey,value:to) }
    func isPinned(_ s:Session) -> Bool { entries["pin:"+sessionKey(s)] != nil }
    func togglePin(_ s:Session) { update("pin:"+sessionKey(s),value:isPinned(s) ? "" : "1") }
}

func checkProjects() throws {
    let suite = "local.aiwatch.project-tests."+UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite) }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let real = temp.appendingPathComponent("Folder A")
    let alias = temp.appendingPathComponent("Alias")
    try FileManager.default.createDirectory(at:real,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:temp) }
    try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:real)
    let workspace = temp.appendingPathComponent("workspace.json")
    try JSONSerialization.data(withJSONObject:["folder":alias.absoluteString]).write(to:workspace)
    var codex = Session(id:"session",claude:false)
    var usage:[String:Int] = [:]
    let date = "2026-12-20T01:00:00.000Z"
    codex.consume(["timestamp":date,"type":"session_meta","payload":["cwd":real.path]],usage:&usage)
    var claude = Session(id:"session",claude:true)
    claude.consume(["timestamp":date,"type":"user","cwd":alias.path],usage:&usage)
    var copilot = Session(id:"vs-session",claude:false)
    copilot.source = .copilot
    copilot.projectPath = ProjectEvidence.vsPath(temp)
    precondition(codex.projectKey == claude.projectKey && claude.projectKey == copilot.projectKey)
    let multi = temp.appendingPathComponent("Demo.code-workspace")
    try JSONSerialization.data(withJSONObject:["workspace":multi.absoluteString]).write(to:workspace)
    copilot.projectPath = ProjectEvidence.vsPath(temp)
    precondition(copilot.projectKey != codex.projectKey && copilot.projectName == "Demo")
    var evidence = ProjectEvidence()
    func count(_ dir:String) {
        evidence.record(["type":"CommandExecution","exit_code":0,"cwd":temp.absoluteString,"command":["zsh","-c","cd '"+dir+"'; pwd"]],root:ProjectEvidence.canonical(temp.path))
    }
    count("Alias"); count("Alias")
    precondition(evidence.preferredPath == nil)
    count("Alias")
    precondition(evidence.preferredPath == codex.projectPath)
    count("Other"); count("Other")
    precondition(evidence.preferredPath == nil)
    let prefs = ProjectPreferences(defaults:defaults)
    prefs.rename(codex,to:" Work ")
    prefs.renameProject(codex,to:"Shared")
    prefs.togglePin(codex)
    let reloaded = ProjectPreferences(defaults:defaults)
    precondition(reloaded.title(codex) == "Work" && reloaded.title(claude) != "Work")
    precondition(reloaded.name(claude) == "Shared" && reloaded.name(copilot) == "Demo")
    precondition(reloaded.isPinned(codex) && !reloaded.isPinned(claude))
    reloaded.renameProject(claude,to:"")
    reloaded.rename(codex,to:" ")
    reloaded.togglePin(codex)
    let clean = ProjectPreferences(defaults:defaults)
    precondition(clean.title(codex) == codex.title && clean.name(codex) == "Folder A" && !clean.isPinned(codex))
    codex.context = 900
    codex.consume(["timestamp":date,"type":"compacted"],usage:&usage)
    precondition(codex.context == 0)
    print("Project roots, grouping, aliases, pinning, reload, reset and compaction passed")
}
