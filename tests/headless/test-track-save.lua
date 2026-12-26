-- track-save/main.lua: one track of what plays to a file of its own (uosc's track menus: the download icon). The
-- file (run-tests.ps1, made with ffmpeg) has a video, an English AAC mono 44.1 kHz and a German FLAC stereo 48 kHz
-- audio track and a German SRT track: each saved file is read back with ffmpeg, so a save of the wrong track, of more
-- than one, or with lost times or language turns this red. Also: the menu's download action, the queue, a name
-- taken already, a track that is gone, mpv's recorder when there is no ffmpeg or it fails, and a save stopped.
-- From mpv's buffer (a stream's playing track; buffer_local makes the local file count as one): the same packets as
-- ffmpeg's copy, a wait for a buffer not whole yet, a download instead when it never will be, a stop while waiting,
-- an mp4 whose text subtitles Matroska cannot hold. Over HTTP: a download the server ends early.
local TESTS = debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$')
local H = dofile(TESTS .. 'lib/harness.lua')
local utils = require('mp.utils')

local folder = mp.get_opt('track_save-folder')
local ffmpeg = mp.command_native({ 'expand-path', '~~exe_dir/ffmpeg.exe' })
local box = H.media_path('trackbox/Film #1 Gr\195\188sse.mkv')

local function state()
	return mp.get_property_native('user-data/track-save') or {}
end

local function done()
	return state().done or 0
end

local function files()
	local list = utils.readdir(folder, 'files') or {}
	table.sort(list)
	return list
end

local function opt(key, value)
	mp.commandv('change-list', 'script-opts', 'append', 'track_save-' .. key .. '=' .. value)
end

-- The streams of a file as ffmpeg lists them, and its duration.
local function probe(path)
	local r = mp.command_native({
		name = 'subprocess',
		args = { ffmpeg, '-hide_banner', '-i', path },
		capture_stdout = true,
		capture_stderr = true,
		playback_only = false,
	})
	local out = r and r.stderr or ''
	local list = {}
	for line in out:gmatch('[^\r\n]+') do
		local head, kind, rest = line:match('Stream #%d+:%d+([^:]*): (%a+): (.*)$')
		if kind then
			list[#list + 1] = {
				kind = kind,
				lang = head:match('%((%a+)%)'),
				codec = rest:match('^([%w_]+)'),
				rate = tonumber(rest:match('(%d+) Hz')),
				layout = rest:match('Hz, ([%a%.%d]+)'),
				size = rest:match('(%d+x%d+)'),
			}
		end
	end
	local h, m, s = out:match('Duration: (%d+):(%d+):([%d%.]+)')
	return list, h and (h * 3600 + m * 60 + s) or nil
end

local function read(path)
	local f = io.open(path, 'rb')
	if not f then
		return ''
	end
	local text = f:read('*a')
	f:close()
	return text
end

-- Every packet's MD5 (ffmpeg's framemd5, the data only: not the side data), in file order.
local function packets(path)
	local r = mp.command_native({
		name = 'subprocess',
		args = { ffmpeg, '-v', 'error', '-i', path, '-map', '0', '-c', 'copy', '-f', 'framemd5', '-' },
		capture_stdout = true,
		capture_stderr = true,
		playback_only = false,
	})
	local list = {}
	for line in (r and r.stdout or ''):gmatch('[^\r\n]+') do
		local hash = line:match('^%s*%d+,[^,]*,[^,]*,[^,]*,[^,]*,%s*(%x+)')
		if hash then
			list[#list + 1] = hash
		end
	end
	return list
end

-- mpv's buffer: 'whole' (one stretch, the file's start to its end), 'part' or 'none'
local function buffer_holds()
	local st = mp.get_property_native('demuxer-cache-state') or {}
	if st['bof-cached'] and st['eof-cached'] and #(st['seekable-ranges'] or {}) == 1 then
		return 'whole'
	end
	return st['bof-cached'] and 'part' or 'none'
