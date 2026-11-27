# Connectors

Outside accounts the user connects once in Orc and apps use through Orc. Connectors: Productive, Instagram.

## Safety model

- **The token stays in Orc.** Settings → Connectors saves it in `~/Library/Application Support/OrcPM/Connectors/<id>.json`
  (folder 0700, file 0600), like the GitHub token. Not the Keychain: Orc is ad-hoc signed, so every rebuild would ask
  for the login password again. Move to the Keychain together with the GitHub token once Orc has a Developer ID.
- **Apps never see it.** A page calls `window.orc.connections.request(...)`; Orc adds `X-Auth-Token` and
  `X-Organization-Id` (Productive) or `Authorization: Bearer` (Instagram) and returns only the status and body. Any copy
  of the token in a response (Graph API paging links carry `access_token=`) is replaced with `[token]`, and an
  `access_token` in the app's query is dropped. App backends run in `sandbox-exec` without read access to
  `OrcPM/Connectors`.
- **Declared, then approved.** An app lists the connector in its manifest's `connections`. The first request asks the user
  (Allow / Don't Allow) once per app and access level; Settings → Connectors lists approved apps with Revoke.
- **One address, narrow writes.** Requests go only to the connector's base URL. Paths must be plain (`/tasks/12`, no `..`,
  `?`, `//`). `read` allows GET only. `write` adds a fixed list per connector (`ConnectorPolicy`); for Productive:
  `POST /time_entries`, `PATCH /time_entries/{id}`, `POST /timers`, `PATCH /timers/{id}/stop`, and `PATCH /tasks/{id}`
  changing only `relationships.workflow_status`. No deletes, no other edits. For Instagram see below.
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

## Instagram

Base URL `https://graph.facebook.com/v21.0` (Instagram Graph API, Content Publishing). Settings → Connectors → Instagram
takes a long-lived access token, the numeric Instagram professional account id and, optionally, the public media address
(below). Connecting checks the token with `GET /{account-id}?fields=id,username`.

`orc.connections.status('instagram')` returns `{connected, approved, access, accountId, username, publicUrls}`;
`publicUrls` says whether the public media address is set. No token.

Writes (`access: "write"`), all `POST` to the connected account only, every body field checked by name and type
(`ConnectorPolicy.checkInstagramWrite`); Orc sends them form-encoded:

- `/{account-id}/media` with exactly one of
  - `{image_url, caption?}` (a single photo; JPEG),
  - `{video_url, media_type: "REELS", caption?, share_to_feed?}`,
  - `{image_url, is_carousel_item: true}` or `{video_url, media_type: "VIDEO", is_carousel_item: true}` (carousel items),
  - `{media_type: "CAROUSEL", children: "id,id,…" (2–10), caption?}`.
  URLs must be plain `https`; captions at most 2200 characters.
- `/{account-id}/media_publish` with only `{creation_id}`.

Anything else is refused: comments, deletes, stories, tags, other accounts, other fields. `GET` stays open with read
access, so a page can poll a video container: `request('instagram', {path: '/{container-id}', query: {fields: 'status_code'}})`
until `FINISHED`.

### Public media links

The Graph API fetches photos and videos only from public URLs; it does not accept uploads. Orc gives a page a link to
one library file at a time:

```js
const { url, kind, expiresAt } = await orc.media.publicUrl(mediaId) // needs the media permission and connections: instagram
await orc.media.closePublicUrls()                                   // or closePublicUrls(mediaId)
```

How it works (`Sources/Orc/Services/MediaShareServer.swift`):

- Orc listens on `127.0.0.1:47821` **only while a link is open** and stops when the last one closes. It answers only
  `GET`/`HEAD /m/<token>/media.<jpg|mp4|mov>`; every other path is 404. There is no listing and no way to reach other
  library files.
- Each link has its own random 256-bit token, belongs to the app that asked, and lives at most 30 minutes. Orc closes the
  app's links as soon as `media_publish` succeeds; Planner also closes them when publishing fails. At most 10 open links
  per app (a carousel).
- Instagram takes JPEG only: other images are re-encoded once (longest side 2160 px) into a private temporary copy that is
  deleted with the link. Video must be MP4 or MOV.
- The user exposes that port through a tunnel they run and trust, for example
  `cloudflared tunnel --url http://127.0.0.1:47821`, and enters its https address in Settings → Connectors → Instagram.
  Free tunnels change address on each run; update it there.
- The first `publicUrl` (or Instagram request) asks the user to allow the app, like any connector.

**Privacy trade-off.** While a link is open, anyone who has the exact URL can download that one file: Instagram, the
tunnel provider (which relays the bytes) and anyone the URL leaks to. Mitigations: an unguessable token, one file per link,
30-minute lifetime, closed right after publishing, nothing else served, `Cache-Control: no-store` and `X-Robots-Tag: noindex`.
Orc never uploads the user's library anywhere; when the tunnel is not running, nothing is reachable from outside.
Alternatives not built: a user-supplied S3 bucket with presigned URLs (needs AWS signing and leaves a copy in the bucket),
or a hosted relay (a third party would hold the media).

## Code

- Model and policy: `Sources/Orc/Models/Connectors.swift`
- Public media links: `Sources/Orc/Services/MediaShareServer.swift` (`MediaShareRegistry` is the pure part)
- Accounts, approval, requests: `Sources/Orc/Services/ConnectorService.swift`
- Bridge: `RuntimeBridgeDispatcher` (`connectorStatus`, `connectorRequest`), JS in `RuntimeWebAppHostView`
- Settings page: `Sources/Orc/Views/ConnectorsSettingsView.swift`
- Chat builder prompt: `AgentInstructions` (connections bullet)
- Tests: `Tests/OrcTests/ConnectorTests.swift`, `Tests/OrcTests/InstagramConnectorTests.swift`

## Adding a connector

Case in `ConnectorID` (title, icon, base URL), headers in `ConnectorService.send`, identity lookup in `connect`
(Instagram has its own `connectInstagram`), the approval text in `approve`, its Settings card,
its write list in `ConnectorPolicy.check`, tests, the prompt bullet and this page.

## First user: Notes

`notes/js/productive.js`: **Sync Productive** in the sidebar (and the `syncProductive` chat tool) imports open tasks
assigned to the user into a "Productive" page, one heading per project. Running a Productive to-do's timer in Notes runs a
Productive timer on one time entry per task and day and moves a not-started task to its workflow's first started status.
A Productive timer started elsewhere shows in the island as the `productive` activity with a Stop button; stopping the
linked timer in Productive pauses the task in Notes.

## First user of Instagram: Planner

`planner/js/publish.js`: **Publish** on a scheduled post with media uses the Instagram adapter when the account is
connected with write access and the public media address is set; otherwise it copies the caption and opens Instagram
(the person then taps Mark as published). The adapter asks for a public link per file, creates one container (or carousel
items one at a time, then the carousel), waits for video containers to reach `FINISHED` (every 3 s, up to about 5 minutes)
and calls `media_publish`.
