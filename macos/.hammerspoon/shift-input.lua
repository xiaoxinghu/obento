-- Tap Left Shift alone to send the macOS previous-input-source shortcut.
-- Set that shortcut to Ctrl-Shift-Space in Keyboard > Keyboard Shortcuts >
-- Input Sources, freeing Ctrl-Space for dictation. Right Shift is untouched.
local event = hs.eventtap.event
local types = event.types
local masks = event.rawFlagMasks
local pressedKeys = {}
local leftDown = false
local started

local function otherModifiers(flags, raw)
	return flags.ctrl or flags.alt or flags.cmd or flags.fn
		or (raw & masks.deviceRightShift) ~= 0
end

return hs.eventtap.new({
	types.flagsChanged,
	types.keyDown,
	types.keyUp,
	types.leftMouseDown,
	types.rightMouseDown,
	types.otherMouseDown,
	types.leftMouseDragged,
	types.rightMouseDragged,
	types.otherMouseDragged,
	types.scrollWheel,
}, function(e)
	local kind = e:getType()
	if kind ~= types.flagsChanged then
		started = nil
		if kind == types.keyDown then
			pressedKeys[e:getKeyCode()] = true
		elseif kind == types.keyUp then
			pressedKeys[e:getKeyCode()] = nil
		end
		return false
	end

	local raw = e:getRawEventData().CGEventData.flags
	local down = (raw & masks.deviceLeftShift) ~= 0
	local wasDown = leftDown
	leftDown = down
	local now = hs.timer.absoluteTime()
	if down and not wasDown and e:getKeyCode() == 56 then
		started = nil
		if not otherModifiers(e:getFlags(), raw)
			and next(pressedKeys) == nil
			and next(hs.eventtap.checkMouseButtons()) == nil then
			started = now
		end
	elseif wasDown and not down then
		local tap = started and now - started <= 250000000
		started = nil
		if tap and not otherModifiers(e:getFlags(), raw) then
			return false, {
				event.newKeyEvent({ "ctrl", "shift" }, "space", true),
				event.newKeyEvent({ "ctrl", "shift" }, "space", false),
			}
		end
	else
		-- Any other modifier transition cancels the tap, even if released first.
		started = nil
	end
	return false
end):start()
