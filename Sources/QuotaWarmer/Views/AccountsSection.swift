import AppKit
import SwiftUI

/// Settings › Accounts: extra Claude / Codex accounts, each in its own CLI
/// home (`CLAUDE_CONFIG_DIR` / `CODEX_HOME`) so it can stay signed in next to
/// the default one.
struct AccountsSection: View {
    @EnvironmentObject var appState: AppState

    @State private var addingKind: ToolID?
    @State private var draftName = ""
    @State private var draftHome = ""
    @State private var homeEdited = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ToolID.allCases) { kind in
                DefaultAccountRow(kind: kind)
                divider
                ForEach(appState.providers.filter { $0.kind == kind && !$0.isDefault }) { tool in
                    AccountRow(tool: tool, toolState: appState.state(for: tool))
                    divider
                }
            }
            if let addingKind {
                addForm(addingKind)
            } else {
                addButtons
            }
        }
    }

    private var divider: some View {
        Divider().background(DS.C.border).padding(.leading, 36)
    }

    private var addButtons: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.badge.plus")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(DS.C.textSub)
                .frame(width: 20)
            Text("Add account")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DS.C.text)
            Spacer()
            ForEach(ToolID.allCases.filter(\.supportsExtraAccounts)) { kind in
                SmallButton(title: LocalizedStringKey(kind.shortName), systemImage: "plus") { startAdding(kind) }
            }
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.vertical, DS.Space.sm)
    }

    private func addForm(_ kind: ToolID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("New \(kind.shortName) account")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DS.C.text)
            labeledField("Name") {
                DSTextField(placeholder: "Work", text: $draftName)
                    .onChange(of: draftName) { _, name in
                        if !homeEdited { draftHome = suggestedHome(kind, name: name) }
                    }
            }
            labeledField("Folder") {
                HStack(spacing: 6) {
                    DSTextField(placeholder: "~/.\(kind.rawValue)-work", text: Binding(
                        get: { draftHome },
                        set: { draftHome = $0; homeEdited = true }
                    ))
                    SmallButton(title: "Choose…", systemImage: nil) { chooseFolder() }
                }
            }
            Text("The \(ProviderID(kind: kind).homeEnvironmentVariable) this account's CLI uses. A new folder is created; pick an existing one if you already sign in there.")
                .font(.system(size: 9.5))
                .foregroundStyle(DS.C.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if let errorText {
                Text(errorText)
                    .font(.system(size: 10))
                    .foregroundStyle(DS.C.red)
            }
            HStack(spacing: 6) {
                Spacer()
                SmallButton(title: "Cancel", systemImage: nil) { cancelAdding() }
                SmallButton(title: "Add", systemImage: nil, prominent: DS.C.accent(kind)) { commitAdd(kind) }
            }
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.vertical, DS.Space.sm + 2)
    }

    private func labeledField<Field: View>(_ label: LocalizedStringKey, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(DS.C.textSub)
                .frame(width: 42, alignment: .leading)
            field()
        }
    }

    private func suggestedHome(_ kind: ToolID, name: String) -> String {
        let existing = appState.accounts.map(\.home)
        return ProviderAccount.suggestedHome(kind: kind, name: name.isEmpty ? "work" : name, existing: existing)
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func startAdding(_ kind: ToolID) {
        addingKind = kind
        draftName = ""
        homeEdited = false
        draftHome = suggestedHome(kind, name: "")
        errorText = nil
    }

    private func cancelAdding() {
        addingKind = nil
        errorText = nil
    }

    private func commitAdd(_ kind: ToolID) {
        do {
            let tool = try appState.addAccount(kind: kind, name: draftName, home: draftHome)
            addingKind = nil
            errorText = nil
            // Signing in is the one step left; open it straight away.
            AccountLogin.openTerminal(for: tool)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.prompt = String(localized: "Use Folder")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            draftHome = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            homeEdited = true
        }
    }
}

/// A CLI's built-in account (`~/.claude`, `~/.codex`). It can be removed like
/// an added account; a removed one stays listed, dimmed, with a button that
/// brings it back.
private struct DefaultAccountRow: View {
    @EnvironmentObject var appState: AppState
    let kind: ToolID
    @State private var confirmRemove = false

