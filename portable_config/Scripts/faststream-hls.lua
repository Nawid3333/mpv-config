-- faststream-hls.lua - a FastStream stream that mpv turned into a playlist is put back as the one stream it is.
--
-- ffmpeg gives up on an HLS master when the first segment of any one of its variants does not load, and refuses one
-- that has neither an .m3u8 name nor an HLS Content-Type. mpv then tries its own playlist parser, which takes the
-- same text for a list of files: the stream's entry is replaced by one entry per variant (end-file "redirect"). Each
-- plays as a stream of its own: no Quality menu, none of FastStream's tags (resume, upscaling, the source), and the
-- first one's end goes on to the same video in the next size, which FastStream's autoplay does not take for the end
-- of what it sent. FastStream sends one video per stream, so for its streams such a redirect is always this misread.
-- The entries are taken out again and the stream is opened once more; if it still does not open as a whole, one of
-- its variants is opened in its place, under the stream's own entry (doc/scripts.md).

local mp = require('mp')
local msg = require('mp.msg')
local options = require('mp.options')
local fragment = dofile(mp.command_native({ 'expand-path', '~~/script-modules/faststream-fragment.lua' }))

local opts = {
	-- the tests' streams are local files under a made-up name with the tags: taken as FastStream's too
	test_local = false,
}
options.read_options(opts, 'faststream_hls')

local STATE = 'user-data/faststream-hls'
-- FastStream's cap for one video's qualities: more entries than that are a media playlist's segments, no variants
local MAX_VARIANTS = 12

---@class HlsStream
---@field path string the stream as FastStream sent it, tags included
---@field options table<string, string> the per-file options it came with
---@field tries string[] what to open, in turn: the stream itself, then each of its variants
---@field at integer the one being tried
---@field told boolean|nil the banner for a variant in its place was shown

---@type table<integer, {path: string, options: table<string, string>}>
local sent = {} -- by playlist entry id: FastStream's streams while they load
-- By playlist entry id: the entries this script put in a stream's place. Kept while mpv runs (an entry can be played
-- again, and mpv never gives an id twice): a handful of small records at most.
---@type table<integer, HlsStream>
local mended = {}
local taken_back = 0

---@param stream HlsStream
---@param state string 'opening', 'playing' or 'failed'
local function publish(stream, state)
	mp.set_property_native(STATE, {
		taken_back = taken_back,
		state = state,
		try = stream.at,
		tries = #stream.tries,
		variant = state ~= 'failed' and stream.at > 1,
	})
end

---@return integer|nil the id of the playlist entry that loads or plays
local function playing_entry()
	local pos = mp.get_property_number('playlist-playing-pos')
	if not pos or pos < 0 then
		return nil
	end
	return mp.get_property_number('playlist/' .. pos .. '/id')
end

--- A stream FastStream sent: an address with its fs-* tags (the helper's playlist files are no address, and are
--- opened by ffmpeg alone already).
---@param path string
---@return boolean
local function is_faststream(path)
	if not opts.test_local and not path:find('^https?://') then
		return false
	end
	for _, item in ipairs(fragment.items(path)) do
		if item:find('^fs%-') then
			return true
		end
	end
	return false
end

--- Named as HLS: ffmpeg takes such an address for a playlist by its name alone.
---@param address string
---@return boolean
local function named_hls(address)
	return address:match('^[^?#]*'):lower():find('%.m3u8?$') ~= nil
end

--- The per-file options the stream came with: mpv keeps them with the entry it replaces, not with what it puts there.
---@return table<string, string>
local function options_sent()
	local file_options = fragment.reopen_options()
	local start = mp.get_property('file-local-options/start')
	if start and start ~= '' and start ~= 'none' then
		file_options['start'] = start
	end
	local subs = mp.get_property('options/sub-files')
	if subs and subs ~= '' then
		file_options['sub-files'] = subs
	end
	return file_options
end

