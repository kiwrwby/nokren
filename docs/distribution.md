# Distribution

**english** / [русский](distribution.ru.md) · [nokren](../README.md)

## Installing

[Download and first launch](../README.md#install) · [GitHub Releases](https://github.com/kiwrwby/nokren/releases)

Keep Nokren in `/Applications`. Running it from Downloads can trigger app translocation, which prevents browser registration.

**Settings → Tools → Command Line and Agents** provides commands for the running copy. To link the bundled CLI and Claude Code skill by hand, make sure `~/.local/bin` is on your PATH, then run these commands.

```sh
mkdir -p ~/.local/bin ~/.claude/skills
ln -s /Applications/Nokren.app/Contents/Helpers/nokren ~/.local/bin/nokren
ln -s /Applications/Nokren.app/Contents/Resources/skills/nokren ~/.claude/skills/nokren
```

For Codex or OpenCode, link the same skill at `<project>/.agents/skills/nokren`. Skip the older PDF-only skill if you use this one. [MCP setup](mcp.md#clients) is separate.

Install yt-dlp in **Settings → Tools** or with `nokren tools install`. Nokren can run `brew install ffmpeg` if it finds Homebrew under `/opt/homebrew` or `/usr/local`. It disables Homebrew auto-update for that run and detects ffmpeg when installation finishes.

## First launch and updates

At launch Nokren registers the [browser helper](browser-extension.md#pieces) and opens its window. It doesn't contact a server or install tools. The first background job that needs a notification triggers the permission prompt.

Updates are manual. Replace the app in place to keep the links above working. Settings, history and models survive the update. At next launch Nokren repairs missing or stale browser registrations. macOS may ask you to approve the app again.

## Native messaging on a development Mac

A working registration belongs to one copy of Nokren. If **Settings → Browser Extension** says **Uses another copy**, click **Use This Copy**. Alternatively, run the other copy's `Contents/Helpers/nokren-browser-host --uninstall`.

## Opt-in tests

Run these from a [source checkout](../README.md#build). The first downloads a speech model into a temporary home. The second uses YouTube and real model downloads.

```sh
CFFIXED_USER_HOME=$(mktemp -d) NOKREN_TRANSCRIBE=1 swift test --filter TranscriptionTests
NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests
```

## Build

```sh
scripts/release/build.sh
scripts/release/verify.sh build/release/Nokren.app
```

By default the build is universal (`arm64 x86_64`), signed ad hoc and written to `build/release`. Set `NOKREN_ARCHS` to change the architectures.

The script stops before replacing an app that's running or registered with a browser. Rebuilding changes the ad hoc signature, so the running app could reject the new helper. Use a separate output directory to avoid disturbing LaunchServices and Share registrations.

```sh
git clone . /path/to/clean && cd /path/to/clean
NOKREN_RELEASE_DIR=/path/to/out scripts/release/build.sh
```

`NOKREN_REPLACE_IN_USE=1` overrides the check. Build in a dedicated directory. The script clears earlier release artifacts there.

### Bundle and verification

1. Check `App/Resources/ThirdPartyNotices.txt`. Regenerate stale notices with `scripts/release/notices.sh`.
2. Run XcodeGen and build Release. Bundle the CLI in `Contents/Helpers`, the skill in `Contents/Resources/skills/nokren` and the license in `Contents/Resources/LICENSE.txt`.
3. Sign the browser host (`app.nokren.browser-host`), CLI (`app.nokren.cli`), Share extension and app in that order with the hardened runtime. Only Share has entitlements (sandbox and read-only access to selected files).
4. Verify the app, zip it with `ditto`, then build a DMG with an Applications link. Check the image with `hdiutil verify`.
5. Write the ZIP and DMG hashes to `Nokren-<version>.sha256`. `BUILD_INFO.txt` records the commit, version, toolchain, architectures, signature, support URL and notarization status.

`verify.sh` checks architectures, macOS 26 deployment target, system libraries, signing, entitlements, helper IDs and the bundled CLI. It checks translations, version, notices, license, skill and support URL, and rejects QA hooks, local build paths and embedded native messaging manifests.

### Optional Developer ID build

```sh
NOKREN_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
NOKREN_NOTARY_PROFILE=nokren-notary \
scripts/release/build.sh
scripts/release/verify.sh --distribution build/release/Nokren.app
```

With a notary profile, the script submits the ZIP and DMG to Apple, staples the tickets and rebuilds the ZIP after stapling the app. Signing requires the identity above.

The support link comes from `NOKREN_SUPPORT_URL` in `project.yml` and points to GitHub Sponsors. Set the variable to another HTTPS URL to replace it, or set it empty to build without support actions:

```sh
NOKREN_SUPPORT_URL= scripts/release/build.sh
```

`build.sh` and `verify.sh` reject URLs that aren't HTTPS or contain a user name or spaces. For a plain `xcodebuild`, pass `NOKREN_SUPPORT_URL=…` as a build setting.

## What isn't verified

- Ad hoc builds report **BLOCKED** for Developer ID, notarization and Gatekeeper. These checks haven't run with a real identity. `--distribution` treats blocked checks as failures.
- The [team-signed helper check](browser-extension.md#security) is untested.
- The x86_64 CLI runs under Rosetta. The app hasn't been tested on Intel hardware or macOS 26. [Transcription requires Apple silicon](architecture.md#availability).
- Byte-for-byte reproducibility hasn't been tested.

## Releases and the Homebrew tap

1. Set `MARKETING_VERSION` in `project.yml`, commit and tag the release.
2. Build from a clean checkout of the tag. For an ad hoc release, expect only the three blocked checks above and no failures.
3. Attach the DMG, ZIP and checksum file to the GitHub release.

### Optional cask

From the Nokren checkout, run `scripts/release/cask.sh kiwrwby/nokren` and save stdout as `Casks/nokren.rb` in the tap repository. The script reads `build/release` and assumes the tag is `v<version>`. Check that the generated DMG URL and checksum match the published asset before pushing the cask.

Once published, the install command is `brew install --cask <owner>/nokren/nokren`. The cask requires macOS 26 and links the CLI. **Uninstalling with `--zap` also deletes models, history, preferences, caches and browser registrations.**

The cask install and first launch of the bundled CLI from Terminal after approving the app are untested.
