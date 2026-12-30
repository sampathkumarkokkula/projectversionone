<#
.SYNOPSIS
  Writes assets\licenses\rust_crates.txt: the licence texts of every Rust
  crate inside libbvm_olm.so (MIT / Apache-2.0 / BSD ask for their notices to
  ship with the app). Settings > About > Licenses shows them.

.DESCRIPTION
  Run after changing native\bvm_olm\Cargo.toml (build-olm.ps1 runs it).
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'env.ps1')
$repo = Split-Path -Parent $PSScriptRoot
Push-Location (Join-Path $repo 'native\bvm_olm')
try {
    $meta = cargo metadata --format-version 1 --filter-platform aarch64-linux-android | ConvertFrom-Json
} finally {
    Pop-Location
}
if ($LASTEXITCODE -ne 0) { throw 'cargo metadata failed' }
$used = @{}
foreach ($n in $meta.resolve.nodes) { $used[$n.id] = $true }
# Each distinct licence text once, with the crates that use it (the texts
# differ only in copyright lines, so most crates share a few texts).
$texts = [ordered]@{}
$crates = New-Object System.Collections.Generic.List[string]
foreach ($p in ($meta.packages | Where-Object { $used.ContainsKey($_.id) -and $_.name -ne 'bvm_olm' } | Sort-Object name, version)) {
    $crates.Add("$($p.name) $($p.version) ($($p.license))")
    $dir = Split-Path $p.manifest_path
    $files = Get-ChildItem $dir -File | Where-Object { $_.Name -match '^(LICEN[CS]E|COPYING|NOTICE)' } | Sort-Object Name
    if (-not $files) { $files = @() }
    foreach ($f in $files) {
        $body = (Get-Content -Raw $f.FullName).Trim()
        if (-not $texts.Contains($body)) { $texts[$body] = New-Object System.Collections.Generic.List[string] }
        $texts[$body].Add("$($p.name) $($p.version)")
    }
}
$out = New-Object System.Text.StringBuilder
[void]$out.AppendLine('Rust crates in libbvm_olm.so (BVM''s own bindings to vodozemac):')
foreach ($c in $crates) { [void]$out.AppendLine("  $c") }
[void]$out.AppendLine('')
foreach ($body in $texts.Keys) {
    [void]$out.AppendLine("=== Used by: $($texts[$body] -join ', ')")
    [void]$out.AppendLine($body)
    [void]$out.AppendLine('')
}
$dest = Join-Path $repo 'assets\licenses'
New-Item -ItemType Directory -Force -Path $dest | Out-Null
$file = Join-Path $dest 'rust_crates.txt'
[System.IO.File]::WriteAllText($file, $out.ToString(), (New-Object System.Text.UTF8Encoding($false)))
Write-Host ("Wrote {0} ({1:N0} KB)" -f $file, ((Get-Item $file).Length / 1KB))
