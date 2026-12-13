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

`build.sh` writes to `build/release`, or to `NOKREN_RELEASE_DIR`. It stops if the `Nokren.app` it would replace is running or is the one browsers on this Mac start their helper from: an ad hoc rebuild has another cdhash, so the peer check would refuse that helper. `NOKREN_REPLACE_IN_USE=1` replaces it anyway. A build into another folder leaves no LaunchServices or Share menu registration behind, so a release can be checked on a Mac where Nokren is in daily use:

```sh
git clone . /path/to/clean && cd /path/to/clean
NOKREN_RELEASE_DIR=/path/to/out scripts/release/build.sh
```

`build.sh`:

1. Checks `App/Resources/ThirdPartyNotices.txt` is current (`scripts/release/notices.sh` regenerates it from libwebp's `COPYING`/`PATENTS` and argmax-oss-swift's `LICENSE`/`NOTICES`; BSD-3-Clause, MIT and Apache-2.0 require them in a binary distribution).
2. `xcodegen generate`, then `xcodebuild` Release for `arm64 x86_64` (`NOKREN_ARCHS`), unsigned, with `NOKREN_SUPPORT_URL` written into Info.plist as `NokrenSupportURL`.
3. Builds the `nokren` CLI with SwiftPM (release, same archs) into `Contents/Helpers/nokren`, and copies `skills/nokren` into `Contents/Resources/skills/nokren` and `LICENSE` to `Contents/Resources/LICENSE.txt`.
4. Signs inside-out with the hardened runtime: `nokren-browser-host` (identifier `app.nokren.browser-host`, which the app's peer check and team requirement name), `nokren` (identifier `app.nokren.cli`), the Share extension with its two sandbox entitlements, then the app. With an identity it adds a secure timestamp. No other entitlements: the app isn't sandboxed and needs none of the hardened-runtime exceptions (no JIT, no unsigned libraries, no DYLD variables).
5. Runs `verify.sh`, zips with `ditto`, and with `NOKREN_NOTARY_PROFILE` submits the zip (`notarytool --wait`), staples the app and zips again.
5a. Builds `Nokren-<version>.dmg` (APFS, ULFO) from the (stapled) app and a link to `/Applications` and checks it with `hdiutil verify`; with an identity it signs the image, with a notary profile it notarizes and staples it too. `Nokren-<version>.sha256` lists the SHA-256 of the zip and the DMG.
6. Writes `BUILD_INFO.txt`: version, commit (and how many tracked files differed), toolchain, archs, signature, support URL, notarization.

`verify.sh` prints PASS, FAIL or BLOCKED for: universal archs and the hardened runtime on every binary, only system libraries linked, macOS 26.0 as the minimum, no QA hooks (`NOKREN_QA…`, Debug only), no `/Users/…`, DerivedData or `.build` paths, no entitlements except the Share extension's two, every translation in the app and the extension, helper identifiers, `codesign --verify --deep --strict`, a Developer ID authority and the same team on the helpers, a stapled ticket, `spctl` acceptance, version, the support URL (empty or https), bundled license, notices and skill, no native messaging manifest inside the bundle, and that the bundled CLI runs. BLOCKED means the build lacks a credential; it is never a pass, and `--distribution` makes it a failure.

## What is verified and what isn't

- Without a Developer ID certificate and notary credentials on this Mac, signing, notarization, stapling and Gatekeeper are BLOCKED. Nothing in this repository claims they work; the commands follow Apple's documented flow and must be run once with real credentials before an alpha ships.
- The team-signed path of the browser bridge's peer check (team + `app.nokren.browser-host`) is implemented but untested without a team (see browser-extension.md).
- Intel (`x86_64`) slices build and pass `verify.sh`. Under Rosetta on Apple silicon the CLI's and the browser host's x86_64 slices run (`arch -x86_64 … models`, `link clean`); the app hasn't been run on an Intel Mac. Transcription in the x86_64 slice crashed under Rosetta (SIGSEGV in WhisperKit's `TextDecoding.prepareDecoderInputs`: on Intel its `FloatType` is `Float`, and it fills Float16 Core ML inputs with 4-byte values), so it is refused on `x86_64` (`TranscriptionError.needsAppleSilicon`).
- Clean checkout: `git clone` of the repository and `build.sh` with no other step built, verified and packaged on 2026-11-30 (Xcode 27.2, Swift 6.4.2). Byte-identical rebuilds weren't checked.
- Third-party code and obligations: [third-party-licenses.md](third-party-licenses.md).
- Checked on 2026-11-23 (ad hoc, this Mac has no signing identity): every check passes except the three BLOCKED ones; the zip is about 13 MB. The first run found the bundle reporting version 1.0: XcodeGen wrote its default `CFBundleShortVersionString` instead of `MARKETING_VERSION` (0.1.0); project.yml now maps both version keys to the build settings.

## Releases and the Homebrew tap

Decided 2026-12-06: Nokren is free. Builds ship as GitHub Releases of this repository (universal `Nokren-<version>.dmg` and `.zip`, plus `Nokren-<version>.sha256`) and through a custom Homebrew tap. Developer ID signing, notarization, the Mac App Store and Sparkle are deferred, so releases are signed ad hoc.

What that means for users: the first launch of a downloaded copy is blocked by Gatekeeper ("Apple could not verify…"). They open System Settings › Privacy & Security and click Open Anyway, once. Nokren's docs and the cask never tell anyone to remove the quarantine attribute or turn Gatekeeper off, and no script here does either.

Steps, all run by the maintainer, none of them automated or run by an agent without the maintainer's go-ahead:

1. Set `MARKETING_VERSION` in project.yml, commit, tag `v<version>`.
2. `scripts/release/build.sh` from a clean checkout of the tag; `verify.sh` must show only the BLOCKED rows for signing, notarization and Gatekeeper.
3. Create the GitHub release for the tag and upload the DMG, the zip and the `.sha256` file from `build/release`.
4. `scripts/release/cask.sh > Casks/nokren.rb` in the tap repository (`<owner>/homebrew-nokren`), check that the URL resolves to the uploaded DMG, commit and push the tap.
5. Users install with `brew install --cask <owner>/nokren/nokren`; the cask links `nokren` from the app onto PATH and shows the Open Anyway caveat.

The cask pins the DMG's SHA-256 from the same files that were uploaded, needs macOS 26 or later (`:tahoe`), and its `zap` removes Application Support, Caches, the preferences and the browser host manifests (the transcription models and history included). Not checked: `brew install` of the generated cask (it would install into this Mac's /Applications), and whether Open Anyway on the app also clears Gatekeeper for the bundled `nokren` binary when it is run from Terminal first.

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