    private var removed: Bool { appState.hiddenDefaults.contains(kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DS.Space.sm) {
                AccountGlyph(tool: .default(kind))
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.shortName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DS.C.text)
                    Text("\(kind.defaultHomeLabel) · default")
                        .font(.system(size: 9.5))
                        .foregroundStyle(DS.C.textMuted)
                }
                .opacity(removed ? 0.55 : 1)
                Spacer()
                if removed {
                    SmallButton(title: "Add back", systemImage: "plus") {
                        appState.restoreDefaultAccount(kind)
                    }
                } else if confirmRemove {
                    SmallButton(title: "Remove", systemImage: nil, prominent: DS.C.red) {
                        confirmRemove = false
                        appState.removeAccount(.default(kind))
                    }
                    .help("Stops watching this account. Its folder and login stay on disk.")
                } else {
                    IconButton(systemName: "trash", help: "Remove account", size: 22) {
                        confirmRemove = true
                        Task { try? await Task.sleep(nanoseconds: 4_000_000_000); confirmRemove = false }
                    }
                }
            }
            if !removed {
                WarmupModelControl(tool: .default(kind))
                AccountDisplayControls(tool: .default(kind), toolState: appState.state(for: .default(kind)))
            }
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.vertical, DS.Space.sm - 1)
    }
}

/// Picks the model one account's warm-ups use: the built-in default, a priced
/// model from the catalog bundled with the app, or a model id typed by the
/// user. The value is stored per account (`AppSettings.Key.warmupModel`) and
/// read by `WarmupRunner`, which validates it again before building a command.
private struct WarmupModelControl: View {
    let tool: ProviderID
    @AppStorage private var stored: String
    @State private var editingCustom = false
    @State private var draft = ""
    @State private var invalid = false

    init(tool: ProviderID) {
        self.tool = tool
        _stored = AppStorage(wrappedValue: "", AppSettings.Key.warmupModel(tool.storageKey))
    }

    /// Catalog models as `--model` values, cheapest input price first.
    private struct Choice: Identifiable {
        let model: String
        let label: String
        var id: String { model }
    }

    private var choices: [Choice] {
        let models = ModelCatalogStore.shared(for: tool.kind).catalog?.models ?? []
        return models.sorted { $0.input < $1.input }.compactMap { entry -> Choice? in
            let model = tool.kind == .claude ? "claude-\(entry.id)" : entry.id
            guard ModelCatalog.isSafeWarmupModel(model) else { return nil }
            return Choice(
                model: model,
                label: "\(entry.name ?? entry.id) · \(Self.price(entry.input)) / \(Self.price(entry.output))"
            )
        }
    }

    private static func price(_ value: Double) -> String {
        String(format: "$%g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Spacer().frame(width: 28)
                Text("Warm-up model")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DS.C.textSub)
                Spacer(minLength: 4)
                Menu {
                    Button { select("") } label: { Text("Default (\(tool.kind.defaultWarmupModel))") }
                    Divider()
                    ForEach(choices) { choice in
                        Button(choice.label) { select(choice.model) }
                    }
                    Divider()
                    Button("Custom…") {
                        draft = stored
                        invalid = false
                        editingCustom = true
                    }
                } label: {
                    if stored.isEmpty {
                        Text("Default (\(tool.kind.defaultWarmupModel))")
                    } else {
                        Text(verbatim: stored)
                    }
                }
                .font(.system(size: 10.5))
                .fixedSize()
                .help("Model used for this account's warm-ups. Prices are USD per million tokens, input / output. If the CLI rejects the model, the default is used and History says so.")
            }
            if editingCustom {
                HStack(spacing: 6) {
                    Spacer().frame(width: 28)
                    DSTextField(placeholder: "Model id", text: $draft, onSubmit: commitCustom)
                    SmallButton(title: "Save", systemImage: nil) { commitCustom() }
                    SmallButton(title: "Cancel", systemImage: nil) { editingCustom = false }
                }
                if invalid {
                    Text("Use lowercase letters, digits, dots and dashes.")
                        .font(.system(size: 10))
                        .foregroundStyle(DS.C.red)
                        .padding(.leading, 34)
                }
            }
        }
    }

    private func select(_ model: String) {
        stored = model
        editingCustom = false
    }

    private func commitCustom() {
        let model = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.isEmpty || ModelCatalog.isSafeWarmupModel(model) else {
            invalid = true
            return
        }
        select(model)
    }
}

