-- shader-cache (3/11): fewer cache files than the stamp recorded, in a folder as
-- mpv's own cleanup leaves it: just under its 128 MiB limit (whenever a window
-- closes, mpv deletes the objects unread for a day past that limit). That is not
-- a damaged cache -> fresh, no warm-up; counted as deleted, it started a full
-- warm-up at nearly every start once the cache had grown to the limit. Removes
-- the filler and leaves a stamp with another display driver for phase 4.
local base = debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$')
local H = dofile(base .. 'lib/harness.lua')
local R = dofile(base .. 'lib/shader-cache.lua')

H.run(function()
	R.wait_playing(H)
	H.wait_until(function()
		return R.info.state ~= nil and R.info.state ~= 'checking'
	end, 5)
	H.eq("fewer files at mpv's limit: fresh (reasons: " .. tostring(R.info.reasons) .. ')', R.info.state, 'fresh')
	H.check("no warm-up for mpv's own cleanup (" .. R.seq() .. ')', not R.saw('warming'))
	H.check('the check answers within 1 s', (R.info.check_ms or math.huge) < 1000, R.info.check_ms)
	H.info(string.format('check took %d ms over a full folder', R.info.check_ms or -1))

	H.check('filler removed', R.remove_fill() > 0)
	R.write_stamp({ driver = '0.0.0.0-test' })
end)
