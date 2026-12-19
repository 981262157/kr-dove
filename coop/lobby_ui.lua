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
local _scroll_y = 0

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
	_scroll_y = 0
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
	_scroll_y = 0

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
	_scroll_y = 0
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
	_scroll_y = 0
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
	_scroll_y = 0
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
	_scroll_y = 0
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

-- ============================================================
-- 动态排版引擎：所有行高/控件高度以所选字体 font:getHeight() 为基准
-- 布局计算与绘制/点击共用同一份几何数据，便于单元测试做几何断言
-- ============================================================
local _utf8_ok, utf8_lib = pcall(require, "utf8")

local function utf8_len(s)
	if _utf8_ok and utf8_lib and utf8_lib.len then
		return utf8_lib.len(s) or #s
	end

	return #s
end

local function utf8_prefix(s, n)
	if n <= 0 then
		return ""
	end

	if _utf8_ok and utf8_lib and utf8_lib.offset then
		local ofs = utf8_lib.offset(s, n + 1)

		if ofs then
			return s:sub(1, ofs - 1)
		end

		return s
	end

	return s:sub(1, n)
end

--- 按像素宽度裁剪显示文本（保留完整值用于输入/点击，仅控件绘制文本可截断）
local function fit_text(measure, text, max_w)
	text = tostring(text or "")
	max_w = math.floor(tonumber(max_w) or 0)

	if max_w <= 0 then
		return ""
	end

	if measure(text) <= max_w then
		return text
	end

	local ell = "..."

	if measure(ell) > max_w then
		return ""
	end

	local total = utf8_len(text)
	local lo, hi = 0, total

	while lo < hi do
		local mid = math.ceil((lo + hi) / 2)
		local cand = utf8_prefix(text, mid) .. ell

		if measure(cand) <= max_w then
			lo = mid
		else
			hi = mid - 1
		end
	end

	return utf8_prefix(text, lo) .. ell
end

local _font_cache = {}

local function ui_font_size_for_window(win_w, win_h)
	return clamp(math.floor(math.min(win_w / 72, win_h / 40)), 12, 30)
end

local function get_ui_font(size)
	local cached = _font_cache[size]

	if cached ~= nil then
		if cached then
			return cached.font, cached.height, cached.measure
		end
	elseif love and love.graphics and love.graphics.newFont then
		local font = nil

		for _, path in ipairs({ "_assets/all-desktop/fonts/msyh.ttc", "all-desktop/fonts/msyh.ttc" }) do
			local ok, f = pcall(love.graphics.newFont, path, size)

			if ok and f then
				font = f

				break
			end
		end

		if not font then
			local ok, f = pcall(love.graphics.newFont, size)

			if ok and f then
				font = f
			end
		end

		if font then
			cached = {
				font = font,
				height = font:getHeight(),
				measure = function(s)
					return font:getWidth(tostring(s or ""))
				end
			}
			_font_cache[size] = cached
		else
			_font_cache[size] = false
		end

		if cached then
			return cached.font, cached.height, cached.measure
		end
	end

	local fh = math.ceil(size * 1.34)

	return nil, fh, function(s)
		return math.ceil(utf8_len(tostring(s or "")) * size * 0.56)
	end
end

local function get_window_dims()
	local win_w, win_h = 1024, 768

	if love and love.graphics and love.graphics.getDimensions then
		local ok, w, h = pcall(love.graphics.getDimensions)

		if ok and w and h and w > 0 and h > 0 then
			win_w, win_h = w, h
		end
	end

	return win_w, win_h
end

local function rects_overlap(a, b)
	local ix = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)

	if ix <= 0.01 then
		return false
	end

	local iy = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)

	return iy > 0.01
end

local function rect_inside(inner, outer, tol)
	tol = tol or 1

	return inner.x >= outer.x - tol
		and inner.y >= outer.y - tol
		and inner.x + inner.w <= outer.x + outer.w + tol
		and inner.y + inner.h <= outer.y + outer.h + tol
end

