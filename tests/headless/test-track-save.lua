-- track-save/main.lua: one track of what plays to a file of its own (uosc's track menus: the download icon). The
-- file (run-tests.ps1, made with ffmpeg) has a video, an English AAC mono 44.1 kHz and a German FLAC stereo 48 kHz
-- audio track and a German SRT track: each saved file is read back with ffmpeg, so a save of the wrong track, of more
-- than one, or with lost times or language turns this red. Also: the menu's download action, the queue, a name
-- taken already, a track that is gone, mpv's recorder when there is no ffmpeg or it fails, and a save stopped.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')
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

	-- 8. stopped: an endless source (only mpv opens av://) - the save runs until stopped, its partial file goes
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