/// How one account shows on the overview and in the menu bar: percent left
/// or used, and whether its quota is pinned to the menu bar. Moved here from
/// the overview header so that header keeps only mode / warm / refresh.
private struct AccountDisplayControls: View {
    @EnvironmentObject var appState: AppState
    let tool: ProviderID
    @ObservedObject var toolState: ToolState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Spacer().frame(width: 28)
                Text("Percent shown")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DS.C.textSub)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    option("Left", selected: toolState.displayMode == .remaining)
                    option("Used", selected: toolState.displayMode == .used)
                }
                .padding(2)
                .background(DS.C.surfaceHigh, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Percent shown"))
            }
            HStack(spacing: 6) {
                Spacer().frame(width: 28)
                Text("Show in menu bar")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DS.C.textSub)
                Spacer(minLength: 4)
                Toggle(isOn: Binding(
                    get: { toolState.menuBarVisible },
                    set: { appState.setMenuBarVisible(tool, $0) }
                )) { Text("Show in menu bar") }
                .labelsHidden()
                .toggleStyle(.switch).scaleEffect(0.65).tint(DS.C.green)
                .frame(height: 18)
            }
        }
    }

    private func option(_ label: LocalizedStringKey, selected: Bool) -> some View {
        Button(action: { if !selected { appState.toggleDisplayMode(for: tool) } }) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(
                    selected ? DS.C.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(selected ? DS.C.border : Color.clear, lineWidth: 1)
                )
                .foregroundStyle(selected ? DS.C.text : DS.C.textMuted)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One added account: name, folder, sign-in state and actions.
private struct AccountRow: View {
    @EnvironmentObject var appState: AppState
    let tool: ProviderID
    @ObservedObject var toolState: ToolState

    @State private var renaming = false
    @State private var draftName = ""
    @State private var confirmRemove = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DS.Space.sm) {
                AccountGlyph(tool: tool)
                VStack(alignment: .leading, spacing: 1) {
                    if renaming {
                        DSTextField(placeholder: "Name", text: $draftName, onSubmit: commitRename)
                    } else {
                        Text(tool.shortName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(DS.C.text)
                            .lineLimit(1)
                    }
                    Text(displayHome)
                        .font(.system(size: 9.5))
                        .foregroundStyle(DS.C.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(tool.home ?? "")
                }
                Spacer(minLength: 4)
                statusBadge
            }
            HStack(spacing: 6) {
                Spacer().frame(width: 28)
                if needsSignIn {
                    SmallButton(title: "Sign in", systemImage: "terminal", prominent: DS.C.accent(tool)) {
                        AccountLogin.openTerminal(for: tool)
                    }
                    .help(tool.loginCommand)
                }
                SmallButton(title: copied ? "Copied" : "Copy command", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AccountLogin.cliAlias(for: tool), forType: .string)
                    copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                }
                .help("Copies a shell alias that runs \(tool.kind.cliName) as this account:\n\(AccountLogin.cliAlias(for: tool))")
                Spacer()
                if renaming {
                    SmallButton(title: "Save", systemImage: nil) { commitRename() }
                } else {
                    IconButton(systemName: "pencil", help: "Rename", size: 22) {
                        draftName = tool.name
                        renaming = true
                    }
                }
                if confirmRemove {
                    SmallButton(title: "Remove", systemImage: nil, prominent: DS.C.red) {
                        appState.removeAccount(tool)
                    }
                    .help("Stops watching this account. Its folder and login stay on disk.")
                } else {
                    IconButton(systemName: "trash", help: "Remove account", size: 22) {
                        confirmRemove = true
                        Task { try? await Task.sleep(nanoseconds: 4_000_000_000); confirmRemove = false }
                    }
                }
            }
            WarmupModelControl(tool: tool)
            AccountDisplayControls(tool: tool, toolState: toolState)
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.vertical, DS.Space.sm)
    }

    private var displayHome: String {
        (tool.home ?? "").replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private var needsSignIn: Bool {
        toolState.authStatus == .missing || toolState.authStatus == .failed
            || toolState.sourceHealth == .authFailure
            || (toolState.quotaSnapshot == nil && !toolState.isFetchingQuota)
    }

    private var statusBadge: some View {
        let (text, color): (LocalizedStringKey, Color) = {
            if toolState.isFetchingQuota { return ("Checking", DS.C.textMuted) }
            if toolState.quotaSnapshot != nil, toolState.sourceHealth == .healthy { return ("Signed in", DS.C.green) }
            if needsSignIn { return ("Not signed in", DS.C.yellow) }
            return ("Stale", DS.C.yellow)
        }()
        return StatusBadge(text: text, color: color)
    }

    private func commitRename() {
        appState.renameAccount(tool, to: draftName)
        renaming = false
    }
}

