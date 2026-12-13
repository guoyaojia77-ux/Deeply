$ErrorActionPreference = 'Stop'

. "E:\PocketTavernDev\env.ps1"
$env:FLUTTER_SUPPRESS_ANALYTICS = "true"
$env:PT_RELEASE_SIGN = "1"

$repo = "E:\PocketTavernDev\pocket_tavern"
Set-Location $repo

Write-Host "[1/4] Packing encrypted vault..."
dart run tools/shield_pack.dart
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[2/4] Running flutter analyze..."
flutter analyze
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[3/4] Building obfuscated release APK..."
if (Test-Path "android\gradlew.bat") {
    Push-Location "android"
    & .\gradlew.bat --stop | Out-Null
    Pop-Location
}
# versionName comes from kAppVersion in lib/core/config.dart (may be 4 parts, e.g. 2.3.3.1); pubspec only allows 3
$appVersion = (Select-String -Path "lib\core\config.dart" -Pattern "const kAppVersion = '([0-9.]+)'").Matches[0].Groups[1].Value
if (-not $appVersion) { Write-Error "kAppVersion not found in lib/core/config.dart"; exit 1 }
Write-Host "versionName = $appVersion"
flutter build apk --release --target-platform android-arm64 --obfuscate --split-debug-info=build/debug-info --build-name=$appVersion
$buildExit = $LASTEXITCODE

Write-Host "[4/4] Stopping Gradle daemon..."
if (Test-Path "android\gradlew.bat") {
    Push-Location "android"
    & .\gradlew.bat --stop | Out-Null
    Pop-Location
}

if ($buildExit -ne 0) { exit $buildExit }
Write-Host "Build completed: $repo\build\app\outputs\flutter-apk\app-release.apk"
