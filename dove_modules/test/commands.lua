-- 命令名 -> 实际调用的唯一映射表。
-- 新增测试只需要在这里加一行，不再去 main/director/game 里加 flag 分支。
local session = require("dove_modules.test.handlers.session")
local screen = require("dove_modules.test.handlers.screen")
local game = require("dove_modules.test.handlers.game")
local input = require("dove_modules.test.handlers.input")
local plugin = require("dove_modules.test.handlers.plugin")
local autoplay = require("dove_modules.test.handlers.autoplay")
local coop = require("dove_modules.test.handlers.coop")
local commands = {
	map = {
		-- 会话 / 时间
		ping = session.ping,
		status = session.status,
		snapshot = session.status,
		quit = session.quit,
		tick = session.tick,
		run_until = session.run_until,
		wait = session.wait,
		set_render = session.set_render,
		log_errors = session.log_errors,
		clear_log_errors = session.clear_log_errors,
		assert = session["assert"],
		assert_no_log_errors = session.assert_no_log_errors,
		-- 场景
		open_map = screen.open_map,
		open_level = screen.open_level,
		open_screen = screen.open_screen,
		back_to_map = screen.back_to_map,
		select_generation = screen.select_generation,
		snapshot_map = screen.snapshot_map,
		-- 地图界面语义命令
		click_upgrade_button = screen.click_upgrade_button,
		click_encyclopedia_button = screen.click_encyclopedia_button,
		click_hero_room_button = screen.click_hero_room_button,
		click_change_generation_button = screen.click_change_generation_button,
		click_spell_button = screen.click_spell_button,
		close_view = screen.close_view,
		click_map_flag = screen.click_map_flag,
		click_level = screen.click_level,
		-- 局内语义命令
		configure = game.configure,
		click_next_wave = game.click_next_wave,
		force_next_wave = game.force_next_wave,
		set_lives = game.set_lives,
		set_gold = game.set_gold,
		set_speed = game.set_speed,
		build_tower = game.build_tower,
		build_all_towers = game.build_all_towers,
		upgrade_tower = game.upgrade_tower,
		click_tower = function(harness, args)
			return harness:click_tower(args)
		end,
		sell_tower = game.sell_tower,
		get_tower_holders = game.get_tower_holders,
		get_entities = game.get_entities,
		cast_spell = game.cast_spell,
		autoplay_start = game.autoplay_start,
		autoplay_stop = game.autoplay_stop,
		set_auto_click = game.set_auto_click,
		set_force_boss = game.set_force_boss,
		report = game.report,
		-- autoplay 细粒度命令
		click_world_objects = function(harness)
			autoplay.run_clicks(harness)

			return {
				ok = true
			}
		end,
		force_boss_phases = function(harness)
			autoplay.force_boss_phases(harness)

			return {
				ok = true
			}
		end,
		-- 原始输入
		click_at = input.click_at,
		mouse_down = input.mouse_down,
		mouse_up = input.mouse_up,
		mouse_move = input.mouse_move,
		key = input.key,
		key_down = input.key_down,
		key_up = input.key_up,
		text = input.text,
		wheel = input.wheel,
		-- 插件验收
		plugins_load_all = plugin.plugins_load_all,
		plugin_load = plugin.plugin_load,
		plugin_level_test = plugin.plugin_level_test,
		open_custom_level = plugin.open_custom_level,
		-- 联机协作
		coop_host = coop.host,
		coop_join = coop.join,
		coop_set_config = coop.set_config,
		coop_set_hero = coop.set_hero,
		coop_start = coop.start,
		coop_status = coop.status,
		coop_wait = coop.wait,
		coop_close = coop.close,
		coop_set_speed = coop.set_speed,
		coop_assert_locked = coop.assert_locked,
		coop_try_invalid_hero = coop.try_invalid_hero,
		coop_press_pause_ui = coop.press_pause_ui,
		coop_test_barrier = coop.test_barrier,
		coop_test_disconnect_race = coop.test_disconnect_race,
		coop_test_quiet = coop.test_quiet,
		coop_test_send_wave = coop.test_send_wave,
		coop_test_dismiss_ui = coop.test_dismiss_ui,
		coop_test_stop_waves = coop.test_stop_waves,
		coop_test_clear_enemies = coop.test_clear_enemies,
		coop_test_spawn_enemy = coop.test_spawn_enemy,
		coop_test_move_enemies_to_goal = coop.test_move_enemies_to_goal,
		coop_test_enemy_info = coop.test_enemy_info,
		coop_test_set_lives = coop.test_set_lives,
		coop_test_reset_outcome = coop.test_reset_outcome,
		coop_test_victory_gate = coop.test_victory_gate,
		coop_wait_enemy = coop.wait_enemy,
		coop_expect_enemy = coop.expect_enemy,
		coop_economy_info = coop.economy_info,
		coop_set_ratio = coop.set_ratio,
		coop_assert_ratio_denied = coop.assert_ratio_denied,
		coop_kill_enemies = coop.kill_enemies,
		coop_ui_buttons = coop.ui_buttons,
		coop_ui_click = coop.ui_click,
		coop_test_seed_miners = coop.seed_miners,
		coop_test_early_wave_reward = coop.early_wave_reward,
		coop_test_transfer_spam = coop.transfer_spam,
		coop_test_duplicate_credit = coop.duplicate_credit,
		coop_spectate_set = coop.spectate_set,
		coop_spectate_info = coop.spectate_info,
		coop_test_readonly_attempt = coop.test_readonly_attempt,
		coop_test_spectate_advance = coop.test_spectate_advance,
		coop_test_spectate_stream_check = coop.test_spectate_stream_check,
		coop_test_spectate_render_checks = coop.test_spectate_render_checks,
		coop_discovery_start = coop.discovery_start,
		coop_discovery_wait = coop.discovery_wait,
		coop_join_discovered = coop.join_discovered,
		coop_test_death_spawn_origin = coop.death_spawn_origin,
		coop_host_announce_leave = coop.host_announce_leave,
		coop_test_wait_file_window_leak = coop.wait_file_window_leak,
		coop_lobby_open = coop.lobby_open,
		coop_lobby_close = coop.lobby_close,
		coop_lobby_set = coop.lobby_set,
		coop_lobby_click = coop.lobby_click,
		coop_lobby_info = coop.lobby_info,
		coop_lobby_wait_room = coop.lobby_wait_room,
		coop_lobby_expect = coop.lobby_expect,
		coop_set_paused = coop.set_paused,
		coop_press_cheats = coop.press_cheats,
		coop_expect = coop.expect
	}
}

return commands
