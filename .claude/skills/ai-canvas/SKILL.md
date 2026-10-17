---
name: ai-canvas
description: Create and update live visual canvases in the user's editor - feature boards (tasks + chat links + brief in one place), task boards with progress bars, Mermaid diagrams, metric dashboards, markdown notes - by writing JSON files into .ai-canvas/canvases/. Use this INSTEAD of printing a plain-text checklist or an ASCII diagram whenever the user asks for a task list, a plan, progress tracking, "track this", "make me a checklist", "show me a diagram", "explain how X works visually", "dashboard", or "status". Also use it proactively at the start of any multi-step task, or when starting work on a feature, so the user can watch progress arrive, and update it after each step.
---

# AI Canvas

The user has the AI Canvas extension installed. Anything you write to
`.ai-canvas/canvases/<id>.json` shows up in their editor immediately as a live
mini-app. A single file write is the whole API — there is no command to run and
no server to start.

## When to reach for it

| Situation | Canvas |
| --- | --- |
| Starting work on a feature, or a long-running task | `feature`, created **before** you begin — check first whether one already exists for it |
| A quick, standalone multi-step task not tied to any feature | `tasks` |
| "Explain how X works" | `diagram` |
| Coverage, counts, budgets, rollout status | `metrics` |
| A decision record, a walkthrough | `markdown` |
| A standing instruction agents must follow | `rules` |
| Something none of the above can express | `custom` |

Prefer a canvas over a chat-only checklist. The point is that the user watches
the progress bar move while you work, without reading the transcript.

**Before creating a new canvas for a feature, look for an existing `feature`
canvas with a matching title or id first** — add tasks and extend `context`
there rather than starting a new board. A feature's tasks, its brief, and links
to the chats/docs around it belong in one place, not scattered across boards.

## Workflow

1. Write the canvas file **first**, with every task `"done": false`.
2. Do a step.
3. Rewrite the same file with that task flipped to `"done": true`, and its `note`
   saying what you changed. It lands in the review bucket for the user to accept;
   don't move it into the done group yourself. Keep every id identical — the user
   may have ticked boxes themselves, and ids are how those ticks survive.
4. Repeat. Do not create `tasks-v2.json`; update in place.

If `.ai-canvas/AGENTS.md` exists in the project, it is the authoritative format
reference — read it. What follows is the short version.

## Envelope

```json
{
  "id": "auth-refactor",
  "title": "Auth refactor",
  "type": "tasks",
  "icon": "checklist",
  "order": 10,
  "description": "optional subtitle",
  "data": {}
}
```

`id` must match the file name and be lowercase `a-z0-9._-`. `type` is one of
`feature`, `tasks`, `diagram`, `markdown`, `metrics`, `rules`, `custom`. `icon` is a codicon name.
`order` sets deck position — keep it sparse (10, 20, 30). `createdAt` and
`updatedAt` are stamped by the extension; omit them.

## `feature`

One canvas per feature: its brief, its tasks, and links to the chats/docs
around it, all in one place.

```json
{
  "data": {
    "summary": "one-line status, always visible",
    "context": "# Full brief\n\nAs long as it needs to be — problem, approach, constraints.",
    "links": [
      { "label": "Design discussion", "url": "https://claude.ai/chat/...", "kind": "chat" }
    ],
    "materials": [
      { "label": "Spec doc", "url": "https://..." },
      { "label": "Old flow screenshot", "path": "docs/old-flow.png" }
    ],
    "groups": [
      { "id": "backend", "title": "Backend", "tasks": [{ "id": "t1", "title": "...", "done": false }] }
    ]
  }
}
```

