-- track-save/progress.lua - runs inside the hidden mpv that records a track (main.lua's mpv backend, --script):
-- writes how far it got into the file main.lua reads, in the form of ffmpeg's -progress (out_time_us=...).
local mp = require('mp')

local file = mp.get_opt('track_save-progress')

mp.add_periodic_timer(0.5, function()
	local pos = mp.get_property_number('time-pos')
	if not file or not pos then
		return
	end
	local f = io.open(file, 'wb')
	if f then
		f:write(string.format('out_time_us=%d\nprogress=continue\n', math.floor(math.max(0, pos) * 1e6)))
		f:close()
	end
end)
