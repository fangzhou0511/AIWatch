import Foundation
// Read the event envelope only. Never send a permission decision back to the host.
func handle() throws {
    let args = CommandLine.arguments
    guard args.count == 2, ["codex","claude"].contains(args[1]),
          let event = try JSONSerialization.jsonObject(with:FileHandle.standardInput.readDataToEndOfFile()) as? [String:Any],
          let raw = event["session_id"] as? String, let id = UUID(uuidString:raw),
          let kind = event["hook_event_name"] as? String else { return }
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AIWatch/Waiting")
    let file = dir.appendingPathComponent(args[1]+"-"+id.uuidString.lowercased())
    if kind == "PermissionRequest" {
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try Data().write(to:file,options:.atomic)
    } else if ["PostToolUse","Stop","Interrupt","PostToolUseFailure","PermissionDenied","UserPromptSubmit"].contains(kind) {
        try? FileManager.default.removeItem(at:file)
    }
}
try? handle()
