# Пересобирает mods.json по jar-файлам в папке mods/ репы (имя файла + SHA1).
# Запускать после добавления или удаления jar: pwsh -File update-list.ps1
$ErrorActionPreference = 'Stop'
$listPath = Join-Path $PSScriptRoot 'mods.json'
$list = Get-Content -LiteralPath $listPath -Raw -Encoding UTF8 | ConvertFrom-Json
$jars = Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'mods') -Filter *.jar | Sort-Object Name
$old = @{}
foreach ($m in @($list.mods)) { if ($m.jar -and $m.name) { $old[$m.jar] = $m.name } }
$mods = foreach ($j in $jars) {
    $e = [ordered]@{}
    if ($old.ContainsKey($j.Name)) { $e.name = $old[$j.Name] }
    $e.jar  = $j.Name
    $e.sha1 = (Get-FileHash -Algorithm SHA1 -LiteralPath $j.FullName).Hash.ToLowerInvariant()
    [pscustomobject]$e
}
# Моды по прямой ссылке (url) лежат не в mods/, переносим их как есть
$mods = @($mods) + @($list.mods | Where-Object { $_.url })
$out = [ordered]@{ minecraft = $list.minecraft; loader = $list.loader; mods = @($mods) }
if ($list.disable) { $out.disable = @($list.disable) }
if ($list.shaders) { $out.shaders = @($list.shaders) }
if ($list.configs) { $out.configs = @($list.configs) }
($out | ConvertTo-Json -Depth 5) + "`n" | Set-Content -LiteralPath $listPath -Encoding UTF8 -NoNewline
Write-Host "mods.json: $(@($mods).Count) модов"
