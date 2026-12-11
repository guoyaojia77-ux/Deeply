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
flutter build apk --release --target-platform android-arm64 --obfuscate --split-debug-info=build/debug-info
$buildExit = $LASTEXITCODE

Write-Host "[4/4] Stopping Gradle daemon..."
if (Test-Path "android\gradlew.bat") {
    Push-Location "android"
    & .\gradlew.bat --stop | Out-Null
    Pop-Location
}

if ($buildExit -ne 0) { exit $buildExit }
Write-Host "Build completed: $repo\build\app\outputs\flutter-apk\app-release.apk"
