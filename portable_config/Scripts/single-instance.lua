-- single-instance.lua - a file opened from Explorer while another plays: the
-- old one plays on, and banners ask where the new one goes - here, in its
-- place, behind it in the queue (queue/main.lua), or to a new window that plays
-- in front. One opened while they ask waits its turn and gets banners of its own.
-- With the bar's ask-where button off (settings.lua), it plays here at once.
-- The queue's list opens a file's new window here too.

local mp = require('mp')
local utils = require('mp.utils')
local clicks = dofile(mp.command_native({ 'expand-path', '~~/script-modules/banner-click.lua' }))
local ask = dofile(mp.command_native({ 'expand-path', '~~/script-modules/ask-where.lua' }))

local o = {
	banner_seconds = 15, -- how long the choice is offered; no click: into the queue if there is one, else nothing
}
require('mp.options').read_options(o, 'single_instance')

-- the banners, by the choice each one is
local BANNERS = { here = 'single-instance', queue = 'single-instance-queue', window = 'single-instance-window' }
local STATE = 'user-data/single-instance'
-- a title in a banner's detail line, in bytes
local TITLE_BYTES = 50
-- files opened together come in one hand-off; one whose launcher came late follows within a second (mpv-single.cs
-- TogetherMs)
local BURST_SECONDS = 1

-- how long a file loaded here may take to play before the next one is asked about all the same
local START_SECONDS = 2

-- how long autoload.lua gets to hear that its option changed, before the file starts
local HEAR_SECONDS = 0.03

---@class Burst files opened together
---@field files string[]
---@field old {path: string, title: string}|nil what plays while the banners ask
---@field waited boolean|nil the banners asked about another one before
---@field went string|nil the choice taken: here, queue or window
---@field ahead integer|nil how many its queue banner says are before it
---@field timer table|nil its new window starts once the burst is in

local offer ---@type Burst|nil the banners ask about it
local waiting = {} ---@type Burst[] opened meanwhile: asked about in turn
local newest ---@type Burst|nil the last one opened: a file opened together with it goes where it goes
local leaving ---@type Burst|nil "Play in a new window" taken, its last files may still come
local coming -- {path, timer, id}: loaded here, not playing yet; id: its playlist entry
local expiry -- the timer that ends the offer with its banners
local switch -- the timer that ends it once the ask-where button is off
local banners -- (below) their clicks (banner-click.lua)
local marked = {} ---@type table<integer, boolean> the playlist entries (id) that are a selection marked in Explorer
local folder_off = false -- autoload.lua is switched off for it
local folder_was ---@type string|nil autoload.lua's own disabled option before that
local last_open = 0 -- mp.get_time() of the last hand-off
local launcher = mp.command_native({ 'expand-path', '~~exe_dir/mpv-single.exe' })
local spawned

local function publish()
	mp.set_property_native(STATE, {
		offer = offer and { old = offer.old.path, files = offer.files } or nil,
		waiting = #waiting,
		spawned = spawned,
	})
end

-- mpv turns a local path's / into \ (Windows), and Windows paths ignore case
local function same(a, b)
	return a ~= nil and b ~= nil and a:gsub('/', '\\'):lower() == b:gsub('/', '\\'):lower()
end

local function listed(list, path)
	for _, entry in ipairs(list) do
		if same(entry, path) then
			return true
		end
	end
	return false
end

local function shorten(s)
	if #s <= TITLE_BYTES then
		return s
	end
	local cut = TITLE_BYTES
	-- not inside a UTF-8 sequence: continuation bytes are 0x80-0xBF
	while cut > 1 and s:byte(cut + 1) and s:byte(cut + 1) >= 0x80 and s:byte(cut + 1) < 0xC0 do
		cut = cut - 1
	end
	return s:sub(1, cut) .. '…'
end

-- the new files as a banner names them: the first one's name, and how many more
local function named(files)
	local name = shorten(files[1]:match('[^/\\]+$') or files[1])
	return #files > 1 and string.format('%s and %d more', name, #files - 1) or name
end

