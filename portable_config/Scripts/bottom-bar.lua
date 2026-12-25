-- bottom-bar.lua - what moves with uosc's bottom bar: the subtitles, which rise
-- above the bar while it shows. Nothing is drawn behind the bar: the picture shows
-- as it is around the UI, with no shade where they meet, as in other players.

local mp = require('mp')

-- Design units at a 720-line window, times uosc's interface scale - the same
-- units as notify.lua and uosc itself.
local GAP = 10 -- between the lifted subtitles and the bar
-- ASS/picture subtitles: their own bottom margin (MarginV) is unknown here; assumed low (scripts sit 3-5 % up).
local ASS_MARGIN = 0.02

local IMAGE_CODECS = { hdmv_pgs_subtitle = true, dvd_subtitle = true, dvb_subtitle = true, xsub = true }

local bottom = nil -- user-data/uosc/bottom-ui
local sync_panel = nil -- user-data/subtitle-sync's panel while the tool is open
local loaded = false

-- the user's own sub-pos (what the subtitles go back to) and what this script
-- last wrote, to tell its own writes from the user's
local user_pos = nil
local written_pos = nil
local applied = { lift = 0, mode = nil }

local function scale(h)
	local s = mp.get_property_number('user-data/uosc/ui-scale')
	if s and s > 0 then
		return s
	end
	return h / 720
end

---@return number|nil controls_top in this window's pixels
---@return number visibility
local function edges(h)
	if not bottom or not bottom.controls_top then
		return nil, 0
	end
	-- uosc reports in the pixels of the window size it last laid out
	local k = (bottom.height and bottom.height > 0) and h / bottom.height or 1
	return bottom.controls_top * k, math.max(0, math.min(1, bottom.visibility or 0))
end

local function publish()
	mp.set_property_native('user-data/bottom-bar', {
		visibility = bottom and bottom.visibility or 0,
		lift_px = applied.lift,
		mode = applied.mode,
		sub_pos = user_pos,
	})
end

-- Takes a sub-pos change this script did not make as the user's own; read before every write, as observers come late.
---@return boolean|nil reset the lift was written over by Position > Reset, also where the user's position stays 100
local function adopt_user_pos()
	local current = mp.get_property_number('sub-pos')
	if not current then
		return
	end
	if written_pos == nil then
		user_pos = current
	elseif current == 100 and written_pos ~= 100 then
		-- Position > Reset (input.conf) sets 100 outright: no step from the lifted value
		user_pos, written_pos = 100, 100
		return true
	elseif math.abs(current - written_pos) > 0.001 then
		-- a step made while lifted is a step from the user's own position: the step
		-- from what was written (set_pos clamps, so the lift is not always the difference)
		user_pos = (user_pos or written_pos) + (current - written_pos)
		-- the value there is no user position (a lifted one, moved): taken as
		-- this script's, which the lift computed again then overwrites
		written_pos = current
	end
end

local function set_pos(value)
	value = math.max(0, math.min(150, value))
	written_pos = value
	mp.set_property_number('sub-pos', value)
end

---@param mode string|nil 'margin', 'pos' or nil (nothing to lift)
---@param lift number real pixels
---@param offset number sub-margin-y-offset (scaled pixels) or sub-pos points
local function apply(mode, lift, offset)
	if applied.mode == 'margin' and mode ~= 'margin' then
		mp.set_property_number('sub-margin-y-offset', 0)
	end
	if applied.mode == 'pos' and mode ~= 'pos' and user_pos then
		set_pos(user_pos)
	end
	if mode == 'margin' then
		-- an integer option: a fractional number is rejected, not rounded
		offset = math.floor(offset + 0.5)
		mp.set_property_number('sub-margin-y-offset', offset)
	elseif mode == 'pos' and user_pos then
		set_pos(user_pos - offset)
	end
	applied = { lift = lift, mode = mode }
end

-- The full lift as soon as any of the bar shows: one step, as every new value empties libass's caches.
local function update_lift(h, dims, controls_top, visibility)
	adopt_user_pos()
	local track = mp.get_property_native('current-tracks/sub')
	local target = nil
	if controls_top and visibility > 0 then
		target = controls_top
	end
	-- the sync tool's panel sits where the controls are, whether they show or not
	if sync_panel and sync_panel.y0 then
		target = math.min(target or h, sync_panel.y0)
	end
	if not loaded or not track or not target or not mp.get_property_bool('sub-visibility', true) then
		apply(nil, 0, 0)
		return
	end
	local k = scale(h)
	target = target - GAP * k
	-- from where the user's sub-pos puts them: each point away from 100 moves the line 1 % (measured).
	local below_default = ((user_pos or mp.get_property_number('sub-pos') or 100) - 100) / 100
	local codec = track.codec or ''
	if codec == 'ass' or codec == 'ssa' or IMAGE_CODECS[codec] then
		-- the libass frame of ASS/picture subtitles is the video, not the window
		-- (ass-use-margins=no): their bottom line sits a margin above the
		-- video's bottom edge, and sub-pos moves them by % of the video height
		local frame_h = h - (dims.mt or 0) - (dims.mb or 0)
		if frame_h <= 0 then
			apply(nil, 0, 0)
			return
		end
		local sub_bottom = h - (dims.mb or 0) - ASS_MARGIN * frame_h + below_default * frame_h
		local lift = math.max(0, sub_bottom - target)
		if lift < 0.5 then
			apply(nil, 0, 0)
			return
		end
		apply('pos', lift, lift / frame_h * 100)
	else
		-- text subtitles: their bottom margin is sub-margin-y scaled pixels
		-- (720-line units, scaled with the window unless sub-scale-by-window=no)
		local per_px = mp.get_property_bool('sub-scale-by-window', true) and 720 / h or 1
		local margin = mp.get_property_number('sub-margin-y', 34) / per_px
		local lift = math.max(0, (h - margin + below_default * h) - target)
		if lift < 0.5 then
			apply(nil, 0, 0)
			return
		end
		apply('margin', lift, lift * per_px)
	end
end

local function update()
	local dims = mp.get_property_native('osd-dimensions') or {}
	local h = dims.h or 0
	if (dims.w or 0) <= 0 or h <= 0 then
		-- no OSD surface (--vo=null): the lift follows the bar's reported
		-- geometry, so it can be tested headless
		h = bottom and bottom.height or 0
	end
	local controls_top, visibility = edges(h)
	if h > 0 then
		update_lift(h, dims, controls_top, visibility)
	end
	publish()
end

mp.observe_property('user-data/uosc/bottom-ui', 'native', function(_, value)
	bottom = type(value) == 'table' and value or nil
	update()
end)
mp.observe_property('user-data/subtitle-sync', 'native', function(_, value)
	local panel = type(value) == 'table' and value.open and value.panel or nil
	if (panel and panel.y0) ~= (sync_panel and sync_panel.y0) then
		sync_panel = panel
		update()
	end
end)
mp.observe_property('sub-pos', 'number', function()
	-- the user (or a menu entry) moved the subtitles: that is the new
	-- position to come back to, and the lift is computed again from there
	-- (this script's own write changes no user position: no loop)
	local before = user_pos
	local reset = adopt_user_pos()
	if reset or user_pos ~= before then
		update()
	end
end)
for _, name in ipairs({ 'osd-dimensions', 'current-tracks/sub', 'sub-visibility' }) do
	mp.observe_property(name, 'native', update)
end
mp.register_event('file-loaded', function()
	loaded = true
	update()
end)
mp.register_event('end-file', function()
	loaded = false
	update()
end)
