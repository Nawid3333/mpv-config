-- queue/: what plays next, queued from Explorer (single-instance.lua) or by FastStream (the helper's add-stream). The
-- queue waits right behind the entry that plays, survives a replace of it, counts down at its end like FastStream's
-- autoplay (Space stops it), and the panel bottom right lists it: hover, click, drag, new window, x, Clear.
--
-- run-tests.ps1 runs this one on a real OSD surface (--vo=sixel): the panel draws and publishes its boxes, the
-- clicks' targets.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')
local utils = require('mp.utils')

local function clip(color, seconds)
	return string.format('av://lavfi:color=c=%s:s=960x540:r=24:d=%d', color, seconds)
end

local function title_of(url)
	return url:match('[^/\\]+$')
end

local function queue()
	return mp.get_property_native('user-data/queue') or {}
end

local function count()
	return queue().count
end

local function titles()
	local list = {}
	for i, item in ipairs(queue().items or {}) do
		list[i] = item.title
	end
	return table.concat(list, ' | ')
end

local function panel()
	return mp.get_property_native('user-data/queue-panel') or {}
end

local function playlist()
	local list = {}
	for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
		list[i] = entry.filename
	end
	return table.concat(list, ' | ')
end

local function card(id)
	for _, c in ipairs((mp.get_property_native('user-data/notify') or {}).cards or {}) do
		if c.id == id then
			return c
		end
	end
end

local function hit(what, id)
	for _, h in ipairs(panel().hits or {}) do
		if h.what == what and (id == nil or h.id == id) then
			return h
		end
	end
end

local function middle(h)
	return math.floor(h.x + h.w / 2), math.floor(h.y + h.h / 2)
end

local function point(x, y)
	mp.commandv('mouse', tostring(x), tostring(y))
	H.sleep(0.25)
end

local function id_of(title)
	for _, item in ipairs(queue().items or {}) do
		if item.title == title then
			return item.id
		end
	end
end

