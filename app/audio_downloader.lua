-- Download MP3 over WiFi/HTTP and stream it directly to ESP32 over UART.
-- Air8000 does not need a TF card for this path.

local downloader = {}
local httpplus = require "httpplus"

local UART_ID = 1
local CHUNK_SIZE = 512
local START_NAME_SIZE = 64

local CMD_START = 0x01
local CMD_DATA = 0x02
local CMD_END = 0x03
local CMD_ABORT = 0x04

local function crc16(data)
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

local function make_frame(cmd, data)
    data = data or ""
    local len = #data
    local header = string.char(0xAA, 0xBB, cmd, (len >> 8) & 0xFF, len & 0xFF)
    local crc = crc16(header:sub(3) .. data)
    return header .. data .. string.char((crc >> 8) & 0xFF, crc & 0xFF)
end

local function normalize_filename(filename)
    filename = tostring(filename or "audio.mp3")
    filename = filename:gsub("[/\\:%*%?\"<>|%c%s]+", "_")
    if filename == "" then filename = "audio.mp3" end
    if not filename:lower():match("%.mp3$") then
        filename = filename .. ".mp3"
    end
    if #filename >= START_NAME_SIZE then
        filename = filename:sub(1, START_NAME_SIZE - 5) .. ".mp3"
    end
    return filename
end

local function pad_start_filename(filename)
    filename = normalize_filename(filename)
    return filename .. string.rep("\0", START_NAME_SIZE - #filename)
end

local function send_frame(cmd, data)
    uart.write(UART_ID, make_frame(cmd, data or ""))
end

local function send_start(filename)
    send_frame(CMD_START, pad_start_filename(filename))
    sys.wait(50)
end

local function send_data_stream(data, state)
    if not data or #data == 0 then return true end
    local offset = 1
    while offset <= #data do
        local chunk = data:sub(offset, offset + CHUNK_SIZE - 1)
        send_frame(CMD_DATA, chunk)
        state.total = state.total + #chunk
        state.frames = state.frames + 1
        offset = offset + CHUNK_SIZE

        if state.frames % 20 == 0 then
            log.info("downloader", "uart sent", state.total, "bytes")
            sys.wait(10)
        else
            sys.wait(2)
        end
    end
    return true
end

local function send_zbuff_stream(body, state)
    if not body then return false end

    if type(body) == "string" then
        return send_data_stream(body, state)
    end

    if body.toStr and body.used then
        local total = body:used()
        local offset = 0
        while offset < total do
            local n = total - offset
            if n > CHUNK_SIZE then n = CHUNK_SIZE end
            local chunk = body:toStr(offset, n)
            if not chunk or #chunk == 0 then break end
            send_data_stream(chunk, state)
            offset = offset + n
        end
        return state.total > 0
    end

    if body.query then
        local data = body:query()
        return send_data_stream(data, state)
    end

    return false
end

local function send_end()
    send_frame(CMD_END, "")
    sys.wait(100)
end

local function send_abort()
    send_frame(CMD_ABORT, "")
    sys.wait(50)
end

local function http_stream_to_esp(url, filename)
    local state = { total = 0, frames = 0 }

    log.info("downloader", "stream download", url, "-> ESP", filename)
    send_start(filename)

    local code, response = httpplus.request({
        url = url,
        timeout = 30,
        headers = { ["Connection"] = "close" },
    })

    if code == 200 and response and response.body and send_zbuff_stream(response.body, state) then
        send_end()
        log.info("downloader", "stream send done", filename, state.total, "bytes", state.frames, "frames")
        return true, state.total
    end

    send_abort()
    log.error("downloader", "stream send failed", filename, "code", code, "bytes", state.total)
    return false, state.total
end

function downloader.fetch_and_send(url, filename)
    sys.taskInit(function()
        filename = normalize_filename(filename)
        log.info("downloader", "fetch mp3", filename)

        local ok, total = http_stream_to_esp(url, filename)
        if ok then
            sys.publish("AUDIO_DOWNLOAD_OK", filename, total)
            sys.publish("AUDIO_SEND_OK", filename)
            sys.publish("AUDIO_SEND_DONE", true, filename)
        else
            sys.publish("AUDIO_DOWNLOAD_FAIL", filename)
            sys.publish("AUDIO_SEND_FAIL", filename)
            sys.publish("AUDIO_SEND_DONE", false, filename)
        end
    end)
end

function downloader.send_existing(filepath, filename)
    sys.taskInit(function()
        filename = normalize_filename(filename or filepath)
        local f = io.open(filepath, "rb")
        if not f then
            sys.publish("AUDIO_SEND_DONE", false, filename)
            return
        end

        local state = { total = 0, frames = 0 }
        send_start(filename)
        while true do
            local data = f:read(CHUNK_SIZE)
            if not data or #data == 0 then break end
            send_data_stream(data, state)
        end
        f:close()
        send_end()
        sys.publish("AUDIO_SEND_OK", filename)
        sys.publish("AUDIO_SEND_DONE", true, filename)
    end)
end

_G.audio_downloader = downloader
return downloader
