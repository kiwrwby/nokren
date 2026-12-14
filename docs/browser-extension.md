# Browser extension

Firefox and Chromium browsers. Safari isn't supported; see Not done.

## What it does

| Action | Where | Engine |
|---|---|---|
| Copy the page's link, cleaned | popup | `LinkCleaner` with the user's link settings; the app puts it on the clipboard |
| Copy a link, or every link in a selection, cleaned | context menu | same |
| Download the page's or a link's video or audio | popup, context menu | `Downloader` (yt-dlp) with the saved download settings |
| Save the page as Markdown | popup, context menu | `ArticleConverter` on the HTML the browser captured on the click |
| Convert the PDF in this tab | popup | the browser fetches it with its session and uploads it in chunks → `DocumentConverter` |
| Convert a PDF link | context menu; popup fallback | `WebDocumentFetcher`: Nokren fetches without any session → `DocumentConverter` |
| Recent jobs: progress, cancel, open, show in Finder | popup | `JobQueue` events |

Every job runs in the app's `JobQueue`: it shows in the transfer table, lands in history and posts a notification. Downloads go to the download folder; articles and PDFs to the document folder, or the download folder when that setting is "next to originals" (a web page has no original folder).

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

- `NokrenBridge` (Foundation and Security only): the protocol (`BridgeRequest.decode` is the single validator), `BridgeURLPolicy`, framing, `BridgeServer`, host manifests.
- `nokren-browser-host` (identifier `app.nokren.browser-host`, signed on its own): a relay that parses nothing. Without a reachable app it answers `appUnavailable`; refused by a running Nokren that isn't its copy, it says the helper wasn't accepted instead of dropping the port.
- `BrowserBridge` starts at launch and unlinks the socket on quit. Started with `--background`, the app shows no window.
- `BridgeManifests` writes host manifests for Firefox and for each Chromium browser whose folder exists (Chrome and its channels, Chromium, Edge, Brave, Vivaldi, Arc), pointing at the helper inside the app.
  - Every launch repairs manifests that are missing or point at a helper that no longer exists, so a rebuilt, updated or moved app keeps working.
  - A working registration of another Nokren copy is left alone; Settings shows "Uses another copy" with Use This Copy.
  - A translocated app (run from a quarantined download) doesn't register and asks to be moved to Applications.
  - Settings › General › Browser Extension › Allow the Nokren Browser Extension (on by default). Off removes this copy's registrations and broken ones, nothing else.
  - `nokren-browser-host --install` / `--uninstall` do the same from a shell. Deleting the app leaves manifests pointing nowhere; browsers report the host missing until the next launch repairs them.
- Store ids: the Firefox id `browser@nokren.app` comes from the manifest. Chrome Web Store and Edge Add-ons assign their own, which must be added to `BridgeManifests.chromiumExtensionIDs`.

## Security

- No network listener; the only entry is the Unix socket. `BridgeServer.prepare` refuses a socket folder that isn't a real 0700 directory owned by this user.
- Every connection is peer-checked: `LOCAL_PEERCRED` uid must be ours, and the peer's running code (`LOCAL_PEERTOKEN` → `SecCodeCopyGuestWithAttributes`) must match the bundled helper: its cdhash for ad hoc builds, team plus identifier for team-signed ones. Without a pinnable helper the bridge doesn't start. Refused peers are closed unanswered. A same-user process running the helper itself gets no more than the `nokren` CLI already gives it.
- Browsers start the helper only for the ids in the manifests: `browser@nokren.app` and `jhpifcmdlajomioodlgboeipgonbcfel` (from the public `key` in `Extension/manifest.json`).
- No operation takes a local path. `job.cancel`, `job.reveal` and `job.open` accept only ids of the last 30 bridge jobs. `job.open` launches only Markdown, PDF, media, subtitles and package folders; anything else is shown in Finder. Replies carry file names, never folders (failure messages can contain a path).
- `BridgeURLPolicy.webURL`: http(s) only, no user info, no local names (`localhost`, single labels, `.local`, `.lan`, `.internal`, `.home.arpa`), no non-public IP literal in any `inet_aton` spelling, no IPv6 form carrying a private IPv4 address (mapped, compatible, NAT64, 6to4; Teredo and local NAT64 outright). The host is also resolved up front, but only for an early error: the boundary is the next section.

### Downloads and fetches started from the browser

The first URL check can't cover what yt-dlp does next: redirects, extractor API calls, CDN segments, embedded players, a second DNS answer, ffmpeg opening rtmp:// directly. Every request Nokren makes for the browser passes three layers:

1. Site extractors only: `--use-extractors default,-generic` refuses pages yt-dlp has no extractor for. Direct media links and arbitrary pages work only when pasted into Nokren itself.
2. `EgressGuard`, a loopback HTTP proxy in the app:
   - admits a request only with a live per-job token (`Proxy-Authorization`, 192 random bits, released with the job), passed to yt-dlp in its environment, which other users can't read with `ps`;
   - resolves the destination itself, refuses it if any address is non-public, and connects to the address it checked, so rebinding never reaches a socket;
   - rewrites plain HTTP to one request per connection, so each request is checked;
   - closes connections that don't present a head within 10 s, allows 16 waiting to authorize, and closes tunnels idle for 120 s;
   - serves both yt-dlp and the PDF fetcher.
