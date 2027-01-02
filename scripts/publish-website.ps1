<#
.SYNOPSIS
  Builds the BVM website from website\ and publishes it, optionally with a new
  APK, to a separate PUBLIC GitHub repository served by GitHub Pages.

.DESCRIPTION
  The app's code stays in this (private) repository. The public repository
  only ever receives the generated website files (HTML, CSS, images) and,
  as GitHub Release assets, the APK and its SHA-256.

  Steps:
    1. With -ReleaseApk: creates a GitHub Release in the public repo and
       uploads dist\bvm-<version>-release.apk as "bvm.apk" plus
       "bvm.apk.sha256". The site's download button always points at
       .../releases/latest/download/bvm.apk.
    2. Builds the site into build\website: index.html (version, size and
       SHA-256 of the latest release, donation button from DONATION_URL in
       .env), privacy.html (from PRIVACY_POLICY.md), style.css, icons.
    3. Unless -BuildOnly: pushes build\website to the public repo's main
       branch (uses your normal git login).

  The public repo is read from -Repo or WEBSITE_REPO in .env, e.g.
  WEBSITE_REPO=yourname/bvm-app

  -ReleaseApk needs a GitHub fine-grained token for that repo with
  "Contents: Read and write". Pass it in $env:GITHUB_TOKEN or type it when
  asked; it is never written to disk.

.EXAMPLE
  # Preview locally (open build\website\index.html in a browser):
  powershell -ExecutionPolicy Bypass -File scripts\publish-website.ps1 -BuildOnly

.EXAMPLE
  # Publish a new APK and the updated site:
  powershell -ExecutionPolicy Bypass -File scripts\publish-website.ps1 -ReleaseApk
