# Session history: this mpv config repo, December 2026

Continues [`sessions-2026-11.md`](sessions-2026-11.md) (same rules: this is the
engineering log; `AGENTS.md` holds the current state and is read first).

---

## 2026-12-08: the workflows report only what needs the owner

- mpv-auto-update.yml opened an issue, "mpv update failed: <tag>: mpv's own CI failed on its
  commit", for every new build of a commit mpv's own CI had failed (#28, #35, #78, #81, #83).
  The owner: a build that is not offered needs nothing from him - an update reaches him as its
  pull request, and no pull request says enough. Such a build is now skipped and reported
  nowhere (the run's log says why); #82's lookup of closed reports, made for that report alone,
  is gone with it. A build that fails this repository's suite still opens one issue: that one
  needs a fix here, or no build is offered again and the pin ages out of shinchiro's ~30
  releases. tests/lib/report-step.sh runs the decision on mpv's CI from the workflow (red on
  the old one: `REPORT upstream-failed 20261208`).
- stylua-update.yml is gone. Its commit moves `version:` in lint-lua.yml, and GITHUB_TOKEN may
  not push a change to `.github/workflows/*` (upstream-watch.ps1 recorded that for the other
  linters' pins): it would have failed every week from StyLua's next release on. It never
  had to push (StyLua's newest is still the pinned v2.6.0). upstream-watch's weekly issue
  lists stylua with lua-language-server and PSScriptAnalyzer, all three moved by hand.
- Looked at and kept: the suite-failure issue (above); the "workflow failed" issues (never
  opened yet); upstream-watch's issue (the owner's 2026-10-24 wish, it reopens only when
  something new is behind); a release per green push to main (as in his other repositories).
- FastStream's own mpv pin tracked shinchiro's daily builds without this repository's check of
  mpv's CI, and offered 20261208 (FastStream #940, closed). The owner's choice: FastStream's CI
  follows this repository's pin instead (FastStream's mpv-updates.yml reads main's
  `mpv-build.json`), and moves its own pin by itself once its CI passes with it.

## 2026-12-10: the shader warm-up ran at nearly every start

- The owner: the "Compiling shaders" bar came at almost every new mpv, also right after one
  had finished, with nothing changed. Windows' PowerShell log (events 400/403 of host.ps1;
  it starts at 11:49 that day) shows warm-ups starting at 14:20, 14:44 (ended with its
  player), 14:46, 14:47 and 14:49, each for another player window, 14-18 s each, and one
  ending 11:52.
- The cache folder held 1,898 objects, 134,195,372 bytes: 22 KB under the 128 MiB at which
  mpv cleans it itself (vo_gpu_next.c `cache_uninit`, at every VO uninit: objects summed,
  most recently read first; every one past the limit that was unread for 24 h is deleted).
  31 objects of exactly 3 MiB held 93 MiB of it (neither SPIR-V nor a Vulkan pipeline blob,
  which the small objects are; what libplacebo keeps in them was not established), so one new
  object crosses the limit by megabytes.
- Reproduced on the RX 9070 XT with a copy of the folder (access times set 3 days back, one
  fresh 1 MiB object added): a 1.5 s hidden playback with `--gpu-shader-cache-dir` on the
  copy, and mpv's exit removed 59 objects ("Removing ... last used: 259211 seconds ago"),
  1,899 -> 1,853 files. fingerprint.lua took any count below the stamp's as "part of the
  shader cache was deleted" and ran a full warm-up; the few objects each warm-up and player
  add put the folder over the limit again, and the next exit thinned it again. The check was
  made when the cache was about 16 MB (2026-09), far from that limit.
- Now a lower count is a reason only while mpv's objects add up to less than `MPV_TRIM_FLOOR`
  (half of 128 MiB): what mpv's cleanup keeps is more than the limit minus the object that
  crossed it (3 MiB here; a 16 MiB margin, first tried, would have looped again with a larger
  object, deepseek-v4.1-flash's review). A cache cleared or mostly cleared still warms; a few
  objects deleted by hand from a big one compile on first use, as mpv does anyway. The sizes
  are summed only when the count fell (a stat of every object, 88 ms for 1,898 here). Test: shader-cache phase 3/11, a folder filled to 126 MiB with fewer objects
  than stamped -> fresh; without the fix "reasons: files, got warming".
- The Windows 11 26H2 upgrade installed new AMD drivers for both adapters on 2026-12-09 22:27
  (32.0.32029.2010 and 32.0.21045.29003 appear first there in setupapi.dev.log): one full
  warm-up for the driver is by design, and the new driver's pipeline blobs (keyed by its
  pipelineCacheUUID) grew the folder beside the old ones until mpv's cleanup takes those.

## 2026-12-10: no GPU gate on pull requests

