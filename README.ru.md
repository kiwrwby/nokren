<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/nokren-banner-dark.svg">
    <img src="./docs/assets/nokren-banner-light.svg" alt="Nokren" width="100%">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/kiwrwby/nokren/releases"><img src="./docs/assets/nav/download.ru.svg" alt="скачать бету" width="160"></a>
  <a href="CHANGELOG.ru.md"><img src="./docs/assets/nav/changes.ru.svg" alt="что нового" width="160"></a>
  <a href="docs/privacy.ru.md"><img src="./docs/assets/nav/privacy.ru.svg" alt="приватность" width="160"></a>
  <a href="README.md"><img src="./docs/assets/nav/language.ru.svg" alt="english" width="160"></a>
</p>

nokren — бесплатная утилита для macos. скачивает видео, конвертирует файлы и расшифровывает записи прямо на маке.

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

## как пользоваться

**скачать видео.** поставь `yt-dlp` через **настройки → инструменты**. жми ⌘l и вставляй ссылку. по умолчанию nokren ищет mp4 с h.264 и aac. по ссылке из плейлиста скачается один ролик. для остальных включи «весь плейлист».

кликни правой кнопкой по готовому файлу в списке, чтобы вытащить звук, сменить формат или расшифровать речь. для конвертации и склейки отдельных дорожек нужен `ffmpeg`. ставится через `brew install ffmpeg` или кнопкой **«установить через homebrew»** в самом приложении.

**сделать субтитры.** в finder правой кнопкой по записи → **службы → расшифровать в nokren**. модель выбирается в разделе **«настройки → расшифровка»** и весит от 79 мб до 3,1 гб. можно разбить разговор по спикерам и сразу сохранить txt, srt, vtt и json. для wav, aiff, m4a, mp3, mp4 и mov расшифровка работает и без ffmpeg. [когда скачиваются модели](docs/privacy.ru.md#сеть)

цепочку «вытащить звук → расшифровать» можно сохранить как пресет. если расшифровка прервётся, нажми «повторить». извлекать звук заново не придётся.

nokren не перезаписывает файлы. если `talk.txt` уже занят, получишь `talk 2.txt` и `talk 2.srt`.

**конвертировать фото.** перетащи папку в окно и выбери jpeg, png, webp, avif или heic. можно сразу уменьшить фотографии и убрать координаты и данные камеры. nokren обработает и вложенные папки.

**вытащить текст из pdf.** кинь файл на иконку в строке меню. в быстром и сбалансированном режимах получишь один файл markdown. в режиме «для агентов» получишь папку с разделами, оглавлением и рисунками. текст со сканов распознаётся на маке. [что останется в кеше](docs/privacy.ru.md#что-остаётся-на-маке)

**почистить ссылку.** включи очистку в буфере обмена или используй [расширение для firefox и chromium](docs/browser-extension.ru.md#установка). из ссылки на youtube nokren уберёт трекер `si=…` и оставит таймкод `t=138`.

## терминал

в разделе **«настройки → инструменты → командная строка и агенты»** есть команда, которая добавит `nokren` в `PATH`. для примера со скачиванием запиши ссылку на видео в `URL`.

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
  <a href="skills/nokren/references"><img src="./docs/assets/nav/commands.ru.svg" alt="команды (en)" width="160"></a>
  <a href="skills/nokren/references/errors.md"><img src="./docs/assets/nav/exit-codes.ru.svg" alt="коды выхода (en)" width="160"></a>
  <a href="docs/mcp.ru.md#клиенты"><img src="./docs/assets/nav/mcp.ru.svg" alt="настройка mcp" width="160"></a>
  <a href="docs/distribution.ru.md#установка"><img src="./docs/assets/nav/skill.ru.svg" alt="скилл для агентов" width="160"></a>
</p>

## ограничения

- **«поделиться → nokren»** включается через **настройки → основные → меню «поделиться»**. иногда macos передаёт копию heic в формате png. если нужен именно heic, перетащи файл из finder.
- действия nokren видны в «командах», но на macos 27.3 без team id они не запускаются.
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

<p align="center">
  <a href="docs/distribution.ru.md"><img src="./docs/assets/nav/release.ru.svg" alt="сборка релиза" width="216"></a>
  <a href="docs/architecture.ru.md"><img src="./docs/assets/nav/architecture.ru.svg" alt="архитектура" width="216"></a>
  <a href="docs/localization.ru.md"><img src="./docs/assets/nav/localization.ru.svg" alt="локализация" width="216"></a><br>
  <a href="docs/dependencies.ru.md"><img src="./docs/assets/nav/dependencies.ru.svg" alt="зависимости" width="216"></a>
  <a href="docs/third-party-licenses.ru.md"><img src="./docs/assets/nav/third-party.ru.svg" alt="сторонние лицензии" width="216"></a>
  <a href="LICENSE"><img src="./docs/assets/nav/license.svg" alt="no ransom license" width="216"></a>
</p>
