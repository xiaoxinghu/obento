-- Run in Hammerspoon: assert(loadfile(".../test/shift-input.lua"))(".../macos/.hammerspoon/shift-input.lua")
local modulePath = ...
local count = 0
local function scenario(name, run)
	local now, callback, buttons = 0, nil, {}
	local types = setmetatable({}, { __index = function(_, key) return key end })
	local fake = {
		timer = { absoluteTime = function() return now end },
		eventtap = {
			checkMouseButtons = function() return buttons end,
			event = {
				types = types,
				rawFlagMasks = { deviceLeftShift = 2, deviceRightShift = 4 },
				newKeyEvent = function(modifiers, key, down)
					return { modifiers = modifiers, key = key, down = down }
				end,
			},
			new = function(_, fn)
				callback = fn
				return { start = function(self) return self end }
			end,
		},
	}
	assert(loadfile(modulePath, "t", setmetatable({ hs = fake }, { __index = _G })))()
	local function send(kind, code, raw, flags, elapsed)
		now = now + (elapsed or 10000000)
		local swallowed, events = callback({
			getType = function() return kind end,
			getKeyCode = function() return code end,
			getRawEventData = function() return { CGEventData = { flags = raw or 0 } } end,
			getFlags = function() return flags or {} end,
		})
		assert(swallowed == false, name .. ": original event must pass through")
		if events then
			assert(#events == 2 and events[1].key == "space" and events[1].down and not events[2].down)
			assert(table.concat(events[1].modifiers, "+") == "ctrl+shift")
		end
		return events ~= nil
	end
	local function down() assert(not send("flagsChanged", 56, 2, { shift = true })) end
	local function up(delay) return send("flagsChanged", 56, 0, {}, delay) end
	run(send, down, up, buttons)
	count = count + 1
	print("PASS " .. name)
end

scenario("quick left tap", function(_, down, up) down(); assert(up()) end)
scenario("long hold", function(_, down, up) down(); assert(not up(300000000)) end)
scenario("right Shift alone", function(send)
	assert(not send("flagsChanged", 60, 4, { shift = true }))
	assert(not send("flagsChanged", 60, 0))
end)
scenario("Shift with typing", function(send, down, up)
	down(); send("keyDown", 0); send("keyUp", 0); assert(not up())
end)
scenario("key already held", function(send, down, up)
	send("keyDown", 0); down(); assert(not up())
	send("keyUp", 0); down(); assert(up())
end)
for _, kind in ipairs({ "leftMouseDown", "rightMouseDown", "otherMouseDown", "leftMouseDragged", "rightMouseDragged", "otherMouseDragged", "scrollWheel" }) do
	scenario("cancel on " .. kind, function(send, down, up)
		down(); send(kind); assert(not up())
	end)
end
scenario("mouse already held", function(_, down, up, buttons)
	buttons.left = true; down(); assert(not up())
end)
scenario("modifier already held", function(send, _, up)
	send("flagsChanged", 56, 2, { shift = true, ctrl = true }); assert(not up())
end)
scenario("modifier pressed and released during tap", function(send, down, up)
	down(); send("flagsChanged", 59, 3, { shift = true, ctrl = true })
	send("flagsChanged", 59, 2, { shift = true }); assert(not up())
end)
scenario("both Shift keys", function(send, down, up)
	down(); send("flagsChanged", 60, 6, { shift = true })
	send("flagsChanged", 60, 2, { shift = true }); assert(not up())
end)
scenario("right Shift held before left", function(send, _, up)
	send("flagsChanged", 60, 4, { shift = true })
	send("flagsChanged", 56, 6, { shift = true })
	assert(not send("flagsChanged", 56, 4, { shift = true }))
	assert(not up())
end)
scenario("repeat taps", function(_, down, up)
	down(); assert(up()); down(); assert(up())
end)
print(string.format("%d scenarios passed", count))