--- What plays, which a replace would end; false when nothing would be lost by replacing it (idle, or stopped at its
--- end); nil while a file is on its way into the player: known in a moment.
---@return {path: string, title: string}|false|nil
local function playing()
	if coming then
		return nil
	end
	if mp.get_property_native('idle-active') or mp.get_property_native('eof-reached') then
		return false
	end
	local path = mp.get_property('path')
	return path and { path = path, title = mp.get_property('media-title') or path } or nil
end

--- How many wait in the queue; nil without queue/main.lua (no queue banner then).
---@return integer|nil
local function queued()
	local state = mp.get_property_native('user-data/queue')
	return type(state) == 'table' and tonumber(state.count) or nil
end

---@param current Burst
local function show_banners(current)
	local seconds = tostring(o.banner_seconds)
	local old = shorten(current.old.title)
	mp.commandv(
		'script-message-to',
		'notify',
		'show',
		BANNERS.here,
		'Play here',
		named(current.files) .. ', in place of ' .. old,
		seconds
	)
	local ahead = queued()
	current.ahead = ahead
	if ahead then
		mp.commandv(
			'script-message-to',
			'notify',
			'show',
			BANNERS.queue,
			'Add to queue',
			ahead == 0 and ('Plays after ' .. old) or string.format('Plays after the %d in the queue', ahead),
			seconds
		)
	end
	mp.commandv(
		'script-message-to',
		'notify',
		'show',
		BANNERS.window,
		'Play in a new window',
		old .. ' plays on',
		seconds
	)
end

local choose -- (below) a banner's choice
local ask_no_more -- (below) the ask-where button went off

---@param new Burst|nil
local function set_offer(new)
	if expiry then
		expiry:kill()
		switch:kill()
		expiry, switch = nil, nil
	end
	if offer and not new then
		banners.stop()
		for _, id in pairs(BANNERS) do
			mp.commandv('script-message-to', 'notify', 'hide', id)
		end
	end
	offer = new
	if new then
		if new.waited then
			-- a click on its way was meant for the one before
			banners.hold()
		end
		banners.watch()
		show_banners(new)
		-- left alone: into the queue where it is offered (the owner, 2026-11-25; its x in the panel takes it out
		-- again), else nothing changes
		expiry = mp.add_timeout(o.banner_seconds, function()
			choose(queued() and 'queue' or 'none')
		end)
		switch = ask.when_off(ask_no_more)
	end
	publish()
end

local look, ask_next -- (below)

