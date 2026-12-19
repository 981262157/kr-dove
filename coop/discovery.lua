-- 局域网房间发现：基于 luasocket UDP 广播（Host 定期广播房间摘要，Client 监听与自动发现）
local discovery = {}

local DEFAULT_PORT = 22124
local MAGIC = "KRCOOP1"
local ROOM_TTL = 5.0
local BROADCAST_INTERVAL = 1.0

local function now_ts()
	if love and love.timer and love.timer.getTime then
		return love.timer.getTime()
	end

	return os.clock()
end

local socket_lib = nil
local mode = nil
local udp = nil
local port = DEFAULT_PORT
local last_broadcast = 0
local rooms = {}
local last_error = nil
local advertised_ip = nil

local function get_socket()
	if socket_lib ~= nil then
		return socket_lib or nil
	end

	local ok, lib = pcall(require, "socket")

	if ok and type(lib) == "table" then
		socket_lib = lib
	else
		socket_lib = false
		last_error = "luasocket not available"
	end

	return socket_lib or nil
end

local function encode_room(info)
	local json = require("lib.json")

	return json.encode({
		magic = MAGIC,
		type = "room_ad",
		name = tostring(info.name or "kr-room"),
		host_name = tostring(info.host_name or "Host"),
		port = tonumber(info.port) or 0,
		level_idx = tonumber(info.level_idx) or 1,
		connected = tonumber(info.connected) or 0,
		max_players = 3,
		ip = tostring(info.ip or advertised_ip or "")
	})
end

local function decode_room(data)
	local json = require("lib.json")
	local ok, msg = pcall(json.decode, data)

	if not ok or type(msg) ~= "table" then
		return nil
	end

	if msg.magic ~= MAGIC or msg.type ~= "room_ad" then
		return nil
	end

	local game_port = tonumber(msg.port)

	if not game_port or game_port <= 0 or game_port > 65535 then
		return nil
	end

	return {
		name = tostring(msg.name or "kr-room"),
		host_name = tostring(msg.host_name or "Host"),
		port = game_port,
		level_idx = tonumber(msg.level_idx) or 1,
		connected = tonumber(msg.connected) or 0,
		max_players = tonumber(msg.max_players) or 3,
		advertised_ip = tostring(msg.ip or "")
	}
end

local function parse_ipv4(ip)
	local a, b, c, d = tostring(ip or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")

	if not a then
		return nil
	end

	a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)

	if a > 255 or b > 255 or c > 255 or d > 255 then
		return nil
	end

	return a, b, c, d
end

--- IPv4 质量评分：优先真实物理局域网地址，排除/降低 Clash 198.18/15、loopback、link-local 等虚拟地址
function discovery.rank_ipv4(ip)
	local a, b = parse_ipv4(ip)

	if not a then
		return -100
	end

	if a == 127 then
		return 1
	elseif a == 0 then
		return -50
	elseif a == 169 and b == 254 then
		return -20
	elseif a == 198 and (b == 18 or b == 19) then
		return -50
	elseif a == 10 then
		return 60
	elseif a == 172 and b >= 16 and b <= 31 then
		return 58
	elseif a == 192 and b == 168 then
		return 56
	else
		return 20
	end
end

