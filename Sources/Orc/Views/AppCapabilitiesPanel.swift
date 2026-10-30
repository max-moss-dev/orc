import SwiftUI

/// What the chat can do with an app: the tools the page registers and the skills the app teaches it.
struct AppCapabilitiesPanel: View {
    let app: MiniAppDefinition
    var onAsk: () -> Void

    static let addPrompt = """
    Add tools and skills so the chat can work with this app, keeping everything it does today.
    - "tools": 3 to 8 actions that cover what a user would ask the chat to do here (read the current data, search or filter, add, change or remove items, run the main action). Each has a name (letters, digits, underscore), a one-sentence description and a one-line description of its args.
    - Register each in the page with window.orc.tools.register('name', async (args) => ...). A tool must call the same code the UI uses and update what is on screen. Return small JSON results and a clear error message when something is missing or invalid.
    - "skills": 1 to 3 short entries with know-how for using the app (what the data means, rules, good defaults, what not to do).
    - Destructive tools (delete, clear, overwrite) must require args.confirm === true and say so in their description.
    When done, reply with a short list of the tools and skills you added.
    """

    private var tools: [AppToolSpec] { app.runtimeWebManifest?.tools ?? [] }
    private var skills: [AppSkillSpec] { app.runtimeWebManifest?.skills ?? [] }

    var body: some View {
        OptionsMenuSurface {
            OptionsSectionTitle(title: "Tools the chat can use")
            if tools.isEmpty {
                note("None yet. The chat can only build this app until it has tools.")
            }
            ForEach(tools, id: \.name) { tool in
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.name).font(.system(size: 13, weight: .medium, design: .monospaced))
                    Text(tool.description).font(.system(size: 12)).foregroundStyle(.secondary)
                    if let parameters = tool.parameters, !parameters.isEmpty {
                        Text(parameters).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
            }
            Divider().padding(.vertical, 6).padding(.horizontal, 8)
            OptionsSectionTitle(title: "Skills")
            if skills.isEmpty { note("None yet.") }
            ForEach(skills, id: \.name) { skill in
                VStack(alignment: .leading, spacing: 2) {
                    Text(skill.name).font(.system(size: 13, weight: .medium))
                    Text(skill.description).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
            }
            if tools.isEmpty || skills.isEmpty {
                Divider().padding(.vertical, 6).padding(.horizontal, 8)
                OptionsRow(title: tools.isEmpty ? "Ask the chat to add them" : "Ask the chat to add skills", icon: "sparkles", action: onAsk)
            }
        }
        .frame(width: 320)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
    }
}