3. A Seatbelt profile (`sandbox-exec`, `BrowserDownloadSandbox`) around yt-dlp and everything it starts:
   - network only to the guard's port, so direct connections and DNS fail;
   - writes only to the job's staging folder and the temporary folder;
   - nothing in the home folder readable except staging and the tool folders; `/Library/Keychains` closed too (names and sizes stay visible);
   - `open`, `osascript`, `security`, `automator` and `shortcuts` can't start, since they hand work to unconfined processes.

`EgressGuardTests` cover tokens, rebinding, mixed answers, mapped IPv6, tunnelling and rewriting. `BrowserDownloadSandboxTests` run the real yt-dlp against a local server: the unconfined control reaches it, confined runs don't, and writes outside staging, reads of a fake `~/.ssh` and starting `osascript` fail.

### Limitations

- `sandbox-exec` is deprecated by Apple but enforced, and there is no supported replacement for confining a child of a non-sandboxed app. An XPC service with App Sandbox can't restrict the network to one port, which would make the guard advisory; Network Extension and Endpoint Security need a Developer ID team and a system extension. If `sandbox-exec` disappears, browser downloads are refused (`BrowserDownloadSandbox.isAvailable`). If it stops enforcing a rule, nothing in the app notices: run `BrowserDownloadSandboxTests` on every new macOS.
- Release builds are ad hoc, so the peer check pins the helper's cdhash. The team-signed path is implemented and untested.
- Same-user processes can read a job's environment, token included; such a process could run the CLI anyway.
- yt-dlp can reach any public host, which downloading needs. A buggy supported extractor runs inside the same confinement.
- The guard relays bytes inside the app, so its CPU cost scales with download speed.
- YouTube sometimes answers a media request with 403. yt-dlp's log stays in memory for the app run (transfer detail › log); copy it before quitting, and retry once before calling it a bug.

### Limits and data handling

- 16 MB per request, 1 MB per reply (the browsers' limit; larger events are dropped), 10 MB of article HTML.
- PDFs up to 200 MB in in-order chunks of at most 512 KB; the first must start with `%PDF-`. 2 uploads at a time, 8 connections. An upload's staging goes when its connection closes, the upload fails or its job ends; leftovers older than a day go at launch.
- Cookies and credentials never leave the browser. For the PDF in the tab, the browser fetches it and Nokren receives only bytes. Nokren's own fetches use an ephemeral session: no cookies, cache or credentials.
- Page content is captured only on a click (`activeTab` + `scripting`) and parsed in the app with libxml2 (`HTML_PARSE_NONET`, DOCTYPE dropped, external entities off).
- Markdown links and images are written only for public http(s) and mailto; `javascript:`, `data:`, `file:` and local targets become plain text, because a previewer would load them. Inline code is fenced one backtick longer than its longest run, so page text can't close it.
- Permissions: `nativeMessaging`, `contextMenus`, `activeTab`, `scripting`. No host permissions, `tabs`, `cookies`, `downloads`, `storage` or `webRequest`. No history, no telemetry.

## Protocol (v1)

Every hop frames messages as a 32-bit native-endian length, then UTF-8 JSON.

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

Error codes: `badRequest`, `tooLarge`, `unsupportedVersion`, `unsupportedURL`, `appUnavailable`, `notAllowed`, `notFound`, `failed`. An error the app can't tie to a request (an oversized or broken frame) has `id: ""` and ends the connection. Job events are pushed through observation, at most four per second per job, terminal states at once. The popup keeps one `connectNative` port while open; context-menu actions use one-shot `sendNativeMessage`.

## Verification

- `node scripts/extension-e2e/run.mjs firefox` and `… chromium "<Google Chrome for Testing.app>"` drive the real popup headless (Marionette, DevTools protocol) against the real helper, socket, app and engines, and check results on disk: clean link, article, PDF from the tab and by link, YouTube download, cancel, refused unsafe requests, an interrupted upload, a non-web tab. With `NOKREN_E2E_HOME` it runs against a copy started by `scripts/qa/isolated-app.sh`; without it, results land in the app's configured folders and nothing is deleted.
- `node scripts/extension-e2e/ux-firefox.mjs` opens the real toolbar popup in a visible Firefox with the extension as shipped: keyboard use, context menus, light and dark.
- Not automatable: a real toolbar click, the shortcut and context menus in Chrome (`chrome.action.openPopup()` doesn't grant `activeTab`), and VoiceOver. These are checked by hand.

## Not done

- Safari. Without a Developer ID team an extension disappears after every Safari restart (Allow unsigned extensions resets), native messaging goes only to the extension's own sandboxed handler, and that handler could reach the app's socket only through a team-prefixed app group. A Developer ID build or a Mac App Store build would unblock it.
- Store listings and a signed build.
- Articles: site furniture outside `<article>`/`<main>` still leaks (Wikipedia's "Edit links", categories). Images stay remote links.
- PDFs already downloaded to disk aren't offered: that would need the `downloads` permission and a path-taking operation, both deliberately absent.
