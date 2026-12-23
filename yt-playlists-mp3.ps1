<#
.SYNOPSIS
    Download every YouTube playlist listed in a text file as MP3s (Windows PowerShell
    version of yt-playlists-mp3.sh; same behaviour and folder layout).

.DESCRIPTION
    LIST file: one playlist (or video) URL per line; blank lines and lines starting
    with # are ignored. Only use this for content you have the right to download
    (your own uploads, Creative Commons, public domain).

    Official YouTube Music album playlists (list=OLAK5uy_...) are commercial releases
    and are skipped.

    The local folder is the source of truth: files are named "... [VIDEO_ID].mp3" and
    folders "Playlist Title [PLAYLIST_ID]". Before each run the output folder is
    scanned, so a video whose mp3 exists is never re-downloaded, and a deleted mp3 is
    downloaded again.

.EXAMPLE
    .\yt-playlists-mp3.ps1 playlists.txt
.EXAMPLE
    .\yt-playlists-mp3.ps1 playlists.txt D:\Music\yt -Refresh -Retries 5
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$ListFile,

    [Parameter(Position = 1)]
    [string]$OutputDir = (Join-Path (Join-Path $HOME 'Music') 'yt-dlp'),

    # Re-check playlists already marked complete (picks up newly added videos)
    [switch]$Refresh,

    # Attempts per link for temporary errors
    [ValidateRange(1, 20)]
    [int]$Retries = 3
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

# UTF-8 so titles with non-ASCII characters survive the pipe from yt-dlp
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$env:PYTHONIOENCODING = 'utf-8'

if (-not (Test-Path -LiteralPath $ListFile -PathType Leaf)) {
    Write-Error "List file not found: $ListFile  (usage: .\yt-playlists-mp3.ps1 LIST.txt [OUTPUT_DIR])"
}
foreach ($tool in 'yt-dlp', 'ffmpeg') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Write-Error "$tool not found on PATH. Install with: winget install yt-dlp.yt-dlp Gyan.FFmpeg"
    }
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$OutputDir = (Resolve-Path -LiteralPath $OutputDir).Path
$archive = Join-Path $OutputDir '.downloaded.txt'
$doneDir = Join-Path $OutputDir '.complete'
$logDir  = Join-Path $OutputDir 'logs'
New-Item -ItemType Directory -Force -Path $doneDir, $logDir | Out-Null

$stamp       = Get-Date -Format 'yyyyMMdd-HHmmss'
$log         = Join-Path $logDir "run-$stamp.log"
$failedLinks = Join-Path $logDir "failed-links-$stamp.txt"
$failedItems = Join-Path $logDir "failed-items-$stamp.txt"

function Write-Log([string]$msg, [switch]$Err) {
    if ($Err) { Write-Host $msg -ForegroundColor Yellow } else { Write-Host $msg }
    Add-Content -LiteralPath $log -Value $msg -Encoding UTF8
}

# --- rebuild the archive from the mp3s actually on disk ---
$idRe = '\[([A-Za-z0-9_-]{11})\]\.mp3$'
$ids = Get-ChildItem -LiteralPath $OutputDir -Recurse -File -Filter '*.mp3' -ErrorAction SilentlyContinue |
    ForEach-Object { if ($_.Name -match $idRe) { "youtube $($Matches[1])" } } |
    Sort-Object -Unique
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllLines($archive, [string[]]@($ids), $utf8NoBom)
Write-Host "Local check: $(@($ids).Count) mp3s already in $OutputDir"

function Get-PlaylistDir([string]$plid) {
    Get-ChildItem -LiteralPath $OutputDir -Directory |
        Where-Object { $_.Name.EndsWith("[$plid]") } | Select-Object -First 1
}
function Get-Mp3Count($dir) {
    @(Get-ChildItem -LiteralPath $dir.FullName -File -Filter '*.mp3').Count
}
function Test-PlaylistDone([string]$plid) {
    $marker = Join-Path $doneDir $plid
    if (-not (Test-Path -LiteralPath $marker)) { return $false }
    $expected = 1
    foreach ($l in Get-Content -LiteralPath $marker) {
        if ($l -match '^count=(\d+)') { $expected = [int]$Matches[1] }
    }
    $dir = Get-PlaylistDir $plid
    if (-not $dir) { return $false }
    return ((Get-Mp3Count $dir) -ge $expected)
}

# Errors that retrying won't fix
$permanent = 'Private video|Video unavailable|has been removed|account associated with this video has been terminated|not available in your country|members-only|Join this channel|Sign in to confirm your age|This playlist does not exist|does not exist|Unsupported URL|Incomplete YouTube ID|is not a valid URL|copyright|HTTP Error 400|HTTP Error 404|HTTP Error 410'

$template = Join-Path $OutputDir '%(playlist_title|Singles)s [%(playlist_id|singles)s]/%(playlist_index|00)02d - %(title)s [%(id)s].%(ext)s'
$count = [ordered]@{ ok = 0; partial = 0; failed = 0; invalid = 0; dupes = 0; already = 0; skipped = 0 }
$seen = @{}
$n = 0

