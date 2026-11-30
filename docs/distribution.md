# Distribution

How a public alpha build is made and checked. Nothing here uploads a build anywhere except notarization, which runs only when `NOKREN_NOTARY_PROFILE` is set.

## Build

```sh
scripts/release/build.sh                       # ad hoc signed: runs on this Mac only
NOKREN_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
NOKREN_NOTARY_PROFILE=nokren-notary \
NOKREN_SUPPORT_URL=https://… scripts/release/build.sh   # public build
scripts/release/verify.sh --distribution build/release/Nokren.app
```

`build.sh`:

1. Checks `App/Resources/ThirdPartyNotices.txt` is current (`scripts/release/notices.sh` regenerates it from libwebp's `COPYING`/`PATENTS` and argmax-oss-swift's `LICENSE`/`NOTICES`; BSD-3-Clause, MIT and Apache-2.0 require them in a binary distribution).
2. `xcodegen generate`, then `xcodebuild` Release for `arm64 x86_64` (`NOKREN_ARCHS`), unsigned, with `NOKREN_SUPPORT_URL` written into Info.plist as `NokrenSupportURL`.
3. Builds the `nokren` CLI with SwiftPM (release, same archs) into `Contents/Helpers/nokren`, and copies `skills/nokren` into `Contents/Resources/skills/nokren`.
4. Signs inside-out with the hardened runtime: `nokren-browser-host` (identifier `app.nokren.browser-host`, which the app's peer check and team requirement name), `nokren` (identifier `app.nokren.cli`), then the app. With an identity it adds a secure timestamp. No entitlements: the app isn't sandboxed and needs none of the hardened-runtime exceptions (no JIT, no unsigned libraries, no DYLD variables).
5. Runs `verify.sh`, zips with `ditto`, and with `NOKREN_NOTARY_PROFILE` submits the zip (`notarytool --wait`), staples the app and zips again.
5a. Builds `Nokren-<version>.dmg` (APFS, ULFO) from the (stapled) app and a link to `/Applications`; with an identity it signs the image, with a notary profile it notarizes and staples it too.
6. Writes `build/release/BUILD_INFO.txt`: version, commit (and how many tracked files differed), toolchain, archs, signature, support URL, notarization.

`verify.sh` prints PASS, FAIL or BLOCKED for: universal archs, hardened runtime and no `get-task-allow` on every binary, no `/Users/…`, DerivedData or `.build` paths in any binary, helper identifiers, `codesign --verify --deep --strict`, a Developer ID authority and the same team on the helpers, a stapled ticket, `spctl` acceptance, version, the support URL (empty or https), bundled notices and skill, no native messaging manifest inside the bundle, and that the bundled CLI runs. BLOCKED means the build lacks a credential; it is never a pass, and `--distribution` makes it a failure.

## What is verified and what isn't

- Without a Developer ID certificate and notary credentials on this Mac, signing, notarization, stapling and Gatekeeper are BLOCKED. Nothing in this repository claims they work; the commands follow Apple's documented flow and must be run once with real credentials before an alpha ships.
- The team-signed path of the browser bridge's peer check (team + `app.nokren.browser-host`) is implemented but untested without a team (see browser-extension.md).
- Intel (`x86_64`) slices build and pass `verify.sh`. Under Rosetta on Apple silicon the CLI's and the browser host's x86_64 slices run (`arch -x86_64 … models`, `link clean`); the app hasn't been run on an Intel Mac.
- Clean checkout: `git clone` of the repository and `build.sh` with no other step built, verified and packaged on 2026-11-30 (Xcode 27.2, Swift 6.4.2). Byte-identical rebuilds weren't checked.
- Third-party code and obligations: [third-party-licenses.md](third-party-licenses.md).
- Checked on 2026-11-23 (ad hoc, this Mac has no signing identity): every check passes except the three BLOCKED ones; the zip is about 13 MB. The first run found the bundle reporting version 1.0: XcodeGen wrote its default `CFBundleShortVersionString` instead of `MARKETING_VERSION` (0.1.0); project.yml now maps both version keys to the build settings.

## Native messaging and development builds

- Host manifests are never shipped in the bundle. Each Nokren copy writes them at launch, pointing at its own `Contents/Helpers/nokren-browser-host`, and repairs only missing or broken ones; a working registration of another copy is left alone (Settings → Browser Extension → Use This Copy switches).
- On a development Mac a Debug build in DerivedData may own the registration. The release copy then shows "Uses another copy"; click Use This Copy, or remove the Debug registration with `…/Debug/Nokren.app/Contents/Helpers/nokren-browser-host --uninstall`. The Debug helper can't talk to a release app anyway: the peer check pins the helper's cdhash (ad hoc) or team (Developer ID).
- The Chromium id in the manifests is the unpacked id derived from the `key` in `Extension/manifest.json`; Chrome Web Store and Edge Add-ons ids must be added to `BridgeManifests.chromiumExtensionIDs` before store listings exist. The extension itself isn't in the app bundle.

## Installing

- The app: drag `Nokren.app` to `/Applications`. Run from Downloads it is translocated (quarantine), and the browser extension asks to move it first.
- The CLI ships inside the app. Put it on PATH with a link, for example `ln -s /Applications/Nokren.app/Contents/Helpers/nokren ~/.local/bin/nokren` (any folder on PATH). Moving or updating the app keeps the link working as long as the app stays at that path.
- Agents: link the bundled skill (`ln -s /Applications/Nokren.app/Contents/Resources/skills/nokren ~/.claude/skills/nokren`, or `<project>/.agents/skills/nokren` for Codex and OpenCode) and register the MCP server with the client's own command (mcp.md, Clients). Nokren never edits an agent's configuration.
- ffmpeg isn't bundled (LGPL/GPL build questions, see dependencies.md). Audio and video conversion need it and the media sheet says so, with Install with Homebrew when `brew` is at `/opt/homebrew` or `/usr/local` (it runs `brew install ffmpeg` without prompts or auto-update and Nokren finds ffmpeg as soon as it ends, without a relaunch; installing Homebrew itself needs an administrator password and stays the user's); transcription falls back to AVFoundation for the files macOS reads (WAV, AIFF, M4A, MP3, the audio of MP4 and MOV). yt-dlp is installed from Settings → Tools or `nokren tools install`.
- Settings → Tools → Command Line and Agents copies the exact commands that link the CLI, register the MCP server with Claude Code or Codex, and link the Agent Skill, for the running copy's path.

## First launch

No network request, no dialog. The app registers the browser host manifests (Settings → Browser Extension turns that off) and opens the main window. Notifications are requested only when a background job (menu bar, Finder) first needs one. Models, yt-dlp and ffmpeg are fetched only on request.

## Updates

There is no update mechanism yet: an alpha is replaced by downloading the next zip. An app replaced in place keeps its settings, history and models, and repairs its browser registration at the next launch. Sparkle 2 (EdDSA-signed appcast) is the likely choice for later; it would be the app's first third-party runtime component that talks to a server, so it needs its own privacy entry.
