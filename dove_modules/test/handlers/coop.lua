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

local function list_enemies(store)
	local out = {}

	if not store or not store.enemies then
		return out
	end

	for _, e in pairs(store.enemies) do
		if e.enemy and not e.pending_removal and not (e.health and e.health.dead) then
			out[#out + 1] = e
		end
	end

	table.sort(out, function(a, b)
		return (a.id or 0) < (b.id or 0)
	end)

	return out
end

local function enemy_matches(e, args)
	if args.template and e.template_name ~= args.template then
		return false
	end

	if args.hp ~= nil and not number_equal(e.health and e.health.hp, args.hp) then
		return false
	end

	if args.hp_max ~= nil and not number_equal(e.health and e.health.hp_max, args.hp_max) then
		return false
	end

	if args.patched ~= nil and ((e.health and e.health.patched == true) ~= (args.patched == true)) then
		return false
	end

	if args.pi ~= nil and (e.nav_path and e.nav_path.pi) ~= tonumber(args.pi) then
		return false
	end

	if args.spi ~= nil and (e.nav_path and e.nav_path.spi) ~= tonumber(args.spi) then
		return false
	end

	if args.origin_pi ~= nil and e.coop_origin_pi ~= tonumber(args.origin_pi) then
		return false
	end

	if args.origin_spi ~= nil and e.coop_origin_spi ~= tonumber(args.origin_spi) then
		return false
	end

	if args.lives_cost ~= nil and (e.enemy and e.enemy.lives_cost) ~= tonumber(args.lives_cost) then
		return false
	end

	return true
end

local function enemy_to_info(e)
	return {
		id = e.id,
		template = e.template_name,
		hp = e.health and e.health.hp or nil,
		hp_max = e.health and e.health.hp_max or nil,
		patched = e.health and e.health.patched == true or false,
		pi = e.nav_path and e.nav_path.pi or nil,
		spi = e.nav_path and e.nav_path.spi or nil,
		ni = e.nav_path and e.nav_path.ni or nil,
		origin_pi = e.coop_origin_pi,
		origin_spi = e.coop_origin_spi,
		gold = e.enemy and e.enemy.gold or nil,
		lives_cost = e.enemy and e.enemy.lives_cost or nil
	}
end

function handler.host(harness, args)
	ensure_slot()

	local ok, err = coop.host_start({
		port = args.port,
		nickname = args.nickname,
		hero = args.hero,
		heroes = args.heroes,
		config = args.config,
		discovery_port = args.discovery_port,
		room_name = args.room_name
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

		local store = game and game.store

		if args.lives ~= nil and (not store or not number_equal(store.lives, args.lives)) then
			ok = false
		end

		if args.gold ~= nil and (not store or not number_equal(store.player_gold, args.gold)) then
			ok = false
		end

		if args.victory ~= nil then
			local expected = args.victory == true

			if not store or not store.game_outcome or ((store.game_outcome.victory == true) ~= expected) then
				ok = false
			end
		end

		if args.in_flight_count ~= nil and snap.in_flight_count ~= tonumber(args.in_flight_count) then
			ok = false
		end

		if args.wave_group_number ~= nil and (not store or (store.wave_group_number or 0) ~= tonumber(args.wave_group_number)) then
			ok = false
		end

		if args.next_wave_ready ~= nil and (not store or ((store.next_wave_group_ready ~= nil) ~= (args.next_wave_ready == true))) then
			ok = false
		end

		if args.enemy_count_zero and #list_enemies(store) ~= 0 then
			ok = false
		end

		if args.enemy_min and #list_enemies(store) < tonumber(args.enemy_min) then
			ok = false
		end

		if args.killer_ratio ~= nil then
			local econ = require("coop.economy")

			if not number_equal(econ.get_killer_ratio(), args.killer_ratio) then
				ok = false
			end
		end

		if args.ratio_seq ~= nil then
			local econ = require("coop.economy")

			if econ.get_ratio_seq() ~= tonumber(args.ratio_seq) then
				ok = false
			end
		end

		if args.toast_contains then
			local econ = require("coop.economy")
			local found = false

			for _, text in ipairs(econ.get_toasts()) do
				if tostring(text):find(tostring(args.toast_contains), 1, true) then
					found = true

					break
				end
			end

			if not found then
				ok = false
			end
		end

		if args.peer_danger_seat ~= nil then
			local idx = tonumber(args.peer_danger_seat)
			local sm = snap.peer_summaries and snap.peer_summaries[idx]

			if not (sm and sm.danger == true) then
				ok = false
			end
		end

		if args.peer_enemy_min ~= nil then
			local idx = tonumber(args.peer_seat or 1)
			local sm = snap.peer_summaries and snap.peer_summaries[idx]

			if not (sm and (sm.enemy_count or 0) >= tonumber(args.peer_enemy_min)) then
				ok = false
			end
		end

		if args.spectate_frames_received ~= nil and (snap.spectate.frames_received or 0) < tonumber(args.spectate_frames_received) then
			ok = false
		end

		if args.spectate_subscriber_count ~= nil and (snap.spectate.subscriber_count or 0) < tonumber(args.spectate_subscriber_count) then
			ok = false
		end

		if args.spectate_target ~= nil and snap.spectate.target_seat ~= tonumber(args.spectate_target) then
			ok = false
		end

		if args.spectate_remote_target ~= nil and snap.spectate.remote_target_seat ~= tonumber(args.spectate_remote_target) then
			ok = false
		end

		if args.tick_ts_min ~= nil and (not store or (store.tick_ts or 0) < tonumber(args.tick_ts_min)) then
			ok = false
		end

		if args.seats_ready ~= nil then
			local n = 0

			for i = 1, 3 do
				local seat = snap.seats and snap.seats[i]

				if seat and seat.connected and seat.ready then
					n = n + 1
				end
			end

			if n < tonumber(args.seats_ready) then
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

	if args.gold ~= nil and game and not number_equal(game.store.player_gold, args.gold) then
		error(string.format("gold mismatch: got %s, expected %s", tostring(game.store.player_gold), tostring(args.gold)))
	end

	if args.victory ~= nil then
		local expected = args.victory == true

		if not game or not game.store.game_outcome or ((game.store.game_outcome.victory == true) ~= expected) then
			error("victory mismatch: got " .. tostring(game and game.store.game_outcome and game.store.game_outcome.victory) .. ", expected " .. tostring(expected))
		end
	end

	if args.in_flight_count ~= nil and snap.in_flight_count ~= tonumber(args.in_flight_count) then
		error(string.format("in_flight_count mismatch: got %s, expected %s", tostring(snap.in_flight_count), tostring(args.in_flight_count)))
	end

	if args.enemy_count_zero and #list_enemies(game and game.store) ~= 0 then
		error("expected zero alive enemies, got " .. tostring(#list_enemies(game and game.store)))
	end

	if args.enemy_min and #list_enemies(game and game.store) < tonumber(args.enemy_min) then
		error("expected at least " .. tostring(args.enemy_min) .. " alive enemies, got " .. tostring(#list_enemies(game and game.store)))
	end

	if args.wave_group_number ~= nil and (not game or (game.store.wave_group_number or 0) ~= tonumber(args.wave_group_number)) then
		error("wave_group_number mismatch: got " .. tostring(game and game.store.wave_group_number))
	end

	if args.waves_finished ~= nil and (not game or ((game.store.waves_finished == true) ~= (args.waves_finished == true))) then
		error("waves_finished mismatch: got " .. tostring(game and game.store.waves_finished))
	end

	if args.next_wave_ready ~= nil and (not game or ((game.store.next_wave_group_ready ~= nil) ~= (args.next_wave_ready == true))) then
		error("next_wave_ready mismatch: got " .. tostring(game and game.store.next_wave_group_ready ~= nil))
	end

	if type(args.seat_alive) == "table" then
		for i = 1, 3 do
			if args.seat_alive[i] ~= nil and (snap.seat_alive[i] == true) ~= (args.seat_alive[i] == true) then
				error(string.format("seat_alive[%d] mismatch: got %s, expected %s", i, tostring(snap.seat_alive[i]), tostring(args.seat_alive[i])))
			end
		end
	end

	if type(args.seat_reported) == "table" then
		for i = 1, 3 do
			if args.seat_reported[i] ~= nil and (snap.seat_reported[i] == true) ~= (args.seat_reported[i] == true) then
				error(string.format("seat_reported[%d] mismatch: got %s, expected %s", i, tostring(snap.seat_reported[i]), tostring(args.seat_reported[i])))
			end
		end
	end

	local econ = require("coop.economy")

	if args.killer_ratio ~= nil and not number_equal(econ.get_killer_ratio(), args.killer_ratio) then
		error(string.format("killer_ratio mismatch: got %s, expected %s", tostring(econ.get_killer_ratio()), tostring(args.killer_ratio)))
	end

	if args.ratio_seq ~= nil and econ.get_ratio_seq() ~= tonumber(args.ratio_seq) then
		error(string.format("ratio_seq mismatch: got %s, expected %s", tostring(econ.get_ratio_seq()), tostring(args.ratio_seq)))
	end

	if args.toast_contains then
		local found = false

		for _, text in ipairs(econ.get_toasts()) do
			if tostring(text):find(tostring(args.toast_contains), 1, true) then
				found = true

				break
			end
		end

		if not found then
			error("toast not found: " .. tostring(args.toast_contains))
		end
	end

	if args.peer_danger_seat ~= nil then
		local idx = tonumber(args.peer_danger_seat)
		local sm = snap.peer_summaries and snap.peer_summaries[idx]

		if not (sm and sm.danger == true) then
			error("peer danger not reported for seat " .. tostring(idx))
		end
	end

	if args.peer_enemy_min ~= nil then
		local idx = tonumber(args.peer_seat or 1)
		local sm = snap.peer_summaries and snap.peer_summaries[idx]

		if not (sm and (sm.enemy_count or 0) >= tonumber(args.peer_enemy_min)) then
			error("peer enemy_count below expected for seat " .. tostring(idx))
		end
	end

	if args.ui_has_button or args.ui_no_button or args.ui_button_disabled or args.ui_button_enabled then
		local ui = require("coop.ui")
		local buttons = {}

		for _, b in ipairs(ui.get_buttons()) do
			buttons[b.name] = b
		end

		if args.ui_has_button and not buttons[args.ui_has_button] then
			error("missing UI button: " .. tostring(args.ui_has_button))
		end

		if args.ui_no_button and buttons[args.ui_no_button] then
			error("unexpected UI button: " .. tostring(args.ui_no_button))
		end

		if args.ui_button_disabled and (not buttons[args.ui_button_disabled] or buttons[args.ui_button_disabled].enabled) then
			error("UI button expected disabled: " .. tostring(args.ui_button_disabled))
		end

		if args.ui_button_enabled and (not buttons[args.ui_button_enabled] or not buttons[args.ui_button_enabled].enabled) then
			error("UI button expected enabled: " .. tostring(args.ui_button_enabled))
		end
	end

	local spec = snap.spectate or {}

	if args.spectate_target ~= nil and spec.target_seat ~= tonumber(args.spectate_target) then
		error(string.format("spectate_target mismatch: got %s, expected %s", tostring(spec.target_seat), tostring(args.spectate_target)))
	end

	if args.spectate_subscriber_count ~= nil and (spec.subscriber_count or 0) < tonumber(args.spectate_subscriber_count) then
		error("spectate subscriber_count below expected: " .. tostring(spec.subscriber_count))
	end

	if args.spectate_frames_received ~= nil and (spec.frames_received or 0) < tonumber(args.spectate_frames_received) then
		error("spectate frames_received below expected: " .. tostring(spec.frames_received))
	end

	if args.spectate_remote_target ~= nil and spec.remote_target_seat ~= tonumber(args.spectate_remote_target) then
		error(string.format("spectate_remote_target mismatch: got %s, expected %s", tostring(spec.remote_target_seat), tostring(args.spectate_remote_target)))
	end

	if args.spectate_remote_frames_min ~= nil and (spec.remote_frame_count or 0) < tonumber(args.spectate_remote_frames_min) then
		error("spectate remote_frame_count below expected: " .. tostring(spec.remote_frame_count))
	end

	if args.spectate_last_channel ~= nil and spec.last_channel ~= tonumber(args.spectate_last_channel) then
		error("spectate channel mismatch: got " .. tostring(spec.last_channel))
	end

	if args.spectate_compressed_lt_raw and not ((spec.remote_compressed_size or 0) > 0 and (spec.remote_compressed_size or 0) < (spec.remote_raw_size or 0)) then
		error(string.format("spectate compressed size not smaller than raw: compressed=%s raw=%s", tostring(spec.remote_compressed_size), tostring(spec.remote_raw_size)))
	end

	if args.spectate_has_hp_ratio and not spec.remote_has_hp_ratio then
		error("spectate remote frames missing hp_ratio")
	end

	if args.notice_contains then
		local econ = require("coop.economy")
		local found = tostring(snap.notice or ""):find(tostring(args.notice_contains), 1, true) ~= nil

		if not found then
			for _, text in ipairs(econ.get_toasts()) do
				if tostring(text):find(tostring(args.notice_contains), 1, true) then
					found = true

					break
				end
			end
		end

		if not found then
			error("notice not containing: " .. tostring(args.notice_contains) .. " (notice=" .. tostring(snap.notice) .. ")")
		end
	end

	if args.store_paused ~= nil then
		if not game or (game.store.paused == true) ~= (args.store_paused == true) then
			error("store_paused mismatch: got " .. tostring(game and game.store.paused))
		end
	end

	if args.level_boss_template then
		local boss = game and game.store and game.store.level and game.store.level.boss

		if not boss or boss.template_name ~= args.level_boss_template then
			error("level boss template mismatch: got " .. tostring(boss and boss.template_name))
		end

		if args.level_boss_lives_cost ~= nil and (not boss.enemy or boss.enemy.lives_cost ~= tonumber(args.level_boss_lives_cost)) then
			error("level boss lives_cost mismatch: got " .. tostring(boss.enemy and boss.enemy.lives_cost))
		end
	end

	if args.room_name ~= nil and tostring(snap.room_name or "") ~= tostring(args.room_name) then
		error("room_name mismatch: got " .. tostring(snap.room_name) .. ", expected " .. tostring(args.room_name))
	end

	if args.spectate_exo_frames_min ~= nil and (spec.remote_exo_frame_count or 0) < tonumber(args.spectate_exo_frames_min) then
		error("spectate exo frame count below expected: " .. tostring(spec.remote_exo_frame_count))
	end

	if args.spectate_exo_parts_min ~= nil and (spec.remote_exo_part_count or 0) < tonumber(args.spectate_exo_parts_min) then
		error("spectate exo part count below expected: " .. tostring(spec.remote_exo_part_count))
	end

	if args.miners_gold_ts ~= nil or args.miners_rush_acum ~= nil then
		if not game or not game.store or not game.store.towers or not game.store.towers[99999] then
			error("fake miners tower missing")
		end

		local td = game.store.towers[99999].tower_upgrade_persistent_data or {}

		if args.miners_gold_ts ~= nil and not number_equal(td.gold_ts, args.miners_gold_ts) then
			error("miners gold_ts mismatch: got " .. tostring(td.gold_ts))
		end

		if args.miners_rush_acum ~= nil and not number_equal(td.gold_rush_acum, args.miners_rush_acum) then
			error("miners gold_rush_acum mismatch: got " .. tostring(td.gold_rush_acum))
		end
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

--- Phase 2 测试辅助命令
function handler.test_disconnect_race(harness, args)
	local payload = {
		template_name = args.template or "enemy_bandit",
		hp = tonumber(args.hp) or 1,
		hp_max = tonumber(args.hp_max) or 50,
		origin_pi = tonumber(args.origin_pi) or 1,
		origin_spi = tonumber(args.origin_spi) or 2,
		lives_cost = tonumber(args.lives_cost) or 1
	}
	local ok, info = coop.debug_race_disconnect_and_leak(tonumber(args.seat_id) or 2, payload)

	if not ok then
		error("coop_test_disconnect_race failed: " .. tostring(info))
	end

	return {
		race_injected = true,
		peer_state = tostring(info),
		in_flight_count = coop.get_in_flight_count()
	}
end

function handler.test_barrier(harness, args)
	local name = args.name or "barrier"
	local timeout_ms = tonumber(args.timeout_ms) or 20000
	local deadline = love.timer.getTime() + timeout_ms / 1000

	if coop.is_host() then
		coop.test_broadcast_phase(name)

		while not coop.test_is_phase_acked(name) do
			harness:step_once()

			if love.timer.getTime() >= deadline then
				error("coop_test_barrier timeout (host): " .. tostring(name))
			end

			love.timer.sleep(0.001)
		end
	else
		while coop.get_test_phase() ~= name do
			harness:step_once()

			if love.timer.getTime() >= deadline then
				error("coop_test_barrier timeout (client): " .. tostring(name))
			end

			love.timer.sleep(0.001)
		end

		coop.ack_test_phase(name)
	end

	return {
		barrier = name
	}
end

function handler.test_quiet(harness, args)
	if not harness.autoplay then
		harness.autoplay = {
			auto_click = false,
			send_next_wave = false,
			force_boss = false,
			next_click_ts = 0,
			spell_id = nil,
			stats = {
				towers_built = 0,
				auto_clicks = 0,
				auto_hires = 0,
				spell_casts = 0
			}
		}
	end

	harness.autoplay.send_next_wave = false
	harness.autoplay.force_boss = false
	harness.autoplay.auto_click = false

	return {
		quiet = true
	}
end

function handler.test_dismiss_ui(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local gui = game.game_gui

	if gui and gui.notiview and not gui.notiview.hidden then
		gui.notiview.show_next = nil
		gui.notiview:hide()
		gui.notiview.hidden = true
		gui.notiview:remove_children()
	end

	if gui and gui.overlay then
		gui.overlay:hide()
	end

	if gui and gui.enable_keys then
		gui:enable_keys()
	end

	if not game.store.game_outcome then
		game.store.paused = false
	end

	return {
		dismissed = true,
		paused = game.store.paused
	}
end

function handler.test_send_wave(harness, args)
	local game = require("dove_modules.test.util").require_game(harness)
	game.store.send_next_wave = true

	return {
		send_next_wave = true
	}
end

function handler.test_stop_waves(harness, args)
	local game = require("dove_modules.test.util").require_game(harness)
	local store = game.store

	store.wave_spawn_thread = nil
	store.wave_spawn_co = nil
	store.waves_active = {}
	store.manual_wave_cos = nil
	store.send_next_wave = false
	store.force_next_wave = false
	store.waves_finished = false
	store.wave_group_number = 0
	store.next_wave_group_ready = nil

	return {
		stopped = true
	}
end

function handler.test_clear_enemies(harness, args)
	local game = require("dove_modules.test.util").require_game(harness)
	local store = game.store
	local count = 0

	for _, e in ipairs(list_enemies(store)) do
		if enemy_matches(e, args) then
			simulation:queue_remove_entity(e)
			count = count + 1
		end
	end

	if args.template == nil and args.hp == nil and args.hp_max == nil and args.pi == nil then
		store.pending_inserts = {}
	end

	return {
		removed = count
	}
end

function handler.test_spawn_enemy(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store
	local E = require("entity_db")
	local P = require("path_db")
	local template = args.template or "enemy_bandit"
	local e = E:create_entity(template)

	if not e then
		error("enemy template not found: " .. tostring(template))
	end

	local pi = tonumber(args.pi) or 1
	local spi = tonumber(args.spi) or 1
	local ni = tonumber(args.ni) or P:get_start_node(pi)

	e.nav_path.pi = pi
	e.nav_path.spi = spi
	e.nav_path.ni = ni

	if args.frozen then
		if e.motion then
			e.motion.max_speed = 0
			e.motion.real_speed = 0

			if e.motion.speed then
				e.motion.speed.x, e.motion.speed.y = 0, 0
			end
		end
	end

	local pos = P:node_pos(pi, spi, ni)

	if pos and e.pos then
		e.pos.x, e.pos.y = pos.x, pos.y
	end

	if args.hp ~= nil then
		e.health.hp = tonumber(args.hp)
	end

	if args.hp_max ~= nil then
		e.health.hp_max = tonumber(args.hp_max)
	end

	if args.hp ~= nil or args.hp_max ~= nil then
		e.health.patched = true
	end

	if args.spawn_data ~= nil then
		e.spawn_data = args.spawn_data
	end

	simulation:queue_insert_entity(e)

	return enemy_to_info(e)
end

function handler.test_move_enemies_to_goal(harness, args)
	local game = require("dove_modules.test.util").require_game(harness)
	local store = game.store
	local P = require("path_db")
	local moved = 0

	for _, e in ipairs(list_enemies(store)) do
		if e.nav_path and e.enemy and e.enemy.remove_at_goal_line ~= false and enemy_matches(e, args) then
			local pi = e.nav_path.pi
			local end_node = P.path_end_node[pi] or #P.paths[pi]
			e.nav_path.ni = end_node
			moved = moved + 1
		end
	end

	return {
		moved = moved
	}
end

function handler.test_enemy_info(harness, args)
	local game = harness:get_game()
	local store = game and game.store
	local enemies = {}

	if store then
		for _, e in ipairs(list_enemies(store)) do
			enemies[#enemies + 1] = enemy_to_info(e)
		end
	end

	local snap = coop.get_room_state()

	return {
		enemy_count = #enemies,
		enemies = enemies,
		gold = store and store.player_gold or nil,
		lives = store and store.lives or nil,
		wave_group_number = store and store.wave_group_number or nil,
		wave_group_total = store and store.wave_group_total or nil,
		waves_finished = store and store.waves_finished or nil,
		next_wave_ready = store and store.next_wave_group_ready ~= nil or false,
		victory = store and store.game_outcome and store.game_outcome.victory or nil,
		in_flight_count = snap.in_flight_count,
		in_flight_leaks = snap.in_flight_leaks,
		seat_alive = snap.seat_alive,
		seat_reported = snap.seat_reported
	}
end

function handler.test_set_lives(harness, args)
	local ok, err = coop.host_set_lives(args.n or args.lives)

	if not ok then
		error("coop_test_set_lives failed: " .. tostring(err))
	end

	return {
		lives = tonumber(args.n or args.lives)
	}
end

function handler.test_reset_outcome(harness, args)
	local game = require("dove_modules.test.util").require_game(harness)
	local store = game.store

	store.game_outcome = nil
	store.paused = false

	if args.lives ~= nil then
		store.lives = tonumber(args.lives)
	end

	if args.reset_waves then
		store.waves_finished = false

		if store.level then
			store.level.run_complete = false
		end

		store.wave_group_number = 0
		store.next_wave_group_ready = nil
	end

	return {
		reset = true
	}
end

function handler.wait_enemy(harness, args)
	local json = require("lib.json")
	local util = require("dove_modules.test.util")
	local deadline = love.timer.getTime() + (tonumber(args.timeout_ms) or 15000) / 1000

	while true do
		harness:step_once()

		local game = util.require_game(harness)
		local found = nil

		for _, e in ipairs(list_enemies(game.store)) do
			if enemy_matches(e, args) then
				found = e

				break
			end
		end

		if found then
			return {
				met = true,
				enemy = enemy_to_info(found)
			}
		end

		if love.timer.getTime() >= deadline then
			error("coop_wait_enemy timeout: " .. json.encode(args))
		end

		love.timer.sleep(0.001)
	end
end

function handler.expect_enemy(harness, args)
	local json = require("lib.json")
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local found = nil

	for _, e in ipairs(list_enemies(game.store)) do
		if enemy_matches(e, args) then
			found = e

			break
		end
	end

	if not found then
		error("coop_expect_enemy not found: " .. json.encode(args))
	end

	return {
		ok = true,
		enemy = enemy_to_info(found)
	}
end

function handler.test_victory_gate(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store

	if not coop.is_host() then
		error("victory_gate is host only")
	end

	store.game_outcome = nil
	store.waves_finished = true

	if store.level then
		store.level.run_complete = true
	end

	-- 先挂一个在途漏怪，保证等待客户端状态期间不会提前判胜
	coop.debug_add_in_flight("test:guard")

	local deadline = love.timer.getTime() + 10

	while true do
		harness:step_once()

		local snap = coop.get_room_state()
		local all_zero = snap.seat_reported[1] and snap.seat_reported[2] and snap.seat_reported[3] and not snap.seat_alive[1] and not snap.seat_alive[2] and not snap.seat_alive[3]

		if all_zero then
			break
		end

		if love.timer.getTime() >= deadline then
			error("victory_gate timeout waiting for seat reports")
		end

		love.timer.sleep(0.001)
	end

	if store.game_outcome ~= nil then
		error("victory declared while leak in flight")
	end

	local pump_until = love.timer.getTime() + 0.35

	while love.timer.getTime() < pump_until do
		harness:step_once()
		love.timer.sleep(0.001)
	end

	if store.game_outcome ~= nil then
		error("victory declared while leak in flight (after pump)")
	end

	coop.debug_remove_in_flight("test:guard")

	local deadline2 = love.timer.getTime() + 5

	while not (store.game_outcome and store.game_outcome.victory == true) do
		harness:step_once()

		if love.timer.getTime() >= deadline2 then
			error("victory not declared after in-flight leaks cleared")
		end

		love.timer.sleep(0.001)
	end

	return {
		in_flight_blocked = true,
		victory = true
	}
end

function handler.economy_info(harness, args)
	local game = harness:get_game()
	local store = game and game.store
	local econ = require("coop.economy")
	local ui = require("coop.ui")
	local buttons = {}

	for _, b in ipairs(ui.get_buttons()) do
		buttons[#buttons + 1] = {
			name = b.name,
			label = b.label,
			enabled = b.enabled
		}
	end

	return {
		economy = econ.get_state(),
		gold = store and store.player_gold or nil,
		lives = store and store.lives or nil,
		buttons = buttons
	}
end

function handler.set_ratio(harness, args)
	local econ = require("coop.economy")
	local ok, err = econ.host_set_killer_ratio(tonumber(args.x))

	return {
		ok = ok == true,
		err = err or nil,
		economy = econ.get_state()
	}
end

function handler.assert_ratio_denied(harness, args)
	local econ = require("coop.economy")
	local ok, err = econ.host_set_killer_ratio(tonumber(args.x) or 0.9)

	if ok then
		error("non-host ratio change must be rejected")
	end

	return {
		ratio_denied = true,
		reason = err or "denied"
	}
end

function handler.kill_enemies(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local killed = {}
	local golds = 0

	for _, e in ipairs(list_enemies(game.store)) do
		if enemy_matches(e, args) then
			e.health.hp = 0
			killed[#killed + 1] = e.id
			golds = golds + (e.enemy and e.enemy.gold or 0)
		end
	end

	return {
		killed = #killed,
		ids = killed,
		total_gold = golds
	}
end

function handler.ui_buttons(harness, args)
	local ui = require("coop.ui")
	local out = {}

	for _, b in ipairs(ui.get_buttons()) do
		out[#out + 1] = {
			name = b.name,
			label = b.label,
			enabled = b.enabled,
			x = b.x,
			y = b.y,
			w = b.w,
			h = b.h
		}
	end

	return {
		buttons = out
	}
end

function handler.ui_click(harness, args)
	local ui = require("coop.ui")
	local ok, info = ui.perform_button(args.name)

	if not ok then
		return {
			clicked = false,
			reason = info
		}
	end

	return {
		clicked = true,
		action = info
	}
end

function handler.seed_miners(harness, args)
	local util = require("dove_modules.test.util")
	local store = util.require_game(harness).store

	store.towers = store.towers or {}
	store.towers[99999] = {
		template_name = "tower_miners",
		tower_upgrade_persistent_data = {
			gold_ts = tonumber(args.gold_ts) or 100,
			gold_rush_acum = tonumber(args.gold_rush_acum) or 0
		}
	}

	local td = store.towers[99999].tower_upgrade_persistent_data

	return {
		gold_ts = td.gold_ts,
		gold_rush_acum = td.gold_rush_acum
	}
end

function handler.early_wave_reward(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store
	local W = require("all.wave_utils")
	local remaining = tonumber(args.remaining_secs) or 10

	W.next_wave_reward(store, {
		group_idx = 2,
		interval = 0
	}, remaining)

	return {
		reward = store.early_wave_reward,
		remaining_secs = remaining,
		gold = store.player_gold
	}
end

function handler.transfer_spam(harness, args)
	local util = require("dove_modules.test.util")
	local store = util.require_game(harness).store
	local econ = require("coop.economy")
	local target = tonumber(args.target or args.target_seat) or 2
	local first = econ.transfer_100_gold(store, target)
	local second = econ.transfer_100_gold(store, target)

	return {
		first = first == true,
		second = second == true,
		gold = store.player_gold
	}
end

function handler.duplicate_credit(harness, args)
	local util = require("dove_modules.test.util")
	local util_game = util.require_game(harness)
	local coop = require("coop.session")

	if not coop.is_host() then
		error("coop_test_duplicate_credit is host only")
	end

	local target = tonumber(args.target_seat or 2)
	local msg = {
		tx_id = args.tx_id or ("dup:" .. tostring(os.time())),
		from_seat = tonumber(args.from_seat or 1),
		amount = tonumber(args.amount or 100)
	}

	for _ = 1, tonumber(args.times) or 2 do
		coop.send_transfer_credit(target, msg)
	end

	return {
		sent = tonumber(args.times) or 2,
		tx_id = msg.tx_id,
		gold = util_game.store.player_gold
	}
end

function handler.spectate_set(harness, args)
	local coop = require("coop.session")
	local target = args.target_seat

	if target == nil then
		target = args.target
	end

	if target == "self" or target == 0 then
		target = nil
	end

	local ok = coop.set_spectate_target(target)

	return {
		ok = ok == true,
		spectate = coop.get_room_state().spectate
	}
end

function handler.spectate_info(harness, args)
	local coop = require("coop.session")
	local snap = coop.get_room_state()
	local game = harness:get_game()
	local store = game and game.store
	local spec = require("coop.spectate")

	return {
		spectate = spec.get_state(),
		economy = snap.economy,
		peer_summaries = snap.peer_summaries,
		local_spectate_target = snap.local_spectate_target,
		read_only = spec.is_spectating(),
		tick_ts = store and store.tick_ts or nil,
		paused = store and store.paused or nil,
		gold = store and store.player_gold or nil,
		enemies = store and #list_enemies(store) or 0,
		target_seat = coop.get_local_seat()
	}
end

function handler.test_readonly_attempt(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local gui = game.game_gui
	local store = game.store

	if not require("coop.spectate").is_spectating() then
		error("readonly test requires spectating")
	end

	local before_mode = gui.mode
	local before_sel = gui.selected_entity
	local before_gold = store.player_gold
	local before_paused = store.paused
	local towers_before = 0

	for _, e in pairs(store.entities) do
		if e.tower then
			towers_before = towers_before + 1
		end
	end

	-- 经由真实 game 分发与直接调用 GUI 两条路径尝试操作
	harness.director:keypressed("1", false)
	harness.director:keypressed("w", false)
	harness.director:mousepressed(240, 60, 1)
	harness.director:mousereleased(240, 60, 1)
	gui:keypressed("1", false)
	gui:keypressed("w", false)
	gui:mousepressed(240, 60, 1)
	gui:mousereleased(240, 60, 1)

	local towers_after = 0

	for _, e in pairs(store.entities) do
		if e.tower then
			towers_after = towers_after + 1
		end
	end

	if gui.mode ~= before_mode or gui.selected_entity ~= before_sel or store.player_gold ~= before_gold or store.paused ~= before_paused or towers_after ~= towers_before then
		error("read-only spectate input was not fully blocked")
	end

	return {
		readonly_blocked = true,
		mode = before_mode,
		selected = before_sel ~= nil,
		gold = store.player_gold,
		paused = store.paused
	}
end

function handler.test_spectate_advance(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store
	local before = store.tick_ts or 0
	local ticks = tonumber(args.ticks) or 60

	for _ = 1, ticks do
		harness:step_once()
	end

	local after = store.tick_ts or 0

	if after <= before then
		error("local simulation did not advance while spectating")
	end

	if store.paused then
		error("local store paused while spectating")
	end

	return {
		advanced = true,
		tick_before = before,
		tick_after = after,
		paused = store.paused
	}
end

function handler.test_spectate_render_checks(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local spec = require("coop.spectate")

	if not spec.is_spectating() then
		error("spectate render checks require spectating")
	end

	local plan = game:get_coop_draw_plan()
	local z_objects = rawget(_G, "Z_OBJECTS") or 3000
	local z_gui = rawget(_G, "Z_GUI") or 4000

	if not plan.spectating or plan.base_max_z ~= z_objects or plan.skip_local_dynamic ~= true or plan.draw_local_numbers ~= false or plan.draw_remote ~= true or plan.gui_min_z ~= Z_SCREEN_FIXED or plan.gui_max_z ~= z_gui - 1 then
		error("spectate draw layer plan mismatch")
	end

	-- 验证分层：z<Z_SCREEN_FIXED 的本地动态帧被跳过，GUI 层从 Z_SCREEN_FIXED 起继续绘制
	local frames = {
		{ z = 900 },
		{ z = 1000 },
		{ z = z_objects },
		{ z = 3500 },
		{ z = Z_SCREEN_FIXED },
		{ z = z_gui }
	}
	local advanced = spec.advance_last_idx_past(frames, 1, 2, Z_SCREEN_FIXED, #frames)

	if advanced ~= 4 then
		error("advance_last_idx_past expected 4, got " .. tostring(advanced))
	end

	-- 血条帧宽度直接取 render 已计算的 scale.x（hp/hp_max * bar_width），不可重复乘 bar_width/hp_ratio
	local bar = {
		bar = true,
		pos = { 10, 20 },
		offset = { 2, 3 },
		scale = { 137, 4 },
		bar_width = 30,
		hp_ratio = 0.5,
		color = { 255, 0, 0 },
		alpha = 255
	}
	local bp = spec.get_bar_draw_params(bar)

	if bp.w ~= 137 then
		error("bar width must equal f.scale[1]=137, got " .. tostring(bp.w))
	end

	if bp.h ~= 4 then
		error("bar height must equal f.scale[2]=4, got " .. tostring(bp.h))
	end

	if bp.x ~= 12 or bp.y ~= ((rawget(_G, "REF_H") or 768) - 23) then
		error("bar position mismatch")
	end

	return {
		layering_verified = true,
		bar_params_ok = true,
		bar_width = bp.w,
		bar_height = bp.h,
		advanced_idx = advanced
	}
end

function handler.test_spectate_stream_check(harness, args)
	local spec = require("coop.spectate")
	local seconds = tonumber(args.seconds) or 1
	local ticks = math.floor(seconds / TICK_LENGTH + 0.5)
	local before = spec.get_state().frames_sent

	for _ = 1, ticks do
		harness:step_once()
	end

	local after = spec.get_state().frames_sent
	local sent = after - before
	local rate = sent / (ticks * TICK_LENGTH)

	if rate < 15 or rate > 22 then
		error(string.format("spectate stream rate out of range: %.2f Hz (sent=%d ticks=%d)", rate, sent, ticks))
	end

	return {
		stream_rate = rate,
		frames_sent = sent,
		seconds = ticks * TICK_LENGTH
	}
end

function handler.discovery_start(harness, args)
	local coop = require("coop.session")
	local ok, err = coop.start_discovery(args.port)

	if not ok then
		error("coop_discovery_start failed: " .. tostring(err))
	end

	return {
		started = true,
		port = tonumber(args.port) or 22124
	}
end

function handler.discovery_wait(harness, args)
	local coop = require("coop.session")
	local json = require("lib.json")
	local timeout_ms = tonumber(args.timeout_ms) or 15000
	local deadline = love.timer.getTime() + timeout_ms / 1000

	while true do
		harness:step_once()
		local rooms = coop.get_discovered_rooms()

		if #rooms > 0 then
			return {
				met = true,
				rooms = rooms
			}
		end

		if love.timer.getTime() >= deadline then
			error("coop_discovery_wait timeout: " .. json.encode(args))
		end

		love.timer.sleep(0.005)
	end
end

function handler.join_discovered(harness, args)
	ensure_slot()
	local coop = require("coop.session")
	local rooms = coop.get_discovered_rooms()

	if #rooms == 0 then
		error("no discovered rooms to join")
	end

	local chosen = nil
	local prefer_port = tonumber(args.room_port or args.host_port)

	for _, room in ipairs(rooms) do
		if not prefer_port or tonumber(room.port) == prefer_port then
			chosen = room

			break
		end
	end

	if not chosen then
		error("discovered room not found for port " .. tostring(prefer_port))
	end

	local ok, err = coop.join(chosen.ip, chosen.port, {
		nickname = args.nickname,
		hero = args.hero,
		heroes = args.heroes
	})

	if not ok then
		error("coop_join_discovered failed: " .. tostring(err))
	end

	return {
		joined = true,
		ip = chosen.ip,
		port = chosen.port,
		room = chosen,
		state = coop.get_room_state()
	}
end

function handler.death_spawn_origin(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store
	local template = args.template or "enemy_orc_rider"
	local parent = nil

	for _, e in ipairs(list_enemies(store)) do
		if e.template_name == template then
			parent = e

			break
		end
	end

	if not parent then
		error("death spawn parent not found: " .. tostring(template))
	end

	local SU = require("all.script_utils")
	SU.do_death_spawns(store, parent)

	return {
		spawned = true,
		parent_id = parent.id,
		parent_origin_pi = parent.coop_origin_pi,
		parent_origin_spi = parent.coop_origin_spi,
		child_template = parent.death_spawns and parent.death_spawns.name or nil
	}
end

function handler.host_announce_leave(harness, args)
	local coop = require("coop.session")
	coop.host_announce_leave()

	return {
		announced = true
	}
end

--- 真实硬杀窗口回归：等待外部标记文件时不 pump 网络，随后直接在同进程仿真 tick 触发漏怪
function handler.wait_file_window_leak(harness, args)
	local util = require("dove_modules.test.util")
	local game = util.require_game(harness)
	local store = game.store
	local coop = require("coop.session")
	local relay = require("coop.relay")
	local E = require("entity_db")
	local P = require("path_db")
	local file_path = args.file

	if not file_path then
		error("wait_file_window_leak requires file")
	end

	local deadline = love.timer.getTime() + (tonumber(args.timeout_ms) or 15000) / 1000

	while true do
		local f = io.open(file_path, "rb")

		if f then
			f:close()

			break
		end

		if love.timer.getTime() >= deadline then
			error("wait_file_window_leak marker timeout: " .. tostring(file_path))
		end

		love.timer.sleep(0.002)
	end

	-- 此时对端进程已被硬杀，但本端尚未 service ENet（session.update 未被调用）
	local template = args.template or "enemy_bandit"
	local e = E:create_entity(template)

	if not e then
		error("template not found: " .. tostring(template))
	end

	local pi = tonumber(args.pi) or 1
	local spi = tonumber(args.spi) or 1
	local end_node = P.path_end_node[pi] or #P.paths[pi]

	e.nav_path.pi = pi
	e.nav_path.spi = spi
	e.nav_path.ni = math.max(1, end_node - 1)
	relay.attach_origin_path(e, pi, spi)

	local pos = P:node_pos(pi, spi, e.nav_path.ni)

	if pos and e.pos then
		e.pos.x, e.pos.y = pos.x, pos.y
	end

	e.health.hp_max = tonumber(args.hp_max) or 50
	e.health.hp = tonumber(args.hp) or 1
	e.health.patched = true

	store.paused = false
	simulation:queue_insert_entity(e)
	-- 第一次仅完成实体插入（main_script.insert 需要合法的下一节点）
	simulation:update(TICK_LENGTH)
	-- 第二次直接把节点推到终点后，直接在同进程 simulation tick 触发漏怪（期间不 pump 网络）
	e.nav_path.ni = end_node + 10
	simulation:update(TICK_LENGTH)

	local snap = coop.get_room_state()

	return {
		window_leak_injected = true,
		in_flight_count = snap.in_flight_count,
		leak_id = snap.in_flight_leaks and snap.in_flight_leaks[1] or nil,
		connected_count = snap.connected_count,
		template = template
	}
end

function handler.lobby_open(harness, args)
	ensure_slot()
	local lobby = require("coop.lobby_ui")
	local view = lobby.open()

	return {
		open = view.open,
		page = view.page,
		fields = view.fields,
		window = view.window
	}
end

function handler.lobby_close(harness, args)
	local lobby = require("coop.lobby_ui")
	lobby.close_lobby()

	return {
		closed = true
	}
end

function handler.lobby_set(harness, args)
	local lobby = require("coop.lobby_ui")
	local fields = args.fields or args

	for k, v in pairs(fields) do
		if k ~= "fields" and k ~= "cmd" and k ~= "id" and k ~= "args" then
			lobby.set_field(k, v)
		end
	end

	return lobby.get_view_model().fields
end

function handler.lobby_click(harness, args)
	local lobby = require("coop.lobby_ui")

	if not args.name then
		error("coop_lobby_click requires name")
	end

	local res = lobby.click_button(args.name)
	local view = lobby.get_view_model()

	return {
		ok = res.ok == true,
		error = res.error,
		action = args.name,
		page = view.page,
		state = view.state,
		active = view.active,
		room_name = view.room_name,
		hero = view.fields.hero,
		config = view.room and view.room.config or nil,
		seats = view.room and view.room.seats or nil,
		rooms = view.rooms
	}
end

function handler.lobby_info(harness, args)
	local lobby = require("coop.lobby_ui")
	local session = require("coop.session")

	if not session.is_active() then
		lobby.refresh_rooms()
	end

	return lobby.get_view_model()
end

function handler.lobby_wait_room(harness, args)
	local lobby = require("coop.lobby_ui")
	local session = require("coop.session")
	local json = require("lib.json")
	local timeout_ms = tonumber(args.timeout_ms) or 15000
	local deadline = love.timer.getTime() + timeout_ms / 1000
	local want_port = tonumber(args.room_port or args.port)
	local want_name = args.room_name

	while true do
		harness:step_once()
		lobby.refresh_rooms()
		local view = lobby.get_view_model()
		local rooms = view.rooms or {}

		for _, room in ipairs(rooms) do
			if (not want_port or tonumber(room.port) == want_port) and (not want_name or tostring(room.name) == tostring(want_name)) then
				if args.require_physical then
					local disc = require("coop.discovery")
					local rank = disc.rank_ipv4(room.ip)

					if rank < 20 then
						error("discovered room ip is virtual/loopback: " .. tostring(room.ip) .. " rank=" .. tostring(rank))
					end
				end

				return {
					met = true,
					room = room,
					rooms = rooms
				}
			end
		end

		if love.timer.getTime() >= deadline then
			error("coop_lobby_wait_room timeout: " .. json.encode(args) .. " rooms=" .. tostring(#rooms))
		end

		love.timer.sleep(0.005)
	end
end

function handler.lobby_expect(harness, args)
	local lobby = require("coop.lobby_ui")
	local view = lobby.get_view_model()

	if args.open ~= nil and view.open ~= (args.open == true) then
		error("lobby open mismatch: got " .. tostring(view.open))
	end

	if args.page and view.page ~= args.page then
		error("lobby page mismatch: got " .. tostring(view.page) .. ", expected " .. tostring(args.page))
	end

	if args.state and view.state ~= args.state then
		error("lobby state mismatch: got " .. tostring(view.state) .. ", expected " .. tostring(args.state))
	end

	if args.active ~= nil and view.active ~= (args.active == true) then
		error("lobby active mismatch: got " .. tostring(view.active))
	end

	if args.room_name and tostring(view.room_name or "") ~= tostring(args.room_name) then
		error("lobby room_name mismatch: got " .. tostring(view.room_name) .. ", expected " .. tostring(args.room_name))
	end

	if args.no_error and (view.error and view.error ~= "") then
		error("lobby error present: " .. tostring(view.error))
	end

	if type(args.fields) == "table" then
		for k, v in pairs(args.fields) do
			if tostring(view.fields[k]) ~= tostring(v) then
				error(string.format("lobby field %s mismatch: got %s expected %s", k, tostring(view.fields[k]), tostring(v)))
			end
		end
	end

	if type(args.config) == "table" then
		local cfg = view.room and view.room.config or {}

		for k, v in pairs(args.config) do
			if tostring(cfg[k]) ~= tostring(v) then
				error(string.format("lobby config %s mismatch: got %s expected %s", k, tostring(cfg[k]), tostring(v)))
			end
		end
	end

	if args.seats_connected ~= nil then
		local n = 0

		for _, s in ipairs((view.room and view.room.seats) or {}) do
			if s.connected then
				n = n + 1
			end
		end

		if n < tonumber(args.seats_connected) then
			error("lobby connected seats below expected: " .. tostring(n))
		end
	end

	if args.seats_ready ~= nil then
		local n = 0

		for _, s in ipairs((view.room and view.room.seats) or {}) do
			if s.connected and s.ready then
				n = n + 1
			end
		end

		if n < tonumber(args.seats_ready) then
			error("lobby ready seats below expected: " .. tostring(n))
		end
	end

	if args.rooms_min ~= nil and #(view.rooms or {}) < tonumber(args.rooms_min) then
		error("lobby rooms below expected: " .. tostring(#(view.rooms or {})))
	end

	local btn_map = {}

	for _, b in ipairs(view.buttons or {}) do
		btn_map[b.name] = b
	end

	if args.has_button and not btn_map[args.has_button] then
		error("lobby missing button: " .. tostring(args.has_button))
	end

	if args.button_enabled and (not btn_map[args.button_enabled] or not btn_map[args.button_enabled].enabled) then
		error("lobby button not enabled: " .. tostring(args.button_enabled))
	end

	return {
		ok = true,
		page = view.page,
		state = view.state,
		room_name = view.room_name,
		fields = view.fields,
		rooms = view.rooms and #view.rooms or 0
	}
end

return handler
