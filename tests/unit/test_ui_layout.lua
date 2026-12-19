-- UI layout geometry contract tests (lobby_ui + coop.ui)
-- Verifies dynamic font-height-based row/control metrics, no overlaps, no clipping across target resolutions.
local lobby = require("coop.lobby_ui")
local hud = require("coop.ui")

assert(type(lobby.build_layout) == "function", "lobby_ui.build_layout missing")
assert(type(lobby.validate_layout) == "function", "lobby_ui.validate_layout missing")
assert(type(hud.build_layout) == "function", "ui.build_layout missing")
assert(type(hud.validate_layout) == "function", "ui.validate_layout missing")

local function utf8_len(s)
	return #s
end

local function make_measure(fh)
	return function(text)
		text = tostring(text or "")
		-- Simple deterministic metric, mixed ASCII/CJK text approximated conservatively.
		local w = 0
		for i = 1, #text do
			local b = text:byte(i)
			if b >= 128 then
				w = w + fh * 0.62
			else
				w = w + fh * 0.56
			end
		end
		return w
	end
end

local cases = {
	{ name = "1280x720", w = 1280, h = 720, fh = 23 },
	{ name = "1707x1067", w = 1707, h = 1067, fh = 32 },
	{ name = "1920x1080", w = 1920, h = 1080, fh = 35 },
	{ name = "2560x1440", w = 2560, h = 1440, fh = 40 },
	{ name = "1280x720@hidpi(2x pixels)", w = 2560, h = 1440, fh = 30 },
	{ name = "1920x1080@smallfont", w = 1920, h = 1080, fh = 18 }
}

local rooms = {
	{ name = "KR3P Room Alpha", ip = "192.168.1.20", port = 22122 },
	{ name = "房间 Bravo", ip = "10.0.0.8", port = 22123 },
	{ name = "A very long room name that should be ellipsized without overlap", ip = "172.16.20.5", port = 22124 },
	{ name = "Room D", ip = "192.168.31.77", port = 22125 },
	{ name = "Room E", ip = "10.208.153.184", port = 22126 },
	{ name = "Room F", ip = "192.168.50.10", port = 22127 }
}

local fields = {
	nickname = "PlayerLongNickname测试",
	room_name = "KR 3P Co-op Room 房间名很长",
	hero_index = 1,
	host_port = "22122",
	discovery_port = "22124",
	host_ip = "192.168.153.184",
	join_port = "22122",
	level_idx = 7,
	difficulty = 2,
	count_mult = 1.25,
	health_mult = 1.0,
	damage_mult = 1.0,
	speed_mult = 1.0
}

local room_state = {
	room_name = "房间 Room Alpha",
	seats = {
		[1] = { nickname = "P1-房主Host", hero = "hero_ashbite", connected = true, ready = true },
		[2] = { nickname = "P2-ClientLong", hero = "hero_alleria", connected = true, ready = true },
		[3] = { nickname = "P3-Client", hero = "hero_malik", connected = false, ready = false }
	}
}