/// Provider glyph with the account's initial badge.
private struct AccountGlyph: View {
    let tool: ProviderID

    var body: some View {
        Image(tool.kind.glyphAssetName)
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .frame(width: 15, height: 15)
            .foregroundStyle(DS.C.textSub)
            .overlay(alignment: .bottomTrailing) {
                if let badge = tool.badge {
                    AccountBadge(text: badge, color: DS.C.accent(tool))
                        .scaleEffect(0.85)
                        .offset(x: 6, y: 5)
                }
            }
            .frame(width: 20)
    }
}

/// Opens Terminal on a one-off script that signs an account in.
enum AccountLogin {
    /// `alias claude-work="CLAUDE_CONFIG_DIR='…' claude"` for everyday use.
    static func cliAlias(for tool: ProviderID) -> String {
        let cli = tool.kind.cliName
        let slug = ProviderAccount.slugified(tool.name)
        let name = "\(cli)-\(slug.isEmpty ? tool.accountID : slug)"
        guard let home = tool.home else { return cli }
        return "alias \(name)=\"\(tool.homeEnvironmentVariable)=\(ProviderID.shellQuoted(home)) \(cli)\""
    }

    static func openTerminal(for tool: ProviderID) {
        let script = """
        #!/bin/zsh -l
        clear
        echo "\(String(localized: "Quota Warmer+ — sign in \(tool.displayName)"))"
        echo "\(String(localized: "Log in with the account you want Quota Warmer+ to watch here."))"
        echo
        \(tool.loginCommand)
        echo
        echo "\(String(localized: "Done. Quota Warmer+ will pick this account up on its next check (or press Refresh)."))"
        echo "\(String(localized: "To use this account yourself, add to ~/.zshrc:"))"
        echo
        echo \(ProviderID.shellQuoted("  " + cliAlias(for: tool)))
        echo
        """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaWarmerLogin", isDirectory: true)
        let url = dir.appendingPathComponent("signin-\(tool.storageKey).command")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            DiagnosticLogger.append("account_login_script_failed account=\(tool.storageKey)")
        }
    }
}

/// Compact capsule button used in the Accounts section.
struct SmallButton: View {
    let title: LocalizedStringKey
    let systemImage: String?
    var prominent: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 9, weight: .semibold))
                }
                Text(title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .foregroundStyle(prominent == nil ? DS.C.textSub : DS.C.onAccent)
            .background(prominent ?? DS.C.surfaceHigh, in: Capsule())
            .overlay(Capsule().stroke(prominent == nil ? DS.C.border : .clear, lineWidth: 1))
            .fixedSize()
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// Plain single-line text field in the DS look (see `WakeTimeField` for why
/// AppKit-styled fields are avoided in this scaled panel).
struct DSTextField: View {
    let placeholder: LocalizedStringKey
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(DS.C.text)
            .focused($focused)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(DS.C.surfaceHigh, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(focused ? DS.C.blue.opacity(0.6) : DS.C.border, lineWidth: 1)
            )
            .onSubmit(onSubmit)
    }
}

struct WarmGroupsView: View {
    let providers: [ProviderID]
    let enabled: Set<ProviderID>
    @State var groups = AppSettings.shared.warmGroups

    private var available: [ProviderID] {
        WarmGroup.ungrouped(providers, groups: groups)
    }