#>
[CmdletBinding()]
param(
    [string] $Repo,
    [switch] $ReleaseApk,
    [switch] $BuildOnly,
    [string] $Contact = 'bvm.apps.official@gmail.com'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = Split-Path -Parent $PSScriptRoot
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Read-Utf8([string] $path) { [System.IO.File]::ReadAllText($path, $utf8) }
function Write-Utf8([string] $path, [string] $text) { [System.IO.File]::WriteAllText($path, $text, $utf8) }
function Html([string] $s) { [System.Net.WebUtility]::HtmlEncode($s) }

# ---- Settings ------------------------------------------------------------------
$envValues = @{}
$envFile = Join-Path $root '.env'
if (Test-Path $envFile) {
    foreach ($line in Get-Content $envFile) {
        if ($line -match '^\s*([A-Z0-9_]+)\s*=(.*)$') { $envValues[$Matches[1]] = $Matches[2].Trim() }
    }
}
if (-not $Repo) { $Repo = $envValues['WEBSITE_REPO'] }
if ($Repo -and $Repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw "-Repo must look like owner/name (got '$Repo')." }
if (-not $Repo -and (-not $BuildOnly -or $ReleaseApk)) {
    throw 'Set WEBSITE_REPO=owner/name in .env (the PUBLIC website repository) or pass -Repo.'
}
$version = (Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value
$versionName = ($version -split '\+')[0]
$donation = $envValues['DONATION_URL']
if ($donation -and $donation -notmatch '^https://[^\s"<>]+$') { Write-Warning 'DONATION_URL is not an https link; ignored.'; $donation = $null }

function Get-Token {
    if ($env:GITHUB_TOKEN) { return $env:GITHUB_TOKEN }
    $secure = Read-Host "GitHub token for $Repo (fine-grained, Contents: Read and write)" -AsSecureString
    $plain = [System.Net.NetworkCredential]::new('', $secure).Password
    if (-not $plain) { throw 'No token given.' }
    return $plain
}

# ---- 1. Release (optional) -------------------------------------------------------
$release = $null   # @{ Version; SizeMB; Sha256 }
if ($ReleaseApk) {
    $apk = Join-Path $root ("dist\bvm-{0}-release.apk" -f $version.Replace('+', '-'))
    if (-not (Test-Path $apk)) { throw "APK not found: $apk. Build it first (scripts\build-apk.ps1)." }
    $sha = (Get-FileHash -Algorithm SHA256 $apk).Hash.ToLowerInvariant()
    $token = Get-Token
    $headers = @{ Authorization = "Bearer $token"; Accept = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmm'
    $tag = "v$($version.Replace('+', '-'))-$stamp"
    $body = @{
        tag_name    = $tag
        name        = "BVM $versionName ($stamp)"
        body        = "Download **bvm.apk** below (Android 8.0+).`n`nSHA-256: ``$sha``"
        make_latest = 'true'
    } | ConvertTo-Json
    Write-Host "==> Creating release $tag in $Repo"
    $created = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Repo/releases" -Headers $headers -Body $body -ContentType 'application/json'
    $upload = $created.upload_url -replace '\{.*\}$', ''
    $shaFile = Join-Path $env:TEMP ('bvm-' + [guid]::NewGuid().ToString('N') + '.sha256')
    try {
        Write-Utf8 $shaFile "$sha  bvm.apk`n"
        Write-Host '==> Uploading bvm.apk (this can take a minute)'
        Invoke-RestMethod -Method Post -Uri "$upload`?name=bvm.apk" -Headers $headers -InFile $apk -ContentType 'application/vnd.android.package-archive' | Out-Null
        Invoke-RestMethod -Method Post -Uri "$upload`?name=bvm.apk.sha256" -Headers $headers -InFile $shaFile -ContentType 'text/plain' | Out-Null
    } finally {
        Remove-Item -Force $shaFile -ErrorAction SilentlyContinue
    }
    $release = @{ Version = $versionName; SizeMB = (Get-Item $apk).Length / 1MB; Sha256 = $sha }
    Write-Host "    Release: https://github.com/$Repo/releases/tag/$tag"
} elseif ($Repo) {
    # Show the latest published release on the page (public API, no token).
    try {
        $latest = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ Accept = 'application/vnd.github+json' }
        $asset = $latest.assets | Where-Object { $_.name -eq 'bvm.apk' } | Select-Object -First 1
        $shaAsset = $latest.assets | Where-Object { $_.name -eq 'bvm.apk.sha256' } | Select-Object -First 1
        if ($asset) {
            $shaText = if ($shaAsset) { (Invoke-WebRequest -UseBasicParsing -Uri $shaAsset.browser_download_url).Content } else { '' }
            if ($shaText -is [byte[]]) { $shaText = $utf8.GetString($shaText) }
            $release = @{
                Version = (($latest.name -replace '^BVM\s+', '') -replace '\s+\(.*$', '')
                SizeMB  = $asset.size / 1MB
                Sha256  = (($shaText -split '\s+')[0]).Trim()
            }
        }
    } catch {
        Write-Host '    No release published yet: the page shows "Coming soon".'
    }
}

# ---- 2. Build the site -----------------------------------------------------------
function Convert-Inline([string] $text) {
    $s = Html $text
    $s = [regex]::Replace($s, '\*\*(.+?)\*\*', '<strong>$1</strong>')
    $s = [regex]::Replace($s, '`([^`]+)`', '<code>$1</code>')
    $s = [regex]::Replace($s, '\[([^\]]+)\]\(((?:https?://|mailto:)[^)\s]+)\)', '<a href="$2">$1</a>')
    $s = [regex]::Replace($s, '(?<![\w.:/>"=?&-])([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})', '<a href="mailto:$1">$1</a>')
    return $s
}
function Get-Cells([string] $line) {
    $t = $line.Trim()
    if ($t.StartsWith('|')) { $t = $t.Substring(1) }
    if ($t.EndsWith('|')) { $t = $t.Substring(0, $t.Length - 1) }
    return @($t.Split('|') | ForEach-Object { $_.Trim() })
}
function Convert-Markdown([string] $markdown) {
    $lines = $markdown.Replace("`r`n", "`n").Split("`n")
    $out = New-Object System.Collections.Generic.List[string]
    $para = New-Object System.Collections.Generic.List[string]
    $items = New-Object System.Collections.Generic.List[string]
    $flush = {
        if ($para.Count -gt 0) { $out.Add('<p>' + (Convert-Inline ($para -join ' ')) + '</p>'); $para.Clear() }
        if ($items.Count -gt 0) {
            $out.Add('<ul>'); foreach ($it in $items) { $out.Add('<li>' + (Convert-Inline $it) + '</li>') }; $out.Add('</ul>'); $items.Clear()
        }
    }
    $i = 0
    while ($i -lt $lines.Length) {
        $line = $lines[$i]; $t = $line.Trim()
        if ($t -eq '') { & $flush; $i++; continue }
        if ($t -match '^(#{1,6})\s+(.*)$') {
            & $flush; $n = $Matches[1].Length
            $out.Add("<h$n>" + (Convert-Inline $Matches[2]) + "</h$n>"); $i++; continue
        }
        if ($t.StartsWith('|') -and ($i + 1) -lt $lines.Length -and $lines[$i + 1] -match '^\s*\|?\s*:?-{3,}') {
            & $flush
            $header = Get-Cells $t
            $out.Add('<table><thead><tr>' + (($header | ForEach-Object { '<th>' + (Convert-Inline $_) + '</th>' }) -join '') + '</tr></thead><tbody>')
            $i += 2
            while ($i -lt $lines.Length -and $lines[$i].Trim().StartsWith('|')) {
                $cells = Get-Cells $lines[$i]; $row = '<tr>'
                for ($c = 0; $c -lt $cells.Count; $c++) {
                    $label = if ($c -lt $header.Count) { Html $header[$c] } else { '' }
                    $row += "<td data-label=`"$label`">" + (Convert-Inline $cells[$c]) + '</td>'
                }
                $out.Add($row + '</tr>'); $i++
            }
            $out.Add('</tbody></table>'); continue
        }
        if ($t -match '^[-*]\s+(.*)$') {
            if ($para.Count -gt 0) { & $flush }
            $items.Add($Matches[1]); $i++; continue
        }
        if ($items.Count -gt 0 -and $line -match '^\s+\S') { $items[$items.Count - 1] += ' ' + $t; $i++; continue }
        if ($items.Count -gt 0) { & $flush }
        $para.Add($t); $i++
    }
    & $flush
    return ($out -join "`n")
}

$src = Join-Path $root 'website'
$outDir = Join-Path $root 'build\website'
if (Test-Path $outDir) { Remove-Item -Recurse -Force $outDir }
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
Copy-Item (Join-Path $src 'style.css') $outDir
Copy-Item (Join-Path $root 'docs\store\icon-512.png') (Join-Path $outDir 'icon-512.png')
Copy-Item (Join-Path $root 'docs\store\feature-graphic-1024x500.png') (Join-Path $outDir 'feature-graphic.png')
Write-Utf8 (Join-Path $outDir '.nojekyll') ''

$year = (Get-Date).Year.ToString()
$contactHtml = Html $Contact
if ($release) {
    $download = "<a class=`"btn`" href=`"https://github.com/$Repo/releases/latest/download/bvm.apk`">&#11015; Download for Android</a>"
    $meta = ('Version {0} &middot; Android 8.0 or newer' -f (Html $release.Version))
    $checksum = if ($release.Sha256) {
        "<p class=`"sub tight`">Optional: to check that the file is genuine, compare its SHA-256 with this value (on a PC: <code>certutil -hashfile bvm.apk SHA256</code>).</p>`n<div class=`"hash`">$(Html $release.Sha256)</div>"
    } else { '' }
} else {
    $download = '<span class="btn disabled">Coming soon</span>'
    $meta = 'The first version is on its way.'
    $checksum = ''
}
$supportButton = if ($donation) {
    "<a class=`"btn`" href=`"$(Html $donation)`" rel=`"noopener`">&#9749; Buy me a coffee</a>"
} else {
    '<p class="soon"><strong>Donations open soon.</strong> Telling a friend about BVM helps too.</p>'
}
$support = @"
<section id="support">
      <div class="wrap">
        <div class="support">
          <h2>Help keep BVM running</h2>
          <p>BVM is built by a single developer, created to bring real end-to-end encryption to everyday conversations. There are no ads and no trackers, and your data is never sold, so the servers that carry your messages are paid for by the people who use it. If BVM keeps your conversations private, buying the developer a coffee helps keep it running.</p>
          $supportButton
        </div>
      </div>
    </section>
"@

$index = Read-Utf8 (Join-Path $src 'index.html')
$index = $index.Replace('{{DOWNLOAD_BUTTON}}', $download).Replace('{{DOWNLOAD_META}}', $meta).Replace('{{CHECKSUM_BLOCK}}', $checksum)
$index = $index.Replace('{{SUPPORT_BLOCK}}', $support).Replace('{{YEAR}}', $year).Replace('{{CONTACT}}', $contactHtml)
Write-Utf8 (Join-Path $outDir 'index.html') $index

# privacy.html and terms.html share one page template (website\privacy.html).
$docTemplate = Read-Utf8 (Join-Path $src 'privacy.html')
foreach ($doc in @(
        @{ Source = 'PRIVACY_POLICY.md'; Target = 'privacy.html'; Title = 'Privacy policy' },
        @{ Source = 'TERMS.md'; Target = 'terms.html'; Title = 'Terms of use' })) {
    $docHtml = Convert-Markdown (Read-Utf8 (Join-Path $root $doc.Source))
    $page = $docTemplate.Replace('{{POLICY_HTML}}', $docHtml).Replace('{{TITLE}}', $doc.Title).Replace('{{YEAR}}', $year).Replace('{{CONTACT}}', $contactHtml)
    Write-Utf8 (Join-Path $outDir $doc.Target) $page
}
Write-Host "==> Site built: $outDir\index.html"

if ($BuildOnly) { return }

# ---- 3. Publish --------------------------------------------------------------------
$tmp = Join-Path $env:TEMP ('bvm-site-' + [guid]::NewGuid().ToString('N'))
$previous = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    Write-Host "==> Publishing to https://github.com/$Repo"
    git clone --quiet "https://github.com/$Repo.git" $tmp 2>&1 | ForEach-Object { "    $_" }
    if ($LASTEXITCODE -ne 0) { throw "git clone of $Repo failed (does the repository exist, and are you signed in to GitHub in git?)" }
    Get-ChildItem -Force $tmp | Where-Object { $_.Name -ne '.git' } | Remove-Item -Recurse -Force
    Copy-Item -Recurse -Force (Join-Path $outDir '*') $tmp
    Copy-Item -Force (Join-Path $outDir '.nojekyll') $tmp
    git -C $tmp checkout -q -B main 2>&1 | Out-Null
    git -C $tmp add -A
    git -C $tmp diff --cached --quiet
    if ($LASTEXITCODE -eq 0) {
        Write-Host '    No changes to publish.'
    } else {
        git -C $tmp commit -q -m "Update website ($versionName)" 2>&1 | ForEach-Object { "    $_" }
        git -C $tmp push -q origin main 2>&1 | ForEach-Object { "    $_" }
        if ($LASTEXITCODE -ne 0) { throw 'git push to the website repository failed.' }
        $owner, $name = $Repo.Split('/')
        Write-Host "    Done. Live in about a minute at https://$($owner.ToLowerInvariant()).github.io/$name/"
    }
} finally {
    $ErrorActionPreference = $previous
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
