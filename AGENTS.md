# Agent handoff for this mpv setup

A portable Windows mpv for anime and films, tuned for an AMD RX 9070 XT. Its
owner uses it for three things, and everything else serves them:

1. **Speed keys**: presets 2x-16x that toggle back, fine steps, the speed remembered.
2. **The FastStream connection**: the owner's Firefox extension sends web streams to
   mpv through a native helper (resume, episodes, autoplay, buffering, source links).
3. **Upscaling**: GLSL shader chains (Anime4K for anime, FSRCNNX/SSimSuperRes for films).

This file says how the setup fits together, what must not be undone, and how to work
on it. The decisions' history and measurements are in `doc/history/`;
`doc/history/agents-notes-until-2026-10-12.md` is this file's previous, long
version. **When this file and the code disagree, the code wins - then fix this file.**
Keep it short: a new fact goes here in one line, its story into doc/history.

## Rules

- **The live install is read-only.** The owner runs mpv from `C:\Program Files\mpv`,
  this repository's main working tree. Work in a git worktree outside it
  (`GIT_LFS_SKIP_SMUDGE=1 git worktree add ...`), branch + pull request for every
  change, merge after green CI, then delete the branch: only `main` stays.
- **He may be watching.** Before starting any mpv, check
  `Get-CimInstance Win32_Process -Filter "Name='mpv.exe'"`; while one runs, only
  static checks (stylua, lua-language-server, PSScriptAnalyzer, the static tier).
  An mpv whose command line names `127.0.0.1:<port>` belongs to FastStream's e2e
  suite, not to him; never put such a URL or `\\.\pipe\faststream-mpv` on a test's
  command line.
- **A GPU device loss is reproduced at most once.** `VK_ERROR_DEVICE_LOST` (or a
  black/garbage window) is a reset in the AMD driver; repeating it crashed Windows
  on 2026-10-12 (bugcheck 0x13A), and on 2026-10-04 left the driver failed until a
  restart. After the first one: `Get-PnpDevice -Class Display`, then work from
  logs and files. Ask before any further GPU run.
- **No OS input injection** (`keybd_event`, `SendInput`, ...): tests drive mpv
  through its own `keypress`/`keydown`/`mouse`/`script-message` commands. A real
  Ctrl+Shift once switched the owner's keyboard layout.
- **No system-wide Windows changes** for an mpv wish (a global title-bar size was
  reverted for affecting every app).
- **Public repository.** This repository (`Nawid3333/mpv-config`) is public, and so
  is all of it: every tracked file, commit message, branch name, pull request, issue,
  comment and Actions log (the private `Nawid3333/mpv` it was published from until
  2026-10-21 is archived). Nothing personal may be in any of them: no `C:\Users\<name>`
  or private drive paths (write `%LOCALAPPDATA%` or `~~state`), no real names or
  e-mail addresses, no titles of what he watches (test fixtures use made-up names), no
  private claude.ai links. `.githooks` (switched on per clone: `git config
  core.hooksPath .githooks`) refuses such lines, a non-noreply identity and the words
  in `.git/info/private-words` at each commit, and at each push every commit going
  out, messages, branch and tag names included; CI's privacy job checks every tracked
  file, the new commits and a pull request's branch name on every pull request and push
  to main, with the same list as the `PRIVATE_WORDS` secret (update both). A branch
  pushed without a pull request reaches no CI: there the push guard is all. All of these
  read text only: a binary (LFS included) is not searched - an image or an exe is
  checked by eye. GitHub's own checks run as well: CodeQL (default setup), secret
  scanning with push protection, Dependabot security updates; and the repository runs an
  action only when it is pinned to a full commit SHA (Dependabot moves the pins). Nothing checks a
  pull request's or issue's title, text and comments: write them the same way. Every
  file that records viewing (watch_later/, watch_history.jsonl, stream-resume.json,
  screenshots, downloaded subtitles, yt-dlp cookies, root `*.txt` notes) is gitignored: a new kind of state
  file goes into `.gitignore` AND the static tier's sample list.
