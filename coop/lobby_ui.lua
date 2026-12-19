-- 图形化三人联机大厅（主菜单/地图入口按钮 + 独立大厅 overlay）
-- 支持 P1 建房、UDP 自动搜房列表、IP 直连、3 席位准备与房主开始进关
local lobby_ui = {}

local DEFAULT_PORT = 22122
local DEFAULT_DISCOVERY_PORT = 22124

local _open = false
local _focus = nil
local _error = ""
local _status = ""
local _rooms = {}
local _last_refresh = 0
local _map_btn_rect = nil
local _fields = nil

local function now_ts()
	if love and love.timer and love.timer.getTime then
		return love.timer.getTime()
	end

	return os.clock()
end

local function get_session()
	local ok, session = pcall(require, "coop.session")

	if ok and session then
		return session
	end

	return nil
end

local function get_hero_names()
	local ok, HEROES = pcall(require, "heroes.registry")

	if ok and HEROES then
		if not HEROES.inited and HEROES.init then
			pcall(HEROES.init, HEROES)
		end

		local names = {}

		if HEROES.all then
			local list = HEROES:all() or {}

			for i = 1, #list do
				if list[i].name then
					names[#names + 1] = list[i].name
				end
			end
		end

		if #names > 0 then
			table.sort(names)

			return names
		end
	end

	return { "hero_alleria", "hero_ashbite", "hero_gerald", "hero_malik" }
end

local function default_heroes()
	local ok, storage = pcall(require, "all.storage")
	local selected = nil

	if ok and storage then
		local ok_s, slot = pcall(storage.load_slot, storage)

		if ok_s and slot and slot.heroes and slot.heroes.selected and slot.heroes.selected[1] then
			selected = slot.heroes.selected[1]
		end
	end

	return selected
end

local function default_fields()
	local heroes = get_hero_names()
	local hero = default_heroes() or "hero_gerald"
	local hero_index = 1

	for i = 1, #heroes do
		if heroes[i] == hero then
			hero_index = i

			break
		end
	end

	return {
		nickname = "Player",
		room_name = "KR 3P Co-op Room",
		hero_index = hero_index,
		host_port = tostring(DEFAULT_PORT),
		discovery_port = tostring(DEFAULT_DISCOVERY_PORT),
		host_ip = "127.0.0.1",
		join_port = tostring(DEFAULT_PORT),
		level_idx = 7,
		difficulty = 2,
		count_mult = 1.0,
		health_mult = 1.0,
		damage_mult = 1.0,
		speed_mult = 1.0
	}
end

local function clamp(v, lo, hi)
	if v < lo then
		return lo
	end

	if v > hi then
		return hi
	end

	return v
end

local function ensure_fields()
	if not _fields then
		_fields = default_fields()
	end

	return _fields
end

local function hero_names()
	return get_hero_names()
end

local function current_hero()
	local f = ensure_fields()
	local names = hero_names()
	f.hero_index = clamp(math.floor(tonumber(f.hero_index) or 1), 1, #names)

	return names[f.hero_index] or names[1]
end

local function set_error(msg)
	_error = tostring(msg or "")
	_status = ""
end

local function set_status(msg)
	_status = tostring(msg or "")
	_error = ""
end

local function ensure_discovery()
	local session = get_session()

	if not session or session.is_active() then
		return
	end

	local f = ensure_fields()
	local port = tonumber(f.discovery_port) or DEFAULT_DISCOVERY_PORT
	pcall(session.start_discovery, port)
	_rooms = {}
	_last_refresh = 0
end

function lobby_ui.open()
	ensure_fields()
	_open = true
	_focus = nil
	_error = ""
	_status = ""
	ensure_discovery()

	if love and love.keyboard and love.keyboard.setTextInput then
		pcall(love.keyboard.setTextInput, true)
	end

	return lobby_ui.get_view_model()
end

function lobby_ui.close_lobby()
	local session = get_session()

	if session and session.is_active() then
		session.close()
	end

	_open = false
	_focus = nil

	if love and love.keyboard and love.keyboard.setTextInput then
		pcall(love.keyboard.setTextInput, false)
	end
end

function lobby_ui.leave_room()
	local session = get_session()

	if session and session.is_active() then
		session.close()
	end

	_error = ""
	_status = "Left room"
	ensure_discovery()
end

function lobby_ui.is_open()
	return _open
end

function lobby_ui.get_field(name)
	return ensure_fields()[name]
end

function lobby_ui.set_field(name, value)
	local f = ensure_fields()
	local names = hero_names()

	if name == "hero_index" or name == "hero" then
		if type(value) == "string" then
			for i = 1, #names do
				if names[i] == value then
					f.hero_index = i

					return value
				end
			end
		else
			f.hero_index = clamp(math.floor(tonumber(value) or 1), 1, #names)

			return current_hero()
		end
	end

	if name == "level_idx" or name == "difficulty" or name == "count_mult" or name == "health_mult" or name == "damage_mult" or name == "speed_mult" or name == "hero_index" then
		f[name] = tonumber(value) or f[name]
	else
		f[name] = tostring(value or "")
	end

	if name == "discovery_port" and _open then
		local session = get_session()

		if session and not session.is_active() then
			ensure_discovery()
		end
	end

	return f[name]
end

local function hero_step(delta)
	local f = ensure_fields()
	local names = hero_names()

	f.hero_index = ((f.hero_index - 1 + delta) % #names) + 1

	return current_hero()
end

local function host_config_from_fields()
	local f = ensure_fields()

	return {
		gen_id = "kr1",
		level_idx = clamp(math.floor(tonumber(f.level_idx) or 7), 1, 12),
		level_mode = 1,
		level_difficulty = clamp(math.floor(tonumber(f.difficulty) or 2), 1, 4),
		enemy_count_multiplier = clamp(tonumber(f.count_mult) or 1, 0.25, 10),
		enemy_health_multiplier = clamp(tonumber(f.health_mult) or 1, 0.25, 10),
		enemy_damage_multiplier = clamp(tonumber(f.damage_mult) or 1, 0.25, 10),
		enemy_speed_multiplier = clamp(tonumber(f.speed_mult) or 1, 0.25, 10),
		initial_killer_ratio = 0.6
	}
end

local function sync_fields_from_session(session)
	if not session or not session.is_active() then
		return
	end

	local snap = session.get_room_state()
	local cfg = snap.config

	if cfg then
		local f = ensure_fields()
		f.level_idx = tonumber(cfg.level_idx) or f.level_idx
		f.difficulty = tonumber(cfg.level_difficulty) or f.difficulty
		f.count_mult = tonumber(cfg.enemy_count_multiplier) or f.count_mult
		f.health_mult = tonumber(cfg.enemy_health_multiplier) or f.health_mult
		f.damage_mult = tonumber(cfg.enemy_damage_multiplier) or f.damage_mult
		f.speed_mult = tonumber(cfg.enemy_speed_multiplier) or f.speed_mult
	end
end

local function apply_host_config()
	local session = get_session()

	if not session or not session.is_active() then
		set_error("Not in a room")

		return false
	end

	local ok, err = session.set_match_config(host_config_from_fields())

	if not ok then
		set_error(err or "Config locked")

		return false
	end

	set_status("Room config updated")

	return true
end

local function action_host_create()
	local session = get_session()
	local f = ensure_fields()

	if not session then
		set_error("Co-op module unavailable")

		return
	end

	local port = tonumber(f.host_port) or DEFAULT_PORT
	session.close()
	local ok, err = session.host_start({
		port = port,
		discovery_port = tonumber(f.discovery_port) or DEFAULT_DISCOVERY_PORT,
		room_name = f.room_name,
		nickname = f.nickname,
		hero = current_hero(),
		config = host_config_from_fields()
	})

	if not ok then
		set_error(err or "Host failed")

		return
	end

	_focus = nil
	set_status("Room created: " .. tostring(f.room_name))
end

local function action_join_ip()
	local session = get_session()
	local f = ensure_fields()

	if not session then
		set_error("Co-op module unavailable")

		return
	end

	local ip = tostring(f.host_ip or "")

	if ip == "" then
		set_error("Please input host IP")

		return
	end

	local port = tonumber(f.join_port) or DEFAULT_PORT
	local ok, err = session.join(ip, port, {
		nickname = f.nickname,
		hero = current_hero()
	})

	if not ok then
		set_error(err or "Join failed")

		return
	end

	_focus = nil
	set_status("Joining " .. ip .. ":" .. tostring(port) .. "...")
end

local function action_join_room(room)
	local session = get_session()
	local f = ensure_fields()

	if not session or not room then
		return
	end

	local ok, err = session.join(room.ip, room.port, {
		nickname = f.nickname,
		hero = current_hero()
	})

	if not ok then
		set_error(err or "Join room failed")

		return
	end

	_focus = nil
	set_status("Joining room: " .. tostring(room.name) .. " @ " .. tostring(room.ip) .. ":" .. tostring(room.port))
end

local function action_toggle_ready()
	local session = get_session()

	if not session or not session.is_active() then
		return
	end

	local snap = session.get_room_state()
	local seat = snap.seats[snap.seat_id or 0]
	local ready = seat and seat.ready == true
	local ok, err = session.set_ready(not ready)

	if not ok then
		set_error(err or "Ready failed")
	end
end

local function action_start_match()
	local session = get_session()

	if not session or not session.is_host() then
		set_error("Only host can start")

		return
	end

	local snap = session.get_room_state()

	if not (snap.seats[2].connected and snap.seats[2].ready and snap.seats[3].connected and snap.seats[3].ready) then
		set_error("All players must be connected and ready")

		return
	end

	local ok, err = session.host_begin_match()

	if not ok then
		set_error(err or "Cannot start match")

		return
	end

	session.enter_match()
	_open = false

	if love and love.keyboard and love.keyboard.setTextInput then
		pcall(love.keyboard.setTextInput, false)
	end
end

local function action_cycle_hero(delta, in_room)
	if in_room then
		local f = ensure_fields()
		local hero = hero_step(delta)
		local session = get_session()

		if session and session.is_active() then
			local ok, err = session.set_local_heroes({ hero })

			if not ok then
				set_error(err or "Hero change failed")
			end
		end
	else
		hero_step(delta)
	end
end

local function refresh_rooms()
	local session = get_session()

	if not session then
		_rooms = {}

		return _rooms
	end

	if not session.is_active() then
		_rooms = session.get_discovered_rooms() or {}
	end

	_last_refresh = now_ts()

	return _rooms
end

function lobby_ui.refresh_rooms()
	return refresh_rooms()
end

function lobby_ui.click_button(name)
	local session = get_session()
	local f = ensure_fields()
	local active = session and session.is_active() and session.get_state() ~= "IDLE"
	local page = active and "room" or "main"
	local names = hero_names()
	local cfg = session and active and session.get_room_state().config or nil
	local stat_name, stat_op = name:match("^cfg_(%a+)_(minus)$")

	if not stat_name then
		stat_name, stat_op = name:match("^cfg_(%a+)_(plus)$")
	end

	if not stat_name then
		local s, o = name:match("^(%a+)_(minus)$")

		if s == "count" or s == "health" or s == "damage" or s == "speed" then
			stat_name, stat_op = s, o
		end
	end

	if not stat_name then
		local s, o = name:match("^(%a+)_(plus)$")

		if s == "count" or s == "health" or s == "damage" or s == "speed" then
			stat_name, stat_op = s, o
		end
	end

	if name == "close_lobby" then
		lobby_ui.close_lobby()

		return { ok = true, action = name }
	elseif name == "leave_room" then
		lobby_ui.leave_room()

		return { ok = true, action = name }
	elseif name == "host_create" and page == "main" then
		action_host_create()
	elseif name == "join_ip" and page == "main" then
		action_join_ip()
	elseif name == "refresh_rooms" and page == "main" then
		refresh_rooms()
		set_status("Rooms refreshed: " .. tostring(#_rooms))
	elseif name:match("^join_room_(%d+)$") and page == "main" then
		local idx = tonumber(name:match("^join_room_(%d+)$"))
		refresh_rooms()
		action_join_room(_rooms[idx])
	elseif name == "hero_prev" then
		action_cycle_hero(-1, page == "room")
	elseif name == "hero_next" then
		action_cycle_hero(1, page == "room")
	elseif name == "level_prev" or name == "cfg_level_prev" then
		f.level_idx = clamp((tonumber(f.level_idx) or 7) - 1, 1, 12)

		if page == "room" then
			apply_host_config()
		end
	elseif name == "level_next" or name == "cfg_level_next" then
		f.level_idx = clamp((tonumber(f.level_idx) or 7) + 1, 1, 12)

		if page == "room" then
			apply_host_config()
		end
	elseif name == "diff_prev" or name == "cfg_diff_prev" then
		f.difficulty = clamp((tonumber(f.difficulty) or 2) - 1, 1, 4)

		if page == "room" then
			apply_host_config()
		end
	elseif name == "diff_next" or name == "cfg_diff_next" then
		f.difficulty = clamp((tonumber(f.difficulty) or 2) + 1, 1, 4)

		if page == "room" then
			apply_host_config()
		end
	elseif stat_name then
		local key = stat_name .. "_mult"
		local delta = stat_op == "plus" and 0.25 or -0.25
		f[key] = clamp((tonumber(f[key]) or 1) + delta, 0.25, 10)

		if page == "room" then
			apply_host_config()
		end
	elseif name == "toggle_ready" and page == "room" then
		action_toggle_ready()
	elseif name == "start_match" and page == "room" then
		action_start_match()
	else
		return { ok = false, error = "unknown or disabled action: " .. tostring(name) }
	end

	return {
		ok = _error == "",
		error = _error ~= "" and _error or nil,
		action = name,
		hero = current_hero(),
		hero_count = #names,
		config = cfg
	}
end

local function add_btn(list, name, label, x, y, w, h, enabled, kind)
	list[#list + 1] = {
		name = name,
		label = label,
		x = math.floor(x),
		y = math.floor(y),
		w = math.floor(w),
		h = math.floor(h),
		enabled = enabled == true,
		kind = kind or "button"
	}
end

local function add_field(list, name, label, value, x, y, w, h)
	list[#list + 1] = {
		name = name,
		label = label,
		value = tostring(value or ""),
		x = math.floor(x),
		y = math.floor(y),
		w = math.floor(w),
		h = math.floor(h),
		focus = _focus == name
	}
end

--- 生成当前大厅视图（按钮/字段布局与状态，供绘制与测试共用）
function lobby_ui.get_view_model()
	local session = get_session()
	local f = ensure_fields()
	local names = hero_names()
	local active = session and session.is_active() and session.get_state() ~= "IDLE" and session.get_state() ~= "CONNECTING"
	local connecting = session and session.get_state() == "CONNECTING"
	local page = (active or connecting) and "room" or "main"
	local buttons = {}
	local field_rects = {}
	local win_w, win_h = 1024, 768

	if love and love.graphics and love.graphics.getDimensions then
		local ok, w, h = pcall(love.graphics.getDimensions)

		if ok and w and h and w > 0 and h > 0 then
			win_w, win_h = w, h
		end
	end

	local panel_w = math.min(math.max(win_w - 40, 300), 1120)
	local panel_h = math.min(math.max(win_h - 40, 220), 760)
	local x0 = math.floor((win_w - panel_w) * 0.5)
	local y0 = math.floor((win_h - panel_h) * 0.5)
	local pad = 18
	local col_w = math.floor((panel_w - pad * 3) * 0.5)
	local left_x = x0 + pad
	local right_x = x0 + pad * 2 + col_w
	local y = y0 + 62
	local room_state = (active or connecting) and session.get_room_state() or nil
	local rooms = {}

	if not active and not connecting then
		rooms = _rooms or {}
		sync_fields_from_session(session)
		-- host form left
		add_field(field_rects, "room_name", "Room", f.room_name, left_x + 72, y, col_w - 82, 22)
		y = y + 28
		add_field(field_rects, "nickname", "Name", f.nickname, left_x + 72, y, col_w - 82, 22)
		y = y + 28
		add_btn(buttons, "hero_prev", "<", left_x + 72, y, 26, 22, true)
		add_btn(buttons, "hero_next", ">", left_x + 102, y, 26, 22, true)
		add_btn(buttons, "host_create", "Create Room", left_x + col_w - 132, y, 126, 24, true, "primary")
		y = y + 28
		add_field(field_rects, "host_port", "Port", f.host_port, left_x + 72, y, 68, 22)
		add_field(field_rects, "discovery_port", "UDP", f.discovery_port, left_x + 188, y, 68, 22)
		y = y + 28
		add_btn(buttons, "level_prev", "L-", left_x + 90, y, 28, 22, true)
		add_btn(buttons, "level_next", "L+", left_x + 122, y, 28, 22, true)
		add_btn(buttons, "diff_prev", "D-", left_x + 190, y, 28, 22, true)
		add_btn(buttons, "diff_next", "D+", left_x + 222, y, 28, 22, true)
		y = y + 26

		local stats = {
			{ "count", "Count" },
			{ "health", "HP" },
			{ "damage", "DMG" },
			{ "speed", "SPD" }
		}

		for i = 1, #stats do
			local key, label = stats[i][1], stats[i][2]
			add_btn(buttons, key .. "_minus", "-", left_x + 90, y, 26, 21, true)
			add_btn(buttons, key .. "_plus", "+", left_x + 120, y, 26, 21, true)
			y = y + 24
		end

		add_btn(buttons, "close_lobby", "Close", x0 + panel_w - 78, y0 + panel_h - 34, 62, 24, true, "secondary")

		-- join form right
		local ry = y0 + 62
		add_field(field_rects, "host_ip", "Host IP", f.host_ip, right_x + 72, ry, col_w - 82, 22)
		ry = ry + 28
		add_field(field_rects, "join_port", "Port", f.join_port, right_x + 72, ry, 68, 22)
		add_btn(buttons, "join_ip", "Join by IP", right_x + 152, ry, 96, 22, true, "primary")
		ry = ry + 28
		add_btn(buttons, "refresh_rooms", "Refresh Rooms", right_x, ry, 130, 24, true)
		ry = ry + 30

		for i = 1, math.min(#rooms, 6) do
			local room = rooms[i]
			local enabled = room and room.ip and room.port

			add_btn(buttons, "join_room_" .. i, string.format("%s (%s:%d)", tostring(room and room.name or "?"), tostring(room and room.ip or "?"), tonumber(room and room.port or 0)), right_x, ry, col_w, 24, enabled, "room")
			ry = ry + 27
		end
	else
		-- room page
		local is_host = session and session.is_host()
		local cfg = room_state and room_state.config or {}

		f.level_idx = tonumber(cfg.level_idx) or f.level_idx
		f.difficulty = tonumber(cfg.level_difficulty) or f.difficulty
		f.count_mult = tonumber(cfg.enemy_count_multiplier) or f.count_mult
		f.health_mult = tonumber(cfg.enemy_health_multiplier) or f.health_mult
		f.damage_mult = tonumber(cfg.enemy_damage_multiplier) or f.damage_mult
		f.speed_mult = tonumber(cfg.enemy_speed_multiplier) or f.speed_mult

		local ry = y0 + 70

		ry = ry + 3 * 34 + 14

		if is_host then
			ry = ry + 12
			add_btn(buttons, "cfg_level_prev", "L-", left_x + 90, ry, 28, 22, true)
			add_btn(buttons, "cfg_level_next", "L+", left_x + 122, ry, 28, 22, true)
			add_btn(buttons, "cfg_diff_prev", "D-", left_x + 190, ry, 28, 22, true)
			add_btn(buttons, "cfg_diff_next", "D+", left_x + 222, ry, 28, 22, true)
			ry = ry + 24

			local stats = { "count", "health", "damage", "speed" }

			for i = 1, #stats do
				local key = stats[i]
				add_btn(buttons, "cfg_" .. key .. "_minus", "-", left_x + 90, ry, 26, 21, true)
				add_btn(buttons, "cfg_" .. key .. "_plus", "+", left_x + 120, ry, 26, 21, true)
				ry = ry + 23
			end
		end

		ry = ry + 8
		add_btn(buttons, "hero_prev", "<", left_x, ry, 26, 22, true)
		add_btn(buttons, "hero_next", ">", left_x + 30, ry, 26, 22, true)
		add_btn(buttons, "toggle_ready", "Ready / Unready", left_x + 70, ry, 126, 22, true)

		if is_host then
			local ready_all = room_state and room_state.seats[2].connected and room_state.seats[2].ready and room_state.seats[3].connected and room_state.seats[3].ready
			add_btn(buttons, "start_match", "Start Match", right_x, ry, 120, 24, ready_all == true, "primary")
		end

		add_btn(buttons, "leave_room", "Leave Room", right_x, y0 + panel_h - 34, 96, 24, true, "secondary")
		add_btn(buttons, "close_lobby", "Close", x0 + panel_w - 78, y0 + panel_h - 34, 62, 24, true, "secondary")
	end

	return {
		open = _open,
		page = page,
		active = active == true,
		state = session and session.get_state() or "IDLE",
		room_name = room_state and room_state.room_name or (room_state and room_state.config and f.room_name) or f.room_name,
		fields = {
			nickname = f.nickname,
			room_name = f.room_name,
			hero = current_hero(),
			hero_index = f.hero_index,
			host_port = tostring(f.host_port),
			discovery_port = tostring(f.discovery_port),
			host_ip = tostring(f.host_ip),
			join_port = tostring(f.join_port),
			level_idx = tonumber(f.level_idx) or 7,
			difficulty = tonumber(f.difficulty) or 2,
			count_mult = tonumber(f.count_mult) or 1,
			health_mult = tonumber(f.health_mult) or 1,
			damage_mult = tonumber(f.damage_mult) or 1,
			speed_mult = tonumber(f.speed_mult) or 1
		},
		hero_names = names,
		rooms = rooms,
		room = room_state,
		button_list = buttons,
		field_rects = field_rects,
		focus = _focus,
		error = _error,
		status = _status,
		window = { w = win_w, h = win_h, panel_w = panel_w, panel_h = panel_h, x0 = x0, y0 = y0 },
		--- 兼容测试：buttons 暴露给测试命令的简化副本
		buttons = buttons
	}
end

function lobby_ui.get_buttons()
	local view = lobby_ui.get_view_model()

	return view.buttons, view.field_rects
end

function lobby_ui.click_at(x, y, button)
	local view = lobby_ui.get_view_model()

	for i = 1, #view.field_rects do
		local fr = view.field_rects[i]

		if x >= fr.x and x <= fr.x + fr.w and y >= fr.y and y <= fr.y + fr.h then
			_focus = fr.name

			return true, "focus:" .. fr.name
		end
	end

	for i = 1, #view.buttons do
		local b = view.buttons[i]

		if x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then
			local res = lobby_ui.click_button(b.name)

			return true, res
		end
	end

	_focus = nil

	return false
end

function lobby_ui.mousepressed(x, y, button)
	if not _open or (button ~= nil and button ~= 1) then
		return false
	end

	lobby_ui.click_at(x, y, button)

	return true
end

function lobby_ui.mousereleased(x, y, button)
	return _open
end

function lobby_ui.wheelmoved(dx, dy)
	return _open
end

function lobby_ui.keypressed(key, isrepeat)
	if not _open then
		return false
	end

	if key == "escape" then
		local session = get_session()

		if session and session.is_active() then
			lobby_ui.leave_room()
		else
			lobby_ui.close_lobby()
		end

		return true
	elseif key == "backspace" then
		if _focus then
			local f = ensure_fields()
			local v = tostring(f[_focus] or "")
			f[_focus] = v:sub(1, math.max(0, #v - 1))
		end

		return true
	elseif key == "return" or key == "kpenter" then
		local view = lobby_ui.get_view_model()

		if view.page == "room" and get_session() and get_session().is_host() then
			lobby_ui.click_button("start_match")
		elseif view.page == "main" then
			lobby_ui.click_button("host_create")
		end

		return true
	end

	return true
end

function lobby_ui.textinput(t)
	if not _open or not _focus then
		return
	end

	local f = ensure_fields()
	local v = tostring(f[_focus] or "")

	if #v < 120 then
		f[_focus] = v .. tostring(t or "")
	end
end

function lobby_ui.update(dt)
	if not _open then
		return
	end

	local session = get_session()
	local state = session and session.get_state() or "IDLE"

	if session and session.is_active() and (state == "IN_GAME" or state == "LOADING") then
		_open = false
		_focus = nil

		if love and love.keyboard and love.keyboard.setTextInput then
			pcall(love.keyboard.setTextInput, false)
		end

		return
	end

	local now = now_ts()

	if (not session or not session.is_active()) and now - _last_refresh > 0.35 then
		_last_refresh = now
		refresh_rooms()
	end
end

function lobby_ui.get_map_entry_rect()
	local w, h = 1024, 768

	if love and love.graphics and love.graphics.getDimensions then
		local ok, ww, hh = pcall(love.graphics.getDimensions)

		if ok and ww and hh and ww > 0 and hh > 0 then
			w, h = ww, hh
		end
	end

	return {
		x = math.max(8, w - 208),
		y = 14,
		w = 194,
		h = 38
	}
end

function lobby_ui.draw_map_entry(screen_map)
	if _open or not love or not love.graphics then
		return
	end

	local r = lobby_ui.get_map_entry_rect()
	local G = love.graphics

	pcall(function()
		G.push()
		G.origin()
		G.setColor(0.10, 0.30, 0.20, 0.90)
		G.rectangle("fill", r.x, r.y, r.w, r.h)
		G.setColor(1, 1, 1, 0.92)
		G.rectangle("line", r.x, r.y, r.w, r.h)
		G.setColor(1, 1, 1, 0.96)
		G.print("3P Co-op Lobby", r.x + 20, r.y + 11)
		G.pop()
	end)
end

function lobby_ui.click_map_entry(x, y, button)
	if _open or (button ~= nil and button ~= 1) then
		return false
	end

	local r = lobby_ui.get_map_entry_rect()

	if x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h then
		lobby_ui.open()

		return true
	end

	return false
end

function lobby_ui.draw()
	if not _open or not love or not love.graphics then
		return
	end

	local G = love.graphics
	local session = get_session()
	local view = lobby_ui.get_view_model()
	local f = view.fields
	local win = view.window

	pcall(function()
		local font = G.getFont and G.getFont()

		if not font then
			return
		end

		G.push()
		G.origin()
		G.setColor(0.04, 0.06, 0.08, 0.84)
		G.rectangle("fill", 0, 0, win.w, win.h)
		G.setColor(0.12, 0.32, 0.24, 0.94)
		G.rectangle("fill", win.x0, win.y0, win.panel_w, win.panel_h)
		G.setColor(0.85, 0.95, 0.88, 0.95)
		G.rectangle("line", win.x0, win.y0, win.panel_w, win.panel_h)
		G.setColor(1, 1, 1, 0.96)
		G.print("Kingdom Rush 3P Co-op Lobby", win.x0 + 18, win.y0 + 16)

		if view.error and view.error ~= "" then
			G.setColor(1, 0.45, 0.4, 0.95)
			G.print("Error: " .. view.error, win.x0 + 18, win.y0 + 36)
		elseif view.status and view.status ~= "" then
			G.setColor(0.75, 0.95, 0.8, 0.95)
			G.print(view.status, win.x0 + 18, win.y0 + 36)
		end

		local pad = 18
		local col_w = math.floor((win.panel_w - pad * 3) * 0.5)
		local left_x = win.x0 + pad
		local right_x = win.x0 + pad * 2 + col_w

		if view.page == "main" then
			-- 左列文字
			local y = win.y0 + 72
			G.setColor(1, 1, 1, 0.92)
			G.print("CREATE ROOM (P1 Host)", left_x, win.y0 + 54)
			G.print("Room:", left_x, y + 3)
			y = y + 28
			G.print("Name:", left_x, y + 3)
			y = y + 28
			G.print(string.format("Hero: %s", tostring(f.hero)), left_x, y + 3)
			y = y + 28
			G.print("Port:", left_x, y + 3)
			y = y + 28
			G.print(string.format("Level: %d  Diff: %d", f.level_idx, f.difficulty), left_x, y + 3)
			y = y + 26
			G.print(string.format("Count: x%.2f", f.count_mult), left_x, y)
			y = y + 24
			G.print(string.format("HP: x%.2f", f.health_mult), left_x, y)
			y = y + 24
			G.print(string.format("DMG: x%.2f", f.damage_mult), left_x, y)
			y = y + 24
			G.print(string.format("SPD: x%.2f", f.speed_mult), left_x, y)

			-- 右列文字
			local ry = win.y0 + 72
			G.print("JOIN ROOM (P2 / P3)", right_x, win.y0 + 54)
			G.print("Host IP:", right_x, ry + 3)
			ry = ry + 28
			G.print("Port:", right_x, ry + 3)
			ry = ry + 56
			G.print(string.format("LAN Rooms (%d):", #view.rooms), right_x, ry)
		else
			local room = view.room
			G.print(string.format("Room: %s  (%s)", tostring(view.fields.room_name), tostring(view.state)), win.x0 + 18, win.y0 + 54)

			if room then
				for i = 1, 3 do
					local s = room.seats[i]

					if s then
						G.setColor(1, 1, 1, 0.94)
						G.print(string.format("P%d  %s  [%s]  %s  %s", i, tostring(s.nickname), tostring(s.hero), s.connected and "ONLINE" or "OFFLINE", s.ready and "READY" or "not-ready"), left_x, win.y0 + 70 + (i - 1) * 26)
					end
				end
			end

			G.setColor(1, 1, 1, 0.92)
			local ry = win.y0 + 70 + 3 * 34 + 14

			if session and session.is_host() then
				ry = ry + 12
				G.print(string.format("Config: Level %d  Diff %d  Count x%.2f  HP x%.2f  DMG x%.2f  SPD x%.2f", view.fields.level_idx, view.fields.difficulty, view.fields.count_mult, view.fields.health_mult, view.fields.damage_mult, view.fields.speed_mult), left_x, ry - 14)
				ry = ry + 24
				ry = ry + 4 * 23
			else
				G.print("Config (locked by host): " .. string.format("L%d D%d C%.2f H%.2f DMG%.2f SPD%.2f", view.fields.level_idx, view.fields.difficulty, view.fields.count_mult, view.fields.health_mult, view.fields.damage_mult, view.fields.speed_mult), left_x, ry)
				ry = ry + 6
			end

			G.print("Local Hero: " .. tostring(f.hero), left_x, ry + 8)
		end

		-- 输入框
		for i = 1, #view.field_rects do
			local fr = view.field_rects[i]
			G.setColor(0.05, 0.08, 0.08, 0.9)
			G.rectangle("fill", fr.x, fr.y, fr.w, fr.h)

			if fr.focus then
				G.setColor(0.95, 0.8, 0.25, 0.95)
			else
				G.setColor(0.65, 0.78, 0.7, 0.85)
			end

			G.rectangle("line", fr.x, fr.y, fr.w, fr.h)
			G.setColor(1, 1, 1, 0.95)
			G.print(fr.value, fr.x + 4, fr.y + 3)
		end

		-- 按钮
		for i = 1, #view.buttons do
			local b = view.buttons[i]

			if b.enabled then
				if b.kind == "primary" then
					G.setColor(0.16, 0.48, 0.26, 0.95)
				elseif b.kind == "room" then
					G.setColor(0.16, 0.30, 0.40, 0.92)
				elseif b.kind == "secondary" then
					G.setColor(0.30, 0.30, 0.32, 0.90)
				else
					G.setColor(0.20, 0.32, 0.28, 0.92)
				end
			else
				G.setColor(0.22, 0.22, 0.22, 0.65)
			end

			G.rectangle("fill", b.x, b.y, b.w, b.h)
			G.setColor(0.85, 0.92, 0.86, 0.85)
			G.rectangle("line", b.x, b.y, b.w, b.h)

			if b.enabled then
				G.setColor(1, 1, 1, 0.96)
			else
				G.setColor(0.62, 0.62, 0.62, 0.85)
			end

			G.print(b.label, b.x + 4, b.y + 3)
		end

		G.setColor(0.9, 0.95, 0.9, 0.85)
		G.print("TIP: click fields and type; UDP discovery refreshes automatically; Esc leaves/closes", win.x0 + 18, win.y0 + win.panel_h - 26)
		G.pop()
	end)
end

return lobby_ui
