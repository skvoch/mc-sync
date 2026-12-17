<#
  mc-sync: качает моды из списка в репозитории и кладёт их в папку mods.

  Скрипт лежит в папке Minecraft (.minecraft или папка инстанса) и считает её корнем.
  Список модов берётся из mods.json в репозитории, поэтому чтобы обновить моды у всех,
  достаточно поменять mods.json на GitHub.

  Свои моды, которые не из списка, скрипт не трогает. Удаляет он только те файлы,
  которые сам когда-то поставил и которых больше нет в списке.

  Запуск: двойной клик по mc-sync.bat, либо
    powershell -ExecutionPolicy Bypass -File .\mc-sync.ps1 [-ListUrl <url|путь>] [-DryRun] [-Force]
#>
[CmdletBinding()]
param(
    # Откуда брать список модов: URL или локальный путь к mods.json.
    [string]$ListUrl = 'https://raw.githubusercontent.com/skvoch/mc-sync/main/mods.json',
    # Только показать, что будет сделано, ничего не качать и не удалять.
    [switch]$DryRun,
    # Не спрашивать подтверждение, если папка не похожа на папку Minecraft.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # без этого Invoke-WebRequest в PS 5.1 качает очень медленно
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$UserAgent  = 'mc-sync/1.0 (PowerShell mod downloader)'
$McDir      = $PSScriptRoot
$ModsDir    = Join-Path $McDir 'mods'
$StateFile  = Join-Path $ModsDir '.mc-sync.json'

function Write-Info($msg) { Write-Host "  $msg" }
function Write-Ok($msg)   { Write-Host "  + $msg" -ForegroundColor Green }
function Write-Del($msg)  { Write-Host "  - $msg" -ForegroundColor Yellow }
function Write-Err($msg)  { Write-Host "  ! $msg" -ForegroundColor Red }

function Get-FileSha1([string]$path) {
    return (Get-FileHash -Algorithm SHA1 -LiteralPath $path).Hash.ToLowerInvariant()
}

function Get-ModList([string]$source) {
    if ($source -match '^https?://') {
        # Параметр против кеша raw.githubusercontent.com
        $sep = if ($source.Contains('?')) { '&' } else { '?' }
        $url = "$source$($sep)t=$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent }
        $text = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
    } else {
        $text = Get-Content -LiteralPath $source -Raw -Encoding UTF8
    }
    return $text | ConvertFrom-Json
}

# Находит нужную версию мода на Modrinth под версию игры и загрузчик.
function Resolve-Modrinth($mod, [string]$gameVersion, [string]$loader) {
    $slug = $mod.modrinth
    $gv   = [Uri]::EscapeDataString("[""$gameVersion""]")
    $ld   = [Uri]::EscapeDataString("[""$loader""]")
    $api  = "https://api.modrinth.com/v2/project/$slug/version?game_versions=$gv&loaders=$ld"
    $versions = @(Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = $UserAgent })

    if ($mod.version) {
        $versions = @($versions | Where-Object { $_.version_number -eq $mod.version -or $_.id -eq $mod.version })
    }
    if ($versions.Count -eq 0) {
        throw "на Modrinth нет версии '$slug' для $loader $gameVersion"
    }
    # API отдаёт версии от новых к старым; берём первую подходящую.
    $v = $versions[0]
    $file = @($v.files | Where-Object { $_.primary }) | Select-Object -First 1
    if (-not $file) { $file = $v.files[0] }

    $deps = @($v.dependencies | Where-Object { $_.dependency_type -eq 'required' -and $_.project_id } |
               ForEach-Object { $_.project_id })
    return [pscustomobject]@{
        Name      = $slug
        ProjectId = $v.project_id
        FileName  = $file.filename
        Url       = $file.url
        Sha1      = $file.hashes.sha1
        Deps      = $deps
    }
}

# Jar, который лежит в самой репе в папке mods/ рядом с mods.json.
function Resolve-RepoJar($mod, [string]$base) {
    $url = if ($base -match '^https?://') { "$base/mods/" + [Uri]::EscapeDataString($mod.jar) } else { Join-Path (Join-Path $base 'mods') $mod.jar }
    return [pscustomobject]@{
        Name     = if ($mod.name) { $mod.name } else { $mod.jar }
        FileName = $mod.jar
        Url      = $url
        Sha1     = if ($mod.sha1) { $mod.sha1.ToLowerInvariant() } else { $null }
    }
}

function Resolve-Direct($mod) {
    $fileName = if ($mod.file) { $mod.file } else { [IO.Path]::GetFileName(([Uri]$mod.url).AbsolutePath) }
    $fileName = [Uri]::UnescapeDataString($fileName)
    $name = if ($mod.name) { $mod.name } else { $fileName }
    return [pscustomobject]@{
        Name     = $name
        FileName = $fileName
        Url      = $mod.url
        Sha1     = if ($mod.sha1) { $mod.sha1.ToLowerInvariant() } else { $null }
    }
}

# --- Проверка папки --------------------------------------------------------

Write-Host ""
Write-Host "mc-sync: папка Minecraft = $McDir" -ForegroundColor Cyan

$looksLikeMc = (Test-Path (Join-Path $McDir 'options.txt')) -or
               (Test-Path (Join-Path $McDir 'saves')) -or
               (Test-Path (Join-Path $McDir 'versions')) -or
               (Test-Path $ModsDir)
if (-not $looksLikeMc -and -not $Force) {
    Write-Err "Эта папка не похожа на папку Minecraft (нет options.txt, saves, versions или mods)."
    $answer = Read-Host "  Всё равно продолжить? (y/N)"
    if ($answer -notmatch '^(y|yes|д|да)$') { Write-Info "Отменено."; exit 1 }
}

