// ABOUTME: Help view showing app info, version, and keyboard shortcuts.
// ABOUTME: Displayed in the detail pane via the help icon or ⌘/.

import SwiftUI

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // App header
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 128, height: 128)
                    Text(AppConstants.appName)
                        .font(.system(size: 28, weight: .bold))
                    Text("Version \(AppConstants.displayVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 24)
                .padding(.bottom, -4)

                VStack(spacing: 6) {
                    // The names are proper nouns, so verbatim: a locale has
                    // nothing to translate in them.
                    HStack(spacing: 0) {
                        Text("Forked by ")
                            .foregroundStyle(.tertiary)
                        Link(destination: AppConstants.repositoryURL) { Text(verbatim: "Tad Thorley") }
                            .foregroundStyle(.secondary)
                    }
                    VStack(spacing: 2) {
                        HStack(spacing: 0) {
                            Text("based on ")
                                .foregroundStyle(.tertiary)
                            Link(destination: AppConstants.upstreamURL) { Text(verbatim: "Factory Floor") }
                                .foregroundStyle(.secondary)
                            Text(" by ")
                                .foregroundStyle(.tertiary)
                            Link(destination: AppConstants.upstreamAuthorURL) { Text(verbatim: "David Poblador i Garcia") }
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 0) {
                            Text("and additional work by ")
                                .foregroundStyle(.tertiary)
                            Link(destination: AppConstants.upstreamEnhancerURL) { Text(verbatim: "Andrés González") }
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.system(size: 11))

                EaselRowView()
                    .padding(.horizontal, 40)
                    .padding(.vertical, -4)

                HStack(spacing: 16) {
                    Link(destination: AppConstants.documentationURL) {
                        Label("Documentation", systemImage: "book")
                    }
                    Link(destination: URL(string: "https://github.com/phaedryx/atelier/issues/new?template=bug_report.yml")!) {
                        Label("Report a Bug", systemImage: "ladybug")
                    }
                    Link(destination: URL(string: "https://github.com/phaedryx/atelier/issues/new?template=feature_request.yml")!) {
                        Label("Request a Feature", systemImage: "lightbulb")
                    }
                }
                .font(.system(size: 11))

                Text("Shortcuts")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.top, 8)

                Form {
                    Section {
                        ShortcutRow(keys: ",", description: "Settings")
                        ShortcutRow(keys: "/", description: "Help")
                        ShortcutRow(keys: "N", description: "New workstream or project")
                        ShortcutRow(keys: "N", shift: true, description: "New project")
                        ShortcutRow(keys: "C", shift: true, description: "Toggle sidebar")
                        ShortcutRow(keys: "P", shift: true, description: "Command Palette")
                    } header: {
                        ShortcutSectionHeader(title: "Global", description: "Available everywhere")
                    }

                    Section {
                        ShortcutRow(keys: "I", description: "Info")
                        ShortcutRow(keys: "1-9", description: "Switch tab")
                        ShortcutRow(keys: "[", shift: true, description: "Previous tab")
                        ShortcutRow(keys: "]", shift: true, description: "Next tab")
                        // The same two actions carry a second chord, bound on the
                        // "Next Tab"/"Previous Tab" menu items in `AtelierApp`, where the bracket
                        // pair is bound in ContentView's `commandKeyAction` table.
                        // Both are live, so both are listed: this view is the
                        // shortcut reference, and a chord it omits is one nothing
                        // else on screen can teach.
                        ShortcutRow(keys: "←", option: true, description: "Previous tab")
                        ShortcutRow(keys: "→", option: true, description: "Next tab")
                        ShortcutRow(keys: "Return", description: "Focus Coding Agent")
                        ShortcutRow(keys: "P", description: "Find File")
                        ShortcutRow(keys: "S", description: "Save (Editor)")
                        ShortcutRow(keys: "S", shift: true, description: "Save As (Editor)")
                        ShortcutRow(keys: "T", description: "New terminal tab")
                        ShortcutRow(keys: "W", description: "Close tab")
                        ShortcutRow(keys: "R", shift: true, description: "Rename workstream")
                        ShortcutRow(keys: "W", shift: true, description: "Remove workstream")
                        ShortcutRow(keys: "L", description: "Address bar")
                        ShortcutRow(keys: "Return", shift: true, description: "Start/Rerun")
                    } header: {
                        ShortcutSectionHeader(title: "Workstream", description: "When a workstream is active")
                    }

                    Section {
                        ShortcutRow(keys: "[", description: "Previous workstream")
                        ShortcutRow(keys: "]", description: "Next workstream")
                        ShortcutRow(keys: "↑", description: "Previous project")
                        ShortcutRow(keys: "↓", description: "Next project")
                        ShortcutRow(keys: "0", description: "Back to project")
                    } header: {
                        ShortcutSectionHeader(title: "Navigation", description: "Move between workstreams and projects")
                    }

                    Section {
                        ShortcutRow(keys: "B", option: true, description: "Open in external browser")
                        ShortcutRow(keys: "T", option: true, description: "Open in external terminal")
                    } header: {
                        ShortcutSectionHeader(title: "External Apps", description: "Opens the current workstream directory")
                    }

                    Section {
                        // The key is configurable (Settings ▸ Integrations ▸ Whisper), so
                        // no glyph: "Hold" stands for whichever modifier is chosen.
                        ShortcutRow(word: Text("Hold"), cmd: false, description: "Dictate into the focused terminal")
                    } header: {
                        ShortcutSectionHeader(title: "Dictation", description: "Right Option by default; set in Settings")
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .scrollContentBackground(.hidden)
                .padding(.bottom, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// `LocalizedStringKey`, not `String`: `Text(String)` and `LabeledContent(String)`
/// bind the `StringProtocol` overloads, which do not localize — so a `String`
/// parameter here kept the whole shortcut table out of the strings file.
private struct ShortcutSectionHeader: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(description)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

private struct ShortcutRow: View {
    /// The key glyph itself, and deliberately not localized — `Text(verbatim:)`
    /// says so rather than leaving it to the `String` overload to do silently.
    var keys: String = ""
    /// A word in place of a glyph ("Hold"), which is language and so is
    /// localized: passed as a `Text` built from a literal key.
    var word: Text?
    var ctrl: Bool = false
    var option: Bool = false
    var shift: Bool = false
    var cmd: Bool = true
    let description: LocalizedStringKey

    var body: some View {
        LabeledContent(description) {
            HStack(spacing: 2) {
                if ctrl {
                    Image(systemName: "control")
                }
                if cmd {
                    Image(systemName: "command")
                }
                if option {
                    Image(systemName: "option")
                }
                if shift {
                    Image(systemName: "shift")
                }
                if let word {
                    word
                } else {
                    Text(verbatim: keys)
                }
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
        }
    }
}
