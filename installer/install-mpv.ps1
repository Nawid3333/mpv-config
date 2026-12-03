<#
.SYNOPSIS
    Installs the mpv build mpv-build.json pins into this folder.

.DESCRIPTION
    mpv's own files (mpv.exe, mpv.com, d3dcompiler_43.dll, the manual, the
    register/install batch files, mpv\fonts.conf) are not kept in git since
    2026-10-03. mpv-build.json names the shinchiro build this setup uses, and CI
    moves it to each new build that passes the regression tests
    (.github/workflows/mpv-auto-update.yml). This script brings the folder to
    that build:

      1. every file the json lists (upstream_files, and ffmpeg_archive's files)
         is checked against its SHA-256 - all there and equal: nothing to do;
      2. otherwise each archive one of whose files differs is downloaded (the
         json's url, ~35 MB for mpv, ~29 MB for ffmpeg, to TEMP) and checked
         against the json's sha256, extracted to a temporary folder, each file
         checked against the json once more and copied in.

    ffmpeg_archive is shinchiro's ffmpeg.exe from the same release, built from
    the same FFmpeg revision as mpv's libraries; Scripts use it next to mpv.exe
    (saving a track, reading a subtitle track's lines). A pin without it (an
    older commit's) installs mpv alone.

    Only the files the json lists are installed. shinchiro's own updater
    (updater.bat, installer\updater.ps1) is not among them: this repo's
    updater.bat runs installer\update.ps1, which runs this.

    Exit codes: 0 installed (or already was), 1 error, 2 the download failed
    (CI falls back to the latest build then), 3 -Check found it not installed.
    Works in Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Root
    The folder to install into. Default: this repo (the mpv folder).

.PARAMETER BuildJson
    The pin. Default: <Root>\mpv-build.json, else the one next to this script.

.PARAMETER Archive
    Use this .7z instead of downloading the json's url (the tests do).

.PARAMETER FfmpegArchive
    Use this .7z instead of downloading ffmpeg_archive's url (the tests do).

.PARAMETER Check
    Only report whether the pinned build is installed; change nothing.
#>
[CmdletBinding()]
param(
    [string]$Root = (Split-Path $PSScriptRoot -Parent),
    [string]$BuildJson,
    [string]$Archive,
    [string]$FfmpegArchive,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# A download that stalls halfway: Windows PowerShell 5.1 gives up after 300 s without data by
# itself, PowerShell 7 waits for ever (-TimeoutSec does not cover the body). Its
# -OperationTimeoutSeconds (7.4 and later) ends a read that gets nothing for 120 s; a slow
# download that keeps coming is not cut.
$StallLimit = if ((Get-Command Invoke-WebRequest).Parameters.ContainsKey('OperationTimeoutSeconds')) { @{ OperationTimeoutSeconds = 120 } } else { @{} }
# Windows PowerShell 5.1 may not offer TLS 1.2 by default; GitHub needs it
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$script:failCode = 1

# A native program's output, stderr included. Windows PowerShell 5.1 turns every stderr
# line into a terminating error under 'Stop' once 2>&1 redirects it (one warning from
# mpv, 7-Zip or FastStream's install.ps1 would end the install); the exit code decides.
function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $out = @(& $Exe @Arguments 2>&1 | ForEach-Object { "$_" })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function Get-Sha256([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-7zExe {
    $cmd = Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $dir = Get-ItemPropertyValue -ErrorAction SilentlyContinue 'HKLM:\SOFTWARE\7-Zip' 'Path'
    if ($dir -and (Test-Path (Join-Path $dir '7z.exe'))) { return (Join-Path $dir '7z.exe') }
    # the repo's own copy (Git LFS: a small pointer file until git lfs pull)
    $repo7z = Join-Path (Split-Path $PSScriptRoot -Parent) '7z\7zr.exe'
    if ((Test-Path -LiteralPath $repo7z) -and (Get-Item -LiteralPath $repo7z).Length -gt 100KB) { return $repo7z }
    throw 'no 7-Zip found: install 7-Zip, or run git lfs pull for 7z\7zr.exe'
}

# The json may only ever name files of the build itself, never a path outside the folder.
# Refused here: a path out of it, and this repo's config, tests and workflow folders. That
# no pinned name is any other file of the repository (installer\, the .bat files) is the
# static tier's check on every pin before it can be merged: not in git, and in .gitignore.
function Test-SafePath([string]$Rel) {
    if ($Rel -match '(^|[\\/])\.\.([\\/]|$)' -or $Rel -match '^[\\/]' -or $Rel -match ':') { return $false }
    return $Rel -notmatch '^(portable_config|\.github|\.githooks|tests|lua-api|\.git)([\\/]|$)'
}

# Replaces a file through a new name: a file left from the original install can
# carry Program Files' read-only ACL for users while its folder still lets them
# delete and create.
function Copy-BuildFile([string]$Source, [string]$Target) {
    $dir = Split-Path -Parent $Target
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Force -Path $dir }
    $tmp = "$Target.new"
    Copy-Item -LiteralPath $Source -Destination $tmp -Force
    try {
        if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Force }
        Move-Item -LiteralPath $tmp -Destination $Target
    }
    catch {
        # a target in use (a running mpv.exe) cannot be deleted: leave no <name>.new behind
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw
    }
}

# mpv.exe cannot be replaced while this folder's mpv runs, nor ffmpeg.exe while a
# track is being saved with it
function Assert-MpvNotRunning([string]$Root) {
    $running = @(Get-Process mpv, ffmpeg -ErrorAction SilentlyContinue | Where-Object {
            # this folder, not one whose name starts the same (D:\mpv-old for D:\mpv)
            $_.Path -and $_.Path.StartsWith($Root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
        })
    if ($running.Count) {
        $names = ($running | ForEach-Object { "$($_.Name) (pid $($_.Id))" }) -join ', '
        throw "$names is running from $Root - close it (or let its save finish) and run this again"
    }
}

# One archive of the pin: its files, and where it comes from
function New-Part([string]$Name, [object]$Pin, [System.Collections.IDictionary]$Files, [string]$LocalArchive) {
    return [pscustomobject]@{
        Name = $Name; Asset = $Pin.asset; Url = $Pin.url; Sha256 = "$($Pin.sha256)".ToLowerInvariant()
        Files = $Files; LocalArchive = $LocalArchive; Differ = @()
    }
}

function Read-FileMap([object]$Map) {
    $files = [ordered]@{}
    if ($Map) { foreach ($p in $Map.PSObject.Properties) { $files[$p.Name] = "$($p.Value)".ToLowerInvariant() } }
    return $files
}

try {
    $Root = (Resolve-Path -LiteralPath $Root).Path
    if (-not $BuildJson) {
        $BuildJson = Join-Path $Root 'mpv-build.json'
        if (-not (Test-Path -LiteralPath $BuildJson)) { $BuildJson = Join-Path (Split-Path $PSScriptRoot -Parent) 'mpv-build.json' }
    }
    $build = Get-Content -Raw -LiteralPath $BuildJson | ConvertFrom-Json
    $files = Read-FileMap $build.upstream_files
    if (-not ($build.tag -and $build.asset -and $build.url -and $build.sha256 -match '^[0-9a-f]{64}$' -and $files.Contains('mpv.exe'))) {
        throw "$BuildJson is not a complete pin (tag, asset, url, sha256, upstream_files with mpv.exe)"
    }
    $parts = @(New-Part 'mpv' $build $files $Archive)
    $label = "mpv $($build.tag)" + $(if ($build.mpv_version) { " ($($build.mpv_version))" } else { '' })
    if ($build.PSObject.Properties['ffmpeg_archive']) {
        $pin = $build.ffmpeg_archive
        $ff = Read-FileMap $pin.files
        if (-not ($pin.asset -and $pin.url -and "$($pin.sha256)" -match '^[0-9a-f]{64}$' -and $ff.Contains('ffmpeg.exe'))) {
            throw "$BuildJson has an incomplete ffmpeg_archive (asset, url, sha256, files with ffmpeg.exe)"
        }
        $parts += New-Part 'ffmpeg' $pin $ff $FfmpegArchive
        $label += ' with ffmpeg'
    }
    $allFiles = @($parts | ForEach-Object { $_.Files.Keys })
    $unsafe = @($allFiles | Where-Object { -not (Test-SafePath $_) })
    if ($unsafe.Count) { throw "mpv-build.json names files outside the build: $($unsafe -join ', ') - refusing" }
    $twice = @($allFiles | Group-Object | Where-Object Count -GT 1 | ForEach-Object Name)
    if ($twice.Count) { throw "mpv-build.json names a file in two archives: $($twice -join ', ') - refusing" }

    foreach ($part in $parts) {
        $part.Differ = @($part.Files.Keys | Where-Object { (Get-Sha256 (Join-Path $Root $_)) -ne $part.Files[$_] })
    }
    $differ = @($parts | ForEach-Object { $_.Differ })
    if ($differ.Count -eq 0) {
        Write-Host "$label is installed." -ForegroundColor Green
        exit 0
    }
    if ($Check) {
        Write-Host "$label is not installed; these files differ or are missing: $($differ -join ', ')" -ForegroundColor Yellow
        exit 3
    }

    # before the download, so a running player costs no download
    Assert-MpvNotRunning $Root

    $work = Join-Path ([IO.Path]::GetTempPath()) ('mpv-install-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $work
    try {
        $7z = $null
        # every archive whose files differ, each file proven before the first one is copied
        foreach ($part in @($parts | Where-Object { $_.Differ.Count })) {
            if ($part.LocalArchive) {
                $file = (Resolve-Path -LiteralPath $part.LocalArchive).Path
            }
            else {
                $file = Join-Path $work $part.Asset
                Write-Host "Downloading $($part.Asset) ..." -ForegroundColor Cyan
                try {
                    Invoke-WebRequest -Uri $part.Url -OutFile "$file.part" -UseBasicParsing -UserAgent 'mpv-pin-installer' @StallLimit
                }
                catch {
                    $script:failCode = 2
                    throw "download failed: $($part.Url): $($_.Exception.Message)"
                }
                Move-Item -LiteralPath "$file.part" -Destination $file
            }
            $got = Get-Sha256 $file
            if ($got -ne $part.Sha256) {
                throw "$(Split-Path -Leaf $file): sha256 $got does not match mpv-build.json ($($part.Sha256)) - nothing installed"
            }
            $part | Add-Member -NotePropertyName Extracted -NotePropertyValue (Join-Path $work "x-$($part.Name)")
            if (-not $7z) { $7z = Get-7zExe }
            $r = Invoke-Native $7z @('x', '-y', "-o$($part.Extracted)", $file)
            if ($r.Code -ne 0) { throw "7-Zip could not extract $(Split-Path -Leaf $file) (exit $($r.Code)): $($r.Out | Select-Object -Last 3)" }
            foreach ($rel in $part.Files.Keys) {
                $sha = Get-Sha256 (Join-Path $part.Extracted $rel)
                if ($null -eq $sha) { throw "the archive $($part.Asset) has no $rel - nothing installed" }
                if ($sha -ne $part.Files[$rel]) { throw "the archive's $rel is not the file mpv-build.json names - nothing installed" }
            }
        }
        # ... and again now: the download takes a while, and a player started meanwhile
        # (FastStream, a double-click) locks mpv.exe after the files before it were replaced
        Assert-MpvNotRunning $Root
        # mpv.com, mpv.exe and ffmpeg.exe first, the files a player or a save locks: a lock
        # that slips through anyway stops the install before any other file changed
        $exes = @('mpv.com', 'mpv.exe', 'ffmpeg.exe')
        $copies = @(foreach ($part in $parts) { foreach ($rel in $part.Differ) { [pscustomobject]@{ Rel = $rel; From = $part.Extracted } } })
        $copies = @($copies | Where-Object { $_.Rel -in $exes }) + @($copies | Where-Object { $_.Rel -notin $exes })
        foreach ($c in $copies) {
            Copy-BuildFile (Join-Path $c.From $c.Rel) (Join-Path $Root $c.Rel)
            Write-Host "  $($c.Rel)"
        }
    }
    finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }

    $still = @($parts | ForEach-Object { $p = $_; $p.Files.Keys | Where-Object { (Get-Sha256 (Join-Path $Root $_)) -ne $p.Files[$_] } })
    if ($still.Count) { throw "installed, but these files still differ: $($still -join ', ')" }
    Write-Host "Installed $label ($($differ.Count) of $($allFiles.Count) files)." -ForegroundColor Green
    exit 0
}
catch {
    Write-Host "install-mpv: $($_.Exception.Message)" -ForegroundColor Red
    exit $script:failCode
}
