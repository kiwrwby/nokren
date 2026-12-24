<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/nokren-banner-dark.svg">
    <img src="./docs/assets/nokren-banner-light.svg" alt="Nokren" width="100%">
  </picture>
</p>

**english** / [русский](README.ru.md) · [download the beta](https://github.com/kiwrwby/nokren/releases) · [changelog](CHANGELOG.md)

i was too lazy to upload an 8 gb video to some website just to get the audio back. apparently i wasn't too lazy to write a whole mac app for it.

nokren also downloads videos, converts photos, audio and video, transcribes recordings, turns pdfs into markdown and cleans up links. files stay on your mac. free, no account, no telemetry.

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

## what you can do with it

**download a video.** install `yt-dlp` in **settings → tools**. hit ⌘l and paste a link. nokren prefers mp4 with h.264 and aac. a link from a playlist gets you one video. there's a checkbox if you really did want all 83.

right-click the finished download to pull out the audio, convert it or get a transcript. conversion and merging separate streams need `ffmpeg`. run `brew install ffmpeg` or click **install with homebrew**.

**get subtitles.** right-click a recording in finder → **services → transcribe with nokren**. pick a model in **settings → transcription** (79 mb to 3.1 gb). you can label speakers and export txt, srt, vtt and json together. wav, aiff, m4a, mp3, mp4 and mov work without ffmpeg. [model download settings](docs/privacy.md#network)

save “extract audio → transcribe” as a preset if you do this a lot. if the second step fails, retry starts there. originals stay put. if `talk.txt` already exists, the next pair is `talk 2.txt` and `talk 2.srt`.

**convert a whole folder of photos.** drop it on the window. pick jpeg, png, webp, avif or heic. you can resize everything and strip camera and location data in the same pass. subfolders count too.

**get text out of a pdf.** drop it on the menu bar icon. fast and balanced give you one markdown file. agent-ready gives you a folder with sections, an index and figures. scans go through local ocr. [what stays in the cache](docs/privacy.md#stored-on-this-mac)

**clean links.** from the clipboard or the [firefox / chromium extension](docs/browser-extension.md#install). `si=…` goes, `t=138` stays.

## cli

**settings → tools → command line and agents** has the command to put `nokren` on your `PATH`. set `URL` to a video link for the download example.

```sh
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

`nokren --help` · [commands](skills/nokren/references) · [exit codes](skills/nokren/references/errors.md) · [mcp setup](docs/mcp.md#clients) · [agent skill](docs/distribution.md#installing)

## the fine print

- enable **share → nokren** in **settings → general → share menu**. macos can hand over a png copy of an heic photo. drag the original from finder if you want the actual file.
- shortcuts lists the actions. macos 27.3 won't run them without a team id.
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

[release builds](docs/distribution.md) · [architecture](docs/architecture.md) · [privacy](docs/privacy.md) · [localization](docs/localization.md) · [dependencies](docs/dependencies.md) · [third-party licenses](docs/third-party-licenses.md) · [no ransom license](LICENSE)
