import SwiftUI

enum PanelPage: String, Codable { case home, trends, health, inbox }

struct RenameTarget {
    let session:Session
    let project:Bool
    var original:String { project ? session.projectName : session.title }
    func save(_ text:String, to prefs:ProjectPreferences) {
        let value = text == original ? "" : text
        if project { prefs.renameProject(session,to:value) }
        else { prefs.rename(session,to:value) }
    }
}

struct RenameView:View {
    let target:RenameTarget
    @ObservedObject var prefs:ProjectPreferences
    let close:()->Void
    @State private var text = ""
    @FocusState private var focus:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(target.project ? "重命名项目" : "重命名会话").font(.system(size:15,weight:.semibold))
                Spacer()
                Button("取消",action:close).buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            TextField("显示名称",text:$text).textFieldStyle(.roundedBorder).focused($focus)
            Text("只更改 AI Watch 中的名称。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("恢复原名") { target.save("",to:prefs); close() }.buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                Button("保存") { target.save(text,to:prefs); close() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(18).frame(width:322)
        .onAppear {
            text = target.project ? prefs.name(target.session) : prefs.title(target.session)
            NSApp.activate(ignoringOtherApps:true)
            DispatchQueue.main.async { focus = true }
        }
    }
}

struct ProjectSection:Identifiable {
    let id:String
    var rows:[Session]
    static func sections(_ list:[Session],grouped:Bool,prefs:ProjectPreferences) -> [ProjectSection] {
        var seen = Set<String>()
        let sorted = list.filter{prefs.isPinned($0)} + list.filter{!prefs.isPinned($0)}
        if !grouped { return [ProjectSection(id:"",rows:sorted)] }
        let lookup = Dictionary(grouping:sorted,by:\.projectKey)
        return sorted.compactMap { s in
            guard seen.insert(s.projectKey).inserted else { return nil }
            return ProjectSection(id:s.projectKey,rows:lookup[s.projectKey] ?? [])
        }
    }
}

struct ProjectList:View {
    @ObservedObject var prefs:ProjectPreferences
    let list:[Session]
    let focused:String?
    let grouped:Bool
    let expand:(Session)->Void
    let rename:(RenameTarget)->Void
    @State private var collapsed = Set<String>()
    @State private var hovered:String?
    @ViewBuilder func header(_ group:ProjectSection,_ first:Session) -> some View {
        let folded = collapsed.contains(group.id)
        HStack(spacing:6) {
            Button {
                if folded { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
            } label:{
                HStack(spacing:6) {
                    Image(systemName:folded ? "chevron.right" : "chevron.down").font(.system(size:9,weight:.bold)).frame(width:9)
                    Text(prefs.name(first)).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    if group.rows.count > 1 { Text("\(group.rows.count)").monospacedDigit() }
                    Spacer(minLength:1)
                    if folded && group.rows.contains(where:{$0.notice != nil}) { Image(systemName:"bell.fill").foregroundStyle(.orange) }
                }.contentShape(Rectangle())
            }.help(first.projectPath.isEmpty ? prefs.name(first) : first.projectPath)
            Button { rename(RenameTarget(session:first,project:true)) } label:{
                Image(systemName:"pencil").frame(width:18,height:19).contentShape(Rectangle())
            }.opacity(hovered == group.id ? 1 : 0).help("重命名项目").accessibilityLabel("重命名项目")
        }.foregroundStyle(.secondary).buttonStyle(.plain).font(.system(size:11))
        .padding(.horizontal,7).padding(.top,3)
        .onHover { inside in if inside { hovered = group.id } else if hovered == group.id { hovered = nil } }
        .contextMenu { Button("重命名项目…") { rename(RenameTarget(session:first,project:true)) } }
    }
    var body:some View {
        let groups = ProjectSection.sections(list,grouped:grouped,prefs:prefs)
        let multiple = Set(list.map(\.source)).count > 1
        let rows = VStack(alignment:.leading,spacing:0) {
            ForEach(groups) { group in
                let hasHeader = grouped && group.rows.count > 1
                if hasHeader,let first = group.rows.first { header(group,first) }
                if !hasHeader || !collapsed.contains(group.id) {
                    ForEach(group.rows) { s in
                        SessionRow(s:s,multiple:multiple,showProject:!hasHeader,expanded:focused == s.id,prefs:prefs,
                            rename:{ rename(RenameTarget(session:s,project:false)) },
                            action:{ expand(s) })
                        .contextMenu {
                            Button(prefs.isPinned(s) ? "取消置顶" : "置顶会话") { prefs.togglePin(s) }
                            Button("重命名会话…") { rename(RenameTarget(session:s,project:false)) }
                            Button("重命名项目…") { rename(RenameTarget(session:s,project:true)) }
                        }
                    }
                }
            }
        }
        let visibleGroups = grouped ? groups.filter{$0.rows.count > 1} : []
        let visibleCount = list.count - visibleGroups.filter{collapsed.contains($0.id)}.reduce(0){ $0 + $1.rows.count }
        let height = visibleCount*47 + visibleGroups.count*22
        Group {
            if height > 312 || (focused != nil && height > 220) {
                ScrollView { rows }.frame(height:312)
            } else { rows }
        }.padding(.horizontal,-6)
    }
}
