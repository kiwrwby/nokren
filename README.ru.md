<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/nokren-banner-dark.svg">
    <img src="./docs/assets/nokren-banner-light.svg" alt="Nokren" width="100%">
  </picture>
</p>

[english](README.md) / **русский** · [скачать бету](https://github.com/kiwrwby/nokren/releases) · [что нового](CHANGELOG.ru.md)

заливать 8 гигов видео на какой-то сайт, чтобы вытащить из него звук и скачать обратно на тот же мак, мне было лень. написать под это целое приложение почему-то нет.

короче, вот nokren. заодно умеет качать видосы, конвертировать фотки, аудио и видео, расшифровывать записи, перегонять pdf в markdown и чистить ссылки от трекеров. всё обрабатывается на маке. бесплатно, без регистрации и телеметрии.

<p align="center">
  <img src="./docs/assets/nokren-transfers.webp" alt="очередь загрузок и конвертаций" width="100%">
</p>
<p align="center">
  <img src="./docs/assets/nokren-inspector.webp" alt="результат разбора pdf в режиме «для агентов»" width="49%">
  <img src="./docs/assets/nokren-transcribe.webp" alt="настройки расшифровки с моделью small" width="49%">
</p>

## как поставить

**macos 26+**. сборка под intel и apple silicon. расшифровка и загрузка моделей работают только на apple silicon.

1. скачай `.dmg` и `.sha256` из [одного релиза](https://github.com/kiwrwby/nokren/releases). в папке загрузок запусти `shasum -a 256 Nokren-*.dmg` и сверь хеш своего файла с записью в `.sha256`.
2. открой образ, перетащи nokren в «программы» и запусти оттуда.
3. у сборки подпись ad hoc, без нотаризации. если macos заблокировала запуск и ты доверяешь файлу, зайди в **системные настройки → конфиденциальность и безопасность** и разреши открытие nokren. отключать gatekeeper не надо.

обновление вручную. заменяешь приложение в «программах», история, настройки и модели остаются.

## что с ним делать

**скачать видео.** поставь `yt-dlp` через **настройки → инструменты**. жми ⌘l и вставляй ссылку. по умолчанию nokren ищет mp4 с h.264 и aac. если ссылка из плейлиста, скачается один ролик. если тебе реально нужны все 83, там есть галочка.

по правому клику на скачанном видео можно вытащить звук, сменить формат или расшифровать речь. для конвертации и склейки отдельных дорожек нужен `ffmpeg`. ставится через `brew install ffmpeg` или кнопкой **«установить через homebrew»** в самом приложении.

**сделать субтитры.** в finder правой кнопкой по записи → **службы → расшифровать в nokren**. модель выбирается в разделе **«настройки → расшифровка»** и весит от 79 мб до 3,1 гб. можно разбить разговор по спикерам и сразу сохранить txt, srt, vtt и json. для wav, aiff, m4a, mp3, mp4 и mov расшифровка работает и без ffmpeg. [когда скачиваются модели](docs/privacy.ru.md#сеть)

цепочку «вытащить звук → расшифровать» можно сохранить как пресет. если расшифровка упадёт, по кнопке «повторить» продолжишь с неё. оригиналы остаются на месте. если `talk.txt` уже занят, получишь `talk 2.txt` и `talk 2.srt`.

**перегнать целую папку фоток.** кидаешь её в окно, выбираешь jpeg, png, webp, avif или heic. заодно можно уменьшить все фотки и убрать из них координаты и данные камеры. вложенные папки тоже обработаются.

**вытащить текст из pdf.** кинь файл на иконку в строке меню. в быстром и сбалансированном режимах получишь один файл markdown. в режиме «для агентов» получишь папку с разделами, оглавлением и рисунками. текст со сканов распознаётся на маке. [что останется в кеше](docs/privacy.ru.md#что-остаётся-на-маке)

**почистить ссылку.** прямо в буфере обмена или через [расширение для firefox и chromium](docs/browser-extension.ru.md#установка). `si=…` вылетает, `t=138` остаётся.

## терминал

в разделе **«настройки → инструменты → командная строка и агенты»** есть команда, которая добавит `nokren` в `PATH`. для примера со скачиванием запиши ссылку на видео в `URL`.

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

`nokren --help` · [команды (en)](skills/nokren/references) · [коды выхода (en)](skills/nokren/references/errors.md) · [настройка mcp](docs/mcp.ru.md#клиенты) · [скилл для агентов](docs/distribution.ru.md#установка)

## где подвох

- **«поделиться → nokren»** включается через **настройки → основные → меню «поделиться»**. вместо оригинала heic макось иногда передаёт копию в png. если нужен именно heic, перетащи файл из finder.
- действия nokren видны в «командах», но без team id macos 27.3 отказывается их запускать.
- расширение для браузера ставится вручную. под safari его нет.
- проверено на apple silicon с macos 27. сборку под intel запускали только через rosetta. macos 26, voiceover и управление с клавиатуры ещё предстоит полноценно проверить.
- английский и русский вычитаны. остальные 28 переводов пока черновые.

## сборка

понадобятся xcode 27, swift 6 и [xcodegen](https://github.com/yonaskolb/XcodeGen). последняя команда запускает отдельную копию со своими настройками и домашней папкой.

```sh
swift test
swift build
xcodegen generate
xcodebuild -project Nokren.xcodeproj -scheme Nokren -derivedDataPath build/DerivedData build
scripts/qa/isolated-app.sh build/DerivedData/Build/Products/Debug/Nokren.app
```

[сборка релиза](docs/distribution.ru.md) · [архитектура](docs/architecture.ru.md) · [приватность](docs/privacy.ru.md) · [локализация](docs/localization.ru.md) · [зависимости](docs/dependencies.ru.md) · [сторонние лицензии](docs/third-party-licenses.ru.md) · [no ransom license](LICENSE)