--- 纯布局构建：供 get_view_model / 几何单测共用
function lobby_ui.build_layout(input)
	input = input or {}

	local fh = math.max(8, tonumber(input.font_h) or 16)
	local measure = input.measure or function(s)
		return utf8_len(tostring(s or "")) * fh * 0.56
	end
	local win_w = math.max(320, tonumber(input.win_w) or 1024)
	local win_h = math.max(240, tonumber(input.win_h) or 768)
	local page = input.page == "room" and "room" or "main"
	local f = input.fields or {}
	local rooms = input.rooms or {}
	local room_state = input.room
	local is_host = input.is_host == true
	local error_text = tostring(input.error or "")
	local status_text = tostring(input.status or "")
	local scroll = math.max(0, tonumber(input.scroll_y) or 0)

	local line_h = math.ceil(fh * 1.6)
	local ctrl_h = math.ceil(fh * 1.88)
	local row_gap = math.max(2, math.ceil(fh * 0.45))
	local label_gap = math.max(3, math.ceil(fh * 0.3))
	local pad_x = math.max(4, math.ceil(fh * 0.45))
	local pad = math.max(8, math.ceil(fh * 0.55))
	local margin = math.max(8, math.ceil(math.min(win_w, win_h) * 0.015))
	local panel_w = math.min(1800, win_w - margin * 2)
	local panel_h = win_h - margin * 2
	local x0 = math.floor((win_w - panel_w) / 2)
	local y0 = math.floor((win_h - panel_h) / 2)

	local title_h = math.ceil(fh * 1.55)
	local gap_small = math.max(2, math.ceil(fh * 0.25))

	local texts = {}
	local buttons = {}
	local fields = {}
	local max_body_bottom = 0

	local function center_y(y, box_h)
		return math.floor(y + (box_h - fh) / 2)
	end

	local function add_text(kind, text, x, y, max_w, opts)
		opts = opts or {}
		local fit = fit_text(measure, text, max_w)
		local rec = {
			kind = kind,
			text = fit,
			raw = tostring(text or ""),
			x = math.floor(x),
			y = math.floor(y),
			w = math.ceil(measure(fit)),
			h = fh,
			max_w = math.floor(math.max(0, max_w)),
			area = opts.area or "body",
			scrollable = opts.scrollable ~= false,
			owner = opts.owner,
			owner_type = opts.owner_type,
			disabled = opts.disabled == true
		}
		texts[#texts + 1] = rec

		if rec.area == "body" then
			max_body_bottom = math.max(max_body_bottom, rec.y + rec.h)
		end

		return rec
	end

	local function add_btn(name, label, x, y, w, h, enabled, kind, area, scrollable)
		w = math.max(1, math.floor(w))
		h = math.max(1, math.floor(h))
		local btn = {
			name = name,
			label = tostring(label or ""),
			x = math.floor(x),
			y = math.floor(y),
			w = w,
			h = h,
			enabled = enabled == true,
			kind = kind or "button",
			area = area or "body",
			scrollable = scrollable ~= false
		}
		buttons[#buttons + 1] = btn
		add_text("button", btn.label, btn.x + pad_x, center_y(btn.y, btn.h), btn.w - pad_x * 2, {
			area = btn.area,
			scrollable = btn.scrollable,
			owner = name,
			owner_type = "button",
			disabled = not btn.enabled
		})

		if btn.area == "body" then
			max_body_bottom = math.max(max_body_bottom, btn.y + btn.h)
		end

		return btn
	end

	local function add_field(name, value, x, y, w, h, area, scrollable)
		local fr = {
			name = name,
			label = tostring(name),
			value = tostring(value or ""),
			x = math.floor(x),
			y = math.floor(y),
			w = math.max(1, math.floor(w)),
			h = math.max(1, math.floor(h)),
			focus = input.focus == name,
			area = area or "body",
			scrollable = scrollable ~= false
		}
		fields[#fields + 1] = fr
		add_text("field", fr.value, fr.x + pad_x, center_y(fr.y, fr.h), fr.w - pad_x * 2, {
			area = fr.area,
			scrollable = fr.scrollable,
			owner = name,
			owner_type = "field"
		})

		if fr.area == "body" then
			max_body_bottom = math.max(max_body_bottom, fr.y + fr.h)
		end

		return fr
	end

	local header_text
	local status_text_draw
	local title_y = y0 + pad
	local status_y = title_y + title_h
	local body_top = status_y + fh + math.ceil(fh * 0.55)
	local footer_y = y0 + panel_h - pad - ctrl_h
	local body_bottom = footer_y - row_gap
	local body_h = math.max(1, body_bottom - body_top)

	if page == "main" then
		header_text = "Kingdom Rush 3P Co-op Lobby"
	else
		local rn = room_state and room_state.room_name or f.room_name or ""
		local st = input.state or (room_state and "LOBBY") or "IDLE"
		header_text = string.format("3P Co-op Room: %s [%s]", tostring(rn), tostring(st))
	end

	add_text("title", header_text, x0 + pad, title_y, panel_w - pad * 2, {
		area = "header",
		scrollable = false
	})

	if error_text ~= "" then
		status_text_draw = "Error: " .. error_text
		add_text("error", status_text_draw, x0 + pad, status_y, panel_w - pad * 2, {
			area = "header",
			scrollable = false
		})
	elseif status_text ~= "" then
		status_text_draw = status_text
		add_text("status", status_text_draw, x0 + pad, status_y, panel_w - pad * 2, {
			area = "header",
			scrollable = false
		})
	end

	local col_gap = math.max(8, math.ceil(fh * 1.2))
	local col_w = math.floor((panel_w - pad * 2 - col_gap) / 2)
	local left_x = x0 + pad
	local right_x = left_x + col_w + col_gap

	-- 标签列宽（以实际字体测量）
	local function max_label_width(labels, col_width)
		local max_w = 0
		for _, l in ipairs(labels) do
			max_w = math.max(max_w, math.ceil(measure(l)))
		end
		local limited = math.min(max_w + label_gap, math.floor(col_width * 0.38))
		return math.max(math.ceil(fh * 1.8), limited)
	end

	local function add_label(text, x, y, box_h, label_w, area)
		add_text("label", text, x, center_y(y, box_h), math.max(0, label_w - label_gap), {
			area = area or "body",
			scrollable=(area or "body") == "body"
		})
	end

	local function section_row(title, btn_name, btn_label, x, col_width, y, area)
		local btn_label_w = math.ceil(measure(btn_label))
		local btn_w = math.max(ctrl_h, btn_label_w + pad_x * 2)
		btn_w = math.min(btn_w, math.max(ctrl_h, math.floor(col_width * 0.55)))
		local title_max = col_width - btn_w - label_gap
		add_text("section", title, x, center_y(y, ctrl_h), math.max(0, title_max), {
			area = area or "body",
			scrollable=(area or "body") == "body"
		})
		add_btn(btn_name, btn_label, x + col_width - btn_w, y, btn_w, ctrl_h, true, "secondary", area, (area or "body") == "body")
		return y + ctrl_h + row_gap
	end

	local function stat_rows(stats, x, col_width, y, label_w, area, prefix, get_value, get_label, btn_names)
		local labels = {}

		for i = 1, #stats do
			labels[i] = stats[i].label
		end

		if not label_w then
			label_w = max_label_width(labels, col_width)
		end

		local content_x = x + label_w
		local content_w = x + col_width - content_x

		for i = 1, #stats do
			local st = stats[i]
			local label = st.label
			add_label(label, x, y, ctrl_h, label_w, area)
			local minus_label, plus_label = st.minus, st.plus
			local minus_w = math.min(math.floor(content_w * 0.32), math.max(ctrl_h, math.ceil(measure(minus_label)) + pad_x * 2))
			local plus_w = math.min(math.floor(content_w * 0.32), math.max(ctrl_h, math.ceil(measure(plus_label)) + pad_x * 2))
			local bnames = btn_names or {}
			local mn = bnames.minus or (prefix and (prefix .. st.key .. "_minus")) or (st.key .. "_minus")
			local pn = bnames.plus or (prefix and (prefix .. st.key .. "_plus")) or (st.key .. "_plus")
			local scrollable = (area or "body") == "body"
			add_btn(mn, minus_label, content_x, y, minus_w, ctrl_h, true, "button", area, scrollable)
			local px = content_x + minus_w + label_gap
			add_btn(pn, plus_label, px, y, plus_w, ctrl_h, true, "button", area, scrollable)
			local vx = px + plus_w + label_gap
			local vw = content_x + content_w - vx
			add_text("value", get_value(st, i), vx, center_y(y, ctrl_h), math.max(0, vw), {
				area = area or "body",
				scrollable = scrollable
			})
			y = y + ctrl_h + row_gap
		end

		return y, label_w
	end

	if page == "main" then
		-- 左列：建房配置
		local labels_left = { "Room", "Name", "Hero", "Port", "UDP", "Level/Diff", "Count", "HP", "DMG", "SPD" }
		local label_w_left = max_label_width(labels_left, col_w)
		local content_x_left = left_x + label_w_left
		local content_w_left = left_x + col_w - content_x_left
		local y_left = section_row("CREATE ROOM (P1 Host)", "host_create", "Create Room", left_x, col_w, body_top, "body")

		local function left_row(label, y)
			add_label(label, left_x, y, ctrl_h, label_w_left, "body")
			return y
		end

		left_row("Room", y_left)
		add_field("room_name", f.room_name, content_x_left, y_left, content_w_left, ctrl_h, "body")
		y_left = y_left + ctrl_h + row_gap

		left_row("Name", y_left)
		add_field("nickname", f.nickname, content_x_left, y_left, content_w_left, ctrl_h, "body")
		y_left = y_left + ctrl_h + row_gap

		left_row("Hero", y_left)

		local icon_w_left = math.max(math.ceil(fh * 1.9), math.ceil(measure("<")) + pad_x * 2)
		icon_w_left = math.min(icon_w_left, math.floor(content_w_left * 0.22))
		add_btn("hero_prev", "<", content_x_left, y_left, icon_w_left, ctrl_h, true, "button", "body", true)
		local hero_next_x = content_x_left + icon_w_left + label_gap
		add_btn("hero_next", ">", hero_next_x, y_left, icon_w_left, ctrl_h, true, "button", "body", true)
		local hero_val_x = hero_next_x + icon_w_left + label_gap
		add_text("value", input.hero or current_hero(), hero_val_x, center_y(y_left, ctrl_h), math.max(0, content_x_left + content_w_left - hero_val_x), {
			area = "body",
			scrollable = true
		})
		y_left = y_left + ctrl_h + row_gap

		left_row("Port", y_left)
		local p1w = math.min(math.floor(content_w_left * 0.34), math.max(math.ceil(fh * 3.2), math.ceil(measure(tostring(f.host_port or ""))) + pad_x * 2))
		add_field("host_port", f.host_port, content_x_left, y_left, p1w, ctrl_h, "body")
		local udp_label_x = content_x_left + p1w + label_gap
		local udp_label_w = math.ceil(measure("UDP")) + label_gap
		add_text("label", "UDP", udp_label_x, center_y(y_left, ctrl_h), math.max(0, udp_label_w - label_gap), {
			area = "body",
			scrollable = true
		})
		local p2x = udp_label_x + udp_label_w
		local p2w = math.max(math.ceil(fh * 2.2), content_x_left + content_w_left - p2x)
		add_field("discovery_port", f.discovery_port, p2x, y_left, p2w, ctrl_h, "body")
		y_left = y_left + ctrl_h + row_gap

		local stats_left = {
			{ key = "count", label = "Count", minus = "-", plus = "+", value = string.format("x%.2f", tonumber(f.count_mult) or 1) },
			{ key = "health", label = "HP", minus = "-", plus = "+", value = string.format("x%.2f", tonumber(f.health_mult) or 1) },
			{ key = "damage", label = "DMG", minus = "-", plus = "+", value = string.format("x%.2f", tonumber(f.damage_mult) or 1) },
			{ key = "speed", label = "SPD", minus = "-", plus = "+", value = string.format("x%.2f", tonumber(f.speed_mult) or 1) }
		}

		-- Level / Difficulty 合并为同一行，减少纵向占用
		left_row("Level/Diff", y_left)
		local btn_min_w = math.max(ctrl_h, math.ceil(math.max(measure("L-"), measure("L+"), measure("D-"), measure("D+"))) + pad_x * 2)
		local small_btn_w = math.min(math.floor(content_w_left * 0.24), btn_min_w)
		add_btn("level_prev", "L-", content_x_left, y_left, small_btn_w, ctrl_h, true, "button", "body", true)
		local lx2 = content_x_left + small_btn_w + label_gap
		add_btn("level_next", "L+", lx2, y_left, small_btn_w, ctrl_h, true, "button", "body", true)
		local lvl_vx = lx2 + small_btn_w + label_gap
		local val_w = math.max(math.ceil(fh * 1.4), math.ceil(measure("12")) + label_gap)
		add_text("value", tostring(math.floor(tonumber(f.level_idx) or 7)), lvl_vx, center_y(y_left, ctrl_h), val_w, {
			area = "body",
			scrollable = true
		})
		local dx1 = lvl_vx + val_w + label_gap
		add_btn("diff_prev", "D-", dx1, y_left, small_btn_w, ctrl_h, true, "button", "body", true)
		local dx2 = dx1 + small_btn_w + label_gap
		add_btn("diff_next", "D+", dx2, y_left, small_btn_w, ctrl_h, true, "button", "body", true)
		local dif_vx = dx2 + small_btn_w + label_gap
		add_text("value", tostring(math.floor(tonumber(f.difficulty) or 2)), dif_vx, center_y(y_left, ctrl_h), math.max(0, content_x_left + content_w_left - dif_vx), {
			area = "body",
			scrollable = true
		})
		y_left = y_left + ctrl_h + row_gap

		y_left = stat_rows(stats_left, left_x, col_w, y_left, label_w_left, "body", nil, function(st)
			return st.value
		end, nil)

		-- 右列：IP 直连 + 局域网发现
		local labels_right = { "Host IP", "Port" }
		local label_w_right = max_label_width(labels_right, col_w)
		local content_x_right = right_x + label_w_right
		local content_w_right = right_x + col_w - content_x_right
		local y_right = section_row("JOIN ROOM (P2 / P3)", "refresh_rooms", "Refresh Rooms", right_x, col_w, body_top, "body")

		add_label("Host IP", right_x, y_right, ctrl_h, label_w_right, "body")
		add_field("host_ip", f.host_ip, content_x_right, y_right, content_w_right, ctrl_h, "body")
		y_right = y_right + ctrl_h + row_gap

		add_label("Port", right_x, y_right, ctrl_h, label_w_right, "body")
		local join_btn_label = "Join by IP"
		local join_btn_w = math.min(math.floor(content_w_right * 0.6), math.max(ctrl_h, math.ceil(measure(join_btn_label)) + pad_x * 2))
		local port_field_w = math.min(content_w_right - join_btn_w - label_gap, math.max(math.ceil(fh * 4.2), math.ceil(measure("22122")) + pad_x * 2))
		port_field_w = math.max(math.ceil(fh * 2.2), port_field_w)
		add_field("join_port", f.join_port, content_x_right, y_right, port_field_w, ctrl_h, "body")
		add_btn("join_ip", join_btn_label, content_x_right + port_field_w + label_gap, y_right, join_btn_w, ctrl_h, true, "primary", "body", true)
		y_right = y_right + ctrl_h + row_gap

		-- LAN 房间列表：按剩余高度决定最多显示数量，超出由自动缩放/滚动兜底
		local room_pitch = ctrl_h + row_gap
		local max_rooms = math.max(0, math.floor((body_bottom - (y_right + line_h) + row_gap) / room_pitch))
		max_rooms = math.min(max_rooms, 8)
		local show_n = math.min(#rooms, max_rooms)
		local caption = string.format("LAN ROOMS (%d)", #rooms)

		if #rooms > show_n then
			caption = caption .. string.format(" showing %d", show_n)
		end

		add_text("section", caption, right_x, center_y(y_right, line_h), col_w, {
			area = "body",
			scrollable = true
		})
		y_right = y_right + line_h

		if #rooms == 0 then
			add_text("hint", "Searching LAN rooms via UDP ...", right_x, center_y(y_right, ctrl_h), col_w, {
				area = "body",
				scrollable = true
			})
			y_right = y_right + ctrl_h + row_gap
		else
			for i = 1, show_n do
				local room = rooms[i]
				local enabled = room and room.ip and room.port
				local label = string.format("%s  (%s:%d)", tostring(room and room.name or "?"), tostring(room and room.ip or "?"), tonumber(room and room.port or 0))
				add_btn("join_room_" .. i, label, right_x, y_right, col_w, ctrl_h, enabled ~= nil and enabled ~= false, "room", "body", true)
				y_right = y_right + ctrl_h + row_gap
			end
		end

		local content_bottom = math.max(y_left - row_gap, y_right - row_gap, max_body_bottom)
		max_body_bottom = math.max(max_body_bottom, content_bottom)
	else
		-- 房间页：席位/英雄/准备 + 配置
		local busy = tostring(input.state or "LOBBY")
		local y_left = body_top
		add_text("section", "SEATS", left_x, center_y(y_left, line_h), col_w, {
			area = "body",
			scrollable = true
		})
		y_left = y_left + line_h

		for i = 1, 3 do
			local s = (room_state and room_state.seats and room_state.seats[i]) or {
				nickname = "",
				hero = "",
				connected = false,
				ready = false
			}
			local nick = tostring(s.nickname or "")
			local hero = tostring(s.hero or "")

			if nick == "" then
				nick = "--"
			end

			if hero == "" then
				hero = "--"
			end

			local line = string.format("P%d  %s  Hero: %s  [%s]  %s", i, nick, hero, s.connected and "ONLINE" or "OFFLINE", s.ready and "READY" or "not-ready")
			add_text("value", line, left_x, center_y(y_left, line_h), col_w, {
				area = "body",
				scrollable = true
			})
			y_left = y_left + line_h
		end

		y_left = y_left + math.ceil(fh * 0.3)
		local labels_room_left = { "Hero" }
		local label_w_room_left = max_label_width(labels_room_left, col_w)
		local content_x_left = left_x + label_w_room_left
		local content_w_left = left_x + col_w - content_x_left
		add_label("Hero", left_x, y_left, ctrl_h, label_w_room_left, "body")
		local icon_w = math.max(math.ceil(fh * 1.9), math.ceil(measure("<")) + pad_x * 2)
		icon_w = math.min(icon_w, math.floor(content_w_left * 0.22))
		add_btn("hero_prev", "<", content_x_left, y_left, icon_w, ctrl_h, true, "button", "body", true)
		local hero_next_x = content_x_left + icon_w + label_gap
		add_btn("hero_next", ">", hero_next_x, y_left, icon_w, ctrl_h, true, "button", "body", true)
		local hero_val_x = hero_next_x + icon_w + label_gap
		add_text("value", input.hero or current_hero(), hero_val_x, center_y(y_left, ctrl_h), math.max(0, content_x_left + content_w_left - hero_val_x), {
			area = "body",
			scrollable = true
		})
		y_left = y_left + ctrl_h + row_gap

		local ready_label = "Ready / Unready"
		local ready_w = math.min(col_w, math.max(ctrl_h, math.ceil(measure(ready_label)) + pad_x * 2))
		add_btn("toggle_ready", ready_label, left_x, y_left, ready_w, ctrl_h, true, "primary", "body", true)
		local ready_note_x = left_x + ready_w + label_gap
		local ready_note_w = left_x + col_w - ready_note_x
		if ready_note_w > fh * 2 then
			local mySeat = 1

			if input.seat_id then
				mySeat = tonumber(input.seat_id) or 1
			elseif room_state and room_state.local_seat then
				mySeat = tonumber(room_state.local_seat) or 1
			end

			local s = room_state and room_state.seats and room_state.seats[mySeat]
			local note = (s and s.ready) and "You are READY" or "You are not ready"
			add_text("hint", note, ready_note_x, center_y(y_left, ctrl_h), ready_note_w, {
				area = "body",
				scrollable = true
			})
		end
		y_left = y_left + ctrl_h + row_gap

		local y_right = body_top
		local cfg_host = is_host

		if cfg_host then
			add_text("section", "ROOM CONFIG (HOST)", right_x, center_y(y_right, line_h), col_w, {
				area = "body",
				scrollable = true
			})
			y_right = y_right + line_h

			local labels_cfg = { "Level", "Difficulty", "Count", "HP", "DMG", "SPD" }
			local label_w_cfg = max_label_width(labels_cfg, col_w)
			local content_x_cfg = right_x + label_w_cfg
			local content_w_cfg = right_x + col_w - content_x_cfg

			local function cfg_row(label, y, minus_name, minus_label, plus_name, plus_label, value_text)
				add_label(label, right_x, y, ctrl_h, label_w_cfg, "body")
				local bw = math.min(math.floor(content_w_cfg * 0.32), math.max(ctrl_h, math.ceil(measure(minus_label)) + pad_x * 2))
				local bw2 = math.min(math.floor(content_w_cfg * 0.32), math.max(ctrl_h, math.ceil(measure(plus_label)) + pad_x * 2))
				add_btn(minus_name, minus_label, content_x_cfg, y, bw, ctrl_h, true, "button", "body", true)
				local px = content_x_cfg + bw + label_gap
				add_btn(plus_name, plus_label, px, y, bw2, ctrl_h, true, "button", "body", true)
				local vx = px + bw2 + label_gap
				add_text("value", value_text, vx, center_y(y, ctrl_h), math.max(0, content_x_cfg + content_w_cfg - vx), {
					area = "body",
					scrollable = true
				})

				return y + ctrl_h + row_gap
			end

			y_right = cfg_row("Level", y_right, "cfg_level_prev", "L-", "cfg_level_next", "L+", tostring(math.floor(tonumber(f.level_idx) or 7)))
			y_right = cfg_row("Difficulty", y_right, "cfg_diff_prev", "D-", "cfg_diff_next", "D+", tostring(math.floor(tonumber(f.difficulty) or 2)))

			local stats_cfg = {
				{ key = "count", label = "Count", value = string.format("x%.2f", tonumber(f.count_mult) or 1) },
				{ key = "health", label = "HP", value = string.format("x%.2f", tonumber(f.health_mult) or 1) },
				{ key = "damage", label = "DMG", value = string.format("x%.2f", tonumber(f.damage_mult) or 1) },
				{ key = "speed", label = "SPD", value = string.format("x%.2f", tonumber(f.speed_mult) or 1) }
			}

			for i = 1, #stats_cfg do
				local st = stats_cfg[i]
				y_right = cfg_row(st.label, y_right, "cfg_" .. st.key .. "_minus", "-", "cfg_" .. st.key .. "_plus", "+", st.value)
			end
		else
			add_text("section", "ROOM CONFIG (LOCKED BY HOST)", right_x, center_y(y_right, line_h), col_w, {
				area = "body",
				scrollable = true
			})
			y_right = y_right + line_h

			local locked_lines = {
				string.format("Level %d    Difficulty %d", math.floor(tonumber(f.level_idx) or 7), math.floor(tonumber(f.difficulty) or 2)),
				string.format("Count x%.2f    HP x%.2f", tonumber(f.count_mult) or 1, tonumber(f.health_mult) or 1),
				string.format("DMG x%.2f    SPD x%.2f", tonumber(f.damage_mult) or 1, tonumber(f.speed_mult) or 1)
			}

			for i = 1, #locked_lines do
				add_text("value", locked_lines[i], right_x, center_y(y_right, line_h), col_w, {
					area = "body",
					scrollable = true
				})
				y_right = y_right + line_h
			end

			y_right = y_right + math.ceil(fh * 0.2)
			add_text("hint", "Only the host can change match config.", right_x, center_y(y_right, line_h), col_w, {
				area = "body",
				scrollable = true
			})
			y_right = y_right + line_h
		end

		local content_bottom = math.max(y_left - row_gap, y_right - row_gap, max_body_bottom)
		max_body_bottom = math.max(max_body_bottom, content_bottom)
	end

	-- 页脚：提示 + 右侧按钮组（从右向左排列，保证互不重叠）
	local footer_specs = {}

	if page == "main" then
		footer_specs = {
			{ name = "close_lobby", label = "Close", enabled = true, kind = "secondary" }
		}
	else
		if is_host then
			footer_specs[#footer_specs + 1] = { name = "start_match", label = "Start Match", enabled = input.start_enabled == true, kind = "primary" }
		end
		footer_specs[#footer_specs + 1] = { name = "leave_room", label = "Leave Room", enabled = true, kind = "secondary" }
		footer_specs[#footer_specs + 1] = { name = "close_lobby", label = "Close", enabled = true, kind = "secondary" }
	end

	local btn_gap = math.max(3, math.ceil(fh * 0.4))
	local cursor_x = x0 + panel_w - pad

	for i = #footer_specs, 1, -1 do
		local spec = footer_specs[i]
		local bw = math.min(math.floor(panel_w * 0.42), math.max(ctrl_h, math.ceil(measure(spec.label)) + pad_x * 2))
		local bx = math.max(x0 + pad, cursor_x - bw)
		add_btn(spec.name, spec.label, bx, footer_y, bw, ctrl_h, spec.enabled, spec.kind, "footer", false)
		cursor_x = bx - btn_gap
	end

	local tip = page == "main" and "Click fields to edit. Enter=Create Room, Esc=Close" or "Esc=Leave room"
	local tip_x = x0 + pad
	local tip_max = cursor_x - tip_x - label_gap

	if tip_max > fh * 3 then
		add_text("hint", tip, tip_x, center_y(footer_y, ctrl_h), tip_max, {
			area = "footer",
			scrollable = false
		})
	end

	local content_bottom = math.max(max_body_bottom, body_top)
	local content_height = math.max(0, content_bottom - body_top)
	local max_scroll = math.max(0, content_height - body_h)
	scroll = clamp(scroll, 0, max_scroll)

	if scroll > 0 then
		for _, rec in ipairs(texts) do
			if rec.scrollable then
				rec.y = rec.y - scroll
			end
		end

		for _, rec in ipairs(buttons) do
			if rec.scrollable then
				rec.y = rec.y - scroll
			end
		end

		for _, rec in ipairs(fields) do
			if rec.scrollable then
				rec.y = rec.y - scroll
			end
		end
	end

	return {
		font_height = fh,
		line_height = line_h,
		row_gap = row_gap,
		control_height = ctrl_h,
		pad_x = pad_x,
		pad = pad,
		window = {
			w = win_w,
			h = win_h,
			panel_x = x0,
			panel_y = y0,
			panel_w = panel_w,
			panel_h = panel_h,
			x0 = x0,
			y0 = y0,
			body_top = body_top,
			body_bottom = body_bottom,
			body_height = body_h,
			footer_y = footer_y
		},
		buttons = buttons,
		field_rects = fields,
		texts = texts,
		content_height = content_height,
		max_scroll = max_scroll,
		scroll_y = scroll
	}
end

--- 几何校验：行距 > 字号、控件/文本无重叠且不越界（单元测试与排障共用）
function lobby_ui.validate_layout(layout, opts)
	opts = opts or {}
	local errors = {}
	local fh = tonumber(layout.font_height) or 0
	local win = layout.window
	local min_pitch = fh * 1.45

	local controls = {}

	for _, fr in ipairs(layout.field_rects or {}) do
		controls[#controls + 1] = { kind = "field", name = fr.name, rect = fr, area = fr.area }
	end

	for _, b in ipairs(layout.buttons or {}) do
		controls[#controls + 1] = { kind = "button", name = b.name, rect = b, area = b.area }
	end

	local control_by_key = {}

	for i = 1, #controls do
		local c = controls[i]
		local r = c.rect
		control_by_key[c.kind .. ":" .. tostring(c.name)] = c

		if r.h < fh * 1.5 - 0.01 then
			errors[#errors + 1] = string.format("control %s:%s height %.1f < 1.5*font_height %.1f", c.kind, tostring(c.name), r.h, fh * 1.5)
		end

		if not opts.allow_scroll_bounds then
			if r.x < win.panel_x - 0.5 or r.x + r.w > win.panel_x + win.panel_w + 0.5 or r.y < win.panel_y - 0.5 or r.y + r.h > win.panel_y + win.panel_h + 0.5 then
				errors[#errors + 1] = string.format("control %s:%s outside panel", c.kind, tostring(c.name))
			end

			if c.area == "body" and layout.scroll_y == 0 and (r.y < win.body_top - 0.5 or r.y + r.h > win.body_bottom + 0.5) then
				errors[#errors + 1] = string.format("body control %s:%s outside body bounds", c.kind, tostring(c.name))
			end
		end
	end

	for i = 1, #controls do
		for j = i + 1, #controls do
			if rects_overlap(controls[i].rect, controls[j].rect) then
				errors[#errors + 1] = string.format("control overlap %s:%s <-> %s:%s", controls[i].kind, tostring(controls[i].name), controls[j].kind, tostring(controls[j].name))
			end
		end
	end

	local texts = layout.texts or {}

	for i = 1, #texts do
		local t = texts[i]
		local r = { x = t.x, y = t.y, w = t.w, h = t.h }

		if t.w > t.max_w + 1 then
			errors[#errors + 1] = string.format("text '%s' width %d > max %d", tostring(t.raw or t.text), t.w, t.max_w)
		end

		if t.owner then
			local c = control_by_key[(t.owner_type or "button") .. ":" .. tostring(t.owner)]

			if not c then
				errors[#errors + 1] = string.format("text '%s' references missing owner %s", tostring(t.raw or t.text), tostring(t.owner))
			elseif not rect_inside(r, c.rect, 1) then
				errors[#errors + 1] = string.format("text '%s' outside owner %s:%s", tostring(t.raw or t.text), c.kind, tostring(c.name))
			end
		else
			if not opts.allow_scroll_bounds then
				if r.x < win.panel_x - 0.5 or r.x + r.w > win.panel_x + win.panel_w + 0.5 or r.y < win.panel_y - 0.5 or r.y + r.h > win.panel_y + win.panel_h + 0.5 then
					errors[#errors + 1] = string.format("text '%s' outside panel", tostring(t.raw or t.text))
				end

				if t.area == "body" and layout.scroll_y == 0 and (r.y < win.body_top - 0.5 or r.y + r.h > win.body_bottom + 0.5) then
					errors[#errors + 1] = string.format("body text '%s' outside body bounds", tostring(t.raw or t.text))
				end
			end

			for j = 1, #controls do
				if rects_overlap(r, controls[j].rect) then
					errors[#errors + 1] = string.format("text '%s' overlaps control %s:%s", tostring(t.raw or t.text), controls[j].kind, tostring(controls[j].name))
				end
			end
		end
	end

	for i = 1, #texts do
		local a = texts[i]
		local ra = { x = a.x, y = a.y, w = a.w, h = a.h }

		for j = i + 1, #texts do
			local b = texts[j]
			local rb = { x = b.x, y = b.y, w = b.w, h = b.h }

			if rects_overlap(ra, rb) then
				errors[#errors + 1] = string.format("text overlap '%s' <-> '%s'", tostring(a.raw or a.text), tostring(b.raw or b.text))
			else
				local x_overlap = a.x < b.x + b.w - 0.5 and b.x < a.x + a.w - 0.5

				if x_overlap then
					local dy = math.abs(a.y - b.y)

					if dy > 0.5 and dy < min_pitch - 0.5 then
						errors[#errors + 1] = string.format("row spacing %.1f < 1.45*font_height %.1f ('%s' vs '%s')", dy, min_pitch, tostring(a.raw or a.text), tostring(b.raw or b.text))
					end
				end
			end
		end
	end

	return #errors == 0, errors
end

--- 生成当前大厅视图（按钮/字段布局与状态，供绘制、点击与测试共用）
function lobby_ui.get_view_model()
	local session = get_session()
	local f = ensure_fields()
	local names = hero_names()
	local active = session and session.is_active() and session.get_state() ~= "IDLE" and session.get_state() ~= "CONNECTING"
	local connecting = session and session.get_state() == "CONNECTING"
	local page = (active or connecting) and "room" or "main"
	local room_state = (active or connecting) and session.get_room_state() or nil
	local rooms = {}

	if not active and not connecting then
		rooms = _rooms or {}
		sync_fields_from_session(session)
	else
		local cfg = room_state and room_state.config or {}

		if cfg then
			f.level_idx = tonumber(cfg.level_idx) or f.level_idx
			f.difficulty = tonumber(cfg.level_difficulty) or f.difficulty
			f.count_mult = tonumber(cfg.enemy_count_multiplier) or f.count_mult
			f.health_mult = tonumber(cfg.enemy_health_multiplier) or f.health_mult
			f.damage_mult = tonumber(cfg.enemy_damage_multiplier) or f.damage_mult
			f.speed_mult = tonumber(cfg.enemy_speed_multiplier) or f.speed_mult
		end
	end

	local win_w, win_h = get_window_dims()
	local base_size = ui_font_size_for_window(win_w, win_h)
	local is_host = session and session.is_host() or false
	local start_enabled = false

	if page == "room" and is_host and room_state and room_state.seats then
		local s2, s3 = room_state.seats[2], room_state.seats[3]
		start_enabled = s2 and s2.connected and s2.ready and s3 and s3.connected and s3.ready
	end

	local hero = current_hero()
	local size = base_size
	local layout = nil

	repeat
		local font, fh, measure = get_ui_font(size)
		layout = lobby_ui.build_layout({
			win_w = win_w,
			win_h = win_h,
			font_h = fh,
			measure = measure,
			page = page,
			fields = f,
			hero = hero,
			rooms = rooms,
			room = room_state,
			is_host = is_host,
			start_enabled = start_enabled,
			state = session and session.get_state() or "IDLE",
			seat_id = session and session.get_local_seat and session.get_local_seat() or nil,
			error = _error,
			status = _status,
			focus = _focus,
			scroll_y = 0
		})

		if layout.max_scroll <= 0 or size <= 10 then
			break
		end

		size = size - 1
	until false

	local font, fh, measure = get_ui_font(size)
	local scroll = 0

	if layout.max_scroll > 0 then
		scroll = clamp(_scroll_y or 0, 0, layout.max_scroll)
	end

	if scroll > 0 then
		layout = lobby_ui.build_layout({
			win_w = win_w,
			win_h = win_h,
			font_h = fh,
			measure = measure,
			page = page,
			fields = f,
			hero = hero,
			rooms = rooms,
			room = room_state,
			is_host = is_host,
			start_enabled = start_enabled,
			state = session and session.get_state() or "IDLE",
			seat_id = session and session.get_local_seat and session.get_local_seat() or nil,
			error = _error,
			status = _status,
			focus = _focus,
			scroll_y = scroll
		})
	end

	_scroll_y = scroll

	local room_name
	if room_state and room_state.room_name then
		room_name = room_state.room_name
	elseif room_state and room_state.config and f.room_name then
		room_name = f.room_name
	else
		room_name = f.room_name
	end

	return {
		open = _open,
		page = page,
		active = active == true,
		state = session and session.get_state() or "IDLE",
		room_name = room_name,
		fields = {
			nickname = f.nickname,
			room_name = f.room_name,
			hero = hero,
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
		button_list = layout.buttons,
		field_rects = layout.field_rects,
		texts = layout.texts,
		font_size = size,
		font_height = layout.font_height,
		line_height = layout.line_height,
		scroll_y = layout.scroll_y,
		max_scroll = layout.max_scroll,
		content_height = layout.content_height,
		focus = _focus,
		error = _error,
		status = _status,
		window = {
			w = win_w,
			h = win_h,
			panel_w = layout.window.panel_w,
			panel_h = layout.window.panel_h,
			x0 = layout.window.panel_x,
			y0 = layout.window.panel_y,
			panel_x = layout.window.panel_x,
			panel_y = layout.window.panel_y,
			body_top = layout.window.body_top,
			body_bottom = layout.window.body_bottom,
			body_height = layout.window.body_height,
			footer_y = layout.window.footer_y
		},
		--- 兼容测试：buttons 暴露给测试命令的简化副本
		buttons = layout.buttons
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
	if not _open then
		return false
	end

	local view = lobby_ui.get_view_model()

	if view.max_scroll and view.max_scroll > 0 then
		local delta = (tonumber(dy) or 0) * view.font_height * 4
		_scroll_y = clamp((view.scroll_y or 0) - delta, 0, view.max_scroll)
	end

	return true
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
	elseif key == "pageup" then
		local view = lobby_ui.get_view_model()
		_scroll_y = clamp((view.scroll_y or 0) - view.font_height * 4, 0, view.max_scroll or 0)

		return true
	elseif key == "pagedown" then
		local view = lobby_ui.get_view_model()
		_scroll_y = clamp((view.scroll_y or 0) + view.font_height * 4, 0, view.max_scroll or 0)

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
		_scroll_y = 0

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
	local w, h = get_window_dims()
	local size = ui_font_size_for_window(w, h)
	local _, fh, measure = get_ui_font(size)
	local pad = math.max(8, math.ceil(fh * 0.55))
	local label = "3P Co-op Lobby"
	local bw = math.max(math.ceil(fh * 4), math.ceil(measure(label)) + pad * 2)
	local bh = math.max(math.ceil(fh * 1.88), fh + 4)

	return {
		x = math.max(pad, w - pad - bw),
		y = pad,
		w = bw,
		h = bh
	}
end

function lobby_ui.draw_map_entry(screen_map)
	if _open or not love or not love.graphics then
		return
	end

	local w, h = get_window_dims()
	local size = ui_font_size_for_window(w, h)
	local font, fh, measure = get_ui_font(size)
	local r = lobby_ui.get_map_entry_rect()
	local G = love.graphics

	pcall(function()
		local old_font = G.getFont and G.getFont()

		if font then
			G.setFont(font)
		end

		local text = fit_text(measure, "3P Co-op Lobby", r.w - 2 * math.max(4, math.ceil(fh * 0.45)))
		G.push()
		G.origin()
		G.setColor(0.10, 0.30, 0.20, 0.90)
		G.rectangle("fill", r.x, r.y, r.w, r.h)
		G.setColor(1, 1, 1, 0.92)
		G.rectangle("line", r.x, r.y, r.w, r.h)
		G.setColor(1, 1, 1, 0.96)
		G.print(text, r.x + math.max(4, math.floor((r.w - measure(text)) / 2)), r.y + math.floor((r.h - fh) / 2))
		G.pop()

		if old_font then
			G.setFont(old_font)
		end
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
	local view = lobby_ui.get_view_model()
	local win = view.window
	local font = get_ui_font(view.font_size)
	local colors = {
		title = { 1, 1, 1, 0.98 },
		status = { 0.75, 0.95, 0.8, 0.96 },
		error = { 1, 0.45, 0.4, 0.98 },
		section = { 1, 0.92, 0.68, 0.96 },
		label = { 0.85, 0.92, 0.88, 0.94 },
		value = { 1, 1, 1, 0.96 },
		hint = { 0.9, 0.95, 0.9, 0.86 },
		field = { 1, 1, 1, 0.96 },
		button = { 1, 1, 1, 0.96 }
	}

	pcall(function()
		local old_font = G.getFont and G.getFont()

		if font then
			G.setFont(font)
		end

		G.push()
		G.origin()
		G.setColor(0.04, 0.06, 0.08, 0.84)
		G.rectangle("fill", 0, 0, win.w, win.h)
		G.setColor(0.12, 0.32, 0.24, 0.96)
		G.rectangle("fill", win.panel_x, win.panel_y, win.panel_w, win.panel_h)
		G.setColor(0.85, 0.95, 0.88, 0.95)
		G.rectangle("line", win.panel_x, win.panel_y, win.panel_w, win.panel_h)

		local function set_body_scissor()
			if view.max_scroll and view.max_scroll > 0 then
				G.setScissor(math.floor(win.panel_x + 1), math.floor(win.body_top), math.ceil(win.panel_w - 2), math.ceil(win.body_height))
			end
		end

		local function draw_controls(filter)
			for i = 1, #view.field_rects do
				local fr = view.field_rects[i]

				if filter == "body" or fr.area ~= "body" then
					G.setColor(0.05, 0.08, 0.08, 0.92)
					G.rectangle("fill", fr.x, fr.y, fr.w, fr.h)

					if fr.focus then
						G.setColor(0.95, 0.8, 0.25, 0.98)
					else
						G.setColor(0.65, 0.78, 0.7, 0.88)
					end

					G.rectangle("line", fr.x, fr.y, fr.w, fr.h)
				end
			end

			for i = 1, #view.buttons do
				local b = view.buttons[i]

				if filter == "body" or b.area ~= "body" then
					if b.enabled then
						if b.kind == "primary" then
							G.setColor(0.16, 0.48, 0.26, 0.96)
						elseif b.kind == "room" then
							G.setColor(0.16, 0.30, 0.40, 0.94)
						elseif b.kind == "secondary" then
							G.setColor(0.30, 0.30, 0.32, 0.92)
						else
							G.setColor(0.20, 0.32, 0.28, 0.94)
						end
					else
						G.setColor(0.22, 0.22, 0.22, 0.68)
					end

					G.rectangle("fill", b.x, b.y, b.w, b.h)
					G.setColor(0.85, 0.92, 0.86, 0.88)
					G.rectangle("line", b.x, b.y, b.w, b.h)
				end
			end
		end

		local function draw_texts(filter)
			for i = 1, #view.texts do
				local t = view.texts[i]

				if filter == "body" or t.area ~= "body" then
					if t.disabled then
						G.setColor(0.62, 0.62, 0.62, 0.88)
					else
						local c = colors[t.kind] or colors.value
						G.setColor(c[1], c[2], c[3], c[4])
					end

					G.print(t.text, t.x, t.y)
				end
			end
		end

		-- 页眉/页脚控件先画，主体区域在 scissor 内绘制
		draw_controls("nonbody")
		draw_texts("nonbody")
		set_body_scissor()
		draw_controls("body")
		draw_texts("body")
		G.setScissor()
		G.pop()

		if old_font then
			G.setFont(old_font)
		end
	end)
end

return lobby_ui
