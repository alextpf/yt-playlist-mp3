#!/usr/bin/env bash
# Download every YouTube playlist listed in a text file as MP3s.
#
# Usage:  ./yt-playlists-mp3.sh LIST.txt [OUTPUT_DIR]
#
# LIST.txt: one playlist (or video) URL per line; blank lines and lines
# starting with # are ignored. Only use this for content you have the right
# to download (your own uploads, Creative Commons, public domain).
#
# Official YouTube Music album playlists (list=OLAK5uy_...) are commercial
# releases and are skipped.
#
# Env vars:  RETRIES=3  attempts per link for temporary errors
#            REFRESH=1  re-check playlists already marked complete (to pick
#                       up videos added to the playlist since)
#
# Local folder is the source of truth: files are named "... [VIDEO_ID].mp3",
# folders "Playlist Title [PLAYLIST_ID]". Before each run the script scans
# OUTPUT_DIR, so a video whose mp3 exists is never re-downloaded, and a
# deleted mp3 will be downloaded again.

set -uo pipefail

if [[ -z "${BASH_VERSINFO:-}" || "${BASH_VERSINFO[0]}" -lt 4 ]]; then
    echo "This script needs bash 4 or newer (macOS: brew install bash)" >&2
    exit 1
fi

list="${1:-}"
outdir="${2:-$HOME/Music/yt-dlp}"
retries="${RETRIES:-3}"
refresh="${REFRESH:-0}"

if [[ -z "$list" || ! -f "$list" ]]; then
    echo "Usage: $0 LIST.txt [OUTPUT_DIR]   (see README.md)" >&2
    exit 1