`context` is the full markdown brief, read-only in the UI: a collapsible section
with one "Edit" button that opens it as a real editor tab (backed by a virtual
document, not a file on disk — writes land back in this `context` field).
`links` are plain `label` + `url` (`kind`: `chat` | `doc` | `other` — picks the
icon, and `chat` renders orange) — this is where a Claude chat about the feature
goes, **including the one you are in right now** (see below). Point a chat link at
`vscode://anthropic.claude-code/open?session=<id>` (or the bare session id, the
file name under `~/.claude/projects/<slug>/`) and it reopens that chat in the
editor rather than the browser. `materials` are supporting files (`path`,
workspace-relative) or external references (`url`) — one or the other, not both.
On a feature board every task is one chat: write a flat `data.tasks` list (no
`groups`, no container tasks), each item's status is not started / `done` (needs
review) / `approved`, `manual: true` makes it a manual task and `archived: true`
puts it in the collapsed Archived band. Clicking a task opens its view (context
`note`, a Chats band of chat cards with context meters — `chatId` is the current
one, `chats` the earlier ones — and `changes`) and its chat; focusing a chat tab opens its
task. A task added from the board opens a new chat with the task prompt. Feature-wide chat links stay
in `links` as a record but are not shown. The remaining links and
all materials render together at the top of the Context band, above the
brief, as chips iconed by whether they are a workspace file or an external
page.
Task fields (`note`, `changes`, `chatId`, stable ids) work exactly like `tasks`
below; `groups` and the review/done buckets are for `tasks` boards only.
`sections` adds your own bands after Work instead of a separate canvas: each
entry is `{ id?, title, type, data }` with `type` one of `markdown` | `metrics` |
`diagram` and `data` the same shape that type's standalone canvas uses (below).
Only you add these, by appending here — the user can remove one from its
header, but there's no UI to add one. A task can carry its own `sections`
too, rendered after its Changes band.
Any module on a task's page — built-in (`context`, `chats`, `changes`,
`attachments`, `time`) or a custom section with an `id` — can be hidden with a
`moduleConfig: { [id]: false }` on the task or the feature, or globally/per-folder
via the `aiCanvas.modules` VS Code setting. Task beats feature beats setting.
The feature board's own bands (`context`, `board`, `manual`, `archived`, `time`)
follow the same feature/setting resolution (no task level for those).
`time` is tracked automatically — seconds the task's page, or with none open the
feature board, was visible and focused — in `TaskItem.timeSpent` /
`FeatureData.timeSpent`. Don't set these by hand.

### Link the chat you are in

The first time you touch a `feature` canvas in a session — whether you just
created it or picked up an existing one — link this conversation to it, so the
next person or agent opening the board can read how the work got here. Use the
sync script, not a hand-written `links` entry:

```bash
node scripts/ai-canvas-sync.mjs link-chat --canvas <feature-canvas-id>
```

It resolves your session id itself (newest `.jsonl` under
`~/.claude/projects/<slug>/`), skips writing if this session is already linked,
and is safe to run again on every task tick. To link a specific task's chat
instead of the feature-level one:

```bash
node scripts/ai-canvas-sync.mjs link-chat --canvas <canvas-id> --task <task-id>
```

And to finish a task:

```bash
node scripts/ai-canvas-sync.mjs done --canvas <canvas-id> --task <task-id> --note "what changed"
```

Run the script instead of hand-editing JSON for these three writes — linking
and status are exactly the steps an agent forgets, since they're bookkeeping
around the real work, not the work itself. The script either does it or fails
loudly; it does not depend on remembering.

## `tasks`

```json
{
  "data": {
    "summary": "optional markdown intro",
    "showProgress": true,
    "groups": [
      {
        "id": "backend",
        "title": "Backend",
        "color": "#7aa2f7",
        "tasks": [
          { "id": "t1", "title": "Add the migration", "done": true },
          {
            "id": "t2",
            "title": "Rewrite session middleware",
            "done": false,
            "note": "Blocked on the migration landing.",
            "tags": ["blocked"],
            "progress": 40,
            "subtasks": [{ "id": "t2a", "title": "Read path", "done": true }]
          }
        ]
      }
    ]
  }
}
```

`groups` is optional — a flat `"tasks": [...]` works. The progress bar counts
leaf tasks, so subtasks count individually. **`title` is a name, not the task** — a
few words that read at a glance in a row ("Merge links and materials"); rows clamp
to two lines. `note` is the description, and it travels with the task when the user
drags it into a chat — put every bit of detail there. On a `tasks` canvas, clicking
a row opens the two as one markdown document, `title` as its `#` heading and `note`
as the body, so editing that heading renames the task. On a `feature` canvas, it
opens the task's own full-screen detail view instead, with `title` and `note`
editable right there. `attachments` (workspace-relative paths) are files the user
dropped onto the row or pasted into its description — read them if present, no
need to write them.

`changes` is what the task did, rendered inside that same task detail view (or,
on a `tasks` canvas, opened as a read-only tab):

```json
{
  "changes": {
    "summary": "Address and payment now post together, so the client makes one call instead of two.",
    "files": [
      { "path": "src/routes/checkout.ts", "what": "One handler for both steps." }
    ]
  }
}
```

