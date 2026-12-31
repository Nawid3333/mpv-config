-- Files marked together in Explorer are the whole playlist, in a window where autoload.lua has added a file's folder
-- before too (single-instance.lua switches it off for them); a file opened alone gets its folder again. The marked ones
-- are songs beside the videos it added: what it has added once it leaves out by itself.
local H = dofile(debug.getinfo(1, 'S').source:match('^@(.*[/\\])[^/\\]+[/\\][^/\\]+$') .. 'lib/harness.lua')

local function names()
	local list = {}
	for i, entry in ipairs(mp.get_property_native('playlist') or {}) do
		list[i] = entry.filename:match('([^/\\]+)%.[^.]+$')
	end
	return table.concat(list, ' ')
end

local function playing()
	return (mp.get_property('filename/no-ext'))
end

local function open_here(...)
	local files = {}
	for i, name in ipairs({ ... }) do
		files[i] = H.media_path('marked/' .. name)
	end
	mp.commandv('script-message-to', 'single_instance', 'open', 'replace', '', unpack(files))
	H.wait_until(function()
		return (mp.get_property_native('user-data/single-instance') or {}).offer ~= nil
	end, 3)
	mp.commandv('script-message-to', 'single_instance', 'choose', 'here')
end

H.run(function()
	H.expect('a file alone: its folder is the playlist', names, '1 2 3 4', nil, 5)
	for round = 1, 3 do
		open_here('a.flac', 'c.flac')
		H.expect('round ' .. round .. ': two marked files play from the first', playing, 'a', nil, 5)
		H.sleep(0.3) -- autoload.lua adds the folder at start-file
		H.eq('... and are the whole playlist', names(), 'a c')
		mp.commandv('playlist-next')
		H.expect('... the second follows', playing, 'c', nil, 5)
		H.sleep(0.3)
		H.eq('... still without the folder', names(), 'a c')
		mp.commandv('playlist-prev')
		H.expect('... back to the first', playing, 'a', nil, 5)
		mp.commandv('playlist-remove', 'current')
		H.expect('... that one removed while it plays: the other plays', playing, 'c', nil, 5)
		H.sleep(0.3)
		H.eq('... and is all that is left', names(), 'c')
		open_here('4.mkv')
		H.expect('... a file alone after them gets its folder again', names, '1 2 3 4', nil, 5)
	end

	-- autoload.lua switched off by the user stays off after a selection
	mp.commandv('change-list', 'script-opts', 'append', 'autoload-disabled=yes')
	open_here('a.flac', 'c.flac')
	H.expect('autoload.lua switched off: marked files play', playing, 'a', nil, 5)
	open_here('4.mkv')
	H.expect('... and a file alone', playing, '4', nil, 5)
	H.sleep(0.3)
	H.eq('... without its folder: it is still off', names(), '4')
end)
