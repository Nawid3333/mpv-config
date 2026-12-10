-- fingerprint.lua - what the shader cache has to match, and the stamp of what it was warmed for. Loaded with dofile().
local utils = require('mp.utils')

local M = {}

-- Bump when warmup.lua's clip matrix or way of drawing changes, so every
-- cache is re-warmed.
M.WARMUP_VERSION = 6

-- In the cache folder, so clearing the cache clears the stamp; mpv's cleanup deletes only shader_/icc_ files.
M.STAMP = 'shader-warmup.stamp'
M.FAILED = 'shader-warmup.failed'
M.LOCK = 'shader-warmup.lock'
M.INTERRUPTED = 'shader-warmup.interrupted'

M.REASONS = {
	stamp = 'first run, or the shader cache was cleared',
	files = 'part of the shader cache was deleted',
	libplacebo = 'mpv was updated with a new libplacebo',
	driver = 'the GPU driver changed',
	warmup = 'the warm-up itself was updated',
	shaders = 'shaders or presets changed',
	mpv = 'mpv was updated',
	manual = 'rebuild chosen in the menu',
	display = 'mpv is on another screen size',
}

-- Same resolution as vo_gpu_next.c cache_init(): the option, else ~~cache/.
function M.cache_dir()
	local dir = mp.get_property('options/gpu-shader-cache-dir', '')
	if dir == '' then
		dir = '~~cache/'
	end
	return mp.command_native({ 'expand-path', dir })
end

function M.path(name)
	return utils.join_path(M.cache_dir(), name)
end

