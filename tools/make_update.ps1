# 出包后生成「应用内更新」要上传的两样东西：Deeply-<版本>.apk 和 update.json。
# 用法：powershell -File tools\make_update.ps1 -Notes "更新要点.txt" [-MinVersionCode 35] [-ApkBaseUrl "https://github.com/guoyaojia77-ux/Deeply/releases/download/v2.3.3.1"]
# 产物在 E:\PocketTavernDev\release\update\：给了 ApkBaseUrl 时 update.json 里写完整下载地址（GitHub Release 用），
# 没给时写文件名（整个文件夹原样上传到服务器 /deeply/ 目录用）。版本名读 lib/core/config.dart 的 kAppVersion（可以是四段）。
param(
    [Parameter(Mandatory = $true)][string]$Notes,
    [int]$MinVersionCode = 0,
    [string]$ApkBaseUrl = "",
    [string]$Apk = "E:\PocketTavernDev\pocket_tavern\build\app\outputs\flutter-apk\app-release.apk"
)
$ErrorActionPreference = 'Stop'

$repo = "E:\PocketTavernDev\pocket_tavern"
$line = (Get-Content "$repo\pubspec.yaml" -Encoding UTF8 | Where-Object { $_ -match '^version:\s*' } | Select-Object -First 1)
if ($line -notmatch '^version:\s*([0-9.]+)\+([0-9]+)') { throw "pubspec 里没读到 version" }
$code = [int]$Matches[2]
# 版本名以 kAppVersion 为准：修报错版是四段（2.3.3.1），pubspec 只能写三段
$name = (Select-String -Path "$repo\lib\core\config.dart" -Pattern "const kAppVersion = '([0-9.]+)'" -Encoding UTF8).Matches[0].Groups[1].Value
if (-not $name) { throw "config.dart 里没读到 kAppVersion" }

if (-not (Test-Path $Apk)) { throw "找不到安装包：$Apk" }
if (-not (Test-Path $Notes)) { throw "找不到简报：$Notes" }

$out = "E:\PocketTavernDev\release\update"
if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Force $out | Out-Null

$apkName = if ($ApkBaseUrl) { "Deeply-$name.apk" } else { "Deeply-$name-$code.apk" }
Copy-Item $Apk "$out\$apkName"
$sha = (Get-FileHash "$out\$apkName" -Algorithm SHA256).Hash.ToLower()
$size = (Get-Item "$out\$apkName").Length

$manifest = [ordered]@{
    versionCode    = $code
    versionName    = $name
    notes          = (Get-Content $Notes -Raw -Encoding UTF8).Trim()
    apk            = if ($ApkBaseUrl) { "$($ApkBaseUrl.TrimEnd('/'))/$apkName" } else { $apkName }
    sha256         = $sha
    size           = $size
    minVersionCode = $MinVersionCode
}
$json = $manifest | ConvertTo-Json -Depth 3
[System.IO.File]::WriteAllText("$out\update.json", $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "版本 $name ($code)  $([math]::Round($size / 1MB, 1)) MB  sha256 $sha"
Write-Host "上传这个文件夹里的两个文件到服务器 /deeply/：$out"
