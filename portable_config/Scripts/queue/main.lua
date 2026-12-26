-- queue/main.lua - what plays next, on the user's say: a stream FastStream sends while a window plays ("Add to
-- queue", faststream-offer.lua) or a file opened from Explorer (single-instance.lua) waits right behind the entry
-- that plays, in mpv's own playlist, in the order it came (the panel can change it). Before each one a countdown
-- runs, as FastStream's autoplay counts down before the next episode; Space stops it. A replace of what plays (Play
-- here, the next episode, a file dropped in) keeps the queue: it is put back behind the new entry. The panel bottom
-- right (panel.lua) shows it. Only what was queued counts: autoload's folder files are no queue. Its card shows what
-- comes next even without a queue: the playlist's next entry, when that is a local file (a folder's next episode, the
-- next song). A click in its list plays a queued item in a window of its own: a file through single-instance.lua, a
-- stream through FastStream, which sent it.

local mp = require('mp')
local utils = require('mp.utils')
local fragment = dofile(mp.command_native({ 'expand-path', '~~/script-modules/faststream-fragment.lua' }))

local o = {
	-- the countdown without FastStream's own setting (user-data/faststream/countdown): its default
	countdown_seconds = 5,
	max_items = 50,
	-- how long the new window may take to open: past that the item goes back into the queue
	window_seconds = 30,
	-- seconds without a heartbeat of FastStream's helper before it counts as gone (faststream-episodes.lua)
	heartbeat_stale = 90,
	-- the script that opens a file's window; the tests name themselves
	window_script = 'single_instance',
}
require('mp.options').read_options(o, 'queue')

local STATE = 'user-data/queue'
-- what FastStream's extension may read (the helper lets it read user-data/faststream/ only): that this mpv queues,
-- and how many wait, so its autoplay leaves an end with a queue to this script
local FASTSTREAM_STATE = 'user-data/faststream/queue'
local COUNTDOWN_SETTING = 'user-data/faststream/countdown'
local MAX_COUNTDOWN = 60
-- FastStream follows this window, and its extension opens a queued stream in a new one
local CONNECTED, OPENS_QUEUED = 'user-data/faststream/connected', 'user-data/faststream/opens-queued'
local HEARTBEAT = 'user-data/faststream/heartbeat'