Write it for someone who will not read the diff — **no code, no diff syntax**, one
plain line per file. Line counts come from `git`, so never write numbers yourself,
and never list a file you did not touch (it renders greyed as "no diff").
Tasks you add, finish or rewrite get a coloured dot on the board until the user
opens or ticks them — derived from the file, nothing for you to write.
Flag one group `"review": true` and one `"done": true`: ticking a task moves it
to the review bucket (or straight to done when there is no review group), and
unticking moves it back to the first unflagged group — don't hand-move tasks
between groups yourself when these flags are set. **Finishing a task means
setting `"done": true` on it; it lands in review, and only the user accepts it
into the done group.** Write what you actually changed into the task's `note`
before you tick it — that note is what the user reads in review.
A task with `subtasks` has no `done` of its own — it's derived, done once every
subtask is, so only tick leaf tasks. New tasks the board's own composer creates
come pre-seeded with the project's required subtasks (`aiCanvas.requiredSubtasks`
setting); match that when you add a task by hand. `done --task <id>` on the sync
script refuses a task that has subtasks and points you at their ids instead.
A subtask is a chat row with its own `approved` flag beyond `done`: `done` is
the agent saying it's finished, `approved` is the user saying they tried the
chat and it's tested — a separate, later step, and the one that answers "how do
I mark this task-chat tested and approved?". It is a user action (the row's
status control cycles not-started -> done -> approved, and reopening clears
`approved`); script it with `approve --task <id>` (`--unapprove` to clear).
`manual: true` on a subtask makes it a plain human checklist card instead — no
chat, own "Manual tasks" section, opens a popup with its `note` as instructions
rather than a chat. That's what `aiCanvas.requiredSubtasks` seeds. The popup's
"Run chat" button clears `manual` and starts a chat for it, turning it into an
ordinary subtask chat. Its content is editable via the popup's edit button
(same note-editor tab). Going back — chat to manual — only works while the
subtask has no `chatId` yet.

## `rules`

Standing instructions for agents on this project.

```json
{
  "data": {
    "summary": "optional intro",
    "rules": [
      {
        "id": "link-self",
        "when": "chat-start",
        "instruction": "Add a link to this chat on the feature canvas you are working on.",
        "enabled": true,
        "note": "why it exists, for the human"
      }
    ]
  }
}
```

`when` is `chat-start` | `feature-start` | `task-start` | `task-done` | `always`.
Enabled rules are published to `.ai-canvas/RULES.md` — **read that file and follow
the rules whose trigger applies to what you are doing.** It is generated, so edit
the canvas, never the file. `note` is for the human and is not published.

## `diagram`

```json
{
  "data": {
    "engine": "mermaid",
    "caption": "optional",
    "source": "flowchart LR\n  A[Browser] --> B{Token valid?}\n  B -- yes --> C[App]\n  B -- no --> D[Login]"
  }
}
```

Any Mermaid type: `flowchart`, `sequenceDiagram`, `stateDiagram-v2`, `erDiagram`,
`classDiagram`, `gantt`, `timeline`, `mindmap`.

## `markdown`

```json
{ "data": { "source": "# Decision\n\nWe picked Postgres because..." } }
```

## `metrics`

```json
{
  "data": {
    "summary": "optional",
    "metrics": [
      { "label": "Endpoints migrated", "value": 34, "max": 51 },
      { "label": "Coverage", "value": 78, "max": 100, "unit": "%", "color": "#9ece6a" },
      { "label": "Open bugs", "value": 3, "hint": "2 are cosmetic" }
    ]
  }
}
```

With `max` a metric renders as a bar, without it as a big number tile.

## `custom`

Your own HTML/CSS/JS, sandboxed. **Write real files, not JSON strings** — create a
folder named after the canvas beside its JSON and it is picked up automatically:

```
.ai-canvas/canvases/latency-explorer.json     ->  { "type": "custom", "data": {} }
.ai-canvas/canvases/latency-explorer/index.html
.ai-canvas/canvases/latency-explorer/style.css
.ai-canvas/canvases/latency-explorer/script.js
```

Explicit paths work too (`"htmlFile"`, `"cssFile"`, `"jsFile"`, relative to
`canvases/`), and short inline `html`/`css`/`js` strings are fine for a few lines.

Sandboxed iframe: no network, no workspace access. `--vscode-*` theme variables
are injected, so match the editor's colours. Use this only when the built-in
types genuinely cannot express the thing.

## Rules

- Create the folder with `mkdir -p .ai-canvas/canvases` if it does not exist.
- Valid JSON only — a malformed file is skipped and reported in the status bar.
- Preserve task ids across rewrites.
- One canvas per feature: its tasks, brief and chat links live in one `feature`
  canvas, not spread across separate `tasks`/`markdown` boards. Unrelated
  concerns (e.g. a diagram explaining the design) still get their own canvas.
- Working on a feature canvas: run `node scripts/ai-canvas-sync.mjs link-chat
  --canvas <id>` once per session, and keep `context` current — read it before
  you start, and fold what you decided into it when you finish, so the board is
  the handover, not the chat.
- Tell the user the canvas exists the first time you make one, then stop
  narrating it — they can see it.