H.run(function()
	local first = mp.get_property('path')
	local A, B, C = clip('red', 30), clip('green', 30), clip('yellow', 30)

	H.eq(
		'FastStream can see that this mpv queues: user-data/faststream/queue',
		mp.get_property_number('user-data/faststream/queue/count'),
		0
	)
	H.eq('nothing queued at the start', count(), 0)
	H.eq("keep-open is the user's", mp.get_property('keep-open'), 'yes')
	H.eq('no panel without a queue', panel().shown, false)

	-- files from Explorer ("Add to queue" in single-instance.lua)
	mp.commandv('script-message-to', 'queue', 'add-files', A, B)
	H.expect('two files queued', count, 2)
	H.eq('... right behind what plays, in their order', playlist(), first .. ' | ' .. A .. ' | ' .. B)
	H.eq('... what plays plays on', mp.get_property('path'), first)
	H.eq('... FastStream sees the count', mp.get_property_number('user-data/faststream/queue/count'), 2)
	H.eq('... mpv now stops at the end, for the countdown', mp.get_property('keep-open'), 'always')
	H.check(
		'... the panel shows for a moment',
		H.wait_until(function()
			return panel().shown == true
		end, 3)
	)
	H.eq('... the last one added is marked', queue().added, id_of(title_of(B)))

	mp.commandv('script-message-to', 'queue', 'add-files', A)
	H.sleep(0.5)
	H.eq('a file already queued is not queued twice', count(), 2)

	-- a stream as FastStream's helper hands it over: its per-file options, the title among them
	local options = utils.format_json({ ['force-media-title'] = 'Sky Harbor – Episode 7', ['start'] = '1' })
	mp.commandv('script-message-to', 'queue', 'add-stream', C, options)
	H.expect('a stream from the helper is queued', count, 3)
	H.eq(
		'... with the title from its options',
		titles(),
		title_of(A) .. ' | ' .. title_of(B) .. ' | Sky Harbor – Episode 7'
	)

	-- a replace of what plays (Play here, the next episode, a file dropped in) keeps the queue behind the new entry
	local D = clip('blue', 120)
	H.load(D)
	H.expect('a replace of what plays keeps the queue behind it', playlist, D .. ' | ' .. A .. ' | ' .. B .. ' | ' .. C)
	H.eq('... all three still queued, in their order', count(), 3)
	H.eq('... still stopping at the end', mp.get_property('keep-open'), 'always')

	-- an entry someone else puts behind what plays (autoload's folder files) goes behind the queue
	local X = clip('gray', 5)
	mp.commandv('loadfile', X, 'insert-next')
	H.expect(
		'an entry put behind what plays goes behind the queue',
		playlist,
		D .. ' | ' .. A .. ' | ' .. B .. ' | ' .. C .. ' | ' .. X
	)
	H.eq('... and is not queued', count(), 3)

	mp.commandv('script-message-to', 'queue', 'move', tostring(id_of(title_of(B))), '1')
	H.expect(
		'a moved item takes its place',
		titles,
		title_of(B) .. ' | ' .. title_of(A) .. ' | Sky Harbor – Episode 7'
	)
	H.eq('... in the playlist too', playlist(), D .. ' | ' .. B .. ' | ' .. A .. ' | ' .. C .. ' | ' .. X)

	mp.commandv('script-message-to', 'queue', 'remove', tostring(id_of(title_of(A))))
	H.expect('a removed item leaves the queue', titles, title_of(B) .. ' | Sky Harbor – Episode 7')
	H.eq('... and the playlist', playlist(), D .. ' | ' .. B .. ' | ' .. C .. ' | ' .. X)

	-- the countdown, with the seconds FastStream's autoplay counts down (its helper sets them)
	mp.set_property_native('user-data/faststream/countdown', 2)
	mp.commandv('seek', '119', 'absolute')
	H.check(
		'at the end of what plays the countdown starts',
		H.wait_until(function()
			return queue().countdown ~= nil
		end, 6)
	)
	H.eq("... with FastStream's seconds", (queue().countdown or {}).seconds, 2)
	H.eq('... what plays stays at its end meanwhile', mp.get_property('path'), D)
	H.check(
		'... a banner counts down',
		H.wait_until(function()
			local c = card('queue')
			return c ~= nil and c.title:match('^Up next in %d s$') ~= nil and c.progress ~= nil
		end, 2)
	)
	H.check(
		'... the panel shows it',
		H.wait_until(function()
			return panel().shown == true
		end, 2)
	)
	H.expect('... then the next one plays', function()
		return mp.get_property('path')
	end, B, nil, 6)
	H.eq('... it left the queue', titles(), 'Sky Harbor – Episode 7')
	H.check(
		'... its banner goes',
		H.wait_until(function()
			return card('queue') == nil
		end, 2)
	)

	-- Space (and a click on the video) send faststream-pause with the pause: the countdown stops, nothing plays on.
	-- A seek while the file still loads is lost: it plays first.
	H.check(
		'... and plays',
		H.wait_until(function()
			return mp.get_property_native('playback-time') ~= nil and mp.get_property_native('seeking') == false
		end, 5)
	)
	mp.commandv('seek', '29', 'absolute')
	H.check(
		'at the next end the countdown starts again',
		H.wait_until(function()
			return queue().countdown ~= nil
		end, 6)
	)
	mp.commandv('script-message', 'faststream-pause')
	H.expect('Space stops it', function()
		return queue().countdown == nil
	end, true)
	H.check(
		'... its banner says so',
		H.wait_until(function()
			local c = card('queue')
			return c ~= nil and c.title == 'Up next stopped'
		end, 2)
	)
	H.sleep(3)
	H.eq('... and nothing plays on', mp.get_property('path'), B)
	H.eq('... the item still waits', count(), 1)

	-- the panel: the pointer on the card opens the list; a click on a row plays it now
	mp.commandv('script-message-to', 'queue', 'add-files', A)
	H.expect('one more queued', count, 2)
	H.check(
		'the panel peeks after it',
		H.wait_until(function()
			return panel().shown == true and hit('card') ~= nil
		end, 3)
	)
	point(middle(hit('card')))
	H.expect('the pointer on the card opens the list', function()
		return panel().expanded
	end, true)
	H.check(
		'... a row for each item',
		hit('row', id_of('Sky Harbor – Episode 7')) ~= nil and hit('row', id_of(title_of(A))) ~= nil
	)
	H.expect('... uosc keeps its bar up meanwhile', function()
		return (mp.get_property_native('user-data/uosc/bottom-ui') or {}).visibility
	end, 1, nil, 3)

	-- a drag moves an item: the second row up over the first
	local first_row = hit('row', id_of('Sky Harbor – Episode 7'))
	local second_row = hit('row', id_of(title_of(A)))
	local sx, sy = middle(second_row)
	point(sx, sy)
	mp.commandv('keydown', 'MBTN_LEFT')
	H.sleep(0.1)
	for step = 1, 4 do
		mp.commandv('mouse', tostring(sx), tostring(math.floor(sy - step * first_row.h / 4)))
		H.sleep(0.08)
	end
	mp.commandv('keyup', 'MBTN_LEFT')
	H.expect('a drag moves the row', titles, title_of(A) .. ' | Sky Harbor – Episode 7')
	H.eq('... nothing played or paused by it', mp.get_property('path'), B)
	H.sleep(0.4)

	-- the hovered row's x removes it
	local row = hit('row', id_of(title_of(A)))
	point(middle(row))
	H.check(
		'the hovered row shows its x',
		H.wait_until(function()
			return hit('remove', id_of(title_of(A))) ~= nil
		end, 2)
	)
	H.click(middle(hit('remove', id_of(title_of(A)))))
	H.expect('a click on the x removes it', titles, 'Sky Harbor – Episode 7')
	H.eq('... and plays nothing', mp.get_property('path'), B)

	-- a click on a row plays it now; the others wait behind it
	mp.commandv('script-message-to', 'queue', 'add-files', A)
	H.expect('again two', count, 2)
	H.check(
		'the list is still open under the pointer',
		H.wait_until(function()
			return hit('row', id_of(title_of(A))) ~= nil
		end, 3)
	)
	H.click(middle(hit('row', id_of(title_of(A)))))
	H.expect('a click on a row plays it now', function()
		return mp.get_property('path')
	end, A, nil, 5)
	H.eq('... the other waits behind it', titles(), 'Sky Harbor – Episode 7')
	H.eq('... right behind it', playlist(), D .. ' | ' .. B .. ' | ' .. A .. ' | ' .. C .. ' | ' .. X)

	-- Clear empties the queue, and mpv is back on the user's keep-open
	H.check(
		'Clear is there',
		H.wait_until(function()
			return panel().expanded == true and hit('clear') ~= nil
		end, 3)
	)
	H.click(middle(hit('clear')))
	H.expect('Clear empties the queue', count, 0)
	H.eq('... and the playlist of it', playlist(), D .. ' | ' .. B .. ' | ' .. A .. ' | ' .. X)
	H.eq("... keep-open is the user's again", mp.get_property('keep-open'), 'yes')
	H.expect('... the panel goes', function()
		return panel().shown
	end, false)
	H.eq('... what plays plays on', mp.get_property('path'), A)

	-- a click thought better of: pressed on a row's x, the pointer slid out of the list, held there, let go. The list
	-- closes and uosc's bar goes, as after any other leaving; it stayed open over the film
	mp.commandv('script-message-to', 'queue', 'add-files', C)
	H.check(
		'one queued for a cancelled click: the panel peeks',
		H.wait_until(function()
			return panel().shown == true and hit('card') ~= nil
		end, 3)
	)
	point(middle(hit('card')))
	H.expect('... its list opens', function()
		return panel().expanded
	end, true)
	point(middle(hit('row', id_of(title_of(C)))))
	H.check(
		'... the row shows its x',
		H.wait_until(function()
			return hit('remove', id_of(title_of(C))) ~= nil
		end, 2)
	)
	point(middle(hit('remove', id_of(title_of(C)))))
	mp.commandv('keydown', 'MBTN_LEFT')
	H.sleep(0.1)
	point(200, 150)
	H.sleep(0.7)
	mp.commandv('keyup', 'MBTN_LEFT')
	H.expect('a press let go outside the list: the list closes', function()
		return panel().expanded
	end, false, nil, 3)
	H.eq('... and removes nothing', titles(), title_of(C))
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... cleared', count, 0)

	-- the keep-open the queue replaced comes back, not the global one: FastStream's helper holds a stream at its end
	-- for autoplay with a file-local keep-open of its own
	mp.set_property('file-local-options/keep-open', 'no')
	mp.commandv('script-message-to', 'queue', 'add-files', C)
	H.expect('a file queued again', count, 1)
	H.eq('... mpv stops at the end, for the countdown', mp.get_property('keep-open'), 'always')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... and cleared', count, 0)
	H.eq('... the keep-open it replaced is back', mp.get_property('keep-open'), 'no')
	mp.set_property('file-local-options/keep-open', 'yes')

	-- a click where the panel was is the video's again (pause)
	local pause = mp.get_property_native('pause')
	H.click(sx, sy)
	H.eq("a click where the panel was is the video's", mp.get_property_native('pause'), not pause)

	-- the countdown follows the queue while mpv stands at the end: the first one queued at an end mpv already stands at
	-- (held there by FastStream's helper, say), the first one moved, the one counted down to removed
	mp.set_property_native('pause', false)
	mp.set_property('file-local-options/keep-open', 'always')
	mp.set_property_native('user-data/faststream/countdown', 5)
	mp.commandv('seek', '29', 'absolute')
	H.expect('mpv stands at the end, nothing queued', function()
		return mp.get_property_native('eof-reached')
	end, true, nil, 6)
	H.eq('... no countdown', queue().countdown, nil)
	mp.commandv('script-message-to', 'queue', 'add-files', B, C)
	H.expect('two queued at that end', count, 2)
	local b_id, c_id = id_of(title_of(B)), id_of(title_of(C))
	H.expect('... the countdown starts, for the first', function()
		return (queue().countdown or {}).id
	end, b_id, nil, 3)
	mp.commandv('script-message-to', 'queue', 'move', tostring(c_id), '1')
	H.expect('the other moved first: the countdown goes on for it', function()
		return (queue().countdown or {}).id
	end, c_id, nil, 3)
	mp.commandv('script-message-to', 'queue', 'remove', tostring(c_id))
	H.expect('it removed: the countdown goes on for the next', function()
		return (queue().countdown or {}).id
	end, b_id, nil, 3)
	H.expect('... which then plays', function()
		return mp.get_property('path')
	end, B, nil, 8)

	-- mpv gone idle on a file that did not open, its entry still in the playlist: what is queued then plays at once
	mp.commandv('loadfile', H.media_path('no-such-file.mkv'), 'replace')
	H.expect('a file that does not open: mpv idles', function()
		return mp.get_property_native('idle-active')
	end, true, nil, 8)
	H.info('playlist-count while idle: ' .. tostring(mp.get_property_number('playlist-count')))
	mp.commandv('script-message-to', 'queue', 'add-files', C)
	H.expect('queued on an idle mpv: it plays', function()
		return mp.get_property('path')
	end, C, nil, 5)

	-- a replace while the queue is adding files: those that were in go back, those that come after are there already
	H.load(A)
	local many = {}
	for i = 1, 40 do
		many[i] = clip('gray', 200 + i)
	end
	-- (a slow machine may be through with all of them before the replace: once more then)
	local added
	for _ = 1, 5 do
		mp.commandv('script-message-to', 'queue', 'add-files', unpack(many))
		H.wait_until(function()
			return (mp.get_property_number('playlist-count') or 0) >= 5
		end, 5, 0.001)
		added = (mp.get_property_number('playlist-count') or 0) - 1
		mp.commandv('loadfile', B, 'replace')
		if added < 40 then
			break
		end
		H.wait_until(function()
			return playlist() == B .. ' | ' .. table.concat(many, ' | ')
		end, 10)
		mp.commandv('script-message-to', 'queue', 'clear')
		H.wait_until(function()
			return count() == 0
		end, 5)
		H.load(A)
	end
	H.check('a replace while files are being added', added >= 1 and added < 40, 'after ' .. added .. ' of 40')
	H.expect('... none is lost', count, 40, nil, 10)
	H.expect('... in their order, behind what plays now', playlist, B .. ' | ' .. table.concat(many, ' | '), nil, 5)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... cleared', count, 0)

	-- A row's other button: the item plays in a window of its own. This test stands in for the two that open one:
	-- single-instance.lua for files (queue-window_script), FastStream for streams (which has queue-window_seconds, 2 s).
	local files, streams = {}, {}
	local file_window = 'ok' -- what comes of it; nil: answered later
	local file_tokens = {}
	mp.register_script_message('new-window', function(file, token)
		files[#files + 1] = file
		file_tokens[#file_tokens + 1] = token
		if file_window then
			mp.commandv('script-message-to', 'queue', 'faststream-queue-window-done', token, file_window)
		end
	end)
	mp.register_script_message('faststream-queue-window', function(token, url)
		streams[#streams + 1] = { token = token, url = url }
	end)
	local function opened()
		return table.concat(files, ' ') .. ' / ' .. #streams
	end
	local function answer(token, result)
		mp.commandv('script-message', 'faststream-queue-window-done', token, result)
	end
	-- (a request comes a moment after the item left the queue)
	local function answer_nth(requests, n, result)
		if H.wait_until(function()
			return requests[n] ~= nil
		end, 5) then
			answer(type(requests[n]) == 'table' and requests[n].token or requests[n], result)
		else
			H.check('request ' .. n .. ' came', false)
		end
	end
	local EPISODE = 'Sky Harbor – Episode 8'
	local function add_stream()
		mp.commandv(
			'script-message-to',
			'queue',
			'add-stream',
			C,
			utils.format_json({ ['force-media-title'] = EPISODE, ['start'] = '1' })
		)
	end
	local function hover(title)
		H.wait_until(function()
			return panel().shown == true and (hit('card') or hit('clear')) ~= nil
		end, 4)
		if hit('card') then
			point(middle(hit('card')))
		end
		H.wait_until(function()
			return hit('row', id_of(title)) ~= nil
		end, 3)
		local row_hit = hit('row', id_of(title)) or { x = 0, y = 0, w = 0, h = 0 }
		point(math.floor(row_hit.x + row_hit.w / 4), math.floor(row_hit.y + row_hit.h / 2))
	end
	local function open_window(title)
		mp.commandv('script-message-to', 'queue', 'open-window', tostring(id_of(title)))
	end
	local function double_click(x, y)
		point(x, y)
		for _ = 1, 2 do
			mp.commandv('keydown', 'MBTN_LEFT')
			mp.commandv('keyup', 'MBTN_LEFT')
			H.sleep(0.08)
		end
		H.sleep(0.6)
	end
	local E = clip('orange', 120)
	local a, b = title_of(A), title_of(B)
	-- without FastStream there is no countdown setting: the default
	mp.del_property('user-data/faststream/countdown')
	H.load(E)
	mp.commandv('script-message-to', 'queue', 'add-files', A)
	H.expect('one queued', count, 1)
	mp.commandv('seek', '119', 'absolute')
	H.expect('what plays ends without FastStream: the countdown runs, 5 s', function()
		return (queue().countdown or {}).seconds
	end, 5, nil, 6)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... cleared', count, 0)
	H.load(E)
	mp.set_property_native('user-data/faststream/countdown', 2)
	mp.commandv('script-message-to', 'queue', 'add-files', A, B)
	add_stream()
	H.expect('three queued for a new window', titles, a .. ' | ' .. b .. ' | ' .. EPISODE)

	hover(EPISODE)
	H.check("a stream's row without FastStream has its x", hit('remove', id_of(EPISODE)) ~= nil)
	H.check('... and no button for a new window', hit('window') == nil)
	open_window(EPISODE)
	H.sleep(0.3)
	H.eq('... nor does it leave when told to', opened() .. ' ' .. count(), ' / 0 3')

	hover(b)
	local own, x_box = hit('window', id_of(b)), hit('remove', id_of(b))
	if not H.check("a file's row has it", own and x_box, utils.format_json(panel())) then
		return
	end
	H.check('... left of the x, not touching it', own.x + own.w < x_box.x and own.y == x_box.y and own.w == x_box.w)
	local ox, oy = middle(own)
	point(ox, oy)
	mp.commandv('keydown', 'MBTN_LEFT')
	H.sleep(0.1)
	for step = 1, 4 do
		mp.commandv('mouse', tostring(ox), tostring(math.floor(oy - step * own.h / 3)))
		H.sleep(0.08)
	end
	mp.commandv('keyup', 'MBTN_LEFT')
	H.sleep(0.4)
	H.eq('a press on it that moves away drags no row', titles(), a .. ' | ' .. b .. ' | ' .. EPISODE)
	H.eq('... and opens nothing', opened(), ' / 0')
	point(ox, oy)
	mp.commandv('keydown', 'MBTN_LEFT')
	H.sleep(0.1)
	point(ox - 2 * own.w, oy)
	mp.commandv('keyup', 'MBTN_LEFT')
	H.sleep(0.4)
	H.eq('... nor, let go on its own row, plays it', mp.get_property('path') .. ' ' .. count(), E .. ' 3')

	-- the row above moves under the pointer as this one goes: a double click's second press is not for it
	double_click(ox, oy)
	H.eq("a double click on it hands the file to single-instance.lua's new-window, once", opened(), B .. ' / 0')
	H.eq('... it left the queue', titles(), a .. ' | ' .. EPISODE)
	H.eq('... and the playlist', playlist(), E .. ' | ' .. A .. ' | ' .. C)
	H.eq('... what plays plays on', mp.get_property('path'), E)
	file_window = 'failed'
	open_window(a)
	H.expect('a file whose window does not open', opened, B .. ' ' .. A .. ' / 0')
	H.expect('... is back in its place', titles, a .. ' | ' .. EPISODE)
	H.expect('... and a banner says so', function()
		local c = card('queue') or {}
		return tostring(c.title) .. ' | ' .. tostring(c.detail)
	end, 'The new window did not open | ' .. a)
	mp.commandv('script-message-to', 'notify', 'hide', 'queue')

	mp.set_property_native('user-data/faststream/connected', true)
	hover(EPISODE)
	H.check('FastStream there, but one that opens none: no button on a stream', hit('window') == nil)
	mp.set_property_native('user-data/faststream/opens-queued', true)
	H.check(
		'one that does: the button',
		H.wait_until(function()
			return hit('window', id_of(EPISODE)) ~= nil
		end, 2)
	)
	H.click(middle(hit('window', id_of(EPISODE))))
	H.expect('a click on it: the stream leaves the queue at once', titles, a)
	H.expect('... FastStream is told which', function()
		return #streams == 1 and streams[1].url
	end, C)
	H.check('... by a token', type(streams[1].token) == 'string' and streams[1].token ~= '')
	answer('no-such-token', 'failed')
	answer_nth(streams, 1, 'ok')
	H.sleep(2.4)
	H.eq('... its window opened: it does not come back', playlist(), E .. ' | ' .. A)

	-- one that does not open: back between the two others
	add_stream()
	mp.commandv('script-message-to', 'queue', 'add-files', B)
	local all = a .. ' | ' .. EPISODE .. ' | ' .. b
	H.expect('a stream between two files', titles, all)
	open_window(EPISODE)
	H.expect('... told to open in a window', titles, a .. ' | ' .. b)
	answer_nth(streams, 2, 'failed')
	H.expect('... which fails: it is back in its place', titles, all)
	H.eq('... in the playlist too', playlist(), E .. ' | ' .. A .. ' | ' .. C .. ' | ' .. B)
	H.expect('... a banner says so', function()
		return (card('queue') or {}).title
	end, 'The new window did not open')

	open_window(EPISODE)
	H.expect('told once more', titles, a .. ' | ' .. b)
	H.expect('... no answer: back in its place', titles, all, nil, 4)
	answer_nth(streams, 3, 'failed')
	H.sleep(0.3)
	H.eq('... where a late "failed" leaves it', titles(), all)
	answer_nth(streams, 3, 'ok')
	H.expect('... a window that opened late after all: it leaves again', titles, a .. ' | ' .. b)
	add_stream()
	H.expect('... (queued anew)', count, 3)
	mp.commandv('script-message-to', 'queue', 'move', tostring(id_of(EPISODE)), '2')
	H.expect('... (in its place)', titles, all)

	-- two on their way at once, and neither opens: each back where it was
	file_window = nil
	local told = #file_tokens
	local function told_files(more)
		H.expect('... (' .. more .. ' told to single-instance.lua)', function()
			return #file_tokens - told
		end, more)
	end
	open_window(a)
	open_window(EPISODE)
	H.expect('two told to open in windows', titles, b)
	told_files(1)
	H.expect('... (one to FastStream)', function()
		return #streams
	end, 4)
	answer_nth(file_tokens, told + 1, 'failed')
	H.expect('... the first fails', titles, a .. ' | ' .. b)
	answer_nth(streams, 4, 'failed')
	H.expect('... and the second: the order is the old one', titles, all)

	-- the two last ones, in either order, and one added meanwhile
	mp.commandv('script-message-to', 'queue', 'remove', tostring(id_of(EPISODE)))
	H.expect('two files wait', titles, a .. ' | ' .. b)
	for _, first in ipairs({ 1, 2 }) do
		told = #file_tokens
		open_window(a)
		open_window(b)
		H.expect('both told to open in windows', titles, '')
		told_files(2)
		answer_nth(file_tokens, told + first, 'failed')
		H.expect('... number ' .. first .. ' fails', count, 1)
		mp.commandv('script-message-to', 'queue', 'add-files', C)
		H.expect('... another is queued', count, 2)
		answer_nth(file_tokens, told + 3 - first, 'failed')
		H.expect(
			'... the other fails: the old order, the new one last',
			titles,
			a .. ' | ' .. b .. ' | ' .. title_of(C)
		)
		mp.commandv('script-message-to', 'queue', 'remove', tostring(id_of(title_of(C))))
		H.expect('... (that one removed)', titles, a .. ' | ' .. b)
	end

	-- one whose neighbours are both gone when it comes back: still before what was queued after it
	local x, late_one = clip('gray', 301), clip('gray', 302)
	mp.commandv('script-message-to', 'queue', 'clear')
	mp.commandv('script-message-to', 'queue', 'add-files', x, A, B)
	H.expect('three files wait', titles, title_of(x) .. ' | ' .. a .. ' | ' .. b)
	told = #file_tokens
	open_window(a)
	mp.commandv('script-message-to', 'queue', 'add-files', late_one)
	H.expect(
		'... the middle one is on its way, another is queued',
		titles,
		title_of(x) .. ' | ' .. b .. ' | ' .. title_of(late_one)
	)
	open_window(b)
	told_files(2)
	mp.commandv('script-message-to', 'queue', 'remove', tostring(id_of(title_of(x))))
	H.expect('... the one before it is removed', titles, title_of(late_one))
	answer_nth(file_tokens, told + 2, 'ok')
	answer_nth(file_tokens, told + 1, 'failed')
	H.expect('... the one after it opened, it fails: before the new one', titles, a .. ' | ' .. title_of(late_one))
	mp.commandv('script-message-to', 'queue', 'clear')
	mp.commandv('script-message-to', 'queue', 'add-files', A, B)
	H.expect('... (two files wait again)', titles, a .. ' | ' .. b)

	-- its first window took too long and it is told once more; then that window opens after all, and the second fails
	told = #file_tokens
	open_window(a)
	told_files(1)
	H.expect('one without an answer comes back', titles, a .. ' | ' .. b, nil, 4)
	open_window(a)
	told_files(2)
	answer_nth(file_tokens, told + 1, 'ok')
	answer_nth(file_tokens, told + 2, 'failed')
	H.sleep(0.4)
	H.eq('told once more, the first window opened late: it does not come back', titles(), b)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('... (cleared)', count, 0)
	mp.commandv('script-message-to', 'queue', 'add-files', A)
	add_stream()
	mp.commandv('script-message-to', 'queue', 'add-files', B)
	H.expect('... (queued anew)', titles, all)

	-- FastStream's helper killed hard clears nothing, but its heartbeat stops (stale after 1 s here)
	mp.set_property_native('user-data/faststream/heartbeat', 1000)
	hover(EPISODE)
	H.check("a heartbeat: the stream's button is there", hit('window', id_of(EPISODE)) ~= nil)
	H.sleep(1.2)
	hover(b)
	hover(EPISODE)
	H.check('it stopped: no button', hit('window', id_of(EPISODE)) == nil and hit('remove', id_of(EPISODE)) ~= nil)
	open_window(EPISODE)
	H.sleep(0.3)
	H.eq('... nor does it leave when told to', titles() .. ' ' .. #streams, all .. ' 4')
	local beats = 0
	mp.add_periodic_timer(0.3, function()
		beats = beats + 1
		mp.set_property_native('user-data/faststream/heartbeat', 1000 + beats)
	end)
	H.sleep(0.5)

	-- its own countdown runs: it goes on for the next one
	mp.commandv('script-message-to', 'queue', 'move', tostring(id_of(EPISODE)), '1')
	mp.commandv('seek', '119', 'absolute')
	H.expect('the countdown runs for the stream', function()
		return (queue().countdown or {}).id
	end, id_of(EPISODE), nil, 6)
	open_window(EPISODE)
	H.expect('... in a window of its own: it runs for the next one', function()
		return (queue().countdown or {}).id
	end, id_of(a), nil, 1)
	H.expect('... (told to FastStream)', function()
		return #streams
	end, 5)
	answer_nth(streams, 5, 'ok')
	H.expect('... which plays here', function()
		return mp.get_property('path')
	end, A, nil, 6)
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('cleared', count, 0)

	-- the only one: the panel goes with it, and a double click's second press is not the video's
	add_stream()
	hover(EPISODE)
	local paused = mp.get_property_native('pause')
	double_click(middle(hit('window', id_of(EPISODE)) or { x = 0, y = 0, w = 0, h = 0 }))
	H.eq('a double click on the only one opens it once', #streams .. ' ' .. count(), '6 0')
	H.eq('... and pauses nothing', mp.get_property_native('pause'), paused)
	H.click(sx, sy)
	H.eq('... the next click there does', mp.get_property_native('pause'), not paused)
	-- nothing plays any more when it comes back: it plays here
	mp.commandv('stop')
	H.expect('mpv stopped meanwhile', function()
		return mp.get_property_native('idle-active')
	end, true, nil, 3)
	H.expect('... and no window opened: the stream plays here', function()
		return mp.get_property('path')
	end, C, nil, 5)
	H.eq('... with its own options', mp.get_property('media-title'), EPISODE)
end)
