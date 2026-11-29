<#
.SYNOPSIS
  Makes sure the release keystore named in android\key.properties exists.
  Called by build-apk.ps1 and build-aab.ps1.

.DESCRIPTION
  * No key.properties: creates a new keystore (scripts\create-keystore.ps1).
  * key.properties points at a missing file, but .secrets\upload-keystore.jks
    exists in this project (the folder was moved or copied from another
    laptop): fixes the path in key.properties.
  * Otherwise stops with what to do. Never creates a second key silently,
    because APKs signed with a different key cannot update installed ones.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$properties = Join-Path $repo 'android\key.properties'
$local = Join-Path $repo '.secrets\upload-keystore.jks'

if (-not (Test-Path $properties)) {
    & (Join-Path $PSScriptRoot 'create-keystore.ps1')
    return
}

$lines = Get-Content $properties
$line = $lines | Where-Object { $_ -match '^\s*storeFile\s*=' } | Select-Object -First 1
$storeFile = if ($line) { ($line -split '=', 2)[1].Trim() } else { '' }
if ($storeFile -and (Test-Path $storeFile)) { return }

if (Test-Path $local) {
    $fixed = $local.Replace('\', '/')
    $lines = $lines | ForEach-Object { if ($_ -match '^\s*storeFile\s*=') { "storeFile=$fixed" } else { $_ } }
    $lines | Set-Content -Path $properties -Encoding ascii
    Write-Host "Keystore path in android\key.properties updated to $fixed"
    return
}

throw @"
The release keystore is missing: android\key.properties points at
  $storeFile
but that file does not exist, and there is no $local either.

Either
  1. copy BOTH files from the laptop that created them into this project:
       .secrets\upload-keystore.jks   and   android\key.properties
     (keeps the same signing key, so installed APKs can be updated), or
  2. create a new key (installed BVM APKs must then be uninstalled first):
       powershell -ExecutionPolicy Bypass -File scripts\create-keystore.ps1 -Force
"@
