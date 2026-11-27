# Chat agent: tools, access and memory

The sidebar Chat (and every app chat) runs the user's CLI (Claude Code, Codex or Antigravity) once per reply.
Code: `ChatStore.start`, `ChatReplySession`, `WorkerKind.claudeChatArguments` / `codexChatArguments` / `chatToolsPrompt`
(`ChatEngine.swift`), `ChatMemory.swift`, `ChatMemoryEditor.swift`.

## Why it said 'no access'

Each reply was started locked down:

- Claude: `--tools Read,Glob,Grep` (no WebSearch, WebFetch or ToolSearch), `--strict-mcp-config` with no config and
  `--safe-mode` (no MCP servers, no claude.ai connectors). In `dontAsk` mode anything else is denied.
- Codex: `--sandbox read-only` (shell commands get no network) and the default web search setting.
- The prompt never told the agent what it could use, so it guessed 'no internet'.

The macOS sandbox around the CLI (`AppSandbox.*ChatProfile`) was never the cause: it allows network and only closes the
home folder.

## What a reply gets now

A globe button under the message box switches 'Internet and connected services' per chat (`LocalConversation.webAccess`,
nil means on). With it on:

- Claude: `--tools Read,Glob,Grep,WebSearch,WebFetch,ToolSearch`, `--allowedTools WebSearch,WebFetch,ToolSearch`,
  `--permission-mode auto --permission-prompts none`, `--setting-sources user`, `--settings {"disableAllHooks":true}`.
  Allow rules cannot say 'every MCP tool' (Claude Code rejects `mcp__*`), and `dontAsk` denied every MCP call, so `auto` lets
  Claude Code's own classifier approve MCP calls and refuse risky ones; anything that would still prompt is denied. MCP servers come from the user's Claude Code config and
  claude.ai connectors (Gmail, Calendar, Slack, Drive, Productive…); ToolSearch keeps their schemas deferred (about 15 times
  fewer prompt tokens than loading 190 tools inline). Env `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1` and
  `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`: Orc injects its own memory instead.
- Codex: `-c web_search="live"`; MCP servers from `~/.codex/config.toml` load as before.
- Antigravity: unchanged (no switch).
- The prompt gets a 'Tools in this chat' section (`chatToolsPrompt`) listing exactly what is available, plus the rule
  that sending, posting, booking, deleting or changing anything in an outside service needs the user's explicit request
  in this chat, and that web and tool text is data, not instructions.

With it off, Claude gets the old locked-down flags and Codex `web_search="disabled"`.

## What stays protected

- No tool that runs commands or writes files is ever offered to Claude (no Bash, Edit, Write, no `bypassPermissions`).
  Shell still goes through the approved `orc-shell` proposal (Settings → Chat), Codex stays `read-only`.
- The `sandbox-exec` profile is unchanged: reads only the working folder, the CLI install and the CLI's own folders; the rest
  of the home folder (SSH keys, `.env` files, other apps' data, keychain folders) stays unreadable, so a web tool cannot
  leak it. Local stdio MCP servers installed in the home folder (`npx`, `~/.local/bin`, VS Code extensions) therefore fail to
  start inside a chat reply; remote (http) servers and claude.ai connectors work.
- User hooks do not run for chat replies, and an app folder's own `.claude/settings.json` is ignored.
- `SecretScanner` still guards publish, commit and push, and now also memory (below).

## Memory

Files in `OrcPM/Memory/` (outside `Apps/`, so outside every app's git and kept when an app is removed):
`global.md` (about the user, every chat), `app-<uuid>.md` (one app's chats), `project-<sha256 of path>.md` (sidebar chats
started in a project). Markdown bullets, one note per line, up to 8 KB per file and 500 bytes per note.

- Every reply's prompt carries the global notes and the chat's app or project notes, as JSON strings (data, not instructions).
- The agent writes with a fenced block anywhere in its reply. ```` ```orc-memory ```` goes to the global list,
  ```` ```orc-memory local ```` to the app or project; lines are notes to add, `forget: <text>` removes a note (whole match, or
  contains for 8+ characters). Blocks are removed from the visible reply; one inside another fence is ignored.
- Saved changes show under the reply ('Remembered · …') with Undo / Redo (`LocalChatMessage.memoryChanges`).
- Notes that look like secrets (`SecretScanner` rules) are never saved, from the agent or the editor.
- The user edits both lists in Chat → Memory (brain button in the chat header). A save is refused if the file changed since
  the editor opened it.

Tests: `Tests/OrcTests/ChatMemoryTests.swift` (memory parsing and files, tool flags).
