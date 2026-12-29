$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $flutter) {
    throw "Flutter não foi encontrado no PATH. Configure o caminho do Flutter e reabra o VS Code."
}

$pubspec = Get-Content "pubspec.yaml" -Raw
if ($pubspec -notmatch '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$') {
    throw "A linha version do pubspec.yaml deve estar no formato 1.0.0+1"
}
$versionName = $Matches[1]
$versionFile = Join-Path $PSScriptRoot ".build-number"
if (Test-Path $versionFile) {
    $buildNumber = [int](Get-Content $versionFile -Raw).Trim()
} else {
    $buildNumber = [int]$Matches[2]
}
$buildNumber++
Set-Content -Path $versionFile -Value $buildNumber -NoNewline

Write-Host "Gerando WLP Music versão $versionName+$buildNumber" -ForegroundColor Green
flutter pub get
flutter pub run flutter_launcher_icons
flutter build apk --release --build-name="$versionName" --build-number="$buildNumber"

$apk = Join-Path $PSScriptRoot "build/app/outputs/flutter-apk/app-release.apk"
if (Test-Path $apk) {
    $dest = Join-Path $PSScriptRoot "WLP-Music-v$versionName-build$buildNumber.apk"
    Copy-Item $apk $dest -Force
    Write-Host "APK pronto: $dest" -ForegroundColor Green
} else {
    throw "Build terminou sem localizar o APK esperado."
}
