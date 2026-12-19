-- 联机房间与对局会话：P1 房主、P2/P3 客户端、席位管理、开局配置锁定、英雄交换、
-- 心跳/断线检测、统一倍速与暂停同步。
local net = require("coop.net")
local log = require("lib.klua.log"):new("coop_session")
local economy = require("coop.economy")
local spectate = require("coop.spectate")
local discovery = require("coop.discovery")

local session = {}

session.STATE_IDLE = "IDLE"
session.STATE_CONNECTING = "CONNECTING"
session.STATE_LOBBY = "LOBBY"
session.STATE_LOADING = "LOADING"
session.STATE_IN_GAME = "IN_GAME"
session.STATE_ENDED = "ENDED"

local DEFAULT_CONFIG = {
	gen_id = "kr1",
	level_idx = 1,
	level_mode = 1,
	level_difficulty = 2,
	enemy_count_multiplier = 1,
	enemy_health_multiplier = 1,
	enemy_damage_multiplier = 1,
	enemy_speed_multiplier = 1,
	initial_killer_ratio = 0.6
}

local PROTOCOL_VERSION = 1
local HEARTBEAT_INTERVAL = 0.5
local PEER_TIMEOUT = 6.0
local CONNECT_RETRY_INTERVAL = 2.5
local CONNECT_TIMEOUT = 15.0
local REJECT_DISCONNECT_DELAY = 0.5

-- 会话内部状态（每个进程一个单例会话）
local _net = nil
local _role = nil
local _state = session.STATE_IDLE
local _seat_id = nil
local _port = nil
local _host_ip = nil
local _seats = {}
local _peer_seat = {}
local _host_peer = nil
local _local_nickname = ""
local _local_heroes = {}
local _match_cfg = nil
local _locked_cfg = nil
local _locked = false
local _config_applied = false
local _applied_cfg = nil
local _speed_factor = 1
local _paused = false
local _last_ping = 0
local _host_last_seen = 0
local _connect_started = 0
local _last_reconnect_attempt = 0
local _connect_timeout = CONNECT_TIMEOUT
local _pending_disconnects = {}
local _entered_match = false
local _ended_reason = nil

-- Phase 2: 漏怪接力 / 全局状态同步
local _leak_seq = 0
local _in_flight_leaks = {}
local _seat_alive = { true, true, true }
local _seat_reported = { true, false, false }
local _match_state_timer = 0
local _peer_state_timer = 0
local _test_phase = nil
local _test_phase_ack = {}
local _spectate_routes = {}
local _local_spectate_target = nil
local _peer_summaries = {}
local _summary_timer = 0
local _local_danger_until = 0
local _notice = nil
local _notice_until = 0
local _discovery_room_name = ""
local SUMMARY_INTERVAL = 0.5
local MATCH_STATE_INTERVAL = 0.1
local IN_FLIGHT_TIMEOUT = 10.0

local function now_ts()
	if love and love.timer and love.timer.getTime then
		return love.timer.getTime()
	end

	return os.clock()
end

local function deep_copy(value)
	if type(value) ~= "table" then
		return value
	end

	local out = {}

	for k, v in pairs(value) do
		out[k] = deep_copy(v)
	end

	return out
end

