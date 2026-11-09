# Connectors

Outside accounts the user connects once in Orc and apps use through Orc. First connector: Productive.

## Safety model

- **The token stays in Orc.** Settings → Connectors saves it in `~/Library/Application Support/OrcPM/Connectors/<id>.json`
  (folder 0700, file 0600), like the GitHub token. Not the Keychain: Orc is ad-hoc signed, so every rebuild would ask
  for the login password again. Move to the Keychain together with the GitHub token once Orc has a Developer ID.
- **Apps never see it.** A page calls `window.orc.connections.request(...)`; Orc adds `X-Auth-Token` and
  `X-Organization-Id` and returns only the status and body. App backends run in `sandbox-exec` without read access to
  `OrcPM/Connectors`.
- **Declared, then approved.** An app lists the connector in its manifest's `connections`. The first request asks the user
  (Allow / Don't Allow) once per app and access level; Settings → Connectors lists approved apps with Revoke.
- **One address, narrow writes.** Requests go only to the connector's base URL. Paths must be plain (`/tasks/12`, no `..`,
  `?`, `//`). `read` allows GET only. `write` adds a fixed list per connector (`ConnectorPolicy`); for Productive:
  `POST /time_entries`, `PATCH /time_entries/{id}`, `POST /timers`, `PATCH /timers/{id}/stop`, and `PATCH /tasks/{id}`
  changing only `relationships.workflow_status`. No deletes, no other edits.
- **Rate limit.** 30 requests per 10 seconds per app and connector (Productive allows 100 per token).
- Mac only: `connectorStatus` / `connectorRequest` are not relayed to paired devices.

## Manifest

```json
"connections": [
  { "id": "productive", "access": "write", "reason": "Shown in the approval question" }
]
```

A bare string (`"productive"`) means read access. Unknown connectors are dropped, so manifests from newer Orc builds load.

## Page API

```js
const s = await orc.connections.status('productive')
// {connected, approved, access, personId, personName, organizationId, organizationName}
const r = await orc.connections.request('productive', {
  method: 'GET', path: '/tasks',
  query: { 'filter[assignee_id]': s.personId, 'filter[status]': 1, include: 'project,workflow_status' },
})
// {status, ok, body}
```

## Code

- Model and policy: `Sources/Orc/Models/Connectors.swift`
- Accounts, approval, requests: `Sources/Orc/Services/ConnectorService.swift`
- Bridge: `RuntimeBridgeDispatcher` (`connectorStatus`, `connectorRequest`), JS in `RuntimeWebAppHostView`
- Settings page: `Sources/Orc/Views/ConnectorsSettingsView.swift`
- Chat builder prompt: `AgentInstructions` (connections bullet)
- Tests: `Tests/OrcTests/ConnectorTests.swift`

## Adding a connector

Case in `ConnectorID` (title, icon, base URL), headers in `ConnectorService.send`, identity lookup in `connect`,
its write list in `ConnectorPolicy.check`, tests, the prompt bullet and this page.

## First user: Notes

`notes/js/productive.js`: **Sync Productive** in the sidebar (and the `syncProductive` chat tool) imports open tasks
assigned to the user into a "Productive" page, one heading per project. Running a Productive to-do's timer in Notes runs a
Productive timer on one time entry per task and day and moves a not-started task to its workflow's first started status.
A Productive timer started elsewhere shows in the island as the `productive` activity with a Stop button; stopping the
linked timer in Productive pauses the task in Notes.
