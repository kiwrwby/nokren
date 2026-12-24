<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/nokren-banner-dark.svg">
    <img src="./docs/assets/nokren-banner-light.svg" alt="Nokren" width="100%">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/kiwrwby/nokren/releases"><img src="./docs/assets/nav/download.svg" alt="download beta" width="160"></a>
  <a href="CHANGELOG.md"><img src="./docs/assets/nav/changes.svg" alt="changelog" width="160"></a>
  <a href="docs/privacy.md"><img src="./docs/assets/nav/privacy.svg" alt="privacy" width="160"></a>
  <a href="README.ru.md"><img src="./docs/assets/nav/language.svg" alt="русский" width="160"></a>
</p>

nokren is a free mac app for downloading videos, converting files and transcribing recordings locally.

<p align="center">
  <img src="./docs/assets/nokren-transfers.webp" alt="The transfers table with finished image, PDF, transcription and download jobs and one video conversion in progress" width="100%">
</p>
<p align="center">
  <img src="./docs/assets/nokren-inspector.webp" alt="The inspector for a PDF converted to an Agent-Ready package" width="49%">
  <img src="./docs/assets/nokren-transcribe.webp" alt="The transcription sheet with the Small model on this Mac" width="49%">
</p>

## install

**macos 26+**. intel and apple silicon. transcription and model downloads need apple silicon.

1. grab the `.dmg` and `.sha256` from the [same release](https://github.com/kiwrwby/nokren/releases). run `shasum -a 256 Nokren-*.dmg` in the download folder and compare the hash for your file.
2. drag nokren to applications and open it from there.
3. the build is signed ad hoc and isn't notarized. if macos blocks it and you trust the download, go to **system settings → privacy & security → open anyway**. leave gatekeeper on.

to update, replace the app. your history, settings and models stay put.

## usage

**download a video.** install `yt-dlp` in **settings → tools**. hit ⌘l and paste a link. nokren prefers mp4 with h.264 and aac. playlist links with a video id download just that video unless you select **whole playlist**.

right-click a finished download to extract audio, convert the file or get a transcript. converting media and merging separate streams require `ffmpeg`. run `brew install ffmpeg` or click **install with homebrew**.

**get subtitles.** right-click a recording in finder → **services → transcribe with nokren**. pick a model in **settings → transcription** (79 mb to 3.1 gb). you can label speakers and export txt, srt, vtt and json together. wav, aiff, m4a, mp3, mp4 and mov work without ffmpeg. [model download settings](docs/privacy.md#network)

you can save “extract audio → transcribe” as a preset. if transcription fails, **retry** skips the audio extraction step.

nokren never overwrites a file. if `talk.txt` already exists, the next pair is `talk 2.txt` and `talk 2.srt`.

**convert photos.** drop a folder on the window and choose jpeg, png, webp, avif or heic. you can resize photos and remove camera and location data in the same pass. nokren includes subfolders.

**get text out of a pdf.** drop it on the menu bar icon. fast and balanced give you one markdown file. agent-ready gives you a folder with sections, an index and figures. scans go through local ocr. [what stays in the cache](docs/privacy.md#stored-on-this-mac)

**clean links.** enable clipboard cleaning or use the [firefox / chromium extension](docs/browser-extension.md#install). on youtube links, nokren removes the tracking parameter `si=…` and keeps the timestamp `t=138`.

## cli

**settings → tools → command line and agents** has the command to put `nokren` on your `PATH`. set `URL` to a video link for the download example.

```sh
nokren --help
nokren tools install
nokren download --max-height 1080 --to ~/Movies "$URL"
nokren convert --format webp --quality 80 --max-size 2560 photos/*.heic
nokren audio --format mp3 clips/*.mp4
nokren video --format mkv --codec hevc --max-height 1080 movie.mov
nokren transcribe --model small --language ru --format txt,srt --download-model talk.mp4
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=138'
nokren doc convert --preset agent --to ~/Notes manual.pdf
nokren doc read --pages 2-4 manual.pdf
```

<p align="center">
  <a href="skills/nokren/references"><img src="./docs/assets/nav/commands.svg" alt="commands" width="160"></a>
  <a href="skills/nokren/references/errors.md"><img src="./docs/assets/nav/exit-codes.svg" alt="exit codes" width="160"></a>
  <a href="docs/mcp.md#clients"><img src="./docs/assets/nav/mcp.svg" alt="mcp setup" width="160"></a>
  <a href="docs/distribution.md#installing"><img src="./docs/assets/nav/skill.svg" alt="agent skill" width="160"></a>
</p>

## limitations

- enable **share → nokren** in **settings → general → share menu**. macos can hand over a png copy of an heic photo. drag the original from finder if you want the actual file.
- nokren actions appear in shortcuts but require a team id to run on macos 27.3.
- the browser extension is a manual install. no safari version.
- tested on apple silicon with macos 27. the intel build has only run under rosetta. macos 26, voiceover and keyboard-only use still need a full pass.
- english and russian have been reviewed. the other 28 translations are drafts.

## build

xcode 27, swift 6 and [xcodegen](https://github.com/yonaskolb/XcodeGen). the last line launches a copy with its own settings and home directory.

```sh
swift test
swift build
xcodegen generate
xcodebuild -project Nokren.xcodeproj -scheme Nokren -derivedDataPath build/DerivedData build
scripts/qa/isolated-app.sh build/DerivedData/Build/Products/Debug/Nokren.app
```

<p align="center">
  <a href="docs/distribution.md"><img src="./docs/assets/nav/release.svg" alt="release builds" width="216"></a>
  <a href="docs/architecture.md"><img src="./docs/assets/nav/architecture.svg" alt="architecture" width="216"></a>
  <a href="docs/localization.md"><img src="./docs/assets/nav/localization.svg" alt="localization" width="216"></a><br>
  <a href="docs/dependencies.md"><img src="./docs/assets/nav/dependencies.svg" alt="dependencies" width="216"></a>
  <a href="docs/third-party-licenses.md"><img src="./docs/assets/nav/third-party.svg" alt="third-party licenses" width="216"></a>
  <a href="LICENSE"><img src="./docs/assets/nav/license.svg" alt="no ransom license" width="216"></a>
</p>
