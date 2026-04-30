-- WiFi WebSocket audio client.
-- Frame format: 7E | CMD(2, BE) | LEN(4, BE) | CRC16(payload, BE) | payload

local ws_audio = {}

local CMD_PING = 1
local CMD_AUDIO_TRANSMIT = 3
local CMD_AUDIO_LIST_REQ = 9
local CMD_AUDIO_LIST_RESP = 10

local CHUNK_SIZE = 1280
local SERVER_BASE = "ws://192.168.7.31:9009/ws?uuid="
local DEVICE_UUID = "H11NR25788888888"
local HEARTBEAT_INTERVAL = 15000

local ws_client = nil
local ws_connected = false
local is_recording = false
local is_sending = false
local send_count = 0
local syncing_audio = false

wifi_ws_status = "init"

local function crc16(data)
    local crc = 0
    data = data or ""
    for i = 1, #data do
        crc = ((crc ~ (data:byte(i) << 8)) & 0xFFFF)
        for _ = 1, 8 do
            if (crc & 0x8000) ~= 0 then
                crc = ((crc << 1) ~ 0x1021) & 0xFFFF
            else
                crc = (crc << 1) & 0xFFFF
            end
        end
    end
    return crc
end

local function u16be(v)
    return string.char((v >> 8) & 0xFF, v & 0xFF)
end

