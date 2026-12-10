-- shader-cache (2/11): the stamp matches - no warm-up, and the check must not
-- delay the start. Leaves the folder as mpv's own cleanup leaves it, for phase 3.
local base = debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$')
local H = dofile(base .. 'lib/harness.lua')
local R = dofile(base .. 'lib/shader-cache.lua')

H.run(function()
	R.wait_playing(H)
	H.eq('stamp matches: fresh', R.info.state, 'fresh')
	H.check('no warm-up when fresh (' .. R.seq() .. ')', not R.saw('warming'))
	H.check('the check answers within 1 s', (R.info.check_ms or math.huge) < 1000, R.info.check_ms)
	H.info(
		string.format(
			'check took %d ms; playback started %.0f ms after the script loaded',
			R.info.check_ms or -1,
			R.until_playing() * 1000
		)
	)

	-- phase 3: just under mpv's 128 MiB limit, with fewer objects than the stamp counted
	H.info(string.format('filled the folder with %d objects of 3 MiB', R.fill_to_mpv_limit()))
	R.write_stamp({ files = tostring(R.count_objects() + 40) })
end)
