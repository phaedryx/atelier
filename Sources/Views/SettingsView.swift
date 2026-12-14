// ABOUTME: Application settings displayed in the detail area as tabbed panes.
// ABOUTME: Environment, general, coding agent, and advanced panes behind a pane strip.

import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsPane.storageKey) private var selectedPaneRaw: String = SettingsPane.general.rawValue

    private var selectedPane: SettingsPane {
        SettingsPane(rawValue: selectedPaneRaw) ?? .general
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPaneStrip(selection: Binding(
                get: { selectedPane },
                set: { selectedPaneRaw = $0.rawValue }
            ))
            .padding(.vertical, 8)

            Divider()

            switch selectedPane {
            case .environment: EnvironmentSettingsPane()
            case .general: GeneralSettingsPane()
            case .codingAgent: CodingAgentSettingsPane()
            case .prompts: PromptsSettingsPane()
            case .integrations: IntegrationsSettingsPane()
            case .advanced: AdvancedSettingsPane()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Pane Strip

private struct SettingsPaneStrip: View {
    @Binding var selection: SettingsPane

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SettingsPane.allCases) { pane in
                Button {
                    selection = pane
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: pane.icon)
                            .font(.system(size: 15))
                            .frame(height: 18)
                        Text(pane.title)
                            .font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .foregroundStyle(selection == pane ? Color.accentColor : Color.secondary)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selection == pane ? Color.accentColor.opacity(0.12) : Color.clear)
                )
                .accessibilityAddTraits(selection == pane ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Environment

private struct EnvironmentSettingsPane: View {
    @EnvironmentObject private var appEnv: AppEnvironment
    #if DEBUG
        private static let cliName = "atl-debug"
    #else
        private static let cliName = "atl"
    #endif
    @State private var cliInstalled = Self.isCliCorrectlyInstalled()

    var body: some View {
        Form {
            Section {
                ToolRow(
                    name: "claude",
                    status: appEnv.toolStatus.claude,
                    version: appEnv.toolStatus.claudeVersion
                )
                ToolRow(
                    name: "gh",
                    status: appEnv.toolStatus.gh,
                    version: appEnv.toolStatus.ghVersion,
                    detail: appEnv.toolStatus.ghAuthDetail,
                    isAuthenticated: appEnv.toolStatus.ghAuthenticated
                )
                ToolRow(
                    name: "git",
                    status: appEnv.toolStatus.git,
                    version: appEnv.toolStatus.gitVersion
                )
                // A row like the other four, and nothing else. It was a switch
                // under Integrations with a path field beside it: the switch
                // made "off" a supported state in which every phase silently
                // skipped, and the field is gone because the binary is
                // auto-detected. Both left a caption behind explaining what
                // process-compose is for, which this row does not need either —
                // the tick and the version say what the other four rows say, and
                // the onboarding screen is where a first-run user learns it is
                // required. The refresh button in this header is the whole of
                // the interaction.
                ToolRow(
                    name: "process-compose",
                    status: appEnv.toolStatus.processCompose,
                    version: appEnv.toolStatus.processComposeVersion
                )
                ToolRow(
                    name: "tmux",
                    status: appEnv.toolStatus.tmux,
                    version: appEnv.toolStatus.tmuxVersion
                )
                ToolRow(
                    name: "cursor-agent",
                    status: appEnv.toolStatus.cursorAgent,
                    version: appEnv.toolStatus.cursorAgentVersion
                )
            } header: {
                HStack {
                    Text("Detected Tools")
                    Spacer()
                    Button(action: { appEnv.refresh() }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .rotationEffect(.degrees(appEnv.isDetecting ? 360 : 0))
                            .animation(appEnv.isDetecting ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: appEnv.isDetecting)
                    }
                    .buttonStyle(.plain)
                    .disabled(appEnv.isDetecting)
                }

                LabeledContent(String(format: NSLocalizedString("Install '%@' command", comment: ""), Self.cliName)) {
                    Button(cliInstalled ? "Installed" : "Install...", action: installCLI)
                        .disabled(cliInstalled)
                }
                Text(cliInstalled
                    ? String(format: NSLocalizedString("The '%@' command is installed and ready to use.", comment: ""), Self.cliName)
                    : String(format: NSLocalizedString("Install the '%@' command to open directories in %@ from any terminal.", comment: ""), Self.cliName, AppConstants.appName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func installCLI() {
        let script = """
        #!/bin/bash
        DIR="${1:-.}"
        RESOLVED=$(cd "$DIR" 2>/dev/null && pwd)
        [ -z "$RESOLVED" ] && echo "Error: directory '$DIR' not found" >&2 && exit 1
        open "\(AppConstants.urlScheme)://$RESOLVED"
        """
        let tempPath = NSTemporaryDirectory() + Self.cliName
        try? script.write(toFile: tempPath, atomically: true, encoding: .utf8)
        chmod(tempPath, 0o755)
        installWithPrivileges(source: tempPath)
    }

    /// Installs the CLI as root.
    ///
    /// Both paths are Atelier's own, but this is the same two-layer shape that
    /// made a repository's file names executable in `ExternalTerminal` — and
    /// here the command runs with administrator privileges, which is the worst
    /// place to leave the pattern standing. So it goes the same way: the paths
    /// are event parameters, and `quoted form of` inside the script does the
    /// shell quoting. Nothing is interpolated and nothing is escaped in Swift.
    private func installWithPrivileges(source: String) {
        let destination = "/usr/local/bin/\(Self.cliName)"
        let installed = AppleScriptRunner.runLoggingFailure(
            source: Self.installScript,
            handler: Self.installHandler,
            arguments: [source, destination]
        )
        if installed != nil {
            cliInstalled = true
        }
    }

    private static let installHandler = "atelierinstallcli"

    /// Constant source; the paths arrive as parameters. Returns a value so a
    /// successful install is distinguishable from a failed one — `do shell
    /// script` yields the command's output, which is empty here, so the handler
    /// answers with a token of its own.
    private static let installScript = """
    on \(installHandler)(sourcePath, destinationPath)
        do shell script "install -m 755 " & (quoted form of sourcePath) & " " & (quoted form of destinationPath) with administrator privileges
        return "installed"
    end \(installHandler)
    """

    private func chmod(_ path: String, _ mode: mode_t) {
        Darwin.chmod(path, mode)
    }

    /// Check if the CLI is installed and points to a valid script that opens this app.
    private static func isCliCorrectlyInstalled() -> Bool {
        let path = "/usr/local/bin/\(cliName)"
        let fm = FileManager.default
        guard fm.fileExists(atPath: path),
              fm.isExecutableFile(atPath: path),
              let contents = try? String(contentsOfFile: path, encoding: .utf8)
        else {
            return false
        }
        return contents.contains(AppConstants.urlScheme)
    }
}

// MARK: - General

private struct GeneralSettingsPane: View {
    @AppStorage("atelier.appearance") private var appearance: String = "system"
    @AppStorage("atelier.confirmQuit") private var confirmQuit: Bool = true
    @AppStorage("atelier.baseDirectory") private var baseDirectory: String = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first ?? ""
    @AppStorage(BaseBranchSetting.storageKey) private var baseBranch = BaseBranchSetting.main.rawValue
    @AppStorage(Project.SortOrder.storageKey) private var workstreamSortOrder: Project.SortOrder = .recent

    /// Read in `.task` rather than as the `@State` initial value: that
    /// expression runs on every construction of this pane, and
    /// `LaunchAtLogin.isEnabled` is a cross-process SMAppService query.
    @State private var launchAtLogin = false
    @State private var launchAtLoginNotice: LaunchAtLoginNotice.Notice?

    var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Base directory")
                        Text("Default location when adding new projects.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(baseDirectory.abbreviatedPath)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Change...") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.directoryURL = URL(fileURLWithPath: baseDirectory)
                        panel.message = NSLocalizedString("Choose base directory for projects", comment: "")
                        panel.begin { response in
                            if response == .OK, let url = panel.url {
                                baseDirectory = url.path
                            }
                        }
                    }
                }

                Picker("Theme", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .onChange(of: appearance) { _, newValue in
                    applyAppearance(newValue)
                }

                Picker("Base branch", selection: $baseBranch) {
                    ForEach(BaseBranchSetting.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Picker("Workstream order", selection: $workstreamSortOrder) {
                        ForEach(Project.SortOrder.allCases, id: \.self) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    Text("How workstreams are ordered in the sidebar, on the project overview, and when cycling with Command-bracket.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                SettingToggle(
                    "Confirm before quitting",
                    isOn: $confirmQuit,
                    description: "Show a confirmation dialog when quitting with active workstreams."
                )

                SettingToggle(
                    "Launch at login",
                    isOn: $launchAtLogin,
                    description: "Automatically open Atelier when you log in."
                )
                // Skipped when the toggle already matches the system, so
                // seeding the real value in .task doesn't re-register.
                .onChange(of: launchAtLogin) { _, newValue in
                    guard newValue != LaunchAtLogin.isEnabled else { return }
                    switch LaunchAtLogin.setEnabled(newValue) {
                    case .success:
                        launchAtLoginNotice = nil
                    case .requiresApproval:
                        // The registration stuck, so leave the toggle on and say what
                        // is still missing. Silently snapping it back is what made this
                        // look like a failure the user could do nothing about.
                        launchAtLoginNotice = .requiresApproval
                    case let .failed(message):
                        launchAtLogin = !newValue
                        launchAtLoginNotice = .failed(message)
                    }
                }

                if let notice = launchAtLoginNotice {
                    LaunchAtLoginNotice(notice: notice)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            launchAtLogin = LaunchAtLogin.status != .disabled
            launchAtLoginNotice = LaunchAtLogin.status == .requiresApproval ? .requiresApproval : nil
        }
    }

    private func applyAppearance(_ mode: String) {
        switch mode {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

// MARK: - Coding Agent

private struct CodingAgentSettingsPane: View {
    @AppStorage("atelier.tmuxMode") private var tmuxMode: Bool = false
    @AppStorage("atelier.bypassPermissions") private var bypassPermissions: Bool = false
    @AppStorage("atelier.allowOutsideWorktree") private var allowOutsideWorktree: Bool = false
    @AppStorage(Workstream.AgentCommand.DevelopmentChannels.enabledKey) private var loadDevelopmentChannels: Bool = false
    @AppStorage(Workstream.AgentCommand.DevelopmentChannels.listKey) private var developmentChannelList: String = ""
    @AppStorage("atelier.autoRenameBranch") private var autoRenameBranch: Bool = false
    @AppStorage(Workstream.PermissionNotifier.enabledKey) private var notifyOnPermission: Bool = true
    @AppStorage(IPC.AgentSettings.enabledKey) private var agentIPC: Bool = false
    @AppStorage(IPC.AgentSettings.nudgeKey) private var agentIPCNudge: Bool = false
    @AppStorage(PermissionApprovalSettings.enabledKey) private var permissionApproval: Bool = false
    @AppStorage(PermissionApprovalSettings.holdKey) private var permissionHold: Double = PermissionApprovalSettings.defaultHold
    @AppStorage("atelier.defaultTerminal") private var defaultTerminal: String = ""
    @AppStorage(ExternalApp.Kind.editor.defaultsKey) private var defaultEditor: String = ""
    @AppStorage("atelier.defaultBrowser") private var defaultBrowser: String = ""

    @EnvironmentObject private var appEnv: AppEnvironment

    /// Each picker shows the app an open would actually use, which with
    /// nothing stored is the first one installed — so no seeding step is
    /// needed, and a default whose app was since removed shows its
    /// replacement rather than a blank picker.
    private var editorSelection: Binding<String> {
        Binding(
            get: { ExternalApp.resolve(stored: defaultEditor, installed: appEnv.installedEditors)?.bundleID ?? "" },
            set: { defaultEditor = $0 }
        )
    }

    private var terminalSelection: Binding<String> {
        Binding(
            get: { ExternalApp.resolve(stored: defaultTerminal, installed: appEnv.installedTerminals)?.bundleID ?? "" },
            set: { defaultTerminal = $0 }
        )
    }

    var body: some View {
        Form {
            Section {
                SettingToggle(
                    "Bypass permission prompts",
                    isOn: $bypassPermissions,
                    description: "When enabled, the coding agent will not ask for confirmation before making changes. Use with caution: the agent will be able to edit files, run commands, and make git commits without asking.",
                    descriptionStyle: bypassPermissions ? .warning : .secondary
                )

                SettingToggle(
                    "Allow writes outside worktree",
                    isOn: $allowOutsideWorktree,
                    description: "When enabled, the coding agent can modify files anywhere on disk. When disabled, writes are restricted to the worktree directory.",
                    descriptionStyle: allowOutsideWorktree ? .warning : .secondary
                )

                SettingToggle(
                    "Load development channels",
                    isOn: $loadDevelopmentChannels,
                    description: "Starts the Coding Agent with --dangerously-load-development-channels, so it loads the channels listed below even though they are not on Claude Code's approved list. For local channel development only. Takes effect the next time a Coding Agent starts.",
                    descriptionStyle: loadDevelopmentChannels ? .warning : .secondary
                )

                if loadDevelopmentChannels {
                    TextField(
                        "Channels",
                        text: $developmentChannelList,
                        prompt: Text(verbatim: "server:fakechat plugin:name@marketplace")
                    )
                    .font(.callout.monospaced())
                    if developmentChannelList.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("No channels listed, so the flag is not passed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                SettingToggle(
                    "Notify when an agent needs approval",
                    isOn: $notifyOnPermission,
                    description: "A blocked agent stops until someone answers it. When enabled, Atelier sends a desktop notification naming the workstream — unless you are already looking at that workstream's pane. Clicking the notification selects it. Only applies to Claude Code."
                )

                SettingToggle(
                    "Approve tool permissions in Atelier",
                    isOn: $permissionApproval,
                    description: "When the agent asks to run a tool, Atelier shows the request above its terminal with Allow and Deny. The agent is stopped while it waits. If nobody answers within the hold below, Atelier lets go and Claude Code asks in the terminal as usual."
                )

                if permissionApproval {
                    HStack {
                        Text("Hold the agent for")
                        TextField(
                            "",
                            value: $permissionHold,
                            format: .number.precision(.fractionLength(0))
                        )
                        .labelsHidden()
                        .frame(width: 52)
                        .multilineTextAlignment(.trailing)
                        Stepper(
                            "",
                            value: $permissionHold,
                            in: PermissionApprovalSettings.minimumHold ... PermissionApprovalSettings.maximumHold,
                            step: 15
                        )
                        .labelsHidden()
                        Text("seconds")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }

                SettingToggle(
                    "Auto-rename branch",
                    isOn: $autoRenameBranch,
                    description: "On the first request, the agent renames the branch to match the task and writes a short description visible in the sidebar."
                )

                SettingToggle(
                    "Agent messaging",
                    isOn: $agentIPC,
                    description: "The master switch for agent-to-agent messaging in this project: agents can find each other and send messages, which the recipient sees only when it checks its inbox. Nothing is typed into any terminal unless you also turn on Nudge idle agents below. Takes effect the next time a Coding Agent starts. Only applies to Claude Code."
                )
                .onChange(of: agentIPC) { _, _ in
                    IPC.AgentSettings.apply()
                }

                SettingToggle(
                    "Nudge idle agents",
                    isOn: $agentIPCNudge,
                    description: "Requires Agent messaging. When a message arrives for an agent that has finished its turn, Atelier types a notice into its terminal. That is typed input: an agent running without permission prompts will act on it.",
                    descriptionStyle: agentIPCNudge ? .warning : .secondary
                )
                .disabled(!agentIPC)

                SettingToggle(
                    "Tmux Mode",
                    isOn: $tmuxMode,
                    description: "Coding Agent sessions persist across app restarts. The Terminal tab is not affected. Sessions are lost on system restart."
                )
                .disabled(!appEnv.toolStatus.tmux.isInstalled)

                if !appEnv.toolStatus.tmux.isInstalled {
                    Text("Requires tmux to be installed.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if !appEnv.installedEditors.isEmpty {
                    Picker("External Editor", selection: editorSelection) {
                        ForEach(appEnv.installedEditors) { app in
                            Label {
                                Text(app.name)
                            } icon: {
                                if let icon = app.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 16, height: 16)
                                }
                            }
                            .tag(app.bundleID)
                        }
                    }
                }

                Picker("External Terminal", selection: terminalSelection) {
                    ForEach(appEnv.installedTerminals) { app in
                        Label {
                            Text(app.name)
                        } icon: {
                            if let icon = app.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            }
                        }
                        .tag(app.bundleID)
                    }
                }

                Picker("External Browser", selection: $defaultBrowser) {
                    Text("System Default").tag("")
                    ForEach(appEnv.installedBrowsers) { app in
                        Label {
                            Text(app.name)
                        } icon: {
                            if let icon = app.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            }
                        }
                        .tag(app.bundleID)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Prompts

private struct PromptsSettingsPane: View {
    @ObservedObject private var store = StoredPromptStore.shared
    @State private var editingPrompt: StoredPrompt?
    @State private var addingPrompt = false

    var body: some View {
        Form {
            Section {
                if store.prompts.isEmpty {
                    Text("No stored prompts yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.prompts) { prompt in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(prompt.label)
                            Text(prompt.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Edit") { editingPrompt = prompt }
                        Button {
                            store.remove(id: prompt.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                        .accessibilityLabel("Delete")
                    }
                }
                Button("Add Prompt...") { addingPrompt = true }
            } footer: {
                Text("Stored prompts appear in the command palette. Running one switches to the Coding Agent tab and types the prompt for you. They stay hidden while the agent is mid-turn.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editingPrompt) { prompt in
            PromptEditorSheet(prompt: prompt, onSave: { store.update($0) })
        }
        .sheet(isPresented: $addingPrompt) {
            PromptEditorSheet(prompt: StoredPrompt(label: "", text: ""), onSave: { store.add($0) })
        }
    }
}

private struct PromptEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var prompt: StoredPrompt
    let onSave: (StoredPrompt) -> Void

    private var isSaveDisabled: Bool {
        prompt.label.trimmingCharacters(in: .whitespaces).isEmpty
            || prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Label", text: $prompt.label)

            VStack(alignment: .leading, spacing: 4) {
                Text("Prompt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $prompt.text)
                    .font(.body)
                    .frame(minHeight: 120)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                    )
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(prompt)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSaveDisabled)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Integrations

/// Named for the category, not the vendor: a second integration becomes another
/// `Section` here rather than a seventh pane.
///
/// process-compose used to be the second section, behind a switch that defaulted
/// off. It is a requirement rather than an integration — nothing Atelier runs for
/// a project happens without it — so it lives in Environment's Detected Tools
/// beside git and claude, and there is no switch.
private struct IntegrationsSettingsPane: View {
    @AppStorage(Shortcut.Settings.buttonEnabledKey) private var shortcutButtonEnabled: Bool = true
    @AppStorage(Shortcut.Settings.branchTemplateKey) private var branchTemplate: String = ""

    private var branchPreviewIsValid: Bool {
        Git.Operations.isValidBranchName(Shortcut.BranchName.preview(branchTemplate))
    }

    /// Unknown variables joined for display, or nil when the pattern is clean.
    private var branchTemplateUnknownVariables: String? {
        let unknown = Shortcut.BranchName.unknownVariables(in: branchTemplate)
        guard !unknown.isEmpty else { return nil }
        return unknown.map { "${\($0)}" }.joined(separator: ", ")
    }

    @State private var token: String = ""
    /// What is actually in the Keychain, read once on appear. Compared against `token`
    /// to enable Save — reading the Keychain in `body` would be a syscall per render.
    @State private var savedToken: String = ""
    @State private var testResult: TestResult?
    @State private var isTesting = false

    private enum TestResult {
        case success(String)
        case failure(String)
    }

    private let store = KeychainTokenStore()

    var body: some View {
        Form {
            Section("Shortcut") {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("API token", text: $token)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { save() }

                    Text("Create a token at Shortcut > Settings > API Tokens. Stored in your Keychain, not in preferences.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Button("Save") { save() }
                            .disabled(token == savedToken)
                        Button("Test", action: test)
                            .disabled(token.isEmpty || isTesting)
                        if isTesting {
                            ProgressView().controlSize(.small)
                        }
                    }

                    if let testResult {
                        switch testResult {
                        case let .success(message):
                            Label(message, systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(.green)
                        case let .failure(message):
                            Label(message, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 8) {
                    // A real label, not "", so the field sits beside it the way the API
                    // token field does — an empty label leaves the row unfocusable.
                    // No prompt: greyed pattern text inside an empty field reads as a
                    // value that is already set. The example lives in the caption below.
                    TextField("Branch Name Pattern", text: $branchTemplate)
                        .textFieldStyle(.roundedBorder)

                    // Rendered against a sample story, so the pattern's effect is visible
                    // without having to create a workstream to find out.
                    LabeledContent("Preview") {
                        Text(Shortcut.BranchName.preview(branchTemplate))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(branchPreviewIsValid ? Color.secondary : Color.red)
                            .textSelection(.enabled)
                    }

                    Text("Leave blank to use the branch name Shortcut suggests. Variables: \(Shortcut.BranchName.variables.map { "${\($0)}" }.joined(separator: ", ")) — for example \(Shortcut.BranchName.examplePattern). SLUG is the first six words of the title; SLUG_FULL is all of them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    // An unknown variable renders literally and is still a legal branch
                    // name, so validation alone would let the typo through silently.
                    if let unknown = branchTemplateUnknownVariables {
                        Label("Unknown variable \(unknown). It will be used literally.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if !branchPreviewIsValid {
                        Label("git will not accept the branch name this produces.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 2)

                SettingToggle(
                    "Show Shortcut button in sidebar",
                    isOn: $shortcutButtonEnabled,
                    description: "Adds a button to each project row that creates a workstream from a Shortcut story, using the story's suggested branch name. The button is hidden until an API token is saved."
                )
            }

            WhisperSettingsSection()
        }
        .formStyle(.grouped)
        .onAppear {
            switch store.readOutcome() {
            case let .token(stored):
                savedToken = stored
            case .absent:
                savedToken = ""
            case let .failed(status):
                // A keychain that refuses to answer is not an empty keychain.
                // Reading it as one showed a blank field over a token that is
                // still there, and Save would then have cleared it.
                savedToken = ""
                testResult = .failure(String(
                    format: NSLocalizedString(
                        "Could not read the Keychain (error %d). Any saved token is still there.",
                        comment: "Keychain read failure"
                    ),
                    Int(status)
                ))
            }
            token = savedToken
        }
    }

    /// Returns whether the write landed, so callers do not proceed on a failed save.
    @discardableResult
    private func save() -> Bool {
        let status = store.write(token)
        // write() clears the item for an empty/whitespace value, so re-read rather than
        // assuming what landed.
        savedToken = store.read() ?? ""
        // Keychain presence is not observable, so the sidebar is told explicitly.
        //
        // Deliberately posted before the status guard, not inside the success path.
        // The observer re-reads the Keychain (`KeychainTokenStore().hasToken`) rather
        // than trusting a payload, so the post cannot publish a false state — and a
        // failed `write` is not proof nothing changed: it clears the item before
        // adding, so a failure can still have removed the old token. Posting only on
        // success is what would strand the sidebar showing a button for a gone token.
        NotificationCenter.default.post(name: Shortcut.Settings.tokenChanged, object: nil)

        guard status == errSecSuccess else {
            // A silent failure here strands the user: the button never appears and the
            // pane offers no reason why.
            testResult = .failure(String(
                format: NSLocalizedString("Could not save to the Keychain (error %d).", comment: "Keychain write failure"),
                Int(status)
            ))
            return false
        }
        testResult = nil
        return true
    }

    private func test() {
        // Deliberately does not save first. Testing a replacement for a working token used
        // to overwrite the good one before finding out the new one was rejected, leaving
        // the user with no working token and no idea they had lost it.
        let candidate = token
        isTesting = true
        testResult = nil
        Task {
            do {
                let member = try await Shortcut.Client(token: { candidate }).currentMember()
                // Only commit a token that actually authenticated — and only report success
                // if committing it worked. Reporting "Connected as …" after a failed write
                // is the worst of both: the token authenticated, nothing was stored, and the
                // sidebar button never appears.
                let status = store.write(candidate)
                savedToken = store.read() ?? ""
                // Before the guard, for the reason spelled out in `save()`.
                NotificationCenter.default.post(name: Shortcut.Settings.tokenChanged, object: nil)
                guard status == errSecSuccess else {
                    testResult = .failure(String(
                        format: NSLocalizedString("Could not save to the Keychain (error %d).", comment: "Keychain write failure"),
                        Int(status)
                    ))
                    isTesting = false
                    return
                }
                testResult = .success(String(
                    format: NSLocalizedString("Connected as %@ (%@)", comment: "Shortcut token test success"),
                    member.name,
                    member.workspaceName
                ))
            } catch let error as Shortcut.Error {
                testResult = .failure(error.message)
            } catch {
                testResult = .failure(error.localizedDescription)
            }
            isTesting = false
        }
    }
}

// MARK: - Advanced

private struct AdvancedSettingsPane: View {
    @AppStorage("atelier.detailedLogging") private var detailedLogging: Bool = false

    @State private var showingClearConfirm = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $detailedLogging) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Detailed logging")
                        if detailedLogging {
                            HStack(spacing: 0) {
                                Text("Log the agent and run commands, and their output, to files for debugging. ")
                                    .foregroundStyle(.secondary)
                                Button("Open Logs Directory") {
                                    let url = LaunchLogger.logsDirectoryURL
                                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                                    NSWorkspace.shared.open(url)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                            }
                            .font(.caption)
                        } else {
                            Text("Log the agent and run commands, and their output, to files for debugging.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledContent("Clear project list") {
                    Button("Clear All...", role: .destructive, action: { showingClearConfirm = true })
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                }
                Text("Removes all projects and workstreams from the sidebar. No files or directories on disk will be deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .alert("Clear project list?", isPresented: $showingClearConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                AppCommandChannel.shared.send(.clearProjects)
            }
        } message: {
            Text("This will remove all projects and workstreams from the sidebar. No files on disk will be deleted. This cannot be undone.")
        }
    }
}

// MARK: - Setting Toggle

// MARK: - Whisper

extension EnvironmentValues {
    /// Readies dictation's audio engine without starting the microphone. A
    /// closure rather than the controller itself, so a view that only needs
    /// this does not redraw on every audio buffer the controller publishes.
    @Entry var whisperPrepareCapture: @MainActor () -> Void = {}
}

/// Hold-to-speak dictation. Enable stays off and disabled until the chosen
/// model directory passes `Whisper.ModelCheck`, which is re-run on every
/// appearance because a stored path can go stale between visits.
private struct WhisperSettingsSection: View {
    @AppStorage(Whisper.Settings.enabledKey) private var enabled = false
    @AppStorage(Whisper.Settings.modelPathKey) private var modelPath = ""
    @AppStorage(Whisper.Settings.holdKeyKey) private var holdKeyRaw = Whisper.HoldKey.rightOption.rawValue
    @AppStorage(Whisper.Settings.sendOnReleaseKey) private var sendOnRelease = false
    @AppStorage(Whisper.Settings.lastAttemptKey) private var lastAttempt = ""
    @Environment(\.whisperPrepareCapture) private var prepareCapture

    @State private var modelStatus: Whisper.ModelCheck.Status = .unset

    private static let defaultModelsDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/huggingface/models/argmaxinc/whisperkit-coreml", isDirectory: true)

    private var holdKey: Whisper.HoldKey {
        Whisper.HoldKey(rawValue: holdKeyRaw) ?? .rightOption
    }

    var body: some View {
        Section("Whisper") {
            SettingToggle(
                "Enable hold-to-speak",
                isOn: $enabled,
                description: "Dictate into the focused terminal pane."
            )
            .disabled(!modelStatus.allowsEnabling)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Model")
                    Spacer()
                    Text(verbatim: modelPath.abbreviatedPath)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(modelPath)
                    Button("Choose…", action: chooseModel)
                }
                modelCaption
            }

            Picker("Hold key", selection: $holdKeyRaw) {
                ForEach(Whisper.HoldKey.allCases, id: \.self) { key in
                    Text(key.displayName).tag(key.rawValue)
                }
            }

            SettingToggle(
                "Send on release",
                isOn: $sendOnRelease,
                description: "Send and submit when you let go. Off: edit, then Enter."
            )

            VStack(alignment: .leading, spacing: 4) {
                WhisperTryItRow(holdKey: holdKey)
                if !lastAttempt.isEmpty {
                    Text("Last attempt: \(lastAttempt)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: recheckModel)
        .onChange(of: modelPath) { _, _ in recheckModel() }
        // Warm the audio engine (without starting the mic) the moment
        // dictation is turned on, so the first hold starts faster.
        .onChange(of: enabled) { _, on in
            if on {
                prepareCapture()
            }
        }
    }

    @ViewBuilder
    private var modelCaption: some View {
        switch modelStatus {
        case .unset:
            Text("No model directory chosen.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .found:
            Label("Model files and tokenizer found", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.green)
        case let .failed(message):
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.caption)
            .foregroundStyle(.orange)
        }
    }

    /// A model that no longer checks out turns dictation off rather than
    /// leaving it on to fail at the first hold.
    private func recheckModel() {
        modelStatus = Whisper.ModelCheck.Status(path: modelPath)
        if !modelStatus.allowsEnabling {
            enabled = false
        }
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = NSLocalizedString("Choose a WhisperKit model directory", comment: "Whisper model directory panel")
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: Self.defaultModelsDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            panel.directoryURL = Self.defaultModelsDirectory
        }
        panel.begin { response in
            if response == .OK, let url = panel.url {
                modelPath = url.path
            }
        }
    }
}

/// The Try-it field and its dot. Its own view so that only it observes the
/// controller: `level` publishes on every audio buffer, and the whole pane
/// redrawing at that rate is waste.
private struct WhisperTryItRow: View {
    let holdKey: Whisper.HoldKey

    @EnvironmentObject private var dictation: Whisper.DictationController
    @State private var mirror = Whisper.TryItMirror()
    @FocusState private var fieldFocused: Bool

    /// One value per controller change, so the mirror never sees a new
    /// `target` with a stale `text` or the other way round.
    private struct Snapshot: Equatable {
        let target: Whisper.Target?
        let text: String
    }

    var body: some View {
        HStack {
            Text("Try it")
            Spacer()
            // The dot speaks only for a Try-it take; a pane take's dot is the
            // Dictation Client's. A fixed frame stops the field shifting when
            // the dot hides.
            WhisperIndicatorDot(
                phase: dictation.target == .tryItField ? dictation.phase : .idle,
                level: dictation.level
            )
            .frame(width: 24, height: 24)
            TextField(
                "Try it",
                text: $mirror.text,
                prompt: Text("Click here, then hold \(Text(holdKey.displayName)) and speak…")
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 280)
            .focused($fieldFocused)
        }
        .onChange(of: Snapshot(target: dictation.target, text: dictation.text)) { _, snapshot in
            mirror.observe(target: snapshot.target, text: snapshot.text)
        }
        .onChange(of: fieldFocused) { _, focused in
            WhisperTryItFocus.isFocused = focused
        }
        // The gate checks this flag in any window, so a stale `true` after
        // the pane goes away would route every hold to a field not on screen.
        .onDisappear {
            WhisperTryItFocus.isFocused = false
        }
    }
}

private enum SettingDescriptionStyle {
    case secondary
    case warning
}

/// `LocalizedStringKey`, not `String`: `Text(String)` binds the `StringProtocol`
/// overload, which does not localize. A `String` parameter here kept every
/// toggle's title and description out of the strings file, which is why four
/// descriptions had grown a hand-rolled `NSLocalizedString` and the rest had not.
private struct SettingToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    let description: LocalizedStringKey
    var descriptionStyle: SettingDescriptionStyle

    init(
        _ title: LocalizedStringKey,
        isOn: Binding<Bool>,
        description: LocalizedStringKey,
        descriptionStyle: SettingDescriptionStyle = .secondary
    ) {
        self.title = title
        _isOn = isOn
        self.description = description
        self.descriptionStyle = descriptionStyle
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(descriptionStyle == .warning ? .orange : .secondary)
            }
        }
    }
}

/// Explains a launch-at-login toggle that did not simply turn on.
///
/// `.requiresApproval` is the common one and is not an error: the registration is
/// recorded and the user has to approve it in System Settings, so this offers the
/// button that takes them there.
struct LaunchAtLoginNotice: View {
    enum Notice: Equatable {
        case requiresApproval
        case failed(String)
    }

    let notice: Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch notice {
            case .requiresApproval:
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Approve Atelier in System Settings ▸ General ▸ Login Items to finish enabling this.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let url = LaunchAtLogin.loginItemsSettingsURL {
                    Button("Open") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            case let .failed(message):
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text("Couldn't change this setting: \(message)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Tool Row

/// Renders one `ToolStatus` row. The detection itself lives in
/// `Sources/Models/ToolStatus.swift`.
struct ToolRow: View {
    let name: String
    let status: BinaryStatus
    var version: String?
    var detail: String?
    var isAuthenticated: Bool = false

    /// Pure so it can be tested directly: the dot must track `isAuthenticated`,
    /// the flag `checkGhAuth` computes, and never the free-to-reword `detail`
    /// string — see `ghAuthDetail`'s doc comment.
    static func authenticationDotColor(isAuthenticated: Bool) -> Color {
        isAuthenticated ? .green : .orange
    }

    var body: some View {
        HStack {
            Image(systemName: status.isInstalled ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(status.isInstalled ? .green : .secondary)
                .accessibilityLabel(status.isInstalled ? "Installed" : "Not found")

            Text(name)
                .font(.system(.body, design: .monospaced))

            if let version {
                Text(version)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if status.isInstalled {
                if let detail {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Self.authenticationDotColor(isAuthenticated: isAuthenticated))
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(isAuthenticated ? "Authenticated" : "Not authenticated")
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Not found")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
