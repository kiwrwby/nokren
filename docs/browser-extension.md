# Browser extension

Firefox and Chromium: implemented and verified end to end (see Verification). Safari: not started.

## What it does

| Action | Where | Engine |
|---|---|---|
| Copy the page's link, cleaned | popup | `LinkCleaner` with the user's link settings; the app puts it on the clipboard (`AppModel.copyToClipboard`) |
| Copy a link, or every link in a selection, cleaned | context menu | same |
| Download the page's or a link's video or audio | popup, context menu | `Downloader` (yt-dlp) with `settings.download`, `mode = .audio` for audio |
| Save the page as Markdown | popup, context menu | `ArticleConverter` (new): HTML captured by the browser on the click |
| Convert the PDF in this tab | popup | the browser fetches it (with its session) and uploads it in chunks → `DocumentConverter` |
| Convert a PDF link | context menu; popup fallback | `WebDocumentFetcher` (new): Nokren fetches without any session → `DocumentConverter` |
| Recent jobs: progress, cancel, open, show in Finder | popup | `JobQueue` events |

Every job runs in the app's `JobQueue`, like Finder Services: it shows in the transfer table, lands in history and posts a notification when done. Outputs go to the configured folders: downloads to `downloadFolder`; articles and PDFs to `documentOutputFolder`, or `downloadFolder` when that is "next to originals" (a web page has no original folder). PDFs use the saved document preset.

## Pieces

```
Extension/ (popup, background)  ──native messaging (stdio)──▶  Nokren.app/Contents/Helpers/nokren-browser-host
                                                                   │ relays frames, starts the app with --background
                                                                   ▼
                                    ~/Library/Application Support/Nokren/Bridge/bridge.sock  (0700 folder, 0600 socket)
                                                                   │ peer check
                                                                   ▼
                                    App/Bridge/BrowserBridge  ──▶  JobQueue / LinkCleaner / engines
```

- `NokrenBridge` (SwiftPM, Foundation and Security only): the protocol (`BridgeRequest.decode` is the single validator), `BridgeURLPolicy`, framing, `BridgeServer`, host manifests. The host links only this, so it stays about 700 KB.
- `nokren-browser-host` (XcodeGen tool target `NokrenBrowserHost`, embedded in `Contents/Helpers` with its own signature, identifier `app.nokren.browser-host`): a dumb relay. It doesn't parse requests. Without a reachable app it answers each request `appUnavailable`.
- `BrowserBridge` (app): starts in `applicationDidFinishLaunching`, stops on terminate (the socket is unlinked). Launched with `--background`, the app suppresses its main window (`defaultLaunchBehavior(.suppressed)`).
- Settings → General → Browser Extension writes or removes the host manifests (`BridgeManifests`): Firefox always, plus each Chromium browser whose folder exists under `~/Library/Application Support` (Chrome, Chrome Beta/Canary/for Testing, Chromium, Edge, Brave, Vivaldi, Arc). `nokren-browser-host --install` does the same from a shell.

## Security

- No network listener. The only entry is the Unix socket. `BridgeServer.prepare` creates the folder 0700 and refuses it if it isn't a real directory owned by this user.
- Peer check on every connection: `LOCAL_PEERCRED` uid must equal ours, and the peer's running code (`LOCAL_PEERTOKEN` audit token → `SecCodeCopyGuestWithAttributes`) must satisfy a requirement.
  - Ad-hoc builds: the `cdhash` of the helper inside this app bundle.
  - Team-signed builds: the team id plus identifier `app.nokren.browser-host`.
  - If the requirement can't be built (helper missing or invalid), the bridge doesn't start (`startError`, shown in Settings).
  - Refused peers are closed without a reply.
  - Same-user processes that run the helper themselves can talk to the app. That is the same reach the `nokren` CLI already gives them.
- Browsers start the helper only for the extension ids in the manifests: `browser@nokren.app` (Firefox) and `jhpifcmdlajomioodlgboeipgonbcfel` (Chromium; derived from the public `key` in `Extension/manifest.json`). A store listing will get a different id, which must be added to `BridgeManifests.chromiumExtensionIDs`.
- There is no operation that takes a local path.
  - `job.cancel`, `job.reveal` and `job.open` accept only ids of jobs created over the bridge (last 30).
  - `job.open` launches only Markdown, PDF, media, subtitles and package folders. Anything else is shown in Finder instead.
  - Replies carry output file names, never folders. Failure messages can contain a path.
- URLs (`BridgeURLPolicy.webURL`) must be http(s), with no user info.
  - Local names are refused: `localhost`, single-label hosts, `.local`, `.lan`, `.internal`, `.home.arpa`.
  - So is any non-public IP literal in any `inet_aton` spelling (`127.1`, `0x7f000001`, `2130706433`).
  - IPv6 forms carrying a private IPv4 address are refused: mapped, compatible, NAT64 and 6to4. Teredo and local NAT64 are refused outright.
  - Before Nokren itself connects (downloads, PDF links), the host name is resolved on a GCD thread and refused if any address is non-public. Every redirect of the PDF fetch is checked the same way.
  - Not covered:
    - DNS rebinding between the check and the connection;
    - redirects, embedded players and generic-extractor URLs that yt-dlp follows on its own.
  - A hostile page the user chose to download from could therefore make yt-dlp send blind GET requests into the LAN. Closing that needs yt-dlp behind a filtering proxy, or giving up its generic extractor, which direct media links rely on.