---@class QueueItem
---@field id integer|nil mpv's playlist entry id (nil while it is put back after a replace)
---@field url string what loadfile takes
---@field options table<string, string>|nil per-file options (a stream's headers and title)
---@field title string
---@field detail string
---@field kind string 'stream' or 'file'
---@field added number|nil mp.get_time() when it came

---@type QueueItem[]
local items = {} -- in their order, which is also their order in the playlist (pin)
local last_ids, last_current = {}, nil -- the playlist as seen last time: entry ids, the current entry's id
local held_keep_open -- the keep-open the queue replaced with 'always' for the file that plays
local countdown -- {timer, total, left, item}
local stopped_at -- the playlist-pos whose end the user stopped the countdown at
local panel -- (below) panel.lua's handle
local last_added -- {id, at}: the panel marks it for a moment
local shown_next -- what the card showed last as next: {id, path}
local beat_at -- mp.get_time() of the helper's last heartbeat, nil until it sent one
local leaving = {} -- [token] = {item, place, ahead, behind, timer}: their new windows are being opened
local late = {} -- [token] = item: back in the queue, as their windows took too long
local windows = 0 -- the last one's token

local upcoming -- (below)

local function publish()
	local list = {}
	for i, item in ipairs(items) do
		list[i] = {
			id = item.id,
			title = item.title,
			detail = item.detail,
			kind = item.kind,
			-- its subtitle files: a private window's go with it when it leaves unplayed (faststream-private.lua)
			sub_files = item.options and item.options['sub-files'] or nil,
		}
	end
	-- a private window's files stay while an item may still come back
	local away = {}
	for _, gone in pairs(leaving) do
		away[#away + 1] =
			{ path = gone.item.url, sub_files = gone.item.options and gone.item.options['sub-files'] or nil }
	end
	local up = upcoming()
	shown_next = up and { id = up.id, path = up.path } or nil
	mp.set_property_native(STATE, {
		count = #items,
		items = list,
		leaving = away,
		countdown = countdown and { seconds = countdown.total, left = countdown.left, id = countdown.item.id } or nil,
		added = last_added and last_added.id or nil,
		next = up and { id = up.id, title = up.title, detail = up.detail, queued = up.queued, path = up.path } or nil,
	})
	mp.set_property_native(FASTSTREAM_STATE, { count = #items })
	if panel then
		panel.update(items, countdown, last_added, up)
	end
end

---@param path string
---@return string
local function file_title(path)
	local name = path:match('[^/\\]+$') or path
	return name:match('^(.+)%.[^.]+$') or name
end

---@param path string
---@return string
local function folder_name(path)
	return path:match('([^/\\]+)[/\\][^/\\]+$') or ''
end

--- The site a stream came from: its page's host (fs-page), else the stream's own.
---@param url string
---@return string
local function site_of(url)
	local tagged = fragment.target(url) or url
	local page = fragment.value(tagged, 'fs-page=')
	if page then
		page = page:gsub('%%(%x%x)', function(hex)
			return string.char(tonumber(hex, 16))
		end)
	end
	local host = (page or tagged):match('^%a[%w+.-]*://([^/?#:]+)')
	return host and host:gsub('^www%.', '') or ''
end

---@return table[] playlist
---@return integer|nil current 1-based index of the current entry
local function playlist()
	local list = mp.get_property_native('playlist') or {}
	for i, entry in ipairs(list) do
		if entry.current then
			return list, i
		end
	end
	return list, nil
end

--- A playlist entry's file when it is one on this PC (a path, or a file:// URL), else nil: a stream or a generated
--- source is no file a picture can come from.
---@param name string|nil
---@return string|nil
local function local_file(name)
	if type(name) ~= 'string' or name == '' then
		return nil
	end
	if name:match('^%a[%w+.-]*://') then
		return name:match('^file://') and name or nil
	end
	return name
end

--- What comes next, for the card: the queue's first item, else the playlist's next entry when it is a local file (a
--- stream next in the playlist is no queue, and FastStream's next episode comes from its tab, not the playlist).
---@return table|nil {id, title, detail, path (a local file, for its picture), queued}
upcoming = function()
	local item = items[1]
	if item then
		return {
			id = item.id,
			title = item.title,
			detail = item.detail,
			path = item.kind == 'file' and local_file(item.url) or nil,
			queued = true,
		}
	end
	local list, current = playlist()
	if not current then
		return nil
	end
	local entry = list[current + 1]
	if not entry and #list > 1 and mp.get_property('loop-playlist') ~= 'no' then
		entry = list[1]
	end
	local path = entry and local_file(entry.filename)
	if not path then
		return nil
	end
	local name = path:gsub('^file://', '')
	return { id = entry.id, title = entry.title or file_title(name), detail = folder_name(name), path = path }
end

---@param list table[]
---@param id integer|nil
---@return integer|nil 1-based index
local function index_of(list, id)
	for i, entry in ipairs(list) do
		if entry.id == id then
			return i
		end
	end
end

--- A queued entry is played through mpv's playlist: before the next one mpv must stop at the end, so the countdown
--- can run (keep-open=always holds even before another entry). Without a queue, the value it replaced comes back, not
--- the global one: FastStream's helper sets a file-local keep-open of its own for autoplay. mpv puts the global value
--- back itself when the file goes.
local function update_keep_open()
	local now = mp.get_property('keep-open')
	if #items > 0 then
		if now ~= 'always' then
			held_keep_open = now
			mp.set_property('file-local-options/keep-open', 'always')
		end
	elseif held_keep_open ~= nil then
		if now == 'always' then
			mp.set_property('file-local-options/keep-open', held_keep_open)
		end
		held_keep_open = nil
	end
end

--- Moves the queued entries right behind the current one, in their order: autoload adding a folder's files, the
--- user going back in the playlist, or a put-back entry may have left them elsewhere.
local function pin()
	local list, current = playlist()
	if not current then
		return
	end
	for k, item in ipairs(items) do
		local at = index_of(list, item.id)
		local want = current + k
		if at and at ~= want then
			-- playlist-move takes the place of the entry at its second index: one further when moving down
			mp.commandv('playlist-move', at - 1, at > want and want - 1 or want)
			list, current = playlist()
			if not current then
				return
			end
		end
	end
end

--- loadfile for an item. Its options only when it has some: mpv takes an empty Lua table for an array, which loadfile's
--- key-value options refuse, and the whole command fails.
---@param item QueueItem
---@param flags string
---@param index integer|nil
---@return any nil when it failed
local function loadfile(item, flags, index)
	local command = { name = 'loadfile', url = item.url, flags = flags, index = index }
	if item.options and next(item.options) ~= nil then
		command.options = item.options
	end
	return mp.command_native(command)
end

--- Loads an item into the playlist at a 0-based index and takes its new entry id.
---@param item QueueItem
---@param index integer
---@return boolean
local function insert(item, index)
	local loaded = loadfile(item, 'insert-at', index)
	-- the id mpv gave it, not the one at that place now: another script may have changed the playlist since
	item.id = type(loaded) == 'table' and tonumber(loaded.playlist_entry_id) or nil
	return item.id ~= nil
end

--- Puts every item back behind the entry that plays, after a replace. Another replace can come while it does
--- (faststream-hls.lua puts a stream back within milliseconds): what went in before it is gone too and goes in again,
--- what went in after it is there already.
---@param list QueueItem[]
---@return QueueItem[] the items that are in the playlist now
local function insert_all(list)
	local kept = list
	for _ = 1, 5 do
		local _, current = playlist()
		if not current then
			return kept -- between two files: the next look at the playlist goes on
		end
		local inserted, before = {}, current -- the place (1-based) of the entry the next item goes behind
		for _, item in ipairs(kept) do
			local at = item.id and index_of(playlist(), item.id)
			if at or insert(item, before) then
				before = at or before + 1
				inserted[#inserted + 1] = item
			end
		end
		kept = inserted
		local now, there = playlist(), true
		for _, item in ipairs(kept) do
			there = there and index_of(now, item.id) ~= nil
		end
		if there then
			return kept
		end
	end
	return kept
end

local cancel_countdown, follow_end -- (below)
local at_end = false -- what plays stands at its end (eof-reached), as last seen

--- Follows mpv's playlist: an item that plays now leaves the queue, one the user removed (uosc's playlist) too, and a
--- replace of what plays (its entry gone, a new one current) is undone for the queue: its items go back behind it. One
--- added while the replace came is there already; the others must not count as removed by the user.
local function sync()
	local list, current = playlist()
	if #list == 0 then
		-- a replace passes through an empty playlist; idle with nothing is handled below (on_idle). The playlist's next
		-- file is gone with it: the card must not stay up with it (the queue is kept for the replace)
		if shown_next and #items == 0 then
			publish()
		end
		return
	end
	local ids = {}
	for _, entry in ipairs(list) do
		ids[entry.id] = true
	end
	local current_id = current and list[current].id or nil
	local missing = false
	for _, item in ipairs(items) do
		missing = missing or not (item.id and ids[item.id])
	end
	local replaced = missing
		and last_current ~= nil
		and not ids[last_current]
		and current_id ~= nil
		and not last_ids[current_id]
	local kept = {}
	for _, item in ipairs(items) do
		if item.id == current_id then
			-- it plays now: no longer waiting
		elseif item.id and ids[item.id] then
			kept[#kept + 1] = item
		elseif replaced then
			item.id = nil
			kept[#kept + 1] = item
		end
	end
	local changed = #kept ~= #items
	items = kept
	if replaced and current then
		items = insert_all(items)
		list, current = playlist()
		ids = {}
		for _, entry in ipairs(list) do
			ids[entry.id] = true
		end
		if #items > 0 and not ids[items[1].id] then
			-- replaced once more: what played last stays as it was, so that the next look sees that too
			publish()
			return
		end
		changed = true
	end
	last_ids, last_current = ids, current and list[current].id or nil
	pin()
	update_keep_open()
	if changed then
		publish()
		follow_end()
	else
		-- the playlist's next entry changed (autoload added the folder, another entry plays): the card follows
		local up = upcoming()
		if (up and up.id) ~= (shown_next and shown_next.id) or (up and up.path) ~= (shown_next and shown_next.path) then
			publish()
		end
	end
end

---@param item QueueItem
---@param place integer|nil one that goes back where it was, also into a full queue; else behind the others
---@return boolean
local function add(item, place)
	if not place and #items >= o.max_items then
		mp.commandv('script-message-to', 'notify', 'show', 'queue', 'Queue full', o.max_items .. ' are waiting', '3')
		return false
	end
	for _, other in ipairs(items) do
		if other.url == item.url then
			-- already waiting: the panel shows where
			last_added = { id = other.id, at = mp.get_time() }
			publish()
			return false
		end
	end
	local list, current = playlist()
	local at = math.min(place or #items + 1, #items + 1)
	local index = (current or #list) + at - 1 -- 0-based: behind the current entry and those before it in the queue
	if not current and #list == 0 then
		-- nothing loaded: it simply plays
		loadfile(item, 'replace')
		return true
	end
	if not current and mp.get_property_native('idle-active') then
		-- idle with entries that did not open: nothing plays that it could wait behind
		return loadfile(item, 'append-play') ~= nil
	end
	item.added = mp.get_time()
	if not insert(item, index) then
		return false
	end
	table.insert(items, at, item)
	if not place then
		last_added = { id = item.id, at = item.added }
	end
	last_ids[item.id] = true
	pin()
	update_keep_open()
	publish()
	follow_end()
	return true
end

-- FastStream's helper, for "Add to queue": the stream as play would load it, with its per-file options as JSON
-- (headers, title, start, subtitle files, a playlist package's demuxer options).
mp.register_script_message('add-stream', function(url, options_json)
	if type(url) ~= 'string' or url == '' then
		return
	end
	local options = options_json and utils.parse_json(options_json)
	if type(options) ~= 'table' then
		options = {}
	end
	local clean = {}
	for name, value in pairs(options) do
		if type(name) == 'string' and type(value) == 'string' then
			clean[name] = value
		end
	end
	local title = clean['force-media-title']
	add({
		url = url,
		options = clean,
		title = (title and title ~= '') and title or site_of(url),
		detail = site_of(url),
		kind = 'stream',
	})
end)

-- single-instance.lua, for "Add to queue": local files, in the order they were opened
mp.register_script_message('add-files', function(...)
	for _, file in ipairs({ ... }) do
		if file ~= '' then
			add({ url = file, title = file_title(file), detail = folder_name(file), kind = 'file' })
		end
	end
end)

---@param id integer
---@return integer|nil, QueueItem|nil
local function find(id)
	id = tonumber(id)
	for i, item in ipairs(items) do
		if item.id == id then
			return i, item
		end
	end
end

--- Plays a queued item now: the others stay queued behind it.
---@param id integer
local function play_now(id)
	local i, item = find(id)
	if not item then
		return
	end
	table.remove(items, i)
	table.insert(items, 1, item)
	pin()
	local _, current = playlist()
	cancel_countdown(false)
	-- the next file starts: no countdown for this end any more, whatever the playlist observer sees first
	at_end = false
	if current then
		mp.commandv('playlist-play-index', current) -- 0-based: the entry right behind the current one
	end
end

---@param id integer
---@return QueueItem|nil, integer|nil the item and the place it had
local function remove(id)
	local i, item = find(id)
	if not item then
		return nil, nil
	end
	table.remove(items, i)
	local list = playlist()
	local at = index_of(list, item.id)
	if at then
		mp.commandv('playlist-remove', at - 1)
	end
	update_keep_open()
	publish()
	follow_end()
	return item, i
end

--- Whether an item can play in a window of its own: a file always, a stream while FastStream is there to send it. Read
--- now: a helper that is gone tells no observer.
---@param item QueueItem
---@return boolean
local function opens(item)
	return item.kind == 'file'
		or (
			mp.get_property_native(CONNECTED) == true
			and mp.get_property_native(OPENS_QUEUED) == true
			and (beat_at == nil or mp.get_time() - beat_at <= o.heartbeat_stale)
		)
end

--- Back where it was: behind the last one still there that came before it, else before the first one that came after
--- it, else at its old place.
---@param item QueueItem
---@param place integer
---@param ahead table<QueueItem, boolean>
---@param behind table<QueueItem, boolean>
local function put_back(item, place, ahead, behind)
	local after, before
	for i, other in ipairs(items) do
		after = ahead[other] and i + 1 or after
		before = before or (behind[other] and i)
	end
	place = after or before or place
	item.id = nil
	add(item, place)
	mp.commandv('script-message-to', 'notify', 'show', 'queue', 'The new window did not open', item.title, '6')
end

--- The answer of FastStream (a stream) or single-instance.lua (a file).
---@param token string|nil
---@param result string|nil "ok": its new window opens
local function window_done(token, result)
	local gone = token and leaving[token]
	if not token or not gone then
		-- its window opened after all: here it would play once more
		local item = token and result == 'ok' and late[token]
		if token and item then
			late[token] = nil
			if item.id and find(item.id) then
				remove(item.id)
			end
			-- told once more meanwhile: whatever comes of that, it does not come back
			for other, again in pairs(leaving) do
				if again.item == item then
					again.timer:kill()
					leaving[other] = nil
				end
			end
			publish()
		end
		return
	end
	leaving[token] = nil
	gone.timer:kill()
	if result ~= 'ok' then
		put_back(gone.item, gone.place, gone.ahead, gone.behind)
	end
	publish()
end

--- Plays a queued item in a new window. It leaves the queue at once: a countdown would start it here too.
---@param id integer
local function open_window(id)
	local _, wanted = find(id)
	local list, current = playlist()
	if not wanted or not opens(wanted) or (current and list[current].id == wanted.id) then
		return
	end
	local item, place = remove(id)
	if not item or not place then
		return
	end
	windows = windows + 1
	local token = tostring(windows)
	local ahead, behind = {}, {}
	for i, other in ipairs(items) do
		(i < place and ahead or behind)[other] = true
	end
	-- the others on their way have their place too: either may come back first, or not at all
	local function join(set, more)
		for other in pairs(more) do
			set[other] = true
		end
	end
	for _, gone in pairs(leaving) do
		if gone.behind[item] then
			ahead[gone.item] = true
			join(gone.behind, behind)
		elseif gone.ahead[item] then
			behind[gone.item] = true
			join(gone.ahead, ahead)
		end
	end
	leaving[token] = {
		item = item,
		place = place,
		ahead = ahead,
		behind = behind,
		timer = mp.add_timeout(o.window_seconds, function()
			late[token] = item
			window_done(token, 'failed')
		end),
	}
	publish()
	if item.kind == 'stream' then
		-- a broadcast: FastStream's helper hears it as a client-message
		mp.commandv('script-message', 'faststream-queue-window', token, item.url)
	elseif not mp.commandv('script-message-to', o.window_script, 'new-window', item.url, token) then
		window_done(token, 'failed')
	end
end

mp.register_script_message('faststream-queue-window-done', window_done)

local function clear()
	local gone = items
	items = {}
	for _, item in ipairs(gone) do
		local at = index_of(playlist(), item.id)
		if at then
			mp.commandv('playlist-remove', at - 1)
		end
	end
	cancel_countdown(false)
	update_keep_open()
	publish()
end

--- Moves a queued item to another place in the queue (1 = next).
---@param id integer
---@param to integer
local function move(id, to)
	local i, item = find(id)
	to = math.floor(tonumber(to) or 0)
	if not item or to < 1 then
		return
	end
	to = math.min(to, #items)
	if to == i then
		return
	end
	table.remove(items, i)
	table.insert(items, to, item)
	pin()
	publish()
	follow_end()
end

--- A click on the card of the playlist's next file (nothing queued): it plays now.
local function play_upcoming()
	local up = upcoming()
	if not up or up.queued then
		return
	end
	local at = index_of(playlist(), up.id)
	if at then
		mp.commandv('playlist-play-index', at - 1)
	end
end

-- The media key Next (faststream-episodes.lua): the first one now, before any countdown ends.
mp.register_script_message('play-next', function()
	if items[1] then
		play_now(items[1].id)
	end
end)
mp.register_script_message('play', play_now)
mp.register_script_message('remove', remove)
mp.register_script_message('open-window', open_window)
mp.register_script_message('clear', clear)
mp.register_script_message('move', move)

--- The countdown's seconds: FastStream's autoplay setting while its helper follows this window, else the default.
---@return integer
local function countdown_seconds()
	-- (one value: a property not there comes with an error text, which tonumber takes for a base)
	local seconds = tonumber((mp.get_property_native(COUNTDOWN_SETTING)))
	if not seconds or seconds ~= seconds or seconds < 0 then
		seconds = o.countdown_seconds
	end
	return math.floor(math.min(seconds, MAX_COUNTDOWN))
end

local function show_countdown()
	if not countdown then
		return
	end
	local left = math.max(0, countdown.left)
	mp.commandv(
		'script-message-to',
		'notify',
		'show',
		'queue',
		string.format('Up next in %d s', math.ceil(left)),
		countdown.item.title .. ' (Space: stop)',
		'0',
		tostring(1 - left / countdown.total)
	)
end

---@param stopped boolean the user stopped it: say so
cancel_countdown = function(stopped)
	local was = countdown
	if not was then
		return
	end
	countdown = nil
	was.timer:kill()
	if stopped then
		stopped_at = mp.get_property_number('playlist-pos')
		mp.commandv(
			'script-message-to',
			'notify',
			'show',
			'queue',
			'Up next stopped',
			was.item.title .. ': a click on it in the queue plays it',
			'4'
		)
	else
		mp.commandv('script-message-to', 'notify', 'hide', 'queue')
	end
	publish()
end

local function start_countdown()
	local item = items[1]
	if countdown or not item then
		return
	end
	local seconds = countdown_seconds()
	if seconds == 0 then
		play_now(item.id)
		return
	end
	local tick = 0.25
	countdown = { total = seconds, left = seconds, item = item }
	countdown.timer = mp.add_periodic_timer(tick, function()
		if not countdown then
			return
		end
		countdown.left = countdown.left - tick
		if countdown.left <= 0 then
			local next_item = countdown.item
			cancel_countdown(false)
			play_now(next_item.id)
			return
		end
		show_countdown()
		publish()
	end)
	show_countdown()
	publish()
end

--- After the queue or the end changed: at the end of what plays (not the end the user stopped it at) the countdown is
--- for the queue's first item, its time left kept when that item changed (moved, removed); with nothing queued, none.
--- The end is an edge: an item queued, moved or removed while mpv already stands there counts down from here.
follow_end = function()
	if #items == 0 then
		cancel_countdown(false)
		return
	end
	if countdown then
		if countdown.item ~= items[1] then
			countdown.item = items[1]
			show_countdown()
			publish()
		end
		return
	end
	if at_end and stopped_at ~= mp.get_property_number('playlist-pos') then
		start_countdown()
	end
end

-- The end of what plays, held by keep-open=always while something is queued: the countdown starts. Not again at the
-- end the user stopped it at; leaving the end (a seek back) ends it without a word.
mp.observe_property('eof-reached', 'bool', function(_, ended)
	at_end = ended == true
	if at_end then
		follow_end()
	else
		cancel_countdown(false)
	end
end)

-- Space and a click on the video (input.conf sends faststream-pause with the pause): as for FastStream's autoplay.
mp.register_script_message('faststream-pause', function()
	if countdown then
		cancel_countdown(true)
	end
end)

mp.register_event('start-file', function()
	stopped_at = nil
	at_end = false
	cancel_countdown(false)
end)

mp.observe_property('playlist', 'native', sync)
mp.observe_property('loop-playlist', 'native', function()
	publish()
end)

-- Stopped with nothing left (the playlist cleared, stop): there is nothing to queue behind any more.
mp.observe_property('idle-active', 'bool', function(_, idle)
	if idle and mp.get_property_number('playlist-count', 0) == 0 and #items > 0 then
		items = {}
		last_ids, last_current = {}, nil
		cancel_countdown(false)
		update_keep_open()
		publish()
	end
end)

panel = dofile(mp.get_script_directory() .. '/panel.lua')({
	play = play_now,
	remove = remove,
	opens = opens,
	window = open_window,
	clear = clear,
	move = move,
	next = play_upcoming,
})

-- a row's button comes and goes with FastStream
mp.observe_property(CONNECTED, 'native', publish)
mp.observe_property(OPENS_QUEUED, 'native', publish)
mp.observe_property(HEARTBEAT, 'native', function(_, value)
	if value ~= nil then
		beat_at = mp.get_time()
	end
end)

publish()
