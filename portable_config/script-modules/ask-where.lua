-- ask-where.lua (loaded with dofile): whether a file or stream that comes while another plays is asked about with
-- banners - "Play here", "Add to queue", "Play in a new window" (single-instance.lua, faststream-offer.lua) - or plays
-- in this window at once. One switch for the PC: settings.json's ask_where, which the bar's button switches
-- (settings.lua). Read from the file at each use: another mpv window may have switched it since this one started.
local mp = require('mp')
local utils = require('mp.utils')

local FILE = mp.command_native({ 'expand-path', '~~state/settings.json' })

local M = {}

--- The switch as a settings table holds it: on unless set off (no file, no key, another value: the banners ask).
---@param data table|nil
---@return boolean
function M.of(data)
	if type(data) ~= 'table' then
		return true
	end
	local v = data.ask_where
	return not (v == false or v == 'no' or v == 'false')
end

--- The switch now, as settings.json holds it.
---@return boolean
function M.asking()
	local file = io.open(FILE, 'rb')
	if not file then
		return true
	end
	local text = file:read('*a')
	file:close()
	return M.of(utils.parse_json(text or ''))
end

--- For banners that ask: calls back once the switch goes off, in whichever window. Kill the timer with the banners.
---@param off fun()
---@return table timer
function M.when_off(off)
	local timer
	timer = mp.add_periodic_timer(0.5, function()
		if not M.asking() then
			timer:kill()
			off()
		end
	end)
	return timer
end

return M