- Limits:
  - 16 MB per request;
  - 1 MB per reply (the browsers' limit; larger events are dropped, not sent);
  - 10 MB of article HTML;
  - PDFs up to 200 MB, uploaded in in-order chunks of at most 512 KB;
  - the first chunk must carry `%PDF-`;
  - 2 uploads at a time;
  - 8 connections.
  - An upload's staging folder is removed when its connection closes, the upload fails, or its job ends. Leftovers older than a day are removed at launch.
- Cookies and credentials never leave the browser. For the PDF in the current tab, the browser fetches it with its own session and Nokren receives only the bytes. Nokren's own fetches use an ephemeral session: no cookies, no cache, no credential storage.
- Page content is captured only on a click (`activeTab` + `scripting`), as text, and parsed in the app.
  - `ArticleConverter` parses with libxml2's HTML parser with `HTML_PARSE_NONET` and drops the DOCTYPE. `XMLDocument` then loads with external entities off.
  - Markdown links and images are written only for public http(s) (the same URL policy) and mailto. `javascript:`, `data:`, `file:`, localhost and LAN targets become plain text, because a Markdown previewer would load them.
  - Inline code is fenced one backtick longer than its longest backtick run, so page text can't close the span and inject a link.
- Extension permissions: `nativeMessaging`, `contextMenus`, `activeTab`, `scripting`. No host permissions, no `tabs`, `cookies`, `downloads`, `storage` or `webRequest`. No history collection and no telemetry.

## Protocol (v1)

Framing at every hop: a 32-bit native-endian length, then UTF-8 JSON.

```json
{"v": 1, "id": "lq2x-3", "op": "media.download", "params": {"url": "https://…", "kind": "video"}}
{"v": 1, "id": "lq2x-3", "ok": true, "result": {"job": {"id": "…", "kind": "download", "title": "…", "state": "queued", "outputs": 0}}}
{"v": 1, "id": "lq2x-3", "ok": false, "error": {"code": "unsupportedURL", "message": "…"}}
{"v": 1, "event": "job", "job": {"id": "…", "state": "running", "fraction": 0.42, "phase": "Downloading", …}}
```

| Op | Params | Result |
|---|---|---|
| `app.hello` | — | `{app, version}` |
| `link.clean` | `{links: [1…50], copy}` | `{links: [{input, cleaned, status}]}` |
| `media.download` | `{url, kind: video\|audio}` | `{job}` |
| `article.save` | `{url, title, html}` | `{job}` |
| `document.convert` | `{url}` | `{job}` |
| `document.upload.begin` | `{url, name, bytes}` | `{upload}` |
| `document.upload.chunk` | `{upload, offset, data (base64)}` | `{}` |
| `document.upload.finish` | `{upload}` | `{job}` |
| `job.list` | — | `{jobs}` (bridge jobs, newest first) |
| `job.subscribe` | — | `{}`, then `job` events on this connection |
| `job.cancel` / `job.reveal` / `job.open` | `{job}` | `{}` |

Error codes: `badRequest`, `tooLarge`, `unsupportedVersion`, `unsupportedURL`, `appUnavailable`, `notAllowed`, `notFound`, `failed`.

- An error the app can't tie to a request (an oversized or broken frame) has `id: ""`, and the connection ends.
- Progress events are sent at most four times a second per job; terminal states are sent at once. Events are pushed through observation (`withObservationTracking` on `Job.state`), not polled.
- The popup keeps one `connectNative` port while open. Context-menu actions use one-shot `sendNativeMessage`.

## Verification

`node scripts/extension-e2e/run.mjs firefox` and `… chromium "<Google Chrome for Testing.app>"` drive the real popup in a headless browser:
- Firefox through Marionette;
- Chrome for Testing through the DevTools protocol, with the unpacked extension (same key, same id) and the host manifest in its profile.

The requests go to the real helper, socket, app and engines. Results are checked on disk and on the clipboard. Measured 2026-11-22, Firefox 160 and Chrome for Testing 154: 10/10 in each.
- Clean link → clipboard.
- Wikipedia "Tide" saved as Markdown.
- ECMA-404 PDF from the tab (browser fetch + 2-chunk upload) converted.
- arXiv 1706.03762 fetched by Nokren and converted.
- YouTube video downloaded.
- A running download cancelled.
- Malformed and unsafe requests refused: `file:` and LAN URLs, an unknown op, a broken envelope, a wrong version, a foreign job id.
- An interrupted upload leaves no staging.
- A non-web tab disables the actions.

Covered outside the browsers:
- A process connecting to the socket directly is cut off unanswered.
- The helper outside an app bundle with the app quit answers `appUnavailable` in 0.35 s.
- With the app quit, the first browser request starts it in the background, with no window.
- Without a host manifest, Firefox reports "isn't set up" with the Settings path.

Not exercised automatically:
- The toolbar click and its `activeTab` grant. Headless browsers can't open the popup, so the tests open `popup.html?tab=<id>` and give the test profile host access instead.
- Context-menu clicks (their requests are the same ops, tested through the popup).
- Keyboard and VoiceOver in the popup.

## Not done

- Safari: a Safari Web Extension target, whose sandboxed handler must reach the socket. That likely means moving the socket into a team-prefixed app group container, which needs a signing team. Not started.
- Store ids and signed builds: Chromium Web Store and AMO listings, and a Developer ID build (the team requirement path is implemented but not exercised).
- Articles: site furniture outside `<article>`/`<main>` conventions still leaks. On Wikipedia that is "Edit links", the protection badge and the category list. Images stay remote links. Pages that render their text only after scripts run are captured as rendered, which is what the browser shows.
- PDFs downloaded to disk earlier aren't offered. That would need the `downloads` permission and a path-taking operation, both deliberately absent.
