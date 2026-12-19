-- 漏怪接力与原始出生路径工具（Phase 2）
local relay = {}
local log = require("lib.klua.log"):new("coop_relay")

-- 将值净化为可 JSON 序列化的纯数据（限制层级，剔除函数/userdata 等）
local function sanitize(value, depth)
	depth = depth or 0

	if depth > 8 then
		return nil
	end

	local t = type(value)

	if t == "number" or t == "string" or t == "boolean" then
		return value
	end

	if t ~= "table" then
		return nil
	end

	local is_array = #value > 0
	local out = {}

	if is_array then
		for i = 1, #value do
			local sv = sanitize(value[i], depth + 1)

			if sv ~= nil then
				out[i] = sv
			end
		end
	else
		for k, v in pairs(value) do
			if type(k) == "string" then
				local sv = sanitize(v, depth + 1)

				if sv ~= nil then
					out[k] = sv
				end
			end
		end
	end

	return out
end

--- 为新生成或召唤的敌方实体绑定不可变原始出怪口
function relay.attach_origin_path(entity, origin_pi, origin_spi)
	if not entity or not entity.nav_path or origin_pi == nil then
		return
	end

	local P = require("path_db")
	local pi = tonumber(origin_pi) or 1
	local spi = tonumber(origin_spi) or tonumber(entity.nav_path.spi) or 1
	local paths = P.paths and P.paths[pi]

	if paths and #paths > 0 and spi > #paths then
		spi = #paths
	end

	entity.coop_origin_pi = pi
	entity.coop_origin_spi = spi
end

--- 确保实体拥有不可变 origin_pi/origin_spi；缺失时沿 path_db 反向连接追溯到最初路径
function relay.ensure_origin_path(entity)
	if not entity or not entity.nav_path then
		return nil, nil
	end

	if entity.coop_origin_pi ~= nil then
		if entity.coop_origin_spi == nil then
			entity.coop_origin_spi = entity.nav_path.spi or 1
		end

		return entity.coop_origin_pi, entity.coop_origin_spi
	end

	local P = require("path_db")
	local pi = tonumber(entity.nav_path.pi) or 1
	local spi = tonumber(entity.nav_path.spi) or 1
	local guard = 0

	while P.path_connections_reverse and P.path_connections_reverse[pi] and guard < 64 do
		pi = P.path_connections_reverse[pi]
		guard = guard + 1
	end

	relay.attach_origin_path(entity, pi, spi)

	return entity.coop_origin_pi, entity.coop_origin_spi
end

--- 打包漏怪实体（严格保留实际 hp 与 hp_max）
function relay.build_payload(entity, leak_id)
	relay.ensure_origin_path(entity)

	local hp_max = entity.health.hp_max
	local hp = entity.health.hp

	if hp_max == nil then
		hp_max = hp
	end

	if hp == nil then
		hp = hp_max
	end

	return {
		leak_id = leak_id,
		template_name = entity.template_name,
		hp = hp,
		hp_max = hp_max,
		origin_pi = entity.coop_origin_pi,
		origin_spi = entity.coop_origin_spi,
		lives_cost = entity.enemy and entity.enemy.lives_cost or nil,
		spawn_data = sanitize(entity.spawn_data)
	}
end

--- 接收端按原出生路径与严格残血复活漏怪实体
function relay.spawn_leaked_enemy(store, payload)
	if not store or type(payload) ~= "table" then
		return nil
	end

	local E = require("entity_db")
	local P = require("path_db")
	local template_name = payload.template_name
	local entity = E:create_entity(template_name)

	if not entity then
		log.error("leaked enemy template not found: %s", tostring(template_name))

		return nil
	end

	local origin_pi = tonumber(payload.origin_pi) or 1
	local origin_spi = tonumber(payload.origin_spi) or 1
	local paths = P.paths and P.paths[origin_pi]

	if paths and #paths > 0 and origin_spi > #paths then
		origin_spi = #paths
	end

	if not paths or not P.paths[origin_pi][origin_spi] then
		origin_pi = 1
		origin_spi = 1
	end

	local hp_max = tonumber(payload.hp_max)
	local hp = tonumber(payload.hp)

	if hp_max == nil then
		hp_max = entity.health.hp_max
	end

	if hp == nil then
		hp = hp_max
	end

	local start_node = P:get_start_node(origin_pi)

	entity.nav_path.pi = origin_pi
	entity.nav_path.spi = origin_spi
	entity.nav_path.ni = start_node
	relay.attach_origin_path(entity, origin_pi, origin_spi)

	local pos = P:node_pos(origin_pi, origin_spi, start_node)

	if pos and entity.pos then
		entity.pos.x, entity.pos.y = pos.x, pos.y
	end

	-- 双点防重置：在 queue_insert_entity 前同时写入 hp、hp_max、patched=true
	entity.health.hp_max = hp_max
	entity.health.hp = hp
	entity.health.patched = true
	entity.health.dead = false
	entity.spawn_data = sanitize(payload.spawn_data)

	simulation:queue_insert_entity(entity)

	return entity
end

--- 本地漏怪：P1/P2 打包并经 Host 投递给下一位玩家；P3 由调用方扣血
function relay.forward_leaked_enemy(store, entity)
	local session = require("coop.session")

	if not session.is_active() or not entity or not entity.enemy then
		return false
	end

	local seat = session.get_local_seat()

	if seat ~= 1 and seat ~= 2 then
		return false
	end

	session.mark_danger(1.5)
	local leak_id = session.next_leak_id()
	local payload = relay.build_payload(entity, leak_id)
	local ok, err = session.send_leak_payload(payload)

	if not ok then
		log.error("forward leak failed: %s", tostring(err))
	end

	entity._coop_leaked = true
	simulation:queue_remove_entity(entity)

	return ok == true
end

return relay
