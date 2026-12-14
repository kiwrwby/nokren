# Distribution

How a release is built, checked, published and installed. Nothing here uploads anything except notarization, which runs only when `NOKREN_NOTARY_PROFILE` is set.

## Build

```sh
scripts/release/build.sh                       # ad hoc signed
NOKREN_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
NOKREN_NOTARY_PROFILE=nokren-notary \
NOKREN_SUPPORT_URL=https://… scripts/release/build.sh   # signed and notarized
scripts/release/verify.sh --distribution build/release/Nokren.app
```

Output goes to `build/release`, or `NOKREN_RELEASE_DIR`. The script stops if the `Nokren.app` it would replace is running or is the one browsers start their helper from: an ad hoc rebuild has a new cdhash, so the peer check would refuse the helper. `NOKREN_REPLACE_IN_USE=1` replaces it anyway. A build into another folder leaves no LaunchServices or Share menu registration, so a release can be checked on a Mac where Nokren is in daily use:

```sh
git clone . /path/to/clean && cd /path/to/clean
NOKREN_RELEASE_DIR=/path/to/out scripts/release/build.sh
```

`build.sh`:

1. Checks that `App/Resources/ThirdPartyNotices.txt` is current (`scripts/release/notices.sh` regenerates it).
2. Runs `xcodegen generate` and `xcodebuild` Release for `arm64 x86_64` (`NOKREN_ARCHS`), with `NOKREN_SUPPORT_URL` in Info.plist.
3. Builds the `nokren` CLI into `Contents/Helpers/nokren`, and copies `skills/nokren` to `Contents/Resources/skills/nokren` and `LICENSE` to `Contents/Resources/LICENSE.txt`.
4. Signs inside-out with the hardened runtime: `nokren-browser-host` (`app.nokren.browser-host`, which the peer check names), `nokren` (`app.nokren.cli`), the Share extension with its two sandbox entitlements, then the app. No other entitlements: the app isn't sandboxed and needs no hardened-runtime exceptions.
5. Runs `verify.sh`, zips with `ditto`, and with a notary profile notarizes, staples and zips again.
6. Builds `Nokren-<version>.dmg` (the app and a link to `/Applications`), checks it with `hdiutil verify`, and signs and notarizes it when it can. `Nokren-<version>.sha256` lists the zip's and the DMG's SHA-256.
7. Writes `BUILD_INFO.txt`: version, commit, toolchain, archs, signature, support URL, notarization.

`verify.sh` prints PASS, FAIL or BLOCKED for: universal archs and hardened runtime on every binary, system libraries only, macOS 26.0 minimum, no QA hooks, no `/Users/…`, DerivedData or `.build` paths, no entitlements except the Share extension's two, every translation present, helper identifiers, `codesign --verify --deep --strict`, Developer ID and team, stapled ticket, `spctl`, version, support URL (empty or https), license, notices and skill bundled, no native messaging manifest inside the bundle, and a working bundled CLI. BLOCKED means a missing credential. It is never a pass, and `--distribution` turns it into a failure.

## What isn't verified

- Releases are signed ad hoc, so Developer ID signing, notarization, stapling and Gatekeeper acceptance are BLOCKED in `verify.sh`. The commands follow Apple's documented flow and haven't been run with real credentials.
- The team-signed path of the browser bridge's peer check is untested (browser-extension.md).
- The x86_64 slices build and pass `verify.sh`, and the CLI's slice runs under Rosetta. The app hasn't run on an Intel Mac. Transcription is refused on x86_64 (architecture.md, Availability).
- Byte-identical rebuilds weren't checked.

## Releases and the Homebrew tap

Builds ship as GitHub Releases (universal `Nokren-<version>.dmg` and `.zip`, plus `.sha256`) and through a custom Homebrew tap. Developer ID, notarization, the Mac App Store and Sparkle aren't part of the release process, so the first launch is blocked by Gatekeeper until the user clicks Open Anyway. Neither the docs nor the cask nor any script tells anyone to remove the quarantine attribute or turn Gatekeeper off.

Steps, all run by the maintainer:

1. Set `MARKETING_VERSION` in project.yml, commit, tag `v<version>`.
2. `scripts/release/build.sh` from a clean checkout of the tag; `verify.sh` must show only the three BLOCKED rows.
3. Create the GitHub release for the tag with the DMG, the zip and the `.sha256` file.
4. `scripts/release/cask.sh > Casks/nokren.rb` in the tap repository (`<owner>/homebrew-nokren`), check the URL resolves to the uploaded DMG, commit and push.
5. Users run `brew install --cask <owner>/nokren/nokren`. The cask needs macOS 26, links `nokren` onto PATH, shows the Open Anyway caveat, and its `zap` removes Application Support, Caches, preferences and the browser host manifests, models and history included.

Not checked: `brew install` of the generated cask, and whether Open Anyway on the app also clears the bundled `nokren` when it runs from Terminal first.

## Installing

- Drag `Nokren.app` to `/Applications`. Run from Downloads it is translocated, and the browser extension asks to move it first.
- CLI: `ln -s /Applications/Nokren.app/Contents/Helpers/nokren ~/.local/bin/nokren` (any folder on PATH). The link survives updates in place.
- Agents: link the bundled skill (`ln -s /Applications/Nokren.app/Contents/Resources/skills/nokren ~/.claude/skills/nokren`, or `<project>/.agents/skills/nokren` for Codex and OpenCode) and register the MCP server with the client's own command (mcp.md, Clients). Settings › Tools › Command Line and Agents copies these commands for the running copy's path. Nokren never edits an agent's configuration.
- ffmpeg isn't bundled (dependencies.md). The media sheet offers Install with Homebrew when `brew` is at `/opt/homebrew` or `/usr/local`; it runs `brew install ffmpeg` without prompts or auto-update, and Nokren finds ffmpeg when it ends. Installing Homebrew itself stays the user's. yt-dlp comes from Settings › Tools or `nokren tools install`.

## Native messaging on a development Mac

Host manifests are never in the bundle. Each copy writes them at launch, pointing at its own helper, and leaves another copy's working registration alone. When a Debug build in DerivedData owns the registration, the release copy shows "Uses another copy": click Use This Copy, or run `…/Debug/Nokren.app/Contents/Helpers/nokren-browser-host --uninstall`.

## First launch and updates

The first launch makes no network request and shows no dialog. The app registers the browser host manifests and opens its window. Notifications are requested when a background job first needs one. Models, yt-dlp and ffmpeg are fetched only on request.

There is no update mechanism: install the next release over the old one. Settings, history and models stay, and the browser registration is repaired at the next launch. An updater (Sparkle) would be the first component that contacts a server on its own and would need its own privacy entry.