--- The files opened while others play that nothing is decided about yet, in their order.
---@return Burst[]
local function undecided()
	local list = { offer }
	for _, burst in ipairs(waiting) do
		list[#list + 1] = burst
	end
	return list
end

local function arrived()
	if coming then
		coming.timer:kill()
		coming = nil
		look()
	end
end

---@param burst Burst
local function play_here(burst)
	burst.went = 'here'
	marked = {}
	if coming then
		coming.timer:kill()
	end
	coming = { path = burst.files[1], timer = mp.add_timeout(START_SECONDS, arrived) }
	for i, file in ipairs(burst.files) do
		local entry = mp.command_native({ 'loadfile', file, i == 1 and 'replace' or 'append' })
		local id = entry and entry.playlist_entry_id
		if i == 1 then
			coming.id = id
		end
		if id and burst.files[2] then
			marked[id] = true
		end
	end
end

---@param burst Burst
local function to_queue(burst)
	burst.went = 'queue'
	mp.commandv('script-message-to', 'queue', 'add-files', unpack(burst.files))
end

---@param files string[]
local function append_here(files)
	-- not twice: autoload.lua queued the first file's folder before these came
	local queued_here = {}
	for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
		queued_here[i] = entry.filename
	end
	for _, file in ipairs(files) do
		if not listed(queued_here, file) then
			local entry = mp.command_native({ 'loadfile', file, 'append' })
			if next(marked) and entry and entry.playlist_entry_id then
				marked[entry.playlist_entry_id] = true
			end
		end
	end
end

--- Asks about the next one, once what plays is known: its title is on the banners.
ask_next = function()
	if offer or not waiting[1] then
		return
	end
	local old = playing()
	if old == nil then
		return
	end
	local burst = table.remove(waiting, 1)
	if old and same(old.path, burst.files[1]) then
		-- opened twice while this mpv started
		burst.went = 'here'
		append_here(burst.files)
		publish()
		ask_next()
	elseif old then
		burst.old = old
		set_offer(burst)
	else
		play_here(burst)
		publish()
	end
end

-- what plays has changed: at its end (keep-open) or gone idle there is nothing to lose any more, and the offered files
-- play here
look = function()
	local burst = offer
	if not burst then
		ask_next()
	elseif playing() == false then
		set_offer(nil)
		play_here(burst)
	end
end

ask_no_more = function()
	local left = undecided()
	waiting = {}
	set_offer(nil)
	for _, burst in ipairs(left) do
		if queued() then
			to_queue(burst)
		else
			burst.went = 'none'
		end
	end
end

--- Starts a new mpv for the files: a window that plays. One minimized from its start has no size, and mpv's Vulkan
--- output cannot start in it (mpv ends the file).
---@param files string[]
---@param done fun(started: boolean)
local function spawn(files, done)
	local args = { launcher, '--new-window', '--', unpack(files) }
	spawned = args
	publish()
	-- the launcher starts mpv.com beside it, and says nothing here when that is gone
	if not utils.file_info((launcher:gsub('[^/\\]+$', 'mpv.com'))) then
		done(false)
		return
	end
	mp.command_native_async({
		name = 'subprocess',
		args = args,
		detach = true,
		playback_only = false,
	}, function(ok, res)
		done(ok and type(res) == 'table' and (res.error_string or '') == '')
	end)
end

local function start_window()
	local going = leaving
	if not going then
		return
	end
	if going.timer then
		going.timer:kill()
	end
	leaving = nil
	spawn(going.files, function(started)
		if started then
			return
		end
		local detail = 'mpv-single.exe could not be started'
		if queued() then
			to_queue(going)
			detail = detail .. ': added to the queue'
		end
		mp.commandv(
			'script-message-to',
			'notify',
			'show',
			'single-instance-failed',
			'The new window did not open',
			detail,
			'6'
		)
	end)
end

-- the new window once its burst is in: a file of it that came later would stay here
local function start_window_later()
	local going = leaving
	if not going then
		return
	end
	if going.timer then
		going.timer:kill()
	end
	local wait = last_open + BURST_SECONDS - mp.get_time()
	if going == newest and wait > 0 then
		going.timer = mp.add_timeout(wait, start_window)
	else
		start_window()
	end
end

---@param burst Burst
---@param files string[]
local function join(burst, files)
	for _, file in ipairs(files) do
		if not listed(burst.files, file) then
			burst.files[#burst.files + 1] = file
		end
	end
end

-- files opened together with the last one: they go where that one goes
---@param files string[]
local function open_with(files)
	local burst = newest
	if burst and not burst.went then
		join(burst, files)
		if burst == offer then
			show_banners(burst)
		end
		publish()
		return
	end
	if burst and burst == leaving then
		join(burst, files)
		start_window_later()
		return
	end
	if burst and burst.went == 'queue' then
		mp.commandv('script-message-to', 'queue', 'add-files', unpack(files))
		return
	end
	append_here(files)
end

local function open(mode, from, ...)
	local files = { ... }
	if #files == 0 then
		return
	end
	last_open = mp.get_time()
	if from and from ~= '' then
		launcher = from
	end
	if mode == 'append' then
		open_with(files)
		return
	end
	-- a new burst: the window chosen for the last one starts now, with what came of it
	start_window()
	local burst = { files = files }
	if not ask.asking() then
		ask_no_more()
		newest = burst
		play_here(burst)
		return
	end
	-- opened again while it is asked about or waits: once, and its banners stay their time from now
	for _, again in ipairs(undecided()) do
		if same(again.files[1], files[1]) then
			newest = again
			join(again, files)
			if again == offer then
				set_offer(again)
			end
			return
		end
	end
	newest = burst
	local old = playing()
	if old and same(old.path, files[1]) then
		play_here(burst)
		return
	end
	burst.waited = offer ~= nil or #waiting > 0
	waiting[#waiting + 1] = burst
	ask_next()
	publish()
end

-- here: the offered files in place of what plays; queue: behind it, in the queue;
-- window: the launcher starts a new mpv for them, which plays in front. Then the next one is asked about.
choose = function(choice)
	local taken = offer
	if not taken or (choice ~= 'none' and not BANNERS[choice]) or (choice == 'queue' and not queued()) then
		return
	end
	set_offer(nil)
	taken.went = choice
	if choice == 'here' then
		play_here(taken)
	elseif choice == 'queue' then
		to_queue(taken)
	elseif choice == 'window' then
		start_window() -- (a window chosen a moment before, for other files)
		leaving = taken
		start_window_later()
	end
	ask_next()
end

--- A file of the queue's list (queue/main.lua) in a window of its own. It hears whether that started: it puts the file
--- back where it was if not.
---@param file string
---@param token string
local function new_window(file, token)
	if not file or not token then
		return
	end
	spawn({ file }, function(started)
		mp.commandv('script-message-to', 'queue', 'faststream-queue-window-done', token, started and 'ok' or 'failed')
	end)
end

banners = clicks.new('single-instance-click', BANNERS, choose)

--- Whether an entry of a selection marked in Explorer is still in the playlist.
---@return boolean
local function plays_marked()
	for _, entry in ipairs(next(marked) and mp.get_property_native('playlist') or {}) do
		if marked[entry.id] then
			return true
		end
	end
	return false
end

-- Files marked together are the whole playlist. autoload.lua leaves a playlist alone only in a window where it has
-- added no folder yet, and while more than one file is left in it; after that it adds what it has not added before (the
-- other songs beside a video, a file new in the folder), so it is switched off for as long as one of the marked files is listed. The hook holds the file back
-- until autoload.lua has heard it (it adds at start-file).
mp.add_hook('on_before_start_file', 50, function(hook)
	local off = plays_marked()
	if not off then
		marked = {}
	end
	if off == folder_off then
		return
	end
	folder_off = off
	if off then
		folder_was = (mp.get_property_native('script-opts') or {})['autoload-disabled']
		mp.commandv('change-list', 'script-opts', 'append', 'autoload-disabled=yes')
	elseif folder_was then
		mp.commandv('change-list', 'script-opts', 'append', 'autoload-disabled=' .. folder_was)
	else
		mp.commandv('change-list', 'script-opts', 'remove', 'autoload-disabled')
	end
	hook:defer()
	mp.add_timeout(HEAR_SECONDS, function()
		hook:cont()
	end)
end)

mp.register_event('file-loaded', function()
	if coming and same(mp.get_property('path'), coming.path) then
		arrived()
	end
end)
mp.register_event('end-file', function(event)
	if event.reason == 'error' then
		arrived()
	end
end)
-- something else took its place before it played (a newer entry has a higher id): not waited for any longer
mp.register_event('start-file', function(event)
	if coming and coming.id and event.playlist_entry_id > coming.id then
		arrived()
	end
end)
for _, name in ipairs({ 'path', 'idle-active', 'eof-reached' }) do
	mp.observe_property(name, 'native', function()
		look()
	end)
end
-- the queue banner says how many are before it: the one asked about before may just have joined them
mp.observe_property('user-data/queue', 'native', function()
	if offer and offer.ahead ~= queued() then
		show_banners(offer)
	end
end)

-- the launcher starts a new mpv with the marked files on its command line: they are in the playlist already
local at_start = mp.get_property_native('playlist') or {}
if #at_start > 1 then
	for _, entry in ipairs(at_start) do
		marked[entry.id] = true
	end
end

mp.register_script_message('open', open)
-- a banner's click without a pointer (tests): here, queue or window
mp.register_script_message('choose', choose)
mp.register_script_message('new-window', new_window)

publish()
