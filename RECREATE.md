# Recreating this mpv setup on another PC

This document is the **single source of truth** for reproducing this exact
mpv installation: speed keys, uosc UI, and the Anime4K / FSRCNNX /
SSimSuperRes GLSL upscale presets. Everything else in the repo (configs, scripts) is
meant to be committed as-is; the few things that **cannot** be committed are
re-created by the scripts in `installer/`.

---

## 1. What lives in the repo (just works after clone)

| Path | What it is |
|---|---|
| `portable_config/mpv.conf` | Player config: subs, uosc, GPU quality (heavily commented) |
| `portable_config/input.conf` | All keybinds + uosc right-click menu (`#!` comments) |
| `portable_config/Scripts/*.lua` | Ours: `gpu-toggles.lua`, `speed-button.lua`, `speed-presets.lua`, `remember-speed.lua`, `auto-start.lua`, `pause-flash.lua` (a pause shows the UI for a moment), `subtitle-toggle.lua`, `subtitle-sync.lua`, `stream-resume.lua`, `settings.lua` (the Settings and Welcome menus, the per-PC settings), `welcome.lua` (the first start, F1), `notify.lua` (draws every message as a small banner top right), `title-bar.lua` (the native title bar in black), `music-info.lua` (song details: window title + the panel above uosc's bottom bar), `video-info.lua` (a resolution banner when a video starts), `source-info.lua` (a "source" toolbar button: every link the current file has, ready to copy or open - behavior in AGENTS.md), `bottom-bar.lua` (the control bar's scrim; lifts subtitles above it), `stream-buffer.lua` (per-file buffering of streams), `faststream-episodes.lua` (previous/next episode and autoplay buttons), `faststream-quality.lua` (the Quality button and menu), `single-instance.lua` (takes a file mpv-single.exe hands over), `faststream-offer.lua` (FastStream's "Play here" / "Play in a new window" banners). Vendored: `autoload.lua` (upstream mpv), `thumbfast.lua` |
| `portable_config/script-modules/` | Ours: code the scripts load with `dofile` (`state-file.lua`: state files written whole or not at all; `faststream-fragment.lua`: reading FastStream's URL fragment items; `banner-click.lua`: a click on notify.lua's banners) - not scripts themselves |
| `portable_config/fonts/` | uosc's icon and texture fonts (LFS) |
| `portable_config/Scripts/shader-cache/` | Ours: the startup shader-cache check and its progress banner (`main.lua`, drawn by `notify.lua`), what it compares (`fingerprint.lua`), the warm-up it runs in the background when the cache is stale (`warmup.lua`) and the hidden window that warm-up runs in (`host.ps1`) |
| `portable_config/Scripts/uosc/` | uosc UI (v5.13.0, with its LFS-tracked Windows helper `bin/ziggy-windows.exe`) |
| `portable_config/shaders/*.glsl` | The 13 shaders the presets use: 9 Anime4K v4.0.1 files (the Anime presets, High and Fast), FSRCNNX, SSimSuperRes, CfL_Prediction and adaptive-sharpen (Movie presets; adaptive-sharpen is a locally modified copy) - committed, licenses permit redistribution; THIRD-PARTY-NOTICES.md names each one's source and SHA-256. Trimmed 2026-09-21 from the full Anime4K pack + ArtCNN + SSimDownscaler, none of which any preset used |
| `portable_config/script-opts/*.conf` | Script settings: `uosc.conf` (uosc), `gpu_toggles.conf`, `autoload.conf` |
| `mpv-single.cs`, `mpv-single.exe` (LFS), `mpv-single-register.bat` / `.ps1`, `mpv-single-unregister.bat` / `.ps1` | Ours: the launcher Explorer opens files with (one window for local files, AGENTS.md "Opening files"); the exe is built from the .cs (command in its header) |
| `check-keys.bat`, `installer/check-keys.ps1` | Ours: a read-only check of which keys each running mpv uses, for when one seems to ignore this setup's keys (a FastStream window) |
| `.githooks/`, `.github/` | The commit and push guards (step 2 switches them on) and CI: workflows, Dependabot, the GPU flag, a release of every tested push to main |
| `7z/7zr.exe` (LFS) | 7-Zip's console extractor, for unpacking mpv's archive on a PC without 7-Zip |
| `lua-api/` | mpv API stubs for Lua language server (editor support only) |
| `tests/` | Regression suite: `pwsh tests/run-tests.ps1` (see `tests/README.md`) |
| `installer/warm-shader-cache.ps1` | Runs that warm-up on request, hidden, progress in the terminal (mpv also runs it by itself in the background whenever the cache is stale) |
| `doc/manual.txt` | The text of the mpv build's `doc/manual.pdf`, for grepping. Its first line names the build it came from; section 5 says how to make it again |
| `mpv-build.json` | Which shinchiro mpv build this setup uses (tag, download URL, SHA-256 of the archive and of every file in it), and the `ffmpeg.exe` from the same release (`ffmpeg_archive`, the FFmpeg revision mpv is built with). A daily CI job offers each new build that passes the regression tests as one pull request (`mpv-update`); nothing moves the pin by itself |
| `updater.bat`, `installer/update.ps1`, `installer/install-mpv.ps1` | Ours: `updater.bat` brings the config up to date (`git pull` in a clone), installs the pinned mpv build and keeps yt-dlp current |
| `install.bat`, `installer/setup.ps1`, `installer/sync-config.ps1`, `installer/install-faststream.ps1`, `uninstall.bat`, `installer/uninstall.ps1` | Ours (2026-10-09): the one-click install for a PC without git - the config as GitHub's ZIP into `%LOCALAPPDATA%\Programs\mpv` (no admin), mpv, yt-dlp, the FastStream helper with a private Node.js, the add-on opened in Firefox, "Open with" + Start menu; `updater.bat` then updates such a folder through `sync-config.ps1` instead of `git pull`. README.md "Install" is the user-facing description, AGENTS.md the behaviour |

## 2. What is generated, and how mpv's own files are kept

| Artifact | In the repo? | Re-created by |
|---|---|---|
| Shader cache `portable_config/cache/` | no: auto-generated (gitignored) | mpv: the startup check warms it in the background after the first video starts (~8 s, once) |
| `speed.json`, `stream-resume.json`, `movie-sharpness.json`, `settings.json`, `upscale.json`, `welcome.json` in `portable_config/` | no: personal and per-PC state (gitignored) | the scripts, as you use mpv |
| mpv's own files: `mpv.exe`, `mpv.com`, `d3dcompiler_43.dll`, `doc/manual.pdf`, `doc/mpbindings.png`, `mpv-register.bat` / `mpv-unregister.bat`, `installer/mpv-install.bat` / `mpv-uninstall.bat` / `mpv-icon.ico`, `mpv/fonts.conf`; and `ffmpeg.exe` (shinchiro's, same release) | no (gitignored, since 2026-10-03; ffmpeg.exe since 2026-12-03): `mpv-build.json` pins the build | `updater.bat` (installer\install-mpv.ps1): downloads each pinned archive whose files differ, checks every file's SHA-256 |
| `yt-dlp.exe` | no (gitignored, since 2026-10-03) | `updater.bat`: `yt-dlp -U`, or a fresh download checked against GitHub's SHA-256. For YouTube's challenges it needs Node.js on PATH (mpv.conf `ytdl-raw-options`; no Deno) |

