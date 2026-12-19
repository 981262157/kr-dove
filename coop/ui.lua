-- 联机 HUD 叠层与交互：队友摘要/观战按钮、分红调节（仅 P1）、100G 转账按钮、Toast 与只读观战横幅
-- 布局与绘制/点击共用同一份动态几何（以 font:getHeight() 为基准），保证行距大于字号且无重叠/越界
local ui = {}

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

local function get_hud_metrics()
	local fh = 14
	local measure = function(s)
		return math.ceil(utf8_len(tostring(s or "")) * fh * 0.56)
	end

	if love and love.graphics and love.graphics.getFont then
		local ok, font = pcall(love.graphics.getFont)

		if ok and font and font.getHeight then
			fh = font:getHeight()

			if font.getWidth then
				measure = function(s)
					return font:getWidth(tostring(s or ""))
				end
			end
		end
	end

	local win_w, win_h = 1024, 768

	if love and love.graphics and love.graphics.getDimensions then
		local ok, w, h = pcall(love.graphics.getDimensions)

		if ok and w and h and w > 0 and h > 0 then
			win_w, win_h = w, h
		end
	end

	local game = get_game()

	if game and game.screen_w and game.screen_w > 0 then
		win_w = game.screen_w
	end

	if game and game.screen_h and game.screen_h > 0 then
		win_h = game.screen_h
	end

	return fh, measure, win_w, win_h
end

