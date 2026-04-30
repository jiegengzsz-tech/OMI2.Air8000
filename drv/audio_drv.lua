--[[
@module  audio_drv
@summary 音频驱动模块（exaudio 版本）
@version 3.0
@date    2026.04.11
@usage
基于 exaudio 扩展库封装音频功能（ES8311 编解码芯片）
]]

local audio_drv = {}
local exaudio = require "exaudio"

local state = "idle"
local ready = false
local volume = 70
local RECORD_DIR = "/sd/recordings"
local record_path = ""
local RECORD_DURATION = 10
local record_seconds = 0
local record_timer = nil

local function get_dac_delay()
    local ver = rtos.version()
    if ver then
        local n = ver:match("V(%d+)")
        if n and tonumber(n) >= 2026 then return 6 end
    end
    return 600
end

local audio_setup_param = {
    model = "es8311", i2c_id = 0,
    dac_delay = get_dac_delay(), bits_per_sample = 16,
    i2s_sample = 16000,  -- 与 PCM_16000 录音保持一致
}

local function stop_record_timer()
    if record_timer then
        sys.timerStop(record_timer)
        record_timer = nil
        record_seconds = 0
    end
end

local function on_play_done(event)
    if event == exaudio.PLAY_DONE then
        state = "idle"
        sys.publish("AUDIO_STATE_CHANGED")
    end
end

local function on_record_done(event)
    if event == exaudio.RECORD_DONE then
        stop_record_timer()
        if record_path ~= "" then
            local size = io.fileSize(record_path) or 0
            log.info("audio_drv", "录音完成(文件)", record_path, size, "字节")
            sys.publish("AUDIO_RECORD_DONE", record_path, size)
        else
            log.info("audio_drv", "录音完成(流式)")
            sys.publish("AUDIO_RECORD_DONE", "", 0)
        end
        state = "idle"
        sys.publish("AUDIO_STATE_CHANGED")
    end
end

function audio_drv.init()
    if ready then return true end
    if exaudio.setup(audio_setup_param) then
        exaudio.vol(volume)
        ready = true
        log.info("audio_drv", "初始化成功")
        sys.publish("AUDIO_STATE_CHANGED")
        return true
    end
    log.error("audio_drv", "初始化失败")
    return false
end

function audio_drv.is_ready() return ready end
function audio_drv.get_state() return state end
function audio_drv.get_vol() return volume end

function audio_drv.set_vol(vol)
    vol = math.max(0, math.min(100, vol))
    volume = vol
    if ready then exaudio.vol(volume) end
    sys.publish("AUDIO_STATE_CHANGED")
end

function audio_drv.play_file(path)
    if not ready or state == "recording" then return false end
    if state == "playing" then exaudio.play_stop({type = 0}) end
    state = "playing"
    sys.publish("AUDIO_STATE_CHANGED")
    local ok = exaudio.play_start({type = 0, content = path, cbfnc = on_play_done})
    if not ok then state = "idle"; sys.publish("AUDIO_STATE_CHANGED") end
    return ok
end

function audio_drv.play_tts(text)
    if not ready or state == "recording" then return false end
    if state == "playing" then exaudio.play_stop({type = 1}) end
    state = "playing"
    sys.publish("AUDIO_STATE_CHANGED")
    local ok = exaudio.play_start({type = 1, content = text, cbfnc = on_play_done})
    if not ok then state = "idle"; sys.publish("AUDIO_STATE_CHANGED") end
    return ok
end

function audio_drv.stop()
    if state == "playing" then
        exaudio.play_stop({type = 0})
        exaudio.play_stop({type = 1})
        state = "idle"
        sys.publish("AUDIO_STATE_CHANGED")
    elseif state == "recording" then
        audio_drv.record_stop()
    end
end

