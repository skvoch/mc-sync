# mc-sync

Список дополнительных модов для Minecraft и PowerShell-скрипт, который их скачивает и кладёт в папку `mods`.

Моды ставятся поверх модпака [Peaceful Valley](https://www.curseforge.com/minecraft/modpacks/peaceful-valley-a-wonderful-cozy-experience) (NeoForge, Minecraft 1.21.1). Скрипт кладётся в папку инстанса этого пака.

## Как пользоваться

1. Скачать `mc-sync.ps1` и `mc-sync.bat` (Code → Download ZIP или по одному файлу через Raw).
2. Положить оба файла в папку Minecraft: обычно это `%APPDATA%\.minecraft`, а для лаунчеров с инстансами (Prism, MultiMC, CurseForge) это папка конкретного инстанса, где лежит `mods`.
3. Запустить `mc-sync.bat` двойным кликом.

Скрипт сам скачает актуальный `mods.json` из этой репы, найдёт подходящие версии модов и положит их в `mods`. Запускать можно сколько угодно раз: уже скачанные моды повторно не качаются.

### Что делает скрипт

- Папкой Minecraft считается папка, где лежит сам скрипт. Если она не похожа на папку Minecraft (нет `options.txt`, `saves`, `versions` или `mods`), он спросит, продолжать ли.
- Моды с Modrinth подбираются под версию игры и загрузчик из `mods.json`, файл проверяется по SHA1.
- Скрипт запоминает, какие файлы поставил сам (`mods\.mc-sync.json`). Если мод убрать из списка, при следующем запуске скрипт удалит его файл. Моды, которые вы положили руками, он не трогает.
- При обновлении мода старая версия удаляется, новая скачивается.

### Параметры

```powershell
.\mc-sync.ps1 -DryRun                 # только показать, что будет сделано
.\mc-sync.ps1 -ListUrl .\mods.json    # взять список из локального файла или другого URL
.\mc-sync.ps1 -Force                  # не спрашивать про "не похоже на папку Minecraft"
```

## Как менять список модов

Редактировать `mods.json`:

```json
{
  "minecraft": "1.21.1",
  "loader": "fabric",
  "mods": [
    { "modrinth": "sodium" },
    { "modrinth": "lithium", "version": "mc1.21.1-0.15.0-fabric" },
    { "name": "Мой мод", "url": "https://example.com/my-mod-1.0.jar" },
    { "url": "https://example.com/download?id=42", "file": "other-mod.jar", "sha1": "..." }
  ]
}
```

- `minecraft` и `loader` (`fabric`, `forge`, `neoforge`, `quilt`) задают, под что искать моды на Modrinth.
- `modrinth` это slug проекта, последняя часть ссылки: `https://modrinth.com/mod/sodium` → `sodium`. По умолчанию берётся самая свежая версия под вашу версию игры, `version` фиксирует конкретную.
- `url` это прямая ссылка на `.jar`. `file` нужен, если имя файла не видно из ссылки. `sha1` необязателен.

После коммита в `main` все, кто запустит скрипт, получат новый набор модов.
