<#
.SYNOPSIS
  Builds native/bvm_olm, BVM's own bindings to vodozemac.

.DESCRIPTION
  Default: the Android libraries for arm64-v8a, armeabi-v7a and x86_64 into
  android\app\src\main\jniLibs\<abi>\libbvm_olm.so (git-ignored; Gradle packs
  them into the APK). Called by build-apk.ps1 and build-aab.ps1.

  -HostOnly: a build for this PC (bvm_olm.dll) for the Dart tests; prints its path.

  Uses the Rust toolchain and the Android NDK in .toolchain (no admin rights).
#>
[CmdletBinding()]
param([switch] $HostOnly)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'env.ps1')
$repo = Split-Path -Parent $PSScriptRoot
$crate = Join-Path $repo 'native\bvm_olm'

Push-Location $crate
try {
    if ($HostOnly) {
        cargo build --release
        if ($LASTEXITCODE -ne 0) { throw 'host build of bvm_olm failed' }
        Join-Path $crate 'target\release\bvm_olm.dll'
        return
    }

    $ndk = Get-ChildItem (Join-Path $env:ANDROID_HOME 'ndk') -Directory | Sort-Object Name | Select-Object -Last 1
    if (-not $ndk) { throw 'Android NDK not found (run scripts\setup-toolchain.ps1).' }
    $bin = Join-Path $ndk.FullName 'toolchains\llvm\prebuilt\windows-x86_64\bin'
    # minSdk 26, the same as the app.
    $targets = @(
        @{ triple = 'aarch64-linux-android'; abi = 'arm64-v8a'; clang = 'aarch64-linux-android26-clang.cmd' },
        @{ triple = 'armv7-linux-androideabi'; abi = 'armeabi-v7a'; clang = 'armv7a-linux-androideabi26-clang.cmd' },
        @{ triple = 'x86_64-linux-android'; abi = 'x86_64'; clang = 'x86_64-linux-android26-clang.cmd' }
    )
    $env:AR = Join-Path $bin 'llvm-ar.exe'
    foreach ($t in $targets) {
        $var = 'CARGO_TARGET_' + $t.triple.ToUpperInvariant().Replace('-', '_') + '_LINKER'
        Set-Item -Path "Env:$var" -Value (Join-Path $bin $t.clang)
        Write-Host "==> bvm_olm for $($t.abi)"
        cargo build --release --target $t.triple
        if ($LASTEXITCODE -ne 0) { throw "bvm_olm build for $($t.triple) failed" }
        $dest = Join-Path $repo "android\app\src\main\jniLibs\$($t.abi)"
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Copy-Item (Join-Path $crate "target\$($t.triple)\release\libbvm_olm.so") (Join-Path $dest 'libbvm_olm.so') -Force
    }
    & (Join-Path $PSScriptRoot 'rust-licenses.ps1')
} finally {
    Pop-Location
}
