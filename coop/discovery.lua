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
		max_players = 3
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
		max_players = tonumber(msg.max_players) or 3
	}
end

function discovery.reset()
	if udp then
		pcall(udp.close, udp)
	end

	udp = nil
	mode = nil
	last_broadcast = 0
	rooms = {}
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
			room.ip = ip
			room.port = room.port
			room.last_seen = now
			room.seen_at = now
			-- 同一游戏端口去重，保留最新来源地址
			rooms[room.port] = room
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
