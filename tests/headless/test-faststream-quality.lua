-- faststream-quality.lua: the fs-quality= fragment item becomes a published quality
-- list, the managed uosc button shows only for a file with a valid list, the menu opens
-- as a real uosc menu (callback mode, type faststream-quality), activating the playing
-- entry loads nothing, and a switch loads the other entry with the same fragment, the
-- position and the file's request headers - asserted through
-- user-data/faststream-quality/last-load, since no second real file is behind it.
-- Phase variants (below): the stream's own qualities, editions and tracks.
--
-- The stream names are made up here: a stem without '#' (the "URL" each entry names)
-- plus the fragment the native host appends. They are no files on disk: an on_load hook
-- has mpv open the shared ep1 clip under them, so `path` is exactly what a FastStream
-- stream's would be. The stems are relative and hold no slash: mpv writes a local
-- path's slashes as backslashes on Windows (a stream's https:// address it leaves
-- alone), which made the stems in the list differ from `path`. The runner starts mpv
-- with faststream_quality-test_local=yes, so that entries without a scheme (these
-- stems) are taken; outside the tests only http(s) entries are.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')
local utils = require('mp.utils')

-- The fs-quality value as the native host writes it: encodeURIComponent of the JSON,
-- every byte but A-Z a-z 0-9 - _ . ! ~ * ' ( ) percent-encoded.
local function encode(s)
	return (s:gsub("[^%w%-_%.!~%*'%(%)]", function(c)
		return ('%%%02X'):format(c:byte())
	end))
end

local function menu_type()
	return mp.get_property_native('user-data/uosc/menu/type')
end

local function close_menu()
	mp.commandv('script-message-to', 'uosc', 'close-menu')
	H.wait_until(function()
		return menu_type() == nil
	end, 3)
	H.eq('the menu closed again', menu_type(), nil)
end

-- One event, exactly what uosc's callback mode produces for this menu:
-- "script-message-to faststream_quality menu-callback <event json>", with the activated
-- item's value: its url.
local function activate(value)
	mp.commandv(
		'script-message-to',
		'faststream_quality',
		'menu-callback',
		utils.format_json({ type = 'activate', value = value })
	)
end

-- Phase late-uosc: mpv loads no scripts but this one, and uosc only after 2 s, as on a slow
-- start where uosc listens late. The button reached it only by the one retry after 0.5 s.
local function late_uosc()
	local clip = H.media_path('fs-anime/ep1#fs-content=anime&fs-id=a1b2c3d4e5f60718.mkv')
	local name = 'faststream-quality-late#fs-id=t1&fs-quality='
		.. encode(utils.format_json({
			{ label = '1080p', height = 1080, url = 'faststream-quality-late' },
			{ label = '720p', height = 720, url = 'faststream-quality-late_720' },
		}))
	mp.add_hook('on_load', 9, function()
		local opened = mp.get_property('stream-open-filename') or ''
		if opened:find('faststream-quality-late', 1, true) then
			mp.set_property('stream-open-filename', clip)
		end
	end)
	H.check('the stream loads', H.load(name))
	H.expect('its list is read', function()
		local list = mp.get_property_native('user-data/faststream-quality/list')
		return type(list) == 'table' and #list
	end, 2, nil, 3)
	H.eq('no uosc yet: the button is not shown', mp.get_property_native('user-data/faststream-quality/shown'), false)
	H.sleep(2)
	mp.commandv('load-script', mp.command_native({ 'expand-path', '~~/Scripts/uosc' }))
	H.expect('uosc started late: the button reaches it', function()
		return mp.get_property_native('user-data/faststream-quality/shown')
	end, true, nil, 5)
end

