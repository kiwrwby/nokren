# Browser extension: architecture draft

Status: design only. Nothing here is implemented. Facts marked *unverified* must be checked against the current browser before building on them.

## What the extension does, and what Nokren already has

| Action | Nokren engine | State |
|---|---|---|
| Clean and copy the current URL | `LinkCleaner` with the user's exceptions (`LinkSettings.cleaner`) | exists (menu bar, CLI, `CleanLinkIntent`) |
| Download the page's media | `Downloader` / `YTDLP`, `DownloadRequest` | exists |
| Send a PDF to Nokren | `DocumentConverter`, `DocumentConversionRequest` | exists for files on disk; an upload path is new |
| Prepare a document for agents | same, `preset: .agent` | exists |
| Save an article as Markdown | none | new engine needed (HTML → Markdown); out of scope until designed separately |
| Show job progress, open the result | `JobQueue`, `JobProgress`, `Job.outputs` | exists in the app; needs an event stream out |

Jobs run in the app's `JobQueue`, like Finder Services (`ServiceProvider`): they show in the transfer table, land in history and notify through `Notifier`. The browser side never gets a second conversion engine.

## Browser channels

All three use the WebExtensions `nativeMessaging` permission. Chromium and Firefox start a native host process and talk to it over stdio. Safari talks to a handler inside an app extension.

**Chromium** (Chrome, Edge, Brave, Vivaldi, Arc):
- The host manifest is `<name>.json` in the browser's `NativeMessagingHosts` folder, for example `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`. Every Chromium browser has its own folder. The Arc and Vivaldi paths are *unverified*.
- The manifest holds `name`, `path` (absolute), `type: "stdio"` and `allowed_origins`: the exact `chrome-extension://<id>/` origins. A development build pins its id with the manifest `key`.
- Framing: a 32-bit length in native byte order, then UTF-8 JSON.
- Size limits, from the Chrome docs: up to 1 MB per message from the host, up to 4 GB to the host.
- `runtime.connectNative` keeps one host process per port. `sendNativeMessage` starts a process per message.
- An MV3 service worker suspends when idle. Whether an open native port keeps it alive on current Chrome is *unverified*.

**Firefox**:
- The manifest goes in `~/Library/Application Support/Mozilla/NativeMessagingHosts/<name>.json`, with `allowed_extensions` instead of origins. The extension id comes from `browser_specific_settings.gecko.id`.
- Framing and size limits are the same as Chromium.

**Safari**:
- A Safari Web Extension is an app extension target inside `Nokren.app`. App extensions must be sandboxed, even though Nokren itself isn't.
- `browser.runtime.sendNativeMessage(…)` reaches `SafariWebExtensionHandler` (`NSExtensionRequestHandling`) in the extension's process, never the app. There is no host manifest. The handler must forward to the app (see below).
- Developer ID distribution of a Safari extension outside the App Store: Apple supports it, but the current signing and notarization steps are *unverified*.

## Transport to the app

One local endpoint serves all three browsers: a Unix domain socket owned by the app.

- Location: the app group container, for example `~/Library/Group Containers/<TeamID>.app.nokren/ipc/nokren.sock`. The directory is 0700 and the socket 0600.
  - The sandboxed Safari handler can reach only its own container and app-group containers. A path under `~/Library/Application Support` would exclude it.
  - The app and the extension both need the `com.apple.security.application-groups` entitlement with the team-prefixed group.
  - *Unverified*: how macOS 15+ group-container access prompts treat a non-sandboxed Developer ID app.
- Native host for Chromium and Firefox: a small executable in `Nokren.app/Contents/Helpers/`, signed with the app's team. The host manifests point at it by absolute path. It relays only:
  - reads framed JSON from stdin, checks size and schema;
  - forwards to the socket;
  - writes responses and events back.
  - If the app isn't running, it launches it (`NSWorkspace.openApplication`, without activation) and retries for a few seconds, then answers `appUnavailable`.
- Peer check on every connection (in the app):
  - `LOCAL_PEERCRED` must show the same uid.
  - `LOCAL_PEERTOKEN` gives the peer's audit token. `SecCodeCreateWithAuditToken` must satisfy a requirement naming Nokren's team id and the two identifiers allowed to connect: the native host and the Safari extension.
  - Anything else is refused. A browser extension can never connect directly; it only reaches the native host the browser starts for it.