--- 从系统网卡信息中挑选带默认网关的物理局域网 IPv4（避免 VMware/TUN/VPN 虚拟网卡）
local function detect_lan_ip()
	local candidates = {}
	local function scan_text(text)
		if type(text) ~= "string" then
			return
		end

		for block in (text .. "\n\n"):gmatch("(.-)\n\n") do
			local ips = {}

			for ip in block:gmatch("(%d+%.%d+%.%d+%.%d+)") do
				if parse_ipv4(ip) then
					ips[#ips + 1] = ip
				end
			end

			if #ips > 0 then
				-- 含 IPv4 + 子网掩码 + 默认网关的块通常有 >=3 个 IPv4 地址
				local has_gateway = #ips >= 3
				local first = ips[1]
				local score = discovery.rank_ipv4(first) + (has_gateway and 15 or 0)
				candidates[#candidates + 1] = {
					ip = first,
					score = score
				}
			end
		end
	end

	if love and love.system and love.system.getOS and love.system.getOS() == "Windows" then
		local f = io.popen("ipconfig 2>nul")

		if f then
			scan_text(f:read("*a"))
			f:close()
		end
	else
		local f = io.popen("ip -4 addr 2>/dev/null || ifconfig 2>/dev/null")

		if f then
			scan_text(f:read("*a"))
			f:close()
		end
	end

	table.sort(candidates, function(a, b)
		return a.score > b.score
	end)

	for _, c in ipairs(candidates) do
		if c.score > 0 then
			return c.ip
		end
	end

	return nil
end

discovery.detect_lan_ip = detect_lan_ip

local function pick_better_ip(old_ip, new_ip)
	if not old_ip or old_ip == "" then
		return new_ip
	end

	if not new_ip or new_ip == "" then
		return old_ip
	end

	if discovery.rank_ipv4(new_ip) > discovery.rank_ipv4(old_ip) then
		return new_ip
	end

	return old_ip
end

function discovery.reset()
	if udp then
		pcall(udp.close, udp)
	end

	udp = nil
	mode = nil
	last_broadcast = 0
	rooms = {}
	advertised_ip = nil
end

function discovery.start_host(discovery_port, room_name)
	discovery.reset()
	local lib = get_socket()

	if not lib then
		return false, last_error or "no socket"
	end

	local listen_port = tonumber(discovery_port) or DEFAULT_PORT
	local ok, sock = pcall(lib.udp4)

	if not ok or not sock then
		return false, "udp4 create failed"
	end

	local ok_bind = sock:setsockname("0.0.0.0", 0)

	if not ok_bind then
		pcall(sock.close, sock)

		return false, "udp bind failed"
	end

	pcall(sock.setoption, sock, "broadcast", true)
	pcall(sock.settimeout, sock, 0)
	udp = sock
	mode = "host"
	port = listen_port
	last_broadcast = 0
	advertised_ip = detect_lan_ip()

	return true
end

function discovery.start_client(discovery_port)
	discovery.reset()
	local lib = get_socket()

	if not lib then
		return false, last_error or "no socket"
	end

	local listen_port = tonumber(discovery_port) or DEFAULT_PORT
	local ok, sock = pcall(lib.udp4)

	if not ok or not sock then
		return false, "udp4 create failed"
	end

	pcall(sock.setoption, sock, "reuseaddr", true)
	local ok_bind, err = sock:setsockname("0.0.0.0", listen_port)

	if not ok_bind then
		pcall(sock.close, sock)

		return false, "udp listen bind failed: " .. tostring(err)
	end

	pcall(sock.setoption, sock, "broadcast", true)
	pcall(sock.settimeout, sock, 0)
	udp = sock
	mode = "client"
	port = listen_port
	rooms = {}

	return true
end

function discovery.host_publish(info, force)
	if mode ~= "host" or not udp then
		return false
	end

	local now = now_ts()

	if not force and now - last_broadcast < BROADCAST_INTERVAL then
		return false
	end

	last_broadcast = now
	info = info or {}
	info.ip = info.ip or advertised_ip
	local encoded = encode_room(info)

	-- 局域网广播 + 本机回环兜底（接收端按游戏端口去重）
	pcall(udp.sendto, udp, encoded, "255.255.255.255", port)
	pcall(udp.sendto, udp, encoded, "127.0.0.1", port)

	return true
end

function discovery.poll()
	if mode ~= "client" or not udp then
		return rooms
	end

	local now = now_ts()
	local count = 0

	while count < 32 do
		local data, ip = udp:receivefrom()

		if not data then
			break
		end

		count = count + 1
		local room = decode_room(data)

		if room and ip then
			local best_ip = pick_better_ip(ip, room.advertised_ip)
			room.ip = best_ip
			room.port = room.port
			room.last_seen = now
			room.seen_at = now
			-- 同一游戏端口去重，保留质量更高的地址（物理网卡 > 回环/虚拟网卡）
			local existing = rooms[room.port]

			if existing and discovery.rank_ipv4(existing.ip) > discovery.rank_ipv4(room.ip) then
				existing.name = room.name
				existing.host_name = room.host_name
				existing.level_idx = room.level_idx
				existing.connected = room.connected
				existing.last_seen = now
				existing.seen_at = now
			else
				rooms[room.port] = room
			end
		end
	end

	for game_port, room in pairs(rooms) do
		if now - (room.last_seen or 0) > ROOM_TTL then
			rooms[game_port] = nil
		end
	end

	return rooms
end

function discovery.get_rooms()
	local out = {}

	for game_port, room in pairs(rooms) do
		out[#out + 1] = {
			name = room.name,
			host_name = room.host_name,
			ip = room.ip,
			advertised_ip = room.advertised_ip,
			port = game_port,
			level_idx = room.level_idx,
			connected = room.connected,
			max_players = room.max_players,
			last_seen = room.last_seen
		}
	end

	table.sort(out, function(a, b)
		return (a.port or 0) < (b.port or 0)
	end)

	return out
end

function discovery.get_mode()
	return mode or ""
end

return discovery
