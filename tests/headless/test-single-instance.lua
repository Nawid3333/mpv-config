-- single-instance.lua: a file mpv-single.exe hands over while another plays
-- leaves that one playing, and two corner banners ask: play it here, or in a
-- new window that plays (the launcher it would start is published, not
-- run: this test names one that does not exist). No click: nothing changes.
--
-- run-tests.ps1 runs this one on a real OSD surface (--vo=sixel), so notify.lua
-- draws the banners and publishes their boxes, the clicks' targets; the banners
-- stay 4 s here (banner_seconds).
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')

-- mpv.com, which the real one starts, is beside it (the test writes a stand-in)
local CONFIG = mp.command_native({ 'expand-path', '~~/' }):gsub('[/\\]$', '')
local LAUNCHER = CONFIG .. '/no-such-launcher.exe'
local IDS = { here = 'single-instance', queue = 'single-instance-queue', window = 'single-instance-window' }

-- mpv reports a local path with \ (Windows): compare paths that way
local function norm(p)
	return p and (p:gsub('/', '\\'))
end

local function path()
	return norm(mp.get_property('path'))
end

local function state()
	return mp.get_property_native('user-data/single-instance') or {}
end

local function offer()
	return state().offer
end

local function banner(choice)
	for _, card in ipairs((mp.get_property_native('user-data/notify') or {}).cards or {}) do
		if card.id == IDS[choice] then
			return card
		end
	end
end

local function queue_files()
	local names = {}
	for i, item in ipairs((mp.get_property_native('user-data/queue') or {}).items or {}) do
		names[i] = item.title
	end
	return table.concat(names, ' | ')
end

local function gone()
	return banner('here') == nil and banner('queue') == nil and banner('window') == nil
end

local function drawn()
	local here, window = banner('here'), banner('window')
	return here ~= nil and here.box ~= nil and window ~= nil and window.box ~= nil
end

-- files started (start-file), and how many when the last file was handed over: a
-- file that plays on was not loaded again since
local starts, starts_then = 0, 0
mp.register_event('start-file', function()
	starts = starts + 1
end)

local function open(mode, ...)
	starts_then = starts
	mp.commandv('script-message-to', 'single_instance', 'open', mode, LAUNCHER, ...)
end

local function playlist()
	local names = {}
	for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
		names[i] = entry.filename
	end
	return table.concat(names, ' | ')
end

local function spawned()
	return table.concat(state().spawned or {}, ' ')
end

-- a pointer at rest over a spot, then a click there, as a hand does
local function click_at(x, y)
	mp.commandv('mouse', tostring(math.floor(x)), tostring(math.floor(y)))
	H.sleep(0.2)
	H.click(math.floor(x), math.floor(y))
end

-- ... and a double click: its second press comes well within
-- --input-doubleclick-time (300 ms)
local function double_click_at(x, y)
	mp.commandv('mouse', tostring(math.floor(x)), tostring(math.floor(y)))
	H.sleep(0.2)
	for _ = 1, 2 do
		mp.commandv('keydown', 'MBTN_LEFT')
		mp.commandv('keyup', 'MBTN_LEFT')
		H.sleep(0.08)
	end
	H.sleep(0.6)
end

local function middle(choice)
	local box = (banner(choice) or {}).box or { x = 0, y = 0, w = 0, h = 0 }
	return box.x + box.w / 2, box.y + box.h / 2
end

-- what plays moves on: it was not replaced, loaded again, nor paused
local function plays_on(name, file)
	local from = mp.get_property_number('time-pos') or 0
	H.check(
		name,
		H.wait_until(function()
			return path() == norm(file)
				and starts == starts_then
				and (mp.get_property_number('time-pos') or 0) > from + 0.3
		end, 5),
		string.format(
			'%s at %s, %d file(s) started since the hand-off',
			path(),
			tostring(mp.get_property_number('time-pos')),
			starts - starts_then
		)
	)