Rejected alternatives:
- Localhost HTTP or WebSocket: any web page can reach localhost, so it would need tokens and DNS-rebinding defenses for no benefit.
- A custom URL scheme: one-way, no progress, and any page can fire it.
- Running jobs inside the host process: no transfer table, history or notifications, and a second engine owner.
- An XPC Mach service through an `SMAppService` launch agent: it gives stronger identity, but more moving parts than the socket. Revisit if the socket check proves insufficient.

## Protocol (v1)

The same JSON shapes travel browser ↔ host ↔ app. The Codable types belong in `NokrenCore`, so the app, the host and the tests share one definition.

```json
{"v": 1, "id": "5F0C…", "op": "media.download", "params": {"url": "https://…", "mode": "video"}}
{"v": 1, "id": "5F0C…", "ok": true, "result": {"job": "8A1B…"}}
{"v": 1, "id": "5F0C…", "ok": false, "error": {"code": "unsupportedURL", "message": "Only http and https links."}}
{"v": 1, "id": "5F0C…", "event": "progress", "job": "8A1B…", "fraction": 0.42, "phase": "Downloading"}
{"v": 1, "id": "5F0C…", "event": "finished", "job": "8A1B…", "outputs": 1}
```

| Op | Params | Result |
|---|---|---|
| `app.hello` | `{versions: [1]}` | `{version, capabilities: [op]}` |
| `link.clean` | `{url}` | `{cleaned, status}` (`LinkCleaning`) |
| `media.download` | `{url, mode: video\|audio, audioFormat?}` | `{job}` |
| `document.convert` | `{source: {url} \| {upload}, preset}` | `{job}` |
| `upload.begin` / `upload.chunk` / `upload.finish` | `{name, bytes, sha256}` / `{upload, index, data(base64)}` / `{upload}` | `{upload}` / `{}` / `{}` |
| `job.status`, `job.cancel`, `job.reveal`, `job.open` | `{job}` | `{state, progress?}` / `{}` |

Events (`progress`, `finished`, `failed`) flow only over a `connectNative` port or the Safari handler. A one-shot `sendNativeMessage` gets the result and nothing more.

Rules:
- URLs are `http`/`https` only.
- Requests are capped at 1 MB, except upload chunks of 512 KB raw. Uploads are staged in the app's caches folder, hash-checked at `upload.finish` and removed with their job.
  - Uploads exist because a PDF behind a sign-in must be fetched by the extension with the page's session. Nokren never receives cookies.
- Results name jobs, not paths. `job.reveal` and `job.open` act only on outputs of a job created over this channel. There is no "open this path" op, so a compromised extension can't make Nokren open arbitrary files.
- Every request starts from a user gesture in the extension UI (toolbar popup, context menu). Content scripts never forward messages from the page.
- No passwords in the protocol. The app can't open locked PDFs yet, and when it can, the password stays in the app's own prompt. Parameters and page content are never logged.
- Error codes: `badRequest`, `tooLarge`, `unsupportedURL`, `appUnavailable`, `notAllowed`, `jobNotFound`, `passwordRequired`, `failed`.

## Permissions

| Permission | Why |
|---|---|
| `nativeMessaging` | the channel itself |
| `contextMenus` | "Send to Nokren" on links, PDFs and pages |
| `activeTab` | the current tab's URL and, on a gesture, its PDF or DOM |
| `scripting` | only for the future article capture, injected on a gesture |
| `storage` | the extension's own preferences |

No `host_permissions`, no `<all_urls>`, no `downloads`, no `cookies`, no `webRequest`. Nokren does its own downloading.

## Order of work

1. Protocol types in `NokrenCore` and the socket server in the app (peer check, ops wired to `JobQueue`), with tests driving it from a test client.
2. The Chromium native host and a development extension: `link.clean`, `media.download`, job events.
3. The Firefox manifest and id.
4. The Safari Web Extension target, with its handler relaying to the socket.
5. Article capture and the HTML → Markdown engine, designed separately. Nokren has no such engine, and Readability-style extraction is a feature of its own.

A proof of concept should start with step 1 plus a CLI client. It proves the socket, the peer check and job events without involving any browser.