- **Helpers.** Side work (reviews, drafts, second opinions) goes to Ollama's
  `deepseek-v4.1-flash:1017-cloud` only (the owner's global instructions, since
  2026-11-27); no Claude subagents unless he asks. Check every answer against the
  code: a helper's finding, and its "no findings" too, is a lead, never a fact.
- **Data, not guesses** (the owner, 2026-10-22). A cause, a fix or "it works" goes
  into a pull request, a commit or a report only once it was measured or run; until
  then it says "not established". Reproduce a bug before testing its fix, and show
  the test red without the fix. Pull requests are merged here only when every check
  is green on the commit being merged (update the branch first if main moved).
- **Comments say why**, not when or who: history belongs in doc/history and git.

## How it fits together

**Docs.** `RECREATE.md` is the fresh-PC runbook (a new clone sets its noreply git
identity and `core.hooksPath` there, step 2); it points here for current
behaviour, so defaults and policy are updated here only. `doc/manual.txt` is a
local copy of mpv's manual: grep it before guessing what an option does. Its first line
names the build it came from; when a merged build changes `doc/manual.pdf` (its SHA-256 in
mpv-build.json), make it again (RECREATE.md section 5).
`doc/scripts.md` holds each script's design and the reasons behind it.

**Layout.** `portable_config/` next to `mpv.exe` (portable mode: `~~/`, `~~state/`,
`~~cache/` all resolve there). `mpv.conf`, `input.conf` (keys, and the right-click
menu from trailing menu comments - uosc reads them), `Scripts/*.lua`,
`script-modules/` (code the scripts load with `dofile`, not scripts themselves: mpv
runs every file and folder in `Scripts/`; `state-file.lua` writes every state file
whole or not at all and keeps a damaged one aside, and a file several windows share (settings.json, upscale.json)
with only what this window changed (`write_changes`); `banner-click.lua` takes a click on
notify.lua's banners only where they are; `ask-where.lua` reads the bar's ask-where switch from settings.json at each use), `script-opts/*.conf`, `shaders/` (only the files the presets use, committed as
their sources published them, except the locally modified `adaptive-sharpen.glsl`).
A new shader goes into `shaders/`, `gpu-toggles.lua` (a preset naming a missing file
drops it with only a warning) and THIRD-PARTY-NOTICES.md's shader table (its source and
SHA-256, which the static tier checks against the file). Never write `//!` inside a
shader, comments included: libplacebo ends the block there.