function audio_drv.record_start()
    if not ready then return false end
    if state ~= "idle" then audio_drv.stop() end
    if not (tfcard_app and tfcard_app.is_mounted()) then
        log.warn("audio_drv", "TF卡未挂载")
        return false
    end
    if not io.dexist(RECORD_DIR) then io.mkdir(RECORD_DIR) end
    local t = os.date("*t")
    -- 尝试录 PCM，失败则回退到 AMR
    record_path = string.format("%s/rec_%04d%02d%02d_%02d%02d%02d.pcm",
        RECORD_DIR, t.year, t.month, t.day, t.hour, t.min, t.sec)
    log.info("audio_drv", "尝试PCM录音", record_path)
    exaudio.mic_vol(60)
    state = "recording"
    record_seconds = 0
    sys.publish("AUDIO_STATE_CHANGED")
    record_timer = sys.timerLoopStart(function()
        if state == "recording" then
            record_seconds = record_seconds + 1
            sys.publish("AUDIO_STATE_CHANGED")
        end
    end, 1000)

    -- 尝试 PCM_16000 格式
    local ok = exaudio.record_start({
        format = exaudio.PCM_16000, time = RECORD_DURATION,
        path = record_path, cbfnc = on_record_done,
    })
    if ok then
        log.info("audio_drv", "PCM_16000录音启动成功")
        return true
    end

    -- PCM 失败，回退 AMR
    log.warn("audio_drv", "PCM_16000不支持，回退AMR")
    record_path = record_path:gsub("%.pcm$", ".amr")
    ok = exaudio.record_start({
        format = exaudio.AMR_NB, time = RECORD_DURATION,
        path = record_path, cbfnc = on_record_done,
    })
    if not ok then
        stop_record_timer()
        state = "idle"
        sys.publish("AUDIO_STATE_CHANGED")
    end
    return ok
end

function audio_drv.record_stop()
    if state == "recording" then
        exaudio.record_stop()
        stop_record_timer()
        state = "idle"
        sys.publish("AUDIO_STATE_CHANGED")
    end
end

-- 流式 PCM 录音（不存文件，通过回调实时获取数据）
-- stream_cb(zbuf, len) 会被反复调用，传入 PCM 数据
function audio_drv.record_pcm_stream_start(stream_cb)
    if not ready then return false end
    if state ~= "idle" then audio_drv.stop() end

    log.info("audio_drv", "开始流式PCM录音")
    exaudio.mic_vol(60)
    state = "recording"
    record_seconds = 0
    record_path = ""
    sys.publish("AUDIO_STATE_CHANGED")

    record_timer = sys.timerLoopStart(function()
        if state == "recording" then
            record_seconds = record_seconds + 1
            sys.publish("AUDIO_STATE_CHANGED")
        end
    end, 1000)

    -- path 传函数 = 流式录音，回调返回 zbuf 和长度
    local ok = exaudio.record_start({
        format = exaudio.PCM_16000,
        time = RECORD_DURATION,
        path = stream_cb,
        cbfnc = on_record_done,
    })
    if not ok then
        log.error("audio_drv", "流式PCM录音启动失败")
        stop_record_timer()
        state = "idle"
        sys.publish("AUDIO_STATE_CHANGED")
    else
        log.info("audio_drv", "流式PCM录音启动成功")
    end
    return ok
end

function audio_drv.get_record_seconds() return record_seconds end
function audio_drv.get_record_path() return record_path end
function audio_drv.get_record_dir() return RECORD_DIR end

function audio_drv.play_record()
    if record_path ~= "" and io.exists(record_path) and io.fileSize(record_path) > 0 then
        return audio_drv.play_file(record_path)
    end
    return false
end

function audio_drv.play_record_file(path)
    if path and io.exists(path) and (io.fileSize(path) or 0) > 0 then
        return audio_drv.play_file(path)
    end
    return false
end

function audio_drv.list_records()
    local files = {}
    if not io.dexist(RECORD_DIR) then return files end
    local ret, list = io.lsdir(RECORD_DIR, 50, 0)
    if ret and list then
        for _, f in ipairs(list) do
            if f.type == 0 and (f.name:match("%.amr$") or f.name:match("%.pcm$")) then
                table.insert(files, {name = f.name, path = RECORD_DIR .. "/" .. f.name, size = f.size or 0})
            end
        end
        table.sort(files, function(a, b) return a.name > b.name end)
    end
    return files
end

function audio_drv.delete_record(path)
    if path and io.exists(path) then
        os.remove(path)
        sys.publish("AUDIO_STATE_CHANGED")
        return true
    end
    return false
end

sys.taskInit(function()
    sys.wait(1000)
    audio_drv.init()
end)

return audio_drv
