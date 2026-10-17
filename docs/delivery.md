# Delivery: mini apps on other devices

Status: spec for Delivery 1. The manifest part is implemented. The protocol is
not built yet: Delivery 2 builds the server, Delivery 3 and 4 build the phone players.

Orc on the Mac stays the place where mini apps live and are developed. Other
devices (phone browser, Orc Player on iPhone / Android, later TVs) connect to it
over the local network, receive the app bundle and reload it live.

## Manifest: `targets`

`manifest.json` of a `runtimeWeb` app gets an optional `targets` array:

```json
{
  "schemaVersion": 1,
  "id": "light-music",
  "kind": "runtimeWeb",
  "name": "Light Music",
  "entry": "index.html",
  "permissions": ["clipboard", "openURL"],
  "targets": ["mac", "ios", "android"]
}
```

| Target    | Meaning                                                    |
|-----------|------------------------------------------------------------|
| `mac`     | Inside Orc on the Mac. Always present, added if missing.   |
| `web`     | Any browser on the LAN (phone, tablet, TV browser).        |
| `ios`     | Orc Player on iPhone / iPad.                               |
| `android` | Orc Player on Android phones.                              |
| `tv`      | TVs (Android TV, Apple TV). Planned for later.             |

Rules (`DeliveryTarget` in `Sources/Orc/Models/AppModels.swift`):

- A missing `targets` means `["mac"]`, so existing apps are unchanged.
- Unknown names are dropped instead of failing the manifest, so a manifest
  written by a newer Orc still loads.
- Order is normalized to `mac, web, ios, android, tv`.
- Chat-built apps may set `targets` in the `orc-miniapp` artifact. On update an
  artifact without `targets` keeps the app's current targets.

### Permissions per target

On the Mac every permission is native. On a remote target each permission is one of:

- **native**: the device does it itself (its own clipboard, its own browser).
- **relayed**: the device sends a `bridge.call` to the paired Mac and Orc runs
  it there. Works only while the Mac is reachable.
- **unavailable**: the call is rejected with `unavailable_on_target`. These are
  the permissions that would let a phone control the Mac.

| Permission          | Remote target |
|---------------------|---------------|
| `clipboard`         | native        |
| `clipboardRead`     | native        |
| `openURL`           | native        |
| `tasks`             | relayed       |
| `workers`           | relayed       |
| `activeAppsRead`    | relayed       |
| `storageRead`       | relayed       |
| `containerTools`    | relayed       |
| `reloadApps`        | relayed       |
| `activeAppsControl` | unavailable   |
| `openApp`           | unavailable   |
| `revealPath`        | unavailable   |
| `terminal`          | unavailable   |

`DeliveryTarget.availability(of:)` is the single source of this table, and
`RuntimeWebAppManifest.unavailablePermissions(on:)` lists the gaps for an app.
The Devices panel uses it to warn before an app goes to a device.

### Backend

The backend process always runs on the Mac. A remote device reaches it through
Orc's proxy (`/apps/<id>/api/*`, or the whole app for `servesUI: true`), so an
app with a backend works on a device only while the Mac is online. Standalone
export (later phase) has to decide per app where the backend goes.

## Protocol v1

### Discovery

- Orc advertises Bonjour service `_orc._tcp` with TXT `v=1`, `name=<Mac name>`,
  `id=<install id>`.
- A browser target has no Bonjour, so it opens the URL from the QR code.
- The server is **off by default**. It is turned on in the Devices panel and
  listens only on LAN interfaces, never on a public address.

### Pairing

1. The Devices panel shows a QR code and a 6-digit code. Each code works once
   and expires after 2 minutes.
   QR content: `orc://pair?host=<ip>&port=<port>&code=<code>` (the browser
   variant is `http://<ip>:<port>/pair?code=<code>`).
2. The device sends `POST /v1/pair` with `{code, deviceName, platform}`.
3. Orc replies `{deviceId, token}`. The Player stores the token in Keychain /
   Keystore; the browser stores it in an `HttpOnly` cookie.
4. The device appears in the Devices panel, where it can be revoked. Revoking
   invalidates the token and closes its socket with `revoked`.

Pairing attempts are rate limited per IP. Every request other than `/v1/pair`
needs `Authorization: Bearer <token>` or the cookie.

v1 runs over plain HTTP on the LAN with the token as the only protection. TLS
with a self-signed certificate pinned through a fingerprint in the QR code is an
open question for the Player (browsers would reject such a certificate).

### HTTP

| Route                                | Purpose                                                                     |
|--------------------------------------|-----------------------------------------------------------------------------|
| `POST /v1/pair`                      | Pairing, see above.                                                         |
| `GET /v1/apps`                       | Apps whose `targets` include this device's platform: `{id, name, icon, version, unavailable: [permission]}`. |
| `GET /v1/apps/<id>/manifest`         | The app's manifest.                                                         |
| `GET /apps/<id>/<path>`              | App files, with `ETag` = app version.                                       |
| `ANY /apps/<id>/api/<path>`          | Proxy to the app backend (started on demand; the first run still needs approval on the Mac). |
| `GET /orc-bridge.js`                 | `window.orc` shim for browser targets.                                      |

`version` is the app's `runtimeVersionToken`, the same value that drives reload on the Mac.

### WebSocket `/v1/socket`

JSON messages `{ "type": ..., ... }`. A message that expects a reply carries an `id`.

Device to Mac:

| Type          | Fields                                                     |
|---------------|------------------------------------------------------------|
| `hello`       | `token, deviceId, platform, playerVersion, protocol: 1`    |
| `opened`      | `appId` (the app now in front, shown in Devices)           |
| `log`         | `appId, level, args, ts` (`console.*` from the device)     |
| `bridge.call` | `id, appId, method, params`                                |
| `ping`        |                                                            |

Mac to device:

| Type            | Fields                                                   |
|-----------------|----------------------------------------------------------|
| `welcome`       | `macName, protocol: 1`                                   |
| `apps.changed`  | `apps` (same shape as `GET /v1/apps`)                    |
| `reload`        | `appId, version` (files changed, refetch and reload)     |
| `open`          | `appId` (Deploy button: bring this app to front)         |
| `bridge.result` | `id, ok, result` or `id, ok: false, error: {code, message}` |
| `revoked`       |                                                          |
| `pong`          |                                                          |

A `hello` with a wrong protocol version gets `bridge.result`-style error
`protocol_mismatch` and the socket closes.

### Bridge on the device

The Player (and `/orc-bridge.js` in a browser) injects `window.orc` with the
same method names as on the Mac.

- `getCapabilities()` adds `target` and an `availability` map, so an app can
  hide features that are not there.
- Native methods run on the device.
- Relayed methods become `bridge.call`, and Orc checks the app's permissions
  exactly as for the Mac webview.
- Unavailable methods reject with `unavailable_on_target`.
- `window.orc.backend.fetch` goes to `/apps/<id>/api/...`.

Error codes: `unavailable_on_target`, `permission_denied`, `mac_offline`,
`backend_not_approved`, `protocol_mismatch`, `revoked`.

### Offline

The Player keeps the last downloaded bundle per app. Without the Mac, the app
opens from cache; relayed calls and backend requests fail with `mac_offline`.

## Phases

1. Targets and this spec (done here).
2. LAN server, pairing, QR, Devices panel, hot reload, logs. Browser target works.
3. Orc Player for iPhone.
4. Orc Player for Android phones.
5. Later: PWA packaging, TVs, standalone export (Capacitor).
