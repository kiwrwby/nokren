# Browser extension

Firefox and Chromium: implemented and verified end to end (see Verification). Safari: deferred, see Not done.

## What it does

| Action | Where | Engine |
|---|---|---|
| Copy the page's link, cleaned | popup | `LinkCleaner` with the user's link settings; the app puts it on the clipboard (`AppModel.copyToClipboard`) |
| Copy a link, or every link in a selection, cleaned | context menu | same |
| Download the page's or a link's video or audio | popup, context menu | `Downloader` (yt-dlp) with `settings.download`, `mode = .audio` for audio |
| Save the page as Markdown | popup, context menu | `ArticleConverter`: HTML captured by the browser on the click |
| Convert the PDF in this tab | popup | the browser fetches it (with its session) and uploads it in chunks → `DocumentConverter` |
| Convert a PDF link | context menu; popup fallback | `WebDocumentFetcher`: Nokren fetches without any session → `DocumentConverter` |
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
- Registration (`BridgeManifests`): host manifests for Firefox always, plus each Chromium browser whose folder exists under `~/Library/Application Support` (Chrome, Chrome Beta/Canary/for Testing, Chromium, Edge, Brave, Vivaldi, Arc). They point at the helper inside the app bundle.
  - At every launch (`BrowserBridge.apply`) the app writes manifests that are missing or point at a helper that no longer exists. A rebuilt app, an app updated in place and a moved app all keep working without user action.
  - A working registration of another Nokren copy is left alone. Settings shows it ("Uses another copy") with **Use This Copy** to switch.
  - A translocated app (run from a quarantined download) doesn't register and asks to be moved to Applications.
  - Settings → General → Browser Extension → **Allow the Nokren Browser Extension** (on by default) switches serving and registration. Off removes this copy's registrations and broken ones, nothing else.
  - If the running Nokren refuses the helper (another copy's helper, different code), the helper answers "didn't accept this browser helper" instead of dropping the port.
  - Deleting the app leaves manifests pointing at a missing helper. Browsers then report the host as unavailable, which the extension shows as "isn't set up". The next Nokren launch repairs them.
  - `nokren-browser-host --install` / `--uninstall` do the same from a shell.
- Release packaging:
  - The helper path is stable inside `/Applications/Nokren.app`.
  - The Firefox id (`browser@nokren.app`) is set by the manifest, so the AMO listing keeps it.
  - The Chrome Web Store and Edge Add-ons assign their own ids (the stores refuse a `key`). Each must be added to `BridgeManifests.chromiumExtensionIDs` before release.
  - A Developer ID build must sign the helper with the team identity. The peer check then uses team + `app.nokren.browser-host`; that path is implemented but untested without a team.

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
  - The host name is resolved up front and refused if any address is non-public. This is only for a clear early error; the boundary is the next section.

### Downloads and fetches started from the browser

Checking the first URL can't protect what yt-dlp does next: redirects, extractor API calls, CDN segments, embedded players, a second DNS answer, ffmpeg opening rtmp:// or rtsp:// directly. So every request Nokren makes for the browser passes three layers.

1. Site-specific extractors only. `--use-extractors default,-generic` makes yt-dlp refuse a page that isn't a site it knows ("Nokren downloads from the browser only on sites yt-dlp supports directly"). Direct media links and arbitrary pages work only when pasted into Nokren itself.
2. `EgressGuard`, a loopback HTTP proxy in the app (`127.0.0.1`, ephemeral port, local connections only).
   - It admits a request only with a live per-job token (`Proxy-Authorization`, 192 random bits, released when the job ends). yt-dlp gets the proxy URL through `http(s)_proxy` in its environment: other users can read any process's arguments with `ps`, but not its environment.
   - A connection must present its head within 10 s. At most 16 may be waiting to authorize, and tunnels idle for 120 s are closed. Silent connections can't lock the guard up for jobs.
   - Checked addresses are tried in order, so a dual-stack host with unreachable IPv6 falls back to IPv4.
   - It resolves the destination itself, refuses it if any address is non-public, and connects to the address it checked. A rebinding DNS answer never reaches a socket.
   - Plain HTTP is rewritten to one request per connection, so each request is checked on its own.
   - The PDF fetcher (`URLSession`) and yt-dlp (`--proxy`) both go through it.
3. A Seatbelt profile (`sandbox-exec`, `BrowserDownloadSandbox`) around yt-dlp and everything it starts (ffmpeg, deno).
   - Network access only to the guard's port. Direct connections and DNS fail.
   - Writes only to the job's staging folder and the temporary folder.
   - Nothing in the home folder is readable except staging and the folders of yt-dlp, ffmpeg and the JavaScript runtime; `/Library/Keychains` isn't readable either. File names and sizes stay visible.
   - `open`, `osascript`, `security`, `automator` and `shortcuts` can't be started: they hand work to unconfined processes.
   - `sandbox-exec` is deprecated by Apple but enforced. If it is missing, browser downloads are refused, not run unconfined.

Tested: `EgressGuardTests` covers tokens, rebinding and mixed answers, mapped IPv6, the metadata address, tunnelling and request rewriting. `BrowserDownloadSandboxTests` runs the real yt-dlp against a local server:
- the unconfined control run reaches it;
- confined runs don't, whether through the guard with the generic extractor on, with no proxy at all, or in the shipped configuration;
- writes outside staging, reads of a fake `~/.ssh` and `~/Documents`, and starting `osascript` or `open` fail.

A real YouTube download works under this profile; it was verified with the token in the environment and the home folder closed.

### Remaining security limitations

- `sandbox-exec` is the only process confinement.
  - Apple has deprecated it (it still enforces profiles on macOS 27.2.1, verified 2026-11-22 and again 2026-12-10 with `BrowserDownloadSandboxTests` against a real yt-dlp). No supported replacement exists for confining a child process of a non-sandboxed app.
  - If a macOS release removes it, browser downloads are refused (`BrowserDownloadSandbox.isAvailable`) rather than run unconfined.
  - If a release keeps the binary but stops enforcing a rule, nothing in the app notices. `BrowserDownloadSandboxTests` would, so run them on every new macOS.
  - The supported alternatives were evaluated on 2026-12-10 and none is as strict, so `sandbox-exec` stays:
    - An XPC service with App Sandbox entitlements: children of a sandboxed process inherit its sandbox, but App Sandbox can't limit the network to one port. yt-dlp needs TCP to reach the guard, and `com.apple.security.network.client` allows every outbound connection, so a library that ignores the proxy, DNS and ffmpeg's own protocols could reach the network directly again. The guard would become advisory.
    - A Network Extension content filter or Endpoint Security client could enforce per-process rules, but both need entitlements granted to a Developer ID team and the user's approval of a system extension; neither is available to ad-hoc builds.
- Developer ID signing is unverified.
  - Builds so far are ad-hoc, so the peer check pins the bundled helper's cdhash.
  - The team path (team id + identifier `app.nokren.browser-host`), the helper's own hardened-runtime signature after embedding with `codeSign: false`, notarization of the nested helper, and Gatekeeper's view of the app are all untested.
  - The first signed build must check that the bridge starts (Settings shows no error) and that a helper from another team is refused.
- YouTube 403s can't be diagnosed after the fact.
  - YouTube intermittently answers a media request with HTTP 403: 1 of about 15 confined downloads on 2026-11-22. Two immediate retries and an unconfined CLI download of the same video succeeded.
  - The message ("site refused", not "tried to reach this Mac") points at the server answering through the tunnel, not at the guard. That is an inference from the message only.
  - yt-dlp's stderr (`JobFailure.log`) lives only in memory for the current app run (Transfer detail → log). `history.json` keeps just the message, the extension gets only the message, and the guard's refusals (`EgressGuard.recentRefusals`) aren't exposed anywhere.
  - Until that changes, capture the log from the transfer's detail view before quitting Nokren, and retry once before treating a 403 as a defect.
- Same-user processes can read a job's environment, token included. Such a process could already run the CLI.
- yt-dlp can still reach any public host, which is what downloading needs. A supported extractor that is itself buggy runs inside the same confinement.
- The guard relays bytes inside the app process, so CPU cost scales with download speed.
- The end-to-end scripts (`scripts/extension-e2e`) write real results into Nokren's configured output folders (Downloads by default) and delete nothing. Isolating them needs a test-only output folder the app can be launched with, which doesn't exist yet. Until then, point Nokren's download and document folders at a dedicated empty folder before running them.

### Limits and data handling

- 16 MB per request.
- 1 MB per reply (the browsers' limit; larger events are dropped, not sent).
- 10 MB of article HTML.
- PDFs up to 200 MB, uploaded in in-order chunks of at most 512 KB; the first chunk must carry `%PDF-`.
- 2 uploads at a time, 8 connections.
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

Real popup and menus in a visible Firefox (`node scripts/extension-e2e/ux-firefox.mjs`). The extension is installed exactly as shipped, with no test host permissions. 5/5:
- The toolbar popup opens through the action's own trigger, the path a click takes; Firefox grants `activeTab`.
- Only the four web actions are visible.
- Enter copies the clean link, with Nokren quit beforehand and started by the request.
- Three ArrowDown reach Save Page as Markdown, and Enter saves the article (`activeTab` covers the capture).
- Link context menu → Nokren › Copy Clean Link. Firefox folds the extension's items into a "Nokren" submenu when more than one applies.
- Selection context menu → Copy Clean Links from Selection.
- Light and dark render differently, and the real popup follows the dark scheme.

This found the `[hidden]` bug: Convert PDF was showing on every page.

Regression runs outside the browsers:
- 6 parallel connections: 120 link cleans, 6 articles, plus a video and an audio download of the same page at once through the guard.
- A request whose port closes before the answer still completes, once.
- `kill -9` of the app mid-download: the confined yt-dlp exits within 20 s (its proxy is gone). The next browser request relaunches Nokren, which takes over the stale socket.
- A moved copy repairs a broken registration and leaves another copy's working one.
- A foreign helper gets the "didn't accept" message.

Not automatable here:
- In Chrome, neither a real toolbar click nor the `_execute_action` shortcut can be triggered from automation. `chrome.action.openPopup()` opens the popup without the `activeTab` grant (verified), and synthetic DevTools key events don't reach browser shortcuts (verified).
- Chrome's context menus can't be opened through DevTools.
- VoiceOver wasn't checked anywhere.

The manual checks these leave open (Chrome toolbar, shortcut and menus, VoiceOver, both browsers end to end) are done by hand before the alpha.

## Not done

- Safari: deferred, because the release model (GitHub Releases, ad-hoc signing, no Developer ID, no notarization) can't install or keep a Safari Web Extension. Checked against Apple's documentation and developer forum answers on 2026-12-10; no code was written.
  - Safari ignores extensions that aren't signed with a team certificate unless the user turns on Settings › Developer › Allow unsigned extensions ("Show features for web developers" must be on first). That switch resets every time Safari quits, so an ad-hoc build disappears from Safari after each restart. This is development-only use, not an installation.
  - Native messaging (`browser.runtime.sendNativeMessage`) goes only to the extension's own sandboxed `SafariWebExtensionHandler` appex; there is no native messaging host manifest, so the stdio relay used by Firefox and Chromium has no Safari equivalent.
  - That handler would have to reach the app's socket. A sandboxed extension can share a container with the app only through an app group, and since macOS 15 an app group for extensions must be prefixed with the Team ID (or come from a provisioning profile), otherwise access is denied. Ad-hoc builds have no team. Making the socket reachable otherwise means a sandbox exception or a listener outside the peer-checked socket, both ruled out.
  - A free Apple ID ("Personal Team") signing expires after 7 days, so it doesn't make a release either.
  - What would unblock it: a Developer ID team (sign, notarize, team-prefixed app group for the socket, `SafariWebExtensionHandler` relaying to the existing peer-checked socket) or a Mac App Store build.
  Sources: Apple, "Running your Safari web extension"; developer forum threads 700151, 659029, 758375; Michael Tsai, "Group Container Names in Sequoia" (2024-09-11).
- Store ids and signed builds: Chrome Web Store and AMO listings, and a Developer ID build (the team requirement path is implemented but not exercised).
- Articles: site furniture outside `<article>`/`<main>` conventions still leaks. On Wikipedia that is "Edit links", the protection badge and the category list. Images stay remote links. Pages that render their text only after scripts run are captured as rendered, which is what the browser shows.
- PDFs downloaded to disk earlier aren't offered. That would need the `downloads` permission and a path-taking operation, both deliberately absent.