> `d3dcompiler_43.dll` is only used by mpv's D3D11/ANGLE render path, which
> this config takes only as a fallback (`gpu-context=winvk,d3d11`: a GPU without
> a working Vulkan driver). It is kept anyway: it ships
> with the upstream build, `hwdec=d3d11va-copy` (every file since 2026-10-04,
> when Vulkan video decoding lost the GPU device) may need it, and 4.4 MB is not
> worth the risk of pruning a player DLL. Don't "clean it up".

> Nothing needs Python or VapourSynth any more. A `.venv` folder next to
> `mpv.exe` (and a user PATH entry pointing into it) may still exist from the
> removed RIFE setup; both are unused and safe to delete.
>
> Shaders, uosc and thumbfast **are** committed, with local changes: the committed files are
> the source, and nothing downloads them again. THIRD-PARTY-NOTICES.md names where each came
> from (each shader with its SHA-256, which the static tier checks).

## 3. Quick start on a fresh PC

> Just to USE this setup on a new PC, the one-click install is enough (README.md,
> "Install": `irm https://raw.githubusercontent.com/Nawid3333/mpv-config/main/installer/setup.ps1 | iex`).
> The steps below are for a git clone you work in.

```powershell
# 0) Prerequisites (check boxes):
#    - Git (with Git LFS)  - uosc's ziggy-windows.exe, fonts, 7z\7zr.exe and mpv-single.exe are LFS
#    - PowerShell 7 (pwsh) on PATH - the regression suite and warm-shader-cache.ps1 need it
#      (updater.bat also runs in Windows PowerShell 5.1)
#    - (no ffmpeg needed: updater.bat puts the pinned ffmpeg.exe next to mpv.exe;
#      the sync tool (t) uses it to list the lines of a subtitle track INSIDE a
#      video, and the suite to make its fixtures; playback itself never needs it)
#    - AMD GPU with Vulkan driver (RX 9070 XT here), latest Adrenalin

# 1) Clone the repo AS the mpv folder (portable layout: mpv.exe and portable_config\
#    side by side - mpv.exe arrives in step 2). git clone wants a new or empty folder;
#    under Program Files that takes an admin prompt, and mpv then needs write access
#    for its state and shader cache in portable_config\:
git clone https://github.com/Nawid3333/mpv-config.git "C:\Program Files\mpv"
icacls "C:\Program Files\mpv" /grant "$($env:USERNAME):(OI)(CI)M"
#    C:\Program Files\mpv\
#      mpv.exe, mpv.com, d3dcompiler_43.dll   <- the player (step 2 installs it; not in git)
#      portable_config\                        <- config, scripts, shaders

# 2) mpv itself and yt-dlp: the build mpv-build.json pins, downloaded and checked
#    (also what you run later to update - it pulls the repo first):
.\updater.bat
#    Then switch on the commit and push guards (once per clone; they also carry git-lfs's
#    hooks):
git config core.hooksPath .githooks
#    The repository is public: commit under your GitHub login and its noreply address
#    (GitHub > Settings > Emails), whatever git's global user.name says - the guards refuse
#    anything else:
git config user.name "<login>"
git config user.email "<id>+<login>@users.noreply.github.com"
#    Optional: words that must never be committed or pushed (real name, user name, PC name),
#    one per line, in this clone's .git/info/private-words (never committed; the owner keeps
#    the same list as the repository's PRIVATE_WORDS secret, for CI's privacy job).

# 3) uosc + thumbfast (UI) and the GLSL shaders: committed - nothing to do in a clone.

# 4) File associations / App Paths (optional, admin not required), then point mpv's file
#    types at mpv-single.exe (one window for the files you open; run it again after
#    every mpv-register.bat or installer\mpv-install.bat, which write mpv.exe back):
.\mpv-register.bat
.\mpv-single-register.bat

# 5) Optional - mpv does this by itself in the background. Pre-compile now (~8 s, nothing on screen):
pwsh -File installer\warm-shader-cache.ps1

# 6) Check everything (static + headless; add -Tier gpu for the renderer):
pwsh -File tests\run-tests.ps1
```