-- The rows' labels, highest first, as one string ("360p60,180p"), or nil without a list.
local function labels()
	local list = mp.get_property_native('user-data/faststream-quality/list')
	if type(list) ~= 'table' then
		return nil
	end
	local out = {}
	for _, entry in ipairs(list) do
		out[#out + 1] = entry.label
	end
	return table.concat(out, ',')
end

local function row_value(index)
	local list = mp.get_property_native('user-data/faststream-quality/list') or {}
	return list[index] and list[index].value
end

-- Plays from 5 s on, switches to row `index`, and checks that the picture changed size
-- and the position stayed.
local function switch_keeps_position(what, index, height)
	mp.commandv('seek', '5', 'absolute+exact')
	H.wait_until(function()
		return (mp.get_property_number('time-pos') or 0) >= 5
	end, 8)
	activate(row_value(index))
	H.expect(what .. ': the picture is the other size', function()
		return mp.get_property_number('video-params/h')
	end, height, nil, 8)
	H.expect(what .. ': that row is the current one', function()
		return mp.get_property_native('user-data/faststream-quality/current')
	end, index, nil, 3)
	-- An HLS variant starts over at 0, and the script seeks back once that restart is done.
	-- Until then time-pos can still be the old one: the way back must be over first, or
	-- the seek below lands inside the restart.
	H.expect(what .. ': from the same position, not the start', function()
		return not mp.get_property_native('user-data/faststream-quality/returning')
			and not mp.get_property_native('seeking')
			and (mp.get_property_number('time-pos') or 0) >= 4.5
	end, true, nil, 8)
	-- a seek of the user's after the switch is never taken back for the switch's restart
	mp.commandv('seek', '1', 'absolute+exact')
	H.sleep(1)
	local after = mp.get_property_number('time-pos') or 99
	H.check(what .. ': a seek after the switch stays', after < 4, ('time-pos %.2f'):format(after))
end

-- An HLS switch, and the user seeks while its restart is still pending: mpv starts that
-- seek only once the restart is done, after the script's playback-restart, and the
-- script's way back must not replace it.
local function seek_during_restart_stays(what, index)
	mp.commandv('seek', '5', 'absolute+exact')
	H.wait_until(function()
		return (mp.get_property_number('time-pos') or 0) >= 5
	end, 8)
	activate(row_value(index))
	H.check(
		what .. ': the switch has its way back to go',
		H.wait_until(function()
			return mp.get_property_native('user-data/faststream-quality/returning') == true
		end, 5)
	)
	mp.commandv('seek', '1', 'absolute+exact')
	H.wait_until(function()
		return not mp.get_property_native('user-data/faststream-quality/returning')
			and not mp.get_property_native('seeking')
	end, 8)
	H.sleep(1)
	local after = mp.get_property_number('time-pos') or 99
	H.check(what .. ': a seek during the switch stays', after < 4, ('time-pos %.2f'):format(after))
end

-- Phase variants: the stream's own qualities, no page list. media's variants/ holds one
-- video in two sizes: an HLS master (lavf's variant editions), an EDL whose streams have a
-- program_id each (ytdl_hook's YouTube formats), and v360.ts, added to a 180p clip as a
-- second video track (variants mpv lists as tracks).
local function variants()
	H.check('the HLS master loads', H.load(H.media_path('variants/master.m3u8')))
	H.expect('its variants are the qualities, highest first', labels, '360p60,180p', nil, 3)
	H.eq('they come from its editions', mp.get_property_native('user-data/faststream-quality/source'), 'editions')
	H.eq(
		'the highest bitrate plays (hls-bitrate=max)',
		mp.get_property_native('user-data/faststream-quality/current'),
		1
	)
	H.expect('the button is shown', function()
		return mp.get_property_native('user-data/faststream-quality/shown')
	end, true, nil, 3)
	H.eq(
		'its badge is the playing height (360p60 is cut to it, not to 360p6)',
		(mp.get_property_native('user-data/faststream-quality/button') or {}).badge,
		'360p'
	)
	H.eq("uosc's Editions button hides", mp.get_property_native('user-data/faststream-quality/editions'), true)
	switch_keeps_position('HLS', 2, 180)
	H.expect('the badge follows the switch', function()
		return (mp.get_property_native('user-data/faststream-quality/button') or {}).badge
	end, '180p', nil, 3)
	seek_during_restart_stays('HLS', 1)
	switch_keeps_position('HLS, back to 180p', 2, 180)

	-- the upscaler goes by the picture's size: a switch inside the stream (no file-loaded) picks its chain again
	local function chain()
		return table.concat(mp.get_property_native('glsl-shaders') or {}, ' ')
	end
	local function applied()
		return mp.get_property_number('user-data/gpu-toggles/applied')
	end
	local before = applied()
	mp.commandv('script-message-to', 'gpu_toggles', 'set-screen', '640x360')
	mp.commandv('script-message-to', 'gpu_toggles', 'set-upscale', '3')
	H.expect('180p on a 360-line screen (2x): the Movie chain is FSRCNNX', function()
		return chain():find('FSRCNNX', 1, true) ~= nil
	end, true, nil, 3)
	-- waited for: an action is counted only after its shaders are set
	H.expect('... two actions', applied, before + 2, nil, 3)
	local actions = applied()
	activate(row_value(1))
	H.expect('switched to 360p (1x): FSRCNNX goes', function()
		return mp.get_property_number('video-params/h') == 360 and chain():find('FSRCNNX', 1, true) == nil
	end, true, nil, 8)
	H.expect('... the way back is over', function()
		return mp.get_property_native('user-data/faststream-quality/returning')
	end, false, nil, 5)
	activate(row_value(2))
	H.expect('switched back to 180p: FSRCNNX is back', function()
		return mp.get_property_number('video-params/h') == 180 and chain():find('FSRCNNX', 1, true) ~= nil
	end, true, nil, 8)
	H.eq('... none of it counted as an action (the shader warm-up waits on that count)', applied(), actions)
	mp.commandv('script-message-to', 'gpu_toggles', 'set-upscale', '1')
	mp.commandv('script-message-to', 'gpu_toggles', 'set-screen', 'auto')

	-- the switch was the one file's: the next starts at its own default edition (the first),
	-- not at the index picked here
	H.check('the EDL loads', H.load(H.media_path('variants/two.edl')))
	H.expect("its streams' programs are the qualities", labels, '360p60,180p', nil, 3)
	H.eq('they come from its editions', mp.get_property_native('user-data/faststream-quality/source'), 'editions')
	H.eq('it starts at its own default, not the last pick', mp.get_property_number('current-edition'), 0)
	switch_keeps_position('EDL', 2, 180)

	-- variants as tracks: two video tracks of different sizes, no programs
	H.check('a 180p clip loads', H.load(H.media_path('plain/clip.mkv')))
	H.eq('one size is no choice', labels(), nil)
	H.eq('the button is not shown', mp.get_property_native('user-data/faststream-quality/shown'), false)
	H.eq("uosc's Editions button shows again", mp.get_property_native('user-data/faststream-quality/editions'), false)
	mp.commandv('video-add', H.media_path('variants/v360.ts'), 'auto')
	H.expect('a second size added: its tracks are the qualities', labels, '360p60,180p', nil, 3)
	-- the script writes list, source and current one after another: waited for, not read at
	-- once (CI read both as nil once, between the writes)
	H.expect('they come from its tracks', function()
		return mp.get_property_native('user-data/faststream-quality/source')
	end, 'tracks', nil, 3)
	H.expect("the clip's own track plays", function()
		return mp.get_property_native('user-data/faststream-quality/current')
	end, 2, nil, 3)
	H.eq("uosc's Editions button stays", mp.get_property_native('user-data/faststream-quality/editions'), false)
	switch_keeps_position('tracks', 1, 360)

	-- the menu is the same one, and follows the switch while open
	mp.commandv('script-message-to', 'faststream_quality', 'open-menu')
	H.wait_until(function()
		return menu_type() ~= nil
	end, 3)
	H.eq('open-menu opens the quality menu', menu_type(), 'faststream-quality')
	close_menu()
end

H.run(function()
	if os.getenv('MPV_TEST_PHASE') == 'late-uosc' then
		late_uosc()
		return
	end
	if os.getenv('MPV_TEST_PHASE') == 'variants' then
		variants()
		return
	end
	local clip = H.media_path('fs-anime/ep1#fs-content=anime&fs-id=a1b2c3d4e5f60718.mkv')
	local stem = 'faststream-quality-film'
	-- made-up name (as loaded) -> the clip mpv opens instead; mpv may hand the hook the
	-- name made absolute (it did on the Windows runner), so the end of it is matched
	local mapped = {}
	mp.add_hook('on_load', 9, function()
		local opened = mp.get_property('stream-open-filename') or ''
		for name, real in pairs(mapped) do
			local tail = opened:sub(-(#name + 1))
			if opened == name or tail == '/' .. name or tail == '\\' .. name then
				mp.set_property('stream-open-filename', real)
				return
			end
		end
	end)

	-- How mpv writes a relative name in `path` (made absolute? its slashes?): the list's
	-- entries must name the files that way, as the host's do for a stream's address.
	local probe = stem .. '_probe#fs-id=t0'
	mapped[probe] = clip
	H.check('a probe name loads', H.load(probe))
	local seen = mp.get_property('path') or ''
	local prefix = seen:sub(-#probe) == probe and seen:sub(1, #seen - #probe) or ''
	H.info('mpv writes ' .. probe .. ' as ' .. seen)

	local fragment = '#fs-id=t1&fs-quality='
		.. encode(utils.format_json({
			{ label = '1080p', height = 1080, url = prefix .. stem .. '_1080' },
			{ label = '720p', height = 720, url = prefix .. stem .. '_720' },
		}))
	local main_name = stem .. '_1080' .. fragment
	mapped[main_name] = clip

	H.check('the stream loads', H.load(main_name))

	local list
	H.wait_until(function()
		list = mp.get_property_native('user-data/faststream-quality/list')
		return type(list) == 'table' and #list == 2
	end, 3)
	H.check('the two entries are published', type(list) == 'table' and #list == 2)
	H.eq('entry 1 is the stream itself', list and list[1].url, prefix .. stem .. '_1080')
	H.eq('entry 1 keeps its label', list and list[1].label, '1080p')
	H.eq('the playing entry is the current one', mp.get_property_native('user-data/faststream-quality/current'), 1)
	H.eq("the list is the page's", mp.get_property_native('user-data/faststream-quality/source'), 'page')
	H.expect('the button is shown', function()
		return mp.get_property_native('user-data/faststream-quality/shown')
	end, true, nil, 3)
	H.eq(
		'its badge is the playing quality',
		(mp.get_property_native('user-data/faststream-quality/button') or {}).badge,
		'1080p'
	)

	-- the menu is a real uosc menu with its own type
	mp.commandv('script-message-to', 'faststream_quality', 'open-menu')
	H.wait_until(function()
		return menu_type() ~= nil
	end, 3)
	H.eq('open-menu opens the quality menu', menu_type(), 'faststream-quality')
	close_menu()

	-- the playing entry: nothing loads
	activate(list[1].url)
	H.sleep(0.3)
	H.eq(
		'activating the playing entry loads nothing',
		mp.get_property_native('user-data/faststream-quality/last-load'),
		nil
	)

	-- another one: from where the video is, with the same fragment and the headers
	mp.commandv('seek', '2', 'absolute+exact')
	H.wait_until(function()
		return (mp.get_property_number('time-pos') or 0) >= 1
	end, 8)
	mp.set_property_native('http-header-fields', { 'Referer: https://site.example/watch' })
	activate(list[2].url)
	local last
	H.wait_until(function()
		last = mp.get_property_native('user-data/faststream-quality/last-load')
		return last ~= nil
	end, 3)
	H.eq('the switch keeps the fragment', last and last.url, prefix .. stem .. '_720' .. fragment)
	H.check(
		'the switch starts where the video was',
		last and last.options and tonumber(last.options.start) ~= nil and tonumber(last.options.start) >= 1
	)
	H.eq(
		'the switch carries the request headers',
		last and last.options and last.options['http-header-fields'],
		'Referer: https://site.example/watch'
	)

	-- paused, with a subtitle delay: the other quality loads paused and keeps the delay
	-- (issue #96: auto-start.lua unpaused it, and put the delay back to 0 at the unload)
	H.check('the stream loads again', H.load(main_name))
	local switched = stem .. '_720' .. fragment
	mapped[switched] = clip
	mp.set_property_native('pause', true)
	mp.set_property_number('sub-delay', 0.5)
	-- the button stays up over the switch (it hid at the old file's end and showed again:
	-- two pushes that repaint uosc's whole UI, and a relayout of the bar)
	local hidden = 0
	local function count_hidden(_, shown)
		if shown == false then
			hidden = hidden + 1
		end
	end
	mp.observe_property('user-data/faststream-quality/shown', 'native', count_hidden)
	activate(list[2].url)
	H.wait_until(function()
		local path = mp.get_property('path') or ''
		return path:sub(-#switched) == switched and mp.get_property_native('duration') ~= nil
	end, 8)
	H.sleep(0.5)
	H.eq('the switch loaded the other quality', (mp.get_property('path') or ''):sub(-#switched), switched)
	H.eq('a switch made while paused stays paused', mp.get_property_native('pause'), true)
	H.eq('a switch keeps the subtitle delay', mp.get_property_number('sub-delay'), 0.5)
	H.eq('the keep-pause note is used up', mp.get_property_native('user-data/auto-start/keep-pause'), nil)
	mp.unobserve_property(count_hidden)
	H.eq('the button stayed up over the switch', hidden, 0)
	mp.set_property_number('sub-delay', 0)
	mp.set_property_native('pause', false)

	-- a row of the last file's menu (uosc keeps a callback menu open over a file change,
	-- the next episode after autoplay): a url this file's list does not have does nothing
	local loads_before = utils.format_json(mp.get_property_native('user-data/faststream-quality/last-load'))
	activate('https://cdn.example/another-episode/720.mp4')
	H.sleep(0.3)
	H.eq(
		"a url not in this file's list loads nothing",
		utils.format_json(mp.get_property_native('user-data/faststream-quality/last-load')),
		loads_before
	)

	-- an entry only the page's player can switch to: a choice while FastStream hears what is asked here; it is asked,
	-- and the file it answers with loads like any other entry's
	local paged = stem
		.. '_1080#fs-id=t3&fs-quality='
		.. encode(utils.format_json({
			{ label = '1080p', height = 1080, url = prefix .. stem .. '_1080' },
			{ label = '480p', height = 480, pick = 'ab12-1-1' },
		}))
	mapped[paged] = clip
	H.check('a stream with an entry of the page alone loads', H.load(paged))
	H.eq('without FastStream it is no choice', mp.get_property_native('user-data/faststream-quality/list'), nil)
	mp.set_property_native('user-data/faststream/connected', true)
	H.expect('with FastStream it is one', labels, '1080p,480p', nil, 3)
	local asked_for = nil
	mp.register_script_message('faststream-quality-pick', function(pick)
		asked_for = pick
	end)
	local function last_load()
		return (mp.get_property_native('user-data/faststream-quality/last-load') or {}).url
	end
	local before_pick = last_load()
	for _, refused in ipairs({ '', 'file:///C:/x.mp4' }) do
		asked_for = nil
		activate('pick:ab12-1-1')
		H.expect('FastStream is asked for it', function()
			return asked_for
		end, 'ab12-1-1', nil, 3)
		mp.commandv('script-message', 'faststream-quality-file', 'ab12-1-1', refused)
		H.sleep(0.3)
		H.eq(('an answer of "%s" loads nothing'):format(refused), last_load(), before_pick)
	end
	local paged_480 = stem .. '_480' .. paged:sub(#stem + #'_1080' + 1)
	mapped[paged_480] = clip
	activate('pick:ab12-1-1')
	mp.commandv('script-message', 'faststream-quality-file', 'ab12-1-1', prefix .. stem .. '_480')
	H.expect('its file loads, with the same fragment', last_load, prefix .. paged_480, nil, 3)
	H.expect('it is the current one', function()
		return mp.get_property_native('user-data/faststream-quality/current')
	end, 2, nil, 8)
	mp.set_property_native('user-data/faststream/connected', false)
	H.sleep(0.3)
	H.eq('its file is known: it stays a choice', labels(), '1080p,480p')

	-- no answer (ask_seconds=2 here): said while its video plays, not over the next one
	local function not_switched()
		for _, card in ipairs((mp.get_property_native('user-data/notify') or {}).cards or {}) do
			if card.title == 'Quality not switched' then
				return true
			end
		end
		return false
	end
	mp.set_property_native('user-data/faststream/connected', true)
	local unanswered = paged:gsub('fs%-id=t3', 'fs-id=t4'):gsub('ab12%-1%-1', 'ab12-1-2')
	mapped[unanswered] = clip
	local function pick_unanswered()
		asked_for = nil
		activate('pick:ab12-1-2')
		H.expect('FastStream is asked for that one', function()
			return asked_for
		end, 'ab12-1-2', nil, 3)
	end
	for _, next_file in ipairs({ true, false }) do
		H.check('a stream whose page will not answer loads', H.load(unanswered))
		pick_unanswered()
		if next_file then
			H.check('another file loads meanwhile', H.load(paged))
		end
		H.sleep(2.5)
		H.eq(
			next_file and 'nothing is said over it' or 'with its video still there it is said',
			not_switched(),
			not next_file
		)
	end

	-- an answer after its video went loads nothing over the next one, and is known when that video comes back
	pick_unanswered()
	H.check('another file loads before the answer', H.load(paged))
	local before_late = last_load()
	mp.commandv('script-message', 'faststream-quality-file', 'ab12-1-2', prefix .. stem .. '_gone#t=1')
	H.sleep(0.3)
	H.eq('a late answer loads nothing', last_load(), before_late)
	H.check('its video loads again', H.load(unanswered))
	H.expect('its row has the file, without its fragment', function()
		local row = (mp.get_property_native('user-data/faststream-quality/list') or {})[2]
		return row and row.url
	end, prefix .. stem .. '_gone', nil, 3)
	-- it does not open (no such file): the page is asked again
	activate(prefix .. stem .. '_gone')
	H.expect('mpv tried it', last_load, prefix .. stem .. '_gone' .. unanswered:sub(#stem + #'_1080' + 1), nil, 3)
	H.sleep(0.5)
	H.check('the stream is opened again', H.load(unanswered))
	pick_unanswered()
	asked_for = nil
	activate('pick:ab12-1-2')
	H.sleep(0.3)
	H.eq('picked again while the answer is out, nothing more is asked', asked_for, nil)
	-- the same address opened anew is another viewing: an answer from before loads nothing over it
	H.check('its video is opened anew before the answer', H.load(unanswered))
	local before_reopened = last_load()
	mp.commandv('script-message', 'faststream-quality-file', 'ab12-1-2', prefix .. stem .. '_reopened')
	H.expect('its row has the file', function()
		local row = (mp.get_property_native('user-data/faststream-quality/list') or {})[2]
		return row and row.url
	end, prefix .. stem .. '_reopened', nil, 3)
	H.sleep(0.3)
	H.eq('and it is not loaded', last_load(), before_reopened)
	mp.set_property_native('user-data/faststream/connected', false)

	-- a label a web page wrote in another script: the badge is cut between whole UTF-8
	-- characters (issue #96: a cut by bytes left half of one)
	local wide = stem
		.. '_wide#fs-id=t2&fs-quality='
		.. encode(utils.format_json({
			{ label = '高清 1080P', height = 1080, url = prefix .. stem .. '_wide' },
			{ label = '720p', height = 720, url = prefix .. stem .. '_w720' },
		}))
	mapped[wide] = clip
	H.check('a stream with a wide label loads', H.load(wide))
	H.expect('its badge is cut between whole characters', function()
		return (mp.get_property_native('user-data/faststream-quality/button') or {}).badge
	end, '高清 10', nil, 3)

	-- a bad tag: an entry with another scheme and one without a url are left out, one
	-- entry is no list, the button hides
	local bad_name = stem
		.. '_bad#fs-id=t1&fs-quality='
		.. encode(
			'[{"label":"720p","url":"https://cdn.example/720.mp4"},{"label":"x","url":"file:///C:/x.mp4"},{"label":"1080p"}]'
		)
	mapped[bad_name] = clip
	H.check('the stream with a bad tag loads', H.load(bad_name))
	H.eq('no list for it', mp.get_property_native('user-data/faststream-quality/list'), nil)
	H.eq('the button hides', mp.get_property_native('user-data/faststream-quality/shown'), false)
	H.eq('nothing is current', mp.get_property_native('user-data/faststream-quality/current'), nil)
end)
