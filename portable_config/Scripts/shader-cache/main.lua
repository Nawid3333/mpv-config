-- shader-cache/main.lua - keeps mpv's shader cache warm: checked at every start, rebuilt in the background when stale.
local utils = require('mp.utils')
local msg = require('mp.msg')
local options = require('mp.options')
local fingerprint = dofile(utils.join_path(mp.get_script_directory(), 'fingerprint.lua'))

local opts = {
	auto = true, -- check at every start and warm in the background when stale
	start_delay = 1.5, -- seconds after the video starts before the warm-up does
	idle_delay = 2, -- mpv opened with no file: seconds of idle before it warms
	timeout = 270, -- seconds before a warm-up is abandoned
	-- for tests/run-tests.ps1:
	warmup_vo = '', -- --vo for the warm-up process ('null' runs it headless)
	warmup_matrix = '', -- 'test' = one tiny clip
	warmup_script = '', -- another script in place of warmup.lua
}
options.read_options(opts, 'shader_cache')

local info = {}
local state
local function publish(s, extra)
	state = s or state
	info.state = state
	for k, v in pairs(extra or {}) do
		info[k] = v
	end
	mp.set_property_native('user-data/shader-cache', info)
end

local vo = mp.get_property('options/vo', '')
if vo ~= '' and not vo:find('gpu', 1, true) and opts.warmup_vo == '' then
	publish('off', { why = 'no gpu renderer (vo=' .. vo .. ')' })
	return
end
if mp.get_property('options/gpu-shader-cache') == 'no' then
	publish('off', { why = 'gpu-shader-cache=no' })
	return
end

-- A notify.lua banner with a progress line, so messages stack instead of overlapping.

local function show_bar(title, detail, frac, hide_after)
	mp.commandv(
		'script-message-to',
		'notify',
		'show',
		'shader-cache',
		title,
		detail or '',
		tostring(hide_after or 0),
		tostring(frac or 0)
	)
end

local fp, job, started_at, stop_reason, poll, job_timeout
local lock_file = fingerprint.path(fingerprint.LOCK)
local progress_file = fingerprint.path('shader-warmup.progress')
local args_file = fingerprint.path('shader-warmup.args')

local function lock_is_fresh()
	local f = utils.file_info(lock_file)
	return f and (os.time() - f.mtime) < opts.timeout + 60
end

local function ensure_cache_dir()
	local dir = fingerprint.cache_dir()
	if not utils.file_info(dir) then
		mp.command_native({
			name = 'subprocess',
			args = { 'cmd', '/d', '/c', 'mkdir', (dir:gsub('/', '\\')) },
			playback_only = false,
		})
	end
end

local function write_lines(path, lines)
	local f = io.open(path, 'w')
	if not f then
		return false
	end
	f:write(table.concat(lines, '\n'), '\n')
	f:close()
	return true
end

--- Makes the lock, or says that another player just did ('x': the C library makes the file or fails, in one step).
---@return boolean
local function take_lock()
	if not lock_is_fresh() then
		os.remove(lock_file) -- an old one, of a warm-up that never came to its end
	end
	local f = io.open(lock_file, 'wx')
	if f then
		f:write(tostring(mp.get_property('pid')), '\n')
		f:close()
		return true
	end
	if utils.file_info(lock_file) then
		return false
	end
	write_lines(lock_file, { tostring(mp.get_property('pid')) }) -- a folder that takes no lock file never stopped it
	return true
end

-- The screen decides which chain branches the clips reach; known only once the window is up,
-- so compared at the first playback start. A stamp without a screen never differs.
local function screen_changed()
	local stamp = fingerprint.read(fingerprint.STAMP)
	local w, h = mp.get_property_number('display-width'), mp.get_property_number('display-height')
	if not (stamp and stamp.display and w and h and w > 0 and h > 0) then
		return false
	end
	return stamp.display ~= string.format('%dx%d', w, h)
end

