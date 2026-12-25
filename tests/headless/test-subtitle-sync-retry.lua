-- subtitle-sync.lua: an audio read that failed (a stream's hiccup) is read again the next
-- time the panel opens. Kept as failed, its 30 s stayed empty for as long as the file
-- played. A stand-in for the analysing mpv fails its first run and hands every later one
-- to the real mpv.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')

local function state()
	return mp.get_property_native('user-data/subtitle-sync') or {}
end

-- Phase surround: 5.1 sound of 25 s under 40 s of picture, the beeps on the centre channel and a steady tone on the
-- others. The part from 30 s on holds no sound: that is no missing centre channel, so what was read stays the centre's.
local function surround()
	mp.commandv('seek', '24', 'absolute+exact')
	H.sleep(0.3)
	H.key('t')
	H.expect('5.1: the centre channel is read', function()
		return (state().bins or 0) >= 1200
	end, true, nil, 15)
	H.sleep(4)
	H.eq('... its 6 beeps, also after the part without sound', #(state().onsets or {}), 6)
	H.key('t')
end

H.run(function()
	local phase = os.getenv('MPV_TEST_PHASE')
	if phase == 'surround' then
		return surround()
	end
	local tmp = H.root:gsub('/', '\\') -- this run's own folder: two suites at once must not share the files
	local flag = tmp .. '\\subsync-analyser-failed-once'
	local cmd_path = tmp .. '\\subsync-analyser.cmd'
	local args_path = tmp .. '\\subsync-analyser-args.txt'
	os.remove(flag)
	os.remove(args_path)
	local mpv = mp.command_native({ 'expand-path', '~~exe_dir/mpv.exe' })
	local cmd = assert(io.open(cmd_path, 'w'))
	cmd:write('@echo off\r\n')
	-- the first run: nothing at all; half a second of sound and then an error; or no end (a server that stalls)
	local first = '  exit /b 1\r\n'
	if phase == 'partial' then
		first = '  echo frame:0 pts:0 pts_time:0\r\n  echo lavfi.astats.Overall.RMS_level=-20.0\r\n  exit /b 1\r\n'
	elseif phase == 'stalls' then
		first = '  ping -n 14 127.0.0.1 >nul\r\n  exit /b 1\r\n'
		mp.commandv('change-list', 'script-opts', 'append', 'subtitle_sync-analyser_seconds=2')
	end
	cmd:write('if not exist "' .. flag .. '" (\r\n  type nul > "' .. flag .. '"\r\n' .. first .. ')\r\n')
	cmd:write('echo %* > "' .. args_path .. '"\r\n')
	cmd:write('"' .. mpv .. '" %*\r\n')
	cmd:close()
	mp.commandv('change-list', 'script-opts', 'append', 'subtitle_sync-analyser=' .. cmd_path)

	-- as FastStream's helper loads a playlist file of its own: ffmpeg reads it only with these
	mp.set_property('file-local-options/demuxer-lavf-o', 'protocol_whitelist=[file,http]')
	mp.set_property('sid', '1')
	mp.commandv('seek', '5', 'absolute+exact')
	H.sleep(0.3)
	H.key('t')
	H.expect('t opens the panel', function()
		return state().open
	end, true)
	H.expect('the first read fails (the stand-in)', function()
		local f = io.open(flag, 'r')
		if f then
			f:close()
		end
		return f ~= nil
	end, true, nil, 10)
	H.sleep(phase == 'stalls' and 4 or 2)
	if phase == 'stalls' then
		H.eq('... the read without an end was stopped, and counts as failed', state().failures, 1)
	end
	H.eq('... and nothing more is read while the panel stays open', (state().bins or 0) <= 1, true)
	H.key('t')
	H.expect('t closes the panel', function()
		return state().open
	end, false)
	H.key('t')
	H.expect('opened again, the failed part is read again', function()
		return (state().bins or 0) >= 900
	end, true, nil, 15)
	H.eq('... and the audio row finds the 5 beeps', #(state().onsets or {}), 5)
	local log = io.open(args_path, 'r')
	local args = log and log:read('*a') or ''
	if log then
		log:close()
	end
	H.check(
		'the analyser gets the demuxer options the stream plays with',
		args:find('--demuxer-lavf-o-append=protocol_whitelist=file,http', 1, true) ~= nil,
		args:sub(-300)
	)
	H.key('t')
	if (phase or '') == '' then
		-- a sound file beside the video, which plays with a demuxer of its own set (as FastStream's playlist files do)
		os.remove(args_path)
		mp.set_property('file-local-options/demuxer', 'mkv')
		mp.commandv('audio-add', H.media_path('music-tagged/Nova Lane - Paper Lanterns.mp3'), 'select')
		H.expect('the sound file beside the video plays', function()
			return (mp.get_property_native('current-tracks/audio') or {}).external
		end, true, nil, 5)
		H.key('t')
		H.expect('it is read', function()
			local f = io.open(args_path, 'r')
			args = f and f:read('*a') or ''
			if f then
				f:close()
			end
			return args:find('Paper Lanterns.mp3', 1, true) ~= nil and (state().bins or 0) > 0
		end, true, nil, 15)
		H.check("the video's demuxer is not forced on it", not args:find('--demuxer=', 1, true), args:sub(-300))
		H.key('t')
	end
	os.remove(flag)
	os.remove(cmd_path)
	os.remove(args_path)
end)
