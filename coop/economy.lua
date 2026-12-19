-- 联机动态经济系统：击杀赏金按动态分红比例拆分、提前召波奖励分配、固定 100G 零手续费互转
local economy = {}

local function now_ts()
	if love and love.timer and love.timer.getTime then
		return love.timer.getTime()
	end

	return os.clock()
end

local function clamp_ratio(x)
	x = tonumber(x)

	if x == nil then
		return 0.6
	end

	if x < 0 then
		return 0
	elseif x > 1 then
		return 1
	end

	return x
end

local function get_session()
	local ok, session = pcall(require, "coop.session")

	if ok and session then
		return session
	end

	return nil
end

local function get_game_store()
	local g = rawget(_G, "game")

	if g and g.store then
		return g.store
	end

	return nil
end

local ratio_x = 0.6
local ratio_seq = 0
local local_batch_seq = 0
local local_transfer_seq = 0
local kill_golds = {}
local toasts = {}
local processed_batches = {}
local processed_transfers = {}
local transfer_ts = {}

local function add_toast(text, duration)
	if not text or text == "" then
		return
	end

	toasts[#toasts + 1] = {
		text = tostring(text),
		expires_at = now_ts() + (tonumber(duration) or 2.5)
	}
end

local function prune_toasts(now)
	local keep = {}

	for i = 1, #toasts do
		if toasts[i].expires_at > now then
			keep[#keep + 1] = toasts[i]
		end
	end

	toasts = keep
end

--- 单次击杀赏金拆分（严格守恒）：killer = G - 2 * ally，余数归击杀者
function economy.split_bounty(total_gold, x)
	local g = tonumber(total_gold) or 0

	if g < 0 then
		g = 0
	end

	g = math.floor(g)

	local r = clamp_ratio(x)
	local ally = math.floor(g * (1 - r) / 2 + 1e-9)
	local killer = g - 2 * ally

	if ally < 0 then
		ally = 0
	end

	if killer < 0 then
		killer = 0
	end

	-- 程序保证守恒
	local diff = g - (killer + 2 * ally)

	if diff ~= 0 then
		killer = killer + diff
	end

	return killer, ally
end

function economy.get_killer_ratio()
	return ratio_x
end

function economy.get_ratio_seq()
	return ratio_seq
end

function economy.get_toasts()
	prune_toasts(now_ts())

	local out = {}

	for i = 1, #toasts do
		out[#out + 1] = toasts[i].text
	end

	return out
end

function economy.add_toast(text, duration)
	add_toast(text, duration)
end

local function ratio_toast_text(x)
	local percent = math.floor(x * 100 + 0.5)
	local ally_percent = (1 - x) * 50

	return string.format("Host changed ratio: killer %d%% / allies %.1f%% each", percent, ally_percent)
end

function economy.on_game_start(store, initial_x)
	if initial_x ~= nil then
		ratio_x = clamp_ratio(initial_x)
	else
		ratio_x = 0.6
	end

	ratio_seq = 0
	local_batch_seq = 0
	local_transfer_seq = 0
	kill_golds = {}
	toasts = {}
	processed_batches = {}
	processed_transfers = {}
	transfer_ts = {}

	if store then
		store.coop_killer_ratio = ratio_x
	end
end

function economy.reset()
	economy.on_game_start(nil, 0.6)
end

--- 击杀时记录原版掉落金币（不直接入账），等待 tick 末合并结算
function economy.on_enemy_killed(store, entity)
	if not entity or not entity.enemy then
		return
	end

	local gold = tonumber(entity.enemy.gold) or 0

	if gold > 0 then
		kill_golds[#kill_golds + 1] = gold
	end
end

local function apply_credits_to_store(store, credits, seat)
	if not store or not credits then
		return 0
	end

	local amount = tonumber(seat and credits[seat] or 0) or 0

	if amount > 0 then
		store.player_gold = (store.player_gold or 0) + amount
	end

	return amount
end

local function compute_credits(killer_seat, golds)
	local credits = { 0, 0, 0 }

	for i = 1, #golds do
		local g = tonumber(golds[i]) or 0

		if g > 0 then
			local killer_gold, ally_gold = economy.split_bounty(g, ratio_x)
			credits[killer_seat] = credits[killer_seat] + killer_gold

			for seat = 1, 3 do
				if seat ~= killer_seat then
					credits[seat] = credits[seat] + ally_gold
				end
			end
		end
	end

	return credits
end

--- Host 处理一批击杀赏金：按当前 ratio 拆分并广播 NET_BOUNTY_BATCH 信用入账
function economy.host_receive_batch(killer_seat, msg)
	killer_seat = tonumber(killer_seat) or 1

	if killer_seat < 1 or killer_seat > 3 or type(msg) ~= "table" then
		return false
	end

	local batch_id = msg.batch_id

	if batch_id ~= nil then
		if processed_batches[batch_id] then
			return false
		end

		processed_batches[batch_id] = true
	end

	local golds = msg.golds or {}
	local credits = compute_credits(killer_seat, golds)
	local store = get_game_store()

	if store then
		apply_credits_to_store(store, credits, 1)
	end

	local session = get_session()

	if session and session.is_active() then
		session.broadcast_bounty_credit({
			batch_id = batch_id,
			killer_seat = killer_seat,
			ratio_seq = ratio_seq,
			credits = credits
		})
	end

	return true
end

--- 客户端收到 Host 广播的分红入账批次（tx/batch 幂等去重）
function economy.on_bounty_credit(msg)
	if type(msg) ~= "table" then
		return
	end

	local batch_id = msg.batch_id

	if batch_id ~= nil then
		if processed_batches[batch_id] then
			return
		end

		processed_batches[batch_id] = true
	end

	local session = get_session()
	local local_seat = session and session.get_local_seat() or nil
	local store = get_game_store()

	if store and local_seat then
		apply_credits_to_store(store, msg.credits, local_seat)
	end
end

--- 每 simulation tick 末调用：本地击杀汇总为单条 NET_BOUNTY_BATCH 可靠发送
function economy.flush_bounty_batch(store)
	if #kill_golds == 0 then
		return false
	end

	local golds = kill_golds
	kill_golds = {}
	local session = get_session()

	if not session or not session.is_active() then
		return false
	end

	local seat = session.get_local_seat() or 1
	local_batch_seq = local_batch_seq + 1
	local batch_id = tostring(seat) .. ":" .. tostring(local_batch_seq)
	local msg = {
		batch_id = batch_id,
		golds = golds,
		ratio_seq = ratio_seq
	}

	if session.is_host() then
		economy.host_receive_batch(seat, msg)
	else
		session.send_bounty_batch(msg)
	end

	return true
end

--- 房主局内修改分红比例（仅 P1 可调用），带 ratio_seq 广播并全员 Toast
function economy.host_set_killer_ratio(new_x)
	local session = get_session()

	if not session or not session.is_active() or not session.is_host() then
		return false, "only host can change killer ratio"
	end

	local state = session.get_state()

	if state ~= "IN_GAME" and state ~= "LOADING" then
		return false, "ratio only editable in game"
	end

	local x = tonumber(new_x)

	if x == nil or x < 0 or x > 1 then
		return false, "invalid killer ratio"
	end

	ratio_x = x
	ratio_seq = ratio_seq + 1
	local store = get_game_store()

	if store then
		store.coop_killer_ratio = ratio_x
	end

	add_toast(ratio_toast_text(x))
	session.broadcast_ratio_change(ratio_x, ratio_seq)

	return true
end

function economy.on_ratio_change(msg)
	if type(msg) ~= "table" or msg.ratio == nil then
		return
	end

	ratio_x = clamp_ratio(msg.ratio)
	ratio_seq = math.max(ratio_seq, tonumber(msg.ratio_seq) or ratio_seq)
	local store = get_game_store()

	if store then
		store.coop_killer_ratio = ratio_x
	end

	add_toast(ratio_toast_text(ratio_x))
end

local function adjust_miners_cooldown(store, remaining_secs)
	if not store or not store.towers or not remaining_secs then
		return
	end

	local seconds = tonumber(remaining_secs) or 0

	for _, t in pairs(store.towers) do
		if t.template_name == "tower_miners" then
			local td = t.tower_upgrade_persistent_data

			if td and td.gold_ts then
				td.gold_ts = td.gold_ts - seconds
			end

			if td and td.gold_rush_acum then
				td.gold_rush_acum = td.gold_rush_acum + seconds
			end
		end
	end
end

function economy.adjust_miners_cooldown(store, remaining_secs)
	adjust_miners_cooldown(store, remaining_secs)
end

--- 房主提前召波奖励：按当前分红比例拆发并同步 P2/P3 remaining_secs
function economy.host_wave_reward(store, total_reward, remaining_secs)
	local total = math.max(0, math.floor(tonumber(total_reward) or 0))
	local killer_gold, ally_gold = economy.split_bounty(total, ratio_x)
	local credits = { killer_gold, ally_gold, ally_gold }

	if store then
		store.player_gold = (store.player_gold or 0) + killer_gold
	end

	local session = get_session()

	if session and session.is_active() then
		session.broadcast_wave_reward({
			reward = total,
			remaining_secs = tonumber(remaining_secs) or 0,
			ratio_seq = ratio_seq,
			credits = credits
		})
	end

	add_toast(string.format("Early wave reward: +%dG (killer share)", killer_gold))

	return credits
end

function economy.on_wave_reward(msg)
	if type(msg) ~= "table" then
		return
	end

	local session = get_session()
	local seat = session and session.get_local_seat() or 1
	local store = get_game_store()
	local credits = msg.credits or {}
	local amount = tonumber(credits[seat] or 0) or 0

	if store and amount > 0 then
		store.player_gold = (store.player_gold or 0) + amount
	end

	if seat ~= 1 then
		adjust_miners_cooldown(store, msg.remaining_secs or 0)
	end

	add_toast(string.format("Early wave reward: +%dG", amount))
end

--- Host 处理 100G 转账请求：幂等去重并可靠投递到账通知
function economy.host_receive_transfer(from_seat, msg)
	if type(msg) ~= "table" or msg.tx_id == nil then
		return false
	end

	local tx_id = tostring(msg.tx_id)

	if processed_transfers[tx_id] then
		return false
	end

	processed_transfers[tx_id] = true

	local target_seat = tonumber(msg.target_seat)
	local amount = tonumber(msg.amount) or 100
	local origin_seat = tonumber(from_seat) or tonumber(msg.from_seat) or 0
	local session = get_session()

	if not target_seat or target_seat < 1 or target_seat > 3 then
		return false
	end

	local store = get_game_store()

	if target_seat == 1 then
		if store then
			store.player_gold = (store.player_gold or 0) + amount
		end

		add_toast(string.format("Received +%dG from P%d", amount, origin_seat))

		return true
	end

	if session and session.is_active() then
		session.send_transfer_credit(target_seat, {
			tx_id = tx_id,
			from_seat = origin_seat,
			amount = amount
		})
	end

	return true
end

--- 目标端收到 100G 到账（tx_id 幂等去重）
function economy.on_transfer_credit(msg)
	if type(msg) ~= "table" then
		return false
	end

	local tx_id = msg.tx_id and tostring(msg.tx_id) or nil

	if tx_id then
		if processed_transfers[tx_id] then
			return false
		end

		processed_transfers[tx_id] = true
	end

	local amount = tonumber(msg.amount) or 100
	local store = get_game_store()

	if store then
		store.player_gold = (store.player_gold or 0) + amount
	end

	add_toast(string.format("Received +%dG from P%d", amount, tonumber(msg.from_seat) or 0))

	return true
end

--- 固定单次 100G 零手续费互转（发送端校验、扣款、防连点与 tx_id 幂等）
function economy.transfer_100_gold(store, target_seat)
	if type(store) ~= "table" or type(store.player_gold) ~= "number" or store.player_gold < 100 then
		return false
	end

	local target = tonumber(target_seat)

	if not target or target < 1 or target > 3 or math.floor(target) ~= target then
		return false
	end

	local session = get_session()
	local active = session and session.is_active()
	local seat = active and session.get_local_seat() or nil

	if active then
		if not seat or seat == target then
			return false
		end

		local now = now_ts()

		if transfer_ts[target] and now - transfer_ts[target] < 0.25 then
			return false
		end

		transfer_ts[target] = now
	end

	store.player_gold = store.player_gold - 100

	if not active then
		return true
	end

	local_transfer_seq = local_transfer_seq + 1
	local tx_id = tostring(seat) .. ":" .. tostring(local_transfer_seq)
	local msg = {
		type = "gold_transfer",
		tx_id = tx_id,
		from_seat = seat,
		target_seat = target,
		amount = 100
	}

	if session.is_host() then
		economy.host_receive_transfer(seat, msg)
	else
		session.send_gold_transfer(msg)
	end

	return true
end

function economy.get_state()
	local session = get_session()
	local seat = session and session.get_local_seat() or 0

	return {
		ratio = ratio_x,
		ratio_percent = math.floor(ratio_x * 100 + 0.5),
		ratio_seq = ratio_seq,
		toasts = economy.get_toasts(),
		pending_kill_count = #kill_golds,
		processed_batch_count = (function()
			local n = 0

			for _ in pairs(processed_batches) do
				n = n + 1
			end

			return n
		end)(),
		processed_transfer_count = (function()
			local n = 0

			for _ in pairs(processed_transfers) do
				n = n + 1
			end

			return n
		end)(),
		seat_id = seat
	}
end

return economy
