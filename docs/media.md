# Media library

One place for images, video, audio, links and other files that every app can use. Lives in
`~/Library/Application Support/OrcPM/Media/` (`files/<id>.<ext>` plus `index.json`), beside `Apps/` and `Data/`, not inside
them. Removing, trashing or reinstalling an app never touches it.

## Rules

- **Permission.** The manifest lists `"media"` in `permissions`. Mac only (not relayed to paired devices).
- **Shared reads, owned writes.** Any app with the permission lists and reads every file. `update` and `delete` work only
  on files the same app id added.
- **`mediaManage`** (with `media`) lets an app rename, retag and delete files of any app, and create, rename, recolour, delete and fill groups, and read link previews. Only the Library app declares it.
- **Groups (collections).** The user's own sets (characters, references, link collections). An item can sit in several groups; deleting a group keeps its items; deleting an item removes it from every group. Other apps may read groups and filter `list` by `collectionId`, never edit them.
- **Links.** An item of kind `link` with `url` (http or https only), `name` as the title and an optional small preview picture (at most 2 MB). The same address is stored once. It has no real file: `bytes` is the size of a tiny descriptor.
- **Notes.** Any item may carry `note` (up to 2000 characters), such as the prompt of a generated image.
- **One copy per content.** Files are keyed by SHA-256. A repeat `put` returns the existing item (`duplicate: true`) and
  merges the tags.
- **Limits.** `put` up to 200 MB, `get` up to 64 MB (it returns a data URL). Tags: lowercase, at most 20, 40 characters.
- **Safe names.** Names lose any path part. The file on disk is `<uuid>.<ext>`, never the given name.
- **Unreadable index** is moved aside (`index.unreadable-<time>.json`), never overwritten. Index rows whose file is gone
  are dropped on load.

## Page API

```js
const item = await orc.media.put(dataURL, { name: 'cat.png', tags: ['pets'] })
// {id, name, mime, kind: 'image'|'video'|'audio'|'link'|'file', bytes, sha256, createdAt (ms), app, tags, url?, note?, hasThumbnail?}
const { items, total } = await orc.media.list({ kind: 'image', tag: 'pets', query: 'cat', limit: 50, offset: 0 })
const { item, dataURL } = await orc.media.get(id)
const r = await orc.media.importFile('Downloads/clip.mkv', { name: 'Clip.mkv', tags: ['youtube'] })
// {item, duplicate}: copies a file from the app's own data folder (APFS clone, no extra space; up to 8 GB)
await orc.media.update(id, { name: 'new.png', tags: ['a'] })
await orc.media.delete(id)

// Links (the preview picture comes back from get() as dataURL)
const link = await orc.media.addLink('https://example.com/board', { title: 'Mood board', thumbnail: dataURL, note: 'autumn', tags: ['ref'] })
await orc.media.update(link.id, { url: 'https://example.com/new', thumbnail: null })   // null drops the picture

// Groups: read for everyone, write only with mediaManage (the Library app)
const groups = await orc.media.listCollections({ itemId? })   // [{id, name, count, tint?, covers: [ids]}]
const { items } = await orc.media.list({ collectionId: groups[0].id })
await orc.media.createCollection('Characters', { tint: 'rose' })   // tints: rose amber sage teal sky plum stone
await orc.media.updateCollection(id, { name?, tint? })             // renameCollection(id, name) still works
await orc.media.setMembership(id, itemIdOrArray, true)             // false takes items out; the items stay in the library
await orc.media.deleteCollection(id)
await orc.media.linkPreview('https://example.com')                 // mediaManage: {url, title?, site?, thumbnail?}
```

Image generation (separate `imageGeneration` permission): `orc.ai.generateImage({prompt, images?, transparent?, aspect?})`,
`aspect` is `1:1`, `4:5`, `3:4`, `9:16`, `16:9` or `3:2` and only asks for that framing.

Errors carry a `code`: `permission_denied`, `invalid_parameters`, `too_large`, `not_found`, `missing_file`, `already_exists` (group name), `fetch_failed` (link preview).

## Apps that use it

- Photo Editor: Save to Library, Open and Place from Library.
- YouTube Downloader: every finished download and conversion is imported (`importFile`) by the page, which polls the
  backend's `/api/media-pending` and confirms with `/api/media-saved`. Its own Downloads folder stays as the working copy
  for the player, converter and previews.
- Instagram Video: "Зберегти відео" first stores the downloaded file in the library with `orc.media.put` (tags
  `instagram`, `download`, `video`), then offers the usual save dialog. Files are at most 100 MB, so `put` fits.
- Library: browses and manages everything (`mediaManage`). Groups in the sidebar (drag items onto a group, drag onto Everything to take them out of the open group, multi-select with the tick or Cmd-click), links (Add link, paste or drop an address; title and picture are read from the page), and Create, which generates images with `imageGeneration` and saves them with the tags `generated` and `image`, the prompt as the note, and optionally into a group. Batch rename: select items, press Rename…, set a pattern with `{name}` `{date}` `{project}` `{n}` `{kind}` `{app}` (number start, digits and order are options; extensions are kept), check the live preview, apply, and use Undo rename in the header (the last batch, kept in the app's localStorage; logic in `js/rename.js`). Reference pictures can be dragged into the Create panel. `GENERATORS` in `js/app.js` is the registry. Video (From text, or From a picture of the library, 5 or 10 s, 16:9, 9:16 or 1:1) goes through a job queue (queued, running, failed with Try again; two run at once, eight at most) and saves with the tags `generated` and `video`. It stays switched off, with a notice, until the host provides `orc.ai.generateVideo({prompt, image?, aspect, duration})`, which must resolve to `{dataURL}` or `{relativePath}` (a file in the app's `ORC_APP_DATA`, saved with `orc.media.importFile`). That bridge does not exist in Swift yet.

## Chrome extension

`BrowserExtension/` saves Pinterest pins, Instagram posts and YouTube videos as link items (tags: site, `link`) and, for pins, optionally the picture (tags `pinterest`, `image`, note = pin address), into a chosen group. It does not use the page API: the bridge sends `mediaSave` and `mediaGroups` over the island socket (source `browser-media`, no island approval) and `BrowserMediaIngress` calls `addLink`, `put` and `setMembership` with owner id `orc-browser`. Orc fetches pictures itself, only from pinimg, ytimg, cdninstagram and fbcdn hosts over https. Keep it in sync if those methods change.

## Code

- Store: `Sources/Orc/Services/MediaLibrary.swift`
- Bridge: `RuntimeBridgeDispatcher` (`mediaPut/Import/AddLink/LinkPreview/List/Get/Update/Delete`, `media*Collection*`, `mediaSetMembership`), JS in `RuntimeWebAppHostView`, stub in `WebPublisher`
- Permission: `RuntimeWebAppPermission.media`, `.mediaManage`
- Chat builder prompt: `AgentInstructions` (media bullet)
- Browser extension ingest: `Services/BrowserMediaIngress.swift`
- Tests: `Tests/OrcTests/MediaLibraryTests.swift`, `BrowserMediaIngressTests.swift`

## Later

Existing apps keep their own copies until moved over. Video generation backend (`orc.ai.generateVideo`, permission such as `videoGeneration`; the Create panel is ready). Reordering groups.