**The mpv build is pinned, not committed.** `mpv-build.json` names one of
shinchiro's builds (url, sha256, every file's SHA-256), and `ffmpeg_archive` the same
release's `ffmpeg.exe`, the FFmpeg revision mpv's libraries are (CI refuses any other;
scripts run it next to mpv.exe, the suite copies it there too); `installer/install-mpv.ps1`
makes a folder match it, fetching only an archive whose files differ; `updater.bat` (= `installer/update.ps1`) does `git pull`
(or `sync-config.ps1` for a one-click install), install-mpv, `yt-dlp -U`, and
refreshes a FastStream helper the one-click install set up, and one installed by hand for this
mpv when it is older than FastStream's release (on its own Node.js; never a downgrade).
`.github/workflows/mpv-auto-update.yml` offers each new build that passes the suite
as ONE rolling pull request (`mpv-update`); CI has no GPU, so the owner merges it.
Closed unmerged, that build is never offered again (the closed pull request is the
record), only a newer one; `mpv-update-closed.yml` deletes its branch, as a merge does (the two rolling ones of upstream-watch.yml too).
FastStream's CI follows main's pin (its `mpv-updates.yml` reads `tag`, `asset` and `sha256`
here): keep those fields. Issues come only for what needs the owner (a suite failure, a
workflow's own failure), never for a build that is just not offered.
shinchiro builds mpv's newest commit daily: a build of a commit mpv's own CI failed is
never offered, nor reported (one that it still tests waits a day). mpv's macOS jobs do not count, and a
job one of whose runs passed counts as passed (`.github/scripts/upstream-ci.ps1`).
mpv's own files and `yt-dlp.exe` are gitignored; the pre-commit hook refuses them.
`upstream-watch.yml` (weekly) compares what nothing else updates - the linters' pins, uosc,
thumbfast, autoload.lua, the shaders' sources and 7zr.exe, as THIRD-PARTY-NOTICES.md records them - with
upstream's newest: one issue lists what is behind; autoload.lua and 7zr.exe come on a rolling pull
request each (`autoload-update`, `7zip-update`), for the owner to merge.
**Releases**: every push to main whose CI passes (the suite, and both linters when they run)
is released by `auto-release.yml`: tag `vYYYY.MM.DD.N` on the tested commit, GitHub's list of
the pull requests since the last release, the mpv build named. Nothing downloads them (the
one-click install takes main's ZIP).

**One-click install** for other PCs (`install.bat` / `installer/setup.ps1`): into
`%LOCALAPPDATA%\Programs\mpv`, no admin, no git: the config comes as GitHub's ZIP
(`sync-config.ps1`, a manifest of what it wrote, user changes set aside as
`.mine-<time>`), FastStream's helper on a private Node.js, `uninstall.bat`. The helper's
two files run only when they match the release's `native-host.sha256`, node.exe only when
signed by the OpenJS Foundation (`install-faststream.ps1`).
Installer scripts are plain ASCII and run native programs through `Invoke-Native`
(Windows PowerShell 5.1 turns a redirected stderr line into a terminating error).
`install.bat` on its own downloads `setup.ps1` to a folder of its own in `%TEMP%` and runs it with `-File`:
through `-Command` a quoted folder with a space reached it in two pieces and its exit code was lost.

**Opening files** (`mpv-single.exe`, built from `mpv-single.cs` - rebuild and commit both,
the command is in its header; it is LFS and carries its source, which the static tier
compares): `mpv-single-register.bat` points mpv's own file
types (`io.mpv.*`, `mpv.File`, `Applications\mpv.exe`, this folder's mpv only) at it with a
per-user command over them, the old one kept in `mpv-single-was` for the unregister;
`mpv-register.bat`/`mpv-install.bat` write mpv.exe back, so run it again after them (the
one-click setup runs it). A local file goes to the front-most mpv window (not a minimized one) that plays a local
file or nothing - each mpv the launcher starts has its own pipe `mpv-single-<id>` - never to
a stream's window (a FastStream stream from its helper's `faststream-mpv-hls-*` files too); `single-instance.lua` takes it and asks with its banners. Ctrl held, or
`--new-window`: a new mpv, raised (never minimized from its start: mpv's Vulkan output cannot start in a window with
no size and mpv ends the file; a static check refuses `--window-minimized`); files marked and opened
together: one playlist of exactly them, in Explorer's order (Explorer starts a launcher per file; the first collects
them, mpv-single.cs), at most 100 (`MultiSelectModel` Player, which the register script writes; Explorer's own limit
is 15, and past the limit it opens nothing).

**Scripts** (each publishes its state as `user-data/<name>` for the tests):

| Script | Job |
|---|---|
| `speed-presets.lua` | preset keys: same key again = back to the speed before it (per key) |
| `speed-button.lua` | toolbar speed button (badge, click = next step, right-click = menu), the speed banner |
| `remember-speed.lua` | `~~state/speed.json`; videos only; a song/video switch sets that kind's speed; a speed picked while a file loads wins |
| `percent-seek.lua` | number keys: N x 10 %, as a time seek when the buffer holds the spot (mpv's own percent seek reads HLS/MPEG-TS again there), else mpv's percent seek |
| `skip-forward.lua` | x, k, Right, Forward: a skip that would pass the end (or land in its last second) is an exact seek to the end that plays on to it, so the file ends and FastStream's autoplay goes on (mpv's own seek past an HLS end not yet buffered went on from the buffer's end) |
| `pause-flash.lua` | each step into pause flashes uosc's whole UI (`flash-ui`, uosc.conf's `flash_duration`, shared with the volume/speed flashes) |
| `auto-start.lua` | an inherited pause is cleared at file-loaded, except for a quality switch made while paused (`user-data/auto-start/keep-pause`); sub/audio delay back to 0 at unload |
| `gpu-toggles.lua` | the upscale state (Off/Auto/Anime/Movie), quality High/Fast/Auto (measured per GPU, `~~state/upscale.json`), screen override, Movie sharpness, the upscale button and menus |
| `shader-cache/` | background shader warm-up in a hidden second mpv when the cache is stale (`fingerprint.lua`), "Rebuild shaders" |
| `settings.lua` | per-PC settings and their menus (`~~state/settings.json`): buffering, start/stall wait, languages, HDR brightness per screen; the ask-where button in the bar (`button:ask_where`: off, a file or stream that comes while one plays replaces it at once, no banners); the Welcome menu |
| `welcome.lua` | first-start banner, F1 tour |
| `stream-buffer.lua` | per-file buffering of streams the FastStream way (RAM budget, then disk) |
| `stream-resume.lua` | resume FastStream streams by `fs-id` (`~~state/stream-resume.json`, 7 days) |
| `faststream-private.lua` | removes a private window's temp files (helper 29+: `faststream-mpv-hls-p-*`, `faststream-mpv-subs-p-*`) once mpv moved on from the stream, idles or closes; a queued one's (helper 33 marks it `queued-<pid>`) once it left the playlist unplayed and no new window is being opened for it |
| `faststream-episodes.lua` | previous/next episode and autoplay buttons while the helper follows the window; the media key Next (`next`): the queue's first, else the playlist's next, else the next episode only with autoplay on |
| `faststream-offer.lua` | FastStream's offer while a window plays: banners "Play here" / "Add to queue" (when the offer brings its texts and `queue/` runs) / "Play in a new window", smaller than other banners (`faststream-offer`, `faststream-offer-cancel`), the click answered as `faststream-choice` (no click: queue where its banner shows, else none); loads and pauses nothing (the extension loads); marker `user-data/faststream/offer`; the ask-where button off: answered here at once, no banner, and one still up as if left alone |
| `queue/` | what waits behind what plays (`main.lua`): FastStream's "Add to queue" (`add-stream`) and Explorer's (`add-files`), right behind the current entry, put back after a `loadfile replace`; a countdown before each (FastStream's autoplay seconds; Space stops it); the "Up next" card bottom right under the volume slider (`panel.lua`: the queue's first item, else the playlist's next local file; with the UI, in the last 5 s, a peek when something is queued; a frame or cover from a hidden mpv, `picture.lua`; a song's card in music-info's panel; the list on hover: click plays, `open_in_new` plays it in a new window, x removes, Clear, drag reorders); `user-data/queue`, `user-data/faststream/queue` |
| `faststream-hls.lua` | a FastStream stream mpv read as a playlist (ffmpeg could not open its HLS master as a whole; end-file `redirect`, one entry per variant) is put back as one stream under the address sent: the stream again, else its first variant that opens; `user-data/faststream-hls` |
| `faststream-quality.lua` | the one Quality button and menu (uosc's own `stream-quality` is not in the bar): the page's files (`fs-quality=` fragment item, FastStream host 12+; loadfile from the same second, http(s) only; an entry with a `pick` and no url is asked of FastStream, whose page switches to it), else the stream's own variants - mpv makes an HLS master's and YouTube's (ytdl_hook `all_formats`) editions, switched in place as a file-local `edition` (uosc's Editions button hides meanwhile), DASH's tracks (file-local `vid`); one row per height |
| `source-info.lua` | the source button: stream URL, original URL, site page; copy/open |
| `notify.lua` | the only drawer of messages: banners top right (speed: top left) |
| `bottom-bar.lua` | lifts subtitles above the control bar while it shows |
| `video-info.lua`, `music-info.lua` | resolution banner; song title and details panel (with a place for the queue's Up next card) |
| `subtitle-sync.lua` | `t`: the sync timeline (audio loudness + subtitle lines, drag to shift) |
| `subtitle-toggle.lua`, `title-bar.lua` | `c` smart subtitles; black Windows title bar (DWM) |
| `subtitle-cleanup.lua` | at each start, deletes the subtitles uosc downloaded for a stream (`~~/subtitles`, which mpv never loads again) once they are older than a week |
| `track-save/` | the track menus' download icon: one track of what plays, copied as it is to `Downloads\<name>.<video\|audio\|subs>[.<lang>].<ext>` (Matroska; subtitles SRT/ASS/VTT/SUP) for the menus' Load into another video; a stream's playing track from mpv's own buffer once that holds the whole file (`dump-cache`, then ffmpeg takes the track; it waits for mpv's download meanwhile), else ffmpeg.exe `-map 0:<ff-index> -c copy`, else (an mpv-only source, ffmpeg failing, none) a hidden mpv's `--stream-record` for audio and video; one at a time, a queue, a banner with progress (click: stop; "Saved": Explorer) |
| `single-instance.lua` | takes mpv-single.exe's hand-off (`open replace\|append`); while a file plays or loads, each replace gets banners in its turn: "Play here" / "Add to queue" (with `queue/`) / "Play in a new window" (15 s; a new mpv that plays in front: launcher `--new-window`; no click = into the queue where its banner shows, else nothing); the ask-where button off: the replace at once; `new-window` for the queue's list; files marked together keep autoload.lua out of their playlist |
| `uosc/`, `thumbfast.lua`, `autoload.lua` | vendored (uosc 5.13.0, current) |

**uosc local changes**, marked `Local change` in its code, re-applied after every uosc
update - uosc is updated in this repository, never by its own updater, which would
replace the folder and drop them (a static check guards each): managed buttons take a `menu_command`
(right-click); every track in the Subtitles, Audio and Video menus has a "Save to file" action (download icon,
`lib/menus.lua`, track-save); `user-data/uosc/bottom-ui` and `user-data/uosc/ui-scale` are
published; the timeline shows a second (real-time) remaining time only when it
differs and hatches the buffer for streams only, a stream played from FastStream's
helper's playlist files counting as one (faststream-fragment.lua; thumbfast takes it for a
stream too); a timeline click seeks by
keyframe, and one let go on its last pixel seeks exactly to the end and plays on to it
(the file ends, as for skip-forward.lua); `flash-elements` takes a duration (ms) of its own, for the seek keys' timeline;
`lib/intl.lua` reads the UI language from settings.json; `lib/cursor.lua` takes the
pointer back over the window at the same pixel (another window covered it) for no move,
and hides the UI with the pointer resting on it too (`autohide_over_controls`, 3 s; not
while the left button is held or a menu is open); `bin/` keeps only `ziggy-windows.exe` (the
macOS and Linux builds were 11.8 MB of LFS that every install fetched).

**FastStream contract** (the extension and helper live in `Nawid3333/FastStream`):
the helper starts mpv with `--force-window=immediate` and appends URL-fragment
items to the stream URL - `fs-content=anime|movie|native` (native: no upscaler), `fs-id=<16 hex>` (resume key),
`fs-private=1` (a private window's stream: stream-resume keeps nothing, since
2026-10-14; helper 29+ puts its temp files in `-p-` folders, which faststream-private.lua
empties), `fs-page=<encoded page URL>`. Scripts read the LAST whole item of the fragment
(after the first `#`, split on `&`), never a match anywhere in the URL. A stream mpv cannot
open from its address (helper 27: a disguised or keyed HLS stream) plays from playlist files,
`<temp>/faststream-mpv-hls-*/master.m3u8` or `<n>.m3u8`; its tags are in `target.txt` beside
them (the stream as sent), which faststream-fragment.lua reads for such a path
(`target(path)`; stream-buffer.lua asks it, to buffer such a stream as one). The helper
sets `user-data/faststream/connected`, `.../autoplay` and `.../heartbeat` (every
30 s; stale after 90 s), and hears `script-message faststream-next|previous|autoplay|pause` (pause: Space and a click on
the video; FastStream's extension stops an end's autoplay countdown with it, autoplay stays on).
A stream for a window that plays is offered, not loaded, once `user-data/faststream/offer` is 1
(faststream-offer.lua; with the ask-where button off it answers `here` at once, no banner): `script-message faststream-offer <id> <seconds> <here-title> <here-detail>
<window-title> <window-detail> [<queue-title> <queue-detail>]` shows the banners, `faststream-offer-cancel [<id>]`
takes them down, and the answer is the broadcast `faststream-choice <id> here|queue|window|none` (doc/scripts.md).
The queue (`Scripts/queue/`, helper 33+): `user-data/faststream/queue` = {count} says it runs and how many wait (the
extension offers "Add to queue" only then); a `queue` answer comes back as `script-message-to queue add-stream
<target> <options JSON>` from the helper; `user-data/faststream/countdown` is the extension's autoplay seconds, which
the queue counts down too. "Play in a new window" on a queued stream's row (only while `connected` and
`user-data/faststream/opens-queued`): the broadcast `faststream-queue-window <token> <url>`, answered by the extension with
`script-message faststream-queue-window-done <token> ok|failed`. While anything is queued the extension starts no autoplay countdown: the queue's last item's
end goes on with its tab's next episode (the owner, 2026-11-25).
mpv tells no observer when a user-data key is deleted. FastStream sends a YouTube video
as its watch-page URL (`https://www.youtube.com/watch?v=<id>` plus the tags), like a link
pasted into mpv: both go through `ytdl_hook` and `yt-dlp.exe`, which solves YouTube's
challenges with Node.js (mpv.conf `ytdl-raw-options`; Deno is not needed).

**Upscaling.** Auto applies a chain to FastStream content only (`fs-content=`, not `native`);
local files stay off unless Anime or Movie is picked. Anime = Anime4K C+A (Fast:
Anime4K's low-end template). Movie by the real display scale: SSimSuperRes below
2x, FSRCNNX + SSimSuperRes from 2x; both with CfL chroma and adaptive-sharpen on
the OUTPUT hook (Auto strength = scale - 1, 0.5-1.5). Quality Auto times the high
chain once per screen and source size (`vo-passes`) and drops to Fast, then off,
over half a frame. `user-data/gpu-toggles/applied` counts actions (keys, messages, and
each file's `file-loaded` re-evaluation, which the warm-up counts in) - the warm-up waits
on it, so no other automatic re-apply may go through `entry()`. A change to the
warm-up's matrix or shipped cases needs a `WARMUP_VERSION` bump in fingerprint.lua
(that is what triggers a full warm-up). mpv deletes cache objects itself (unread for
24 h, past 128 MiB, whenever a window closes): fewer files than stamped in a folder
still holding half that is not stale (fingerprint.lua `MPV_TRIM_FLOOR`). Accepted: a
chain's first use in a process can make 0-4 frames late (its files parsed on the
render thread); preloading chains at startup was rejected as a visible race.

## Decisions - do not undo without the owner

- **Anime4K stays** the Anime preset (chosen by eye over ArtCNN and CuNNy). No
  faithful 2x CNN for anime, no vf/ONNX upscaler (no temporal consistency, cannot
  follow the speed keys), no frame interpolation.
- **No Vulkan video decoding**: `hwdec=d3d11va-copy,no` everywhere (it lost the
  GPU device on FastStream streams). Rendering stays Vulkan (`gpu-context=winvk,d3d11`;
  D3D11 compiles the big shaders 10-20 s each).
- **Window**: native title bar (`border=yes`, Windows does Snap); a click on the
  video only toggles pause (`window-dragging=no`).
- **No shade over the film around the UI** (the owner, 2026-12-08): no gradient, vignette or
  tile behind the control bar, as in other players; the icons' outline keeps them readable.
- **Seeks are instant keyframe seeks**, without OSD text; numbers jump by percent. Each
  seek key shows the timeline for 2.5 s (the owner, 2026-10-21: a skip has to show where
  it landed; from 2026-09-25 they flashed nothing, to match FastStream). The one exact
  seek: to the end, for a skip past it or a timeline click on its last pixel, which then
  plays on to the end (the owner, 2026-11-03: a skip to the end must start autoplay).
- **`video-sync=audio`**: FreeSync smooths judder, and reaches mpv only in
  fullscreen with an Adrenalin per-app profile set to FreeSync On.
- **target-peak** (HDR brightness) applies to HDR sources only; set globally it dims SDR.
  **target-contrast** stays default: a true-black UI would cost the film's shadows.
- **Two user-facing presets**, Anime and Movie: the cycle stays Off/Auto/Anime/Movie.
- **cache-pause-initial** is on only until a file first plays (settings.lua re-arms
  it in on_load): mpv applies it after every seek, which stalled each seek on a stream.
- **Start and stalls is Adaptive** by default (the owner, 2026-10-14: no fixed wait,
  start as soon as the stream can play through): the start waits at most the old 3 s,
  a stall by the line's speed (at most 10 s). Measured on a throttled line: starting
  at once stalled right after the start on HLS, and a long first wait meant seconds of
  black on a slow line. The fixed choices stay in the menu.
- **The shader warm-up stays**, slimmed (measured 2026-10-05).
- **Builds are offered, never auto-installed**: the owner merges the mpv-update PR.
- **No GPU gate** (the owner, 2026-12-10): the gpu tier runs on events and once a year,
  never as a check a pull request waits for; he merges mpv builds himself, for full control.
- **Opened files: local with local** (the owner, 2026-10-20): a file from Explorer replaces
  what plays in the mpv window used last that plays a local file or nothing; a stream's
  window (FastStream, any URL) is never taken over. The second window is the banner's click
  or Ctrl - no ask-every-time dialog.
- **An offer left alone goes to the queue** (the owner, 2026-11-25), FastStream's and Explorer's
  alike, wherever the "Add to queue" banner shows: what comes while he watches waits behind it,
  and its x in the Up next panel takes an accidental one out. Without the queue: nothing, as before.
- **Every video is asked about, one after another** (the owner, 2026-12-26), FastStream's and Explorer's alike:
  what comes while the banners ask, or while the video before it still loads, waits its turn and gets banners and
  15 seconds of its own. Nothing is replaced or dropped unasked while the switch is on; files opened together stay one.
- **The banners can be switched off** (the owner, 2026-12-08): the route button in the bar; off, a
  file or stream that comes while one plays replaces it at once, in the window it would have been
  offered in (Explorer's files still never take a stream's window). One switch per PC, read at each use.
- **mpv's own keys are off** (`input-default-bindings=no`, the owner, 2026-10-22: only his
  keys, so he knows what each does): input.conf binds every key that works, the basics too
  (`CLOSE_WIN` = the window's X and Alt+F4, Ctrl+w / Ctrl+c, Ctrl+q quits and saves, f/Esc,
  PgUp/PgDn, Ctrl+s, Ctrl+v, media keys); the rest of mpv's is in the right-click menu.
  `Q` stays unbound: Caps Lock + q (his 3x key) arrives as Q. **Bind no key he did not ask
  for** (mpv reads Shift+r and Caps Lock + r both as R: a capital is a Shift key too).

## Testing

`pwsh tests/run-tests.ps1` (static + headless, about a minute here and five on CI,
no window, never touches the live config - it runs copies in
`%TEMP%\mpv-regression`); `-Tier static` (no mpv); `-Tier gpu` (real renderer
fullscreen, only with no mpv open and the owner's go-ahead; it stops at the first
lost GPU device). No pull request waits for it: run it after a GPU driver or Windows
feature update, a new screen or GPU, or a change to the shaders, the chains or the
renderer/hwdec options, and otherwise once a year. `pwsh tests\try-gpu.ps1 -Pr <n>` (no
mpv open) runs it on a pull request's commit and mpv build in a folder of its own and
records the result there, e.g. for an mpv build before the owner merges it. Manual
probes: give the clip no siblings (`autoload.lua` queues them) and back up `speed.json` (remember-speed restores and
rewrites it); judge upscaling on `test-media/`'s clean clips (gitignored), never on
a soft low-bitrate film - one misled a Movie decision once. CI runs static + headless on every
push that changes more than docs (`*.md`, `doc/`; such a run ends green at once), on three
runners at once: `-Tier static`, and `-Shard 1/2` and `2/2`, the headless tests split by
`Get-ShardPlan` from the full list and its measured weights (`$ShardSeconds`), and the
linters skip docs-only changes too; its privacy job runs on every push. `tests/README.md` has the harness rules: `H.expect` for a value an action
changes, `H.sleep` then `H.eq` for one that must not; a new feature gets a test, and
a deliberate break of it must turn it red. Before a Lua change: `stylua --check .`
(pinned version) and lua-language-server in directory mode (`--check .` in a copy
next to `.luarc.json` and `lua-api/`; its single-file mode checks nothing). CI's Lua lint
runs both on every push and pull request (lls pinned with its SHA-256 in lint-lua.yml).

**Validation checklist** (code comments cite these numbers):

1. input.conf parses (the static tier checks it).
2. `script-binding <script>/<name>` reaches only `mp.add_key_binding` handlers;
   `script-message-to <script> <name>` only `mp.register_script_message` ones -
   not interchangeable. A handler that needs the binding's `arg` must be `complex`.
3. A failing `mp.command`/`commandv` returns a value - check it; `pcall` does not
   see the failure.
4. (Historical) a filter string built with a value holding `=`, `:` or `|` needs
   mpv's `%N%` quoting.
5. Every shader a preset names exists in `shaders/` (a missing one is dropped with
   only a warning).
6. An upscale-chain change is measured in the real player: `glsl-shaders` and
   `vo-passes`, and `frame-drop-count`/`vo-delayed-frame-count`/`mistimed-frame-count`
   at 1x and 3x.
6a. Anything that persists is tested in two processes: one sets, a fresh mpv checks.
7. "It did not crash" proves nothing for rendering: look at the frame
   (`screenshot-to-file ... window`, or PrintWindow on the real window).
8. An `hwdec`/`gpu-context` change is verified with a real decoded video, not a
   synthetic lavfi source (hwdec only engages for real decoder input).

## Troubleshooting

- **UI drawn as coloured blocks, a black window, `VK_ERROR_DEVICE_LOST`** (2026-10-12):
  bad compiled shaders cached in BOTH mpv's `portable_config/cache` and AMD's
  per-application cache (`%LOCALAPPDATA%\AMD\VkCache`, files named
  `<app hash><device hash>*.parc`; the app hash is per exe path). They re-poison
  each other: clear both - right-click > Video > Upscale > Rebuild shaders, and
  Adrenalin > Settings > Graphics > Advanced > Reset Shader Cache. The same build
  ran fine from another path; the build was not the cause. The suite's copy
  (`%TEMP%\mpv-regression\root\mpv.exe`) has its own AMD files: a device loss in the
  gpu tier's cold-cache test alone is those gone stale - delete the `.parc` files a
  gpu tier run writes, then run that test once (2026-10-15).
- **An mpv.conf option silently ignored**: `#` starts a comment anywhere, also in a
  value; mpv logs one "Error parsing option" line. The headless `config-load` check
  fails on any warning while loading.
- **Options after a `[profile]` header** belong to that profile: profiles go last.
- **"client removed during hook handling"** (config-load, CI only): mpv's auto_profiles
  registered its hooks and unloaded itself while one was pending. mpv.conf has
  `load-auto-profiles=no`; a `profile-cond=` needs it back at `auto`.
- **Changing any `sub-*`/`osd-*` option** empties libass's caches (the next frame
  re-renders every subtitle): write such options only when the value changes.
- **A batch file that runs an update** must not read past it (cmd reads by byte
  offset; the update can replace the file): one parenthesized block and a label.
- **Keys not working in a FastStream window**: `check-keys.bat` while it is open.
- **The UI shows by itself during a film**: with the cursor still hidden, that was Windows
  handing the pointer back after another window covered it (fixed, `lib/cursor.lua`). If
  the cursor shows too, the mouse itself reported a move: mpv shows the cursor on any move.
- **The UI stays up and never goes**: Tab (`uosc/toggle-ui`) pins it until Tab again (the
  cursor hides, the UI stays); a menu or the sync panel open keeps it by design. A pointer
  resting on the bar hides it after 3 s (uosc.conf `autohide_over_controls`; uosc itself never).
- **Normal, not a problem**: a low GPU load at 1x (the card clocks down); the
  duplicate AMD layer and `VK_LAYER_OBS_HOOK` warnings `vulkaninfo` prints.

## Open items

`TODO.md`: leads not reproduced yet, and looks by hand. A new open item or hand
test goes there; finished work goes to doc/history.
