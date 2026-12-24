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

--- The entries mpv put in the place of the one that ended, as they are in the playlist now.
---@param event table the end-file event
---@return {ids: table<integer, boolean>, names: string[], index: integer|nil, current: boolean}
local function inserted_entries(event)
	local from, count = event.playlist_insert_id, event.playlist_insert_num_entries or 0
	local found = { ids = {}, names = {}, index = nil, current = false }
	if not from then
		return found
	end
	local entries = {}
	for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
		if entry.id >= from and entry.id < from + count then
			found.ids[entry.id] = true
			found.index = found.index or (i - 1)
			found.current = found.current or entry.current == true or entry.playing == true
			entries[#entries + 1] = entry
		end
	end
	-- in the order the playlist named them (queue/main.lua may have moved entries meanwhile)
	table.sort(entries, function(a, b)
		return a.id < b.id
	end)
	for i, entry in ipairs(entries) do
		found.names[i] = entry.filename
	end
	return found
end

--- A master's variants among what mpv listed: every line a playlist of its own. Anything else (a media playlist's
--- segments, which would each play as a few seconds of "the stream") is none.
---@param names string[]
---@return string[]
local function variants(names)
	if #names > MAX_VARIANTS then
		return {}
	end
	for _, name in ipairs(names) do
		if type(name) ~= 'string' or not named_hls(name) then
			return {}
		end
	end
	return names
end

---@param ids table<integer, boolean>
local function remove(ids)
	local list = mp.get_property_native('playlist') or {}
	for i = #list, 1, -1 do
		if ids[list[i].id] then
			mp.commandv('playlist-remove', tostring(i - 1))
		end
	end
end

--- Takes mpv's entries out again and puts the stream in their place, to open what is next in its turn; with nothing
--- left to try the stream has failed, as one that could not be opened (source-info.lua's banner).
---@param stream HlsStream
---@param inserted table inserted_entries()
local function put_back(stream, inserted)
	taken_back = taken_back + 1
	if inserted.index == nil then
		return -- gone already: another file was loaded meanwhile
	end
	if not stream.tries[stream.at] then
		remove(inserted.ids)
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
		return
	end
	-- named arguments: loadfile's options come after its index (mpv 0.38+); an empty table would be read as an array
	local command = { name = 'loadfile', url = stream.path, flags = 'insert-at', index = inserted.index }
	if next(stream.options) ~= nil then
		command.options = stream.options
	end
	local loaded = mp.command_native(command)
	local id = type(loaded) == 'table' and tonumber(loaded.playlist_entry_id)
		or (loaded ~= nil and mp.get_property_number('playlist/' .. inserted.index .. '/id'))
	if not id or inserted.ids[id] then
		-- checklist 3: a refused loadfile only says so here. mpv's entries stay: they at least play
		msg.warn('could not put the stream back into the playlist')
		return
	end
	mended[id] = stream
	publish(stream, 'opening')
	if inserted.current then
		local index = nil
		for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
			if entry.id == id then
				index = i - 1
			end
		end
		if not index or not mp.commandv('playlist-play-index', tostring(index)) then
			msg.warn('could not play the stream put back into the playlist')
			mended[id] = nil
			return
		end
	end
	remove(inserted.ids)
end

-- Before stream-resume.lua (50) sets a start of its own: only a start that came with the file is taken along.
mp.add_hook('on_load', 40, function()
	local id, path = playing_entry(), mp.get_property('path')
	if not id or not path then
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
	elseif not named_hls(address) and not stream.options['sub-files'] then
		-- ffmpeg refuses this one by its name and type: told what it is. Not with subtitle files of the page's: the
		-- format holds for every file ffmpeg opens for this entry, and they would not open as HLS.
		mp.set_property('file-local-options/demuxer-lavf-format', 'hls')
	end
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
	local inserted = inserted_entries(event)
	local stream = mended[id]
	if stream then
		mended[id] = nil -- mpv took the entry out
		stream.at = stream.at + 1
	elseif first then
		stream = { path = first.path, options = first.options, tries = { first.path }, at = 1 }
		for _, name in ipairs(variants(inserted.names)) do
			stream.tries[#stream.tries + 1] = name
		end
	else
		return
	end
	msg.info(('read as a playlist of %d: put back, try %d of %d'):format(#inserted.names, stream.at, #stream.tries))
	put_back(stream, inserted)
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