- The owner: the pending "GPU tier (local)" check goes; the gpu tier is run on the PC now and
  then, and he merges mpv builds himself, for full control. The record behind it: nine merged
  pull requests carried the check (#4, #17, #32, #33, #45, #47, #66, #67, #85) and the tier
  found no regression in any; its two failures were a dropped frame while another session
  compiled (#17) and clipboard writes refused for 13 s (main, 2026-10-23), both gone on a
  re-run. Five flagged mpv builds waited for it and were closed unmerged (#34, #39, #41, #43,
  #77), which kept the pin at 20261105. The GPU trouble this PC had (2026-10-04, 2026-10-12)
  came from Vulkan decoding and stale cached shaders, found in use; those are fixed decisions
  the static tier keeps checking.
- Gone: gpu-flag.yml, .github/scripts/gpu-flag.ps1 (title tag, label, comment and pending
  status), its call and `statuses: write` in mpv-auto-update.yml, and its static checks. An mpv
  update's text names try-gpu.ps1 as optional. try-gpu.ps1 needs `-Pr` (no label to find one
  by), and a tier that did not run records nothing on the pull request instead of a pending
  status. When to run the tier is in AGENTS.md's Testing: after a GPU driver or Windows
  feature update, a new screen or GPU, a change to the shaders, chains or renderer/hwdec
  options, and otherwise once a year.

## 2026-12-24: a stream read as a playlist (issue #87)

- The report: in long series sessions autoplay sometimes stops, and now and then three stream
  entries show instead of the Quality menu. The second half is reproduced: one variant of an HLS
  master whose first segment does not load makes ffmpeg fail the whole open, and mpv's playlist
  parser then lists the master's variants as entries (three for a master with three).
  A missing or invalid variant playlist does not do it. The first half follows from it by the code: the
  variants' addresses are not the one FastStream sent, and its autoplay only counts an end of that one.
- Not established: that this is what happened in his sessions (no log of mpv's from them), and why a
  segment would fail at a hand-off. The helper's log fits: seven times in three evenings an
  autoplay hand-off was followed within 35 s by a closed mpv and the same kind of stream sent anew.
- faststream-hls.lua puts the stream back (doc/scripts.md). Checked over a local HTTP server too: a
  variant's segment answering 404 (the first variant plays, under the address sent), a master
  without an HLS name (opens whole, both qualities), a healthy one (untouched), one with nothing
  that loads (the banner). mpv's own playlist was up for about 10 ms each time.
- The first version took mpv's entries out by their place in the playlist. CI showed the race with
  the queue, which puts its items back at the same moment: the queued file was taken out instead
  (2 of 12 rounds here). Now one `loadfile replace` does it all.

## 2026-12-24: a review of the whole repository

- 17 findings by reading and the six leads of TODO.md; each fix below had its test red first,
  except where it says so.
- Player: a quality switched inside a stream picks the upscale chain again (it kept the old
  size's until the next file); the Up next list closes after a press let go outside it (it
  stayed open and held uosc's bar up); something queued on an mpv idle with a file that did not
  open plays; a private stream's subtitle files go when it leaves the queue unplayed; c does not
  take "Episode 12"'s subtitles for "Episode 1"; Position > Reset is 100 while the sync panel
  lifts the subtitles; the open Source menu follows a file change; the Source button reaches a
  uosc that starts late; "Play in a new window" says when the launcher is not there.
- Sync panel: an audio read that broke off part-way is read again at the next opening, one that
  never ends is stopped after 120 s, a failed part of 5.1 sound no longer turns the centre
  channel off once it was read, and the analyser gets the stream's demuxer options.
- Shader warm-up: the stamp is read again right before it starts and the lock is made in one
  step (two windows started together ran two); out of time (240 s) counts as interrupted, tried
  again up to three times. The lock and the time limit have no test of their own at run time: both
  need a real warm-up, which compiles shaders on the GPU, and the headless tier has none (the static tier checks that the
  time limit's exit is not recorded as a failure).
- Workflows and tests: auto-release.ps1 took a tag another run had made for its own;
  upstream-watch.ps1 goes by the closed pull request, not by a branch left behind; both git
  hooks see a private word with an umlaut in a file name; a change of THIRD-PARTY-NOTICES.md runs
  the suite; the static guards read every own Lua file, folders too. try-gpu.ps1 records a device
  lost in the warm-up and gpu-warm-cache fails without a result: both by reading, not run.
- CodeRabbit read the pull request: nine of its eleven findings were real and are fixed. The one that
  mattered: a stream put back that then ended in an error (not in a redirect) stopped there, with
  variants left to try. By reading only: the queue putting a second copy of an item in when a
  replace came between two of them (not seen in 24 rounds with the old code), and the screen's size
  compared after another player's warm-up (headless mpv has no screen).

## 2026-12-25: qualities only the page's player can make

- FastStream sends an entry of `fs-quality=` without a url, but with a `pick`, for a quality its page makes a file only
  when its own menu picks it; the Quality menu had no list at all on such sites. faststream-quality.lua asks
  FastStream for it and loads the file it answers with (doc/scripts.md). No change to the helper: its allowlist lets
  `faststream-*` script messages through both ways.
- The script was run under a stand-in `mp` (28 checks: hidden without FastStream, asked, loaded with the fragment and
  the position, refused for `file:` and UNC addresses, late, for another file). The headless test has the same steps
  against a real mpv; it was not run where this was written, CI's run of it is the first.
- CodeRabbit's review (PR #89): a question belongs to the video it was asked over (a late answer is only remembered), an
  address that does not open is forgotten, and the rows follow faststream-episodes.lua's look at the helper instead of
  the bare `connected`.

## 2026-12-26: every video is asked about in turn, and a queued one opens in a new window

- The owner: with the ask-where button on, a video started while the banners still ask, or while mpv is still loading the
  one before, has to get banners of its own. single-instance.lua replaced the offer up with the newer one, and the file
  before was lost; now bursts wait in a list (doc/scripts.md). FastStream's half is in the extension, which sends one
  offer at a time.
- A second file opened while mpv itself starts was asked about before this too. Measured with mpv-single.exe and this
  config, 1.05, 1.1, 1.2, 1.3, 1.5, 1.8 and 2.2 s after the first: offered each time, in the one mpv. mpv's pipe is
  there after about 0.1 s and its slowest answer took 0.24-0.34 s (5 starts, 2 with an empty shader cache), against the
  launcher's 1.5 s. The launcher is unchanged.
- The queue's list got a button that opens a video in a new window. A private window's stream keeps its files until that
  window is up: faststream-private.lua removed them 2 s after the stream left the playlist, and a stream that came back
  could not play.
- Found on the way: without FastStream's setting (a window with local files only) the queue's countdown died with "bad
  argument #2 to 'tonumber'": `mp.get_property_native` returns the error text as a second value, which `tonumber` takes
  for a base. The queue stopped working at the end of the first video. The test had always set the setting.
- CI lost a file in single-instance's switch-off case: a replace that came while the queue was adding two files. The
  first was in and went with the old playlist, the second went into the new one, and the queue took the first for removed
  by the user, as it put its items back only when all were gone. Forced in test-queue.lua with 40 files: 5 were lost.
- The test with real Firefox and mpv missed a click on a new setup: the resolution banner above the three choices went
  while the press was on its way, and they moved up by 80 px. The banners that ask stand above all others now.
- "Play in a new window" that starts nothing (mpv-single.exe gone or blocked) lost the file; it goes to the queue now.
- Two reviews (CodeRabbit twice, Codex twice) found the rest: the old order in the queue whichever window fails first, a
  window that opened after its time was up (the item leaves the queue again), a button only while FastStream's helper is
  alive.

## 2026-12-31: files marked in Explorer are one playlist

- The owner: marking many files and pressing Enter opened "just one". Reproduced with the shell's own default verb on a
  made-up file type, this config and mpv-single.exe: 2, 5 and 8 of a folder of 12 gave a playlist of all 12, playing 2.
  Explorer starts one launcher per file; the first started mpv with its file alone, and autoload.lua added the folder
  before the others came. Past 15 files Explorer offers no verb at all: Enter does nothing.
- Measured: launchers start in the order Explorer hands the files over, but do not run in it. That order starts at the
  focused file and goes around (5 8 2), read off a real Explorer view in a hidden window. The starts are 9-21 ms apart,
  35 ms at most with every core busy (100 files: 0.7-1.1 s in all). `MultiSelectModel` Player raises 15 to 100; 101
  offer no verb again.
- Now the first launcher collects the files, sorts them by start time, turns them back into the window's order where
  their names show it, and opens them in one go. 100 files: one window, all 100. A file alone waits at most 80 ms for
  others.
- The first version once split 100 files into two windows with every core busy: a pause of 150 ms between two starts was
  enough (reproduced, 3 + 3 of 6 files). Now 250 ms count as the end once a second file has come; 8 runs under full load
  gave one window with all 100. A helper's review added: a launcher counts as late against the whole burst, not its
  newest one (100 files take over a second), and a launcher that only holds its window open is not waited for.
- CI's single-instance test failed once: a file taken here that another one replaced while it still loaded held up the
  next offer for the full 2 s. The script now hears that a newer entry starts. The bug is older than this change.
- Not taken: `DelegateExecute`, one COM call with the whole selection and no limit. The call worked once with 16 files,
  but a server that Windows itself started never got it, and then the opening program hangs for up to 2 minutes; why
  was not established.
- autoload.lua also added files to a marked playlist in a window that had played a folder: only ones it had not added
  before (songs beside a video). single-instance.lua switches it off meanwhile (doc/scripts.md).
- CodeRabbit's review of the pull request: "Play in a new window" with a command line near Windows' limit lost the last
  files (98 of 100 came), Ctrl let go while Explorer still starts the files split them and held the first for 10 s, a
  user's own `autoload-disabled` was gone after a selection, and three names prove no Z to A order. Kept: the 30 ms
  autoload.lua gets to hear its option (nothing tells when it has): 40 switches with every core busy, none missed.
- Its second review: with the playing one of two marked files removed, the folder came back, also in a window the
  launcher had just started; the marked files are known by their playlist entries now, not by path and count. And two
  rare ones where nothing opened: another program holding the lock for longer than the collector waits (60 s), and the
  PC's clock set back meanwhile. Both reproduced with test builds (a shorter wait; the time shifted by an hour inside the
  launcher) and a stand-in for mpv.com: three files, none opened before, all three now. Not in the suite.
