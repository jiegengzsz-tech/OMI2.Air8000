-- UART bridge between Air8000 and ESP32-S3.
-- Frame: AA 55 | SEQ(2) | LEN(2) | DATA | CRC16(seq+len+data)
-- Command frames use SEQ=0xFFFE and DATA=CMD(1)+PAYLOAD.

local bridge = {}

local UART_ID = 1
local BAUD = 921600
local TX_CHUNK_SIZE = 512
local TX_FRAME_MS = math.ceil((6 + TX_CHUNK_SIZE + 2) * 10 * 1000 / BAUD)
local TX_Q_MAX = 200
local UPLINK_Q_MAX = 200

local rx_buf = ""
local tx_seq = 0
local tx_q = {}
local tx_pending_end = false
local tx_stream_active = false
local uart_ready = false
local esp_file_set = {}

local uplink_q = {}
local total_frames = 0
local total_bytes = 0
local ws_send_count = 0
local is_receiving = false
local pcm_uplink_pending_unbusy = false

local function crc16_ccitt(data)
    local crc = 0xFFFF
    for i = 1, #data do
        crc = crc ~ (data:byte(i) << 8)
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

local function pack_u16(v)
    return string.char((v >> 8) & 0xFF, v & 0xFF)
end

local function make_frame(seq, data)
    data = data or ""
    local head_no_sync = pack_u16(seq) .. pack_u16(#data)
    local crc = crc16_ccitt(head_no_sync .. data)
    return string.char(0xAA, 0x55) .. head_no_sync .. data .. pack_u16(crc)
end

local function send_frame_now(data)
    if not uart_ready or not data or #data == 0 then return false end
    uart.write(UART_ID, make_frame(tx_seq, data))
    tx_seq = (tx_seq + 1) & 0xFFFE
    if tx_seq == 0 then tx_seq = 1 end
    return true
end

local function send_cmd_frame(cmd, payload)
    if not uart_ready then
        log.warn("uart_bridge", "uart not ready, drop cmd", cmd)
        return false
    end
    payload = payload or ""
    uart.write(UART_ID, make_frame(0xFFFE, string.char(cmd) .. payload))
    return true
end

local function parse_esp_file_list(payload)
    local files = {}
    payload = payload or ""
    for name in payload:gmatch("([^\r\n]+)") do
        name = name:match("^%s*(.-)%s*$")
        if name and #name > 0 then
            table.insert(files, { name = name })
        end
    end
    return files
end

local function publish_esp_file_list(payload)
    local files = parse_esp_file_list(payload)
    esp_file_set = {}
    for _, file in ipairs(files) do
        if file.name then esp_file_set[file.name:lower()] = true end
    end
    _G.esp_tf_file_set = esp_file_set
    _G.esp_tf_files_ready = true
    log.info("uart_bridge", "ESP TF list", #files)
    sys.publish("ESP_TF_FILE_LIST", files)
    sys.publish("UI_REFRESH")
end

local function make_ws_header(payload_len)
    return string.char(
        0x7E, 0x00, 3,
        (payload_len >> 24) & 0xFF,
        (payload_len >> 16) & 0xFF,
        (payload_len >> 8) & 0xFF,
        payload_len & 0xFF,
        0x00, 0x00
    )
end

local function ws_send_pcm_chunk(pcm_data)
    local client = _G.ws_audio_client
    if not client or not pcm_data or #pcm_data == 0 then return end
    ws_send_count = ws_send_count + 1
    if _G.ws_audio_make_packet then
        client:send(_G.ws_audio_make_packet(3, pcm_data))
    else
        client:send(make_ws_header(#pcm_data) .. pcm_data)
    end
end

local function forward_pcm(pcm_data)
    if not pcm_data or #pcm_data == 0 then return end
    if #uplink_q >= UPLINK_Q_MAX then
        table.remove(uplink_q, 1)
        log.warn("uart_bridge", "uplink queue full, drop oldest", #uplink_q)
    end
    table.insert(uplink_q, pcm_data)
    sys.publish("UPLINK_PCM")
end

local function handle_cmd_frame(data_part)
    if not data_part or #data_part < 1 then return end
    local cmd = data_part:byte(1)
    local payload = data_part:sub(2)

    if cmd == 0x81 then
        publish_esp_file_list(payload)
    elseif cmd == 0x82 and #payload > 0 then
        esp_file_set[payload:lower()] = true
        _G.esp_tf_file_set = esp_file_set
        log.info("uart_bridge", "ESP file ready", payload)
        sys.publish("ESP_FILE_READY", payload)
        sys.publish("UI_REFRESH")
    elseif cmd == 0x83 and #payload > 0 then
        log.warn("uart_bridge", "ESP file failed", payload)
        sys.publish("ESP_FILE_FAILED", payload)
    elseif cmd == 0x01 then
        sys.publish("UART_CMD_LIST_FILES")
    elseif cmd == 0x02 and #payload > 0 then
        sys.publish("UART_CMD_PLAY", payload)
    elseif cmd == 0x03 then
        sys.publish("UART_CMD_STOP")
    else
        log.warn("uart_bridge", "unknown cmd", cmd, #payload)
    end
end

local function parse_frames()
    while true do
        local sync = rx_buf:find("\xAA\x55", 1, true)
        if not sync then
            rx_buf = (#rx_buf > 0) and rx_buf:sub(-1) or ""
            return
        end
        if sync > 1 then rx_buf = rx_buf:sub(sync) end
        if #rx_buf < 8 then return end

        local seq = (rx_buf:byte(3) << 8) | rx_buf:byte(4)
        local data_len = (rx_buf:byte(5) << 8) | rx_buf:byte(6)
        local frame_len = 6 + data_len + 2
        if #rx_buf < frame_len then return end

        local data_part = (data_len > 0) and rx_buf:sub(7, 6 + data_len) or ""
        local rx_crc = (rx_buf:byte(7 + data_len) << 8) | rx_buf:byte(8 + data_len)
        rx_buf = rx_buf:sub(frame_len + 1)

        local calc_crc = crc16_ccitt(pack_u16(seq) .. pack_u16(data_len) .. data_part)
        if rx_crc ~= calc_crc then
            log.warn("uart_bridge", "crc mismatch", seq, data_len, rx_crc, calc_crc)
        elseif seq == 0xFFFF then
            pcm_uplink_pending_unbusy = true
            sys.publish("UPLINK_PCM")
            log.info("uart_bridge", "pcm done", total_frames, total_bytes, ws_send_count)
            is_receiving = false
            sys.publish("UART_PCM_DONE", total_bytes, total_frames)
            total_frames = 0
            total_bytes = 0
            ws_send_count = 0
        elseif seq == 0xFFFE then
            handle_cmd_frame(data_part)
        else
            if not is_receiving then
                is_receiving = true
                sys.publish("UART_PCM_UPLINK_BUSY", true)
                log.info("uart_bridge", "pcm uplink start")
            end
            total_frames = total_frames + 1
            total_bytes = total_bytes + data_len
            forward_pcm(data_part)
        end
    end
end

sys.taskInit(function()
    while true do
        if #tx_q == 0 then
            sys.waitUntil("TX_Q_HAS_DATA")
        end
        while #tx_q > 0 do
            send_frame_now(table.remove(tx_q, 1))
            sys.wait(TX_FRAME_MS)
        end
        if tx_pending_end then
            tx_pending_end = false
            tx_stream_active = false
            uart.write(UART_ID, make_frame(0xFFFF, ""))
            tx_seq = 0
            log.info("uart_bridge", "audio downlink end")
        end
    end
end)

sys.taskInit(function()
    while true do
        if #uplink_q == 0 then
            sys.waitUntil("UPLINK_PCM")
        end
        while #uplink_q > 0 do
            ws_send_pcm_chunk(table.remove(uplink_q, 1))
            if #uplink_q > 0 then sys.wait(0) end
        end
        if pcm_uplink_pending_unbusy then
            pcm_uplink_pending_unbusy = false
            sys.publish("UART_PCM_UPLINK_BUSY", false)
        end
    end
end)

function bridge.send_audio(audio_data)
    if not uart_ready or not audio_data or #audio_data == 0 then return false end
    if #tx_q >= TX_Q_MAX then
        table.remove(tx_q, 1)
        log.warn("uart_bridge", "tx queue full, drop oldest", #tx_q)
    end
    if not tx_stream_active then
        tx_stream_active = true
        tx_seq = 0
    end
    table.insert(tx_q, audio_data)
    sys.publish("TX_Q_HAS_DATA")
    return true
end

function bridge.send_audio_end()
    tx_pending_end = true
    sys.publish("TX_Q_HAS_DATA")
end

function bridge.send_file(path)
    if not io.exists(path) then
        log.error("uart_bridge", "file not found", path)
        return false
    end
    sys.taskInit(function()
        local fh = io.open(path, "rb")
        if not fh then
            log.error("uart_bridge", "open failed", path)
            return
        end
        while true do
            local chunk = fh:read(TX_CHUNK_SIZE)
            if not chunk or #chunk == 0 then break end
            while #tx_q >= TX_Q_MAX do sys.wait(TX_FRAME_MS) end
            bridge.send_audio(chunk)
        end
        fh:close()
        bridge.send_audio_end()
    end)
    return true
end

function bridge.abort_send()
    tx_q = {}
    tx_pending_end = false
    tx_stream_active = false
    tx_seq = 0
end

function bridge.reset_tx()
    bridge.abort_send()
end

function bridge.is_sending()
    return tx_stream_active or #tx_q > 0
end

function bridge.is_ready()
    return uart_ready
end

function bridge.request_esp_file_list()
    if _G.audio_downloader and _G.audio_downloader.is_transfer_busy and _G.audio_downloader.is_transfer_busy() then
        log.warn("uart_bridge", "skip ESP TF list during file transfer")
        return false
    end
    log.info("uart_bridge", "request ESP TF list")
    return send_cmd_frame(0x01)
end

function bridge.has_esp_file(filename)
    if not filename then return false end
    return esp_file_set[filename:lower()] == true
end

function bridge.play_esp_file(filename)
    if not filename or #filename == 0 then return false end
    if _G.audio_downloader and _G.audio_downloader.is_transfer_busy and _G.audio_downloader.is_transfer_busy() then
        log.warn("uart_bridge", "skip play during file transfer", filename)
        return false
    end
    log.info("uart_bridge", "play ESP TF file", filename)
    return send_cmd_frame(0x02, filename)
end

function bridge.stop_esp_playback()
    if _G.audio_downloader and _G.audio_downloader.is_transfer_busy and _G.audio_downloader.is_transfer_busy() then
        log.warn("uart_bridge", "skip stop during file transfer")
        return false
    end
    log.info("uart_bridge", "stop ESP playback")
    return send_cmd_frame(0x03)
end

function bridge.set_esp_volume(vol)
    vol = math.max(0, math.min(100, tonumber(vol) or 0))
    if _G.audio_downloader and _G.audio_downloader.is_transfer_busy and _G.audio_downloader.is_transfer_busy() then
        log.warn("uart_bridge", "skip set volume during file transfer", vol)
        return false
    end
    log.info("uart_bridge", "set ESP volume", vol)
    return send_cmd_frame(0x04, string.char(vol))
end

sys.taskInit(function()
    log.info("uart_bridge", "init UART1 after 3s")
    sys.wait(3000)

    local result = uart.setup(UART_ID, BAUD, 8, 1, uart.NONE)
    log.info("uart_bridge", "UART1 setup", result, "baud", BAUD)
    if result ~= 0 then
        log.error("uart_bridge", "UART1 setup failed")
        return
    end

    uart_ready = true
    log.info("uart_bridge", "UART1 ready")

    uart.on(UART_ID, "receive", function()
        sys.publish("UART1_RX")
    end)

    sys.wait(500)
    bridge.request_esp_file_list()

    while true do
        sys.waitUntil("UART1_RX", 5000)
        while true do
            local data = uart.read(UART_ID, 4096)
            if not data or #data == 0 then break end
            rx_buf = rx_buf .. data
        end
        parse_frames()
        if #rx_buf > 200000 then
            log.warn("uart_bridge", "rx buffer too large, clear", #rx_buf)
            rx_buf = ""
        end
    end
end)

_G.uart_bridge = bridge
return bridge
