-- faststream-private.lua: a private window's temp files go once mpv has moved on from the stream, gone idle or
-- closed, and nothing else does. The runner writes them anew each run under fs-private-files/: private packages
-- (tst101, tst102, tst105: folder faststream-mpv-hls-p-*, fs-private=1 in target.txt; tst106 without a playlist,
-- so it fails to open), an ordinary window's (tst103), a folder named private whose target is not (tst104),
-- private subtitle folders (tst201, tst202, tst205, tst206) and an ordinary window's (tst203). Phase move-on ends
-- with mpv closing on tst102; phase after-quit looks at what that left.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')
local utils = require('mp.utils')

local root = H.media .. '/fs-private-files/'
local SRT = '1 English.srt'

local function exists(rel)
	return utils.file_info(root .. rel) ~= nil
end

local function package_there(dir)
	return exists(dir .. '/0.m3u8') or exists(dir .. '/target.txt')
end

-- The script runs in a thread of its own: each check waits until it has handled what came before.
local function passes()
	return mp.get_property_native('user-data/faststream-private/passes') or 0
end

local function handled(before)
	return H.wait_until(function()
		return passes() > before
	end, 5)
end

-- Loads <rel> (under fs-private-files/, or the media folder's plain clip) with <subtitle> as its sub-files, as
-- the helper hands a stream over, and waits until it plays and the script has handled it.
local function load(rel, subtitle)
	local before = passes()
	local restarted = H.expect_event('playback-restart')
	local path = rel:find('^plain/') and H.media_path(rel) or (root .. rel)
	local options = subtitle and ('sub-files=' .. root .. subtitle) or ''
	mp.commandv('loadfile', path, 'replace', '-1', options)
	return restarted(15) and handled(before)
end

local function external_subtitles()
	local n = 0
	for _, track in ipairs(mp.get_property_native('track-list') or {}) do
		if track.type == 'sub' and track.external then
			n = n + 1
		end
	end
	return n
end

H.run(function()
	if os.getenv('MPV_TEST_PHASE') == 'after-quit' then
		H.eq('mpv closed on a private package: its files are gone', package_there('faststream-mpv-hls-p-tst102'), false)
		H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst202/' .. SRT), false)
		H.eq(
			'one taken out of the queue just before: its subtitles are gone',
			exists('faststream-mpv-subs-p-tst209/' .. SRT),
			false
		)
		H.eq('one still queued then: its package is gone', package_there('faststream-mpv-hls-p-tst108'), false)
		H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst208/' .. SRT), false)
		return
	end

	H.check(
		'a private package loads with its subtitles',
		load('faststream-mpv-hls-p-tst101/0.m3u8', 'faststream-mpv-subs-p-tst201/' .. SRT)
	)
	H.eq('... its subtitle track', external_subtitles(), 1)
	H.eq('while it plays, its files stay', package_there('faststream-mpv-hls-p-tst101'), true)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst201/' .. SRT), true)

	-- a quality switch takes the subtitle files along to the next file
	H.check('the next file with the same subtitles', load('plain/clip.mkv', 'faststream-mpv-subs-p-tst201/' .. SRT))
	H.eq('moved on: the private package is gone', package_there('faststream-mpv-hls-p-tst101'), false)
	H.eq('... the subtitles stay, as the file playing has them', exists('faststream-mpv-subs-p-tst201/' .. SRT), true)
	H.check('a file without them', load('plain/clip.mkv'))
	H.eq('... now the subtitles are gone', exists('faststream-mpv-subs-p-tst201/' .. SRT), false)

	-- an ordinary window's, and a folder named private whose target is not
	H.check(
		"an ordinary window's package",
		load('faststream-mpv-hls-tst103/0.m3u8', 'faststream-mpv-subs-tst203/' .. SRT)
	)
	H.check('a folder named private, its target not', load('faststream-mpv-hls-p-tst104/0.m3u8'))
	H.check('and a local file', load('plain/clip.mkv'))
	H.eq(
		"an ordinary window's package stays",
		exists('faststream-mpv-hls-tst103/0.m3u8') and exists('faststream-mpv-hls-tst103/target.txt'),
		true
	)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-tst203/' .. SRT), true)
	H.eq(
		'the folder named private, its target not, stays',
		exists('faststream-mpv-hls-p-tst104/0.m3u8') and exists('faststream-mpv-hls-p-tst104/target.txt'),
		true
	)

	-- a private package mpv cannot open: its subtitles never become a track, and mpv idles (idle=yes)
	local before = passes()
	mp.commandv(
		'loadfile',
		root .. 'faststream-mpv-hls-p-tst106/0.m3u8',
		'replace',
		'-1',
		'sub-files=' .. root .. 'faststream-mpv-subs-p-tst206/' .. SRT
	)
	H.check('a private package that fails to open', handled(before))
	H.eq('... its files are gone', exists('faststream-mpv-hls-p-tst106/target.txt'), false)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst206/' .. SRT), false)

	-- nothing plays any more
	H.check('a private package', load('faststream-mpv-hls-p-tst105/0.m3u8', 'faststream-mpv-subs-p-tst205/' .. SRT))
	before = passes()
	mp.commandv('stop')
	H.check('stopped', handled(before))
	H.eq('... its files are gone', package_there('faststream-mpv-hls-p-tst105'), false)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst205/' .. SRT), false)

	-- queued behind what plays and taken out again unplayed: its package and its subtitles go
	local function queue_private(package, subtitle)
		mp.commandv(
			'script-message-to',
			'queue',
			'add-stream',
			root .. package .. '/0.m3u8',
			utils.format_json({ ['sub-files'] = root .. subtitle .. '/' .. SRT })
		)
		H.expect('a private stream is queued: ' .. package, function()
			return (mp.get_property_native('user-data/queue') or {}).count
		end, 1, nil, 5)
	end
	H.check('a local file plays', load('plain/clip.mkv'))
	queue_private('faststream-mpv-hls-p-tst107', 'faststream-mpv-subs-p-tst207')
	H.sleep(2.5)
	H.eq('while it waits, its files stay', package_there('faststream-mpv-hls-p-tst107'), true)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst207/' .. SRT), true)
	-- FastStream opens it in a new window from the queue's list: until that is up, it may come back
	mp.set_property_native('user-data/faststream/connected', true)
	mp.set_property_native('user-data/faststream/opens-queued', true)
	local token
	mp.register_script_message('faststream-queue-window', function(given)
		token = given
	end)
	H.sleep(0.3)
	local function to_window()
		token = nil
		local item = mp.get_property_native('user-data/queue').items[1]
		mp.commandv('script-message-to', 'queue', 'open-window', tostring(item.id))
		H.expect('... told to open in a new window', function()
			return token ~= nil
		end, true)
	end
	local function waiting()
		return (mp.get_property_native('user-data/queue') or {}).count
	end
	to_window()
	H.sleep(3)
	H.eq('... its files stay meanwhile', package_there('faststream-mpv-hls-p-tst107'), true)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst207/' .. SRT), true)
	mp.commandv('script-message', 'faststream-queue-window-done', token, 'failed')
	H.expect('... no window: it is back in the queue', waiting, 1)
	H.sleep(2.5)
	H.eq('... with its files', package_there('faststream-mpv-hls-p-tst107'), true)
	H.eq('... and its subtitles', exists('faststream-mpv-subs-p-tst207/' .. SRT), true)
	to_window()
	mp.commandv('script-message', 'faststream-queue-window-done', token, 'ok')
	H.expect('its window opened (with files of its own): its package here is gone', function()
		return package_there('faststream-mpv-hls-p-tst107')
	end, false, nil, 5)
	H.expect('... and its subtitles', function()
		return exists('faststream-mpv-subs-p-tst207/' .. SRT)
	end, false, nil, 5)
	H.eq('... and it is not in the queue', waiting(), 0)

	queue_private('faststream-mpv-hls-p-tst110', 'faststream-mpv-subs-p-tst210')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('taken out unplayed: its package is gone', function()
		return package_there('faststream-mpv-hls-p-tst110')
	end, false, nil, 5)
	H.expect('... and its subtitles', function()
		return exists('faststream-mpv-subs-p-tst210/' .. SRT)
	end, false, nil, 5)

	-- mpv closes while a private package plays: phase after-quit looks
	H.check(
		'the last private package',
		load('faststream-mpv-hls-p-tst102/0.m3u8', 'faststream-mpv-subs-p-tst202/' .. SRT)
	)
	H.eq('... its subtitle track', external_subtitles(), 1)
	-- with one taken out of the queue a moment ago
	queue_private('faststream-mpv-hls-p-tst109', 'faststream-mpv-subs-p-tst209')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... cleared', function()
		return (mp.get_property_native('user-data/queue') or {}).count
	end, 0, nil, 5)
	-- and with another still waiting in the queue
	queue_private('faststream-mpv-hls-p-tst108', 'faststream-mpv-subs-p-tst208')
end)