--- The entries of these ids, as they are in the playlist now.
---@param ids table<integer, boolean>
---@return {names: string[], index: integer|nil, current: boolean, others: integer[]}
local function find_entries(ids)
	local found = { names = {}, index = nil, current = false, others = {} }
	local entries = {}
	for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
		if ids[entry.id] then
			found.index = found.index or (i - 1)
			found.current = found.current or entry.current == true or entry.playing == true
			entries[#entries + 1] = entry
		else
			found.others[#found.others + 1] = entry.id
		end
	end
	-- in the order the playlist named them
	table.sort(entries, function(x, y)
		return x.id < y.id
	end)
	for i, entry in ipairs(entries) do
		found.names[i] = entry.filename
	end
	return found
end

--- The entries mpv put in the place of the one that ended.
---@param event table the end-file event
---@return table<integer, boolean>
local function inserted_ids(event)
	local ids = {}
	for i = 0, (event.playlist_insert_num_entries or 0) - 1 do
		ids[event.playlist_insert_id + i] = true
	end
	return ids
end

---@param address string
---@return boolean
local function on_web(address)
	return address:lower():find('^https?://') ~= nil
end

--- A master's variants among what mpv listed: the lines named as a playlist, then those without any suffix, which only
--- count beside a named one (a media playlist lists no playlist). Any other line is a segment, which would play as a few
--- seconds of "the stream". A stream from the web names none but web addresses: mpv opens no file of this PC from such a
--- playlist, a check that an address put in here would go past.
---@param names string[]
---@param path string the stream's
---@return string[]
local function variants(names, path)
	local found, unnamed = {}, {}
	if #names > MAX_VARIANTS then
		return found
	end
	for _, name in ipairs(names) do
		if type(name) == 'string' and (on_web(name) or not on_web(path)) then
			if named_hls(name) then
				found[#found + 1] = name
			elseif not name:match('^[^?#]*'):find('%.[^./\\]*$') then
				unnamed[#unnamed + 1] = name
			end
		end
	end
	if #found > 0 then
		for _, name in ipairs(unnamed) do
			found[#found + 1] = name
		end
	end
	return found
end

-- What is being put back: {stream, ids (mpv's entries), hooks (their loads, held back), timer, tries_left}
local pending = nil

--- Whether the playlist holds still: queue/main.lua, a script of its own, puts its items back behind whatever took the
--- place of what played. While it does, a place in the playlist read here is not the place a command here would hit.
---@param others integer[] the entries that are not mpv's variants
---@return boolean settled
---@return boolean only_queue nothing but the queue's items beside them
local function queue_settled(others)
	local queue = mp.get_property_native('user-data/queue') or {}
	local queued, count = {}, 0
	for _, item in ipairs(queue.items or {}) do
		count = count + 1
		if item.id then
			queued[item.id] = true
		end
	end
	local seen = 0
	for _, id in ipairs(others) do
		if queued[id] then
			seen = seen + 1
		end
	end
	return seen == count, seen == #others
end

---@param stream HlsStream
---@param flags string
---@param index integer|nil
---@return integer|nil id the new entry's
local function load_stream(stream, flags, index)
	-- named arguments: loadfile's options come after its index (mpv 0.38+); an empty table would be read as an array
	local command = { name = 'loadfile', url = stream.path, flags = flags, index = index }
	if next(stream.options) ~= nil then
		command.options = stream.options
	end
	local loaded = mp.command_native(command)
	return type(loaded) == 'table' and tonumber(loaded.playlist_entry_id) or nil
end

--- Beside other entries (a stream queued into a folder's files): one after the other, each place read again.
---@param ids table<integer, boolean>
local function remove(ids)
	while true do
		local found = find_entries(ids)
		if not found.index or not mp.commandv('playlist-remove', tostring(found.index)) then
			return
		end
	end
end

--- Lets the loads held back go on: into nothing, once their entries are replaced.
---@param job table
local function release(job)
	pending = nil
	if job.timer then
		job.timer:kill()
	end
	for _, hook in ipairs(job.hooks) do
		hook:cont()
	end
end

---@param stream HlsStream
local function announce_failure(stream)
	msg.warn('the stream did not open, as a whole or by any of its variants')
	publish(stream, 'failed')
	mp.commandv(
		'script-message-to',
		'notify',
		'show',
		'stream-error',
		'The stream could not be opened',
		'Reload the page in the browser and send it again',
		'10'
	)
end

--- Puts the stream in the place of mpv's entries, to open what is next in its turn; with nothing left to try it has
--- failed, as one that could not be opened (source-info.lua's banner).
local function put_back()
	local job = pending
	if not job then
		return
	end
	local found = find_entries(job.ids)
	local settled, only_queue = queue_settled(found.others)
	job.tries_left = job.tries_left - 1
	if found.index and not settled and job.tries_left > 0 then
		return -- looked at again in a moment
	end
	local stream = job.stream
	if not found.index then
		release(job) -- gone already: another file was loaded meanwhile
		return
	end
	if not stream.tries[stream.at] then
		remove(job.ids)
		release(job)
		announce_failure(stream)
		return
	end
	local id
	if found.current and only_queue then
		-- One command for all of it, so no other script's can come in between; the queue puts its items back behind
		-- the stream, as after any replace.
		id = load_stream(stream, 'replace')
	else
		id = load_stream(stream, 'insert-at', found.index)
	end
	if not id then
		-- checklist 3: a refused loadfile only says so here. mpv's entries stay: they at least play
		msg.warn('could not put the stream back into the playlist')
		release(job)
		return
	end
	mended[id] = stream
	publish(stream, 'opening')
	if not (found.current and only_queue) then
		if found.current then
			local at = find_entries({ [id] = true }).index
			if at then
				mp.commandv('playlist-play-index', tostring(at))
			end
		end
		remove(job.ids)
	end
	release(job)
end

---@param stream HlsStream
---@param ids table<integer, boolean>
---@param hook table|nil a load of these entries held back already
local function take_back(stream, ids, hook)
	taken_back = taken_back + 1
	pending = { stream = stream, ids = ids, hooks = { hook }, tries_left = 25 }
	put_back()
	if pending then
		-- the queue is at it: within milliseconds, at most half a second
		pending.timer = mp.add_periodic_timer(0.02, put_back)
	end
end

-- Before stream-resume.lua (50) sets a start of its own: only a start that came with the file is taken along.
mp.add_hook('on_load', 40, function(hook)
	local id, path = playing_entry(), mp.get_property('path')
	if not id or not path then
		return
	end
	if pending and pending.ids[id] then
		-- one of mpv's variants starts while they are about to go: held back until they have
		hook:defer()
		pending.hooks[#pending.hooks + 1] = hook
		return
	end
	local stream = mended[id]
	if not stream then
		if is_faststream(path) then
			sent[id] = { path = path, options = options_sent() }
		end
		return
	end
	local address = stream.tries[stream.at]
	if address ~= stream.path then
		-- a variant in the stream's place: `path` stays the stream FastStream sent, as with a ytdl page
		mp.set_property('stream-open-filename', address)
	end
	if not named_hls(address) and not stream.options['sub-files'] then
		-- ffmpeg refuses this one by its name and type: told what it is. Not with subtitle files of the page's: the
		-- format holds for every file ffmpeg opens for this entry, and they would not open as HLS.
		mp.set_property('file-local-options/demuxer-lavf-format', 'hls')
	end
end)

-- What was put back does not open at all this time (the server refuses it; a variant's address is dead): no redirect
-- comes then, so what is next in its turn is opened from here, before mpv ends the entry and goes on to the next one.
-- Before ytdl_hook's (10), which would ask yt-dlp about it first.
mp.add_hook('on_load_fail', 5, function(hook)
	local id = playing_entry()
	local stream = id and mended[id]
	if not id or not stream or pending then
		return
	end
	if not stream.tries[stream.at + 1] then
		publish(stream, 'failed') -- mpv ends it as an error, which source-info.lua's banner says
		return
	end
	mended[id] = nil
	stream.at = stream.at + 1
	msg.info(('did not open: try %d of %d'):format(stream.at, #stream.tries))
	hook:defer()
	take_back(stream, { [id] = true }, hook)
end)

mp.register_event('end-file', function(event)
	local id = event.playlist_entry_id
	local first = id and sent[id]
	if id then
		sent[id] = nil
	end
	if event.reason ~= 'redirect' or not id then
		return
	end
	local ids = inserted_ids(event)
	local stream = mended[id]
	if stream then
		mended[id] = nil -- mpv took the entry out
		stream.at = stream.at + 1
	elseif first then
		stream = { path = first.path, options = first.options, tries = { first.path }, at = 1 }
		for _, name in ipairs(variants(find_entries(ids).names, first.path)) do
			stream.tries[#stream.tries + 1] = name
		end
	else
		return
	end
	msg.info(
		('read as a playlist of %d: put back, try %d of %d'):format(
			event.playlist_insert_num_entries or 0,
			stream.at,
			#stream.tries
		)
	)
	take_back(stream, ids)
end)

mp.register_event('file-loaded', function()
	local id = playing_entry()
	local stream = id and mended[id]
	if not stream then
		return
	end
	publish(stream, 'playing')
	if stream.at > 1 and not stream.told then
		stream.told = true
		mp.commandv(
			'script-message-to',
			'notify',
			'show',
			'faststream-hls',
			'One quality only',
			"the stream's other qualities did not load",
			'5'
		)
	end
end)