end

---@param from string|nil nil: an empty file
---@param to string
local function copy(from, to)
	local data = ''
	if from then
		local source = assert(io.open(from, 'rb'))
		data = source:read('*a')
		source:close()
	end
	local target = assert(io.open(to, 'wb'))
	target:write(data)
	target:close()
end

H.run(function()
	copy(nil, CONFIG .. '/mpv.com')
	local clip = H.media_path('plain/clip.mkv')
	local before = H.media_path('second/clip2.mkv')
	local after = H.media_path('long/long.mkv')
	local new = H.media_path('subs/movie.mkv')

	-- what plays: [clip2, clip (here, from 3 s), long]
	mp.commandv('loadfile', before, 'insert-at', '0')
	mp.commandv('loadfile', after, 'append')
	mp.commandv('seek', '3', 'absolute', 'exact')
	-- no other banner above ours (video-info's, from the load): its end would move ours under the pointer
	H.wait_until(function()
		return #((mp.get_property_native('user-data/notify') or {}).cards or {}) == 0
	end, 6)
	local old_list = playlist()

	open('replace', new)
	H.check('a file handed over while another plays: both banners', H.wait_until(drawn, 5))
	H.eq('... the offer names the new file', ((offer() or {}).files or {})[1], new)
	H.eq('... and the one that plays', norm((offer() or {}).old), norm(clip))
	plays_on('the old file plays on meanwhile', clip)
	H.eq('... its playlist as it was', playlist(), old_list)
	H.check('... "Play here" stands above "Play in a new window"', banner('here').box.y < banner('window').box.y)

	-- a click beside the banners is still the video's (input.conf: pause)
	local paused = mp.get_property_native('pause')
	local wx, wy = middle('window')
	click_at(wx - 200, wy + 150)
	H.eq('a click beside the banners pauses or plays, as on the video', mp.get_property_native('pause'), not paused)
	H.check('... and leaves the offer', offer() ~= nil)
	mp.set_property_native('pause', false)

	-- a double click on "Play in a new window", as some hands do: the first click takes the choice
	double_click_at(middle('window'))
	H.expect(
		'"Play in a new window" starts the launcher for a window that plays',
		spawned,
		LAUNCHER .. ' --new-window -- ' .. new
	)
	plays_on('... and the old file plays on here', clip)
	-- (no window opened, as no launcher is there: the file waits in the queue)
	H.expect('... the file is not lost: in the queue', queue_files, 'movie')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... its playlist as it was', playlist, old_list)
	H.eq('... and the double click did not go fullscreen', mp.get_property_native('fullscreen'), false)
	H.check('the offer is done', offer() == nil)
	H.check(
		'... and so are both banners',
		H.wait_until(function()
			return banner('here') == nil and banner('window') == nil
		end, 3)
	)
	click_at(wx, wy)
	H.eq("a click where the banner was is the video's again", mp.get_property_native('pause'), true)
	mp.set_property_native('pause', false)

	-- "Play here": the new file in place of what plays, which plays even when paused before
	open('replace', new)
	H.check('a new offer', H.wait_until(drawn, 5))
	local was = spawned()
	mp.set_property_native('pause', true)
	click_at(middle('here'))
	H.expect('"Play here" plays the new file here', path, norm(new))
	H.eq('... in place of the old playlist', mp.get_property_number('playlist-count'), 1)
	H.expect('... and plays (auto-start.lua)', function()
		return mp.get_property_native('pause')
	end, false)
	H.eq('... and starts no window', spawned(), was)
	H.check('the offer is done', offer() == nil)

	-- a burst while the old file plays: the files opened with the first one go where it goes
	H.load(clip)
	H.sleep(0.5)
	local list = playlist()
	open('replace', new)
	open('append', before)
	H.expect('a file opened together with it joins the offer', function()
		return #((offer() or {}).files or {})
	end, 2)
	H.eq('... not the playlist', playlist(), list)
	open('append', new)
	H.sleep(0.3)
	H.eq('... once', #((offer() or {}).files or {}), 2)
	H.expect('... and the banner says so', function()
		return ((banner('here') or {}).detail or ''):match('and 1 more') ~= nil
	end, true)
	mp.commandv('script-message-to', 'single_instance', 'choose', 'window')
	-- the burst's last file, after the click: the window starts once the burst is in
	mp.commandv('script-message-to', 'single_instance', 'open', 'append', LAUNCHER, after)
	H.expect(
		'the whole burst goes to the new window, a file that came after the click too',
		spawned,
		LAUNCHER .. ' --new-window -- ' .. new .. ' ' .. before .. ' ' .. after,
		nil,
		3
	)
	H.expect('the launcher that is not there: a banner says the window did not open', function()
		for _, c in ipairs((mp.get_property_native('user-data/notify') or {}).cards or {}) do
			if c.id == 'single-instance-failed' then
				return c.title
			end
		end
	end, 'The new window did not open')
	H.expect('... and its files wait in the queue', queue_files, 'movie | clip2 | long')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... none of it in the playlist here', playlist, list)
	plays_on('... and the old file plays on here', clip)

	-- the next hand-off within that second: the window chosen before starts at once, with its own files
	open('replace', new)
	H.check('a new offer', H.wait_until(offer, 2))
	mp.commandv('script-message-to', 'single_instance', 'choose', 'window')
	open('replace', before)
	H.expect(
		'a hand-off right after "Play in a new window" starts that window with its files',
		spawned,
		LAUNCHER .. ' --new-window -- ' .. new,
		nil,
		0.5
	)
	H.check('... and is offered itself', H.wait_until(offer, 2))
	mp.commandv('script-message-to', 'single_instance', 'choose', 'window')
	H.expect('... in a window of its own', spawned, LAUNCHER .. ' --new-window -- ' .. before, nil, 3)
	plays_on('... and the old file plays on here', clip)
	H.expect('... both in the queue, as no window opened', queue_files, 'movie | clip2')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queue_files, '')

	-- Two more opened while the banners ask: each waits its turn and gets banners of its own.
	local function asked()
		return ((offer() or {}).files or {})[1]
	end
	open('replace', new)
	H.check('a new offer', H.wait_until(drawn, 5))
	open('replace', before)
	open('append', after)
	open('replace', before)
	open('replace', after)
	H.expect('two files opened while the banners ask wait, one opened twice only once', function()
		return state().waiting
	end, 2)
	H.eq('... the banners still ask about the first', asked(), new)
	H.eq('... which none of them joined', #offer().files, 1)
	local queue_at = { middle('queue') }
	mp.commandv('mouse', tostring(math.floor(queue_at[1])), tostring(math.floor(queue_at[2])))
	H.sleep(0.2)
	mp.commandv('keydown', 'MBTN_LEFT')
	mp.commandv('keyup', 'MBTN_LEFT')
	H.expect('"Add to queue" for it: the next one is asked about', asked, before)
	H.eq('... with the one opened together with it', offer().files[2], after)
	-- the same button is under the pointer again, now for another file
	mp.commandv('keydown', 'MBTN_LEFT')
	mp.commandv('keyup', 'MBTN_LEFT')
	H.sleep(0.3)
	H.eq('... a double click takes nothing for it', asked(), before)
	H.expect('... its banners are up', drawn, true)
	H.expect('... the queue banner counts the one just added', function()
		return (banner('queue') or {}).detail
	end, 'Plays after the 1 in the queue')
	H.eq('... which is the first', queue_files(), 'movie')
	plays_on('... what plays plays on', clip)
	H.sleep(0.4)
	click_at(middle('here'))
	H.expect('"Play here" for the second: it plays', path, norm(before))
	H.expect('... then the third is asked about', asked, after)
	H.eq('... with what plays now', norm(offer().old), norm(before))
	H.expect('... on its banners', function()
		return (banner('window') or {}).detail
	end, 'clip2.mkv plays on')
	H.eq('... and none waits', state().waiting, 0)
	starts_then = starts
	H.expect('left alone, it goes to the queue behind the first', queue_files, 'movie | long', nil, 8)
	H.check('... with its banners', H.wait_until(gone, 3))
	plays_on('... what plays plays on', before)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.load(clip)

	-- the first of three into a window of its own, the second dropped by nobody: what plays ends meanwhile
	H.wait_until(function()
		return #((mp.get_property_native('user-data/notify') or {}).cards or {}) == 0
	end, 6)
	open('replace', new)
	H.check('a new offer', H.wait_until(drawn, 5))
	open('replace', before)
	open('replace', after)
	mp.commandv('script-message-to', 'single_instance', 'choose', 'window')
	H.expect(
		'"Play in a new window" with others waiting: it starts at once, with its own file',
		spawned,
		LAUNCHER .. ' --new-window -- ' .. new,
		nil,
		0.5
	)
	H.expect('... that is not there: the file goes to the queue', queue_files, 'movie')
	H.expect('... the next one is asked about', asked, before)
	mp.commandv('seek', tostring(mp.get_property_number('duration') - 0.5), 'absolute', 'exact')
	H.expect('what plays ends: it plays here', path, norm(before), nil, 5)
	H.expect('... and the third is asked about', asked, after)
	mp.commandv('script-message-to', 'single_instance', 'choose', 'queue')
	H.expect('... and queued', queue_files, 'movie | long')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queue_files, '')

	-- a launcher that starts, but has no mpv.com beside it, opens nothing and could not say so: Windows' where.exe
	-- stands in for it
	local bare = CONFIG .. '/Scripts/where-as-launcher.exe'
	copy((os.getenv('SystemRoot') or 'C:/Windows') .. '/System32/where.exe', bare)
	mp.commandv('script-message-to', 'single_instance', 'open', 'replace', bare, clip)
	H.check('a hand-off of a launcher without mpv.com: an offer', H.wait_until(offer, 2))
	mp.commandv('script-message-to', 'single_instance', 'choose', 'window')
	H.expect('... no window: the file goes to the queue', queue_files, 'clip', nil, 3)
	os.remove(bare)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queue_files, '')

	-- opened again while it still loads
	open('replace', new)
	mp.commandv('script-message-to', 'single_instance', 'choose', 'here')
	open('replace', new)
	H.expect('a file opened again while it loads plays', path, norm(new))
	H.expect('... once, and none waits', function()
		return state().waiting
	end, 0)
	H.check('... unasked', offer() == nil)
	H.load(before)

	-- one that does not open, with another waiting: that one plays
	open('replace', H.root .. '/no-such-file.mkv')
	H.check('a file that is not there: an offer', H.wait_until(offer, 2))
	open('replace', new)
	mp.commandv('script-message-to', 'single_instance', 'choose', 'here')
	H.expect('... taken here, it fails and the next one plays', path, norm(new), nil, 6)
	H.check('... unasked', offer() == nil)

	-- nothing plays: the first plays, one opened before it does is asked about
	mp.commandv('stop')
	H.expect('mpv idles', function()
		return mp.get_property_native('idle-active')
	end, true, nil, 3)
	open('replace', clip)
	open('replace', new)
	H.expect('on an idle mpv the first plays', path, norm(clip))
	H.expect('... and one opened while it still loads is asked about', asked, new)
	H.eq('... with the first as what plays', norm(offer().old), norm(clip))
	mp.commandv('script-message-to', 'single_instance', 'choose', 'queue')
	H.expect('... and queued', queue_files, 'movie')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.load(clip)

	-- the queue's list opens a file in a new window: the launcher starts it, and the queue hears when that fails
	mp.commandv('script-message-to', 'queue', 'add-files', before, new)
	H.expect('two queued', queue_files, 'clip2 | movie')
	mp.commandv(
		'script-message-to',
		'queue',
		'open-window',
		tostring(mp.get_property_native('user-data/queue').items[1].id)
	)
	H.expect(
		"a queued file in a new window: the last hand-off's launcher starts it",
		spawned,
		LAUNCHER .. ' --new-window -- ' .. before
	)
	H.expect('... which is not there: the file is back in its place', queue_files, 'clip2 | movie')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queue_files, '')
	starts_then = starts
	H.wait_until(function()
		return #((mp.get_property_native('user-data/notify') or {}).cards or {}) == 0
	end, 8)

	-- left alone, the offer goes with its banners and the file goes to the queue (the owner, 2026-11-25: its x in the
	-- queue takes it out again); what plays plays on. The pointer rests on a banner meanwhile.
	local function queue_count()
		return (mp.get_property_native('user-data/queue') or {}).count
	end
	open('replace', new)
	H.check('a new offer', H.wait_until(drawn, 5))
	local hx, hy = middle('here')
	mp.commandv('mouse', tostring(math.floor(hx)), tostring(math.floor(hy)))
	H.check(
		'... gone after banner_seconds',
		H.wait_until(function()
			return offer() == nil and banner('here') == nil and banner('window') == nil
		end, 8)
	)
	H.expect('... and the file left alone is queued', queue_count, 1)
	click_at(hx, hy)
	H.eq("... and a click where it was is the video's again", mp.get_property_native('pause'), true)
	mp.set_property_native('pause', false)
	plays_on('... and the old file plays on', clip)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queue_count, 0)

	-- nothing to lose: the file that plays opened again, a file at its end
	open('replace', clip)
	H.sleep(0.5)
	H.check('the file that plays, opened again: no offer', offer() == nil)
	H.load(before)
	mp.commandv('seek', tostring(mp.get_property_number('duration') - 0.3), 'absolute', 'exact')
	H.check(
		'a file plays out to its end',
		H.wait_until(function()
			return mp.get_property_native('eof-reached') == true
		end, 10)
	)
	open('replace', new)
	H.expect('a file handed over after the end plays at once', path, norm(new))
	H.check('... with no offer', offer() == nil)
	open('append', before)
	H.expect('... and one opened with it is queued', function()
		return mp.get_property_number('playlist-count')
	end, 2)

	-- a file taken here that another one replaces while it still loads: the next hand-off is asked about at once, not
	-- after START_SECONDS
	H.load(new) -- it plays: opened again while it still loads, it would count as opened twice
	local entry = mp.get_property_number('playlist/0/id')
	open('replace', new)
	H.check(
		'the file that plays is taken here again',
		H.wait_until(function()
			return mp.get_property_number('playlist/0/id') ~= entry
		end, 3)
	)
	H.load(before)
	open('replace', new)
	H.check('a file replaced while it loads holds up no offer', H.wait_until(offer, 1))
	mp.commandv('script-message-to', 'single_instance', 'choose', 'none')
	H.expect('... (left alone)', offer, nil)

	-- what plays comes to its end while the banners ask: nothing to lose any more, the offered file plays here
	H.load(before)
	mp.commandv('seek', tostring(mp.get_property_number('duration') - 1.5), 'absolute', 'exact')
	H.sleep(0.2)
	open('replace', new)
	H.check('a file handed over near the end of what plays: an offer', H.wait_until(offer, 2))
	H.expect('... and once that ends, the offered file plays here', path, norm(new), nil, 6)
	H.check('... with the offer done', offer() == nil)

	-- "Add to queue": the offered file waits behind what plays (queue/main.lua); one opened with it joins it
	local function queued()
		return (mp.get_property_native('user-data/queue') or {}).count
	end
	H.load(before)
	mp.commandv('seek', '3', 'absolute', 'exact')
	H.wait_until(function()
		return #((mp.get_property_native('user-data/notify') or {}).cards or {}) == 0
	end, 6)
	open('replace', new)
	H.check(
		'a file handed over while another plays: the queue banner too',
		H.wait_until(function()
			local q = banner('queue')
			return q ~= nil and q.box ~= nil and drawn()
		end, 5)
	)
	H.eq(
		'... with its texts',
		banner('queue').title .. ' | ' .. banner('queue').detail,
		'Add to queue | Plays after clip2.mkv'
	)
	H.check(
		'... between "Play here" and "Play in a new window"',
		banner('here').box.y < banner('queue').box.y and banner('queue').box.y < banner('window').box.y
	)
	click_at(middle('queue'))
	H.expect('"Add to queue" queues the file', queued, 1)
	H.check(
		'... the banners go',
		H.wait_until(function()
			return banner('here') == nil and banner('queue') == nil and banner('window') == nil
		end, 3)
	)
	plays_on('... what plays plays on', before)
	open('append', after)
	H.expect('... a file opened with it joins the queue', queued, 2)
	H.eq('... both right behind what plays', norm(playlist()), norm(before .. ' | ' .. new .. ' | ' .. after))
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queued, 0)

	-- The bar's ask-where button off (settings.lua), switched in another window while an offer is up: the file is read at
	-- each hand-off. The next file handed over while another plays takes its place at once; the offer up goes with its
	-- banners, as for a newer hand-off. One opened with it is queued.
	H.load(after)
	mp.commandv('seek', '3', 'absolute', 'exact')
	H.wait_until(function()
		return #((mp.get_property_native('user-data/notify') or {}).cards or {}) == 0
	end, 6)
	open('replace', before)
	H.check('an offer', H.wait_until(drawn, 5))
	-- and one that waits
	open('replace', clip)
	H.write_setting('ask_where', false)
	open('replace', new)
	H.expect(
		'the ask-where button off: a file handed over while another plays takes its place at once',
		path,
		norm(new)
	)
	H.eq('... the offer up is gone', offer(), nil)
	H.check(
		'... with its banners',
		H.wait_until(function()
			return banner('here') == nil and banner('window') == nil and banner('queue') == nil
		end, 3)
	)
	H.expect('... in place of the old playlist, those not decided yet in the queue behind it', function()
		return norm(playlist())
	end, norm(new .. ' | ' .. before .. ' | ' .. clip))
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (the queue cleared again)', queue_files, '')
	open('append', before)
	H.expect('... one opened with it joins the playlist', function()
		return norm(playlist())
	end, norm(new .. ' | ' .. before))
	H.sleep(0.5)
	H.check(
		'... and no banner shows',
		banner('here') == nil and banner('queue') == nil and banner('window') == nil,
		require('mp.utils').format_json(mp.get_property_native('user-data/notify'))
	)
	-- past the gone offer's time (banner_seconds = 4)
	H.sleep(4)
	H.eq('... and the gone offer queues nothing again later', norm(playlist()), norm(new .. ' | ' .. before))
	-- switched on again with this window's button: settings.lua reads the file first, as the other window left it
	mp.commandv('script-message-to', 'settings', 'toggle-ask-where')
	H.expect('the button here switches it on again', function()
		return H.setting('ask_where')
	end, true)
	H.load(after)
	mp.commandv('seek', '3', 'absolute', 'exact')
	open('replace', new)
	H.check('... and a file handed over while another plays is offered again', H.wait_until(drawn, 5))
	plays_on('... what plays plays on', after)
	mp.commandv('script-message-to', 'settings', 'toggle-ask-where')
	H.expect('the button switches it off while the banners ask: they go', gone, true)
	H.expect('... the file waits in the queue', queue_files, 'movie')
	plays_on('... what plays plays on', after)
end)
