-- thumbfast and a video mpv reads from a pipe (`type clip.mkv | mpv -`; /dev/stdin, fd:// and fdclose:// too): no
-- thumbnails, as upstream has it since 3b02f84d. The thumbnailer, a second mpv, cannot read that pipe; uosc would show
-- thumbnails that never come. A local file after it in the same mpv gets them again. The pipe is the runner's: the
-- phase's Stdin file goes to mpv's stdin (run-tests.ps1).
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')
local utils = require('mp.utils')

local last = nil
mp.register_script_message('thumbfast-info', function(json)
	last = utils.parse_json(json)
end)

-- "off"/"on" once thumbfast knows the video's size: before that it is off for every file.
local function state()
	if not last or (last.width or 0) == 0 then
		return 'no size yet'
	end
	return last.disabled and 'off' or 'on'
end

H.run(function()
	H.eq('mpv plays its stdin', mp.get_property('path'), '-')
	H.expect('a pipe: no thumbnails', state, 'off', nil, 5)
	H.sleep(0.5)
	H.eq('... and it stays so', state(), 'off')

	last = nil
	H.check('a local file loads', H.load(H.media_path('plain/clip.mkv')))
	H.expect('a local file after it: thumbnails', state, 'on', nil, 5)
end)
