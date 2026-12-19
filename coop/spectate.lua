-- 按需只读观战：队友摘要、动态帧提取与 LZ4 压缩推流（15~20Hz，ENet Channel 1 不可靠）
local spectate = {}

local STREAM_INTERVAL = 1 / 20
local MAX_FRAMES = 900
local MAX_REMOTE_FRAMES = 900

local _target_seat = nil
local _subscribers = {}
local _stream_timer = 0
local _remote = nil
local _stats = {
	frames_sent = 0,
	frames_received = 0,
	bytes_sent = 0,
	bytes_received = 0,
	last_frame_bytes = 0,
	last_raw_size = 0,
	last_compressed_size = 0,
	last_channel = nil,
	last_seq = 0,
	last_sent_at = 0,
	last_received_at = 0
}

local function now_ts()
	if love and love.timer and love.timer.getTime then
		return love.timer.getTime()
	end

	return os.clock()
end

local function get_store()
	local g = rawget(_G, "game")

	if g and g.store then
		return g.store
	end

	return nil
end

local function get_session()
	local ok, session = pcall(require, "coop.session")

	if ok and session then
		return session
	end

	return nil
end

local function list_keys(t)
	local out = {}

	for k in pairs(t) do
		out[#out + 1] = k
	end

	table.sort(out)

	return out
end

function spectate.reset()
	_target_seat = nil
	_subscribers = {}
	_stream_timer = 0
	_remote = nil

	for k in pairs(_stats) do
		_stats[k] = 0
	end

	_stats.last_channel = nil
end

function spectate.get_target_seat()
	return _target_seat
end

function spectate.is_spectating()
	return _target_seat ~= nil
end

function spectate.set_target_seat(seat_id)
	local seat = tonumber(seat_id)

	if seat == nil then
		_target_seat = nil
		_remote = nil

		return true
	end

	if _target_seat ~= seat then
		_remote = nil
	end

	_target_seat = seat

	return true
end

function spectate.on_subscribe(watcher_seat)
	watcher_seat = tonumber(watcher_seat)

	if watcher_seat then
		_subscribers[watcher_seat] = true
		_stream_timer = 0
	end
end

function spectate.on_unsubscribe(watcher_seat)
	watcher_seat = tonumber(watcher_seat)

	if watcher_seat then
		_subscribers[watcher_seat] = nil
	end
end

function spectate.get_subscribers()
	return list_keys(_subscribers)
end

local function encode_image_info(ss)
	if not ss then
		return nil
	end

	local qx, qy, qw, qh = 0, 0, 0, 0

	if ss.quad and ss.quad.getViewport then
		local ok, a, b, c, d = pcall(ss.quad.getViewport, ss.quad)

		if ok then
			qx, qy, qw, qh = a, b, c, d
		end
	end

	return {
		atlas = ss.atlas,
		qx = qx,
		qy = qy,
		qw = qw,
		qh = qh,
		trim = { ss.trim and ss.trim[0] or 0, ss.trim and ss.trim[1] or 0 },
		size = { ss.size and ss.size[0] or 1, ss.size and ss.size[1] or 1 },
		ref_scale = ss.ref_scale or 1
	}
end

local function encode_exo_parts(f)
	local exo_frame = f.exo_frame

	if not exo_frame then
		return nil
	end

	local EXO = require("all.exoskeleton")
	local I = require("lib.klove.image_db")
	local exo = EXO:get_exo_by_frame(exo_frame)

	if not exo or not exo.floats then
		return nil
	end

	local buf = exo.floats
	local base = exo_frame.base
	local count = exo_frame.count
	local hidden = f.exo_hidden
	local parts = {}

	for part_idx = 0, count - 1 do
		local o = base + part_idx * 10

		if (not hidden or not hidden[part_idx + 1]) and buf[o] ~= 8 then
			local name_idx = buf[o + 1]
			local part = exo.parts[name_idx]

			if part then
				local spr = I:s(part[1])
				local img = encode_image_info(spr)

				if img then
					parts[#parts + 1] = {
						img = img,
						pox = part[2] or 0,
						poy = part[3] or 0,
						alpha = buf[o + 2] or 1,
						x = buf[o + 3] or 0,
						y = buf[o + 4] or 0,
						sx = buf[o + 5] or 1,
						sy = buf[o + 6] or 1,
						rot = buf[o + 7] or 0,
						kx = buf[o + 8] or 0,
						ky = buf[o + 9] or 0
					}
				end
			end
		end
	end

	return parts
end

local function encode_frame(store, f)
	if not f or f.hidden then
		return nil
	end

	local z = tonumber(f.z) or 0
	local z_min = rawget(_G, "Z_OBJECTS") or 3000

	-- 剔除静态背景/地形帧（低 z 层）
	if z < z_min then
		return nil
	end

	local frame = {
		pos = { f.pos and f.pos.x or 0, f.pos and f.pos.y or 0 },
		offset = { f.offset and f.offset.x or 0, f.offset and f.offset.y or 0 },
		r = f.r or 0,
		scale = { f.scale and f.scale.x or 1, f.scale and f.scale.y or 1 },
		flip_x = f.flip_x == true,
		flip_y = f.flip_y == true,
		alpha = f.alpha or 255,
		z = z,
		sort_y = f.sort_y or 0,
		anchor = { f.anchor and f.anchor.x or 0, f.anchor and f.anchor.y or 1 }
	}

	if f.bar_width then
		frame.bar = true
		frame.bar_width = f.bar_width
		frame.color = f.color
	end

	local ss = f.ss

	if f.exo_frame then
		local exo_parts = encode_exo_parts(f)

		if exo_parts and #exo_parts > 0 then
			frame.exo = true
			frame.exo_parts = exo_parts
		end
	elseif ss then
		local img = encode_image_info(ss)

		if img then
			frame.img = img
		end
	end

	local eid = f._render_e_id

	if eid and store.entities then
		local e = store.entities[eid]

		if e and e.health and e.health.hp_max and e.health.hp_max > 0 then
			frame.hp_ratio = math.max(0, math.min(1, (e.health.hp or 0) / e.health.hp_max))
		end
	end

	return frame
end

--- 推进 last_idx 越过 z < limit_z 的帧（观战时跳过本地动态世界帧，仅保留静态底座）
function spectate.advance_last_idx_past(frames, start_idx, last_idx, limit_z, count)
	if not frames then
		return last_idx or 0
	end

	local c = math.min(tonumber(count) or #frames, #frames)
	local idx = tonumber(last_idx) or 0
	local start = math.max(tonumber(start_idx) or 1, idx + 1)

	for i = start, c do
		local f = frames[i]

		if not f or (tonumber(f.z) or 0) >= limit_z then
			return i - 1
		end

		idx = i
	end

	return idx
end

--- 血条帧绘制参数：render.lua 已将 scale.x 设为 hp/hp_max * bar_width，直接使用，禁止重复相乘
function spectate.get_bar_draw_params(f)
	local r, g, b = 1, 1, 1

	if type(f.color) == "table" then
		r = (f.color[1] or 255) / 255
		g = (f.color[2] or 255) / 255
		b = (f.color[3] or 255) / 255
	end

	local width = f.scale and tonumber(f.scale[1]) or tonumber(f.bar_width) or 1

	if not width or width < 0 then
		width = 0
	end

	local height = f.scale and tonumber(f.scale[2]) or 1

	if not height or height <= 0 then
		height = 1
	end

	return {
		x = (f.pos and f.pos[1] or 0) + (f.offset and f.offset[1] or 0),
		y = ((rawget(_G, "REF_H") or 768) - ((f.pos and f.pos[2] or 0) + (f.offset and f.offset[2] or 0))),
		w = width,
		h = height,
		color = { r, g, b, (f.alpha or 255) / 255 }
	}
end

--- 提取当前帧非静态动态渲染帧 + 血条比例
function spectate.encode_dynamic_frames(store)
	store = store or get_store()

	if not store then
		return nil, nil, 0
	end

	local frames = {}
	local list = store.render_frames or {}
	local start_idx = store.render_frames_start_idx or 1
	local count = store.render_frames_count or #list
	local raw_count = 0

	for i = start_idx, count do
		local f = list[i]

		if f and not f.marked_to_remove then
			raw_count = raw_count + 1

			local encoded = encode_frame(store, f)

			if encoded then
				frames[#frames + 1] = encoded

				if #frames >= MAX_FRAMES then
					break
				end
			end
		end
	end

	local payload = {
		tick_ts = store.tick_ts or 0,
		frame_count = #frames,
		raw_frame_count = raw_count,
		frames = frames
	}

	local json = require("lib.json")

	return payload, json.encode(payload), #frames
end

local function compress_payload(payload)
	local json = require("lib.json")
	local raw = json.encode(payload)
	local compressed = love.data.compress("string", "lz4", raw)
	local encoded = love.data.encode("string", "base64", compressed)

	return encoded, #raw, #compressed
end

local function decompress_payload(encoded)
	local raw_compressed = love.data.decode("string", "base64", encoded)
	local raw = love.data.decompress("string", "lz4", raw_compressed)
	local json = require("lib.json")

	return json.decode(raw), #raw, #raw_compressed
end

--- 被观战端 15~20Hz 推流（仅在有人订阅时）
function spectate.update(dt)
	local session = get_session()

	if not session or not session.is_active() or session.get_state() ~= "IN_GAME" then
		return
	end

	if next(_subscribers) == nil then
		_stream_timer = 0

		return
	end

	local store = get_store()

	if not store then
		return
	end

	_stream_timer = _stream_timer + (tonumber(dt) or 0)

	if _stream_timer < STREAM_INTERVAL then
		return
	end

	_stream_timer = _stream_timer - STREAM_INTERVAL
	local payload, _raw_json, frame_count = spectate.encode_dynamic_frames(store)

	if not payload then
		return
	end

	local encoded, raw_size, compressed_size = compress_payload(payload)
	local seq = (_stats.last_seq or 0) + 1
	local target = session.get_local_seat() or 1

	for _, watcher_seat in ipairs(spectate.get_subscribers()) do
		local ok = session.send_spectate_frame(watcher_seat, {
			type = "spectate_frame",
			target_seat = target,
			watcher_seat = watcher_seat,
			seq = seq,
			frame_count = frame_count,
			raw_size = raw_size,
			compressed_size = compressed_size,
			data = encoded
		})

		if ok then
			_stats.frames_sent = _stats.frames_sent + 1
			_stats.bytes_sent = _stats.bytes_sent + #encoded
			_stats.last_frame_bytes = #encoded
			_stats.last_raw_size = raw_size
			_stats.last_compressed_size = compressed_size
			_stats.last_seq = seq
			_stats.last_sent_at = now_ts()
		end
	end
end

function spectate.get_remote_frame()
	return _remote
end

--- 观战端收到压缩帧快照
function spectate.on_frame(msg, channel)
	if type(msg) ~= "table" or type(msg.data) ~= "string" then
		return false
	end

	local ok, decoded, raw_size, compressed_size = pcall(decompress_payload, msg.data)

	if not ok or type(decoded) ~= "table" then
		return false
	end

	local frames = decoded.frames or {}

	if #frames > MAX_REMOTE_FRAMES then
		local clipped = {}

		for i = 1, MAX_REMOTE_FRAMES do
			clipped[i] = frames[i]
		end

		frames = clipped
	end

	_remote = {
		target_seat = tonumber(msg.target_seat),
		watcher_seat = tonumber(msg.watcher_seat),
		seq = tonumber(msg.seq) or 0,
		tick_ts = decoded.tick_ts or 0,
		frames = frames,
		frame_count = #frames,
		encoded_bytes = #msg.data,
		raw_size = raw_size,
		compressed_size = compressed_size,
		channel = channel,
		received_at = now_ts()
	}

	_stats.frames_received = _stats.frames_received + 1
	_stats.bytes_received = _stats.bytes_received + #msg.data
	_stats.last_frame_bytes = #msg.data
	_stats.last_raw_size = raw_size
	_stats.last_compressed_size = compressed_size
	_stats.last_channel = channel
	_stats.last_seq = _remote.seq
	_stats.last_received_at = _remote.received_at

	return true
end

--- 观战端将远端动态帧叠加到本地静态地图底座上渲染
--- @param world_transform_applied boolean? true 表示调用方已在世界坐标系（含 world_offset）内
function spectate.draw_remote(game, world_transform_applied)
	if not _target_seat or not _remote or not _remote.frames then
		return
	end

	if not love or not love.graphics then
		return
	end

	local G = love.graphics
	local I = require("lib.klove.image_db")
	local c = game.camera

	if not c then
		return
	end

	local gs = game.game_scale * c.zoom
	local rox = -(c.x * c.zoom - game.screen_w * 0.5)
	local roy = -(c.y * c.zoom - game.screen_h * 0.5)

	local function draw_frames()
		for i = 1, #_remote.frames do
			local f = _remote.frames[i]

			if f.bar then
				local bp = spectate.get_bar_draw_params(f)
				G.setColor(bp.color[1], bp.color[2], bp.color[3], bp.color[4] or 0.85)
				G.rectangle("fill", bp.x, bp.y, bp.w, bp.h)
			elseif f.img and f.img.atlas then
				local im = I:i(f.img.atlas)

				if im then
					local iw, ih = im:getDimensions()
					local qw, qh = f.img.qw or 0, f.img.qh or 0

					if qw > 0 and qh > 0 then
						local quad = G.newQuad(f.img.qx or 0, f.img.qy or 0, qw, qh, iw, ih)
						local ref = f.img.ref_scale or 1
						local sx = (f.flip_x and -1 or 1) * ref * (f.scale and f.scale[1] or 1)
						local sy = (f.flip_y and -1 or 1) * ref * (f.scale and f.scale[2] or 1)
						local trim_x = f.img.trim and f.img.trim[1] or 0
						local trim_y = f.img.trim and f.img.trim[2] or 0
						local size_w = f.img.size and f.img.size[1] or 1
						local size_h = f.img.size and f.img.size[2] or 1
						local ox = f.anchor[1] * size_w - trim_x
						local oy = (1 - f.anchor[2]) * size_h - trim_y
						local color = f.color or { 255, 255, 255 }
						G.setColor((color[1] or 255) / 255, (color[2] or 255) / 255, (color[3] or 255) / 255, (f.alpha or 255) / 255)
						local x = (f.pos[1] or 0) + (f.offset[1] or 0)
						local y = (rawget(_G, "REF_H") or 768) - ((f.pos[2] or 0) + (f.offset[2] or 0))
						G.draw(im, quad, x, y, -(f.r or 0), sx, sy, ox, oy)
					end
				end
			elseif f.exo_parts and #f.exo_parts > 0 then
				local f_sx = f.flip_x and -1 or 1
				local f_sy = f.flip_y and -1 or 1
				local flipf = f_sx * f_sy
				local render_base_x = (f.pos[1] or 0) + (f.offset[1] or 0)
				local render_base_y = (rawget(_G, "REF_H") or 768) - ((f.pos[2] or 0) + (f.offset[2] or 0))
				local fscale_x = f.scale and f.scale[1] or 1
				local fscale_y = f.scale and f.scale[2] or 1

				for pi = 1, #f.exo_parts do
					local part = f.exo_parts[pi]
					local img = part.img

					if img and img.atlas then
						local im = I:i(img.atlas)

						if im then
							local iw, ih = im:getDimensions()
							local qw, qh = img.qw or 0, img.qh or 0

							if qw > 0 and qh > 0 then
								local quad = G.newQuad(img.qx or 0, img.qy or 0, qw, qh, iw, ih)
								local ref = img.ref_scale or 1
								local sx = (part.sx or 1) * f_sx * ref * fscale_x
								local sy = (part.sy or 1) * f_sy * ref * fscale_y
								local px, py = (part.x or 0) * f_sx, (part.y or 0) * f_sy
								px = px * fscale_x
								py = py * fscale_y
								local x = px + render_base_x
								local y = -py + render_base_y

								if (f.r or 0) ~= 0 then
									local cr = math.cos(-(f.r or 0))
									local sr = math.sin(-(f.r or 0))
									local rx = px * cr - py * sr
									local ry = px * sr + py * cr
									x = rx + render_base_x
									y = ry + render_base_y
								end

								local trim_x = img.trim and img.trim[1] or 0
								local trim_y = img.trim and img.trim[2] or 0
								local size_w = img.size and img.size[1] or 1
								local size_h = img.size and img.size[2] or 1
								local ox = 0.5 * size_w - trim_x - (part.pox or 0) / ref
								local oy = 0.5 * size_h - trim_y - (part.poy or 0) / ref
								local color = f.color or { 255, 255, 255 }
								local alpha = (f.alpha or 255) * (part.alpha or 1)
								G.setColor((color[1] or 255) / 255, (color[2] or 255) / 255, (color[3] or 255) / 255, alpha / 255)
								G.draw(im, quad, x, y, -(f.r or 0) + (part.rot or 0) * flipf, sx, sy, ox, oy)
							end
						end
					end
				end
			end
		end
	end

	pcall(function()
		if world_transform_applied then
			draw_frames()
		else
			local d = game.store
			local ox, oy = rox, roy

			if d and d.world_offset then
				ox = ox + d.world_offset.x
				oy = oy + d.world_offset.y
			end

			G.push()
			G.translate(ox, oy)
			G.scale(gs, gs)
			draw_frames()
			G.pop()
		end
	end)
end

function spectate.get_state()
	local remote = _remote

	return {
		target_seat = _target_seat or 0,
		is_spectating = _target_seat ~= nil,
		audio_isolated = _target_seat ~= nil,
		subscribers = spectate.get_subscribers(),
		subscriber_count = #spectate.get_subscribers(),
		stream_interval = STREAM_INTERVAL,
		frames_sent = _stats.frames_sent,
		frames_received = _stats.frames_received,
		bytes_sent = _stats.bytes_sent,
		bytes_received = _stats.bytes_received,
		last_frame_bytes = _stats.last_frame_bytes,
		last_raw_size = _stats.last_raw_size,
		last_compressed_size = _stats.last_compressed_size,
		last_channel = _stats.last_channel,
		last_seq = _stats.last_seq,
		last_sent_at = _stats.last_sent_at,
		last_received_at = _stats.last_received_at,
		remote_target_seat = remote and remote.target_seat or 0,
		remote_frame_count = remote and remote.frame_count or 0,
		remote_encoded_bytes = remote and remote.encoded_bytes or 0,
		remote_compressed_size = remote and remote.compressed_size or 0,
		remote_raw_size = remote and remote.raw_size or 0,
		remote_channel = remote and remote.channel or nil,
		remote_seq = remote and remote.seq or 0,
		remote_tick_ts = remote and remote.tick_ts or 0,
		remote_has_hp_ratio = (function()
			if remote and remote.frames then
				for i = 1, #remote.frames do
					if remote.frames[i].hp_ratio ~= nil then
						return true
					end
				end
			end

			return false
		end)(),
		remote_exo_frame_count = (function()
			local n = 0

			if remote and remote.frames then
				for i = 1, #remote.frames do
					if remote.frames[i].exo_parts and #remote.frames[i].exo_parts > 0 then
						n = n + 1
					end
				end
			end

			return n
		end)(),
		remote_exo_part_count = (function()
			local n = 0

			if remote and remote.frames then
				for i = 1, #remote.frames do
					local parts = remote.frames[i].exo_parts

					if parts then
						n = n + #parts
					end
				end
			end

			return n
		end)(),
		exo_supported = true
	}
end

return spectate