# --- Список модов ----------------------------------------------------------

Write-Info "Беру список модов: $ListUrl"
$list = Get-ModList $ListUrl
# Корень репы: там же, где mods.json.
$RepoBase = if ($ListUrl -match '^https?://') { $ListUrl.Substring(0, $ListUrl.LastIndexOf('/')) } else { Split-Path -Parent (Resolve-Path $ListUrl) }
$gameVersion = $list.minecraft
$loader      = $list.loader
Write-Info "Версия игры: $gameVersion, загрузчик: $loader, модов в списке: $(@($list.mods).Count)"
Write-Host ""

$targets = @()
$failed  = 0
$seenProjects = @{}
$depQueue = New-Object System.Collections.Queue
foreach ($mod in $list.mods) {
    try {
        if ($mod.modrinth) {
            $t = Resolve-Modrinth $mod $gameVersion $loader
            $seenProjects[$t.ProjectId] = $true
            $targets += $t
            foreach ($d in $t.Deps) { $depQueue.Enqueue($d) }
        }
        elseif ($mod.jar)   { $targets += Resolve-RepoJar $mod $RepoBase }
        elseif ($mod.url)   { $targets += Resolve-Direct $mod }
        else                { throw "у записи нет ни 'jar', ни 'modrinth', ни 'url': $($mod | ConvertTo-Json -Compress)" }
    } catch {
        Write-Err "$($_.Exception.Message)"
        $failed++
    }
}

# Обязательные зависимости модов с Modrinth (библиотеки) докачиваются сами.
$depFailed = $false
while ($depQueue.Count -gt 0) {
    $id = $depQueue.Dequeue()
    if ($seenProjects.ContainsKey($id)) { continue }
    $seenProjects[$id] = $true
    try {
        $t = Resolve-Modrinth ([pscustomobject]@{ modrinth = $id }) $gameVersion $loader
        try { $t.Name = (Invoke-RestMethod -Uri "https://api.modrinth.com/v2/project/$id" -Headers @{ 'User-Agent' = $UserAgent }).slug } catch {}
        Write-Info "зависимость: $($t.Name)"
        $targets += $t
        foreach ($d in $t.Deps) { $depQueue.Enqueue($d) }
    } catch {
        Write-Err "зависимость ${id}: $($_.Exception.Message)"
        $failed++; $depFailed = $true
    }
}

# --- Состояние прошлых запусков --------------------------------------------

if (-not (Test-Path $ModsDir)) {
    if (-not $DryRun) { New-Item -ItemType Directory -Path $ModsDir | Out-Null }
}
$previous = @()
if (Test-Path $StateFile) {
    try { $previous = @((Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json).files) } catch { $previous = @() }
}

# --- Скачивание -------------------------------------------------------------

$installed = @()
$added = 0; $kept = 0
foreach ($t in $targets) {
    $dest = Join-Path $ModsDir $t.FileName
    if (Test-Path -LiteralPath $dest) {
        if (-not $t.Sha1 -or (Get-FileSha1 $dest) -eq $t.Sha1) {
            Write-Info "= $($t.FileName)"
            $installed += $t.FileName; $kept++
            continue
        }
    }
    if ($DryRun) {
        Write-Ok "$($t.FileName) (будет скачан)"
        $installed += $t.FileName; $added++
        continue
    }
    $tmp = "$dest.part"
    try {
        if ($t.Url -notmatch '^https?://') { Copy-Item -LiteralPath $t.Url -Destination $tmp -Force } else {
        Invoke-WebRequest -Uri $t.Url -OutFile $tmp -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent } }
        if ($t.Sha1 -and (Get-FileSha1 $tmp) -ne $t.Sha1) {
            throw "контрольная сумма не совпала"
        }
        Move-Item -LiteralPath $tmp -Destination $dest -Force
        Write-Ok $t.FileName
        $installed += $t.FileName; $added++
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
        Write-Err "$($t.Name): не удалось скачать ($($_.Exception.Message))"
        $failed++
        # Если старый файл с тем же именем есть, оставляем его и не забываем про него.
        if (Test-Path -LiteralPath $dest) { $installed += $t.FileName }
    }
}

# --- Удаление того, что убрали из списка ------------------------------------

$removed = 0
# Если какой-то мод не удалось найти в списке, не удаляем ничего: иначе сетевой сбой снесёт рабочие моды.
if ($depFailed -or ($failed -gt 0 -and $targets.Count -lt @($list.mods).Count)) {
    Write-Info "Были ошибки при разборе списка, старые моды не удаляю."
    $previous = @()
}
foreach ($old in $previous) {
    if ($installed -contains $old) { continue }
    $path = Join-Path $ModsDir $old
    if (Test-Path -LiteralPath $path) {
        if (-not $DryRun) { Remove-Item -LiteralPath $path -Force }
        Write-Del "$old$(if ($DryRun) { ' (будет удалён)' })"
        $removed++
    }
}

if (-not $DryRun) {
    [pscustomobject]@{ files = @($installed); updated = (Get-Date).ToString('s') } |
        ConvertTo-Json | Set-Content -LiteralPath $StateFile -Encoding UTF8
}

Write-Host ""
Write-Host ("Готово: скачано {0}, без изменений {1}, удалено {2}, ошибок {3}" -f $added, $kept, $removed, $failed) -ForegroundColor Cyan
if ($failed -gt 0) { exit 2 }
