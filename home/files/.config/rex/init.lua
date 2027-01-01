local scrollback = require("scrollback")

rex.action({
	name = "edit_scrollback",
	title = "Edit Scrollback in Mitos",
	category = "Pane",
	run = scrollback.open,
})

local profiles = {
	{ primary = "cmd", secondary = "shift+cmd", tabs = "alt+cmd" },
	{ primary = "ctrl", secondary = "ctrl+shift", tabs = "ctrl+alt" },
}
local directions = { "left", "right", "up", "down" }
local secondary_actions = {
	{ "backspace", "pane.close" },
	{ "t", "client.tab.new" },
	{ "n", "client.window.new" },
	{ "c", "pane.copy" },
	{ "v", "pane.paste" },
}
local tab_navigation = {
	{ "left", "client.tab.previous" },
	{ "right", "client.tab.next" },
}
local prefix_actions = {
	{ "shift+/", "client.key_hints.show" },
	{ "t", "client.tab.new" },
	{ "c", "pane.copy_mode.enter" },
	{ "left", "client.navigate.back" },
	{ "right", "client.navigate.forward" },
	{ "s>e", "edit_scrollback" },
	{ "a", "pane.view_activity" },
	{ "z", "pane.zoom" },
	{ "r", "client.mode.enter", { name = "resize" } },
	{ "f", "client.find.open" },
	-- Cmd+G starts this sequence instead of running Find Next
	{ "n", "client.find.next" },
	{ "p", "client.find.previous" },
}

-- Exceptions and aliases that differ between the Cmd and Ctrl profiles
local bindings = {
	{ "cmd+k", "com.superlogical.terminal.clear" },
	{ "shift+cmd+k", "session.switch" },
	{ { "ctrl+shift+delete", "ctrl+shift+w" }, "client.tab.close" },
	{ "ctrl+shift+p", "client.palette.toggle" },
	{ "ctrl+pageup", "client.tab.previous" },
	{ "ctrl+pagedown", "client.tab.next" },
	{ "ctrl+enter", "client.window.fullscreen.toggle" },
	{ { "ctrl+=", "ctrl+shift+=" }, "client.font.increase" },
	{ { "shift+cmd+-", "ctrl+-", "ctrl+shift+-" }, "client.font.decrease" },
}

-- Forward terminal shortcuts, queue in OMP/Codex, and preserve navigation
local forwarded_keys = {
	{ "cmd+c", "ctrl+c" },
	{ "cmd+v", "ctrl+v" },
	{ "cmd+r", "ctrl+r" },
	{ "cmd+enter", "ctrl+shift+enter" },
	{ { "cmd+left", "ctrl+left" }, "home" },
	{ { "cmd+right", "ctrl+right" }, "end" },
	{ "alt+left", "alt+b" },
	{ "alt+right", "alt+f" },
}

local function bind(keys, action, args)
	for _, key in ipairs(type(keys) == "table" and keys or { keys }) do
		rex.bind(key, action, args)
	end
end

local function pass_through(prefix)
	bind(prefix .. ">" .. prefix, "pane.send_key", { key = prefix })
end

for _, binding in ipairs(bindings) do
	bind(binding[1], binding[2], binding[3])
end
for _, binding in ipairs(forwarded_keys) do
	bind(binding[1], "pane.send_key", { key = binding[2] })
end

-- Leave the client's default new-tab shortcut to the terminal
rex.unbind("cmd+t")

-- While resizing, stray keys should not reach the terminal
rex.mode("resize", { exclusive = true })
for _, direction in ipairs(directions) do
	bind("resize/" .. direction, "pane.resize", { direction = direction })
	bind("resize/shift+" .. direction, "pane.resize", { direction = direction, amount = 15 })
end
bind("resize/=", "pane.balance")
bind("resize/enter", "client.mode.exit")

for _, profile in ipairs(profiles) do
	for index = 1, 9 do
		bind(profile.primary .. "+" .. index, "client.tab.goto", { index = index })
	end
	bind(profile.primary .. "+0", "client.font.reset")
	bind(profile.primary .. "+,", "client.config.reload")

	for _, binding in ipairs(secondary_actions) do
		bind(profile.secondary .. "+" .. binding[1], binding[2])
	end
	for _, binding in ipairs(tab_navigation) do
		bind(profile.tabs .. "+" .. binding[1], binding[2])
	end
	local split_prefix = profile.secondary .. "+s"
	for _, direction in ipairs(directions) do
		bind(profile.secondary .. "+" .. direction, "pane.focus", { direction = direction })
		bind(split_prefix .. ">" .. direction, "pane.split", { direction = direction })
	end
	bind(split_prefix .. ">shift+/", "client.key_hints.show")

	pass_through(split_prefix)
	pass_through(profile.primary .. "+g")
	for _, binding in ipairs(prefix_actions) do
		bind(profile.primary .. "+g>" .. binding[1], binding[2], binding[3])
	end
end
