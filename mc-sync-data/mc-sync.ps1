<#
  mc-sync: синхронизирует дополнительные моды из репозитория skvoch/mc-sync.

  Положите run.bat и папку mc-sync-data в папку модпака (рядом с папкой mods)
  и запустите run.bat. Этот скрипт лежит в mc-sync-data, папкой игры считается папка уровнем выше.

  Скрипт показывает статус каждого дополнительного мода (актуален / скачать / обновить / удалить)
  и предлагает два варианта: обновить или выйти.
  Свои моды и моды модпака скрипт не трогает. Исключение: моды из раздела disable в mods.json,
  им он дописывает к имени .disabled (файл остаётся, игра его не загружает).

  Параметры (для продвинутых):
    -Yes      обновить без вопроса
    -ListUrl  взять список из другого места (URL или путь к mods.json)
#>
[CmdletBinding()]
param(
    [string]$ListUrl = 'https://raw.githubusercontent.com/skvoch/mc-sync/main/mods.json',
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # иначе Invoke-WebRequest в Windows PowerShell качает очень медленно
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$UserAgent = 'mc-sync/2.0'
$McDir     = Split-Path -Parent $PSScriptRoot          # папка модпака: там, где run.bat
$ModsDir   = Join-Path $McDir 'mods'
$StateFile = Join-Path $PSScriptRoot 'state.json'       # что скрипт ставил сам
$OldState  = Join-Path $ModsDir '.mc-sync.json'         # старое место (до 1.0.2)

# ---------------------------------------------------------------------------
#  Вывод
# ---------------------------------------------------------------------------

function Say([string]$text = '', [string]$color = 'Gray') { Write-Host $text -ForegroundColor $color }

function Wait-Exit([int]$code = 0) {
    if (-not $Yes) { Say; Read-Host 'Нажмите Enter, чтобы закрыть' | Out-Null }
    exit $code
}

function Fail([string]$text) {
    Say; Say "ОШИБКА: $text" 'Red'
    Wait-Exit 1
}

# Строка статуса: "  [метка]      Имя   подробности"
function Row([string]$tag, [string]$color, [string]$name, [string]$details = '') {
    Write-Host ('  {0,-13}' -f "[$tag]") -ForegroundColor $color -NoNewline
    Write-Host (' {0,-28}' -f $name) -NoNewline
    Write-Host " $details" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
#  Помощники
# ---------------------------------------------------------------------------

function Get-Sha1([string]$path) {
    (Get-FileHash -Algorithm SHA1 -LiteralPath $path).Hash.ToLowerInvariant()
}

# Ключ мода, чтобы узнать старую версию: имя файла до первой версии.
# betterdays-1.21.1-3.3.6.3-NEOFORGE.jar -> betterdays
function Get-ModKey([string]$fileName) {
    $base = [IO.Path]::GetFileNameWithoutExtension($fileName).ToLowerInvariant()
    $m = [regex]::Match($base, '^(.+?)[-_+]v?\d')
    if ($m.Success) { return $m.Groups[1].Value } else { return $base }
}

function Read-Text([string]$source) {
    if ($source -match '^https?://') {
        $sep = if ($source.Contains('?')) { '&' } else { '?' }
        $url = "$source$($sep)nocache=$([DateTime]::UtcNow.Ticks)"   # против кеша GitHub
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent }
        return [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
    }
    return Get-Content -LiteralPath $source -Raw -Encoding UTF8
}

function Save-File([string]$source, [string]$dest) {
    if ($source -match '^https?://') {
        Invoke-WebRequest -Uri $source -OutFile $dest -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent }
    } else {
        Copy-Item -LiteralPath $source -Destination $dest -Force
    }
}

# ---------------------------------------------------------------------------
#  1. Где мы
# ---------------------------------------------------------------------------

try { Clear-Host } catch {}
Say '=============================================' 'Cyan'
Say '   mc-sync: дополнительные моды' 'Cyan'
Say '=============================================' 'Cyan'
Say
Say "  Папка игры: $McDir" 'DarkGray'

$looksLikeMc = (Test-Path (Join-Path $McDir 'options.txt')) -or (Test-Path (Join-Path $McDir 'saves')) -or
               (Test-Path (Join-Path $McDir 'versions'))    -or (Test-Path $ModsDir)
if (-not $looksLikeMc) {
    Fail "run.bat и папка mc-sync-data лежат не в папке модпака (рядом нет папки mods).`n       Скопируйте их в папку модпака, туда, где лежит папка mods."
}

# ---------------------------------------------------------------------------
#  2. Список модов
# ---------------------------------------------------------------------------

try {
    $list = (Read-Text $ListUrl) | ConvertFrom-Json
} catch {
    Fail "не удалось скачать список модов. Проверьте интернет.`n       ($($_.Exception.Message))"
}
$RepoBase = if ($ListUrl -match '^https?://') { $ListUrl.Substring(0, $ListUrl.LastIndexOf('/')) }
            else { Split-Path -Parent (Resolve-Path $ListUrl) }
Say "  Сборка:     Minecraft $($list.minecraft), $($list.loader)" 'DarkGray'

$wanted = @()
foreach ($m in @($list.mods)) {
    if ($m.jar) {
        $file = $m.jar
        $src  = if ($RepoBase -match '^https?://') { "$RepoBase/mods/" + [Uri]::EscapeDataString($file) }
                else { Join-Path (Join-Path $RepoBase 'mods') $file }
    } elseif ($m.url) {
        $file = if ($m.file) { $m.file } else { [Uri]::UnescapeDataString([IO.Path]::GetFileName(([Uri]$m.url).AbsolutePath)) }
        $src  = $m.url
    } else { continue }
    $wanted += [pscustomobject]@{
        Name = if ($m.name) { $m.name } else { $file }
        Key  = Get-ModKey $file
        File = $file
        Src  = $src
        Sha1 = if ($m.sha1) { $m.sha1.ToLowerInvariant() } else { $null }
    }
}

# Что скрипт ставил в прошлый раз
$prev = @()
$stateSrc = if (Test-Path $StateFile) { $StateFile } elseif (Test-Path $OldState) { $OldState } else { $null }
if ($stateSrc) {
    try {
        $st = Get-Content -LiteralPath $stateSrc -Raw | ConvertFrom-Json
        if ($st.mods)      { $prev = @($st.mods) }
        elseif ($st.files) { $prev = @($st.files | ForEach-Object { [pscustomobject]@{ name = $_; file = $_ } }) }
    } catch { $prev = @() }
}

# ---------------------------------------------------------------------------
#  3. Сравнение с папкой mods
# ---------------------------------------------------------------------------

$plan = @()   # Action: ok | new | update | repair | remove | disable
foreach ($w in $wanted) {
    $dest = Join-Path $ModsDir $w.File
    if (Test-Path -LiteralPath $dest) {
        $action = if ($w.Sha1 -and (Get-Sha1 $dest) -ne $w.Sha1) { 'repair' } else { 'ok' }
        $plan += [pscustomobject]@{ Action = $action; Mod = $w; Old = $null }
        continue
    }
    # Старая версия этого же мода, которую ставил скрипт
    $old = $prev | Where-Object {
        $_.file -ne $w.File -and ((Get-ModKey $_.file) -eq $w.Key -or $_.name -eq $w.Name) -and
        (Test-Path -LiteralPath (Join-Path $ModsDir $_.file))
    } | Select-Object -First 1
    if ($old) { $plan += [pscustomobject]@{ Action = 'update'; Mod = $w; Old = $old.file } }
    else      { $plan += [pscustomobject]@{ Action = 'new';    Mod = $w; Old = $null } }
}

$keepFiles = @($wanted | ForEach-Object { $_.File }) + @($plan | Where-Object { $_.Old } | ForEach-Object { $_.Old })
foreach ($p in $prev) {
    if ($keepFiles -contains $p.file) { continue }
    if (Test-Path -LiteralPath (Join-Path $ModsDir $p.file)) {
        $plan += [pscustomobject]@{ Action = 'remove'; Mod = [pscustomobject]@{ Name = $p.name; File = $p.file }; Old = $null }
    }
}

# Моды, которые надо отключить, кто бы их ни поставил
$jars = @(Get-ChildItem -Path $ModsDir -Filter *.jar -File -ErrorAction SilentlyContinue)
foreach ($d in @($list.disable | Where-Object { $_.file })) {
    foreach ($j in $jars) {
        if ($j.Name -notlike $d.file -or @($wanted.File) -contains $j.Name) { continue }
        $plan = @($plan | Where-Object { $_.Mod.File -ne $j.Name })
        $plan += [pscustomobject]@{ Action = 'disable'; Mod = [pscustomobject]@{ Name = $d.name; File = $j.Name }; Old = $null }
    }
}

# ---------------------------------------------------------------------------
#  4. Статус
# ---------------------------------------------------------------------------

Say
Say 'Статус:' 'Cyan'
if ($plan.Count -eq 0) { Say '  В списке пока нет модов.' 'DarkGray' }
foreach ($p in $plan) {
    switch ($p.Action) {
        'ok'     { Row 'актуален'   'Green'   $p.Mod.Name }
        'new'    { Row 'не скачан'  'Yellow'  $p.Mod.Name $p.Mod.File }
        'update' { Row 'устарел'    'Yellow'  $p.Mod.Name "$($p.Old) -> $($p.Mod.File)" }
        'repair' { Row 'повреждён'  'Magenta' $p.Mod.Name 'будет скачан заново' }
        'remove' { Row 'лишний'     'Red'     $p.Mod.Name 'убран из списка, будет удалён' }
        'disable' { Row 'конфликт'  'Red'     $p.Mod.Name "$($p.Mod.File), будет отключён" }
    }
}

$todo = @($plan | Where-Object { $_.Action -ne 'ok' })
Say
if ($todo.Count -eq 0) {
    Say 'Все моды актуальны.' 'Green'
    Wait-Exit 0
}
Say "Нужно обновить: $($todo.Count)" 'Yellow'

if (-not $Yes) {
    Say
    Say '  [1] Обновить'
    Say '  [0] Выйти'
    Say
    do { $a = (Read-Host 'Выберите').Trim() } while ($a -notin '1', '0')
    if ($a -eq '0') { exit 0 }
}

# ---------------------------------------------------------------------------
#  5. Обновление
# ---------------------------------------------------------------------------

Say
if (-not (Test-Path $ModsDir)) { New-Item -ItemType Directory -Path $ModsDir | Out-Null }

$errors = 0
$i = 0
$installed = @($plan | Where-Object { $_.Action -eq 'ok' } | ForEach-Object { [pscustomobject]@{ name = $_.Mod.Name; file = $_.Mod.File } })

foreach ($p in $todo) {
    $i++
    $n = "[$i/$($todo.Count)]"
    if ($p.Action -eq 'remove') {
        Remove-Item -LiteralPath (Join-Path $ModsDir $p.Mod.File) -Force
        Say "  $n $($p.Mod.Name): удалён" 'Red'
        continue
    }
    if ($p.Action -eq 'disable') {
        $jar = Join-Path $ModsDir $p.Mod.File
        try {
            Move-Item -LiteralPath $jar -Destination "$jar.disabled" -Force
            Say "  $n $($p.Mod.Name): отключён" 'Yellow'
        } catch {
            Say "  $n $($p.Mod.Name): не удалось отключить (закройте игру)" 'Red'
            Say "        $($_.Exception.Message)" 'DarkGray'
            $errors++
        }
        continue
    }
    $w = $p.Mod
    $dest = Join-Path $ModsDir $w.File
    $tmp = "$dest.download"
    Write-Host "  $n $($w.Name): скачиваю... " -NoNewline
    try {
        Save-File $w.Src $tmp
        if ($w.Sha1 -and (Get-Sha1 $tmp) -ne $w.Sha1) { throw 'файл скачался с ошибкой (не совпала контрольная сумма)' }
        Move-Item -LiteralPath $tmp -Destination $dest -Force
        if ($p.Old) { Remove-Item -LiteralPath (Join-Path $ModsDir $p.Old) -Force -ErrorAction SilentlyContinue }
        Say 'готово' 'Green'
        $installed += [pscustomobject]@{ name = $w.Name; file = $w.File }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
        Say 'ошибка' 'Red'
        Say "        $($_.Exception.Message)" 'DarkGray'
        $errors++
        # старая версия остаётся на месте, продолжаем её помнить
        $keep = if ($p.Old) { $p.Old } elseif (Test-Path -LiteralPath $dest) { $w.File } else { $null }
        if ($keep) { $installed += [pscustomobject]@{ name = $w.Name; file = $keep } }
    }
}

[pscustomobject]@{ mods = @($installed); updated = (Get-Date).ToString('s') } |
    ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $StateFile -Encoding UTF8
if (Test-Path $OldState) { Remove-Item -LiteralPath $OldState -Force }

Say
if ($errors -eq 0) {
    Say 'Готово! Можно запускать игру.' 'Green'
    Wait-Exit 0
}
Say "Не удалось обновить: $errors. Закройте игру, проверьте интернет и запустите ещё раз." 'Red'
Wait-Exit 2
