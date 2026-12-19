-- 局域网联机传输层：封装 lua-enet 的 Host/Client 生命周期、消息编解码、心跳与断线检测。
-- 通道约定：Channel 0 可靠有序（房间/控制/经济/漏怪），Channel 1 不可靠（观战帧，Phase 3 使用）。
local enet = require("enet")
local json = require("lib.json")

local net = {}
net.__index = net

net.DEFAULT_PORT = 22122
net.DEFAULT_CHANNELS = 2
net.CHANNEL_RELIABLE = 0
net.CHANNEL_UNRELIABLE = 1
net.MAX_PEERS = 4

local function encode_message(message)
	if type(message) ~= "table" then
		error("coop.net message must be a table")
	end

	return json.encode(message)
end

local function decode_message(raw)
	if type(raw) ~= "string" or raw == "" then
		return nil, "empty packet"
	end

	local ok, decoded = pcall(json.decode, raw)

	if not ok or type(decoded) ~= "table" then
		return nil, "invalid json packet"
	end

	return decoded
end

--- 创建 Host（P1 房主监听局域网端口）
function net.create_host(port, opts)
	opts = opts or {}

	local listen_port = tonumber(port or opts.port) or net.DEFAULT_PORT

	if listen_port <= 0 or listen_port > 65535 then
		return nil, "invalid port: " .. tostring(port)
	end

	local channels = tonumber(opts.channels) or net.DEFAULT_CHANNELS
	local max_peers = tonumber(opts.max_peers) or net.MAX_PEERS
	local address = opts.address or ("*:" .. tostring(listen_port))

	local ok, host = pcall(enet.host_create, address, max_peers, channels)

	if not ok or not host then
		return nil, "enet host_create failed on " .. address .. ": " .. tostring(host)
	end

	local self = setmetatable({
		host = host,
		mode = "host",
		port = listen_port,
		channels = channels,
		peers = {},
		peer_set = {}
	}, net)

	return self
end

--- 创建 Client 并异步连接 Host
function net.create_client(ip, port, opts)
	opts = opts or {}

	if not ip or ip == "" then
		return nil, "missing host ip"
	end

	local host_ip = tostring(ip):match("^%s*(.-)%s*$")
	local connect_port = tonumber(port or opts.port) or net.DEFAULT_PORT

	if connect_port <= 0 or connect_port > 65535 then
		return nil, "invalid port: " .. tostring(port)
	end

	local channels = tonumber(opts.channels) or net.DEFAULT_CHANNELS
	local ok, host = pcall(enet.host_create, nil, 1, channels)

	if not ok or not host then
		return nil, "enet client host_create failed: " .. tostring(host)
	end

	local address = host_ip .. ":" .. tostring(connect_port)
	local ok_connect, peer = pcall(host.connect, host, address, channels, 0)

	if not ok_connect or not peer then
		pcall(host.destroy, host)

		return nil, "enet connect failed: " .. address
	end

	local self = setmetatable({
		host = host,
		mode = "client",
		host_ip = host_ip,
		port = connect_port,
		channels = channels,
		peers = {},
		peer_set = {},
		server_peer = peer
	}, net)

	return self
end

--- 发送消息到指定 peer。channel 默认 Channel 0 可靠。
function net:send(peer, message, channel, unreliable)
	if not self.host or not peer then
		return false, "no host or peer"
	end

	local ok_encode, raw = pcall(encode_message, message)

	if not ok_encode then
		return false, "encode failed: " .. tostring(raw)
	end

	local ok_state, state = pcall(peer.state, peer)

	if ok_state and state ~= nil and state ~= "connected" then
		return false, "peer not connected: " .. tostring(state)
	end

	local ch = tonumber(channel) or net.CHANNEL_RELIABLE
	local flags = unreliable and "unreliable" or "reliable"
	local ok, sent = pcall(peer.send, peer, raw, ch, flags)

	if not ok or sent == false or sent == nil or (type(sent) == "number" and sent < 0) then
		return false, "send failed: " .. tostring(sent)
	end

	return true
end

--- 广播消息给所有已连接 peer（可排除某个 peer）
function net:broadcast(message, except_peer, channel, unreliable)
	if not self.host then
		return 0
	end

	local sent_count = 0

	for _, peer in ipairs(self.peers) do
		if peer ~= except_peer then
			local connected = true
			local ok_state, state = pcall(peer.state, peer)

			if ok_state and state ~= nil then
				connected = state == "connected"
			end

			if connected and self:send(peer, message, channel, unreliable) then
				sent_count = sent_count + 1
			end
		end
	end

	return sent_count
end

--- 主动断开指定 peer
function net:disconnect_peer(peer, data)
	if not self.host or not peer then
		return
	end

	pcall(peer.disconnect, peer, data or 0)
end

--- 非阻塞轮询 ENet 事件，返回事件列表（已解析 JSON 消息）
function net:poll()
	local events = {}

	if not self.host then
		return events
	end

	local raw_event = self.host:service(0)
	local guard = 0

	while raw_event and guard < 256 do
		guard = guard + 1

		local etype = raw_event.type

		if etype == "connect" then
			if not self.peer_set[raw_event.peer] then
				self.peer_set[raw_event.peer] = true
				self.peers[#self.peers + 1] = raw_event.peer
			end

			events[#events + 1] = {
				type = "connect",
				peer = raw_event.peer
			}
		elseif etype == "disconnect" then
			if self.peer_set[raw_event.peer] then
				self.peer_set[raw_event.peer] = nil

				for i = #self.peers, 1, -1 do
					if self.peers[i] == raw_event.peer then
						table.remove(self.peers, i)
					end
				end
			end

			events[#events + 1] = {
				type = "disconnect",
				peer = raw_event.peer,
				data = raw_event.data
			}
		elseif etype == "receive" then
			local message, err = decode_message(raw_event.data)

			if message then
				events[#events + 1] = {
					type = "receive",
					peer = raw_event.peer,
					channel = raw_event.channel,
					message = message
				}
			else
				events[#events + 1] = {
					type = "receive_invalid",
					peer = raw_event.peer,
					channel = raw_event.channel,
					error = err
				}
			end
		end

		raw_event = self.host:service(0)
	end

	return events
end

--- 获取当前已连接 peer 列表
function net:get_peers()
	local out = {}

	for i = 1, #self.peers do
		out[i] = self.peers[i]
	end

	return out
end

--- 获取 Host 监听地址（测试/调试用）
function net:get_socket_address()
	if not self.host then
		return nil
	end

	return self.host:get_socket_address()
end

--- 销毁 ENet Host
function net:destroy()
	if not self.host then
		return
	end

	local host = self.host
	self.host = nil
	self.peers = {}
	self.peer_set = {}
	self.server_peer = nil

	pcall(host.destroy, host)
end

return net