foreach ($line in (Get-Content -LiteralPath $ListFile -Encoding UTF8)) {
    $url = $line.Trim()
    if (-not $url -or $url.StartsWith('#')) { continue }
    $n++

    # --- bad link checks ---
    if ($url -notmatch '^https?://((www|m|music)\.)?(youtube\.com|youtu\.be)/') {
        Write-Log "[$n] INVALID (not a YouTube URL): $url"
        $count.invalid++; continue
    }
    if ($url -like '*list=OLAK5uy_*') {
        Write-Log "[$n] SKIP (official album release): $url"
        $count.skipped++; continue
    }

    # --- duplicate check (same playlist/video ID listed twice) ---
    $key = $url
    if ($url -match '[?&]list=([A-Za-z0-9_-]+)') { $key = "list:$($Matches[1])" }
    elseif ($url -match '(v=|youtu\.be/)([A-Za-z0-9_-]{11})') { $key = "video:$($Matches[2])" }
    if ($seen.ContainsKey($key)) {
        Write-Log "[$n] DUPLICATE (same as line item $($seen[$key])): $url"
        $count.dupes++; continue
    }
    $seen[$key] = $n

    # --- already fully downloaded locally? (skip without contacting YouTube) ---
    $plid = if ($key.StartsWith('list:')) { $key.Substring(5) } else { '' }
    if ($plid -and -not $Refresh -and (Test-PlaylistDone $plid)) {
        Write-Log "[$n] ALREADY DOWNLOADED (-Refresh to re-check): $url"
        $count.already++; continue
    }

    # --- download with retries for temporary failures ---
    $status = 'failed'
    $errors = @()
    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        Write-Log "[$n] Downloading (attempt $attempt/$Retries): $url"
        $ytArgs = @(
            '--yes-playlist',
            '-x', '--audio-format', 'mp3', '--audio-quality', '0',
            '--embed-metadata', '--embed-thumbnail',
            '--download-archive', $archive,
            '--ignore-errors', '--no-overwrites',
            '--retries', '10', '--fragment-retries', '10', '--socket-timeout', '30',
            '--sleep-interval', '2', '--max-sleep-interval', '5',
            '-o', $template,
            $url
        )
        # stream output to the console while capturing it (stderr included)
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $output = & yt-dlp @ytArgs 2>&1 | ForEach-Object { $s = "$_"; Write-Host $s; $s }
        $rc = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        $output = @($output)
        Add-Content -LiteralPath $log -Value $output -Encoding UTF8

        $errors = @($output | Where-Object { $_ -match '^ERROR:' })
        $gotAny = @($output | Where-Object { $_ -match '\[ExtractAudio\]|has already been recorded in the archive' }).Count

        if ($rc -eq 0) { $status = 'ok'; break }

        # Errors remain. Retry only if some of them look temporary.
        $tempErrors = @($errors | Where-Object { $_ -notmatch $permanent })
        if ($gotAny -gt 0) { $status = 'partial' }
        if ($tempErrors.Count -eq 0) { break }
        if ($attempt -lt $Retries) {
            $wait = $attempt * 30
            Write-Log "[$n] Temporary errors, retrying in ${wait}s..."
            Start-Sleep -Seconds $wait
        }
    }

    switch ($status) {
        'ok' {
            $count.ok++
            if ($plid) {   # mark playlist complete locally
                $dir = Get-PlaylistDir $plid
                $c = if ($dir) { Get-Mp3Count $dir } else { 0 }
                Set-Content -LiteralPath (Join-Path $doneDir $plid) -Encoding UTF8 -Value @(
                    "url=$url", "count=$c", "date=$(Get-Date -Format s)")
            }
        }
        'partial' { $count.partial++ }
        'failed'  { $count.failed++ }
    }
    if ($status -ne 'ok') {
        Add-Content -LiteralPath $failedLinks -Value $url -Encoding UTF8
        Add-Content -LiteralPath $failedItems -Value (@("# [$n] $url ($status)") + $errors) -Encoding UTF8
        Write-Log "[$n] $($status.ToUpper()): $url" -Err
    }
}

Write-Host ''
Write-Host '===== Summary ====='
Write-Host "Links processed : $n"
Write-Host "  complete      : $($count.ok)"
Write-Host "  partial       : $($count.partial)  (some videos unavailable/failed)"
Write-Host "  failed        : $($count.failed)"
Write-Host "  invalid URL   : $($count.invalid)"
Write-Host "  duplicate     : $($count.dupes)"
Write-Host "  already local : $($count.already)"
Write-Host "  skipped       : $($count.skipped)"
Write-Host "Files : $OutputDir"
Write-Host "Log   : $log"
if (Test-Path -LiteralPath $failedLinks) {
    Write-Host "Errors: $failedItems"
    Write-Host "Retry later with:  .\yt-playlists-mp3.ps1 `"$failedLinks`" `"$OutputDir`""
}
if ($count.failed -eq 0 -and $count.partial -eq 0) { exit 0 } else { exit 1 }
