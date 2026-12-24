# Browser extension

**english** / [русский](browser-extension.ru.md) · [nokren](../README.md)

Use the toolbar popup or right-click a link to send it to Nokren. Firefox and Chromium browsers are supported. There's no Safari version or store listing.

## Install

1. Move Nokren to Applications. Open your browser once, then launch Nokren.
2. Download the [source archive](https://github.com/kiwrwby/nokren/releases) for your release and unpack it, or use a local checkout.
3. Load [`Extension/`](../Extension) in your browser.

| Browser | Steps |
|---|---|
| Chrome | Open `chrome://extensions`, turn on **Developer mode**, choose **Load unpacked** and select the `Extension` folder. |
| Firefox | Open `about:debugging` → **This Firefox** → **Load Temporary Add-on**. Select `Extension/manifest.json`. Repeat after restarting Firefox. |

Open the popup and try copying a cleaned link. If the browser can't reach Nokren, check **Settings → General → Browser Extension** in the app. Turn on **Allow the Nokren Browser Extension**. If it says **Uses another copy**, click **Use This Copy**.

## What it does

| Action | Where | What Nokren receives |
|---|---|---|
| Clean and copy | Popup for the current page, context menu for a link or selection | Links to clean with your settings |
| Download audio or video | Popup or context menu | A URL for yt-dlp |
| Save as Markdown | Popup or context menu | Page HTML captured when you click |
| Convert an open PDF | Popup | PDF bytes fetched by the browser using your session |
| Convert a PDF link | Context menu or popup fallback | A URL to fetch without your browser session |
| Track, cancel, open or reveal a result | Popup | A recent job ID |

Jobs appear in the app's queue and history. Downloads use the download folder. Articles and PDFs use the document folder, falling back to the download folder when you choose **Next to Originals**.

## Pieces

The browser starts `Nokren.app/Contents/Helpers/nokren-browser-host` over native messaging (stdio). The helper relays frames to `~/Library/Application Support/Nokren/Bridge/bridge.sock`, starting Nokren with `--background` if needed. The app stays out of the foreground.

- [NokrenBridge](../Sources/NokrenBridge) handles framing, URL policy, host manifests and the socket. `BridgeRequest.decode` validates every request.
- The helper (`app.nokren.browser-host`) doesn't parse frames. It reports `appUnavailable` if it can't reach Nokren and a separate error if a different copy rejects it.
- [BrowserBridge](../App/Bridge/BrowserBridge.swift) dispatches requests to `JobQueue` or `LinkCleaner` and removes the socket on quit.

### Registration

At launch, `BridgeManifests` writes missing manifests and repairs broken helper paths. It supports Firefox, Chrome and its channels, Chromium, Edge, Brave, Vivaldi and Arc. A working registration for another copy stays in place until you choose **Use This Copy**.

A translocated app can't register. Move it to Applications first. Before deleting the app, turn off browser integration to remove this copy's registrations and stale entries. The helper also accepts `--install` and `--uninstall`.

Firefox uses the ID in the manifest. Future Chrome Web Store and Edge Add-ons IDs belong in `BridgeManifests.chromiumExtensionIDs`.

## Security

The bridge listens on a Unix socket (0600) in a real, user-owned 0700 folder. It has no TCP listener.

- Every connection is peer-checked: `LOCAL_PEERCRED` uid must be ours, and the peer's running code (`LOCAL_PEERTOKEN` → `SecCodeCopyGuestWithAttributes`) must match the bundled helper: its cdhash for ad hoc builds, team plus identifier for team-signed ones. Without a pinnable helper the bridge doesn't start. Refused peers are closed unanswered. A same-user process running the helper itself gets no more than the `nokren` CLI already gives it.
- Browsers start the helper only for the ids in the manifests: `browser@nokren.app` and `jhpifcmdlajomioodlgboeipgonbcfel` (from the public `key` in `Extension/manifest.json`).
- Requests can't supply local paths. `job.cancel`, `job.reveal` and `job.open` accept only ids of the last 30 bridge jobs. `job.open` launches only Markdown, PDF, media, subtitles and package folders; anything else is shown in Finder. Replies carry file names, never folders (failure messages can contain a path).
- `BridgeURLPolicy.webURL`: http(s) only, no user info, no local names (`localhost`, single labels, `.local`, `.lan`, `.internal`, `.home.arpa`), no non-public IP literal in any `inet_aton` spelling, no IPv6 form carrying a private IPv4 address (mapped, compatible, NAT64, 6to4; Teredo and local NAT64 outright). The host is also resolved up front, but only for an early error: the boundary is the next section.

### Downloads and fetches started from the browser

Redirects, CDN segments and extractor calls can change the destination after the first URL check. The PDF fetcher uses the proxy below. Media downloads also restrict extractors and sandbox the process tree.

1. Site extractors only: `--use-extractors default,-generic` refuses pages yt-dlp has no extractor for. Direct media links and arbitrary pages work only when pasted into Nokren itself.
2. `EgressGuard`, a loopback HTTP proxy in the app:
   - admits a request only with a live per-job token (`Proxy-Authorization`, 192 random bits, released with the job), passed to yt-dlp in its environment, which other users can't read with `ps`;
   - resolves the destination itself, rejects any non-public answer and connects to the checked address;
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

- Apple has deprecated `sandbox-exec`. If it's missing, `BrowserDownloadSandbox.isAvailable` prevents browser downloads. If enforcement changes silently, the app can't detect that. Run `BrowserDownloadSandboxTests` on each new macOS release. App Sandbox can't limit an XPC service to one port. Network Extension and Endpoint Security require a Developer ID team and a system extension.
- Release builds are ad hoc, so the peer check pins the helper's cdhash. The team-signed path is implemented and untested.
- Same-user processes can read a job's environment, token included; such a process could run the CLI anyway.
- yt-dlp can reach any public host, which downloading needs. A buggy supported extractor runs inside the same confinement.
- The guard relays bytes inside the app, so its CPU cost scales with download speed.
- If YouTube returns 403, retry once. Copy the log from the transfer inspector before quitting. Nokren keeps it in memory.

### Limits and data handling

- 16 MiB per request, 1 MiB per reply, 10 MiB of article HTML. Oversized events are dropped.
- PDFs up to 200 MiB in ordered chunks of at most 512 KiB; the first must start with `%PDF-`. 2 uploads at a time, 8 connections. An upload's staging goes when its connection closes, the upload fails or its job ends; leftovers older than a day go at launch.
- Cookies and credentials never leave the browser. For the PDF in the tab, the browser fetches it and Nokren receives only bytes. Nokren's own fetches use an ephemeral session: no cookies, cache or credentials.
- Page content is captured only on a click (`activeTab` + `scripting`) and parsed in the app with libxml2 (`HTML_PARSE_NONET`, DOCTYPE dropped, external entities off).
- Markdown links and images are written only for public http(s) and mailto; `javascript:`, `data:`, `file:` and local targets become plain text, because a previewer would load them. Inline code is fenced one backtick longer than its longest run, so page text can't close it.
- Permissions: `nativeMessaging`, `contextMenus`, `activeTab`, `scripting`. No host permissions, `tabs`, `cookies`, `downloads`, `storage` or `webRequest`. The extension stores no history and sends no telemetry. The app keeps job history.

## Protocol (v1)

Each frame starts with a 32-bit native-endian byte count followed by UTF-8 JSON. A request and a successful reply look like this.

```json
{"v":1,"id":"lq2x-3","op":"media.download","params":{"url":"https://example.org/video","kind":"video"}}
```

```json
{"v":1,"id":"lq2x-3","ok":true,"result":{"job":{"id":"ce95c03b-ef9e-4110-8967-796f5af4216a","kind":"download","title":"video","state":"queued","outputs":0}}}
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

Failures carry `ok: false` and an `error` with `code` and `message`. Codes are `badRequest`, `tooLarge`, `unsupportedVersion`, `unsupportedURL`, `appUnavailable`, `notAllowed`, `notFound` and `failed`. A broken or oversized frame with no usable request ID gets `id: ""` and closes the connection.

The popup keeps a `connectNative` port open. Subscribers get `event: "job"` with the updated `job` up to four times per second per job. Terminal states go out immediately. Context-menu actions use one-shot `sendNativeMessage`.

## Verification

Set `NOKREN_E2E_HOME` to the home of a running [isolated copy](../scripts/qa/isolated-app.sh). Otherwise the tests use your normal output folders and leave the files there.

```sh
node scripts/extension-e2e/run.mjs firefox
node scripts/extension-e2e/run.mjs chromium "/path/to/Google Chrome for Testing.app"
node scripts/extension-e2e/ux-firefox.mjs
```

The first two commands drive the popup headlessly through the helper and app. They check link cleaning, article export, both PDF paths, a YouTube download, cancellation, refused requests, interrupted uploads and a non-web tab.

The last command opens Firefox for keyboard, context menu and appearance checks. Test VoiceOver and Chrome's toolbar, shortcut and context menus manually. Calling `chrome.action.openPopup()` doesn't grant `activeTab`.

## Other limitations

- Safari routes messages to the extension's sandboxed handler. The existing bridge would need a shared app group, and unsigned extensions need re-enabling after a restart.
- Store listings and a signed extension.
- Articles can include page navigation and categories. Images remain remote links.
- The extension can't open a PDF from your downloads folder. It has no `downloads` permission and accepts no file paths.
