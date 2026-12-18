-- 联机房间与对局会话：P1 房主、P2/P3 客户端、席位管理、开局配置锁定、英雄交换、
-- 心跳/断线检测、统一倍速与暂停同步。
local net = require("coop.net")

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
			_state = session.STATE_ENDED
			_ended_reason = "host_disconnected"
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
			_state = session.STATE_ENDED
			_ended_reason = "host_left"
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
			_state = session.STATE_ENDED
			_ended_reason = "heartbeat_timeout"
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
		ended_reason = _ended_reason or ""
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

	return lines
end

return session