-- mpv's own compiled shaders and pipelines: one shader_<16 hex> file each.
local function list_objects()
	local set = {}
	for _, f in ipairs(utils.readdir(fingerprint.cache_dir(), 'files') or {}) do
		if #f == 23 and f:match('^shader_%x+$') then
			set[f] = true
		end
	end
	return set
end

-- warmup.lua writes "<done> <total>", what it draws, and its title.
local function read_progress()
	local f = io.open(progress_file, 'r')
	if not f then
		return
	end
	local first, detail, title = f:read('*l'), f:read('*l'), f:read('*l')
	f:close()
	local done, total = (first or ''):match('^(%d+) (%d+)$')
	done, total = tonumber(done), tonumber(total)
	if not done or not total or total <= 0 then
		return
	end
	local frac = done / total
	info.progress = { done = done, total = total, detail = detail }
	publish()
	-- A quick check that compiles nothing shows no bar; the bar appears once it
	-- turns into compiling.
	if title == 'Checking shaders' then
		return
	end
	show_bar(string.format('%s  %d%%', title or 'Compiling shaders', math.floor(frac * 100)), detail, frac)
end

local function cleanup()
	if poll then
		poll:kill()
		poll = nil
	end
	if job_timeout then
		job_timeout:kill()
		job_timeout = nil
	end
	os.remove(lock_file)
	os.remove(progress_file)
	os.remove(args_file)
end

-- warmup.lua's failure exits (setup, a check's timeout, stamp). Its 5 (out of time) and 6 (steps never drawn) are the
-- moment's: retried, as what is compiled by then stays in the cache.
local WARMUP_FAILURES = { [2] = true, [3] = true, [4] = true }

local function finished(res)
	job = nil
	read_progress() -- the last state it reached, for user-data
	cleanup()
	local out = (res and res.stdout) or ''
	local summary = ''
	for line in out:gmatch('[^\r\n]+') do
		msg.verbose('warm-up: ' .. line)
		if line:match('^RESULT (%u+)') ~= 'INFO' or not line:match(': %d+ compiles$') then
			summary = line
		end
	end
	local status = res and res.status
	local result
	if stop_reason and res and res.killed_by_us then
		result = stop_reason
	elseif status == 0 and fingerprint.same(fingerprint.read(fingerprint.STAMP), fp) then
		result = 'done'
	elseif type(status) == 'number' and status ~= 0 and not WARMUP_FAILURES[status] then
		-- Ended from outside (exit 1 from taskkill /F, or a crash): retried at the next start,
		-- but a third time in a row for this fingerprint counts as a failure, so it cannot loop.
		local last = fingerprint.read(fingerprint.INTERRUPTED)
		local times = (fingerprint.same(last, fp) and tonumber(last.times) or 0) + 1
		result = times >= 3 and 'failed' or 'interrupted'
		fingerprint.write(fingerprint.INTERRUPTED, fp, nil, { times = times })
	else
		result = 'failed'
	end
	if result ~= 'interrupted' then
		fingerprint.remove(fingerprint.INTERRUPTED)
	end
	local seconds = mp.get_time() - started_at
	if result == 'interrupted' then
		msg.warn(
			'shader warm-up ended from outside (exit ' .. tostring(status) .. ') - it runs again at the next start'
		)
		show_bar('Shader compiling interrupted', 'continues at the next start', 1, 3)
	elseif result == 'failed' or result == 'timeout' then
		fingerprint.write(fingerprint.FAILED, fp)
		msg.warn(
			'shader warm-up '
				.. result
				.. ' ('
				.. tostring(res and (res.error_string ~= '' and res.error_string or res.status))
				.. ', '
				.. summary
				.. ') - not retried until the driver/mpv/shaders change; installer\\warm-shader-cache.ps1 runs it on request'
		)
		show_bar('Shader warm-up failed', 'Upscale menu > Rebuild shaders tries again', 1, 6)
	elseif result == 'done' then
		msg.info(string.format('shader warm-up done in %.1f s: %s', seconds, summary))
		-- A quick check that compiled nothing showed no bar, and says nothing now.
		if not summary:find('quick check', 1, true) then
			show_bar('Shaders ready', nil, 1, 2.5)
		end
	end
	publish(result, { seconds = seconds, summary = summary })
