-- 联机协作测试命令：驱动 coop.session / coop.net 与真实关卡加载路径。
local coop = require("coop.session")
local storage = require("all.storage")
local handler = {}

local function ensure_slot()
	if not storage:load_slot(1) then
		storage:create_slot(1)
	end

	storage:set_active_slot(1)
end

local function number_equal(a, b)
	return a ~= nil and b ~= nil and math.abs(tonumber(a) - tonumber(b)) < 1e-9
end

function handler.host(harness, args)
	ensure_slot()

	local ok, err = coop.host_start({
		port = args.port,
		nickname = args.nickname,
		hero = args.hero,
		heroes = args.heroes,
		config = args.config
	})

	if not ok then
		error("coop_host failed: " .. tostring(err))
	end

	return coop.get_room_state()
end

function handler.join(harness, args)
	ensure_slot()

	local ok, err = coop.join(args.host or args.ip or "127.0.0.1", args.port, {
		nickname = args.nickname,
		hero = args.hero,
		heroes = args.heroes,
		connect_timeout = args.connect_timeout
	})

	if not ok then
		error("coop_join failed: " .. tostring(err))
	end

	return coop.get_room_state()
end

function handler.set_config(harness, args)
	local ok, err = coop.set_match_config(args.config or args)

	if not ok then
		error("coop_set_config failed: " .. tostring(err))
	end

	return coop.get_room_state()
end

function handler.set_hero(harness, args)
	local ok, err = coop.set_local_heroes(args.hero or args.heroes)

	if not ok then
		error("coop_set_hero failed: " .. tostring(err))
	end

	return coop.get_room_state()
end

function handler.start(harness, args)
	local ok, err = coop.host_begin_match()

	if not ok then
		error("coop_start failed: " .. tostring(err))
	end

	coop.enter_match()

	return coop.get_room_state()
end

function handler.status(harness, args)
	return coop.get_room_state()
end

--- 阻塞等待联机会话/对局进入指定状态（真实时间轮询并持续 pump 网络与加载）
function handler.wait(harness, args)
	local json = require("lib.json")
	local timeout_ms = tonumber(args.timeout_ms) or 30000
	local deadline = love.timer.getTime() + timeout_ms / 1000

	while true do
		harness:step_once()

		local snap = coop.get_room_state()
		local game = harness:get_game()
		local ok = true

		if args.state and snap.state ~= args.state then
			ok = false
		end

		if args.connected_count and snap.connected_count < tonumber(args.connected_count) then
			ok = false
		end

		if args.connected_count_exact and snap.connected_count ~= tonumber(args.connected_count_exact) then
			ok = false
		end

		if args.in_game and not (snap.state == "IN_GAME" and game ~= nil) then
			ok = false
		end

		if args.speed ~= nil then
			if not number_equal(snap.speed_factor, args.speed) then
				ok = false
			end

			if game and not number_equal(game.store.speed_factor, args.speed) then
				ok = false
			end
		end

		if args.paused ~= nil then
			local expected_paused = args.paused == true

			if snap.paused ~= expected_paused then
				ok = false
			end

			if game and game.store.paused ~= expected_paused then
				ok = false
			end
		end

		if ok then
			return {
				met = true,
				snapshot = snap
			}
		end

		if love.timer.getTime() >= deadline then
			error("coop_wait timeout: " .. json.encode(args) .. " last_state=" .. tostring(snap.state) .. " connected=" .. tostring(snap.connected_count))
		end

		love.timer.sleep(0.001)
	end
end

function handler.close(harness, args)
	coop.close()

	return {
		closed = true
	}
end

function handler.assert_locked(harness, args)
	local ok, err = coop.set_match_config(args.config or { enemy_count_multiplier = 2.5 })

	if ok then
		error("match config change must be rejected after lock")
	end

	return {
		locked = true,
		rejected = true,
		reason = err
	}
end

function handler.set_speed(harness, args)
	local ok, err = coop.host_set_speed(tonumber(args.factor) or 1)

	if not ok then
		error("coop_set_speed failed: " .. tostring(err))
	end

	return coop.get_room_state()
