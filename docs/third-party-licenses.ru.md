# сторонний код и лицензии

[english](third-party-licenses.md) / **русский** · [nokren](../README.ru.md)

опись относится к проверке от 30 ноября 2026 года. релиз собран через `scripts/release/build.sh` из чистого клона на `a786bff` под arm64 и x86_64. для каждого бинарника проверили `strings` и `otool -L`, а также `Package.resolved` и включённые в репозиторий исходники.

собственный код nokren распространяется по [NO RANSOM LICENSE](../LICENSE). в приложении она лежит в `Contents/Resources/LICENSE.txt`. по пункту 5 у перечисленных ниже компонентов остаются свои лицензии. здесь переведена опись. оригинальные тексты собраны в [ThirdPartyNotices.txt](../App/Resources/ThirdPartyNotices.txt).

## что встроено

- **libwebp с sharpyuv 1.6.0**. исходный тег `v1.6.0` через SDWebImage/libwebp-Xcode 1.6.0. в `Vendored/libwebp` взяты `libwebp/src` и `libwebp/sharpyuv` без изменений исходного кода. локальный пакет swiftpm, статическая линковка с `Contents/MacOS/Nokren` и `Contents/Helpers/nokren`. для c в обеих архитектурах и всех конфигурациях задан `-O3`. лицензия BSD-3-Clause и патентное разрешение google (`PATENTS`).
- **WhisperKit и SpeakerKit**. [argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift) 1.1.1, ревизия `1bbc57cb7fe6410248a685b1c5a3c6d56adc2ed4`, MIT. оба продукта статически подключены через swiftpm к `Nokren` и `nokren`. TTSKit и ArgmaxCLI не линкуются.
- **ArgmaxCore** из того же пакета — зависимость whisperkit в обоих бинарниках. в `Sources/ArgmaxCore/External` входят изменённые argmax части hub и tokenizers из huggingface/swift-transformers 1.1.6. собственный код argmax под MIT, производные файлы под Apache-2.0 (см. `NOTICES`).

у `Contents/Helpers/nokren-browser-host` только собственный код и системные фреймворки apple. сторонних динамических библиотек и фреймворков в поставке нет. `otool -L` показывает только `/System` и `/usr/lib`. `swift-argument-parser` 1.8.2 из `Package.resolved` нужен cli argmax-oss-swift и в nokren не линкуется.

### уведомления

- BSD-3-Clause требует приложить уведомление об авторских правах, условия и отказ от гарантий. имена нельзя использовать для заявления о поддержке продукта. `App/Resources/ThirdPartyNotices.txt` содержит исходные `COPYING` и `PATENTS`. в сборке файл лежит в `Contents/Resources/ThirdPartyNotices.txt`.
- для MIT нужны уведомления об авторских правах и разрешении. в файл включена `LICENSE` пакета argmax-oss-swift.
- для частей под Apache-2.0 нужны сама лицензия, исходные уведомления и отметка об изменениях. в поставку включён `NOTICES` пакета с текстом лицензии и указанием на изменения argmax. в локальной копии swift-transformers отдельного `NOTICE` нет. наличие и необходимость включения такого файла из исходного репозитория не проверяли.
- `scripts/release/notices.sh` собирает файл из локальных исходников и скачанных зависимостей. `build.sh` отклоняет устаревший файл. `verify.sh` проверяет его наличие в приложении.

## что устанавливается отдельно

| компонент | откуда берётся | лицензия и условия |
|---|---|---|
| yt-dlp (`yt-dlp_macos`) | из релизов github.com/yt-dlp/yt-dlp по запросу, с проверкой sha256 перед установкой в application support | Unlicense. внутри пакета pyinstaller есть python и другие компоненты со своими лицензиями |
| ffmpeg и ffprobe | системная установка через homebrew. кнопка запускает `brew install ffmpeg`. отдельный процесс | LGPL-2.1+ либо GPL. у сборки homebrew с x264/x265 — GPL. для включения в поставку запланирован вариант только под LGPL без `--enable-gpl` и x264/x265, с уведомлениями и предложением исходников |
| deno, node или bun | системная среда js для работы yt-dlp с youtube | MIT |
| модели whisper core ml (`argmaxinc/whisperkit-coreml`) | скачиваются в папку моделей | у репозитория MIT, у весов whisper от openai Apache-2.0. условия сторонних моделей смотри в их репозиториях |
| токенизаторы whisper (`openai/whisper-*`) | скачиваются вместе с моделью | Apache-2.0 |
| модели pyannote для speakerkit (`argmaxinc/speakerkit-coreml`, `556fc52`) | для определения спикеров, папка `speakerkit-pyannote-v3` | репозиторий CC BY 4.0. argmax перевёл в core ml модели pyannote/segmentation-3.0 (MIT), WeSpeaker ResNet34 VoxCeleb в поставке pyannote (CC BY 4.0) и VBx PLDA (Apache-2.0) |

при распространении CC BY 4.0 требует указать авторство, ссылку на лицензию и изменения. файлы моделей в поставку nokren не входят. авторство всё равно указано в «настройки → расшифровка» и `ThirdPartyNotices.txt`.

для фреймворков apple (SwiftUI, AppKit, PDFKit, Vision, Core ML, AVFoundation, CryptoKit, App Intents) и SF Symbols действует лицензия xcode и sdk.

## расширение браузера

в `Extension/` только код nokren, сторонних библиотек нет. расширение распространяется отдельно от приложения.