for _, c in ipairs(cases) do
	local base = {
		win_w = c.w,
		win_h = c.h,
		font_h = c.fh,
		measure = make_measure(c.fh),
		fields = fields,
		hero = "hero_ashbite",
		rooms = rooms,
		room = nil,
		state = "LOBBY",
		error = "",
		status = "Room created: " .. fields.room_name,
		focus = "room_name"
	}

	-- Main lobby page: full room list, mixed Chinese/English, long names
	local main_input = {}
	for k, v in pairs(base) do main_input[k] = v end
	main_input.page = "main"

	local main_layout = lobby.build_layout(main_input)
	local ok, errors = lobby.validate_layout(main_layout)

	assert(ok, string.format("[lobby main %s] layout invalid:\n%s", c.name, table.concat(errors, "\n")))
	assert(main_layout.line_height >= c.fh * 1.45, "line_height must be >= 1.45*font_height")
	assert(main_layout.scroll_y == 0, "main page should fit standard resolutions without scrolling")
	assert(main_layout.max_scroll == 0, string.format("[lobby main %s] overflow content=%d body=%d", c.name, main_layout.content_height, main_layout.window.body_height))
	assert(#main_layout.buttons > 10 and #main_layout.field_rects == 6, "expected all main controls present")
	for _, t in ipairs(main_layout.texts) do
		if t.owner_type == "button" and not tostring(t.owner):match("^join_room_") then
			assert(not t.text:match("%.%.%.$"), "main button label truncated: " .. tostring(t.raw))
		end
	end

	-- Room page (host) with config controls
	local host_input = {}
	for k, v in pairs(base) do host_input[k] = v end
	host_input.page = "room"
	host_input.room = room_state
	host_input.is_host = true
	host_input.start_enabled = false
	host_input.status = ""
	local host_layout = lobby.build_layout(host_input)
	ok, errors = lobby.validate_layout(host_layout)
	assert(ok, string.format("[lobby room host %s] layout invalid:\n%s", c.name, table.concat(errors, "\n")))
	assert(host_layout.max_scroll == 0, string.format("[lobby room host %s] overflow", c.name))
	local btn_names = {}
	for _, b in ipairs(host_layout.buttons) do btn_names[b.name] = b end
	for _, need in ipairs({ "cfg_level_prev", "cfg_level_next", "cfg_diff_prev", "cfg_diff_next", "cfg_count_minus", "cfg_count_plus", "hero_prev", "hero_next", "toggle_ready", "start_match", "leave_room", "close_lobby" }) do
		assert(btn_names[need], "missing room button " .. need)
	end
	assert(btn_names.start_match.enabled == false, "start_match must be disabled until all seats ready")

	-- Room page (client read-only config)
	local client_input = {}
	for k, v in pairs(base) do client_input[k] = v end
	client_input.page = "room"
	client_input.room = room_state
	client_input.is_host = false
	client_input.status = ""
	local client_layout = lobby.build_layout(client_input)
	ok, errors = lobby.validate_layout(client_layout)
	assert(ok, string.format("[lobby room client %s] layout invalid:\n%s", c.name, table.concat(errors, "\n")))
	assert(client_layout.max_scroll == 0, string.format("[lobby room client %s] overflow", c.name))

	-- In-game HUD with summaries, spectate banner, toast, view/transfer/ratio buttons
	local hud_layout = hud.build_layout({
		win_w = c.w,
		win_h = c.h,
		font_h = c.fh,
		measure = make_measure(c.fh),
		lines = {
			"Room: 房间 Room Alpha  |  Phase: WAVE 3  |  Gold: 1250",
			"Ratio: killer 60% / allies 20% each  |  Lives: 20  |  Seat: P1 (Host)",
			"P2 alleria ONLINE  G:800  E:3  |  P3 malik OFFLINE"
		},
		spectating_text = "Spectating P2 (READ-ONLY) - click View P1 to return",
		toast = "Host changed ratio: killer 50% / allies 25% each",
		view_buttons = {
			{ name = "view_1", label = "Self P1", enabled = true, action = "view", arg = 1 },
			{ name = "view_2", label = "View P2 !", enabled = true, action = "view", arg = 2, alert = true },
			{ name = "view_3", label = "View P3", enabled = true, action = "view", arg = 3 }
		},
		transfer_buttons = {
			{ name = "transfer_2", label = "Give P2 -100G", enabled = true, action = "transfer", arg = 2 },
			{ name = "transfer_3", label = "Give P3 -100G", enabled = false, action = "transfer", arg = 3 }
		},
		ratio_buttons = {
			{ name = "ratio_minus", label = "-5%", enabled = true, action = "ratio", arg = 0.55 },
			{ name = "ratio_plus", label = "+5%", enabled = true, action = "ratio", arg = 0.65 },
			{ name = "ratio_0", label = "0%", enabled = true, action = "ratio", arg = 0 },
			{ name = "ratio_50", label = "50%", enabled = true, action = "ratio", arg = 0.5 },
			{ name = "ratio_100", label = "100%", enabled = true, action = "ratio", arg = 1 }
		}
	})
	ok, errors = hud.validate_layout(hud_layout)
	assert(ok, string.format("[HUD %s] layout invalid:\n%s", c.name, table.concat(errors, "\n")))
	assert(#hud_layout.buttons == 10, "expected 3 view + 2 transfer + 5 ratio buttons")
	assert(hud_layout.line_height >= c.fh * 1.45, "HUD line_height must be >= 1.45*font_height")
	for _, t in ipairs(hud_layout.texts) do
		assert(not t.text:match("%.%.%.$"), "HUD text truncated: " .. tostring(t.raw))
	end
end

return "PASS"
