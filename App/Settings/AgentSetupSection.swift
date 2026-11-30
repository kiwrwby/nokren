import AppKit
import SwiftUI

/// The CLI, the MCP server and the Agent Skill ship inside the app. Nokren never edits a shell's or an agent's
/// configuration, so this shows the commands that do it, for this copy's path.
struct AgentSetupSection: View {
    private var cli: String { Self.quoted(Bundle.main.bundleURL.appending(path: "Contents/Helpers/nokren").path) }
    private var skill: String { Self.quoted(Bundle.main.bundleURL.appending(path: "Contents/Resources/skills/nokren").path) }

    var body: some View {
        Section {
            CommandRow(title: "Command Line Tool", command: "mkdir -p ~/.local/bin && ln -sf \(cli) ~/.local/bin/nokren")
            CommandRow(title: "MCP Server for Claude Code", command: "claude mcp add --scope project nokren -- \(cli) mcp serve --root \"$PWD\"")
            CommandRow(title: "MCP Server for Codex", command: "codex mcp add nokren -- \(cli) mcp serve --root \"$PWD\"")
            CommandRow(title: "Agent Skill", command: "mkdir -p ~/.claude/skills && ln -sfn \(skill) ~/.claude/skills/nokren")
        } header: {
            Text("Command Line and Agents")
        } footer: {
            Text("Run these in Terminal; the MCP commands in the project folder agents may use. Move Nokren to Applications first: the links point at this copy.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    static func quoted(_ path: String) -> String { "'" + path.replacing("'", with: "'\\''") + "'" }
}

private struct CommandRow: View {
    let title: LocalizedStringKey
    let command: String

    var body: some View {
        LabeledContent(title) {
            Button("Copy Command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .help(command)
            .accessibilityHint(command)
        }
    }
}
