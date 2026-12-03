-- track-save: saves one track of what plays (its video, one of its audio tracks or subtitles) to a file of its own,
-- copied as it is, never re-encoded, so it can be loaded into another video (the track menus' "Load"): the German
-- audio of one release played with the better picture of another. uosc's Subtitles, Audio and Video menus give every
-- track a download icon (a local change in uosc/lib/menus.lua) that sends `script-message-to track_save save <type>
-- <id>` (type: video, audio or sub).
--
-- ffmpeg.exe (next to mpv.exe: updater.bat installs the pinned one) copies the track: `-map 0:<ff-index> -c copy`
-- keeps its language tag and its timing. What ffmpeg cannot open the way mpv did (a source only mpv knows, edl://
-- from yt-dlp, av://; a stream whose segments need mpv's own HTTP handling) a hidden second mpv records instead
-- (--stream-record): audio and video only, because mpv's recorder writes subtitle tracks at the wrong times. Its file
-- carries the language in its name only (<name>.audio.<lang>.mka, which mpv reads back as the track's language).
--
-- One save at a time, the others wait in a queue. A banner shows the running one with its progress; a click on it
-- stops it (the partial file goes). A click on the "Saved" banner shows the file in Explorer. The files go to the
-- Downloads folder (script-opts/track_save.conf `folder` for another), never over an existing file.
-- user-data/track-save holds the state for the tests.

local mp = require('mp')
local utils = require('mp.utils')
local msg = require('mp.msg')
local options = require('mp.options')

local banner_click = dofile(mp.command_native({ 'expand-path', '~~/script-modules/banner-click.lua' }))

local o = {
	ffmpeg = '', -- empty: ffmpeg.exe next to mpv.exe, else ffmpeg on PATH
	folder = '', -- where saved tracks go; empty: the Windows Downloads folder
}

local ffmpeg_exe = nil -- nil = not looked for yet, false = none
local downloads = nil -- the Downloads folder, once known
options.read_options(o, 'track_save', function(changed)
	if changed.ffmpeg then
		ffmpeg_exe = nil
	end
end)

local BANNER = 'track-save'
local QUEUE_MAX = 8
local KIND_WORD = { video = 'video', audio = 'audio', sub = 'subtitles' }
local KIND_NAME = { video = 'video', audio = 'audio', sub = 'subs' }

-- Subtitles keep their own format where it is a file of its own; mp4's text (mov_text) becomes SRT text, the rest
-- Matroska. Audio and video always go into Matroska, which takes every codec and its language tag.
local SUB_FORMATS = {
	subrip = { ext = 'srt', muxer = 'srt' },
	srt = { ext = 'srt', muxer = 'srt' },
	ass = { ext = 'ass', muxer = 'ass' },
	ssa = { ext = 'ass', muxer = 'ass' },
	webvtt = { ext = 'vtt', muxer = 'webvtt' },
	mov_text = { ext = 'srt', muxer = 'srt', codec = 'srt' },
	hdmv_pgs_subtitle = { ext = 'sup', muxer = 'sup' },
}

-- Sources only mpv opens: ffmpeg is not asked.
local MPV_ONLY = {
	'edl',
	'av',
	'lavf',
	'memory',
	'mf',
	'hex',
	'null',
	'fd',
	'fdclose',
	'slice',
	'archive',
	'ytdl',
	'bd',
	'br',
	'bluray',
	'dvd',
	'dvdnav',
	'dvb',
	'cdda',
}

local queue = {} -- jobs waiting
local running = nil -- the job being saved
local last = nil -- the last job's outcome, for the tests and the "Saved" banner's click
local done_count = 0
local poll_timer = nil
local click -- the banner's click (banner-click.lua)
local click_timer = nil -- ends the "Saved" banner's click with it

local function publish()
	local waiting = {}
	for i, job in ipairs(queue) do
		waiting[i] = { kind = job.kind, id = job.id }
	end
	mp.set_property_native('user-data/track-save', {
		saving = running and {
			kind = running.kind,
			id = running.id,
			backend = running.backend,
			file = running.final,
			progress = running.progress,
		} or nil,
		queue = waiting,
		last = last,
		done = done_count,
	})
end

local function banner(title, detail, seconds, progress)
	mp.commandv(
		'script-message-to',
		'notify',
		'show',
		BANNER,
		title,
		detail or '',
		tostring(seconds or 6),
		progress and string.format('%.4f', progress) or ''
	)
end

local function exe_dir()
	return mp.command_native({ 'expand-path', '~~exe_dir/' }) or ''
end

local function find_ffmpeg()
	if ffmpeg_exe == nil then
		ffmpeg_exe = false
		local candidates = o.ffmpeg ~= '' and { o.ffmpeg } or { utils.join_path(exe_dir(), 'ffmpeg.exe'), 'ffmpeg' }
		for _, exe in ipairs(candidates) do
			local r = mp.command_native({
				name = 'subprocess',
				args = { exe, '-hide_banner', '-version' },
				capture_stdout = true,
				capture_stderr = true,
				playback_only = false,
			})
			if r and r.status == 0 then
				ffmpeg_exe = exe
				break
			end
		end
	end
	return ffmpeg_exe or nil
end

local function protocol(source)
	return source:match('^(%a[%w+.-]*)://')
end

local function mpv_only(source)
	local p = protocol(source)
	if not p then
		return false
	end
	p = p:lower()
	for _, name in ipairs(MPV_ONLY) do
		if p == name then
			return true
		end
	end
	return false
end

local function is_local(source)
	local p = protocol(source)
	return p == nil or p:lower() == 'file'
end

local function file_size(path)
	local info = path and utils.file_info(path)
	return info and info.size or nil
end

local function exists(path)
	return utils.file_info(path) ~= nil
end

-- A file name's part from free text (a stream's title): no character Windows refuses, no trailing dot or space, at
-- most ~120 bytes (cut at a character's start), never a device name (CON, NUL, COM1 ...).
local function sanitize(text)
	text = (text or ''):gsub('[%c<>:"/\\|%?%*]', ' '):gsub('%s+', ' ')
	text = text:gsub('^[%s%.]+', ''):gsub('[%s%.]+$', '')
	if #text > 120 then
		local cut = 120
		while cut > 1 and text:byte(cut + 1) and text:byte(cut + 1) >= 0x80 and text:byte(cut + 1) < 0xC0 do
			cut = cut - 1
		end
		text = text:sub(1, cut):gsub('[%s%.]+$', '')
	end
	local device = text:match('^([^%.]*)'):lower()
	if
		device:match('^con$')
		or device:match('^prn$')
		or device:match('^aux$')
		or device:match('^nul$')
		or device:match('^com%d$')
		or device:match('^lpt%d$')
	then
		text = '_' .. text
	end
	return text ~= '' and text or 'track'
end

-- A language code as mpv reads it back from a file name (<name>.<lang>.<ext>): letters and '-' only.
local function lang_part(lang)
	lang = lang and lang:gsub('[^%w%-]', '') or ''
	return lang ~= '' and #lang <= 12 and lang or nil
end

local function format_size(bytes)
	if not bytes then
		return ''
	end
	if bytes >= 1024 * 1024 * 1024 then
		return string.format('%.1f GB', bytes / 1024 / 1024 / 1024)
	end
	return string.format('%.1f MB', bytes / 1024 / 1024)
end

local function track_label(job)
	return KIND_WORD[job.kind] .. ' ' .. job.id .. (job.lang and (' (' .. job.lang .. ')') or '')
end

local function basename(path)
	return path:match('([^/\\]+)$') or path
end

-- The folder the files go to: script-opts' folder, else Windows' Downloads folder (where it really is: it can be
-- moved), else %USERPROFILE%\Downloads. Asked once, without stopping the player.
local function with_folder(cb)
	if o.folder ~= '' then
		cb(mp.command_native({ 'expand-path', o.folder }))
		return
	end
	if downloads then
		cb(downloads)
		return
	end
	local script = '[Console]::OutputEncoding = [Text.Encoding]::UTF8; '
		.. "(New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path"
	mp.command_native_async({
		name = 'subprocess',
		args = { 'powershell.exe', '-NoProfile', '-NonInteractive', '-Command', script },
		capture_stdout = true,
		capture_stderr = true,
		playback_only = false,
	}, function(_, res)
		local found = res and res.status == 0 and (res.stdout or ''):gsub('%s+$', '') or ''
		if found == '' or not exists(found) then
			local home = os.getenv('USERPROFILE') or ''
			found = utils.join_path(home, 'Downloads')
			if home == '' or not exists(found) then
				found = ''
			end
		end
		downloads = found ~= '' and found or nil
		cb(downloads)
	end)
end

-- The partial file a save writes first, renamed when it is complete. It keeps the extension: mpv's recorder picks
-- its format by it.
local function partial_of(path)
	return (path:gsub('(%.[^%.\\/]+)$', '.part%1'))
end

-- The first free name: <base>[ (n)].<kind>[.<lang>].<ext>
local function free_name(folder, job, from)
	for n = from or 1, 999 do
		local name = job.base
			.. (n > 1 and (' (' .. n .. ')') or '')
			.. '.'
			.. KIND_NAME[job.kind]
			.. (job.lang_part and ('.' .. job.lang_part) or '')
			.. '.'
			.. job.format.ext
		local path = utils.join_path(folder, name)
		if not exists(path) and not exists(partial_of(path)) then
			return path, n
		end
	end
	return nil
end

-- What mpv sent with the stream, so ffmpeg (or the hidden mpv) asks for it the same way.
local function network_options(job)
	local fields = {}
	for _, field in ipairs(mp.get_property_native('http-header-fields') or {}) do
		fields[#fields + 1] = field
	end
	job.headers = fields
	job.user_agent = mp.get_property('user-agent')
	job.referrer = mp.get_property('referrer')
	if job.referrer == '' then
		job.referrer = nil
	end
	job.lavf_o = mp.get_property_native('demuxer-lavf-o') or {}
	job.stream_lavf_o = mp.get_property_native('stream-lavf-o') or {}
	job.demuxer = mp.get_property('demuxer')
end

local function ffmpeg_args(job, exe)
	local a =
		{ exe, '-hide_banner', '-nostdin', '-nostats', '-loglevel', 'error', '-y', '-progress', job.progress_file }
	local function add(...)
		for _, v in ipairs({ ... }) do
			a[#a + 1] = v
		end
	end
	if not is_local(job.source) then
		if #job.headers > 0 then
			add('-headers', table.concat(job.headers, '\r\n') .. '\r\n')
		end
		if job.user_agent and job.user_agent ~= '' then
			add('-user_agent', job.user_agent)
		end
		if job.referrer then
			add('-referer', job.referrer)
		end
	elseif job.source:lower():match('%.m3u8?$') then
		-- a playlist file (FastStream's helper writes such for streams mpv cannot open from their address): its
		-- segments are web addresses, often with another file ending
		add('-protocol_whitelist', 'file,crypto,data,http,https,tcp,tls')
		add('-allowed_extensions', 'ALL', '-extension_picky', '0')
	end
	for _, dict in ipairs({ job.stream_lavf_o, job.lavf_o }) do
		local keys = {}
		for k in pairs(dict) do
			keys[#keys + 1] = k
		end
		table.sort(keys)
		for _, k in ipairs(keys) do
			add('-' .. k, tostring(dict[k]))
		end
	end
	add('-i', job.source, '-map', '0:' .. job.ff_index, '-map_chapters', '-1')
	add('-c', 'copy')
	if job.format.codec then
		add('-c:s', job.format.codec)
	end
	add('-f', job.format.muxer, job.tmp)
	return a
end

local function mpv_args(job)
	local a = {
		'mpv',
		'--no-config',
		'--msg-level=all=error',
		'--load-scripts=no',
		'--osc=no',
		'--ytdl=no',
		'--load-stats-overlay=no',
		'--load-osd-console=no',
		'--load-auto-profiles=no',
		'--input-default-bindings=no',
		'--force-window=no',
		'--idle=no',
		'--keep-open=no',
		'--audio-file-auto=no',
		'--sub-auto=no',
		'--cover-art-auto=no',
		'--vo=null',
		'--ao=null',
		'--ao-null-untimed',
		'--untimed',
		'--priority=belownormal',
		'--script=' .. utils.join_path(mp.get_script_directory(), 'progress.lua'),
		'--script-opts=track_save-progress=' .. job.progress_file,
		'--stream-record=' .. job.tmp,
	}
	if job.edition then
		a[#a + 1] = '--edition=' .. job.edition
	end
	if job.kind == 'audio' then
		a[#a + 1] = '--aid=' .. job.local_id
		a[#a + 1] = '--vid=no'
		a[#a + 1] = '--sid=no'
	else
		-- only the keyframes are decoded: the recorder writes what the demuxer reads, every frame
		a[#a + 1] = '--vid=' .. job.local_id
		a[#a + 1] = '--aid=no'
		a[#a + 1] = '--sid=no'
		a[#a + 1] = '--hwdec=no'
		a[#a + 1] = '--vd-lavc-skipframe=nonkey'
		a[#a + 1] = '--vd-lavc-skiploopfilter=all'
		a[#a + 1] = '--vd-lavc-threads=2'
	end
	local fields = {}
	for _, field in ipairs(job.headers) do
		-- as mpv's list option takes them: a comma escaped; one ending in a backslash would swallow the next
		if not field:match('\\$') then
			fields[#fields + 1] = (field:gsub(',', '\\,'))
		end
	end
	if #fields > 0 then
		a[#a + 1] = '--http-header-fields=' .. table.concat(fields, ',')
	end
	if job.user_agent and job.user_agent ~= '' then
		a[#a + 1] = '--user-agent=' .. job.user_agent
	end
	if job.referrer then
		a[#a + 1] = '--referrer=' .. job.referrer
	end
	if job.demuxer and job.demuxer ~= '' and job.demuxer ~= 'auto' then
		a[#a + 1] = '--demuxer=' .. job.demuxer
	end
	for _, pair in ipairs({ { 'demuxer-lavf-o', job.lavf_o }, { 'stream-lavf-o', job.stream_lavf_o } }) do
		local items = {}
		for k, v in pairs(pair[2]) do
			items[#items + 1] = k .. '=[' .. tostring(v) .. ']'
		end
		if #items > 0 then
			table.sort(items)
			a[#a + 1] = '--' .. pair[1] .. '=' .. table.concat(items, ',')
		end
	end
	a[#a + 1] = '--'
	a[#a + 1] = job.source
	return a
end

-- The progress file's last position (ffmpeg's -progress, or progress.lua's in the hidden mpv): seconds, or nil.
local function read_position(path)
	local f = path and io.open(path, 'rb')
	if not f then
		return nil
	end
	local size = f:seek('end') or 0
	f:seek('set', math.max(0, size - 4096))
	local tail = f:read('*a') or ''
	f:close()
	local us
	for value in tail:gmatch('out_time_us=(%d+)') do
		us = tonumber(value)
	end
	return us and us / 1e6 or nil
end

local start_next -- (below)

local function show_running()
	local job = running
	if not job or not job.final then
		return
	end
	local pos = read_position(job.progress_file)
	local size = file_size(job.tmp)
	local fraction = (pos and job.duration and job.duration > 0) and math.min(1, pos / job.duration) or nil
	job.progress = fraction
	local parts = { basename(job.final) }
	if fraction then
		parts[#parts + 1] = string.format('%d %%', math.floor(fraction * 100))
	end
	if size and size > 0 then
		parts[#parts + 1] = format_size(size)
	end
	if #queue > 0 then
		parts[#parts + 1] = #queue .. ' waiting'
	end
	banner('Saving ' .. track_label(job) .. ' · click to stop', table.concat(parts, ' · '), 0, fraction or 0)
	publish()
end

-- A stopped save's process is killed, and holds its file a moment after that (measured: 1-1.25 s): with `retry`,
-- tried again every 0.5 s until gone, for 10 s at most.
local function remove_files(job, retry)
	local left = false
	for _, path in ipairs({ job.tmp, job.progress_file }) do
		if path and exists(path) then
			os.remove(path)
			left = left or exists(path)
		end
	end
	if left and retry and retry > 0 then
		mp.add_timeout(0.5, function()
			remove_files(job, retry - 1)
		end)
	end
end

local function finish(job, ok, why)
	if poll_timer then
		poll_timer:kill()
		poll_timer = nil
	end
	running = nil
	done_count = done_count + 1
	if ok then
		-- never over a file that came meanwhile (another window's save, the user): the next free name
		local final, n = job.final, job.name_n
		local renamed = false
		for _ = 1, 20 do
			if not exists(final) and os.rename(job.tmp, final) then
				renamed = true
				break
			end
			final, n = free_name(job.folder, job, n + 1)
			if not final then
				break
			end
		end
		os.remove(job.progress_file)
		if renamed then
			job.final = final
			last = { ok = true, kind = job.kind, id = job.id, file = final, backend = job.backend }
			msg.info('saved ' .. track_label(job) .. ' to ' .. final .. ' (' .. job.backend .. ')')
			click.hold()
			banner('Saved ' .. track_label(job) .. ' · click to show', basename(final), 8)
			click.watch()
			if click_timer then
				click_timer:kill()
			end
			click_timer = mp.add_timeout(8, function()
				if not running then
					click.stop()
				end
			end)
		else
			why = 'could not name it in ' .. job.folder .. ' (the copy is ' .. job.tmp .. ')'
			ok = false
		end
	end
	if not ok then
		if why ~= 'stopped' then
			remove_files(job)
		end
		last = { ok = false, kind = job.kind, id = job.id, error = why, backend = job.backend }
		msg.warn('not saved: ' .. track_label(job) .. ': ' .. tostring(why))
		click.hold()
		if why == 'stopped' then
			banner('Stopped saving ' .. track_label(job), 'the partial file is gone', 4)
		else
			banner('Not saved: ' .. track_label(job), why, 8)
		end
	end
	publish()
	start_next()
end

local run -- (below)

local function on_exit(job, success, res, err)
	if job ~= running then
		return
	end
	if job.stopped then
		remove_files(job, 20)
		finish(job, false, 'stopped')
		return
	end
	local status = res and res.status
	local size = file_size(job.tmp) or 0
	-- the recorder writes a header even when nothing came: below 1 KiB is no track (a subtitle file can be smaller)
	local enough = size > (job.backend == 'mpv' and 1024 or 0)
	if success and status == 0 and enough then
		finish(job, true)
		return
	end
	local why = (res and res.stderr or ''):gsub('%s+$', ''):match('([^\r\n]*)$') or ''
	if why == '' then
		why = (not success and tostring(err)) or ('exit ' .. tostring(status) .. (enough and '' or ', nothing written'))
	end
	-- what ffmpeg cannot open the way mpv did, mpv's recorder can (audio and video)
	if job.backend == 'ffmpeg' and job.kind ~= 'sub' then
		msg.info('ffmpeg could not save ' .. track_label(job) .. ' (' .. why .. '): mpv records it')
		remove_files(job)
		job.backend = 'mpv'
		run(job)
		return
	end
	finish(job, false, why)
end

run = function(job)
	running = job
	job.stopped = false
	local args = job.backend == 'ffmpeg' and ffmpeg_args(job, find_ffmpeg()) or mpv_args(job)
	msg.verbose('saving with ' .. job.backend .. ': ' .. utils.to_string(args))
	job.async = mp.command_native_async({
		name = 'subprocess',
		args = args,
		capture_stdout = false,
		capture_stderr = true,
		playback_only = false,
	}, function(success, res, err)
		on_exit(job, success, res, err)
	end)
	if poll_timer then
		poll_timer:kill()
	end
	poll_timer = mp.add_periodic_timer(0.5, show_running)
	click.hold()
	click.watch()
	show_running()
end

local function start(job)
	local function give_up(why, detail)
		running = nil
		last = { ok = false, kind = job.kind, id = job.id, error = why }
		banner((why == 'stopped' and 'Stopped saving ' or 'Not saved: ') .. track_label(job), detail or why, 6)
		start_next()
	end
	with_folder(function(folder)
		if job.stopped then
			give_up('stopped', 'nothing was written')
			return
		end
		if not folder or not exists(folder) then
			give_up('no folder to save to', 'no folder to save to (script-opts/track_save.conf: folder)')
			return
		end
		job.folder = folder
		job.final, job.name_n = free_name(folder, job)
		if not job.final then
			give_up('no free file name', 'no free file name in ' .. folder)
			return
		end
		job.tmp = partial_of(job.final)
		job.progress_file = utils.join_path(
			os.getenv('TEMP') or folder,
			string.format('mpv-track-save-%d-%d.txt', mp.get_property_number('pid') or 0, done_count + #queue + 1)
		)
		run(job)
	end)
end

start_next = function()
	if running or #queue == 0 then
		publish()
		return
	end
	local job = table.remove(queue, 1)
	running = job -- taken: a save that comes meanwhile waits
	start(job)
end

-- The job for a track: everything the save needs, read now (the file may change before it runs).
local function new_job(kind, id)
	local track
	for _, t in ipairs(mp.get_property_native('track-list') or {}) do
		if t.type == kind and t.id == id then
			track = t
			break
		end
	end
	if not track then
		return nil, 'there is no such track (any more)'
	end
	if kind == 'video' and (track.image or track.albumart) then
		return nil, 'a picture (cover art), not a video'
	end
	local job = {
		kind = kind,
		id = id,
		lang = track.lang,
		lang_part = lang_part(track.lang),
		codec = track.codec,
		ff_index = track['ff-index'],
	}
	job.format = kind == 'audio' and { ext = 'mka', muxer = 'matroska' }
		or kind == 'video' and { ext = 'mkv', muxer = 'matroska' }
		or SUB_FORMATS[track.codec or '']
		or { ext = 'mks', muxer = 'matroska' }
	local path = mp.get_property('path') or ''
	if track.external then
		job.source = track['external-filename'] or ''
		-- the hidden mpv opens that file alone: its tracks of this type are numbered from 1, in file order
		local order = {}
		for _, t in ipairs(mp.get_property_native('track-list') or {}) do
			if t.type == kind and t.external and t['external-filename'] == job.source then
				order[#order + 1] = t
			end
		end
		table.sort(order, function(a, b)
			return (a['ff-index'] or a.id) < (b['ff-index'] or b.id)
		end)
		for i, t in ipairs(order) do
			if t.id == id then
				job.local_id = i
			end
		end
		job.base = is_local(job.source) and sanitize((basename(job.source):gsub('%.[^%.]*$', ''))) or nil
	else
		job.source = mp.get_property('stream-open-filename') or path
		job.local_id = id
		job.edition = mp.get_property('current-edition')
		job.duration = mp.get_property_number('duration')
		if is_local(path) and not path:lower():match('%.m3u8?$') then
			job.base = sanitize(mp.get_property('filename/no-ext'))
		end
	end
	if job.source == '' then
		return nil, 'its file is not known'
	end
	job.base = job.base or sanitize(mp.get_property('media-title'))
	network_options(job)
	job.key = table.concat({ job.source, kind, tostring(job.ff_index or job.local_id) }, '|')
	if mpv_only(job.source) or not find_ffmpeg() or job.ff_index == nil then
		if kind == 'sub' then
			return nil,
				find_ffmpeg() and 'this subtitle track cannot be copied from its source'
					or 'saving subtitles needs ffmpeg.exe next to mpv.exe: run updater.bat'
		end
		job.backend = 'mpv'
	else
		job.backend = 'ffmpeg'
	end
	return job
end

local function save(kind, id)
	-- the options as they are now: a change reaches read_options' callback only after messages sent before it
	local ffmpeg_before = o.ffmpeg
	options.read_options(o, 'track_save')
	if o.ffmpeg ~= ffmpeg_before then
		ffmpeg_exe = nil
	end
	id = tonumber(id)
	if not KIND_WORD[kind] or not id then
		msg.warn('save: want video|audio|sub and a track id, got ' .. tostring(kind) .. ' ' .. tostring(id))
		return
	end
	local job, why = new_job(kind, id)
	if not job then
		last = { ok = false, kind = kind, id = id, error = why }
		banner('Not saved: ' .. KIND_WORD[kind] .. ' ' .. id, why, 6)
		publish()
		return
	end
	if running and running.key == job.key then
		banner('Already saving ' .. track_label(job), 'it is running', 3)
		return
	end
	for _, other in ipairs(queue) do
		if other.key == job.key then
			banner('Already saving ' .. track_label(job), 'it is waiting', 3)
			return
		end
	end
	if #queue >= QUEUE_MAX then
		banner('Not saved: ' .. track_label(job), QUEUE_MAX .. ' saves wait already', 6)
		return
	end
	queue[#queue + 1] = job
	if running then
		show_running()
	end
	start_next()
end

-- Stops the running save (the waiting ones go on); `all` drops those too.
local function stop(all)
	if all == 'all' then
		queue = {}
	end
	local job = running
	if job and not job.stopped then
		job.stopped = true
		if job.async then
			mp.abort_async_command(job.async)
		end
	end
	publish()
end

click = banner_click.new('track-save-banner', { save = BANNER }, function()
	if running then
		stop()
	elseif last and last.ok and last.file then
		mp.command_native_async({
			name = 'subprocess',
			args = { 'explorer.exe', '/select,' .. last.file },
			playback_only = false,
			detach = true,
		}, function() end)
	end
end)

mp.register_script_message('save', save)
mp.register_script_message('cancel', stop)

-- Quitting stops a save: mpv ends the process. Its partial file is still held then, and this script ends with mpv:
-- a hidden PowerShell that outlives it deletes the file 2 s later (the paths go in its environment, never through a
-- command line's quoting).
mp.register_event('shutdown', function()
	local job = running
	queue = {}
	if not (job and job.async) then
		return
	end
	job.stopped = true
	mp.abort_async_command(job.async)
	remove_files(job)
	if (job.tmp and exists(job.tmp)) or (job.progress_file and exists(job.progress_file)) then
		local env = utils.get_env_list()
		env[#env + 1] = 'TRACK_SAVE_PARTIAL=' .. (job.tmp or '')
		env[#env + 1] = 'TRACK_SAVE_PROGRESS=' .. (job.progress_file or '')
		mp.command_native({
			name = 'subprocess',
			args = {
				'powershell.exe',
				'-NoProfile',
				'-NonInteractive',
				'-Command',
				'Start-Sleep -Seconds 2; foreach ($p in $env:TRACK_SAVE_PARTIAL, $env:TRACK_SAVE_PROGRESS) '
					.. '{ if ($p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue } }',
			},
			env = env,
			detach = true,
			playback_only = false,
		})
	end
end)

publish()