-- mpv's own objects: shader_<16 hex>, the only files its cleanup counts and deletes.
local function cache_objects()
	local names = {}
	for _, f in ipairs(utils.readdir(M.cache_dir(), 'files') or {}) do
		if #f == 23 and f:match('^shader_%x+$') then
			names[#names + 1] = f
		end
	end
	return names
end

function M.count_cache_files()
	return #cache_objects()
end

-- mpv cleans the folder itself (vo_gpu_next.c cache_uninit): whenever a window closes, it adds up its
-- objects, most recently read first, and deletes every one past the first 128 MiB that was unread for
-- 24 h. What stays is more than the limit minus the one object that crossed it (the largest here: 3 MiB),
-- so a folder still holding half the limit lost its files to mpv's cleanup, not to someone clearing it.
M.MPV_LIMIT = 128 * 1024 * 1024
M.MPV_TRIM_FLOOR = M.MPV_LIMIT / 2

function M.cache_bytes()
	local dir, total = M.cache_dir(), 0
	for _, f in ipairs(cache_objects()) do
		local info = utils.file_info(utils.join_path(dir, f))
		total = total + (info and info.size or 0)
	end
	return total
end

local function hash(s)
	local h = 0
	for i = 1, #s do
		h = (h * 31 + s:byte(i)) % 4294967296
	end
	return string.format('%08x', h)
end

-- Name + size + mtime, not content (git rewrites only changed files); names keep a copied config matching.
local function config_signature()
	local shaders = mp.command_native({ 'expand-path', '~~/shaders' })
	local names = utils.readdir(shaders, 'files') or {}
	table.sort(names)
	local files = {}
	for _, name in ipairs(names) do
		if name:lower():match('%.glsl$') then
			files[#files + 1] = utils.join_path(shaders, name)
		end
	end
	files[#files + 1] = mp.command_native({ 'expand-path', '~~/Scripts/gpu-toggles.lua' })
	-- Its render options (scale, deband, target-peak, ...) change the passes
	-- of every chain.
	files[#files + 1] = mp.command_native({ 'expand-path', '~~/mpv.conf' })
	local parts = {}
	for _, path in ipairs(files) do
		local info = utils.file_info(path)
		if info then
			parts[#parts + 1] = string.format('%s:%d:%d', path:match('[^/\\]+$'), info.size, math.floor(info.mtime))
		end
	end
	return hash(table.concat(parts, ';'))
end

-- Every display adapter's driver version from the registry; unknown when the query fails, and then never differs.
local DISPLAY_CLASS = 'HKLM\\SYSTEM\\CurrentControlSet\\Control\\Class\\{4d36e968-e325-11ce-bfc1-08002be10318}'
local function query_driver(cb)
	mp.command_native_async({
		name = 'subprocess',
		args = { 'reg', 'query', DISPLAY_CLASS, '/s', '/v', 'DriverVersion' },
		capture_stdout = true,
		capture_stderr = true,
		playback_only = false,
	}, function(_, res)
		local versions = {}
		for v in ((res and res.stdout) or ''):gmatch('DriverVersion%s+REG_SZ%s+(%S+)') do
			versions[#versions + 1] = v
		end
		table.sort(versions)
		cb(#versions > 0 and table.concat(versions, ',') or 'unknown')
	end)
end

local FIELDS = { 'libplacebo', 'driver', 'config', 'warmup', 'mpv' }

function M.collect(cb)
	local fp = {
		libplacebo = mp.get_property('libplacebo-version', ''),
		config = config_signature(),
		warmup = tostring(M.WARMUP_VERSION),
		mpv = mp.get_property('mpv-version', ''),
	}
	query_driver(function(driver)
		fp.driver = driver
		cb(fp)
	end)
end

-- key=value lines; nil when the file does not exist.
function M.read(name)
	local f = io.open(M.path(name), 'r')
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

function M.write(name, fp, files, extra)
	local lines = { '# what this shader cache was last warmed for - see Scripts/shader-cache' }
	for _, k in ipairs(FIELDS) do
		lines[#lines + 1] = k .. '=' .. tostring(fp[k] or '')
	end
	if files then
		lines[#lines + 1] = 'files=' .. files
	end
	for k, v in pairs(extra or {}) do
		lines[#lines + 1] = k .. '=' .. tostring(v)
	end
	lines[#lines + 1] = 'written=' .. os.date('%Y-%m-%d %H:%M:%S')
	local path = M.path(name)
	-- this process's own temp file: the players write .failed/.interrupted and
	-- a warm-up the stamp, possibly at the same moment
	local tmp = path .. '.' .. utils.getpid() .. '.tmp'
	local f = io.open(tmp, 'w')
	if not f then
		return false
	end
	f:write(table.concat(lines, '\n'), '\n')
	f:close()
	os.remove(path) -- rename does not replace on Windows
	if os.rename(tmp, path) == true then
		return true
	end
	os.remove(tmp)
	return false
end

function M.remove(name)
	os.remove(M.path(name))
end

-- The same fingerprint (a failed attempt is not retried until it changes).
function M.same(a, b)
	if not a or not b then
		return false
	end
	for _, k in ipairs(FIELDS) do
		if a[k] ~= b[k] then
			return false
		end
	end
	return true
end

-- Returns the reason ids and the warm-up mode: nil (current), 'quick' (only
-- the chain files changed - a few representative clips decide) or 'full'.
function M.compare(stamp, fp, files)
	if not stamp then
		return { 'stamp' }, 'full'
	end
	local reasons, mode = {}, 'quick'
	local function add(id, full)
		reasons[#reasons + 1] = id
		if full then
			mode = 'full'
		end
	end
	-- summed only when the count fell (a stat of every file: ~90 ms for 1,900)
	if (tonumber(stamp.files) or 0) > files and M.cache_bytes() < M.MPV_TRIM_FLOOR then
		add('files', true)
	end
	if stamp.libplacebo ~= fp.libplacebo then
		add('libplacebo', true)
	end
	if stamp.driver ~= fp.driver then
		add('driver', true)
	end
	if stamp.warmup ~= fp.warmup then
		add('warmup', true)
	end
	if stamp.mpv ~= fp.mpv then
		add('mpv', false)
	end
	if stamp.config ~= fp.config then
		add('shaders', false)
	end
	if #reasons == 0 then
		return reasons, nil
	end
	return reasons, mode
end

function M.describe(ids)
	local out = {}
	for id in (ids or ''):gmatch('[^+]+') do
		out[#out + 1] = M.REASONS[id] or id
	end
	return table.concat(out, '; ')
end

return M
