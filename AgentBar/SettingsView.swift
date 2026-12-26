import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general = "General", stacks = "Stacks", security = "Security", help = "Help", about = "About"
    var id: Self { self }
    var symbol: String {
        switch self { case .general: "gearshape.fill"; case .stacks: "square.stack.3d.up.fill"; case .security: "lock.fill"; case .help: "questionmark"; case .about: "info.circle.fill" }
    }
    var color: Color {
        switch self { case .general: .gray; case .stacks: .blue; case .security: .orange; case .help: .green; case .about: .indigo }
    }
}

struct SettingsView: View {
    let model: SettingsModel
    @State private var pane: SettingsPane? = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $pane) { p in
                Label {
                    Text(p.rawValue)
                } icon: {
                    Image(systemName: p.symbol).font(.caption).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(p.color.gradient, in: .rect(cornerRadius: 6))
                }
                .padding(.vertical, 2)
            }
            .navigationSplitViewColumnWidth(180)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: GeneralPane(model: model)
                case .stacks: StacksPane(model: model)
                case .security: SecurityPane(model: model)
                case .help: HelpPane(model: model)
                case .about: AboutPane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle((pane ?? .general).rawValue)
        }
        .frame(minWidth: 680, minHeight: 460)
    }
}

struct GeneralPane: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.state.opensAtLogin }, set: { model.ask(.login, on: $0) }))
                    .id(model.state.refusals)
                if !model.state.loginProblem.isEmpty { Text(model.state.loginProblem).font(.callout).foregroundStyle(.secondary) }
            }
            Section("Appearance") {
                Picker("Look", selection: $model.look) {
                    Text("Match System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                }
                Toggle("Show AgentBar in the Dock", isOn: $model.dockIcon)
                Toggle("Show each stack’s name on its bar", isOn: $model.showNames)
            }
            Section {
                Toggle("Switch apps with ⌃⌥⌘ and a number", isOn: $model.shortcuts)
            } header: {
                Text("Keyboard")
            } footer: {
                Text("⌃⌥⌘1 shows the first app in the stack you used last, ⌃⌥⌘2 the second, and so on.")
            }
        }
    }
}

struct StacksPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            ForEach(model.state.stacks) { StackSection(model: model, row: $0) }
            Section {
                Button("New Stack…", systemImage: "plus") { model.ask(.new) }
            } footer: {
                Text("Drag any window onto a stack’s bar to add it. Hold ⌘ and drag one bar onto another to swap them.")
            }
        }
    }
}

struct StackSection: View {
    let model: SettingsModel
    let row: SettingsState.Stack

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { row.isOn }, set: { model.ask(.toggle, id: row.id, on: $0) })) {
                Text("Show this stack")
                if row.isLocked { Text("Locked") } else if row.isMinimized { Text("Minimized") }
            }
            .id(model.state.refusals)  // redraw it when the PIN was refused
            ForEach(row.apps) { app in
                LabeledContent {
                    Button(app.locks ? "Stop Locking" : "Lock", systemImage: app.locks ? "lock.fill" : "lock.open") { model.ask(.lock, id: app.id, on: !app.locks) }
                        .labelStyle(.iconOnly).foregroundStyle(app.locks ? .orange : .secondary)
                        .help(app.locks ? "Stop locking this window" : "Lock this window")
                    Button("Remove from Stack", systemImage: "minus.circle") { model.ask(.remove, id: app.id) }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary).help("Remove from this stack")
                } label: {
                    Label {
                        Text(app.name)
                        Text(app.isOpen ? "Open" : "Closed").font(.caption).foregroundStyle(.secondary)
                    } icon: {
                        Image(nsImage: model.icon(app.path)).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Button("Add App…") { model.ask(.addApp, id: row.id) }
                Spacer()
                Button("Rename…") { model.ask(.rename, id: row.id) }
                Button("Delete…", role: .destructive) { model.ask(.delete, id: row.id) }
            }
        } header: {
            Text(row.name)
        }
    }
}

struct SecurityPane: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("PIN") {
                    Button(model.state.hasPIN ? "Change PIN…" : "Set PIN…") { model.ask(.pin) }
                }
            } footer: {
                Text("Letters and numbers both work. Only a scrambled version is kept, in this Mac’s Keychain. Touch ID or your Mac password also unlocks. A lock is a privacy screen: it hides a window from people at your Mac. It doesn’t encrypt anything, and the app keeps running.")
            }
            Section {
                Toggle("Lock all stacks when this Mac locks or its screen sleeps", isOn: $model.lockWithMac).disabled(!model.state.hasPIN)
                LabeledContent("Lock everything now") { Button("Lock All") { model.ask(.lockAll) } }
            } footer: {
                Text("To lock a single window, right-click its icon on the bar. It locks again whenever you switch away from it.")
            }
        }
    }
}

struct HelpPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section("Stacks") {
                Text("Click an icon to switch apps. Drag icons to reorder them, or drag one off the bar to take its window out.")
                Text("Drag any window onto a bar to add it.")
                Text("Click a stack’s name for its menu. Swap With trades places with another stack.")
                Text("Can’t find a stack? In the menu bar, open AgentBar, choose the stack, then Move to Center.")
            }
            Section("Locking") {
                Text("Right-click an icon to lock that window, or use the lock on the bar for the whole stack.")
                Text("If AgentBar is closed without your PIN, apps with a locked window are asked to quit too.")
            }
            Section("If windows don’t line up") {
                Text("Check that AgentBar is on in System Settings › Privacy & Security › Accessibility.")
            }
            Section {
                Button("Remove AgentBar…", role: .destructive) { model.ask(.uninstall) }
            } footer: {
                Text("Puts your windows back, deletes your stacks, PIN and settings, and moves the app to the Trash.")
            }
        }
    }
}

struct AboutPane: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
            Text("AgentBar").font(.largeTitle).bold()
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")").foregroundStyle(.secondary)
            Text("Your apps, stacked and one click apart.").padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
