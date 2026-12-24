-- source-info.lua with nothing loaded (mpv started without a file, as from the
-- Start menu): the Source button names no source. It read "File", its menu
-- "Source: local file" (2026-10-10 review).
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')

H.run(function()
	-- phase late-uosc: no scripts but source-info.lua, uosc loaded after 2 s (a slow start)
	if os.getenv('MPV_TEST_PHASE') == 'late-uosc' then
		H.sleep(2)
		H.eq('no uosc yet: the button is not there', mp.get_property_native('user-data/source-info/sent'), false)
		mp.commandv('load-script', mp.command_native({ 'expand-path', '~~/Scripts/uosc' }))
		H.expect('uosc started late: the button reaches it', function()
			return mp.get_property_native('user-data/source-info/sent')
		end, true, nil, 5)
		return
	end
	H.sleep(1)
	H.eq('nothing loaded: the Source button has no badge', mp.get_property_native('user-data/source-info/badge'), '')
end, { wait_file = false })
