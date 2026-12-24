# установка и выпуск

[english](distribution.md) / **русский** · [nokren](../README.ru.md)

## установка

[первый запуск](../README.ru.md#как-поставить) · [скачать сборку](https://github.com/kiwrwby/nokren/releases)

держи nokren в `/Applications`. при запуске из загрузок macos иногда переносит приложение во временную папку (app translocation). из неё не получится зарегистрировать расширение браузера.

команды для запущенной копии есть в разделе **«настройки → инструменты → командная строка и агенты»**. если хочешь вручную подключить cli и скилл для claude code, проверь, что `~/.local/bin` входит в `PATH`, и создай ссылки.

```sh
mkdir -p ~/.local/bin ~/.claude/skills
ln -s /Applications/Nokren.app/Contents/Helpers/nokren ~/.local/bin/nokren
ln -s /Applications/Nokren.app/Contents/Resources/skills/nokren ~/.claude/skills/nokren
```

для codex и opencode ссылка на тот же скилл должна лежать в `<проект>/.agents/skills/nokren`. старый скилл для pdf вместе с ним не нужен. [mcp настраивается отдельно](mcp.ru.md#клиенты).

yt-dlp ставится через «настройки → инструменты» или `nokren tools install`. если homebrew установлен в `/opt/homebrew` или `/usr/local`, nokren предложит запустить `brew install ffmpeg`. на время установки автообновление homebrew отключается. перезапускать приложение не придётся.

## первый запуск и обновления

при обычном запуске nokren регистрирует [браузерный модуль](browser-extension.ru.md#как-это-работает) и открывает окно. в сеть не выходит, инструменты сам не ставит. разрешение на уведомления запросит, когда оно впервые понадобится фоновой задаче.

для обновления замени приложение в той же папке, чтобы ссылки остались рабочими. история, настройки и модели сохранятся. при следующем запуске nokren восстановит отсутствующие и устаревшие регистрации. macos может снова попросить разрешение на запуск.

## если установлено несколько копий

регистрация native messaging указывает на одну копию. если в разделе «настройки → расширение для браузера» указано «использует другую копию», нажми «использовать эту копию». можно также запустить `Contents/Helpers/nokren-browser-host --uninstall` из старой копии.

## дополнительные тесты

запусти из [корня репозитория](../README.ru.md#сборка). первая команда скачивает модель во временную домашнюю папку. вторая обращается к youtube и скачивает реальные модели.

```sh
CFFIXED_USER_HOME=$(mktemp -d) NOKREN_TRANSCRIBE=1 swift test --filter TranscriptionTests
NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests
```

## сборка

```sh
scripts/release/build.sh
scripts/release/verify.sh build/release/Nokren.app
```

по умолчанию результат попадёт в `build/release`. подпись ad hoc, архитектуры `arm64 x86_64`. список можно изменить через `NOKREN_ARCHS`.

скрипт остановится, если на месте сборки есть запущенная или зарегистрированная в браузере копия. при пересборке подпись меняется, поэтому работающая копия может отвергнуть новый модуль. чтобы не затронуть launchservices и «поделиться», укажи отдельную папку вывода.

```sh
git clone . /path/to/clean && cd /path/to/clean
NOKREN_RELEASE_DIR=/path/to/out scripts/release/build.sh
```

`NOKREN_REPLACE_IN_USE=1` отключает проверку. скрипт удаляет предыдущие артефакты из папки вывода, так что не складывай туда ничего лишнего.

### что попадает в сборку

1. сборка проверяет `App/Resources/ThirdPartyNotices.txt`. если файл устарел, запусти `scripts/release/notices.sh`.
2. xcodegen создаёт проект, xcode собирает release. cli попадёт в `Contents/Helpers`, скилл в `Contents/Resources/skills/nokren`, лицензия в `Contents/Resources/LICENSE.txt`.
3. с hardened runtime по очереди подписываются браузерный модуль (`app.nokren.browser-host`), cli (`app.nokren.cli`), «поделиться» и само приложение. дополнительные права есть только у расширения — песочница и чтение выбранных файлов.
4. после проверки приложение упаковывается в zip через `ditto` и в dmg со ссылкой на «программы». образ проверяет `hdiutil verify`.
5. хеши записываются в `Nokren-<version>.sha256`. в `BUILD_INFO.txt` попадают коммит, версия, инструменты сборки, архитектуры, подпись, адрес поддержки и статус нотаризации.

`verify.sh` проверяет архитектуры, минимальную macos 26, системные библиотеки, подписи, права, идентификаторы модулей, cli, переводы, версию, уведомления, лицензию, скилл и адрес поддержки. отладочные хуки, локальные пути сборки и встроенные манифесты native messaging считаются ошибкой.

### сборка с developer id

```sh
NOKREN_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
NOKREN_NOTARY_PROFILE=nokren-notary \
scripts/release/build.sh
scripts/release/verify.sh --distribution build/release/Nokren.app
```

при наличии профиля скрипт отправит zip и dmg в apple, прикрепит билеты и пересоберёт zip с обновлённым приложением. для подписи нужна указанная выше учётная запись с сертификатом.

адрес кнопки поддержки берётся из `NOKREN_SUPPORT_URL` в `project.yml` и ведёт на github sponsors. чтобы заменить его, передай в этой переменной другой https-адрес. с пустым значением получится сборка без карточки и раздела поддержки.

```sh
NOKREN_SUPPORT_URL= scripts/release/build.sh
```

`build.sh` и `verify.sh` не пропускают адреса без https, с именем пользователя или пробелами. для обычного `xcodebuild` передай `NOKREN_SUPPORT_URL=…` как параметр сборки.

## что ещё не проверено

- с подписью ad hoc три пункта получают `BLOCKED` — developer id, нотаризация и gatekeeper. с настоящим сертификатом их не проходили. ключ `--distribution` считает блокировки ошибками.
- [проверку модуля по team id](browser-extension.ru.md#безопасность) ещё не запускали.
- cli x86_64 проверяли через rosetta. на intel mac и на macos 26 приложение не запускали. [для расшифровки нужен apple silicon](architecture.ru.md#доступность-расшифровки).
- побайтовую воспроизводимость сборки не проверяли.

## выпуск на github

1. обнови `MARKETING_VERSION` в `project.yml`, создай коммит и тег.
2. собери тег из чистого клона. для ad hoc допустимы три блокировки выше и ни одной ошибки.
3. приложи к релизу dmg, zip и файл с хешами.

### homebrew cask

из репозитория запусти `scripts/release/cask.sh kiwrwby/nokren` и сохрани stdout в `Casks/nokren.rb` репозитория tap. скрипт читает `build/release` и предполагает, что тег называется `v<version>`. перед публикацией сверь адрес dmg и хеш с релизом.

после публикации установка будет доступна через `brew install --cask <owner>/nokren/nokren`. cask требует macos 26 и создаёт ссылку на cli. **удаление с `--zap` сотрёт также модели, историю, настройки, кеши и регистрации в браузерах.**

установку через cask и первый запуск встроенного cli из терминала после разрешения на запуск приложения пока не проверяли.
