import SwiftUI
import AppKit
import ServiceManagement

private protocol LoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginService {}

private final class LoginState: ObservableObject {
    private let service: LoginService
    @Published private(set) var status: SMAppService.Status

    init(_ service: LoginService) {
        self.service = service
        self.status = service.status
    }

    func refresh() {
        let current = service.status
        if current != status { status = current }
    }

    // Called only by a user gesture. Reads and app launches never register a login item.
    func setEnabled(_ wanted: Bool) throws {
        refresh()
        defer { refresh() }
        switch (wanted, status) {
        case (true, .notRegistered), (true, .notFound): try service.register()
        case (false, .enabled), (false, .requiresApproval): try service.unregister()
        default: break
        }
    }
}

struct LoginItemControls: View {
    @StateObject private var state = LoginState(SMAppService.mainApp)

    var body: some View {
        Group {
            Toggle("登录时启动", isOn: Binding(get: { state.status == .enabled }, set: change))
            if state.status == .requiresApproval {
                Button("在系统设置中批准…") { SMAppService.openSystemSettingsLoginItems() }
                Button("取消待批准的登录项") { change(false) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didShowNotification)) { _ in
            state.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refresh()
        }
    }

    private func change(_ enabled: Bool) {
        do {
            try state.setEnabled(enabled)
            if enabled && state.status == .requiresApproval {
                explain("登录项需要批准", "请在系统设置的“登录项与扩展”中允许 AI Watch。")
            } else if enabled != (state.status == .enabled) {
                explain("登录项未更改", "请在系统设置中检查 AI Watch 的登录项状态。")
            }
        } catch {
            explain("无法更改登录项", error.localizedDescription)
        }
    }

    private func explain(_ title: String, _ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "关闭")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}

func checkLoginItem() {
    final class Mock: LoginService {
        var status = SMAppService.Status.notRegistered
        var pending = false, denied = false
        var writes: [Bool] = []
        func register() throws {
            writes.append(true)
            if denied { throw CocoaError(.fileWriteNoPermission) }
            status = pending ? .requiresApproval : .enabled
        }
        func unregister() throws {
            writes.append(false)
            if denied { throw CocoaError(.fileWriteNoPermission) }
            status = .notRegistered
        }
    }
    let mock = Mock(), state = LoginState(mock)
    state.refresh()
    precondition(mock.writes.isEmpty && state.status == .notRegistered)
    do {
        try state.setEnabled(true)
        try state.setEnabled(true)
        precondition(mock.writes == [true] && state.status == .enabled)
        mock.denied = true
        do { try state.setEnabled(false); preconditionFailure() } catch {}
        precondition(state.status == .enabled)
        mock.denied = false
        try state.setEnabled(false)
        precondition(state.status == .notRegistered)
        mock.denied = true
        do { try state.setEnabled(true); preconditionFailure() } catch {}
        precondition(state.status == .notRegistered)
        mock.denied = false
        mock.status = .notFound
        state.refresh()
        precondition(mock.writes == [true,false,false,true] && state.status == .notFound)
        try state.setEnabled(true)
        precondition(mock.writes.last == true && state.status == .enabled)
        try state.setEnabled(false)
        mock.pending = true
        try state.setEnabled(true)
        precondition(state.status == .requiresApproval)
        let pendingWrites = mock.writes
        try state.setEnabled(true)
        precondition(mock.writes == pendingWrites)
        try state.setEnabled(false)
        precondition(mock.writes.last == false && state.status == .notRegistered)
        let previousWrites = mock.writes
        mock.status = .enabled
        state.refresh()
        precondition(state.status == .enabled && mock.writes == previousWrites)
    } catch { preconditionFailure("Unexpected mock login-item error") }
    print("Login at launch: opt-in, disable, denial, pending approval and refresh passed (mock)")
    if Bundle.main.bundleIdentifier == "local.jeochen.AIWatch" {
        let before = SMAppService.mainApp.status
        let readOnly = LoginState(SMAppService.mainApp)
        readOnly.refresh()
        precondition(readOnly.status == before && SMAppService.mainApp.status == before)
        let state:String
        switch before {
        case .enabled: state = "enabled"
        case .requiresApproval: state = "awaiting approval"
        case .notRegistered: state = "off (not registered)"
        case .notFound: state = "off (no service found)"
        @unknown default: state = "unknown"
        }
        print("Login item (read only):", state, "raw", before.rawValue)
    }
}
