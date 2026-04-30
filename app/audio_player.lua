-- Air8000 TF-card PCM player for ESP32 speaker output.
-- ESP32 sends command frames over UART1:
--   0x01 list files, 0x02 play file, 0x03 stop.
-- Air8000 replies with:
--   0x81 newline-separated file names, or streams raw PCM frames.

local player = {}

local UART_ID = 1
local AUDIO_DIR = "/sd/audio"
local CHUNK_SIZE = 512
local UART_BURST_FRAMES = 16

local is_playing = false
local play_generation = 0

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

local function make_pcm_frame(seq, data)
    local len = #data
    local header = string.char(
        0xAA, 0x55,
        (seq >> 8) & 0xFF, seq & 0xFF,
        (len >> 8) & 0xFF, len & 0xFF
    )
    local crc = crc16(header:sub(3) .. data)
    return header .. data .. string.char((crc >> 8) & 0xFF, crc & 0xFF)
end

local function make_end_frame()
    local header = string.char(0xAA, 0x55, 0xFF, 0xFF, 0x00, 0x00)
    local crc = crc16(header:sub(3))
    return header .. string.char((crc >> 8) & 0xFF, crc & 0xFF)
end

local function make_cmd_frame(cmd, payload)
    payload = payload or ""
    local data = string.char(cmd) .. payload
    local len = #data
    local header = string.char(
        0xAA, 0x55,
        0xFF, 0xFE,
        (len >> 8) & 0xFF, len & 0xFF
    )
    local crc = crc16(header:sub(3) .. data)
    return header .. data .. string.char((crc >> 8) & 0xFF, crc & 0xFF)
end

local function send_end_frame()
    uart.write(UART_ID, make_end_frame())
end

function player.stop()
    if is_playing then
        play_generation = play_generation + 1
        is_playing = false
        send_end_frame()
        sys.publish("AUDIO_PLAY_STOP")
    end
end

function player.is_playing()
    return is_playing
end

function player.play(path)
    if is_playing then
        player.stop()
    end

    play_generation = play_generation + 1
    local generation = play_generation

    sys.taskInit(function()
        local f = io.open(path, "rb")
        if not f then
            log.error("audio_player", "open failed", path)
            send_end_frame()
            sys.publish("AUDIO_PLAY_FAIL", path)
            return
        end

        local file_size = f:seek("end")
        f:seek("set", 0)
        is_playing = true
        sys.publish("AUDIO_PLAY_START", path)
        log.info("audio_player", "play start", path, file_size or 0)

        local seq = 0
        local total_sent = 0
        local burst_count = 0

        while is_playing and generation == play_generation do
            local chunk = f:read(CHUNK_SIZE)
            if not chunk or #chunk == 0 then
                break
            end

            uart.write(UART_ID, make_pcm_frame(seq, chunk))
            seq = (seq + 1) & 0xFFFF
            if seq >= 0xFFFE then
                seq = 0
            end
            total_sent = total_sent + #chunk
            burst_count = burst_count + 1
            if burst_count >= UART_BURST_FRAMES then
                burst_count = 0
                sys.wait(1)
            end
        end

        f:close()

        if generation == play_generation then
            send_end_frame()
            is_playing = false
            sys.publish("AUDIO_PLAY_DONE", path)
        end

        log.info("audio_player", "play done", path, total_sent, seq)
    end)

    return true
end

function player.list(dir)
    dir = dir or AUDIO_DIR
    local files = {}
    local ok, list

    if io.lsdir then
        ok, list = io.lsdir(dir, 50, 0)
    end

    if ok and type(list) == "table" then
        for _, item in ipairs(list) do
            local name = type(item) == "table" and item.name or (type(item) == "string" and item or nil)
            local size = type(item) == "table" and (item.size or 0) or 0
            if name and name:lower():match("%.pcm$") then
                table.insert(files, {name = name, path = dir .. "/" .. name, size = size})
            end
        end
    elseif os and os.listdir then
        local ret = os.listdir(dir)
        if type(ret) == "table" then
            for _, item in ipairs(ret) do
                local name = type(item) == "table" and (item.name or item[1]) or item
                local size = type(item) == "table" and (item.size or 0) or 0
                if type(name) == "string" and name:lower():match("%.pcm$") then
                    table.insert(files, {name = name, path = dir .. "/" .. name, size = size})
                end
            end
        end
    end

    table.sort(files, function(a, b) return a.name < b.name end)
    log.info("audio_player", "pcm files", #files)
    return files
end

local function send_file_list()
    local files = player.list(AUDIO_DIR)
    local names = {}
    for _, f in ipairs(files) do
        table.insert(names, f.name)
    end
    uart.write(UART_ID, make_cmd_frame(0x81, table.concat(names, "\n") .. (#names > 0 and "\n" or "")))
    log.info("audio_player", "file list sent", #files)
end

sys.subscribe("UART_CMD_LIST_FILES", function()
    send_file_list()
end)

sys.subscribe("UART_CMD_PLAY", function(filename)
    if type(filename) ~= "string" or filename == "" then
        send_end_frame()
        return
    end
    if filename:find("/", 1, true) or filename:find("\\", 1, true) then
        log.warn("audio_player", "reject unsafe filename", filename)
        send_end_frame()
        return
    end
    player.play(AUDIO_DIR .. "/" .. filename)
end)

sys.subscribe("UART_CMD_STOP", function()
    player.stop()
end)

_G.audio_player = player
return player
