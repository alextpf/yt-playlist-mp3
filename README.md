# yt-playlist-mp3

Batch-download YouTube playlists as tagged MP3s with [yt-dlp](https://github.com/yt-dlp/yt-dlp).
Give it a text file of links; it downloads each playlist into its own folder,
skips what you already have, retries temporary failures, and logs what went wrong.

> **Use it only for content you have the right to download** — your own uploads,
> Creative Commons or public-domain material. Official YouTube Music album
> playlists (`list=OLAK5uy_…`) are commercial releases and are always skipped.
> Downloading other copyrighted content is against YouTube's Terms of Service.

## Requirements

| Tool | Why | Install |
|---|---|---|
| bash 4+ | script language | Linux: built in · macOS: `brew install bash` |
| yt-dlp | downloading | see below |
| ffmpeg | MP3 conversion, cover art | `sudo apt install ffmpeg` · `brew install ffmpeg` |

Install or update yt-dlp (do this regularly — old versions break when YouTube changes):

```bash
# standalone binary (self-updates with `yt-dlp -U`)
sudo curl -L https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux -o /usr/local/bin/yt-dlp
sudo chmod +x /usr/local/bin/yt-dlp

# or with pip / pipx
pipx install yt-dlp        # update: pipx upgrade yt-dlp

# or on macOS
brew install yt-dlp        # update: brew upgrade yt-dlp
```

Install only one way, or you'll have two versions on your PATH.

## Setup on a new PC

```bash
git clone https://github.com/<your-user>/yt-playlist-mp3.git
cd yt-playlist-mp3
cp playlists.example.txt playlists.txt   # then edit it
```

Optionally put it on your PATH:

```bash
ln -s "$PWD/yt-playlists-mp3.sh" ~/.local/bin/yt-playlists-mp3
```

### Windows (PowerShell)

Use `yt-playlists-mp3.ps1`: same behaviour, same folder layout, so a music
folder can be shared between PCs regardless of OS. Works in Windows PowerShell 5.1
and PowerShell 7+.

```powershell
winget install yt-dlp.yt-dlp Gyan.FFmpeg    # then open a NEW terminal so PATH updates
git clone https://github.com/<your-user>/yt-playlist-mp3.git
cd yt-playlist-mp3
copy playlists.example.txt playlists.txt    # then edit it

.\yt-playlists-mp3.ps1 playlists.txt                     # saves to ~\Music\yt-dlp
.\yt-playlists-mp3.ps1 playlists.txt D:\Music\yt         # choose a folder
.\yt-playlists-mp3.ps1 playlists.txt -Refresh            # re-check finished playlists
.\yt-playlists-mp3.ps1 playlists.txt -Retries 5          # more retries (default 3)
Get-Help .\yt-playlists-mp3.ps1 -Detailed                # built-in help
```

If Windows says *running scripts is disabled on this system*, allow local
scripts once for your user:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

(or run a single time with `powershell -ExecutionPolicy Bypass -File .\yt-playlists-mp3.ps1 playlists.txt`).

Update yt-dlp on Windows with `winget upgrade yt-dlp.yt-dlp` (or `yt-dlp -U`).

The bash script also runs on Windows under **WSL** or **Git Bash** if you prefer.
`.gitattributes` keeps its Unix line endings; if you still see
`$'\r': command not found`, run `sed -i 's/\r$//' yt-playlists-mp3.sh`.

## Usage

```bash
./yt-playlists-mp3.sh LIST.txt [OUTPUT_DIR]          # Linux / macOS / WSL / Git Bash
.\yt-playlists-mp3.ps1 LIST.txt [OUTPUT_DIR]          # Windows PowerShell (-Refresh, -Retries N)
```

```bash
./yt-playlists-mp3.sh playlists.txt                  # saves to ~/Music/yt-dlp
./yt-playlists-mp3.sh playlists.txt ~/Music/mine     # choose a folder
REFRESH=1 ./yt-playlists-mp3.sh playlists.txt        # re-check finished playlists for new videos
RETRIES=5 ./yt-playlists-mp3.sh playlists.txt        # more retries on a flaky network (default 3)
```

**List file:** one link per line (playlist or single video). Blank lines and
lines starting with `#` are ignored. See [`playlists.example.txt`](playlists.example.txt).

## Output

```
~/Music/yt-dlp/
├── Playlist Title [PLxxxxxxxx]/
│   ├── 01 - Song A [VIDEO_ID].mp3
│   └── 02 - Song B [VIDEO_ID].mp3
├── Singles [singles]/              single-video links
├── logs/
│   ├── run-<time>.log              full output
│   ├── failed-items-<time>.txt     which videos failed and why
│   └── failed-links-<time>.txt     links to retry
├── .downloaded.txt                 rebuilt from the mp3s on every run
└── .complete/                      one marker per fully downloaded playlist
```

MP3s are best-quality VBR with title/artist tags and the thumbnail as cover art.

## How it behaves

**Already downloaded / duplicates**
- The local folder is the source of truth. At start-up the script scans
  `OUTPUT_DIR` for `*[VIDEO_ID].mp3`, so an existing file is never downloaded
  again and a deleted one is downloaded again. Keep the `[ID]` part if you rename files.
- A playlist that finished cleanly is skipped without contacting YouTube, as long as
  its folder still has at least as many MP3s as when it finished. Use `REFRESH=1`
  to pick up videos added to the playlist since.
- The same playlist listed twice (even with different URL parameters) is reported as
  `DUPLICATE` and processed once.
- A video that appears in several playlists is downloaded once, into the first
  playlist's folder.

**Bad links and failures**
- Non-YouTube lines → `INVALID`, skipped.
- Private / deleted / nonexistent playlists → `FAILED`, no pointless retries.
- Unavailable videos inside a playlist (private, removed, region-blocked, age- or
  members-restricted) are skipped; the rest downloads and the link is reported `PARTIAL`.
- Network errors: yt-dlp retries each request 10×; if temporary errors remain, the
  whole link is retried (30 s, 60 s, … back-off). Finished videos aren't re-fetched.
- Interrupted runs resume: partial `.part` files continue, and a video only counts
  as done once its MP3 exists.

**Retrying failures:** the summary prints the exact command, e.g.

```bash
./yt-playlists-mp3.sh ~/Music/yt-dlp/logs/failed-links-<time>.txt ~/Music/yt-dlp
```

The exit code is `0` only if every link completed, so it works in cron or other scripts.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `HTTP Error 403`, `Sign in to confirm you're not a bot`, or nothing downloads | Update yt-dlp (`yt-dlp -U`). |
| `ffmpeg not found` | Install ffmpeg (see Requirements). |
| `needs bash 4 or newer` on macOS | `brew install bash`, then run with `bash yt-playlists-mp3.sh …` or rely on `#!/usr/bin/env bash` once Homebrew's bash is first on PATH. |
| Many `PARTIAL` results | Usually videos that were removed or are region-locked — check `failed-items-*.txt`. |
