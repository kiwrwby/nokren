# локализация

[english](localization.md) / **русский** · [nokren](../README.ru.md)

в nokren 30 языков интерфейса. английский — исходный. английский и русский вычитаны. остальные 28 переводов прошли автоматическую проверку и пока остаются черновиками.

локали переводов — ru, uk, be, kk, uz, uz-Cyrl, de, fr, it, nl, es, es-419, pt-PT, pt-BR, pl, cs, sv, zh-Hans, zh-Hant, ja, ko, hi, bn, ur, id, vi, th, ar, tr.

## где лежат строки

| что | файл | как используется |
|---|---|---|
| интерфейс, уведомления, предупреждения, ошибки и заметки ядра | `App/Resources/Localizable.xcstrings` | `Text`, `LocalizedStringKey`, `String(localized:)` |
| фразы и названия для «команд» | `App/Resources/AppShortcuts.xcstrings` | app intents |
| расширение «поделиться» | `ShareExtension/Localizable.xcstrings` | `sync` отправляет ключи `NokrenShare` в отдельный пакет расширения |
| службы finder | `App/Resources/<lang>.lproj/ServicesMenu.strings` | `NSServices` в `project.yml` |
| браузер | `Extension/_locales/<dir>/messages.json` | `browser.i18n.getMessage` через `t()` в `native.js`, `__MSG_extDescription__` в манифесте |

foundation выбирает язык по настройке приложения в «системные настройки → основные → язык и регион → приложения». запасной язык — английский.

`NokrenCore` ищет `String(localized:)` в `Bundle.main`. ошибки и пояснения ядра хранятся в каталоге приложения с пометкой `manual`. там же `Formatting.phase` ищет переводы английских названий этапов. у cli и mcp нет своих `.lproj`. сообщения, команды, имена инструментов и поля структурированных ответов остаются на английском.

браузер выбирает язык панели расширения. статусы, ошибки и заметки приходят из приложения, поэтому в панели могут встретиться два языка. язык интерфейса не определяет язык расшифровки или ocr. за это отвечают параметры задачи и модель.

## обозначения локалей

| каталог | lproj | расширение `_locales` |
|---|---|---|
| es (испания) | es | es |
| es-419 | es-419 | es_419 |
| pt-PT, pt-BR | pt-PT, pt-BR | pt_PT, pt_BR |
| uz (латиница) | uz | uz |
| uz-Cyrl | uz-Cyrl | uz_Cyrl |
| zh-Hans, zh-Hant | zh-Hans, zh-Hant | zh_CN, zh_TW |

таблица соответствий — `LOCALES` в `scripts/l10n/catalog.py`. foundation выбирает es-419 для es-MX и других латиноамериканских регионов, pt-BR для pt и pt-BR, pt-PT для pt-AO и pt-MZ. zh-HK, zh-TW и zh-MO получают zh-Hant, zh-SG и zh-CN — zh-Hans. uz-Latn-UZ получает uz, uz-Cyrl-UZ — uz-Cyrl. если языка нет, проверяется следующий в списке пользователя и в конце английский.

## браузеры

оба браузера загружают все 30 папок `_locales`. chrome ориентируется на язык интерфейса (es-MX → `es_419`, zh-HK → `zh_TW`). интерфейса на be, kk и uz у него нет, выбирается следующий доступный язык. firefox зависит от сборки и языкового пакета. для es-MX он берёт испанский `es`, а `uz_Cyrl` не выбирает.

## правила

- английская фраза служит ключом. изменишь её — нужен новый перевод.
- формы множественного числа используй для одного аргумента (`%lld files`). при нескольких аргументах вынеси счётчик отдельно, например `%@ · документов: %lld`.
- в арабском и урду оборачивай имена файлов, пути и команды в изоляты unicode (FSI U+2068 или LRI U+2066 с закрывающим PDI U+2069). иначе `--ocr` может превратиться в `ocr--`. для `−95%` задай направление слева направо. в путях настроек ставь ← или зеркальный ›. проверка не пропустит → и метки U+200E/U+200F в строках rtl.
- стандартные меню appkit приходят из macos. для be, kk, uz, bn и ur они остаются английскими, даже если собственные пункты приложения переведены.
- `DISTINCT` проверяет, что у отмены и удаления разные подписи.
- `WIDTHS` задаёт пределы для заголовков Size, Speed, ETA, Saved и трёх сегментов переключателя в окне шириной 520 pt. `check` измеряет текст системным шрифтом 13 pt через appkit и `scripts/l10n/textwidth.swift`.
- строки про удаление, приватность, разрешения, скачивание моделей и работу с файлами попадают под `SENSITIVE`. оставляй `needs_review` до вычитки носителем.

## как внести перевод

после правки строк собери приложение и ядро, затем обнови каталоги.

```bash
xcodegen generate --quiet
xcodebuild -project Nokren.xcodeproj -scheme Nokren -configuration Debug -derivedDataPath build/l10n build
swift build --target NokrenCore --scratch-path build/l10n-spm -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/build/l10n-core"
python3 scripts/l10n/catalog.py sync build/l10n build/l10n-core
```

используй отдельный `--scratch-path`. если инкрементальная сборка ничего не компилирует, файлов `.stringsdata` не будет. `sync` добавляет новые ключи, отмечает исчезнувшие как `stale` и сохраняет `manual` у ключей ядра. устаревшие ручные записи удали сам.

выгрузи строки нужного языка, поправь json и примени его.

```bash
python3 scripts/l10n/catalog.py todo de > de.json
# в de.json укажи строку или {"plural": {...}}, при необходимости добавь "review"
python3 scripts/l10n/catalog.py apply de de.json
```

`apply TAG FILE --reviewed` ставит `translated`. используй его только для строк, которые действительно вычитали.

перед коммитом запусти обе проверки.

```bash
python3 scripts/l10n/catalog.py check
python3 scripts/l10n/catalog.py selftest
```

`check` проверяет полноту, подстановки, формы числа по cldr 48, многоточия, изоляты, кнопки удаления, ширину и параметры `$n` в расширении. `selftest` проверяет сам валидатор на намеренно испорченных строках.

## проверка в приложении

запускай изолированную копию из debug-сборки выше. язык передаётся в `QA_LANG`. аргументы после пути к приложению скрипт принимает за файлы.

```sh
app=build/l10n/Build/Products/Debug/Nokren.app
QA_LANG=de scripts/qa/isolated-app.sh "$app"
QA_LANG=ar QA_RTL=1 scripts/qa/isolated-app.sh "$app"
QA_PSEUDO=1 scripts/qa/isolated-app.sh "$app"
```

посмотри таблицу при стандартной ширине окна, настройки при минимальной, диалоги, инспектор и панель в строке меню. `QA_PSEUDO=1` удваивает строки и помогает найти обрезанные надписи. для арабского и урду добавь `QA_RTL=1`. проверь, что латинские имена файлов не разваливаются, а кнопки воспроизведения не отражаются зеркально.