end

-- the copies of the buffer this mpv left in the temp folder
local function copies_left()
	local pid = tostring(mp.get_property_number('pid') or 0)
	local n = 0
	for _, name in ipairs(utils.readdir(os.getenv('TEMP') or '', 'files') or {}) do
		if name:find('mpv-track-save-' .. pid .. '-', 1, true) and name:find('-buffer.', 1, true) then
			n = n + 1
		end
	end
	return n
end

-- Sends a save, waits for it to end; the outcome (user-data/track-save/last).
local function save(kind, id, timeout)
	local before = done()
	mp.commandv('script-message-to', 'track_save', 'save', kind, tostring(id))
	H.wait_until(function()
		return done() > before
	end, timeout or 20)
	return state().last or {}
end

H.run(function()
	if not utils.file_info(box) then
		H.info('no trackbox file (no ffmpeg where the media was made): the track-save checks are skipped')
		return
	end
	-- a fresh folder: the test's own, emptied (script-opts folder)
	mp.command_native({ name = 'subprocess', args = { 'cmd', '/d', '/c', 'mkdir', folder }, playback_only = false })
	for _, name in ipairs(files()) do
		os.remove(utils.join_path(folder, name))
	end
	H.load(box)
	H.expect('the file is open', function()
		return #(mp.get_property_native('track-list') or {}) >= 4
	end, true)

	-- 1. the menu's download icon: the Audio menu opens on the active track (the German one here), Tab takes its
	-- first action (Save to file), Enter does it. Paused: uosc rebuilds the menu whenever track-list changes, which
	-- playback does (its bitrates), and a rebuild drops the action Tab took.
	mp.set_property('aid', '2')
	mp.set_property_native('pause', true)
	local before = done()
	mp.commandv('script-binding', 'uosc/audio')
	H.wait_until(function()
		return mp.get_property_native('user-data/uosc/menu/type') == 'audio'
	end, 3)
	H.sleep(0.5)
	H.key('tab', 0.3)
	H.key('enter', 0.2)
	H.expect('the Audio menu: Tab, Enter on the German track saves it', function()
		return done() > before
	end, true, nil, 20)
	mp.commandv('script-message-to', 'uosc', 'close-menu')
	local last = state().last or {}
	H.check(
		'... with ffmpeg, as track 2',
		last.ok == true and last.backend == 'ffmpeg' and last.id == 2,
		utils.to_string(last)
	)
	local name = last.file and last.file:match('([^/\\]+)$') or ''
	H.eq('... named after the file, kind and language', name, 'Film #1 Gr\195\188sse.audio.ger.mka')
	local streams, duration = probe(last.file or '')
	H.eq('... one stream in it', #streams, 1)
	local s = streams[1] or {}
	H.check(
		'... the German one: FLAC, 48 kHz, stereo, language kept',
		s.kind == 'Audio' and s.codec == 'flac' and s.rate == 48000 and s.layout == 'stereo' and s.lang == 'ger',
		utils.to_string(s)
	)
	H.eq('... the whole of it (8 s)', duration, 8, 0.3)

	-- 2. the video, the subtitles (their own format, the times as they were)
	last = save('video', 1)
	streams, duration = probe(last.file or '')
	H.check(
		'video 1: one H.264 320x180 stream, 8 s, nothing else',
		last.ok
			and #streams == 1
			and streams[1].kind == 'Video'
			and streams[1].codec == 'h264'
			and streams[1].size == '320x180'
			and math.abs((duration or 0) - 8) < 0.3,
		utils.to_string({ last, streams, duration })
	)
	H.check('... named <name>.video.mkv', (last.file or ''):match('%.video%.mkv$') ~= nil, last.file)
	last = save('sub', 1)
	local srt = read(last.file or '')
	H.check(
		'subtitles 1: an SRT named <name>.subs.ger.srt',
		(last.file or ''):match('%.subs%.ger%.srt$') ~= nil,
		last.file
	)
	H.check(
		'... with its lines at their times',
		srt:find('00:00:01,000 --> 00:00:02,500', 1, true) ~= nil
			and srt:find('Erste Zeile', 1, true) ~= nil
			and srt:find('00:00:03,000 --> 00:00:04,500', 1, true) ~= nil,
		srt
	)

	-- 3. a name taken: the next free one, the first file untouched
	local first = utils.join_path(folder, 'Film #1 Gr\195\188sse.audio.ger.mka')
	local first_size = (utils.file_info(first) or {}).size
	last = save('audio', 2)
	H.check(
		'the same track again: "<name> (2).audio.ger.mka", the first kept',
		(last.file or ''):match('Gr\195\188sse %(2%)%.audio%.ger%.mka$') ~= nil
			and (utils.file_info(first) or {}).size == first_size,
		last.file
	)

	-- 4. the queue: three at once, the same track twice among them - two saves, one after the other
	before = done()
	mp.commandv('script-message-to', 'track_save', 'save', 'audio', '1')
	mp.commandv('script-message-to', 'track_save', 'save', 'audio', '1')
	mp.commandv('script-message-to', 'track_save', 'save', 'video', '1')
	H.wait_until(function()
		return done() >= before + 2
	end, 20)
	H.sleep(1)
	H.eq('the queue: both saved, the twice-sent track once', done() - before, 2)
	streams = probe(utils.join_path(folder, 'Film #1 Gr\195\188sse.audio.eng.mka'))
	H.check(
		'... audio 1 is the English one: AAC, 44.1 kHz, mono',
		#streams == 1
			and streams[1].codec == 'aac'
			and streams[1].rate == 44100
			and streams[1].layout == 'mono'
			and streams[1].lang == 'eng',
		utils.to_string(streams)
	)

	-- 5. a track that is not there: nothing written
	local count = #files()
	last = save('sub', 9)
	H.check(
		'a track that is gone: not saved, said why',
		last.ok == false and (last.error or ''):find('no such track') ~= nil,
		utils.to_string(last)
	)
	H.eq('... and no file', #files(), count)

	-- 6. no ffmpeg: audio and video by mpv's recorder, subtitles not at all
	opt('ffmpeg', 'C:/nonexistent/ffmpeg.exe')
	last = save('audio', 2)
	streams, duration = probe(last.file or '')
	H.check(
		'no ffmpeg: audio 2 recorded by a hidden mpv',
		last.ok and last.backend == 'mpv' and #streams == 1 and streams[1].codec == 'flac' and streams[1].rate == 48000,
		utils.to_string({ last, streams })
	)
	H.eq('... the whole of it', duration, 8, 0.3)
	last = save('sub', 1)
	H.check(
		'... subtitles: not saved, the reason names updater.bat',
		last.ok == false and (last.error or ''):find('updater.bat', 1, true) ~= nil,
		utils.to_string(last)
	)

	-- 7. an ffmpeg that fails (a source it cannot open as mpv did): mpv's recorder takes over
	local cmd = utils.join_path(folder, 'failing-ffmpeg.cmd')
	local f = io.open(cmd, 'wb')
	if f then
		f:write('@if "%~2"=="-version" exit /b 0\r\n@echo no such stream 1>&2\r\n@exit /b 1\r\n')
		f:close()
	end
	opt('ffmpeg', cmd)
	last = save('video', 1)
	H.check(
		'ffmpeg fails: the video is recorded by mpv instead',
		last.ok == true and last.backend == 'mpv',
		utils.to_string(last)
	)
	os.remove(cmd)
	opt('ffmpeg', '')

	-- 8. from mpv's buffer: the tracks that play come from what mpv holds - the same packets as ffmpeg copied from
	-- the file (sections 1 and 2), the language put back; a track that does not play is downloaded
	local ger_by_ffmpeg = packets(utils.join_path(folder, 'Film #1 Gr\195\188sse.audio.ger.mka'))
	local video_by_ffmpeg = packets(utils.join_path(folder, 'Film #1 Gr\195\188sse.video.mkv'))
	local cache_secs = mp.get_property('cache-secs')
	local cache_was = mp.get_property('cache')
	opt('buffer_local', 'yes')
	mp.set_property('cache', 'yes')
	-- the tracks chosen before the file opens: a track switched to while it plays is in mpv's buffer only from then on
	-- (measured: the buffer's one stretch then starts there), never whole
	local function open_box(path)
		mp.set_property('aid', path and '1' or '2')
		mp.set_property('sid', '1')
		H.load(path or box)
		mp.set_property_native('pause', true)
	end
	open_box()
	H.expect("mpv's buffer holds the whole file", buffer_holds, 'whole', nil, 10)
	last = save('audio', 2)
	streams, duration = probe(last.file or '')
	H.check(
		'audio 2 from the buffer: one FLAC 48 kHz stereo stream, its language put back',
		last.ok
			and last.backend == 'buffer'
			and #streams == 1
			and streams[1].codec == 'flac'
			and streams[1].rate == 48000
			and streams[1].lang == 'ger',
		utils.to_string({ last, streams })
	)
	H.eq('... the whole of it', duration, 8, 0.3)
	local got = packets(last.file or '')
	H.check(
		'... the same packets as ffmpeg copied from the file',
		#ger_by_ffmpeg > 300 and table.concat(got, ' ') == table.concat(ger_by_ffmpeg, ' '),
		#got .. ' packets, ffmpeg ' .. #ger_by_ffmpeg
	)
	last = save('video', 1)
	got = packets(last.file or '')
	H.check(
		'video 1 from the buffer: the same packets as ffmpeg copied',
		last.ok
			and last.backend == 'buffer'
			and #got > 100
			and table.concat(got, ' ') == table.concat(video_by_ffmpeg, ' '),
		utils.to_string(last) .. ' ' .. #got .. ' packets, ffmpeg ' .. #video_by_ffmpeg
	)
	last = save('sub', 1)
	srt = read(last.file or '')
	H.check(
		'subtitles 1 from the buffer: an SRT with its lines at their times',
		last.backend == 'buffer'
			and srt:find('00:00:01,000 --> 00:00:02,500', 1, true) ~= nil
			and srt:find('00:00:03,000 --> 00:00:04,500', 1, true) ~= nil,
		utils.to_string(last) .. ' ' .. srt
	)
	last = save('audio', 1)
	H.check(
		'audio 1, which does not play: downloaded by ffmpeg',
		last.ok and last.backend == 'ffmpeg',
		utils.to_string(last)
	)
	mp.set_property('aid', '1')
	H.expect('audio 1 switched to: the buffer no longer holds the whole file', buffer_holds, 'none', nil, 5)
	last = save('audio', 1)
	H.check(
		'... so audio 1, playing now, is downloaded by ffmpeg',
		last.ok and last.backend == 'ffmpeg',
		utils.to_string(last)
	)
	H.eq('... no copy of the buffer left in the temp folder', copies_left(), 0)

	-- 9. a buffer not whole yet (mpv reads 1 s ahead here): the save waits for it and copies it once whole; stopped
	-- while it waits, nothing is written; a buffer mpv stops filling (buffer_idle) is downloaded instead
	opt('buffer_idle', '60')
	mp.set_property('cache-secs', '1')
	open_box()
	H.expect('mpv reads only 1 s ahead', buffer_holds, 'part', nil, 10)
	before = done()
	mp.commandv('script-message-to', 'track_save', 'save', 'audio', '2')
	H.expect('the save waits for the buffer', function()
		return (state().saving or {}).phase or 'none'
	end, 'waiting', nil, 5)
	mp.set_property('cache-secs', cache_secs)
	H.wait_until(function()
		return done() > before
	end, 20)
	last = state().last or {}
	H.check(
		'... and takes the track from it once mpv holds it whole',
		last.ok and last.backend == 'buffer',
		utils.to_string(last)
	)
	mp.set_property('cache-secs', '1')
	open_box()
	H.expect('mpv reads only 1 s ahead again', buffer_holds, 'part', nil, 10)
	count = #files()
	before = done()
	mp.commandv('script-message-to', 'track_save', 'save', 'audio', '2')
	H.expect('a save waits again', function()
		return (state().saving or {}).phase or 'none'
	end, 'waiting', nil, 5)
	mp.commandv('script-message-to', 'track_save', 'cancel')
	H.wait_until(function()
		return done() > before
	end, 5)
	last = state().last or {}
	H.check('... cancel stops it', last.ok == false and last.error == 'stopped', utils.to_string(last))
	H.eq('... nothing written', #files(), count)
	opt('buffer_idle', '1')
	last = save('audio', 2)
	H.check(
		'a buffer mpv stopped filling: downloaded by ffmpeg instead',
		last.ok and last.backend == 'ffmpeg',
		utils.to_string(last)
	)
	-- buffers that will never be whole are not waited for (buffer_idle 60 would make a wait show)
	opt('buffer_idle', '60')
	local function quick_download(label)
		-- a save still waiting from the check before would answer this one's wait
		H.expect(label .. ': no save running before', function()
			return state().saving == nil
		end, true, nil, 2)
		local t0 = mp.get_time()
		last = save('audio', 2, 30)
		H.check(
			label .. ': downloaded by ffmpeg at once',
			last.ok and last.backend == 'ffmpeg' and mp.get_time() - t0 < 10,
			string.format('%s after %.1f s', utils.to_string(last), mp.get_time() - t0)
		)
	end
	mp.commandv('seek', '6', 'absolute')
	H.expect('a seek past the buffer: two stretches', function()
		return #((mp.get_property_native('demuxer-cache-state') or {})['seekable-ranges'] or {})
	end, 2, nil, 5)
	quick_download('... the gap is never filled')
	open_box()
	H.expect('mpv reads only 1 s ahead once more', buffer_holds, 'part', nil, 10)
	mp.set_property_native('user-data/stream-buffer', { storage = 'ram', mode = 'window', reason = 'off' })
	quick_download('stream-buffer.lua keeps only a window')
	mp.set_property_native(
		'user-data/stream-buffer',
		{ storage = 'ram', mode = 'predownload', cap = 1000, downloaded = 500000 }
	)
	quick_download('stream-buffer.lua keeps 1000 bytes, the file is larger')
	mp.set_property('cache-secs', cache_secs)
	opt('buffer_idle', '5')
	open_box()
	H.expect("mpv's buffer holds the whole file again", buffer_holds, 'whole', nil, 10)
	opt('free_space_mb', '0')
	quick_download('no room for the copy in the temp folder')
	opt('free_space_mb', '-1')
	mp.set_property('sid', 'no')
	mp.set_property('sid', '1')
	last = save('sub', 1)
	H.check(
		'subtitles switched on after the start: downloaded by ffmpeg',
		last.ok and last.backend == 'ffmpeg',
		utils.to_string(last)
	)

	-- 10. an mp4 with its text subtitles on: mpv's copy goes into mp4's own container (Matroska cannot hold them)
	local mp4 = utils.join_path(folder, 'textsubs.mp4')
	mp.command_native({
		name = 'subprocess',
		args = {
			ffmpeg,
			'-v',
			'error',
			'-y',
			'-i',
			box,
			'-map',
			'0:v',
			'-map',
			'0:a:0',
			'-map',
			'0:s',
			'-c',
			'copy',
			'-c:s',
			'mov_text',
			mp4,
		},
		playback_only = false,
	})
	open_box(mp4)
	H.expect("mpv's buffer holds the whole mp4", buffer_holds, 'whole', nil, 10)
	H.check(
		'... its text subtitles are on',
		(mp.get_property_native('current-tracks/sub') or {}).codec == 'mov_text',
		mp.get_property('current-tracks/sub/codec')
	)
	last = save('audio', 1)
	H.check('the mp4 audio from the buffer all the same', last.ok and last.backend == 'buffer', utils.to_string(last))
	H.eq('... the whole of it', select(2, probe(last.file or '')), 8, 0.3)
	opt('buffer_local', 'no')
	mp.set_property('aid', 'auto')
	mp.set_property('sid', 'auto')
	mp.set_property('cache', cache_was)
	os.remove(mp4)

	-- 11. a download the server ends early, of a track that does not play: the rest is asked for again; when it never
	-- comes, what came is kept and the save says where it ends (it was "Saved" and nothing more)
	local port_file = utils.join_path(folder, 'port.txt')
	local server = mp.command_native_async({
		name = 'subprocess',
		args = {
			'powershell.exe',
			'-NoProfile',
			'-NonInteractive',
			'-ExecutionPolicy',
			'Bypass',
			'-File',
			TESTS .. 'lib/breaking-server.ps1',
			'-Media',
			box,
			'-PortFile',
			port_file,
		},
		playback_only = false,
	}, function() end)
	H.wait_until(function()
		return read(port_file):match('^%d+$') ~= nil
	end, 20)
	local agent = mp.get_property('user-agent')
	mp.set_property('aid', '2')
	H.load('http://127.0.0.1:' .. read(port_file) .. '/film.mkv')
	mp.set_property_native('pause', true)
	local whole = packets(utils.join_path(folder, 'Film #1 Gr\195\188sse.audio.eng.mka'))
	mp.set_property('user-agent', 'breaks')
	last = save('audio', 1, 30)
	got = packets(last.file or '')
	H.check(
		'a stream that breaks off: the rest is fetched, the same packets as from the file',
		last.ok
			and last.backend == 'ffmpeg'
			and not last.reached
			and #whole > 300
			and table.concat(got) == table.concat(whole),
		utils.to_string(last) .. ' ' .. #got .. ' of ' .. #whole .. ' packets'
	)
	mp.set_property('user-agent', 'gone')
	last = save('audio', 1, 40)
	duration = select(2, probe(last.file or ''))
	H.check(
		'... whose rest never comes: kept, and said where it ends',
		last.ok
			and last.backend == 'ffmpeg'
			and duration
			and duration < 6
			and math.abs((last.reached or 0) - duration) < 0.5,
		utils.to_string(last) .. ', the file ends at ' .. tostring(duration)
	)
	mp.set_property('user-agent', agent)
	mp.set_property('aid', 'auto')
	mp.abort_async_command(server)

	-- 12. stopped: an endless source (only mpv opens av://) - the save runs until stopped, its partial file goes
	H.load('av://lavfi:sine=frequency=440,arealtime')
	before = done()
	mp.commandv('script-message-to', 'track_save', 'save', 'audio', '1')
	H.expect('an endless stream: the save runs, by mpv', function()
		local saving = state().saving
		return saving ~= nil and saving.backend == 'mpv' and saving.file ~= nil
	end, true, nil, 10)
	H.sleep(1.5)
	mp.commandv('script-message-to', 'track_save', 'cancel')
	H.wait_until(function()
		return done() > before
	end, 10)
	last = state().last or {}
	H.check('... cancel stops it', last.ok == false and last.error == 'stopped', utils.to_string(last))
	H.expect('... and no partial file is left', function()
		for _, file in ipairs(files()) do
			if file:find('.part.', 1, true) then
				return file
			end
		end
		return 'none'
	end, 'none', nil, 5)
end)