local function normalize_heroes(heroes)
	local list = {}
	local seen = {}

	local function add(name)
		if type(name) == "string" and name ~= "" and not seen[name] then
			seen[name] = true
			list[#list + 1] = name
		end
	end

	if type(heroes) == "string" then
		add(heroes)
	elseif type(heroes) == "table" then
		if heroes.selected then
			for _, name in ipairs(heroes.selected) do
				add(name)
			end
		end

		for _, name in ipairs(heroes) do
			add(name)
		end
	end

	return list
end

local function get_hero_registry()
	local ok, HEROES = pcall(require, "heroes.registry")

	if not ok or not HEROES then
		return nil
	end

	if not HEROES.inited and HEROES.init then
		pcall(HEROES.init, HEROES)
	end

	return HEROES
end

--- 返回第一个非法英雄名；全部合法返回 nil
local function find_invalid_hero(list)
	local HEROES = get_hero_registry()

	if not HEROES or not HEROES.get then
		return nil
	end

	for _, name in ipairs(list) do
		local ok, module = pcall(HEROES.get, HEROES, name)

		if not ok or not module then
			return name
		end
	end

	return nil
end

local function schedule_reject_disconnect(peer, now)
	_pending_disconnects[#_pending_disconnects + 1] = {
		peer = peer,
		at = now + REJECT_DISCONNECT_DELAY
	}
end

local function get_slot_heroes()
	local ok, storage = pcall(require, "all.storage")

	if not ok or not storage then
		return {}
	end

	local ok_load, slot = pcall(storage.load_slot, storage)

	if ok_load and slot and slot.heroes then
		return normalize_heroes(slot.heroes.selected)
	end

	return {}
end

local function make_empty_seat(seat_id)
	return {
		seat_id = seat_id,
		nickname = "",
		heroes = {},
		ready = false,
		connected = false,
		peer = nil,
		last_seen = 0
	}
end

local function reset_seats()
	_seats = {
		make_empty_seat(1),
		make_empty_seat(2),
		make_empty_seat(3)
	}
	_peer_seat = {}
end

local function serialize_seat(seat)
	seat = seat or make_empty_seat(0)

	return {
		seat_id = seat.seat_id,
		nickname = seat.nickname or "",
		hero = (seat.heroes and seat.heroes[1]) or "",
		heroes = deep_copy(seat.heroes or {}),
		ready = seat.ready == true,
		connected = seat.connected == true
	}
end

local function serialize_seats()
	return {
		serialize_seat(_seats[1]),
		serialize_seat(_seats[2]),
		serialize_seat(_seats[3])
	}
end

local function deserialize_seats(list)
	if type(list) ~= "table" then
		return
	end

	local by_id = {}

	for i = 1, 3 do
		local src = list[i]

		if type(src) == "table" then
			local sid = tonumber(src.seat_id) or i

			if sid >= 1 and sid <= 3 then
				by_id[sid] = src
			end
		end
	end

	for sid = 1, 3 do
		local src = by_id[sid]

		if src then
			local seat = _seats[sid]
			seat.nickname = src.nickname or seat.nickname or ""
			seat.heroes = normalize_heroes(src.heroes or src.hero)
			seat.ready = src.ready == true
			seat.connected = src.connected == true
		end
	end
end

local function safe_call(fn, ...)
	local ok, a, b = pcall(fn, ...)

	if not ok then
		return nil, a
	end

	return a, b
end

local function apply_speed_to_game(factor)
	local g = rawget(_G, "game")

	if not g or not g.store then
		return
	end

	if g.game_gui and g.game_gui.change_speed_factor then
		local prev = g.game_gui._coop_remote_update

		g.game_gui._coop_remote_update = true
		safe_call(g.game_gui.change_speed_factor, g.game_gui, factor)
		g.game_gui._coop_remote_update = prev
	else
		g.store.speed_factor = factor
	end
end

local function apply_pause_to_game(paused)
	local g = rawget(_G, "game")

	if g and g.store then
		g.store.paused = paused and true or false
	end
end

local function get_game_store()
	local g = rawget(_G, "game")

	if g and g.store then
		return g.store
	end

	return nil
end

local function reset_relay_state()
	_leak_seq = 0
	_in_flight_leaks = {}
	_seat_alive = { true, true, true }
	_seat_reported = { true, false, false }
	_match_state_timer = 0
	_peer_state_timer = 0
	_test_phase = nil
	_test_phase_ack = {}
	_spectate_routes = {}
	_local_spectate_target = nil
	_peer_summaries = {}
	_summary_timer = 0
	_local_danger_until = 0
	_notice = nil
	_notice_until = 0
	_discovery_room_name = ""
	discovery.reset()
end

local function get_seat_by_peer(peer)
	local seat_id = _peer_seat[peer]

	if seat_id then
		return _seats[seat_id], seat_id
	end

	return nil, nil
end

local function find_free_seat()
	for i = 2, 3 do
		if not _seats[i].connected then
			return i
		end
	end

	return nil
end

local function send_to_peer(peer, message, channel)
	if not _net or not peer then
		return false
	end

	return _net:send(peer, message, channel or net.CHANNEL_RELIABLE)
end

local function send_to_seat(seat_id, message, channel)
	local seat = _seats[seat_id]

	if not seat or not seat.peer then
		return false
	end

	return send_to_peer(seat.peer, message, channel or net.CHANNEL_RELIABLE)
end

local function broadcast(message, except_peer, channel)
	if not _net or _role ~= "host" then
		return 0
	end

	return _net:broadcast(message, except_peer, channel or net.CHANNEL_RELIABLE)
end

local function broadcast_room()
	if _role ~= "host" then
		return
	end

	broadcast({
		type = "room",
		state = _state,
		room_name = _discovery_room_name,
		seats = serialize_seats(),
		config = deep_copy(_match_cfg)
	})
end

local function send_welcome(peer, seat_id)
	send_to_peer(peer, {
		type = "welcome",
		protocol = PROTOCOL_VERSION,
		seat_id = seat_id,
		state = _state,
		room_name = _discovery_room_name,
		seats = serialize_seats(),
		config = deep_copy(_match_cfg)
	})
end

--- 校验并合并开局配置字段；仅房主在 LOBBY 阶段可调用。
local function apply_config_fields(target, cfg)
	if cfg == nil then
		return true
	end

	if type(cfg) ~= "table" then
		return false, "config must be a table"
	end

	local function positive_number(value, name, max_value)
		if value == nil then
			return true
		end

		local number = tonumber(value)

		if not number or number <= 0 or number > (max_value or 100) then
			return false, "invalid " .. name
		end

		target[name] = number

		return true
	end

	if cfg.gen_id ~= nil then
		if type(cfg.gen_id) ~= "string" or cfg.gen_id == "" then
			return false, "invalid gen_id"
		end

		target.gen_id = cfg.gen_id
	end

	if cfg.level_idx ~= nil then
		local n = tonumber(cfg.level_idx)

		if not n or n < 1 or math.floor(n) ~= n then
			return false, "invalid level_idx"
		end

		target.level_idx = n
	end

	if cfg.level_mode ~= nil then
		local n = tonumber(cfg.level_mode)

		if not n or n < 1 or n > 3 or math.floor(n) ~= n then
			return false, "invalid level_mode"
		end

		target.level_mode = n
	end

	if cfg.level_difficulty ~= nil then
		local n = tonumber(cfg.level_difficulty)

		if not n or n < 1 or n > 4 or math.floor(n) ~= n then
			return false, "invalid level_difficulty"
		end

		target.level_difficulty = n
	end

	local ok_num, err = positive_number(cfg.enemy_count_multiplier, "enemy_count_multiplier", 10)

	if not ok_num then
		return false, err
	end

	ok_num, err = positive_number(cfg.enemy_health_multiplier, "enemy_health_multiplier", 100)

	if not ok_num then
		return false, err
	end

	ok_num, err = positive_number(cfg.enemy_damage_multiplier, "enemy_damage_multiplier", 100)

	if not ok_num then
		return false, err
	end

	ok_num, err = positive_number(cfg.enemy_speed_multiplier, "enemy_speed_multiplier", 10)

	if not ok_num then
		return false, err
	end

	if cfg.initial_killer_ratio ~= nil then
		local n = tonumber(cfg.initial_killer_ratio)

		if not n or n < 0 or n > 1 then
			return false, "invalid initial_killer_ratio"
		end

		target.initial_killer_ratio = n
	end

	-- 掉钱保持原版，不允许通过联机配置修改
	target.enemy_gold_multiplier = nil

	return true
end

local function configs_equal(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end

	for key in pairs(DEFAULT_CONFIG) do
		local va, vb = a[key], b[key]

		if type(va) == "number" or type(vb) == "number" then
			if math.abs((tonumber(va) or 0) - (tonumber(vb) or 0)) > 1e-9 then
				return false
			end
		elseif tostring(va) ~= tostring(vb) then
			return false
		end
	end

	return true
end

local function local_seat()
	if _seat_id and _seats[_seat_id] then
		return _seats[_seat_id]
	end

	return nil
end

--- 进入关卡：设置 director 下一个加载项（房主/客户端共用）
function session.enter_match()
	if _entered_match then
		return true
	end

	local cfg = _locked_cfg or _match_cfg

	if not cfg then
		return false
	end

	local director = require("director")

	director.next_item_name = "game"
	director.next_item_args = {
		next_item_name = "game",
		gen_id = cfg.gen_id or "kr1",
		level_idx = tonumber(cfg.level_idx) or 1,
		level_mode = tonumber(cfg.level_mode) or 1,
		level_difficulty = tonumber(cfg.level_difficulty) or 2
	}
	_entered_match = true

	return true
end

function session.host_start(opts)
	opts = opts or {}
	session.close()

	local port = tonumber(opts.port) or net.DEFAULT_PORT
	local net_obj, err = net.create_host(port, opts)

	if not net_obj then
		return false, err
	end

	_net = net_obj
	_role = "host"
	_state = session.STATE_LOBBY
	_seat_id = 1
	_port = port
	_host_ip = "0.0.0.0"
	_locked = false
	_locked_cfg = nil
	_config_applied = false
	_applied_cfg = nil
	_speed_factor = 1
	_paused = false
	_last_ping = 0
	_host_last_seen = now_ts()
	_entered_match = false
	_ended_reason = nil
	_local_nickname = opts.nickname or "P1"
	_local_heroes = normalize_heroes(opts.heroes or opts.hero)

	reset_relay_state()

	if #_local_heroes == 0 then
		_local_heroes = get_slot_heroes()
	end

	local bad_hero = find_invalid_hero(_local_heroes)

	if bad_hero then
		session.close()

		return false, "unknown hero: " .. tostring(bad_hero)
	end

	_match_cfg = deep_copy(DEFAULT_CONFIG)
	local ok_cfg, cfg_err = apply_config_fields(_match_cfg, opts.config)

	if not ok_cfg then
		session.close()

		return false, cfg_err
	end

	reset_seats()
	local seat1 = _seats[1]
	seat1.nickname = _local_nickname
	seat1.heroes = deep_copy(_local_heroes)
	seat1.ready = true
	seat1.connected = true
	seat1.last_seen = now_ts()
	_discovery_room_name = opts.room_name or ((opts.nickname or "P1") .. "'s room")
	discovery.start_host(opts.discovery_port, _discovery_room_name)

	return true
end

function session.join(ip, port, opts)
	opts = opts or {}
	session.close()

	local host_ip = ip or opts.host or "127.0.0.1"
	local connect_port = tonumber(port) or net.DEFAULT_PORT
	local net_obj, err = net.create_client(host_ip, connect_port, opts)

	if not net_obj then
		return false, err
	end

	_net = net_obj
	_role = "client"
	_state = session.STATE_CONNECTING
	_seat_id = nil
	_host_ip = host_ip
	_port = connect_port
	_locked = false
	_locked_cfg = nil
	_config_applied = false
	_applied_cfg = nil
	_speed_factor = 1
	_paused = false
	_last_ping = 0
	_host_last_seen = now_ts()
	_connect_started = now_ts()
	_last_reconnect_attempt = _connect_started
	_connect_timeout = tonumber(opts.connect_timeout) or CONNECT_TIMEOUT
	_entered_match = false
	_ended_reason = nil
	_host_peer = net_obj.server_peer
	_local_nickname = opts.nickname or "P2"
	_local_heroes = normalize_heroes(opts.heroes or opts.hero)

	reset_relay_state()

	if #_local_heroes == 0 then
		_local_heroes = get_slot_heroes()
	end

	local bad_hero = find_invalid_hero(_local_heroes)

	if bad_hero then
		session.close()

		return false, "unknown hero: " .. tostring(bad_hero)
	end

	_match_cfg = deep_copy(DEFAULT_CONFIG)
	reset_seats()

	return true
end

function session.close()
	if _net then
		if _state ~= session.STATE_IDLE then
			pcall(function()
				if _role == "host" then
					broadcast({
						type = "bye"
					})
				elseif _host_peer then
					send_to_peer(_host_peer, {
						type = "bye"
					})
				end
			end)
		end

		_net:destroy()
	end

	_net = nil
	_role = nil
	_state = session.STATE_IDLE
	_seat_id = nil
	_port = nil
	_host_ip = nil
	_host_peer = nil
	_locked = false
	_locked_cfg = nil
	_config_applied = false
	_applied_cfg = nil
	_speed_factor = 1
	_paused = false
	_connect_started = 0
	_last_reconnect_attempt = 0
	_connect_timeout = CONNECT_TIMEOUT
	_pending_disconnects = {}
	_entered_match = false
	_ended_reason = nil
	reset_relay_state()
	_local_heroes = {}
	_local_nickname = ""
	_match_cfg = nil
	reset_seats()
end

function session.is_active()
	return _net ~= nil and _role ~= nil and _state ~= session.STATE_IDLE and _state ~= session.STATE_ENDED
end

function session.is_host()
	return _role == "host"
end

function session.get_state()
	return _state
end

function session.get_role()
	return _role
end

function session.get_local_seat()
	return _seat_id
end

function session.get_local_heroes()
	local seat = local_seat()

	if seat and seat.heroes and #seat.heroes > 0 then
		return deep_copy(seat.heroes)
	end

	return deep_copy(_local_heroes)
end

function session.get_all_heroes()
	local out = {}
	local seen = {}

	for i = 1, 3 do
		local seat = _seats[i]

		if seat and seat.heroes then
			for _, name in ipairs(seat.heroes) do
				if name and name ~= "" and not seen[name] then
					seen[name] = true
					out[#out + 1] = name
				end
			end
		end
	end

	if #out == 0 then
		out = deep_copy(_local_heroes)
	end

	return out
end

function session.get_match_config()
	return deep_copy(_match_cfg)
end

function session.get_locked_config()
	return deep_copy(_locked_cfg)
end

function session.has_locked_match_config()
	return _locked == true and _locked_cfg ~= nil
end

function session.is_config_locked()
	return _locked == true
end

function session.get_speed_factor()
	return _speed_factor
end

function session.is_paused()
	return _paused == true
end

function session.set_match_config(cfg)
	if _role ~= "host" then
		return false, "only host can change match config"
	end

	if _state ~= session.STATE_LOBBY then
		return false, "match config is locked"
	end

	local ok, err = apply_config_fields(_match_cfg, cfg)

	if not ok then
		return false, err
	end

	broadcast({
		type = "config",
		config = deep_copy(_match_cfg)
	})
	broadcast_room()

	return true
end

function session.set_local_heroes(heroes)
	local list = normalize_heroes(heroes)

	if #list == 0 then
		return false, "empty heroes"
	end

	local bad_hero = find_invalid_hero(list)

	if bad_hero then
		return false, "unknown hero: " .. tostring(bad_hero)
	end

	if _state ~= session.STATE_LOBBY and _state ~= session.STATE_CONNECTING then
		return false, "heroes locked after match start"
	end

	_local_heroes = list

	if _role == "host" then
		local seat = _seats[1]
		seat.heroes = deep_copy(list)
		broadcast({
			type = "hero",
			seat_id = 1,
			heroes = deep_copy(list)
		})
		broadcast_room()
	elseif _role == "client" and _host_peer then
		send_to_peer(_host_peer, {
			type = "hero",
			heroes = deep_copy(list)
		})
	end

	return true
end

function session.set_ready(ready)
	local seat = local_seat()

	if not seat or _state ~= session.STATE_LOBBY then
		return false, "ready only allowed in lobby"
	end

	seat.ready = ready == true

	if _role == "host" then
		broadcast({
			type = "ready",
			seat_id = 1,
			ready = seat.ready
		})
		broadcast_room()
	elseif _host_peer then
		send_to_peer(_host_peer, {
			type = "ready",
			ready = seat.ready
		})
	end

	return true
end

--- 房主锁定配置并广播开局（进入 LOADING 后配置不可再改）
function session.host_begin_match()
	if _role ~= "host" then
		return false, "only host can start match"
	end

	if _state ~= session.STATE_LOBBY then
		return false, "match already started"
	end

	for i = 2, 3 do
		if not _seats[i].connected then
			return false, "seat P" .. i .. " not connected"
		end
	end

	_locked = true
	_locked_cfg = deep_copy(_match_cfg)
	_state = session.STATE_LOADING

	for i = 1, 3 do
		_seats[i].ready = true
	end

	broadcast({
		type = "match_start",
		config = deep_copy(_locked_cfg),
		seats = serialize_seats()
	})

	return true
end

--- director 准备加载 game 项时调用：房主自动锁定并广播开局
function session.on_game_queued()
	if _role == "host" and _state == session.STATE_LOBBY then
		session.host_begin_match()
	end
end

--- game 初始化完成时调用：进入 IN_GAME 并应用同步状态
function session.on_game_start(store)
	if not session.is_active() then
		return
	end

	if _state == session.STATE_LOADING or _state == session.STATE_LOBBY then
		_state = session.STATE_IN_GAME
	end

	if store then
		store.coop_seat = _seat_id
		store.coop_match_config = deep_copy(_locked_cfg or _match_cfg)
		store.paused = _paused == true
	end

	local cfg = _locked_cfg or _match_cfg or DEFAULT_CONFIG
	economy.on_game_start(store, tonumber(cfg.initial_killer_ratio) or 0.6)
	spectate.reset()
	spectate.set_target_seat(nil)
	_peer_summaries = {}
	_summary_timer = 0
	_notice = nil
	_notice_until = 0

	apply_speed_to_game(_speed_factor)
	apply_pause_to_game(_paused)
end

--- 应用锁定的开局配置：设置 configer 全局配置供 E:patch_config 使用，并预加载全员英雄模板
function session.apply_locked_match_config(match_cfg, hero_list)
	local cfg = match_cfg or _locked_cfg

	if type(cfg) ~= "table" then
		return false
	end

	if _locked and _locked_cfg then
		if not configs_equal(cfg, _locked_cfg) then
			return false
		end

		cfg = _locked_cfg
	else
		_locked = true
		_locked_cfg = deep_copy(cfg)
	end

	local ok_cfg, configer = pcall(require, "dove_modules.configer")

	if not ok_cfg or not configer then
		return false
	end

	local target = configer.config()

	target.enabled = true
	target.enemy_count_multiplier = tonumber(cfg.enemy_count_multiplier) or 1
	target.enemy_health_multiplier = tonumber(cfg.enemy_health_multiplier) or 1
	target.enemy_damage_multiplier = tonumber(cfg.enemy_damage_multiplier) or 1
	target.enemy_speed_multiplier = tonumber(cfg.enemy_speed_multiplier) or 1
	-- 掉钱严格保持原版
	target.enemy_gold_multiplier = 1

	local heroes = hero_list or session.get_all_heroes()
	local ok_h, HEROES = pcall(require, "heroes.registry")

	if ok_h and HEROES and HEROES.ensure_template then
		for _, name in ipairs(heroes) do
			pcall(HEROES.ensure_template, HEROES, name)
		end
	end

	_config_applied = true
	_applied_cfg = deep_copy(cfg)

	return true
end

function session.host_set_speed(factor)
	if _role ~= "host" then
		return false, "only host can change speed"
	end

	if _state ~= session.STATE_LOADING and _state ~= session.STATE_IN_GAME then
		return false, "speed only allowed in game"
	end

	local normalized = (tonumber(factor) or 1) >= 1.5 and 2 or 1
	_speed_factor = normalized
	apply_speed_to_game(_speed_factor)
	broadcast({
		type = "speed",
		factor = _speed_factor
	})

	return true
end

function session.host_set_paused(paused)
	if _role ~= "host" then
		return false, "only host can pause"
	end

	if _state ~= session.STATE_LOADING and _state ~= session.STATE_IN_GAME then
		return false, "pause only allowed in game"
	end

	_paused = paused == true
	apply_pause_to_game(_paused)
	broadcast({
		type = "pause",
		paused = _paused
	})

	return true
end

function session.notify(text, duration)
	if not text or text == "" then
		return
	end

	_notice = tostring(text)
	_notice_until = now_ts() + (tonumber(duration) or 4.0)
	economy.add_toast(_notice, tonumber(duration) or 4.0)
end

function session.get_notice()
	return _notice or ""
end

function session.host_announce_leave()
	if _role == "host" then
		broadcast({
			type = "bye"
		})
	end

	return true
end

function session.start_discovery(discovery_port)
	return discovery.start_client(discovery_port)
end

function session.get_discovered_rooms()
	discovery.poll()

	return discovery.get_rooms()
end

function session.mark_danger(duration)
	_local_danger_until = math.max(_local_danger_until or 0, now_ts() + (tonumber(duration) or 1.5))
end

local function build_local_summary(store)
	store = store or get_game_store()
	local summary = {
		seat_id = _seat_id or 0,
		gold = store and store.player_gold or 0,
		enemy_count = 0,
		danger = false,
		leaking = false
	}

	if not store then
		return summary
	end

	local ok_p, P = pcall(require, "path_db")
	local danger = (now_ts() <= (_local_danger_until or 0)) or (store.lives or 1) <= 0
	local count = 0

	if store.enemies then
		for _, e in pairs(store.enemies) do
			if e.enemy and not e.pending_removal and not (e.health and e.health.dead) then
				count = count + 1

				if not danger and ok_p and P and e.nav_path then
					local pi = e.nav_path.pi
					local end_node = P.path_end_node and P.path_end_node[pi]

					if end_node and e.nav_path.ni and e.nav_path.ni >= end_node - 18 then
						danger = true
					elseif e.enemy.lives_cost and e.enemy.lives_cost >= 20 then
						danger = true
					end
				end
			end
		end
	end

	summary.enemy_count = count
	danger = danger or count >= 6
	summary.danger = danger == true
	summary.leaking = summary.danger

	return summary
end

function session.get_peer_summaries()
	local out = {}

	for i = 1, 3 do
		local s = _peer_summaries[i]

		if s then
			out[i] = deep_copy(s)
		else
			out[i] = {
				seat_id = i,
				gold = 0,
				enemy_count = 0,
				danger = false,
				leaking = false
			}
		end
	end

	return out
end

function session.send_bounty_batch(msg)
	if _role == "host" then
		return economy.host_receive_batch(_seat_id or 1, msg)
	elseif _host_peer then
		local out = deep_copy(msg)
		out.type = "bounty_batch"

		return send_to_peer(_host_peer, out)
	end

	return false
end

function session.broadcast_bounty_credit(msg)
	if _role ~= "host" then
		return false
	end

	local out = deep_copy(msg)
	out.type = "bounty_credit"
	broadcast(out)

	return true
end

function session.broadcast_ratio_change(ratio, ratio_seq)
	if _role ~= "host" then
		return false
	end

	broadcast({
		type = "ratio_change",
		ratio = ratio,
		ratio_seq = ratio_seq
	})

	return true
end

function session.send_gold_transfer(msg)
	if _role == "host" then
		return economy.host_receive_transfer(_seat_id or 1, msg)
	elseif _host_peer then
		local out = deep_copy(msg)
		out.type = "gold_transfer"

		return send_to_peer(_host_peer, out)
	end

	return false
end

function session.send_transfer_credit(target_seat, msg)
	if _role ~= "host" then
		return false
	end

	local out = deep_copy(msg)
	out.type = "transfer_credit"

	return send_to_seat(tonumber(target_seat), out)
end

function session.broadcast_wave_reward(msg)
	if _role ~= "host" then
		return false
	end

	local out = deep_copy(msg)
	out.type = "wave_reward"
	broadcast(out)

	return true
end

local function send_spectate_packet_to_seat(seat_id, msg)
	if _role ~= "host" then
		return false
	end

	local seat = _seats[seat_id]

	if not seat or not seat.connected or not seat.peer or not _net then
		return false
	end

	return _net:send(seat.peer, msg, net.CHANNEL_UNRELIABLE, true)
end

local function route_spectate_control(kind, target_seat, watcher_seat)
	target_seat = tonumber(target_seat)
	watcher_seat = tonumber(watcher_seat)

	if not target_seat or not watcher_seat or target_seat == watcher_seat then
		return false
	end

	local msg = {
		type = kind,
		target_seat = target_seat,
		watcher_seat = watcher_seat
	}

	if _role == "host" then
		if kind == "spectate_subscribe" then
			_spectate_routes[watcher_seat] = target_seat
		else
			if _spectate_routes[watcher_seat] == target_seat then
				_spectate_routes[watcher_seat] = nil
			end
		end

		if target_seat == 1 then
			if kind == "spectate_subscribe" then
				spectate.on_subscribe(watcher_seat)
			else
				spectate.on_unsubscribe(watcher_seat)
			end
		else
			send_to_seat(target_seat, msg)
		end

		return true
	elseif _host_peer then
		return send_to_peer(_host_peer, msg)
	end

	return false
end

function session.set_spectate_target(target_seat)
	local target = tonumber(target_seat)

	if target == _seat_id then
		target = nil
	end

	if target and (target < 1 or target > 3) then
		return false
	end

	local prev = _local_spectate_target

	if prev == target then
		return true
	end

	if prev then
		route_spectate_control("spectate_unsubscribe", prev, _seat_id or 1)
	end

	_local_spectate_target = target
	spectate.set_target_seat(target)

	if target then
		route_spectate_control("spectate_subscribe", target, _seat_id or 1)
	end

	return true
end

function session.get_spectate_target()
	return _local_spectate_target
end

local function handle_host_lost(reason)
	if _state == session.STATE_ENDED then
		return
	end

	_state = session.STATE_ENDED
	_ended_reason = reason

	local msg

	if reason == "host_left" then
		msg = "Host left the room"
	elseif reason == "heartbeat_timeout" then
		msg = "Host connection lost (timeout)"
	else
		msg = "Host disconnected"
	end

	session.notify(msg, 5.0)

	local store = get_game_store()

	if store then
		store.paused = true
		store.coop_ended_reason = reason
	end
end

function session.send_spectate_frame(watcher_seat, msg)
	watcher_seat = tonumber(watcher_seat)

	if _role == "host" then
		return send_spectate_packet_to_seat(watcher_seat, msg)
	elseif _host_peer and _net then
		return _net:send(_host_peer, msg, net.CHANNEL_UNRELIABLE, true)
	end

	return false
end

function session.next_leak_id()
	_leak_seq = _leak_seq + 1

	return tostring(_seat_id or 0) .. ":" .. tostring(_leak_seq)
end

local function copy_leak_message(payload, msg_type)
	return {
		type = msg_type,
		leak_id = payload.leak_id,
		template_name = payload.template_name,
		hp = payload.hp,
		hp_max = payload.hp_max,
		origin_pi = payload.origin_pi,
		origin_spi = payload.origin_spi,
		lives_cost = payload.lives_cost,
		spawn_data = deep_copy(payload.spawn_data)
	}
end

local function derive_lives_cost(payload)
	local cost = tonumber(payload and payload.lives_cost)

	if cost then
		return cost
	end

	local ok, E = pcall(require, "entity_db")

	if ok and E and payload and payload.template_name then
		local ok_tpl, tpl = pcall(E.get_template, E, payload.template_name)

		if ok_tpl and tpl and tpl.enemy then
			cost = tpl.enemy.lives_cost
		end
	end

	return tonumber(cost) or 1
end

--- 无法送达任何对端（或目标断线）时：按到达 P3 终点处理扣全队共享生命
local function apply_terminal_leak_to_host(payload)
	local store = get_game_store()

	if not store then
		return
	end

	local cost = derive_lives_cost(payload)
	store.lives = math.max(-1000000, math.min(1000000, (store.lives or 0) - cost))
	broadcast({
		type = "lives_sync",
		lives = store.lives
	})
end

local function try_send_leak_to_seat(seat_id, payload)
	if not seat_id then
		return false
	end

	local seat = _seats[seat_id]

	if not seat or not seat.connected or not seat.peer then
		return false
	end

	local ok = send_to_seat(seat_id, copy_leak_message(payload, "leak_forward"))

	return ok == true
end

--- Host 路由漏怪：preferred_seat 不可用则沿接力链改道（P1 漏怪 P2 缺席→P3）；全部不可用按 P3 到达扣血
local function route_host_leak(payload, preferred_seat)
	local order

	if preferred_seat == 3 then
		order = { 3 }
	else
		order = { 2, 3 }
	end

	for _, seat_id in ipairs(order) do
		if try_send_leak_to_seat(seat_id, payload) then
			_in_flight_leaks[payload.leak_id] = {
				to_seat = seat_id,
				from_seat = preferred_seat == 3 and 2 or 1,
				payload = deep_copy(payload),
				sent_at = now_ts(),
				debug = false
			}

			return true
		end
	end

	_in_flight_leaks[payload.leak_id] = nil
	apply_terminal_leak_to_host(payload)

	return false
end

--- 席位断线：清理指向该席位的在途漏怪并按接力链改道/按 P3 到达处理
local function reroute_in_flight_after_disconnect(disconnected_seat)
	local ids = {}

	for id, entry in pairs(_in_flight_leaks) do
		if type(entry) == "table" and entry.to_seat == disconnected_seat then
			ids[#ids + 1] = id
		end
	end

	table.sort(ids)

	for _, id in ipairs(ids) do
		local entry = _in_flight_leaks[id]

		_in_flight_leaks[id] = nil

		local payload = entry and entry.payload

		if payload then
			if disconnected_seat == 2 then
				route_host_leak(payload, 3)
			else
				apply_terminal_leak_to_host(payload)
			end
		end
	end
end

--- P1/P2 漏怪：P1 经 Host 路由到 P2/P3 并登记在途；P2 发 Host 由 Host 转发 P3
function session.send_leak_payload(payload)
	if not _net or type(payload) ~= "table" then
		return false, "invalid payload"
	end

	if _role == "host" then
		if not payload.leak_id then
			payload.leak_id = session.next_leak_id()
		end

		route_host_leak(payload, 2)

		return true
	elseif _role == "client" and _seat_id == 2 and _host_peer then
		if not payload.leak_id then
			payload.leak_id = session.next_leak_id()
		end

		return send_to_peer(_host_peer, copy_leak_message(payload, "leak_to_host"))
	end

	return false, "seat cannot forward leak"
end

function session.ack_leak(leak_id)
	if _role == "client" and _host_peer and leak_id then
		send_to_peer(_host_peer, {
			type = "leak_ack",
			leak_id = leak_id
		})
	end
end

function session.send_lives_spend(new_lives, amount)
	if _role == "client" and _seat_id == 3 and _host_peer then
		send_to_peer(_host_peer, {
			type = "lives_spend",
			lives = new_lives,
			amount = amount or 0
		})
	elseif _role == "host" then
		broadcast({
			type = "lives_sync",
			lives = new_lives
		})
	end
end

function session.host_set_lives(lives)
	if _role ~= "host" then
		return false, "only host can set lives"
	end

	local value = tonumber(lives)

	if value == nil then
		return false, "invalid lives"
	end

	local store = get_game_store()

	if store then
		store.lives = value
	end

	broadcast({
		type = "lives_sync",
		lives = value
	})

	return true
end

--- 测试：模拟对端已失联但 session 尚未处理 disconnect 事件时立即发生漏怪
function session.debug_race_disconnect_and_leak(seat_id, payload)
	if _role ~= "host" then
		return false, "only host"
	end

	local seat = _seats[seat_id]

	if not seat or not seat.peer then
		return false, "seat peer missing"
	end

	pcall(seat.peer.disconnect, seat.peer, 0)

	local ok_state, state = pcall(seat.peer.state, seat.peer)

	if not payload.leak_id then
		payload.leak_id = session.next_leak_id()
	end

	route_host_leak(payload, seat_id == 2 and 2 or 3)

	return true, ok_state and state or "unknown"
end

function session.debug_add_in_flight(leak_id)
	if _role == "host" then
		_in_flight_leaks[tostring(leak_id or "debug")] = {
			to_seat = 0,
			from_seat = 0,
			payload = nil,
			sent_at = now_ts(),
			debug = true
		}
	end
end

function session.debug_remove_in_flight(leak_id)
	if _role == "host" then
		_in_flight_leaks[tostring(leak_id or "debug")] = nil
	end
end

function session.test_broadcast_phase(name)
	if _role ~= "host" then
		return false
	end

	_test_phase = name
	_test_phase_ack = {
		[1] = name
	}
	broadcast({
		type = "test_phase",
		name = name
	})

	return true
end

function session.test_is_phase_acked(name)
	if _role ~= "host" then
		return false
	end

	for i = 2, 3 do
		if not _seats[i].connected or _test_phase_ack[i] ~= name then
			return false
		end
	end

	return true
end

function session.get_test_phase()
	return _test_phase
end

function session.ack_test_phase(name)
	if _role == "client" and _host_peer and _seat_id and name ~= nil then
		send_to_peer(_host_peer, {
			type = "test_phase_ack",
			name = name,
			seat_id = _seat_id
		})
	end
end

function session.get_in_flight_count()
	local count = 0

	for _ in pairs(_in_flight_leaks) do
		count = count + 1
	end

	return count
end

--- 仅房主判定全局胜利：无在途漏怪且三端均无存活敌人
function session.can_host_victory(store)
	if not session.is_active() or _role ~= "host" then
		return false
	end

	if next(_in_flight_leaks) ~= nil then
		return false
	end

	local s = store or get_game_store()

	if not s then
		return false
	end

	local ok, LU = pcall(require, "level_utils")

	if ok and LU and LU.has_alive_enemies(s) then
		return false
	end

	for i = 2, 3 do
		if not _seat_reported[i] or _seat_alive[i] then
			return false
		end
	end

	return true
end

function session.broadcast_victory(store)
	if _role ~= "host" then
		return false
	end

	broadcast({
		type = "victory",
		lives_left = store and store.lives or nil
	})

	return true
end

local function apply_remote_victory(msg)
	local store = get_game_store()

	if not store or store.game_outcome then
		return
	end

	if msg and msg.lives_left ~= nil then
		store.lives = msg.lives_left
	end

	local stars = 1

	if store.level_mode == 1 then
		if store.lives >= 18 then
			stars = 3
		elseif store.lives >= 6 then
			stars = 2
		end
	end

	store.game_outcome = {
		victory = true,
		lives_left = store.lives,
		stars = stars,
		gen_id = store.gen_id,
		level_idx = store.level_idx,
		level_mode = store.level_mode,
		level_difficulty = store.level_difficulty
	}

	local signal = require("lib.hump.signal")

	signal.emit("game-victory", store)
	signal.emit("game-victory-after", store)
end

local function send_match_state(store)
	if _role ~= "host" then
		return
	end

	local s = store or get_game_store()

	if not s then
		return
	end

	broadcast({
		type = "match_state",
		wave_group_number = s.wave_group_number or 0,
		wave_group_total = s.wave_group_total or 0,
		waves_finished = s.waves_finished == true,
		next_wave_ready = s.next_wave_group_ready ~= nil
	})
end

local function apply_match_state(msg, store)
	local s = store or get_game_store()

	if not s then
		return
	end

	if msg.wave_group_number ~= nil then
		s.wave_group_number = msg.wave_group_number
	end

	if msg.wave_group_total ~= nil then
		s.wave_group_total = msg.wave_group_total
	end

	if msg.waves_finished ~= nil then
		s.waves_finished = msg.waves_finished == true
	end

	if msg.next_wave_ready ~= nil then
		if msg.next_wave_ready then
			if not s.next_wave_group_ready then
				s.next_wave_group_ready = {
					group_idx = (tonumber(msg.wave_group_number) or 0) + 1,
					coop_remote = true
				}
			end
		else
			s.next_wave_group_ready = nil
		end
	end
end

local function handle_hello(ev, msg, now)
	if _role ~= "host" then
		return
	end

	local peer = ev.peer
	local seat_id = _peer_seat[peer]
	local heroes = normalize_heroes(msg.heroes or msg.hero)
	local bad_hero = find_invalid_hero(heroes)

	if bad_hero then
		send_to_peer(peer, {
			type = "reject",
			reason = "invalid_hero"
		})
		schedule_reject_disconnect(peer, now)

		return
	end

	if not seat_id then
		seat_id = find_free_seat()

		if not seat_id then
			send_to_peer(peer, {
				type = "reject",
				reason = "room_full"
			})
			schedule_reject_disconnect(peer, now)

			return
		end

		_peer_seat[peer] = seat_id
	end

	local seat = _seats[seat_id]
	seat.peer = peer
	seat.connected = true
	seat.last_seen = now
	seat.nickname = (type(msg.nickname) == "string" and msg.nickname ~= "" and msg.nickname) or ("P" .. seat_id)
	seat.heroes = heroes
	seat.ready = false

	send_welcome(peer, seat_id)
	broadcast_room(peer)
end

local function handle_welcome(msg, now)
	if _role ~= "client" then
		return
	end

	_seat_id = tonumber(msg.seat_id)
	_host_last_seen = now

	if msg.room_name and msg.room_name ~= "" then
		_discovery_room_name = tostring(msg.room_name)
	end

	if msg.seats then
		deserialize_seats(msg.seats)
	end

	if _seat_id and _seats[_seat_id] then
		local seat = _seats[_seat_id]
		seat.peer = _host_peer
		seat.connected = true

		if #seat.heroes == 0 then
			seat.heroes = deep_copy(_local_heroes)
		else
			_local_heroes = deep_copy(seat.heroes)
		end
	end

	if type(msg.config) == "table" and not _locked then
		_match_cfg = deep_copy(DEFAULT_CONFIG)
		apply_config_fields(_match_cfg, msg.config)
	end

	if _state == session.STATE_CONNECTING then
		_state = session.STATE_LOBBY
	end
end

local function handle_match_start(msg, now)
	if _role ~= "client" then
		return
	end

	_host_last_seen = now

	if msg.seats then
		deserialize_seats(msg.seats)
	end

	if type(msg.config) == "table" then
		_locked_cfg = deep_copy(DEFAULT_CONFIG)
		apply_config_fields(_locked_cfg, msg.config)
		_match_cfg = deep_copy(_locked_cfg)
	end

	_locked = true
	_state = session.STATE_LOADING

	for i = 1, 3 do
		_seats[i].ready = true
	end

	session.enter_match()
end

local function mark_seat_disconnected(seat_id)
	local seat = _seats[seat_id]

	if not seat or not seat.connected then
		return
	end

	local peer = seat.peer

	seat.connected = false
	seat.ready = false
	seat.peer = nil

	if peer then
		_peer_seat[peer] = nil
	end

	_peer_summaries[seat_id] = nil
	_spectate_routes[seat_id] = nil

	for watcher, target in pairs(_spectate_routes) do
		if target == seat_id then
			_spectate_routes[watcher] = nil
			spectate.on_unsubscribe(watcher)
		end
	end

	spectate.on_unsubscribe(seat_id)
	session.notify("P" .. tostring(seat_id) .. " disconnected", 4.0)
	reroute_in_flight_after_disconnect(seat_id)

	broadcast({
		type = "peer_left",
		seat_id = seat_id
	})
	broadcast_room()
end

local function handle_disconnect(ev, now)
	if _role == "host" then
		local seat = get_seat_by_peer(ev.peer)

		if seat then
			mark_seat_disconnected(seat.seat_id)
		else
			_peer_seat[ev.peer] = nil
		end
	elseif _role == "client" and ev.peer == _host_peer then
		if _state ~= session.STATE_CONNECTING and _state ~= session.STATE_ENDED then
			handle_host_lost("host_disconnected")
		end
	end
end

local function handle_receive(ev, now)
	local msg = ev.message

	if _role == "host" then
		local seat = get_seat_by_peer(ev.peer)

		if seat then
			seat.last_seen = now
		end
	else
		if ev.peer ~= _host_peer then
			return
		end

		_host_last_seen = now
	end

	local msg_type = msg.type

	if msg_type == "hello" then
		handle_hello(ev, msg, now)
	elseif msg_type == "welcome" then
		handle_welcome(msg, now)
	elseif msg_type == "room" then
		if msg.room_name and msg.room_name ~= "" then
			_discovery_room_name = tostring(msg.room_name)
		end

		if msg.seats then
			deserialize_seats(msg.seats)
		end

		if msg.state == session.STATE_LOADING or msg.state == session.STATE_IN_GAME then
			if _state == session.STATE_LOBBY then
				_state = msg.state
			end
		end

		if type(msg.config) == "table" and not _locked then
			_match_cfg = deep_copy(DEFAULT_CONFIG)
			apply_config_fields(_match_cfg, msg.config)
		end
	elseif msg_type == "config" then
		if _role == "client" and not _locked and type(msg.config) == "table" and _state == session.STATE_LOBBY then
			_match_cfg = deep_copy(DEFAULT_CONFIG)
			apply_config_fields(_match_cfg, msg.config)
		end
	elseif msg_type == "hero" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				local heroes = normalize_heroes(msg.heroes or msg.hero)

				if not find_invalid_hero(heroes) then
					seat.heroes = heroes
					broadcast({
						type = "hero",
						seat_id = seat.seat_id,
						heroes = deep_copy(seat.heroes)
					})
					broadcast_room(ev.peer)
				end
			end
		elseif _role == "client" then
			local sid = tonumber(msg.seat_id)

			if sid and _seats[sid] then
				_seats[sid].heroes = normalize_heroes(msg.heroes or msg.hero)

				if sid == _seat_id then
					_local_heroes = deep_copy(_seats[sid].heroes)
				end
			end
		end
	elseif msg_type == "ready" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				seat.ready = msg.ready == true
				broadcast({
					type = "ready",
					seat_id = seat.seat_id,
					ready = seat.ready
				})
				broadcast_room(ev.peer)
			end
		elseif _role == "client" then
			local sid = tonumber(msg.seat_id)

			if sid and _seats[sid] then
				_seats[sid].ready = msg.ready == true
			end
		end
	elseif msg_type == "match_start" then
		handle_match_start(msg, now)
	elseif msg_type == "ping" then
		send_to_peer(ev.peer, {
			type = "pong",
			ts = msg.ts or now
		})
	elseif msg_type == "pong" then
		-- last_seen 已在上面更新
	elseif msg_type == "peer_left" then
		if _role == "client" then
			local sid = tonumber(msg.seat_id)

			if sid and _seats[sid] then
				_seats[sid].connected = false
				_seats[sid].ready = false
				_seats[sid].peer = nil
				session.notify("P" .. tostring(sid) .. " disconnected", 4.0)
			end
		end
	elseif msg_type == "speed" then
		if _role == "client" and msg.factor ~= nil then
			_speed_factor = (tonumber(msg.factor) or 1) >= 1.5 and 2 or 1
			apply_speed_to_game(_speed_factor)
		end
	elseif msg_type == "pause" then
		if _role == "client" then
			_paused = msg.paused == true
			apply_pause_to_game(_paused)
		end
	elseif msg_type == "peer_state" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				_seat_alive[seat.seat_id] = msg.alive_enemies == true
				_seat_reported[seat.seat_id] = true
			end
		end
	elseif msg_type == "match_state" then
		if _role == "client" then
			apply_match_state(msg)
		end
	elseif msg_type == "leak_forward" then
		if _role == "client" and (_seat_id == 2 or _seat_id == 3) then
			session.mark_danger(1.5)
			local store = get_game_store()

			if store then
				local ok_relay, relay = pcall(require, "coop.relay")

				if ok_relay and relay then
					relay.spawn_leaked_enemy(store, msg)
				end
			end

			session.ack_leak(msg.leak_id)
		end
	elseif msg_type == "leak_to_host" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat and seat.seat_id == 2 and msg.leak_id then
				route_host_leak(msg, 3)
			end
		end
	elseif msg_type == "leak_ack" then
		if _role == "host" and msg.leak_id then
			_in_flight_leaks[msg.leak_id] = nil
		end
	elseif msg_type == "lives_spend" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat and seat.seat_id == 3 and msg.lives ~= nil then
				local store = get_game_store()

				if store then
					store.lives = msg.lives
				end

				broadcast({
					type = "lives_sync",
					lives = msg.lives
				})
			end
		end
	elseif msg_type == "lives_sync" then
		if _role == "client" and msg.lives ~= nil then
			local store = get_game_store()

			if store then
				store.lives = msg.lives
			end
		end
	elseif msg_type == "victory" then
		if _role == "client" then
			apply_remote_victory(msg)
		end
	elseif msg_type == "test_phase" then
		if _role == "client" then
			_test_phase = msg.name
		end
	elseif msg_type == "test_phase_ack" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat and msg.name ~= nil then
				_test_phase_ack[seat.seat_id] = msg.name
			end
		end
	elseif msg_type == "bounty_batch" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				economy.host_receive_batch(seat.seat_id, msg)
			end
		end
	elseif msg_type == "bounty_credit" then
		if _role == "client" then
			economy.on_bounty_credit(msg)
		end
	elseif msg_type == "ratio_change" then
		if _role == "client" then
			economy.on_ratio_change(msg)
		end
	elseif msg_type == "gold_transfer" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				economy.host_receive_transfer(seat.seat_id, msg)
			end
		end
	elseif msg_type == "transfer_credit" then
		if _role == "client" then
			economy.on_transfer_credit(msg)
		end
	elseif msg_type == "wave_reward" then
		if _role == "client" then
			economy.on_wave_reward(msg)
		end
	elseif msg_type == "peer_summary" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat and type(msg.summary) == "table" then
				local summary = deep_copy(msg.summary)
				summary.seat_id = seat.seat_id
				_peer_summaries[seat.seat_id] = summary
			end
		end
	elseif msg_type == "summary_broadcast" then
		if _role == "client" and type(msg.list) == "table" then
			_peer_summaries = {}

			for i = 1, 3 do
				if type(msg.list[i]) == "table" then
					_peer_summaries[i] = deep_copy(msg.list[i])
				end
			end
		end
	elseif msg_type == "spectate_subscribe" or msg_type == "spectate_unsubscribe" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				route_spectate_control(msg_type, msg.target_seat, seat.seat_id)
			end
		else
			local watcher = tonumber(msg.watcher_seat)

			if watcher then
				if msg_type == "spectate_subscribe" then
					spectate.on_subscribe(watcher)
				else
					spectate.on_unsubscribe(watcher)
				end
			end
		end
	elseif msg_type == "spectate_frame" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)
			local watcher = tonumber(msg.watcher_seat)

			if watcher == 1 then
				spectate.on_frame(msg, ev.channel or net.CHANNEL_UNRELIABLE)
			elseif watcher and seat and _spectate_routes[watcher] == seat.seat_id then
				send_spectate_packet_to_seat(watcher, msg)
			end
		elseif _role == "client" then
			local watcher = tonumber(msg.watcher_seat)

			if not watcher or watcher == _seat_id then
				spectate.on_frame(msg, ev.channel or net.CHANNEL_UNRELIABLE)
			end
		end
	elseif msg_type == "reject" then
		if _role == "client" then
			_state = session.STATE_ENDED
			_ended_reason = msg.reason or "rejected"
		end
	elseif msg_type == "bye" then
		if _role == "host" then
			local seat = get_seat_by_peer(ev.peer)

			if seat then
				mark_seat_disconnected(seat.seat_id)
			end
		elseif _role == "client" then
			handle_host_lost("host_left")
		end
	end
end

local function client_send_hello()
	if _role ~= "client" or not _host_peer then
		return
	end

	send_to_peer(_host_peer, {
		type = "hello",
		protocol = PROTOCOL_VERSION,
		nickname = _local_nickname,
		heroes = deep_copy(_local_heroes)
	})
end

local function reconnect_client()
	if _role ~= "client" then
		return false
	end

	if _net then
		_net:destroy()
		_net = nil
	end

	local net_obj = net.create_client(_host_ip, _port)

	if not net_obj then
		_host_peer = nil

		return false
	end

	_net = net_obj
	_host_peer = net_obj.server_peer

	return true
end

--- 每帧/每 tick 调用：非阻塞轮询 ENet、处理心跳与断线超时
function session.update(dt)
	local now = now_ts()

	if discovery.get_mode() == "client" then
		discovery.poll()
	end

	if not _net then
		return
	end

	if _role == "host" then
		_seats[1].last_seen = now
	end

	local events = _net:poll()

	for i = 1, #events do
		local ev = events[i]

		if ev.type == "connect" then
			if _role == "client" then
				_host_peer = ev.peer
				client_send_hello()
			end
		elseif ev.type == "disconnect" then
			handle_disconnect(ev, now)
		elseif ev.type == "receive" then
			handle_receive(ev, now)
		end
	end

	if #_pending_disconnects > 0 then
		for i = #_pending_disconnects, 1, -1 do
			local item = _pending_disconnects[i]

			if now >= item.at then
				table.remove(_pending_disconnects, i)

				if _net then
					_net:disconnect_peer(item.peer)
				end
			end
		end
	end

	if _state == session.STATE_CONNECTING then
		if now - _connect_started > _connect_timeout then
			if _net then
				_net:destroy()
				_net = nil
			end

			_host_peer = nil
			_state = session.STATE_ENDED
			_ended_reason = "connect_failed"

			return
		end

		if now - _last_reconnect_attempt >= CONNECT_RETRY_INTERVAL then
			_last_reconnect_attempt = now

			if not reconnect_client() then
				_state = session.STATE_ENDED
				_ended_reason = "connect_failed"

				return
			end
		end

		return
	end

	if _state ~= session.STATE_LOBBY and _state ~= session.STATE_LOADING and _state ~= session.STATE_IN_GAME then
		return
	end

	if _role == "host" and _state == session.STATE_LOBBY then
		local connected = 0

		for i = 1, 3 do
			if _seats[i] and _seats[i].connected then
				connected = connected + 1
			end
		end

		local cfg = _match_cfg or DEFAULT_CONFIG

		discovery.host_publish({
			name = _discovery_room_name,
			host_name = _seats[1] and _seats[1].nickname or "Host",
			port = _port,
			level_idx = cfg.level_idx or 1,
			connected = connected
		}, false)
	end

	if now - _last_ping >= HEARTBEAT_INTERVAL then
		_last_ping = now

		if _role == "host" then
			broadcast({
				type = "ping",
				ts = now
			})
		elseif _host_peer then
			send_to_peer(_host_peer, {
				type = "ping",
				ts = now
			})
		end
	end

	if _role == "host" then
		for i = 2, 3 do
			local seat = _seats[i]

			if seat.connected and now - (seat.last_seen or 0) > PEER_TIMEOUT then
				_net:disconnect_peer(seat.peer)
				mark_seat_disconnected(i)
			end
		end
	else
		if _host_peer and now - _host_last_seen > PEER_TIMEOUT then
			handle_host_lost("heartbeat_timeout")
		end
	end

	if _state == session.STATE_IN_GAME then
		local delta = tonumber(dt) or 0

		spectate.update(delta)

		_summary_timer = _summary_timer + delta

		if _summary_timer >= SUMMARY_INTERVAL then
			_summary_timer = 0
			local summary = build_local_summary(get_game_store())

			if _role == "host" then
				_peer_summaries[_seat_id or 1] = summary
				broadcast({
					type = "summary_broadcast",
					list = {
						_peer_summaries[1],
						_peer_summaries[2],
						_peer_summaries[3]
					}
				})
			elseif _host_peer then
				send_to_peer(_host_peer, {
					type = "peer_summary",
					summary = summary
				})
			end
		end

		if _role == "host" then
			local expired = {}

			for id, entry in pairs(_in_flight_leaks) do
				if type(entry) == "table" and not entry.debug and entry.sent_at and now - entry.sent_at > IN_FLIGHT_TIMEOUT then
					expired[#expired + 1] = id
				end
			end

			if #expired > 0 then
				table.sort(expired)

				for _, id in ipairs(expired) do
					local entry = _in_flight_leaks[id]

					_in_flight_leaks[id] = nil

					if entry and entry.payload then
						apply_terminal_leak_to_host(entry.payload)
					end
				end
			end

			_match_state_timer = _match_state_timer + delta

			if _match_state_timer >= MATCH_STATE_INTERVAL then
				_match_state_timer = 0

				local store = get_game_store()

				if store then
					local ok_lu, LU = pcall(require, "level_utils")

					_seat_alive[1] = (ok_lu and LU and LU.has_alive_enemies(store)) and true or false
					_seat_reported[1] = true
					send_match_state(store)
				end
			end
		elseif _host_peer then
			_peer_state_timer = _peer_state_timer + delta

			if _peer_state_timer >= MATCH_STATE_INTERVAL then
				_peer_state_timer = 0

				local store = get_game_store()
				local alive = false

				if store then
					local ok_lu, LU = pcall(require, "level_utils")

					alive = (ok_lu and LU and LU.has_alive_enemies(store)) and true or false
				end

				send_to_peer(_host_peer, {
					type = "peer_state",
					alive_enemies = alive
				})
			end
		end
	end
end

function session.get_room_state()
	local connected = 0

	for i = 1, 3 do
		if _seats[i] and _seats[i].connected then
			connected = connected + 1
		end
	end

	return {
		active = _net ~= nil,
		role = _role or "",
		is_host = _role == "host",
		seat_id = _seat_id or 0,
		state = _state,
		port = _port or 0,
		host_ip = _host_ip or "",
		locked = _locked == true,
		config = deep_copy(_locked_cfg or _match_cfg or DEFAULT_CONFIG),
		seats = serialize_seats(),
		heroes = session.get_all_heroes(),
		local_heroes = session.get_local_heroes(),
		speed_factor = _speed_factor,
		paused = _paused == true,
		config_applied = _config_applied == true,
		connected_count = connected,
		ended_reason = _ended_reason or "",
		in_flight_count = session.get_in_flight_count(),
		in_flight_leaks = (function()
			local list = {}

			for id in pairs(_in_flight_leaks) do
				list[#list + 1] = id
			end

			table.sort(list)

			return list
		end)(),
		seat_alive = { _seat_alive[1] == true, _seat_alive[2] == true, _seat_alive[3] == true },
		seat_reported = { _seat_reported[1] == true, _seat_reported[2] == true, _seat_reported[3] == true },
		economy = economy.get_state(),
		spectate = spectate.get_state(),
		peer_summaries = session.get_peer_summaries(),
		local_spectate_target = _local_spectate_target or 0,
		room_name = (session.get_state() ~= "IDLE" and _discovery_room_name) or "",
		notice = _notice or "",
		notice_until = _notice_until or 0
	}
end

--- 供 HUD 展示的三席位摘要文本行
function session.get_room_summary_lines()
	local lines = {}

	for i = 1, 3 do
		local seat = _seats[i] or make_empty_seat(i)
		local hero = (seat.heroes and seat.heroes[1]) or "-"
		local role = i == 1 and "Host" or "Client"
		local mark = i == _seat_id and "*" or " "
		local status = seat.connected and (seat.ready and "ready" or "online") or "offline"

		lines[#lines + 1] = string.format("%sP%d %s [%s] %s (%s)", mark, i, seat.nickname ~= "" and seat.nickname or "-", hero, status, role)
	end

	lines[#lines + 1] = string.format("Room %s | speed %gx%s", _state, _speed_factor, _paused and " | PAUSED" or "")

	if _state == session.STATE_ENDED then
		lines[#lines + 1] = string.format("Match ended: %s", tostring(_ended_reason or "ended"))

		if _notice then
			lines[#lines + 1] = "Hint: " .. _notice
		end
	end

	if _state == session.STATE_IN_GAME then
		local store = get_game_store()

		if store then
			lines[#lines + 1] = string.format("Wave %d/%d%s", store.wave_group_number or 0, store.wave_group_total or 0, store.next_wave_group_ready and " (next ready)" or "")
		end

		local econ = economy.get_state()
		lines[#lines + 1] = string.format("Ratio: killer %d%% / allies %.1f%% each", econ.ratio_percent or 0, (econ.ratio or 0.6) and ((1 - econ.ratio) * 50) or 0)

		local summaries = session.get_peer_summaries()

		for i = 1, 3 do
			local sm = summaries[i]

			if sm then
				lines[#lines + 1] = string.format("P%d gold=%d enemies=%d%s", i, sm.gold or 0, sm.enemy_count or 0, sm.danger and " [ALERT]" or "")
			end
		end

		if _local_spectate_target then
			lines[#lines + 1] = string.format("Spectating P%d (READ-ONLY)", _local_spectate_target)
		end

		local toasts = economy.get_toasts()

		if #toasts > 0 then
			lines[#lines + 1] = "Toast: " .. toasts[#toasts]
		end
	end

	return lines
end

return session
