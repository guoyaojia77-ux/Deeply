# Run plugin tests. QuickJS dll must be on PATH for flutter test. (ASCII only: PowerShell 5.1 reads BOM-less files as ANSI)
$env:FLUTTER_ROOT = "E:\PocketTavernDev\flutter"
$env:PUB_CACHE = "E:\PocketTavernDev\cache\pub"
$env:FLUTTER_SUPPRESS_ANALYTICS = "true"
$qjs = Get-ChildItem "$env:PUB_CACHE\hosted\pub.dev" -Directory -Filter "flutter_js-*" | Sort-Object Name | Select-Object -Last 1
$env:Path = "$env:FLUTTER_ROOT\bin;$($qjs.FullName)\windows\shared;$env:Path"
Set-Location "E:\PocketTavernDev\pocket_tavern"
if ($args.Count -gt 0) { flutter test @args } else { flutter test }
