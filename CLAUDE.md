<!-- ai-canvas:start -->
## AI Canvas

This project renders live canvases — task boards with progress bars, Mermaid
diagrams, metric dashboards — from JSON files. Writing a file is the whole API.

- Work on a feature starts at its `feature` canvas in `.ai-canvas/canvases/`. Look for an
  existing one first and write there — its `context` brief, its tasks and its chat links belong
  in one board. Only a one-off ask unrelated to any feature gets a fresh `tasks` canvas.
- Read that canvas's `context` and `links` before planning, and fold what you decided back into
  `context` when you finish — the board is the handover, not the chat transcript.
- The first time you touch a feature canvas in a session, append your own chat to `data.links` as
  `{ "label": "Chat: <what it did>", "url": "vscode://anthropic.claude-code/open?session=<id>", "kind": "chat" }`.
  Your session id is the newest `.jsonl` file under `~/.claude/projects/<slug>/`, where `<slug>` is the
  workspace path with every non-alphanumeric character replaced by a dash.
  One link per session — check the id is not already there before appending.
- Create tasks with every item `"done": false`, then rewrite the file flipping items to `true` as
  you finish them, putting what you actually changed in each task's `note`. Keep task ids stable;
  the user ticks boxes in the UI and those live in the same file.
- Finishing a task means setting `"done": true` on it. It lands in the board's review group
  (`"review": true`) for the user to look at — never move a task into the done group yourself.
- When explaining how something works, add a `diagram` canvas instead of ASCII art.
- Read `.ai-canvas/RULES.md` if it exists and follow the rules whose trigger applies. It is
  generated from the `rules` canvas — change the canvas, never the file.
- Full format reference: `.ai-canvas/AGENTS.md`.
<!-- ai-canvas:end -->
