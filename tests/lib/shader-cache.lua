-- tests/lib/shader-cache.lua - shared by the shader-cache tests. The startup
-- check starts with the player and the warm-up runs in the background after the
-- video starts, so this records user-data/shader-cache and the start of
-- playback from the moment mpv loads the test script.
local utils = require('mp.utils')

local R = { states = {}, t = {}, info = {}, t0 = mp.get_time() }

mp.observe_property('user-data/shader-cache', 'native', function(_, v)
	if type(v) ~= 'table' then
		return
	end
	R.info = v
	if v.state and R.states[#R.states] ~= v.state then
		R.states[#R.states + 1] = v.state
		R.t[v.state] = R.t[v.state] or mp.get_time()
	end
end)
mp.register_event('playback-restart', function()
	R.t.playing = R.t.playing or mp.get_time()
end)

function R.saw(state)
	return R.t[state] ~= nil
end

function R.seq()
	return table.concat(R.states, ' > ')
end

-- H.run's body starts 0.3 s after file-loaded; with the real renderer the
-- first frame (window, chain) can come later than that. Call before any
-- check that reads R.t.playing.
function R.wait_playing(H, timeout)
	return H.wait_until(function()
		return R.t.playing ~= nil
	end, timeout or 15)
end

-- Waits for the background warm-up to end (done, failed or timeout).
local ENDS = { done = true, failed = true, timeout = true }
function R.wait_end(H, timeout)
	H.wait_until(function()
		return ENDS[R.info.state] ~= nil
	end, timeout or 30)
	return R.info.state
end

-- Seconds from the script's load until playback started.
function R.until_playing()
	return R.t.playing and (R.t.playing - R.t0) or math.huge
end

-- the folder main.lua uses: --gpu-shader-cache-dir, else ~~cache/
local dir_opt = mp.get_property('options/gpu-shader-cache-dir', '')
local cache = mp.command_native({ 'expand-path', dir_opt ~= '' and dir_opt or '~~cache/' })
function R.path(name)
	return utils.join_path(cache, name)
end

function R.exists(name)
	return utils.file_info(R.path(name)) ~= nil
end

-- main.lua's control files, all gone once no warm-up runs
function R.leftovers()
	local left = {}
	for _, f in ipairs({ 'lock', 'progress', 'args' }) do
		if R.exists('shader-warmup.' .. f) then
			left[#left + 1] = 'shader-warmup.' .. f
		end
	end
	return left
end

function R.read_stamp()
	local f = io.open(R.path('shader-warmup.stamp'), 'r')
	if not f then
		return nil
	end
	local t = {}
	for line in f:lines() do
		local k, v = line:match('^([%w_]+)=(.*)$')
		if k then
			t[k] = v
		end
	end
	f:close()
	return t
end

-- Rewrites the stamp from the fingerprint the check saw, with `changes`
-- applied - how a phase sets up the next process's situation.
function R.write_stamp(changes)
	local fp = R.info.fingerprint or {}
	local t = {
		libplacebo = fp.libplacebo,
		driver = fp.driver,
		config = fp.config,
		warmup = fp.warmup,
		mpv = fp.mpv,
		files = '0',
	}
	for k, v in pairs(changes or {}) do
		t[k] = v
	end
	local f = assert(io.open(R.path('shader-warmup.stamp'), 'w'))
	for _, k in ipairs({ 'libplacebo', 'driver', 'config', 'warmup', 'mpv', 'files' }) do
		f:write(k, '=', tostring(t[k]), '\n')
	end
	-- the screen it was warmed on, only when a test names one
	if t.display then
		f:write('display=', t.display, '\n')
	end
	f:close()
end

-- mpv's own objects in the folder (shader_<16 hex>), as main.lua counts them
function R.count_objects()
	local n = 0
	for _, f in ipairs(utils.readdir(cache, 'files') or {}) do
		if #f == 23 and f:match('^shader_%x+$') then
			n = n + 1
		end
	end
	return n
end

-- The folder as mpv's own cleanup leaves it (fingerprint.lua MPV_TRIM_FLOOR): made-up 3 MiB objects (the
-- size of the largest real ones) until mpv's objects add up to just under its 128 MiB limit. Named
-- shader_7e57... so a later process finds them (R.remove_fill). Returns how many it wrote.
local FILL_PREFIX = 'shader_7e57'
function R.fill_to_mpv_limit()
	local size, keep = 3 * 1024 * 1024, 126 * 1024 * 1024
	local total = 0
	for _, f in ipairs(utils.readdir(cache, 'files') or {}) do
		if #f == 23 and f:match('^shader_%x+$') then
			total = total + ((utils.file_info(R.path(f)) or {}).size or 0)
		end
	end
	local chunk = string.rep('\0', 1024 * 1024)
	local n = 0
	while total + size <= keep do
		n = n + 1
		local f = assert(io.open(R.path(string.format('%s%012x', FILL_PREFIX, n)), 'wb'))
		for _ = 1, size / #chunk do
			f:write(chunk)
		end
		f:close()
		total = total + size
	end
	return n
end

function R.remove_fill()
	local removed = 0
	for _, f in ipairs(utils.readdir(cache, 'files') or {}) do
		if f:sub(1, #FILL_PREFIX) == FILL_PREFIX and os.remove(R.path(f)) then
			removed = removed + 1
		end
	end
	return removed
end

-- A made-up cache object, as mpv writes one per compiled shader - how the
-- rebuild test fakes one (a --vo=null player compiles nothing).
function R.fake_object()
	local name = string.format('shader_%08x%08x', os.time() % 4294967296, math.random(0, 2147483647))
	local f = assert(io.open(R.path(name), 'wb'))
	f:write('test')
	f:close()
	return name
end

return R
