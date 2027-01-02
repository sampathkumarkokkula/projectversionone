<#
.SYNOPSIS
  Builds the Google Play bundle (milestone M2): dist\bvm-<version>-release.aab
#>
[CmdletBinding()]
param([switch] $SkipTests)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'env.ps1')
$repo = Split-Path -Parent $PSScriptRoot
Push-Location $repo
try {
    & (Join-Path $PSScriptRoot 'check-keystore.ps1')
    # BVM's own vodozemac bindings for every phone processor type.
    & (Join-Path $PSScriptRoot 'build-olm.ps1')
    $envFile = Join-Path $repo '.env'
    if (-not (Test-Path $envFile)) { throw '.env is required for a Play build (see .env.example).' }

    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed' }
    dart run build_runner build
    if ($LASTEXITCODE -ne 0) { throw 'build_runner failed' }
    if (-not $SkipTests) {
        flutter test --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'tests failed' }
    }

    $pubspecVersion = (Select-String -Path 'pubspec.yaml' -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value
    # DISTRIBUTION=play: no donation card (Google Play payments policy).
    flutter build appbundle --release --no-pub --obfuscate --split-debug-info=build\symbols "--dart-define=APP_VERSION=$pubspecVersion" '--dart-define=DISTRIBUTION=play' "--dart-define-from-file=$envFile"
    if ($LASTEXITCODE -ne 0) { throw 'flutter build appbundle failed' }

    $version = $pubspecVersion.Replace('+', '-')
    New-Item -ItemType Directory -Force -Path 'dist' | Out-Null
    $target = Join-Path 'dist' "bvm-$version-release.aab"
    Copy-Item 'build\app\outputs\bundle\release\app-release.aab' $target -Force
    Write-Host "Bundle: $target"
    Write-Host 'Upload it in Play Console > Testing > Closed testing. Keep build\symbols for crash de-obfuscation.'
} finally {
    Pop-Location
}