fi
command -v yt-dlp >/dev/null || { echo "yt-dlp not found" >&2; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg not found (needed for mp3)" >&2; exit 1; }

mkdir -p "$outdir"
archive="$outdir/.downloaded.txt"            # video IDs already done -> skipped on rerun
donedir="$outdir/.complete"; mkdir -p "$donedir"   # one marker per finished playlist

# Rebuild the archive from the mp3s actually on disk: "... [VIDEO_ID].mp3"
find "$outdir" -type f -name '*.mp3' \
    | sed -nE 's/.*\[([A-Za-z0-9_-]{11})\]\.mp3$/youtube \1/p' | sort -u > "$archive"
echo "Local check: $(wc -l < "$archive" | tr -d ' ') mp3s already in $outdir"

# Is playlist ID $1 complete locally? (marker exists, folder exists, mp3 count matches)
playlist_done() {
    local marker="$donedir/$1" expected dir have
    [[ -f "$marker" ]] || return 1
    expected="$(sed -n 's/^count=//p' "$marker")"
    dir="$(find "$outdir" -maxdepth 1 -type d -name "*\[$1\]" | head -1)"
    [[ -n "$dir" ]] || return 1
    have="$(find "$dir" -maxdepth 1 -name '*.mp3' | wc -l | tr -d ' ')"
    [[ "$have" -ge "${expected:-1}" ]]
}
logdir="$outdir/logs"; mkdir -p "$logdir"
stamp="$(date +%Y%m%d-%H%M%S)"
log="$logdir/run-$stamp.log"                 # full yt-dlp output
failed_links="$logdir/failed-links-$stamp.txt"   # rerunnable list of links with errors
failed_items="$logdir/failed-items-$stamp.txt"   # individual video errors

# Errors that retrying won't fix
PERMANENT='Private video|Video unavailable|has been removed|account associated with this video has been terminated|not available in your country|members-only|Join this channel|Sign in to confirm your age|This playlist does not exist|does not exist|Unsupported URL|Incomplete YouTube ID|is not a valid URL|copyright|HTTP Error 400|HTTP Error 404|HTTP Error 410'

ok=0; partial=0; failed=0; skipped=0; invalid=0; dupes=0; already=0; n=0
declare -A seen

while IFS= read -r line || [[ -n "$line" ]]; do
    # trim whitespace and Windows CR
    url="${line//$'\r'/}"
    url="${url#"${url%%[![:space:]]*}"}"; url="${url%"${url##*[![:space:]]}"}"
    [[ -z "$url" || "$url" == \#* ]] && continue
    n=$((n + 1))

    # --- bad link checks ---
    if [[ ! "$url" =~ ^https?://((www|m|music)\.)?(youtube\.com|youtu\.be)/ ]]; then
        echo "[$n] INVALID (not a YouTube URL): $url" | tee -a "$log"
        invalid=$((invalid + 1)); continue
    fi
    if [[ "$url" == *"list=OLAK5uy_"* ]]; then
        echo "[$n] SKIP (official album release): $url" | tee -a "$log"
        skipped=$((skipped + 1)); continue
    fi

    # --- duplicate line check (same playlist/video ID listed twice) ---
    key="$url"
    [[ "$url" =~ [?\&]list=([A-Za-z0-9_-]+) ]] && key="list:${BASH_REMATCH[1]}"
    [[ "$key" == "$url" && "$url" =~ (v=|youtu\.be/)([A-Za-z0-9_-]{11}) ]] && key="video:${BASH_REMATCH[2]}"
    if [[ -n "${seen[$key]:-}" ]]; then
        echo "[$n] DUPLICATE (same as line item ${seen[$key]}): $url" | tee -a "$log"
        dupes=$((dupes + 1)); continue
    fi
    seen[$key]=$n

    # --- already fully downloaded locally? (skip without contacting YouTube) ---
    plid=""; [[ "$key" == list:* ]] && plid="${key#list:}"
    if [[ -n "$plid" && "$refresh" != 1 ]] && playlist_done "$plid"; then
        echo "[$n] ALREADY DOWNLOADED (REFRESH=1 to re-check): $url" | tee -a "$log"
        already=$((already + 1)); continue
    fi

    # --- download with retries for temporary failures ---
    status=failed
    for ((attempt = 1; attempt <= retries; attempt++)); do
        echo "[$n] Downloading (attempt $attempt/$retries): $url" | tee -a "$log"
        tmp="$(mktemp)"
        # </dev/null: stop yt-dlp/ffmpeg from eating the rest of LIST.txt via stdin
        yt-dlp \
            --yes-playlist \
            -x --audio-format mp3 --audio-quality 0 \
            --embed-metadata --embed-thumbnail \
            --download-archive "$archive" \
            --ignore-errors --no-overwrites \
            --retries 10 --fragment-retries 10 --socket-timeout 30 \
            --sleep-interval 2 --max-sleep-interval 5 \
            -o "$outdir/%(playlist_title|Singles)s [%(playlist_id|singles)s]/%(playlist_index|00)02d - %(title)s [%(id)s].%(ext)s" \
            "$url" </dev/null 2>&1 | tee "$tmp" | tee -a "$log"
        rc=${PIPESTATUS[0]}

        errors="$(grep '^ERROR:' "$tmp" || true)"
        got_any=$(grep -cE '\[ExtractAudio\]|has already been recorded in the archive' "$tmp" || true)
        rm -f "$tmp"

        if [[ $rc -eq 0 ]]; then status=ok; break; fi

        # Errors remain. Retry only if some of them look temporary.
        temp_errors="$(echo "$errors" | grep -vE "$PERMANENT" | grep . || true)"
        if [[ -z "$temp_errors" ]]; then
            [[ $got_any -gt 0 ]] && status=partial || status=failed
            break
        fi
        [[ $got_any -gt 0 ]] && status=partial
        if ((attempt < retries)); then
            wait=$((attempt * 30))
            echo "[$n] Temporary errors, retrying in ${wait}s..." | tee -a "$log"
            sleep "$wait"
        fi
    done

    case $status in
        ok)      ok=$((ok + 1))
                 if [[ -n "$plid" ]]; then   # mark playlist complete locally
                     d="$(find "$outdir" -maxdepth 1 -type d -name "*\[$plid\]" | head -1)"
                     c="$( [[ -n "$d" ]] && find "$d" -maxdepth 1 -name '*.mp3' | wc -l | tr -d ' ' || echo 0)"
                     printf 'url=%s\ncount=%s\ndate=%s\n' "$url" "$c" "$(date +%Y-%m-%dT%H:%M:%S)" > "$donedir/$plid"
                 fi ;;
        partial) partial=$((partial + 1)) ;;
        failed)  failed=$((failed + 1)) ;;
    esac
    if [[ $status != ok ]]; then
        echo "$url" >> "$failed_links"
        { echo "# [$n] $url ($status)"; echo "$errors"; } >> "$failed_items"
        echo "[$n] ${status^^}: $url" | tee -a "$log" >&2
    fi
done < "$list"

echo
echo "===== Summary ====="
echo "Links processed : $n"
echo "  complete      : $ok"
echo "  partial       : $partial  (some videos unavailable/failed)"
echo "  failed        : $failed"
echo "  invalid URL   : $invalid"
echo "  duplicate     : $dupes"
echo "  already local : $already"
echo "  skipped       : $skipped"
echo "Files : $outdir"
echo "Log   : $log"
if [[ -s "$failed_links" ]]; then
    echo "Errors: $failed_items"
    echo "Retry later with:  $0 $failed_links \"$outdir\""
fi
[[ $failed -eq 0 && $partial -eq 0 ]]