Each installer script is **idempotent** — safe to re-run; it skips what
already exists and always verifies results at the end.

## 4. How to verify everything works

0. **Regression suite**: `pwsh tests/run-tests.ps1` (and `-Tier gpu` with no mpv open) - it covers
   every feature; see `tests/README.md`. The manual checks below are the quick visual ones.
1. **Configs parse**: `mpv.com --idle` → no error spam about mpv.conf/input.conf.
2. **Shaders**: play anything → `Shift+A` (Anime) / `Shift+Y` (Movie) toggle the
   upscale presets and the OSD confirms each step; `I` (stats) → page 2 shows shader passes running.
   The current cycle shape, preset names and default state are in
   **AGENTS.md** ("Upscaling") - deliberately not repeated here.
3. **uosc**: right-click = settings menu; bottom bar appears on mouse near bottom.

## 5. Updating

| Component | How |
|---|---|
| uosc | in the repository, by hand: a new uosc must get the local changes AGENTS.md lists carried over (the static tests check them). Not uosc's own updater (it replaces `Scripts/uosc` and drops them; the menu entry is gone) |
| Shaders | in the repository, by hand: the new file from its source, and its row in THIRD-PARTY-NOTICES.md's shader table (source and SHA-256; the static tests check it). A shader change is GPU work: the gpu tier runs before it is merged (AGENTS.md "Testing") |
| mpv.exe, yt-dlp | Run `updater.bat`. It pulls the repo (a new mpv build that passes the regression suite is offered as one pull request, `mpv-update`; merging it moves `mpv-build.json`), installs exactly that build, and updates yt-dlp - nothing to commit. A build that fails the suite is not pinned (CI opens one "mpv update failed" issue); the pin, and your mpv, stay where they were. The next mpv start re-checks the shader cache by itself in the background (a quick check for a new mpv, a full warm-up for a new libplacebo) |
| `doc/manual.txt` | when a merged build changes `doc/manual.pdf` (its SHA-256 in `mpv-build.json`): install that build (`updater.bat`), then run the command below in the repository and commit the file. It needs pypdf (`py -3 -m pip install pypdf`) |
| This doc | keep **sections 1-3** (repo layout tables, install steps) in sync when files/scripts are added or removed. Section 4 points to AGENTS.md for cycle shapes, defaults and policy instead of restating them: a fact kept in two places goes stale in one |

```powershell
# doc/manual.txt from the installed build's doc/manual.pdf; its first line names the build
py -3 -P -c "import json, pypdf; tag = json.load(open('mpv-build.json'))['tag']; text = '\n'.join(p.extract_text() for p in pypdf.PdfReader('doc/manual.pdf').pages); open('doc/manual.txt', 'w', encoding='utf-8', newline='\n').write(f'[This copy: the text of doc/manual.pdf in the mpv build {tag} (mpv-build.json), extracted with pypdf {pypdf.__version__}. RECREATE.md says how to make it again.]\n{text}')"
```