end

local check_screen -- (below)
local playing = false

local function start_warmup()
	if state ~= 'stale' then
		return
	end
	if lock_is_fresh() then
		return publish('busy') -- another player is warming it right now
	end
	-- The check was made before the wait for the video: another player may have warmed it meanwhile.
	if info.reasons == 'display' then
		if not screen_changed() then
			return publish('fresh')
		end
	elseif info.reasons ~= 'manual' then
		local _, mode = fingerprint.compare(fingerprint.read(fingerprint.STAMP), fp, fingerprint.count_cache_files())
		if not mode then
			publish('fresh')
			if playing then
				check_screen() -- the other player's screen may be another size
			end
			return
		end
	end
	ensure_cache_dir()
	if not take_lock() then
		return publish('busy') -- two started together: the other one was first
	end
	publish('warming')
	started_at = mp.get_time()
	-- This warm-up's own: an earlier one's timeout must not count for it.
	stop_reason = nil
	os.remove(progress_file)

	local cfg = mp.command_native({ 'expand-path', '~~/' })
	local script = opts.warmup_script ~= '' and opts.warmup_script
		or utils.join_path(mp.get_script_directory(), 'warmup.lua')
	local lines = {
		utils.join_path(mp.command_native({ 'expand-path', '~~exe_dir/' }), 'mpv.exe'),
		'--load-scripts=no',
		'--script=' .. utils.join_path(cfg, 'Scripts/gpu-toggles.lua'),
		'--script=' .. utils.join_path(cfg, 'Scripts/uosc'),
		-- gpu-toggles announces each switch as a banner: drawn here as in the player
		'--script=' .. utils.join_path(cfg, 'Scripts/notify.lua'),
		-- the HDR brightness the player draws HDR video with (read-only here)
		'--script=' .. utils.join_path(cfg, 'Scripts/settings.lua'),
		'--script=' .. script,
		'--priority=belownormal',
		-- a stepped frame shows at once instead of after its 24 fps slot
		'--untimed',
		'--ao=null',
		'--force-window=yes',
		'--idle=yes',
		'--no-terminal',
		'--input-ipc-server=',
		'--gpu-shader-cache-dir=' .. fingerprint.cache_dir(),
		'--script-opts-append=shader_warmup-quick=' .. (info.mode == 'quick' and 'yes' or 'no'),
		-- it steps through the Movie sharpness levels: not the user's choice
		'--script-opts-append=gpu_toggles-remember=no',
		'--script-opts-append=settings-write=no',
	}
	if opts.warmup_vo ~= '' then
		lines[#lines + 1] = '--vo=' .. opts.warmup_vo
	end
	if opts.warmup_matrix ~= '' then
		lines[#lines + 1] = '--script-opts-append=shader_warmup-matrix=' .. opts.warmup_matrix
	end
	write_lines(args_file, lines)

	msg.info(
		'shader cache stale ('
			.. fingerprint.describe(info.reasons)
			.. ', '
			.. info.mode
			.. '), warming it in the background'
	)
	if info.mode ~= 'quick' then
		show_bar('Compiling shaders  0%', 'starting', 0)
	end
	job = mp.command_native_async({
		name = 'subprocess',
		args = {
			'powershell.exe',
			'-NoProfile',
			'-NonInteractive',
			'-ExecutionPolicy',
			'Bypass',
			'-File',
			utils.join_path(mp.get_script_directory(), 'host.ps1'),
			'-ArgsFile',
			args_file,
			'-Owner',
			mp.get_property('window-id') or '0',
		},
		playback_only = false,
		capture_stdout = true,
		capture_stderr = true,
	}, function(_, res)
		finished(res)
	end)
	poll = mp.add_periodic_timer(0.25, read_progress)
	-- Guards its own job only: a stale timer must not abort the next warm-up as a timeout.
	local this_job = job
	job_timeout = mp.add_timeout(opts.timeout, function()
		if job and job == this_job and not stop_reason then
			stop_reason = 'timeout'
			mp.abort_async_command(job)
		end
	end)
end

-- The warm-up waits for the first video to play; opened with nothing to play, it warms after a moment of idle.
local function when_playing()
	mp.add_timeout(opts.start_delay, start_warmup)
end
local function when_idle()
	mp.add_timeout(opts.idle_delay, function()
		-- a file opened meanwhile warms after its own start instead
		if not playing and mp.get_property_native('idle-active') then
			start_warmup()
		end
	end)
end

function check_screen()
	-- a warm-up that failed for this fingerprint is not retried for a new screen
	-- either, as for every other reason; Rebuild shaders in the menu still runs it
	if fingerprint.same(fingerprint.read(fingerprint.FAILED), fp) then
		return
	end
	if state == 'fresh' and opts.auto and screen_changed() then
		publish('stale', { reasons = 'display', mode = 'full' })
		when_playing()
	end
end

mp.register_event('playback-restart', function()
	if not playing then
		playing = true
		if state == 'stale' and opts.auto then
			when_playing()
		else
			check_screen()
		end
	end
end)

publish('checking')
local t0 = mp.get_time()
fingerprint.collect(function(result)
	fp = result
	local reasons, mode = fingerprint.compare(fingerprint.read(fingerprint.STAMP), fp, fingerprint.count_cache_files())
	local check = { check_ms = math.floor((mp.get_time() - t0) * 1000 + 0.5), fingerprint = fp }
	if not mode then
		publish('fresh', check)
		if playing then
			check_screen()
		end
		return
	end
	check.reasons, check.mode = table.concat(reasons, '+'), mode
	publish('stale', check)
	if not opts.auto then
		return
	end
	local failed = fingerprint.read(fingerprint.FAILED)
	if fingerprint.same(failed, fp) then
		msg.warn(
			'shader cache stale ('
				.. check.reasons
				.. ') but the last warm-up failed - Upscale menu > Rebuild shaders tries again'
		)
		-- Said once on screen, at the first start after the failure.
		if failed.told ~= 'yes' then
			show_bar('Shaders not compiled', 'the last attempt failed - Upscale menu > Rebuild shaders', 1, 6)
			fingerprint.write(fingerprint.FAILED, fp, nil, { told = 'yes' })
		end
		return publish('failed-before')
	end
	if playing then
		when_playing()
	else
		when_idle()
	end
end)

-- "Rebuild shaders": deletes mpv's own compiled shaders (shader_<16 hex>) and warms everything at once.
-- AMD's driver cache is never touched.
local function rebuild()
	if state == 'warming' then
		return -- already compiling; its bar is showing
	end
	if lock_is_fresh() then
		return show_bar('Shaders are compiling', 'in another mpv window', 1, 3)
	end
	if not fp then
		return mp.add_timeout(0.2, rebuild) -- the start-up check answers in ~70 ms
	end
	local deleted = 0
	for name in pairs(list_objects()) do
		if os.remove(utils.join_path(fingerprint.cache_dir(), name)) then
			deleted = deleted + 1
		end
	end
	for _, name in ipairs({ fingerprint.STAMP, fingerprint.FAILED, fingerprint.INTERRUPTED }) do
		fingerprint.remove(name)
	end
	msg.info(string.format('rebuild from the menu: deleted %d compiled shaders', deleted))
	publish('stale', { reasons = 'manual', mode = 'full', deleted = deleted })
	start_warmup()
end
mp.register_script_message('rebuild', rebuild)

-- mpv ends its subprocesses on exit, and the warm-up quits when host.ps1's window goes.
mp.register_event('shutdown', function()
	if state == 'warming' then
		stop_reason = stop_reason or 'quit'
		cleanup()
	end
end)