end

function handler.set_paused(harness, args)
	local ok, err = coop.host_set_paused(args.paused == true)

	if not ok then
		error("coop_set_paused failed: " .. tostring(err))
	end

	return coop.get_room_state()
end

function handler.try_invalid_hero(harness, args)
	local ok, err = coop.join(args.host or "127.0.0.1", args.port, {
		nickname = args.nickname or "BadHero",
		hero = args.hero or "hero_not_exist"
	})

	if ok then
		coop.close()
		error("invalid hero must be rejected at room layer")
	end

	if not tostring(err):find("unknown hero") then
		error("unexpected invalid hero error: " .. tostring(err))
	end

	return {
		rejected = true,
		reason = err
	}
end

function handler.press_pause_ui(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local gui = game.game_gui
	local before = game.store.paused
	local hud = gui.hud_pause

	if coop.is_host() then
		error("press_pause_ui is intended for non-host client checks")
	end

	if hud and hud.children and hud.children[1] and hud.children[1].on_click then
		hud.children[1].on_click(hud.children[1])
	end

	gui.pauseview:show()

	if game.store.paused ~= before then
		error("non-host pause UI changed local paused state")
	end

	if not gui.pauseview.hidden then
		error("non-host pause view opened")
	end

	if hud and not hud.hidden then
		error("non-host HUD pause button is not hidden")
	end

	gui.pauseview:hide()

	if game.store.paused ~= before then
		error("non-host pause UI hide changed local paused state")
	end

	return {
		pause_blocked = true,
		paused = game.store.paused,
		pauseview_hidden = gui.pauseview.hidden,
		hud_pause_hidden = hud and hud.hidden == true or false
	}
end

function handler.press_cheats(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store
	local gold, lives = store.player_gold, store.lives
	local tr = require("dove_modules.time_rewind")
	local keys = args.keys or { "f6", "f7", "t" }

	for _, key in ipairs(keys) do
		harness.director:keypressed(key, false)
		harness.director:keyreleased(key, false)
	end

	if store.player_gold ~= gold then
		error(string.format("cheat gold hotkey not blocked: %s -> %s", tostring(gold), tostring(store.player_gold)))
	end

	if store.lives ~= lives then
		error(string.format("cheat lives hotkey not blocked: %s -> %s", tostring(lives), tostring(store.lives)))
	end

	if tr.panel_open then
		error("time_rewind panel opened in co-op mode")
	end

	if store.force_next_wave then
		error("force_next_wave cheat was not blocked in co-op mode")
	end

	return {
		blocked = true,
		gold = gold,
		lives = lives
	}
end

function handler.expect(harness, args)
	local snap = coop.get_room_state()
	local util = require("dove_modules.test.util")
	local game = harness:get_game()

	if args.state and snap.state ~= args.state then
		error(string.format("coop state mismatch: got %s, expected %s", tostring(snap.state), tostring(args.state)))
	end

	if args.ended_reason and snap.ended_reason ~= args.ended_reason then
		error(string.format("ended_reason mismatch: got %s, expected %s", tostring(snap.ended_reason), tostring(args.ended_reason)))
	end

	if args.seat_id and snap.seat_id ~= tonumber(args.seat_id) then
		error(string.format("seat mismatch: got %s, expected %s", tostring(snap.seat_id), tostring(args.seat_id)))
	end

	if args.connected_count and snap.connected_count < tonumber(args.connected_count) then
		error(string.format("connected count mismatch: got %s, expected >= %s", tostring(snap.connected_count), tostring(args.connected_count)))
	end

	if args.connected_count_exact and snap.connected_count ~= tonumber(args.connected_count_exact) then
		error(string.format("connected count mismatch: got %s, expected %s", tostring(snap.connected_count), tostring(args.connected_count_exact)))
	end

	if args.hero_count and #snap.heroes ~= tonumber(args.hero_count) then
		error(string.format("hero count mismatch: got %s, expected %s", tostring(#snap.heroes), tostring(args.hero_count)))
	end

	if args.local_hero then
		local first = snap.local_heroes and snap.local_heroes[1]

		if first ~= args.local_hero then
			error(string.format("local hero mismatch: got %s, expected %s", tostring(first), tostring(args.local_hero)))
		end
	end

	if type(args.heroes) == "table" then
		local present = {}

		for _, name in ipairs(snap.heroes) do
			present[name] = true
		end

		for _, name in ipairs(args.heroes) do
			if not present[name] then
				error("missing synced hero: " .. tostring(name))
			end
		end
	end

	local cfg = snap.config or {}
	local expect_cfg = args.config or {}

	for _, key in ipairs({ "enemy_count_multiplier", "enemy_health_multiplier", "enemy_damage_multiplier", "enemy_speed_multiplier", "initial_killer_ratio" }) do
		if expect_cfg[key] ~= nil and not number_equal(cfg[key], expect_cfg[key]) then
			error(string.format("config %s mismatch: got %s, expected %s", key, tostring(cfg[key]), tostring(expect_cfg[key])))
		end
	end

	for _, key in ipairs({ "gen_id", "level_idx", "level_mode", "level_difficulty" }) do
		if expect_cfg[key] ~= nil and tostring(cfg[key]) ~= tostring(expect_cfg[key]) then
			error(string.format("config %s mismatch: got %s, expected %s", key, tostring(cfg[key]), tostring(expect_cfg[key])))
		end
	end

	if args.config_applied ~= nil then
		if (snap.config_applied == true) ~= (args.config_applied == true) then
			error("config_applied mismatch: " .. tostring(snap.config_applied))
		end

		if args.config_applied then
			local configer = require("dove_modules.configer")
			local live = configer.config()

			for _, key in ipairs({ "enemy_count_multiplier", "enemy_health_multiplier", "enemy_damage_multiplier", "enemy_speed_multiplier" }) do
				if not number_equal(live[key], cfg[key]) then
					error(string.format("configer %s not applied: got %s, expected %s", key, tostring(live[key]), tostring(cfg[key])))
				end
			end

			if not number_equal(live.enemy_gold_multiplier, 1) then
				error("enemy_gold_multiplier must stay 1, got " .. tostring(live.enemy_gold_multiplier))
			end
		end
	end

	if args.config_locked ~= nil then
		if (snap.locked == true) ~= (args.config_locked == true) then
			error("config_locked mismatch: " .. tostring(snap.locked))
		end
	end

	if type(args.heroes_templates_loaded) == "table" then
		if not game then
			error("no active game for template check")
		end

		local E = require("entity_db")

		for _, name in ipairs(args.heroes_templates_loaded) do
			if not E:get_template(name) then
				error("hero template not preloaded: " .. tostring(name))
			end
		end
	end

	if args.speed_factor ~= nil then
		if not number_equal(snap.speed_factor, args.speed_factor) then
			error(string.format("session speed mismatch: got %s, expected %s", tostring(snap.speed_factor), tostring(args.speed_factor)))
		end

		if game and not number_equal(game.store.speed_factor, args.speed_factor) then
			error(string.format("store speed mismatch: got %s, expected %s", tostring(game.store.speed_factor), tostring(args.speed_factor)))
		end
	end

	if args.paused ~= nil then
		local expected_paused = args.paused == true

		if snap.paused ~= expected_paused then
			error(string.format("session paused mismatch: got %s, expected %s", tostring(snap.paused), tostring(expected_paused)))
		end

		if game and game.store.paused ~= expected_paused then
			error(string.format("store paused mismatch: got %s, expected %s", tostring(game.store.paused), tostring(expected_paused)))
		end
	end

	if args.lives ~= nil and game and game.store.lives ~= tonumber(args.lives) then
		error(string.format("lives mismatch: got %s, expected %s", tostring(game.store.lives), tostring(args.lives)))
	end

	return {
		ok = true,
		state = snap.state,
		seat_id = snap.seat_id,
		speed_factor = snap.speed_factor,
		paused = snap.paused,
		connected_count = snap.connected_count
	}
end

return handler
