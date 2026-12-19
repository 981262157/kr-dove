-- 联机 HUD 叠层与交互：队友摘要/观战按钮、分红调节（仅 P1）、100G 转账按钮、Toast 与只读观战横幅
local ui = {}

local function get_game()
	return rawget(_G, "game")
end

local function get_session()
	local ok, session = pcall(require, "coop.session")

	if ok and session then
		return session
	end

	return nil
end

local function get_economy()
	local ok, econ = pcall(require, "coop.economy")

	if ok and econ then
		return econ
	end

	return nil
end

local function button_set(buttons, name, label, x, y, w, h, enabled, action, arg)
	buttons[#buttons + 1] = {
		name = name,
		label = label,
		x = x,
		y = y,
		w = w,
		h = h,
		enabled = enabled == true,
		action = action,
		arg = arg
	}
end

--- 返回当前可交互按钮列表（测试与点击命中共用）
function ui.get_buttons()
	local buttons = {}
	local session = get_session()
	local econ = get_economy()

	if not session or not session.is_active() or session.get_state() ~= "IN_GAME" then
		return buttons
	end

	local game = get_game()
	local store = game and game.store
	local seat = session.get_local_seat() or 1
	local width = game and game.screen_w or 1024
	local base_y = 150

	if width < 500 then
		base_y = 120
	end

	-- 观战/切视角按钮（所有席位，队友危机时警示闪烁）
	local summaries = session.get_peer_summaries()

	for target = 1, 3 do
		local alert = summaries[target] and summaries[target].danger == true
		local label = target == seat and string.format("Self P%d", target) or string.format("View P%d", target)

		if alert then
			label = label .. " !"
		end

		local sx = 8 + (target - 1) * 66
		button_set(buttons, "view_" .. target, label, sx, base_y, 62, 16, true, "view", target)
		buttons[#buttons].alert = alert
	end

	-- 100G 互转按钮（向其他两名队友）
	local tx = 8

	for target = 1, 3 do
		if target ~= seat then
			local enabled = store and type(store.player_gold) == "number" and store.player_gold >= 100
			button_set(buttons, "transfer_" .. target, string.format("Give P%d -100G", target), tx, base_y + 20, 94, 16, enabled, "transfer", target)
			tx = tx + 98
		end
	end

	-- 分红比例控件（仅 P1 房主可调，P2/P3 只读展示）
	if session.is_host() and econ then
		local x = econ.get_killer_ratio()
		local rx = 8
		local ry = base_y + 40
		button_set(buttons, "ratio_minus", "-5%", rx, ry, 44, 16, true, "ratio", math.max(0, x - 0.05))
		rx = rx + 46
		button_set(buttons, "ratio_plus", "+5%", rx, ry, 44, 16, true, "ratio", math.min(1, x + 0.05))
		rx = rx + 46
		button_set(buttons, "ratio_0", "0%", rx, ry, 40, 16, true, "ratio", 0)
		rx = rx + 42
		button_set(buttons, "ratio_50", "50%", rx, ry, 44, 16, true, "ratio", 0.5)
		rx = rx + 46
		button_set(buttons, "ratio_100", "100%", rx, ry, 48, 16, true, "ratio", 1)
	end

	return buttons
end

function ui.get_button(name)
	for _, b in ipairs(ui.get_buttons()) do
		if b.name == name then
			return b
		end
	end

	return nil
end

--- 执行按钮动作（点击与测试命令共用）
function ui.perform_button(name)
	local button = ui.get_button(name)

	if not button then
		return false, "button not found: " .. tostring(name)
	end

	if not button.enabled then
		return false, "button disabled: " .. tostring(name)
	end

	local session = get_session()
	local econ = get_economy()
	local game = get_game()
	local store = game and game.store

	if button.action == "view" then
		if not session then
			return false, "no session"
		end

		session.set_spectate_target(button.arg)

		return true, "view"
	elseif button.action == "transfer" then
		if not econ or not store then
			return false, "no economy/store"
		end

		local ok = econ.transfer_100_gold(store, button.arg)

		return ok == true, ok and "transfer" or "transfer failed"
	elseif button.action == "ratio" then
		if not econ then
			return false, "no economy"
		end

		local ok, err = econ.host_set_killer_ratio(button.arg)

		return ok == true, err or "ratio"
	end

	return false, "unknown action"
end

--- 鼠标点击命中处理；命中任何按钮返回 true（消费事件）
function ui.handle_click(x, y, button)
	if button ~= nil and button ~= 1 then
		return false
	end

	local buttons = ui.get_buttons()

	for i = 1, #buttons do
		local b = buttons[i]

		if x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then
			ui.perform_button(b.name)

			return true
		end
	end

	return false
end

local function draw_button(b)
	local G = love.graphics

	if b.alert then
		local blink = (math.floor((love and love.timer and love.timer.getTime() or 0) * 4) % 2) == 0
		G.setColor(blink and 0.75 or 0.45, 0.16, 0.12, 0.9)
	elseif b.enabled then
		G.setColor(0.12, 0.38, 0.22, 0.86)
	else
		G.setColor(0.22, 0.22, 0.22, 0.65)
	end

	G.rectangle("fill", b.x, b.y, b.w, b.h)
	G.setColor(0.85, 0.95, 0.85, 0.9)
	G.rectangle("line", b.x, b.y, b.w, b.h)

	if b.enabled then
		G.setColor(1, 1, 1, 0.95)
	else
		G.setColor(0.65, 0.65, 0.65, 0.8)
	end

	G.print(b.label, b.x + 3, b.y + 2)
end

function ui.draw(game)
	if not love or not love.graphics then
		return
	end

	local session = get_session()
	local econ = get_economy()

	if not session or not session.is_active() then
		return
	end

	local ok_spec, spectate = pcall(require, "coop.spectate")

	pcall(function()
		if ok_spec and spectate and spectate.is_spectating() then
			spectate.draw_remote(game)
		end

		local G = love.graphics

		G.push()
		G.origin()

		local lines = session.get_room_summary_lines()
		G.setColor(1, 1, 1, 0.9)

		for i = 1, #lines do
			G.print(lines[i], 8, 6 + (i - 1) * 14)
		end

		if ok_spec and spectate and spectate.is_spectating() then
			G.setColor(1, 0.85, 0.2, 0.95)
			G.print(string.format("Spectating P%d (READ-ONLY) - click View P%d to return", spectate.get_target_seat(), session.get_local_seat() or 1), 8, 6 + #lines * 14 + 2)
		end

		local buttons = ui.get_buttons()

		for i = 1, #buttons do
			draw_button(buttons[i])
		end

		if econ then
			local toasts = econ.get_toasts()

			if #toasts > 0 then
				G.setColor(1, 0.95, 0.5, 0.95)
				G.print(toasts[#toasts], 8, 6 + (#lines + 2) * 14)
			end
		end

		G.pop()
	end)
end

return ui