    private var creationHint: LocalizedStringKey? {
        switch WarmGroup.creationBlock(available: available, groups: groups) {
        case .noAccounts: return "All accounts are grouped. Remove an account from a group to start another."
        case .emptyGroup: return "Add an account to the empty group or delete it first."
        case nil: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose accounts in warm-up order. Only Auto-warm accounts participate. Manual use always takes priority.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach($groups) { $group in
                Divider()
                WarmGroupEditor(group: $group, providers: providers, enabled: enabled, available: available) {
                    let id = group.id
                    groups.removeAll { $0.id == id }
                }
            }
            Button {
                let members = available.count == 1 ? available.map(\.storageKey) : []
                groups.append(WarmGroup(members: members))
            } label: {
                Label("New warm-up group", systemImage: "plus")
            }
            .disabled(creationHint != nil)
            if let creationHint {
                Text(creationHint)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .font(.system(size: 12))
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: groups) { _, value in AppSettings.shared.warmGroups = value }
        .onChange(of: providers) { _, _ in groups = AppSettings.shared.warmGroups }
    }
}

private struct WarmGroupEditor: View {
    @Binding var group: WarmGroup
    let providers: [ProviderID]
    let enabled: Set<ProviderID>
    let available: [ProviderID]
    let remove: () -> Void
    @State private var suggestion: [Int]?
    @State private var loading = false

    private var active: [ProviderID] { group.active(providers.filter(enabled.contains)) }
    private var offsets: [Int] {
        group.offsets(for: active, duration: AppSettings.shared.windowDuration, optimized: suggestion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Spacing", selection: $group.mode) {
                    Text("Off").tag(WarmGroup.Mode.off)
                    Text("Even").tag(WarmGroup.Mode.even)
                    Text("Optimize").tag(WarmGroup.Mode.optimize)
                    Text("Custom").tag(WarmGroup.Mode.custom)
                }.pickerStyle(.segmented).labelsHidden()
                Button(action: remove) {
                    Image(systemName: "trash")
                }.accessibilityLabel("Remove group")
            }
            ForEach(group.members, id: \.self) { key in
                if let provider = providers.first(where: { $0.storageKey == key }) {
                    member(provider)
                }
            }
            if !available.isEmpty {
                Menu("Add to group") {
                    ForEach(available) { account in
                        Button(account.shortName) { group.members.append(account.storageKey) }
                    }
                }.fixedSize()
            }
            if group.mode != .off && active.count < 2 {
                Text("Spacing starts when two accounts in this group have Auto-warm enabled.")
                    .foregroundStyle(.secondary)
            } else if group.mode == .optimize {
                if loading {
                    Text("Reading history…")
                } else if suggestion == nil {
                    Text("Using even spacing until each account has 3 usable windows in 28 days.")
                } else {
                    Text("Based on time to 95% usage over the last 28 days.")
                }
            }
        }
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: group.mode == .optimize ? active : []) {
            suggestion = nil
            loading = false
            guard group.mode == .optimize, active.count >= 2 else { return }
            loading = true
            let result = await WarmGroup.optimize(active, now: Date())
            guard !Task.isCancelled else { return }
            suggestion = result
            loading = false
        }
    }

    private func member(_ account: ProviderID) -> some View {
        HStack {
            Text(verbatim: account.shortName).lineLimit(1)
            Spacer()
            if let index = active.firstIndex(of: account) {
                Text(verbatim: String(format: "+%d:%02d", offsets[index] / 60, offsets[index] % 60))
                    .monospacedDigit()
                if group.mode == .custom, index > 0 {
                    Stepper("Offset in minutes", value: Binding(
                        get: { offsets.indices.contains(index) ? offsets[index] : 0 },
                        set: { group.minutes[account.storageKey] = $0 }
                    ), in: 0...max(0, Int(account.windowDuration / 60) - 1), step: 5)
                    .labelsHidden()
                }
            } else if !enabled.contains(account) {
                Text("Auto-warm off").foregroundStyle(.secondary)
            }
            Button {
                group.members.removeAll { $0 == account.storageKey }
                group.minutes.removeValue(forKey: account.storageKey)
            } label: {
                Image(systemName: "minus.circle")
            }.buttonStyle(.plain).accessibilityLabel("Remove from group")
        }
    }
}