local function u32be(v)
    return string.char((v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
end

local function make_packet(cmd, payload)
    payload = payload or ""
    return string.char(0x7E) .. u16be(cmd) .. u32be(#payload) .. u16be(crc16(payload)) .. payload
end

local function parse_packet(data)
    if not data or #data < 9 then return nil, "short" end
    if data:byte(1) ~= 0x7E then return nil, "bad head" end
    local cmd = (data:byte(2) << 8) | data:byte(3)
    local len = (data:byte(4) << 24) | (data:byte(5) << 16) | (data:byte(6) << 8) | data:byte(7)
    if #data < 9 + len then return nil, "incomplete" end
    local rx_crc = (data:byte(8) << 8) | data:byte(9)
    local payload = len > 0 and data:sub(10, 9 + len) or ""
    local calc_crc = crc16(payload)
    if rx_crc ~= calc_crc then
        return nil, string.format("crc 0x%04X != 0x%04X", rx_crc, calc_crc)
    end
    return cmd, payload
end

local function encode_varint(value)
    local out = {}
    value = value & 0xFFFFFFFF
    while value > 127 do
        out[#out + 1] = string.char((value & 0x7F) | 0x80)
        value = value >> 7
    end
    out[#out + 1] = string.char(value & 0x7F)
    return table.concat(out)
end

local function encode_int32value(value)
    return "\x08" .. encode_varint(value)
end

local function encode_boolvalue(value)
    return "\x08" .. (value and "\x01" or "\x00")
end

local function encode_ping_req()
    local result = {}
    local ts_data = encode_int32value(os.time())
    result[#result + 1] = "\x0A" .. encode_varint(#ts_data) .. ts_data
    local battery_data = encode_int32value(100)
    result[#result + 1] = "\x12" .. encode_varint(#battery_data) .. battery_data
    local charging_data = encode_boolvalue(false)
    result[#result + 1] = "\x1A" .. encode_varint(#charging_data) .. charging_data
    return table.concat(result)
end

local function decode_varint(data, pos, limit)
    local shift = 0
    local value = 0
    limit = limit or #data
    while pos <= limit do
        local b = data:byte(pos)
        pos = pos + 1
        value = value | ((b & 0x7F) << shift)
        if (b & 0x80) == 0 then return value, pos end
        shift = shift + 7
        if shift > 35 then return nil, pos end
    end
    return nil, pos
end

local function skip_pb_field(data, pos, wire_type, limit)
    limit = limit or #data
    if wire_type == 0 then
        local _, next_pos = decode_varint(data, pos, limit)
        return next_pos
    elseif wire_type == 1 then
        return pos + 8
    elseif wire_type == 2 then
        local len, next_pos = decode_varint(data, pos, limit)
        if not len then return limit + 1 end
        return next_pos + len
    elseif wire_type == 5 then
        return pos + 4
    end
    return limit + 1
end

local function decode_audio_info(data)
    local info = {}
    local pos = 1
    while pos <= #data do
        local tag
        tag, pos = decode_varint(data, pos)
        if not tag then break end
        local field = tag >> 3
        local wire = tag & 0x07
        if field == 1 and wire == 2 then
            local len
            len, pos = decode_varint(data, pos)
            info.audio_id = data:sub(pos, pos + len - 1)
            pos = pos + len
        elseif field == 2 and wire == 0 then
            info.version, pos = decode_varint(data, pos)
        elseif field == 3 and wire == 2 then
            local len
            len, pos = decode_varint(data, pos)
            info.url = data:sub(pos, pos + len - 1)
            pos = pos + len
        else
            pos = skip_pb_field(data, pos, wire)
        end
    end
    return info
end

local function decode_audio_list_resp(payload)
    local list = {}
    local pos = 1
    local declared_len = nil
    while pos <= #payload do
        local tag
        tag, pos = decode_varint(payload, pos)
        if not tag then break end
        local field = tag >> 3
        local wire = tag & 0x07
        if field == 1 and wire == 2 then
            local len
            len, pos = decode_varint(payload, pos)
            if not len then break end
            local item = decode_audio_info(payload:sub(pos, pos + len - 1))
            if item and item.url and #item.url > 0 then list[#list + 1] = item end
            pos = pos + len
        elseif field == 2 and wire == 0 then
            declared_len, pos = decode_varint(payload, pos)
        else
            pos = skip_pb_field(payload, pos, wire)
        end
    end
    return list, declared_len
end

local function sanitize_filename(value)
    value = tostring(value or "audio")
    value = value:gsub("[/\\:%*%?\"<>|%c%s]+", "_")
    value = value:gsub("^_+", ""):gsub("_+$", "")
    if value == "" then value = "audio" end
    value = value:gsub("%.[Mm][Pp]3$", ""):gsub("%.[Pp][Cc][Mm]$", "")
    if #value > 59 then value = value:sub(1, 59) end
    value = value .. ".pcm"
    return value
end

local function mp3_transfer_name(pcm_name)
    return tostring(pcm_name or "audio.pcm"):gsub("%.[Pp][Cc][Mm]$", ".mp3")
end

local function esp_has_file(filename)
    local set = _G.esp_tf_file_set
    if set and filename then return set[filename:lower()] == true end
    if _G.uart_bridge and _G.uart_bridge.has_esp_file then
        return _G.uart_bridge.has_esp_file(filename)
    end
    return false
end

local function sync_audio_list(list)
    if syncing_audio then
        log.warn("ws_audio", "audio sync already running")
        return
    end
    syncing_audio = true
    sys.taskInit(function()
        log.info("ws_audio", "sync audio files", #list)
        if _G.uart_bridge and _G.uart_bridge.request_esp_file_list then
            _G.uart_bridge.request_esp_file_list()
            sys.waitUntil("ESP_TF_FILE_LIST", 3000)
        end
        for i, item in ipairs(list) do
            if item.url and #item.url > 0 then
                local pcm_name = sanitize_filename(item.audio_id or ("audio_" .. tostring(i)))
                local tx_name = mp3_transfer_name(pcm_name)
                if esp_has_file(pcm_name) then
                    log.info("ws_audio", "skip existing ESP PCM", i, pcm_name)
                    goto continue
                end
                log.info("ws_audio", "download to ESP", i, tx_name, "target", pcm_name, item.version or 0, item.url)
                if _G.audio_downloader and _G.audio_downloader.fetch_and_send then
                    _G.audio_downloader.fetch_and_send(item.url, tx_name)
                    local ok = sys.waitUntil("AUDIO_SEND_DONE", 300000)
                    if not ok then
                        log.warn("ws_audio", "send timeout or failed", tx_name)
                    elseif ok then
                        local ready, ready_name = sys.waitUntil("ESP_FILE_READY", 120000)
                        if ready and ready_name == pcm_name then
                            log.info("ws_audio", "ESP PCM ready", pcm_name)
                        else
                            log.warn("ws_audio", "ESP PCM ready timeout", pcm_name)
                        end
                    end
                    sys.wait(200)
                else
                    log.error("ws_audio", "audio_downloader not ready")
                    break
                end
            end
            ::continue::
        end
        if _G.uart_bridge and _G.uart_bridge.request_esp_file_list then
            _G.uart_bridge.request_esp_file_list()
        end
        syncing_audio = false
    end)
end

local function handle_audio_list(payload)
    local list, declared_len = decode_audio_list_resp(payload)
    log.info("ws_audio", "audio list resp", #list, "declared", declared_len or -1)
    sys.publish("CLOUD_AUDIO_LIST", list)
    sys.publish("UI_REFRESH")
    if #list > 0 then sync_audio_list(list) end
end

local function handle_ws_recv(data)
    local cmd, payload_or_err = parse_packet(data)
    if not cmd then
        log.warn("ws_audio", "bad ws packet", payload_or_err or "")
        return
    end
    log.info("ws_audio", "recv cmd", cmd, "payload", #payload_or_err)
    if cmd == CMD_AUDIO_LIST_RESP then
        handle_audio_list(payload_or_err)
    else
        sys.publish("WS_AUDIO_PACKET", cmd, payload_or_err)
    end
end

local function ws_event_cb(_, event, data)
    if event == "conack" then
        ws_connected = true
        wifi_ws_status = "connected"
        _G.ws_audio_client = ws_client
        _G.ws_audio_make_packet = make_packet
        log.info("ws_audio", "WS connected")
        sys.publish("WS_AUDIO_CONNECTED")
        sys.publish("WIFI_WS_STATUS_CHANGED")
        sys.taskInit(function()
            sys.wait(500)
            ws_audio.request_audio_list()
        end)
    elseif event == "recv" then
        handle_ws_recv(data)
    elseif event == "disconnect" then
        ws_connected = false
        wifi_ws_status = "disconnected"
        if _G.ws_audio_client == ws_client then _G.ws_audio_client = nil end
        log.warn("ws_audio", "WS disconnected")
        sys.publish("WS_AUDIO_DISCONNECTED")
        sys.publish("WIFI_WS_STATUS_CHANGED")
    elseif event == "error" then
        ws_connected = false
        wifi_ws_status = "error"
        if _G.ws_audio_client == ws_client then _G.ws_audio_client = nil end
        log.error("ws_audio", "WS error", data)
        sys.publish("WS_AUDIO_DISCONNECTED")
        sys.publish("WIFI_WS_STATUS_CHANGED")
    end
end

sys.taskInit(function()
    while not socket.adapter(socket.LWIP_STA) do
        log.info("ws_audio", "wait WiFi")
        sys.waitUntil("IP_READY", 5000)
    end

    while true do
        local url = SERVER_BASE .. DEVICE_UUID
        log.info("ws_audio", "connect", url)
        ws_client = websocket.create(socket.LWIP_STA, url)
        if ws_client then
            ws_client:on(ws_event_cb)
            ws_client:connect()
            sys.waitUntil("WS_AUDIO_CONNECTED", 10000)
        end

        while ws_connected do
            sys.wait(HEARTBEAT_INTERVAL)
            if ws_connected and ws_client then
                ws_client:send(make_packet(CMD_PING, encode_ping_req()))
                log.info("ws_audio", "ping sent")
            end
        end

        if ws_client then
            ws_client:close()
            ws_client = nil
        end
        _G.ws_audio_client = nil
        ws_connected = false
        sys.wait(5000)
    end
end)

local function send_file(path, size)
    if not ws_connected or not ws_client then
        log.error("ws_audio", "WS offline, cannot send file")
        return
    end
    local f = io.open(path, "rb")
    if not f then
        log.error("ws_audio", "open failed", path)
        return
    end
    is_sending = true
    send_count = 0
    sys.publish("AUDIO_STATE_CHANGED")
    while true do
        local chunk = f:read(CHUNK_SIZE)
        if not chunk or #chunk == 0 then break end
        send_count = send_count + 1
        ws_client:send(make_packet(CMD_AUDIO_TRANSMIT, chunk))
        sys.wait(100)
    end
    f:close()
    log.info("ws_audio", "file sent", send_count, size or 0)
    is_sending = false
    sys.publish("AUDIO_STATE_CHANGED")
    if audio_drv and audio_drv.delete_record then audio_drv.delete_record(path) end
end

sys.subscribe("AUDIO_RECORD_DONE", function(path, size)
    if not is_recording then return end
    is_recording = false
    if not path or path == "" then
        sys.publish("AUDIO_STATE_CHANGED")
        return
    end
    if size and size > 0 then sys.taskInit(function() send_file(path, size) end) end
end)

function ws_audio.request_audio_list()
    if not ws_connected or not ws_client then
        log.warn("ws_audio", "WS offline, cannot request audio list")
        return false
    end
    ws_client:send(make_packet(CMD_AUDIO_LIST_REQ, ""))
    log.info("ws_audio", "audio list req sent")
    return true
end

function ws_audio.start()
    if is_recording or is_sending then return false end
    if not audio_drv or not audio_drv.is_ready() then return false end
    if not ws_connected then
        log.warn("ws_audio", "WS offline")
        return false
    end
    is_recording = true
    send_count = 0
    sys.publish("AUDIO_STATE_CHANGED")

    local function on_pcm_data(zbuf, len)
        if not ws_connected or not ws_client then return end
        local pcm_data
        if type(zbuf) == "userdata" then
            pcm_data = zbuf:toStr(0, len or zbuf:used())
        else
            pcm_data = tostring(zbuf)
        end
        if not pcm_data or #pcm_data == 0 then return end
        local offset = 1
        while offset <= #pcm_data do
            local chunk = pcm_data:sub(offset, offset + CHUNK_SIZE - 1)
            send_count = send_count + 1
            ws_client:send(make_packet(CMD_AUDIO_TRANSMIT, chunk))
            offset = offset + CHUNK_SIZE
        end
    end

    local ok = audio_drv.record_pcm_stream_start(on_pcm_data)
    if not ok then ok = audio_drv.record_start() end
    if not ok then
        is_recording = false
        sys.publish("AUDIO_STATE_CHANGED")
    end
    return ok
end

function ws_audio.stop()
    if is_recording and audio_drv then audio_drv.record_stop() end
end

function ws_audio.is_streaming()
    return is_recording or is_sending
end

function ws_audio.is_connected()
    return ws_connected
end

function ws_audio.get_status()
    if is_sending then return "sending:" .. tostring(send_count)
    elseif is_recording then
        local s = audio_drv and audio_drv.get_record_seconds() or 0
        return "record:" .. tostring(s) .. "s"
    elseif ws_connected then return "WS online"
    else return "WS offline" end
end

function ws_audio.make_packet(cmd, payload)
    return make_packet(cmd, payload)
end

_G.ws_audio = ws_audio
return ws_audio
