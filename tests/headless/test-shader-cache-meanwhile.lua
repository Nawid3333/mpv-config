-- shader-cache: two players started together. This one finds the cache stale and waits for its video to play; the other
-- one's warm-up ends in that wait (here: the test writes the stamp it leaves). Nothing is left to warm then - it ran a
-- whole second warm-up, as the stamp was read only once, before the wait.
local base = debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$')
local H = dofile(base .. 'lib/harness.lua')
local R = dofile(base .. 'lib/shader-cache.lua')

H.run(function()
	H.wait_until(function()
		return R.saw('stale') and R.info.fingerprint ~= nil
	end, 10)
	H.check('the cache is stale at the start', R.saw('stale'), R.seq())
	R.write_stamp({})
	R.wait_playing(H)
	H.expect('warmed by another player meanwhile: nothing to do', function()
		return R.info.state
	end, 'fresh', nil, 8)
	H.check('... no warm-up ran', not R.saw('warming'), R.seq())
	H.check('... and no lock was left', #R.leftovers() == 0, table.concat(R.leftovers(), ', '))
end)
