# зависимости и лицензии

[english](dependencies.md) / **русский** · [nokren](../README.ru.md)

| зависимость | зачем нужна | лицензия | в сборке |
|---|---|---|---|
| [libwebp](https://github.com/webmproject/libwebp) 1.6.0 | кодирование webp и mux, статическая линковка через swiftpm | BSD-3-Clause и патентное разрешение | да |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) `yt-dlp_macos` | отдельный процесс. nokren скачивает бинарник, проверяет sha256 и устанавливает в application support | Unlicense | нет |
| ffmpeg и ffprobe | конвертация, извлечение звука, анализ файлов и обработка дорожек для yt-dlp. устанавливаются отдельно через homebrew | LGPL или GPL в зависимости от сборки | нет |
| [argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift) 1.1.1 | whisperkit, speakerkit и argmaxcore через swiftpm. в argmaxcore есть изменённый код hub и tokenizers из huggingface/swift-transformers 1.1.6 | MIT, для частей swift-transformers — Apache-2.0, см. `NOTICES` пакета | да |
| модели whisper для core ml из [argmaxinc/whisperkit-coreml](https://huggingface.co/argmaxinc/whisperkit-coreml) | скачиваются в выбранную папку по [правилам загрузки](privacy.ru.md#сеть) | репозиторий MIT, исходные веса `openai/whisper-*` под Apache-2.0 | нет |
| токенизаторы `openai/whisper-base`, `-small`, `-large-v3` | `tokenizer.json` и `tokenizer_config.json` скачиваются с моделью | Apache-2.0 | нет |
| deno, node или bun | отдельная среда js для экстрактора youtube в yt-dlp. ищется в системе | MIT | нет |

в `Vendored/libwebp` лежат `src`, `sharpyuv`, заголовки и исходные `COPYING` и `PATENTS` из SDWebImage/libwebp-Xcode 1.6.0. локальная зависимость позволяет задать `unsafeFlags(["-O3"])` во всех конфигурациях. иначе swiftpm собирает удалённую зависимость с флагами основного проекта, а в debug кодирование замедляется примерно в 20 раз.

`swift-argument-parser` попал в `Package.resolved` из-за cli самого argmax-oss-swift. nokren с ним не линкуется. для pdf нужны только системные pdfkit, vision и cryptokit.

`scripts/release/notices.sh` обновляет `App/Resources/ThirdPartyNotices.txt`. если файл устарел, сборка прервётся. в приложении он лежит в `Contents/Resources/ThirdPartyNotices.txt`. yt-dlp, ffmpeg, модели и токенизаторы в поставку не входят.

план для возможной поставки ffmpeg вместе с приложением — сборка только под LGPL без `--enable-gpl` и x264/x265, с предложением получить исходники. pngquant, gifsicle и jpegoptim не включали из-за GPL. вместо отдельного процесса cwebp используется библиотека, чтобы сохранить метаданные.

[состав бинарников и уведомления](third-party-licenses.ru.md)
