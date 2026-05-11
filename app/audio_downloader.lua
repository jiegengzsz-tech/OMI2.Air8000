-- Download MP3 over WiFi/HTTP and stream it directly to ESP32 over UART.
-- Air8000 does not need a TF card for this path.

local downloader = {}
local httpplus = require "httpplus"
local http_lock = require "http_lock"

local UART_ID = 1
local CHUNK_SIZE = 512
local START_NAME_SIZE = 64

local CMD_START = 0x01
local CMD_DATA = 0x02
local CMD_END = 0x03
local CMD_ABORT = 0x04
local transfer_busy = false
local TRANSFER_SETTLE_MS = 1500

local function acquire_transfer(owner, timeout_ms)
    local deadline = (mcu.ticks() or 0) + (timeout_ms or 60000)
    while transfer_busy do
        if (mcu.ticks() or 0) >= deadline then
            log.warn("downloader", "transfer busy timeout", owner or "")
            return false
        end
        sys.wait(100)
    end
    transfer_busy = true
    return true
end

local function release_transfer()
    transfer_busy = false
end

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

local function normalize_target_name(filename)
    filename = tostring(filename or "audio.mp3")
    local prefix = ""
    local leaf = filename

    if filename:sub(1, 7):upper() == "CONFIG/" then
        prefix = "CONFIG/"
        leaf = filename:sub(8)
    end

    leaf = leaf:gsub("[/\\:%*%?\"<>|%c%s]+", "_")
    if leaf == "" then
        leaf = "audio.mp3"
    end

    if #prefix + #leaf >= START_NAME_SIZE then
        local keep = START_NAME_SIZE - #prefix
        if keep < 1 then
            keep = 1
        end
        leaf = leaf:sub(1, keep)
    end

    return prefix .. leaf
end

local function pad_start_filename(filename)
    filename = normalize_target_name(filename)
    return filename .. string.rep("\0", START_NAME_SIZE - #filename)
end

local function send_frame(cmd, data)
    uart.write(UART_ID, make_frame(cmd, data or ""))
end

local function send_start(filename)
    send_frame(CMD_START, pad_start_filename(filename))
    sys.wait(50)
end

local function send_data_stream(data, state, opts)
    if not data or #data == 0 then return true end
    opts = opts or {}
    local chunk_size = tonumber(opts.chunk_size) or CHUNK_SIZE
    local per_chunk_wait = tonumber(opts.per_chunk_wait) or 2
    local burst_every = tonumber(opts.burst_every) or 20
    local burst_wait = tonumber(opts.burst_wait) or 10
    local offset = 1
    while offset <= #data do
        local chunk = data:sub(offset, offset + chunk_size - 1)
        send_frame(CMD_DATA, chunk)
        state.total = state.total + #chunk
        state.frames = state.frames + 1
        offset = offset + #chunk

        if burst_every > 0 and state.frames % burst_every == 0 then
            log.info("downloader", "uart sent", state.total, "bytes")
            sys.wait(burst_wait)
        else
            sys.wait(per_chunk_wait)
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
    local owner = "audio_downloader"
    local locked = false

    log.info("downloader", "stream download", url, "-> ESP", filename)
    if not http_lock.acquire(owner, 60000) then
        log.error("downloader", "http lock timeout", filename)
        return false, state.total
    end
    locked = true
    send_start(filename)

    local code, response = httpplus.request({
        adapter = socket and socket.LWIP_STA or nil,
        url = url,
        method = "GET",
        timeout = 30,
        headers = { ["Connection"] = "close" },
    })

    if code == 200 and response and response.body and send_zbuff_stream(response.body, state) then
        if locked then http_lock.release(owner) end
        send_end()
        log.info("downloader", "stream send done", filename, state.total, "bytes", state.frames, "frames")
        return true, state.total
    end

    if locked then http_lock.release(owner) end
    send_abort()
    log.error("downloader", "stream send failed", filename, "code", code, "bytes", state.total)
    return false, state.total
end

function downloader.fetch_and_send(url, filename)
    sys.taskInit(function()
        filename = normalize_filename(filename)
        log.info("downloader", "fetch mp3", filename)

        if not acquire_transfer("fetch_and_send", 120000) then
            sys.publish("AUDIO_DOWNLOAD_FAIL", filename)
            sys.publish("AUDIO_SEND_FAIL", filename)
            sys.publish("AUDIO_SEND_DONE", false, filename)
            return
        end
        local ok, total = http_stream_to_esp(url, filename)
        release_transfer()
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

        if not acquire_transfer("send_existing", 120000) then
            f:close()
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
        log.info("downloader", "send existing done", filename, state.total, "bytes", state.frames, "frames")
        sys.wait(TRANSFER_SETTLE_MS)
        release_transfer()
        sys.publish("AUDIO_SEND_OK", filename)
        sys.publish("AUDIO_SEND_DONE", true, filename)
    end)
end

function downloader.send_text_content(filename, content, done_event)
    sys.taskInit(function()
        local target_name = normalize_target_name(filename or "text.txt")
        local payload = tostring(content or "")

        log.info("downloader", "send text content", target_name, #payload)
        if not acquire_transfer("send_text_content", 120000) then
            sys.publish("AUDIO_SEND_FAIL", target_name)
            sys.publish("AUDIO_SEND_DONE", false, target_name)
            if done_event and done_event ~= "" then
                sys.publish(done_event, false, target_name, 0)
            end
            return
        end
        send_start(target_name)

        local state = { total = 0, frames = 0 }
        local ok = send_data_stream(payload, state, {
            chunk_size = 256,
            per_chunk_wait = 6,
            burst_every = 16,
            burst_wait = 25,
        })
        if ok then
            send_end()
            log.info("downloader", "send text content done", target_name, state.total, "bytes", state.frames, "frames")
            sys.wait(TRANSFER_SETTLE_MS)
            release_transfer()
            sys.publish("AUDIO_SEND_OK", target_name)
            sys.publish("AUDIO_SEND_DONE", true, target_name)
            if done_event and done_event ~= "" then
                sys.publish(done_event, true, target_name, state.total)
            end
        else
            send_abort()
            release_transfer()
            sys.publish("AUDIO_SEND_FAIL", target_name)
            sys.publish("AUDIO_SEND_DONE", false, target_name)
            if done_event and done_event ~= "" then
                sys.publish(done_event, false, target_name, state.total)
            end
        end
    end)
end

function downloader.is_transfer_busy()
    return transfer_busy
end

_G.audio_downloader = downloader
return downloader
