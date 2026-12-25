-- faststream-hls.lua: a FastStream stream that mpv read as a playlist (ffmpeg could not open its HLS master as a
-- whole, and mpv's own playlist parser took the same text for a list of files) is put back as one stream: one
-- playlist entry under the address FastStream sent, with its tags, its per-file options and an end of its own.
--
-- The streams are made-up names with the helper's tags (no files on disk): an on_load hook has mpv open one of
-- media's variants/ masters under them, a different one at a later open where the test says so (a server that
-- recovers). The runner starts mpv with faststream_hls-test_local=yes, so that these local names count as
-- FastStream's; phase `without` runs with it off, which leaves mpv's own behaviour: the red side of the same checks.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')

local TAGS = '#fs-content=anime&fs-id=a1b2c3d4e5f60718'

-- made-up name -> what mpv opens instead, by how often the name was opened (1, 2, ...)
local mapped, opens = {}, {}
mp.add_hook('on_load', 9, function()
	local opened = mp.get_property('stream-open-filename') or ''
	for name, pick in pairs(mapped) do
		local tail = opened:sub(-(#name + 1))
		if opened == name or tail == '/' .. name or tail == '\\' .. name then
			opens[name] = (opens[name] or 0) + 1
			mp.set_property('stream-open-filename', H.media_path(pick(opens[name])))
			return
		end
	end
end)

---@param file string
local function always(file)
	return function()
		return file
	end
end

local function state()
	return mp.get_property_native('user-data/faststream-hls') or {}
end

local function plays(name)
	local path = mp.get_property('path') or ''
	return path:sub(-#name) == name and mp.get_property_number('duration') ~= nil
end

local function card(id)
	for _, c in ipairs((mp.get_property_native('user-data/notify') or {}).cards or {}) do
		if c.id == id then
			return c
		end
	end
	return nil
end

local function quality_rows()
	local list = mp.get_property_native('user-data/faststream-quality/list')
	return type(list) == 'table' and #list or 0
end

--- Sends a stream the way FastStream's helper does: loadfile replace with its per-file options.
---@param name string
---@param file_options table<string, string>|nil
local function send(name, file_options)
	local command = { name = 'loadfile', url = name, flags = 'replace' }
	if file_options then
		command.options = file_options
	end
	H.check('the stream is taken: ' .. name:match('^[^#]*'), mp.command_native(command) ~= nil)
end

--- The checks every stream put back has to pass: one entry, its own address, and an end of its own.
---@param what string
---@param name string
local function one_stream(what, name)
	H.expect(what .. ': it plays under the address that was sent', function()
		return plays(name)
	end, true, nil, 20)
	H.eq(what .. ': one playlist entry', mp.get_property_number('playlist-count'), 1)
	-- waited for: the script hears file-loaded after `duration` is there
	H.expect(what .. ': the script says it plays', function()
		return state().state
	end, 'playing', nil, 5)
end

-- mpv's own behaviour, with the script's eyes shut (test_local off: a local name is no stream of FastStream's)
local function without()
	local name = 'fs-hls-last.m3u8' .. TAGS
	mapped[name] = always('variants/broken-last.m3u8')
	send(name)
	H.expect('mpv alone: the master became a playlist of its variants', function()
		return mp.get_property_number('playlist-count')
	end, 3, nil, 15)
	H.wait_until(function()
		return mp.get_property_number('duration') ~= nil
	end, 10)
	H.check('mpv alone: what plays is a variant, not the address that was sent', not plays(name))
	H.eq('mpv alone: nothing was taken back', state().taken_back, nil)
end

H.run(function()
	if os.getenv('MPV_TEST_PHASE') == 'without' then
		without()
		return
	end

	-- 1. One variant's segment does not load, and stays so: the first variant plays in the stream's place.
	local last = 'fs-hls-last.m3u8' .. TAGS
	mapped[last] = always('variants/broken-last.m3u8')
	send(last, {
		['force-media-title'] = 'Made-up episode',
		['http-header-fields'] = 'Referer: https://site.example/watch',
		['start'] = '3',
	})
	one_stream('a variant that does not load', last)
	H.eq('a variant in its place: the first that opens', state().try, 2)
	H.eq('a variant in its place: said so', state().variant, true)
	H.eq('a variant in its place: its picture', mp.get_property_number('video-params/h'), 360)
	H.eq('the title came along', mp.get_property('media-title'), 'Made-up episode')
	H.eq(
		'the request headers came along',
		(mp.get_property_native('http-header-fields') or {})[1],
		'Referer: https://site.example/watch'
	)
	H.check('the start came along', (mp.get_property_number('time-pos') or 0) >= 2.5)
	H.eq('one quality is no choice: no Quality button', quality_rows(), 0)
	H.expect('a banner says why there is none', function()
		return card('faststream-hls') ~= nil
	end, true, nil, 3)
	-- the end is the stream's own: FastStream's autoplay starts at eof-reached of the address it sent
	mp.commandv('seek', '-1', 'absolute+exact')
	H.expect('it ends as itself', function()
		return mp.get_property_native('eof-reached') == true and plays(last)
	end, true, nil, 10)
	H.eq('nothing else plays on after it', mp.get_property_number('playlist-count'), 1)

	-- 2. The segment loads at the second try: the whole stream, with its qualities.
	local blip = 'fs-hls-blip.m3u8' .. TAGS
	mapped[blip] = function(n)
		return n == 1 and 'variants/broken-last.m3u8' or 'variants/master.m3u8'
	end
	send(blip)
	one_stream('a segment that loads the second time', blip)
	H.eq('the stream itself opened', state().try, 1)
	H.eq('no variant in its place', state().variant, false)
	H.expect('its qualities are back', quality_rows, 2, nil, 5)

	-- 3. The first variant is the one that does not load: the next one plays.
	local first = 'fs-hls-first.m3u8' .. TAGS
	mapped[first] = always('variants/broken-first.m3u8')
	send(first)
	one_stream('the first variant does not load', first)
	H.eq('the second variant opened', state().try, 3)
	H.eq('its picture', mp.get_property_number('video-params/h'), 360)

	-- 4. A master without an HLS name, which ffmpeg refuses unread: told what it is, it opens whole.
	local disguised = 'fs-hls-disguised' .. TAGS
	mapped[disguised] = always('variants/disguised.txt')
	send(disguised)
	one_stream('a master without an HLS name', disguised)
	H.eq('the stream itself opened', state().try, 1)
	H.expect('with its qualities', quality_rows, 2, nil, 5)

	-- 4b. The stream put back is refused, the next variant's address is dead (errors, no playlists), the one after has
	-- no segment: each time what is next in its turn, until one plays.
	local refused = 'fs-hls-refused.m3u8' .. TAGS
	mapped[refused] = function(n)
		return n == 1 and 'variants/broken-most.m3u8' or 'variants/absent.m3u8'
	end
	send(refused, { ['force-media-title'] = 'Made-up episode 2' })
	one_stream('the stream refused the second time', refused)
	H.eq('the variant that loads opened', state().try, 4)
	H.eq('its picture', mp.get_property_number('video-params/h'), 360)
	H.eq('the title came along', mp.get_property('media-title'), 'Made-up episode 2')

	-- 4c. A variant without an HLS name does not take the others with it.
	local mixed = 'fs-hls-mixed.m3u8' .. TAGS
	mapped[mixed] = always('variants/broken-mixed.m3u8')
	send(mixed)
	one_stream('a master with an unnamed variant', mixed)
	H.eq('the one that loads opened, before the unnamed one', state().try, 3)
	H.eq('its picture', mp.get_property_number('video-params/h'), 360)

	-- 4d. The only variant that loads has no HLS name: tried last, and told what it is.
	local unnamed = 'fs-hls-unnamed.m3u8' .. TAGS
	mapped[unnamed] = always('variants/broken-unnamed.m3u8')
	send(unnamed)
	one_stream('a master whose only good variant is unnamed', unnamed)
	H.eq('the unnamed one opened, last', state().try, 3)
	H.eq('its picture', mp.get_property_number('video-params/h'), 360)

	-- 5. Something queued behind what plays stays queued behind the stream put back.
	mp.commandv('script-message-to', 'queue', 'add-files', H.media_path('second/clip2.mkv'))
	H.expect('a file is queued', function()
		return (mp.get_property_native('user-data/queue') or {}).count
	end, 1, nil, 5)
	local queued = 'fs-hls-queued.m3u8' .. TAGS
	mapped[queued] = always('variants/broken-last.m3u8')
	send(queued)
	H.expect('with a queue: it plays under the address that was sent', function()
		return plays(queued)
	end, true, nil, 20)
	H.expect('with a queue: the stream and the queued file, nothing else', function()
		return mp.get_property_number('playlist-count')
	end, 2, nil, 5)
	H.eq('the queued file still waits', (mp.get_property_native('user-data/queue') or {}).count, 1)
	H.eq('behind the stream', (mp.get_property('playlist/1/filename') or ''):sub(-#'clip2.mkv'), 'clip2.mkv')
	mp.commandv('script-message-to', 'queue', 'clear')
	H.expect('the queue is cleared', function()
		return mp.get_property_number('playlist-count')
	end, 1, nil, 5)

	-- Again and again: the queue puts its items back behind each replace while this script takes mpv's entries out, two
	-- scripts at one playlist. An entry taken out by its place once was the queued file (CI, 2026-12-24).
	local lost = {}
	for round = 1, 12 do
		-- two: a replace between them leaves the second one there while the first is gone
		mp.commandv('script-message-to', 'queue', 'add-files', H.media_path('second/clip2.mkv'))
		mp.commandv('script-message-to', 'queue', 'add-files', H.media_path('plain/clip.mkv'))
		H.wait_until(function()
			return (mp.get_property_native('user-data/queue') or {}).count == 2
		end, 5)
		local name = ('fs-hls-round%d.m3u8'):format(round) .. TAGS
		mapped[name] = always(round % 2 == 0 and 'variants/broken-first.m3u8' or 'variants/broken-last.m3u8')
		mp.command_native({ name = 'loadfile', url = name, flags = 'replace' })
		local function whole()
			return plays(name)
				and mp.get_property_number('playlist-count') == 3
				and (mp.get_property_native('user-data/queue') or {}).count == 2
				and (mp.get_property('playlist/1/filename') or ''):find('clip2.mkv', 1, true) ~= nil
		end
		H.wait_until(whole, 8)
		H.sleep(0.15)
		if not whole() then
			lost[#lost + 1] = ('round %d: %s entries, %s queued'):format(
				round,
				tostring(mp.get_property_number('playlist-count')),
				tostring((mp.get_property_native('user-data/queue') or {}).count)
			)
		end
		mp.commandv('script-message-to', 'queue', 'clear')
		H.wait_until(function()
			return (mp.get_property_native('user-data/queue') or {}).count == 0
		end, 5)
	end
	H.check(
		'twelve times over, the queued files are still there and nothing else',
		#lost == 0,
		table.concat(lost, '; ')
	)

	-- 6. A file that is not FastStream's keeps mpv's reading: a playlist is the user's to open.
	local before = state().taken_back
	local plain = 'fs-hls-plain.m3u8'
	mapped[plain] = always('variants/broken-last.m3u8')
	send(plain)
	H.expect('without the tags: mpv keeps its playlist', function()
		return mp.get_property_number('playlist-count')
	end, 3, nil, 15)
	H.sleep(1)
	H.eq('without the tags: nothing is taken back', state().taken_back, before)

	-- 7. No variant loads: the stream has failed, and says so like any stream that could not be opened.
	local none = 'fs-hls-none.m3u8' .. TAGS
	mapped[none] = always('variants/broken-all.m3u8')
	send(none)
	H.expect('nothing opens: the stream has failed', function()
		return state().state
	end, 'failed', nil, 20)
	H.expect('nothing opens: no entry is left behind', function()
		return mp.get_property_number('playlist-count')
	end, 0, nil, 5)
	H.expect('nothing opens: the banner of a stream that could not be opened', function()
		return card('stream-error') ~= nil
	end, true, nil, 3)

	-- 8. A stream from the web whose master names files of this PC (here every variant, two of which would play): mpv
	-- opens none of them from such a playlist, and neither does the script.
	local web = 'fs-hls-web.m3u8' .. TAGS
	mapped[web] = always('variants/broken-last.m3u8')
	local taken_back = state().taken_back
	send('https://media.invalid/' .. web)
	H.expect('a web stream naming local files: taken back, and failed', function()
		return state().taken_back > taken_back and state().state
	end, 'failed', nil, 20)
	H.eq('... none of them was tried', state().tries, 1)
end)
