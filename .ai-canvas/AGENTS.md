# AI Canvas — agent instructions

This folder is a **live mini-app deck** rendered by the AI Canvas VS Code extension.
You create and update canvases by writing plain JSON files. The editor picks up
changes instantly — no command to run, no server to restart.

## Where things live

```
.ai-canvas/
  canvases/<id>.json    one canvas per file  <- you write these
  state.json            last active canvas (managed by the extension)
  AGENTS.md             this file
  canvas.schema.json    JSON Schema for a canvas file
```

The file name must match the canvas `id` (`canvases/sprint-42.json` -> `"id": "sprint-42"`).
Ids are lowercase `a-z0-9._-`.

## Canvas envelope

```json
{
  "id": "sprint-42",
  "title": "Sprint 42",
  "type": "tasks",
  "icon": "checklist",
  "order": 10,
  "description": "Auth refactor work",
  "data": {}
}
```

| Field | Required | Notes |
| --- | --- | --- |
| `id` | yes | matches the file name |
| `title` | yes | shown in the tab strip |
| `type` | yes | `feature` \| `tasks` \| `diagram` \| `markdown` \| `metrics` \| `custom` |
| `icon` | no | [codicon](https://microsoft.github.io/vscode-codicons/dist/codicon.html) name, no `$()` |
| `order` | no | deck position, ascending; unordered canvases go last |
| `description` | no | subtitle under the title |
| `data` | yes | shape depends on `type` (below) |

`createdAt` / `updatedAt` are stamped by the extension. You may omit them.

## `type: "feature"`

The default for anything that isn't a quick one-off: one canvas per feature or
long-running task, holding its brief, its tasks, and pointers to the chats and
docs around it — instead of scattering that across separate task/markdown boards.

```json
{
  "id": "checkout-redesign",
  "title": "Checkout redesign",
  "type": "feature",
  "icon": "rocket",
  "data": {
    "summary": "Cutting checkout from 4 steps to 1.",
    "context": "# Checkout redesign\n\nFull brief goes here — problem, approach, constraints. As long as you need.",
    "links": [
      { "label": "Design discussion", "url": "https://claude.ai/chat/...", "kind": "chat" },
      { "label": "Figma", "url": "https://figma.com/...", "kind": "doc" }
    ],
    "materials": [
      { "label": "Current checkout flow", "path": "docs/checkout-flow.png" },
      { "label": "Competitor teardown", "url": "https://example.com/teardown" }
    ],
    "groups": [
      {
        "id": "backend",
        "title": "Backend",
        "tasks": [
          { "id": "t1", "title": "Collapse address+payment into one endpoint", "done": false }
        ]
      }
    ],
    "sections": [
      {
        "title": "Rollout metrics",
        "type": "metrics",
        "data": { "metrics": [{ "label": "Endpoints migrated", "value": 34, "max": 51 }] }
      }
    ]
  }
}
```

- `summary` is always visible, sidebar and editor alike — one line on where the feature stands.
- `context` is the full brief, rendered read-only with one "Edit" button that opens
  it as a real editor tab (a virtual document backed by this field, not a file on
  disk). Put as much detail there as an agent picking this up cold would need.
- `links` point at conversations about this feature — Claude chats included. Plain
  `label` + `url`; `kind` (`chat` | `doc` | `other`) picks the icon, and `chat`
  renders orange. A link to a Claude Code session —
  `vscode://anthropic.claude-code/open?session=<session-id>`, or the bare session
  id — reopens that chat inside the editor instead of the browser. Session ids are
  the file names under `~/.claude/projects/<slug>/`; the user can also pick one
  from the canvas with the dashed chat chip next to the links. **Link your own
  chat here too** — see [Linking the chat you are in](#linking-the-chat-you-are-in).
- `materials` are supporting files or external references: a workspace-relative
  `path`, or an external `url` — never both on the same entry.
- Feature-wide chat links (those with `kind: "chat"`, or a Claude Code session
  URL/id) stay in `links` as a record but are not rendered — chats live on
  tasks. Everything else you'd reach for while reading the brief — the
  remaining `links` and all `materials` — renders at the top of the
  **Context** band, above the brief text, as a row of chips with an icon that
  says whether an entry is a workspace file or an external page. Both still
  live in the two fields above; the split is only how they render.
- **On a feature board every task is one chat.** Write them as one flat
  `data.tasks` list — no `groups`, no container tasks with `subtasks`. Each
  item's status is its own three-state control: not started, `done: true`
  (finished by the agent, waiting for the user's review) and `approved: true`
  (the user tested it). The main view has three bands: **Chats** (every
  non-`manual`, non-`archived` item), **Manual tasks** (`manual: true`) and a
  collapsed **Archived** (`archived: true` — deleting an item from the board
  archives it; deleting it again removes it). A task added from the board
  opens a new Claude Code chat with the task prompt right away; when you add
  one by writing the file, just append an item with `"done": false`.
- Clicking a task opens its full-screen task view **and** its chat: the view
  holds the task's context (`note` — the brief the chat was started with),
  a **Chats** band with a card per chat this task has run in, each with its
  context fill (link an existing chat, run the task, or "+" for a fresh chat
  when the current one is out of room) and this task's `changes`. `chatId` is
  the current chat; `chats` lists the earlier ones, oldest first — starting
  or linking a new chat moves the old `chatId` there instead of dropping it. The link goes both ways — focusing a
  different Claude Code chat tab switches the board to that chat's task.
  Older boards that nested chats as subtasks under container tasks in status
  groups still render, read as a flat list of their leaves.
- `sections` lets you add your own bands after Work — a markdown note, a metrics
  dashboard, a diagram — without spinning up a separate canvas. Each entry is
  `{ id?, title, type, data }`: `type` is `"markdown"` | `"metrics"` | `"diagram"`, and
  `data` is exactly the `data` shape of that standalone canvas type (below) —
  `{ source }` for markdown, `{ metrics: [...] }` for metrics, `{ source, caption? }`
  for a Mermaid diagram. Order in the array is render order, each one gets the
  same collapsible band as the built-in sections, and the user can remove one
  from its header — but only an agent adds them, by appending here; there is no
  UI to add one. Use this instead of a separate `tasks`/`markdown`/`metrics`/
  `diagram` canvas whenever the content belongs with this feature, not off in
  its own board. A task can have its own `sections` too, same shape, rendered
  after that task's Changes band — write a custom module for one specific
  task's page instead of the whole feature.
- **Modules are configurable at four levels.** Every band on a task's page —
  the built-ins `context`, `chats`, `changes`, `attachments`, `time`, and any
  custom `sections` entry that has its own `id` — can be turned off. So can
  every band on the feature board itself: `context` (the brief/links/materials
  band), `board` (the main task list, titled "Chats"), `manual`, `archived`,
  `time`, and the feature's own custom `sections`. Resolution order, most
  specific wins, default is shown:
  1. that task's own `TaskItem.moduleConfig` (in its canvas JSON) — feature-board
     bands don't have a task to check, so they skip straight to 2
  2. the feature's `FeatureData.moduleConfig` (applies to every task on that
     board, and to the feature board's own bands)
  3. the `aiCanvas.modules` VS Code setting — set it in user settings for every
     workspace (global level), or in this workspace's `.vscode/settings.json`
     to override it for just this folder/project (project level)

  `moduleConfig` is `{ [moduleId]: boolean }`, e.g. `{ "attachments": false }` to
  hide a task's attachments band without touching anything else on the board.
  A custom section without an `id` can't be targeted by config and always renders.
- **`time`** is the first built-in module: seconds spent with a task's page (or,
  with none open, the feature board itself) open and focused, added up on its
  own — `TaskItem.timeSpent` / `FeatureData.timeSpent`. Both are written by the
  extension from a webview heartbeat; don't set them by hand, and don't expect
  them to be exact to the second — they're a rough sense of where time went, not
  a timesheet. The feature board's Time band totals its own `timeSpent` plus
  every task's.
- `autoTitle: true` marks a feature the user started from the deck's
  new-feature slide (the "+" after the last canvas): its title is cut from the
  prompt until the first chat gets its Claude Code title, then the extension
  renames the board and drops the flag. Don't set or clear it.
- A task's own `autoTitle: true` works the same way for one task: typed into
  the board's composer as a long prompt, its full text goes to `note` and its
  title is a cut stand-in until its chat has a Claude Code title. If you are
  that chat, you can simply leave the title alone — it will be replaced. A
  rename by the user drops the flag.
- Custom canvases (`type: "custom"`) stay available for one-off mini-apps, but a
  feature's tasks, links and brief belong in one `feature` canvas, not spread
  across several boards.

### Linking the chat you are in

A feature canvas is the handover document for its feature, and half of that
handover is the conversation the decisions were made in. So: **the first time you
touch a `feature` canvas in a session, link it back to your own conversation**
— whether you created the canvas or picked up an existing one.

Do this with the sync script, not by hand-editing `links`:

```bash
node scripts/ai-canvas-sync.mjs link-chat --canvas <feature-canvas-id>
```

It resolves your own session id from the transcript Claude Code is writing (the
newest `.jsonl` under `~/.claude/projects/<workspace path, dashes for
non-alphanumerics>/`), and is safe to run more than once — it checks whether
this session is already linked before appending, so a task flipping to `done`
later in the same chat won't duplicate the link. If a task belongs to a
specific chat, link that instead of (or in addition to) the feature:

```bash
node scripts/ai-canvas-sync.mjs link-chat --canvas <canvas-id> --task <task-id>
```

That sets the task's `chatId` rather than appending to `links`, and refuses to
overwrite an existing `chatId` unless you pass `--force`.

Use the script over hand-editing JSON here specifically: linking is the step an
agent forgets most, precisely because it isn't the work itself — a script that
either runs or errors is more reliable than remembering.

- No transcript directory, or the script errors with "no Claude session
  directory found"? You are probably not running under Claude Code — skip the
  link instead of guessing an id.
- The same applies in reverse when you pick up a feature cold: read the existing
  `chat` links and `context` before planning, rather than re-deriving decisions
  that were already made.

## `type: "tasks"`

A task board with an automatic progress bar. Use this for tracking work you were
asked to do — create it up front, then flip `done` to `true` as you finish each item.

```json
{
  "id": "auth-refactor",
  "title": "Auth refactor",
  "type": "tasks",
  "icon": "checklist",
  "data": {
    "summary": "Moving session handling off cookies.",
    "showProgress": true,
    "groups": [
      {
        "id": "backend",
        "title": "Backend",
        "color": "#7aa2f7",
        "tasks": [
          { "id": "t1", "title": "Add token table migration", "done": true },
          {
            "id": "t2",
            "title": "Rewrite session middleware",
            "done": false,
            "note": "Blocked on the migration landing.",
            "tags": ["blocked"],
            "subtasks": [
              { "id": "t2a", "title": "Read path", "done": true },
              { "id": "t2b", "title": "Write path", "done": false }
            ]
          }
        ]
      }
    ]
  }
}
```

- `groups` is optional — a flat `"tasks": [...]` array works too.
- Every task needs a **stable** `id`. The user ticks boxes, adds tasks and edits
  descriptions in the UI, and the extension writes those changes back into this file by
  id. Do not renumber ids.
- **`title` is a name, not the task.** Keep it to a few words — a short label that
  reads at a glance in a board row, like "Merge links and materials". Everything
  else belongs in `note`. A row clamps to two lines and the editor tab is named
  from the first few words, so a title that runs to a sentence is unreadable in
  both places.
- `note` is the task's description. Clicking a row opens `title` and `note`
  together as one markdown document: the title is its `#` heading, the note is
  the body. Editing that heading renames the task, so a long title can be pasted
  in there and cut down to a name without losing anything. Put the detail an
  agent would need in the body, not in the heading.
- `progress` (0-100) on a task renders a thin bar for partially done work.
- The deck progress bar counts leaf tasks, so subtasks count individually.
- **A task with subtasks has no `done` of its own.** It is derived — done once every
  subtask is — so its checkbox is disabled in the UI, and the sync script's `done`
  command refuses it too, pointing you at the subtask ids instead. Only tick a leaf
  task (one with no `subtasks`).
- New tasks the user adds from the board come pre-seeded with the project's required
  subtasks (`aiCanvas.requiredSubtasks`, a VS Code setting — testing and reporting
  back by default), each with `"manual": true`. When you create a task yourself by
  writing the file, add the same subtasks by hand if the project has that setting
  configured, so the task can't be ticked done without them.
- `manual: true` on a subtask makes it a manual, human task instead of a subtask
  chat: a plain done/not-done card in its own "Manual tasks" section, with no
  `chatId`, no context bar, nothing agent-shaped about it at all. Clicking the card
  pops up its `note` as instructions to read, not a chat to open. Its popup has a
  "Run chat" button the user can click to hand it to an agent anyway — that clears
  `manual` and starts a chat for it, after which it renders and behaves like any
  other subtask chat. Only set `manual` on subtasks meant for the developer to do
  by hand; leave it off (or omit it) for anything you expect an agent to work. The
  popup's own edit button opens `note` in the same editor tab a task's description
  uses, so its content is editable there. Going the other way — a subtask chat back
  to `manual` — is only offered while it has no `chatId` yet; once a chat has
  actually started, converting it would just hide that chat, so don't set `manual`
  back on one by hand either.
- `attachments` is a list of workspace-relative file paths, shown as chips under the
  task. Users add them by dropping a file from the Explorer onto the row, or by
  pasting one into the description tab — you can read them, but there is no need to
  write this field yourself.
- `chatId` is a Claude Code session id, set when the user clicks a task's play
  button: a new chat if none was linked yet, the existing one otherwise. It is
  written by the extension — do not set it by hand.
- Tasks you add, finish, reopen or rewrite get a coloured dot on the board until
  the user opens or ticks them, so they can see what moved without rereading the
  list. It is derived from the file, so there is nothing for you to write — but it
  does mean a task whose `note` you keep rewriting will keep flagging itself.
- Two group flags drive where finished work goes. `"review": true` marks the
  review bucket and `"done": true` marks the done bucket; ticking a task moves it
  to the review bucket when the board has one, otherwise straight to done, and
  unticking sends it back to the first group with neither flag. Both are opt-in —
  with no flagged group, tasks never move on their own. Use the flags instead of
  re-filing tasks between groups by hand.
- The user can rename, add or remove groups from the board itself (the gear icon
  above the task list), and move a task to any group from a dropdown on its row —
  neither needs you, but if you're restructuring a board by hand, `groups` is a
  plain array and order is display order.
- A finished-but-unreviewed task (`done: true`, sitting in the review group) shows a
  small badge instead of a checkmark and strikethrough — the point is that it reads
  as "needs your attention", not "over". Don't try to make it look more finished
  than that; clicking the badge accepts it into done.
- A subtask renders as a chat row (see `chatId` above) and carries its own
  `approved` flag, separate from `done`: `done: true` means an agent finished it
  and it's waiting on the user, `approved: true` means the user has tried the
  chat and signed off on it as tested. The row's single status control cycles
  through all three — not started, done (yellow badge), approved (green check)
  — and reopening it (clicking the green check) clears `approved` again, since
  it needs to be retested. This is a user action; don't set `approved` yourself
  unless asked to, but the sync script has it if you need to script it:
  `node scripts/ai-canvas-sync.mjs approve --task <task-id>` (add `--unapprove`
  to clear it).
- **Finishing a task means `"done": true`, not moving it into the done bucket.**
  Work you complete belongs in review, where the user can look at it and accept
  it from the row; only the user promotes a task into the done group. A board
  that tracks agent work should therefore carry three groups — something like
  "Next", "In review" (`"review": true`) and "Done" (`"done": true`).
- When you finish a task, put what you actually did in its `note` before ticking
  it. That note is what the user reads in review, so it should say what changed
  and where, not just "done". Do this with the sync script rather than
  hand-editing `done`/`note` — it refuses to tick a task without a note:

  ```bash
  node scripts/ai-canvas-sync.mjs done --canvas <canvas-id> --task <task-id> --note "what changed"
  ```
- `changes` is the same story told visually, inside the task's own detail view
  (on a `feature` canvas — see above) or, on a plain `tasks` board, opened as a
  read-only tab:

  ```json
  {
    "id": "t2",
    "title": "Collapse address+payment into one endpoint",
    "done": true,
    "changes": {
      "summary": "Address and payment now post together, so the client makes one call instead of two and cannot land in a half-saved state.",
      "files": [
        { "path": "src/routes/checkout.ts", "what": "One handler for both steps; the old pair now forwards to it." },
        { "path": "src/db/orders.ts", "what": "Writes both records in a single transaction." }
      ]
    }
  }
  ```

  Write it for someone who will not read the diff: **no code, no diff syntax, no
  file-by-file changelog of every line.** `summary` says what the change does and
  why it matters, in a sentence or two. Each entry in `files` is one plain line
  about that file's part in it. Added and removed line counts come from `git`, so
  do not write numbers yourself — and do not list a file you did not actually
  touch, because a file git sees no change in is shown greyed as "no diff".
  `base` optionally names the ref to measure against; it defaults to `HEAD`.
  Clicking a file opens its diff in the editor, which is where code belongs. A
  file entry can also carry `line` — the line in the current file where this
  task's part of the change starts — so the diff opens scrolled there instead
  of at the top; leave it out and it opens at the file's first hunk instead.

  For a bug fix, add `repro`: plain-text steps that reproduce the bug (or verify
  the fix), one per line. With both `summary` and `repro` set, the card shows two
  tabs — "What changed" and "Steps to reproduce" — so the reader picks the view
  they need instead of scrolling one wall of text.

  The card can be collapsed (chevron in its header, state remembered per
  task). A task with `changes` gets a diff icon on its row in Work — clicking
  it opens that task's detail view on a `feature` canvas, or the read-only tab
  on a plain `tasks` board, same as clicking the row itself.

## `type: "rules"`

Standing instructions for agents on this project — "whenever X happens, do Y".
One board, toggled by the user, published to `<canvas root>/RULES.md`.

```json
{
  "id": "rules",
  "title": "Rules",
  "type": "rules",
  "icon": "law",
  "data": {
    "summary": "optional markdown intro",
    "rules": [
      {
        "id": "link-self",
        "when": "chat-start",
        "instruction": "Add a link to this chat on the feature canvas you are working on.",
        "enabled": true,
        "note": "Why the rule exists, for the human reading the board."
      }
    ]
  }
}
```

- `when` is one of `chat-start`, `feature-start`, `task-start`, `task-done`, `always`.
- `instruction` is written **to the agent** — imperative, specific enough to follow
  without the surrounding conversation.
- `enabled` defaults to `true`. The user toggles it from the board; a disabled rule
  stays visible but is not published.
- `note` is for the human, and is never published to `RULES.md`.

**Read `RULES.md` at the start of your work and follow the rules whose trigger
applies.** It is generated — never edit it; change the rules canvas instead and the
file follows. The `chat-start` rules may also arrive automatically, if the user has
installed the Claude Code SessionStart hook from the board.

To add a rule, append to `data.rules` with a fresh `id`. Do not silently disable or
delete one the user enabled.

## `type: "diagram"`

Mermaid, rendered in the theme's colours. Use it to explain how something works.

```json
{
  "id": "request-flow",
  "title": "Request flow",
  "type": "diagram",
  "icon": "type-hierarchy",
  "data": {
    "engine": "mermaid",
    "caption": "Where the auth token is checked.",
    "source": "flowchart LR\n  A[Browser] --> B[Edge]\n  B --> C{Token valid?}\n  C -- yes --> D[App]\n  C -- no --> E[Login]"
  }
}
```

Any Mermaid diagram type works: `flowchart`, `sequenceDiagram`, `stateDiagram-v2`,
`erDiagram`, `classDiagram`, `gantt`, `timeline`, `mindmap`.

## `type: "markdown"`

Notes, explanations, decision records. GitHub-flavoured markdown, fenced code
blocks included.

```json
{
  "id": "why-postgres",
  "title": "Why Postgres",
  "type": "markdown",
  "data": { "source": "# Decision\n\nWe picked Postgres because..." }
}
```

## `type: "metrics"`

Number tiles and progress bars — coverage, budgets, counts, rollout status.

```json
{
  "id": "migration-status",
  "title": "Migration status",
  "type": "metrics",
  "icon": "dashboard",
  "data": {
    "summary": "Legacy endpoints moved to v2.",
    "metrics": [
      { "label": "Endpoints migrated", "value": 34, "max": 51 },
      { "label": "Test coverage", "value": 78, "max": 100, "unit": "%", "color": "#9ece6a" },
      { "label": "Open bugs", "value": 3, "hint": "2 are cosmetic" }
    ]
  }
}
```

A metric with `max` renders as a progress bar; without `max` it renders as a
big number tile.

## `type: "custom"`

Escape hatch: your own HTML/CSS/JS, sandboxed in an iframe. Reach for this only
when the built-in types genuinely cannot express the thing.

**Put the code in real files, not in JSON strings.** Create a folder named after
the canvas next to its JSON and the extension picks it up with no configuration:

```
.ai-canvas/canvases/
  latency-explorer.json
  latency-explorer/
    index.html
    style.css
    script.js
```

```json
{
  "id": "latency-explorer",
  "title": "Latency explorer",
  "type": "custom",
  "data": {}
}
```

Point somewhere else with explicit paths, relative to `canvases/` and never
outside `.ai-canvas/`:

```json
{ "data": { "htmlFile": "shared/table.html", "cssFile": "shared/table.css", "jsFile": "shared/table.js" } }
```

Inline `html`, `css` and `js` strings still work and are fine for three or four
lines, but anything longer belongs in a file: escaped newlines are miserable to
read, diff and edit.

```json
{ "data": { "html": "<p id=\"out\"></p>", "js": "document.getElementById('out').textContent = 'hi';" } }
```

Saving any of those files re-renders the canvas.

The iframe has no network access and no access to the workspace. CSS variables
from the VS Code theme (`--vscode-*`) are available so custom canvases match the
editor. Users can turn scripts off with `aiCanvas.allowCustomScripts`.

## Working rules

1. **Create the canvas before you start**, not after. The point is that the user
   watches progress arrive.
2. **Update in place.** Rewrite the same file; do not create `tasks-v2.json`.
3. **Preserve ids** when rewriting, otherwise the user's own tick marks are lost.
4. **One canvas per feature or long-running task.** Before starting work, check
   whether a `feature` canvas for it already exists — if so, read its `context`
   and `links` first, then add tasks and update `context` there instead of
   creating a new board. A one-off ask that isn't tied to a feature can still get
   its own `tasks`/`markdown`/`diagram` canvas.
5. **Link your chat into the feature canvas once per session**, and fold what you
   decided back into `context` when you finish — the board, not the transcript,
   is what the next agent reads.
6. **Keep `order` sparse** (10, 20, 30) so canvases can be inserted later.
7. Write valid JSON — a malformed file is reported in the status bar and skipped.