--- 纯布局构建：输入汇总文本、横幅、Toast 与按钮组，返回统一几何
function ui.build_layout(input)
	input = input or {}
	local fh = math.max(8, tonumber(input.font_h) or 14)
	local measure = input.measure or function(s)
		return utf8_len(tostring(s or "")) * fh * 0.56
	end
	local win_w = math.max(320, tonumber(input.win_w) or 1024)
	local win_h = math.max(240, tonumber(input.win_h) or 768)
	local pad = math.max(4, math.ceil(fh * 0.45))
	local line_h = math.ceil(fh * 1.6)
	local btn_h = math.ceil(fh * 1.88)
	local row_gap = math.max(2, math.ceil(fh * 0.35))
	local btn_gap = math.max(3, math.ceil(fh * 0.45))
	local max_text_w = math.max(1, win_w - pad * 2)
	local texts = {}
	local buttons = {}
	local cursor_y = pad

	local function center_y(y)
		return math.floor(y + (btn_h - fh) / 2)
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
			owner = opts.owner,
			owner_type = opts.owner_type,
			disabled = opts.disabled == true
		}
		texts[#texts + 1] = rec

		return rec
	end

	local function add_line(kind, text)
		add_text(kind, text, pad, cursor_y, max_text_w)
		cursor_y = cursor_y + line_h
	end

	local lines = input.lines or {}

	for i = 1, #lines do
		add_line("summary", lines[i])
	end

	if input.spectating_text and input.spectating_text ~= "" then
		add_line("banner", input.spectating_text)
	end

	if input.toast and input.toast ~= "" then
		add_line("toast", input.toast)
	end

	local function place_group(defs)
		if not defs or #defs == 0 then
			return
		end

		local cx = pad
		local row_y = cursor_y
		local has_item = false

		for i = 1, #defs do
			local d = defs[i]
			local label = tostring(d.label or "")
			local fit = fit_text(measure, label, math.max(1, max_text_w - pad * 2))
			local bw = math.ceil(measure(fit) + pad * 2)
			local max_bw = math.max(1, win_w - pad * 2)
			bw = math.min(math.max(bw, math.min(btn_h, max_bw)), max_bw)

			if has_item and cx + bw > win_w - pad then
				cx = pad
				row_y = row_y + btn_h + row_gap
			end

			local btn = {
				name = d.name,
				label = label,
				x = math.floor(cx),
				y = math.floor(row_y),
				w = math.floor(bw),
				h = btn_h,
				enabled = d.enabled == true,
				action = d.action,
				arg = d.arg,
				alert = d.alert == true
			}
			buttons[#buttons + 1] = btn
			add_text("button", label, btn.x + pad, center_y(btn.y), btn.w - pad * 2, {
				owner = btn.name,
				owner_type = "button",
				disabled = not btn.enabled
			})
			cx = btn.x + btn.w + btn_gap
			has_item = true
		end

		cursor_y = row_y + btn_h + row_gap
	end

	place_group(input.view_buttons or {})
	place_group(input.transfer_buttons or {})
	place_group(input.ratio_buttons or {})

	return {
		font_height = fh,
		line_height = line_h,
		button_height = btn_h,
		row_gap = row_gap,
		btn_gap = btn_gap,
		pad = pad,
		window = { w = win_w, h = win_h },
		texts = texts,
		buttons = buttons
	}
end

function ui.validate_layout(layout, opts)
	opts = opts or {}
	local errors = {}
	local fh = tonumber(layout.font_height) or 0
	local win = layout.window
	local min_pitch = fh * 1.45
	local controls = {}

	for _, b in ipairs(layout.buttons or {}) do
		controls[#controls + 1] = { name = b.name, rect = b }

		if b.h < fh * 1.5 - 0.01 then
			errors[#errors + 1] = string.format("HUD button %s height %.1f < 1.5*font_height", tostring(b.name), b.h)
		end

		if b.x < -0.5 or b.x + b.w > win.w + 0.5 or b.y < -0.5 or b.y + b.h > win.h + 0.5 then
			errors[#errors + 1] = string.format("HUD button %s outside window", tostring(b.name))
		end
	end

	for i = 1, #controls do
		for j = i + 1, #controls do
			if rects_overlap(controls[i].rect, controls[j].rect) then
				errors[#errors + 1] = string.format("HUD button overlap %s <-> %s", tostring(controls[i].name), tostring(controls[j].name))
			end
		end
	end

	local owner_map = {}

	for i = 1, #controls do
		owner_map[tostring(controls[i].name)] = controls[i]
	end

	local texts = layout.texts or {}

	for i = 1, #texts do
		local t = texts[i]
		local r = { x = t.x, y = t.y, w = t.w, h = t.h }

		if t.w > t.max_w + 1 then
			errors[#errors + 1] = string.format("HUD text '%s' width %d > max %d", tostring(t.raw or t.text), t.w, t.max_w)
		end

		if r.x < -0.5 or r.x + r.w > win.w + 0.5 or r.y < -0.5 or r.y + r.h > win.h + 0.5 then
			errors[#errors + 1] = string.format("HUD text '%s' outside window", tostring(t.raw or t.text))
		end

		if t.owner then
			local c = owner_map[tostring(t.owner)]

			if not c then
				errors[#errors + 1] = string.format("HUD text '%s' references missing button %s", tostring(t.raw or t.text), tostring(t.owner))
			elseif not rect_inside(r, c.rect, 1) then
				errors[#errors + 1] = string.format("HUD text '%s' outside button %s", tostring(t.raw or t.text), tostring(t.owner))
			end
		else
			for j = 1, #controls do
				if rects_overlap(r, controls[j].rect) then
					errors[#errors + 1] = string.format("HUD text '%s' overlaps button %s", tostring(t.raw or t.text), tostring(controls[j].name))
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
				errors[#errors + 1] = string.format("HUD text overlap '%s' <-> '%s'", tostring(a.raw or a.text), tostring(b.raw or b.text))
			else
				local x_overlap = a.x < b.x + b.w - 0.5 and b.x < a.x + a.w - 0.5

				if x_overlap then
					local dy = math.abs(a.y - b.y)

					if dy > 0.5 and dy < min_pitch - 0.5 then
						errors[#errors + 1] = string.format("HUD row spacing %.1f < 1.45*font_height %.1f ('%s' vs '%s')", dy, min_pitch, tostring(a.raw or a.text), tostring(b.raw or b.text))
					end
				end
			end
		end
	end

	return #errors == 0, errors
end

--- 汇总当前 HUD 状态并生成布局
function ui.get_layout()
	local session = get_session()
	local econ = get_economy()
	local state = session and session.get_state() and session.get_state() or "IDLE"
	local active = session and ((session.is_active() and state == "IN_GAME") or state == "ENDED")
	local lines = {}
	local spectating_text = nil
	local toast = nil
	local view_buttons, transfer_buttons, ratio_buttons = {}, {}, {}

	if session and active then
		local ok_lines, summary = pcall(session.get_room_summary_lines)

		if ok_lines and type(summary) == "table" then
			for i = 1, #summary do
				lines[i] = tostring(summary[i])
			end
		end

		local ok_spec, spectate = pcall(require, "coop.spectate")

		if ok_spec and spectate and spectate.is_spectating and spectate.is_spectating() then
			spectating_text = string.format("Spectating P%d (READ-ONLY) - click View P%d to return", spectate.get_target_seat(), session.get_local_seat() or 1)
		end

		if econ and econ.get_toasts then
			local ok_t, toasts = pcall(econ.get_toasts)

			if ok_t and type(toasts) == "table" and #toasts > 0 then
				toast = tostring(toasts[#toasts])
			end
		end

		if session.is_active() and state == "IN_GAME" then
			local game = get_game()
			local store = game and game.store
			local seat = session.get_local_seat() or 1
			local summaries = session.get_peer_summaries and session.get_peer_summaries() or {}

			for target = 1, 3 do
				local alert = summaries[target] and summaries[target].danger == true
				local label = target == seat and string.format("Self P%d", target) or string.format("View P%d", target)

				if alert then
					label = label .. " !"
				end

				view_buttons[#view_buttons + 1] = {
					name = "view_" .. target,
					label = label,
					enabled = true,
					action = "view",
					arg = target,
					alert = alert
				}
			end

			for target = 1, 3 do
				if target ~= seat then
					local enabled = store and type(store.player_gold) == "number" and store.player_gold >= 100
					transfer_buttons[#transfer_buttons + 1] = {
						name = "transfer_" .. target,
						label = string.format("Give P%d -100G", target),
						enabled = enabled == true,
						action = "transfer",
						arg = target
					}
				end
			end

			if session.is_host() and econ then
				local x = econ.get_killer_ratio()
				local defs = {
					{ name = "ratio_minus", label = "-5%", arg = math.max(0, x - 0.05) },
					{ name = "ratio_plus", label = "+5%", arg = math.min(1, x + 0.05) },
					{ name = "ratio_0", label = "0%", arg = 0 },
					{ name = "ratio_50", label = "50%", arg = 0.5 },
					{ name = "ratio_100", label = "100%", arg = 1 }
				}

				for i = 1, #defs do
					local d = defs[i]
					ratio_buttons[#ratio_buttons + 1] = {
						name = d.name,
						label = d.label,
						enabled = true,
						action = "ratio",
						arg = d.arg
					}
				end
			end
		end
	end

	local fh, measure, win_w, win_h = get_hud_metrics()

	return ui.build_layout({
		win_w = win_w,
		win_h = win_h,
		font_h = fh,
		measure = measure,
		lines = lines,
		spectating_text = spectating_text,
		toast = toast,
		view_buttons = view_buttons,
		transfer_buttons = transfer_buttons,
		ratio_buttons = ratio_buttons
	})
end

--- 返回当前可交互按钮列表（测试与点击命中共用）
function ui.get_buttons()
	return ui.get_layout().buttons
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
end

function ui.draw(game)
	if not love or not love.graphics then
		return
	end

	local session = get_session()

	if not session or (not session.is_active() and session.get_state() ~= "ENDED") then
		return
	end

	pcall(function()
		local G = love.graphics
		local layout = ui.get_layout()
		G.push()
		G.origin()
		local colors = {
			summary = { 1, 1, 1, 0.92 },
			banner = { 1, 0.85, 0.2, 0.96 },
			toast = { 1, 0.95, 0.5, 0.96 },
			button = { 1, 1, 1, 0.96 }
		}
		local button_by_name = {}

		for i = 1, #layout.buttons do
			button_by_name[layout.buttons[i].name] = layout.buttons[i]
			draw_button(layout.buttons[i])
		end

		for i = 1, #layout.texts do
			local t = layout.texts[i]
			local disabled = t.owner and button_by_name[t.owner] and not button_by_name[t.owner].enabled

			if disabled then
				G.setColor(0.65, 0.65, 0.65, 0.85)
			else
				local c = colors[t.kind] or colors.summary
				G.setColor(c[1], c[2], c[3], c[4])
			end

			G.print(t.text, t.x, t.y)
		end
		G.pop()
	end)
end

return ui
