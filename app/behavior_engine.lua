--[[
@module  behavior_engine
@summary AI 玩伴行为引擎（移植自参考工程 main.lua）
@version 1.0
@date    2026.04.20
@usage
核心业务逻辑：状态机、灵魂状态、孵化、PAD 情绪、亲密度
替换 ai_module C 桥接为 LuatOS 原生 API + WS 通信
]]

local engine = {}

-- ========== JSON 库兼容 ==========
local JSON = json or cjson
if not JSON then
    -- 最小化 fallback，避免崩溃
    JSON = {
        encode = function(t) return tostring(t) end,
        decode = function(s) return nil end,
    }
    log.warn("engine", "JSON 库不可用，持久化功能受限")
end

-- ========== 设备状态码 ==========
engine.STATE = {
    Online           = 1000,
    LowPower         = 1001,
    Offline          = 2000,
    OfflineStandby   = 2001,
    OfflineExchange  = 2002,
    OfflineLowPower  = 2003,
    OfflineEmotion   = 2004,
    OfflineMemory    = 2005,
    OfflineContract  = 2006,
    OfflineSchedule  = 2007,
    OfflineRun       = 2100,
    NoneWork         = 3000,
    Schedule         = 4000,
}

-- ========== 通用状态 ==========
local generalState = {
    hatch     = 0,   -- 孵化：0=未孵化 1=已孵化
    soul      = 1,   -- 灵魂：0=未激活 1=已激活
    arDirection = 0, -- AR 方向
    omiState  = 1,   -- Omi 进化形态
    sleep     = nil, -- 睡眠状态
}

-- ========== 硬件/运行时数据 ==========
local hwData = {
    state       = 0,
    lastState   = 0,
    time        = 0,
    power       = 0,
    chargeState = 0,  -- 0=未充电 1=充电中 2=充满
    intimacyLv  = 0,
    volume      = 0,
    isPowerOff  = false,
    isLowPower  = 0,
    connectType = 0,  -- 0=WiFi 1=BLE
    musicStatus = 0,
    isTired     = false,
    stamina     = 0,
}

local isNetWorking = false
local isShieldLowPower = false

-- ========== 本地持久化 Key ==========
local STORAGE = {
    intimacyTotalCount = "intimacy_total_count",
    intimacyLastTime   = "intimacy_last_time",
    intimacyLv         = "intimacy_lv",
    expAdd             = "exp_add",
    expReport          = "exp_report",
    expAddDay          = "exp_add_day",
    hatch              = "hatch",
    excelConfig        = "excel_config_payload",
}

-- ========== 本地存储（替代 ai_module.app_task_write/read_file）==========
local kv_file = "/sd/behavior_kv.json"

local function kv_load()
    local f = io.open(kv_file, "rb")
    if not f then return {} end
    local txt = f:read("*a")
    f:close()
    local ok, t = pcall(JSON.decode, txt)
    return (ok and type(t) == "table") and t or {}
end

local function kv_save(t)
    local f = io.open(kv_file, "wb")
    if not f then
        log.warn("engine", "kv save open failed", kv_file)
        return false
    end
    f:write(JSON.encode(t))
    f:close()
    return true
end

local kv_cache = nil
local split

local function storage_read(key)
    if not kv_cache then kv_cache = kv_load() end
    return kv_cache[key]
end

local function storage_write(key, value)
    if not kv_cache then kv_cache = kv_load() end
    kv_cache[key] = value
    kv_save(kv_cache)
end

local function json_decode_table(raw, name)
    if type(raw) ~= "string" or raw == "" then
        return nil
    end
    local ok, decoded = pcall(JSON.decode, raw)
    if not ok or type(decoded) ~= "table" then
        log.warn("engine", "decode failed", name or "json")
        return nil
    end
    return decoded
end

local function split_number_list(str, sep)
    local out = {}
    for _, item in ipairs(split(str, sep)) do
        local num = tonumber(item)
        if num ~= nil then
            out[#out + 1] = num
        end
    end
    return out
end

-- ========== WS 上报接口（替代 ai_module.dev_net_xxx）==========
-- 依赖 _G.ws_audio_client（由 ws_audio_sender 暴露）

local function ws_send_cmd(cmd, payload)
    local client = _G.ws_audio_client
    if not client then return end
    -- 复用 ws_audio_sender 的包头格式：[0x7E][0x00][cmd][len(4)][crc(2)][payload]
    local len = #payload
    local header = string.char(
        0x7E, 0x00, cmd,
        (len >> 24) & 0xFF, (len >> 16) & 0xFF,
        (len >> 8) & 0xFF, len & 0xFF,
        0x00, 0x00
    )
    client:send(header .. payload)
end

-- 上报灵魂/设备状态
local CMD_SOUL_STATUS = 0x10
function engine.reportSoulStatus(state)
    if not isNetWorking then return end
    state = state or hwData.state
    local payload = JSON.encode({state = state, soul = generalState.soul})
    ws_send_cmd(CMD_SOUL_STATUS, payload)
    log.info("engine", "上报灵魂状态", state)
end

-- 上报动作事件
local CMD_ACTION_EVENT = 0x11
function engine.reportActionEvent(actionId)
    if not isNetWorking then return end
    local payload = JSON.encode({actionId = actionId})
    ws_send_cmd(CMD_ACTION_EVENT, payload)
end

-- ========== 灵魂状态管理 ==========

function engine.getSoul()
    return generalState.soul
end

function engine.getHatch()
    return generalState.hatch
end

function engine.getOmiState()
    return generalState.omiState
end

function engine.getState()
    return hwData.state
end

function engine.getGeneralState()
    return generalState
end

-- ========== 状态表（stateDef）==========
local stateDef = nil
local stateDefData = nil  -- 当前状态对应的 stateDef 条目

-- ========== 情绪表（emotionDef）==========
local emotionDef = nil
local emotionRandomDef = nil
local padControlDef = nil
local emotionControlDef = nil
local emotionStrengthDef = nil
local emotionChangeValueDef = nil
local excelConfigRaw = nil
local nextEmotionId = 0
local lastEmotionTime = 0
local emotionDelayTime = 0

local omiPAD = {
    P = 0,
    A = 0,
    D = 0,
    isInit = false,
    ration = 1,
    RandomSeed = 0,
    AXIS = {
        PLEASURE = 1,
        AROUSAL = 2,
        DOMINANCE = 3,
    },
    Intensity = { "非常", "比较", "有点" },
}

-- ========== 动作规则表（actionDef）==========
local actionDef = nil
local isInitActionDef = false

-- ========== 时间戳管理 ==========
local timestamps = {
    online = 0,
    blueToPink = 0,
    pinkToBlue = 0,
    pinkToBlueVoice = 0,
    lowPower = 0,
    offlineLowPower = 0,
    lastNoneOperation = 0,
}

local SHAKE_ACTION_ID = 176
local THROW_ACTION_ID = 0
local DROP_ACTION_ID = 0
local FLIP_ACTION_ID = 0
local REVERSE_ACTION_ID = 0
local INVERT_ACTION_ID = 0
local LIFT_ACTION_ID = 0
local PICKUP_ACTION_ID = 0
local SHAKE_THRESHOLD = 1.35
local SHAKE_POLL_INTERVAL = 120
local lastShakePollTime = 0
local shakeReadyLogged = false
local shakeInitTried = false
local shakePollLogged = false
local shakeArmed = true
local shakeStableSince = 0
local SHAKE_REARM_STABLE_THRESHOLD = 0.12
local SHAKE_REARM_GYRO_THRESHOLD = 18
local SHAKE_REARM_STABLE_MS = 1600
local lastShakeStableLogTime = 0
local SHAKE_PLAY_LOCK_MS = 3500
local shakePlayLockUntil = 0
local lastShakeLockLogTime = 0
local motion_hist = { accel = {}, gyro = {} }
local MOTION_WINDOW = 10
local motion_state = {
    throw_phase = "idle",
    throw_peak_time = 0,
    last_flip_roll = nil,
    last_flip_time = 0,
    invert_on = false,
    reverse_on = false,
    pickup_on = false,
    lift_on = false,
}
local THROW_MIN_TIME = 2000
local DROP_THRESHOLD = 0.5
local FLIP_THRESHOLD = 50
local FLIP_COOLDOWN_MS = 300
local INVERT_PIT_MAX = -75
local INVERT_PIT_MIN = -105
local INVERT_ROL_MAX = 50
local INVERT_ROL_MIN = -50
local REVERSE_PIT_MIN = 170
local REVERSE_ROL_MAX = 20
local STAND_PIT_MIN = 50
local STAND_PIT_MAX = 130
local STAND_ROL_ABS_MAX = 50
local PICKUP_ACCEL_THRESHOLD = 1.25
local PICKUP_GYRO_THRESHOLD = 35
local LIFT_ACCEL_Z_DELTA = 0.35

local function motion_push_sample(list, sample)
    table.insert(list, 1, sample)
    while #list > MOTION_WINDOW do
        table.remove(list)
    end
end

local function motion_read_sample(sensor)
    if not sensor or not sensor.read_scaled then
        return nil
    end
    local ax, ay, az, gx, gy, gz = sensor.read_scaled()
    if not ax then
        return nil
    end
    return {
        ax = ax, ay = ay, az = az,
        gx = gx or 0, gy = gy or 0, gz = gz or 0,
        amag = math.sqrt(ax * ax + ay * ay + az * az),
        gmag = math.sqrt((gx or 0) * (gx or 0) + (gy or 0) * (gy or 0) + (gz or 0) * (gz or 0)),
        pitch = math.deg(math.atan(-ax, math.sqrt(ay * ay + az * az))),
        roll = math.deg(math.atan(ay, az)),
    }
end

local function motion_emit(name, action_id, extra)
    log.info("engine", "motion", name, action_id or -1, extra or "")
    if action_id and action_id > 0 then
        engine.reportActionEvent(action_id)
    end
    sys.publish("ENGINE_MOTION_EVENT", name, action_id, extra)
end

local function motion_is_stand(sample)
    if not sample then
        return false
    end
    return sample.pitch >= STAND_PIT_MIN and sample.pitch <= STAND_PIT_MAX
        and math.abs(sample.roll) <= STAND_ROL_ABS_MAX
end

local function check_throw_motion()
    local accel = motion_hist.accel
    if #accel < MOTION_WINDOW then
        return false
    end

    local first = accel[1]
    local last = accel[MOTION_WINDOW]
    local sumx, sumz, summag = 0, 0, 0
    local minx, maxx = math.huge, -math.huge
    local minz, maxz = math.huge, -math.huge
    for i = 1, MOTION_WINDOW do
        local a = accel[i]
        sumx = sumx + a.ax
        sumz = sumz + a.az
        summag = summag + a.amag
        if a.ax < minx then minx = a.ax end
        if a.ax > maxx then maxx = a.ax end
        if a.az < minz then minz = a.az end
        if a.az > maxz then maxz = a.az end
    end

    local delta_x = first.ax - last.ax
    local delta_z = first.az - last.az
    local delta_mag = first.amag - last.amag
    local mean_mag = summag / MOTION_WINDOW
    local amp_x = maxx - minx
    local is_peak = (amp_x > 0.2 or math.abs(delta_x) > 0.1)
        and delta_z > 0.1
        and first.az > 0.1
        and ((delta_mag > 0.1 and mean_mag > 1.2) or (first.amag - last.amag) > 0.5)

    if motion_state.throw_phase == "idle" and is_peak then
        motion_state.throw_phase = "peak_detected"
        motion_state.throw_peak_time = hwData.time
        return false
    end

    if motion_state.throw_phase == "peak_detected" then
        local elapsed = hwData.time - motion_state.throw_peak_time
        if elapsed > THROW_MIN_TIME then
            motion_state.throw_phase = "idle"
            motion_state.throw_peak_time = 0
            return false
        end

        local consecutive = 0
        local max_consecutive = 0
        for i = 1, math.min(MOTION_WINDOW, #accel) do
            local a = accel[i]
            if a.amag < 0.6 and math.abs(a.az) < 0.4 then
                consecutive = consecutive + 1
                if consecutive > max_consecutive then
                    max_consecutive = consecutive
                end
            else
                consecutive = 0
            end
        end

        if max_consecutive >= 3 then
            motion_state.throw_phase = "idle"
            motion_state.throw_peak_time = 0
            motion_emit("throw", THROW_ACTION_ID, string.format("%.2f,%.2f,%.2f", delta_x, delta_z, delta_mag))
            return true
        end
    end

    return false
end

local function check_drop_motion()
    local accel = motion_hist.accel
    if motion_state.throw_phase ~= "idle" then
        return false
    end
    if #accel < 5 then
        return false
    end
    local half = math.floor(#accel / 2)
    local sum_front, sum_back = 0, 0
    for i = 1, #accel do
        if i <= half then
            sum_back = sum_back + accel[i].az
        else
            sum_front = sum_front + accel[i].az
        end
    end
    local avg_back = sum_back / half
    local avg_front = sum_front / (#accel - half)
    if avg_back < 0 and avg_front > 0 and (avg_front - avg_back) > (DROP_THRESHOLD * 1.3) then
        for i = 1, math.min(5, #accel - 1) do
            local cur = accel[i]
            local nxt = accel[i + 1]
            if cur.az < 0 and nxt.az > 0 and (nxt.az - cur.az) > (DROP_THRESHOLD * 0.7) then
                motion_emit("drop", DROP_ACTION_ID)
                return true
            end
        end
    end
    return false
end

local function check_flip_motion(sample)
    if not sample or motion_state.throw_phase ~= "idle" then
        return false
    end
    if motion_state.last_flip_roll == nil then
        motion_state.last_flip_roll = sample.roll
        motion_state.last_flip_time = hwData.time
        return false
    end
    if hwData.time - motion_state.last_flip_time < FLIP_COOLDOWN_MS then
        motion_state.last_flip_roll = sample.roll
        return false
    end
    local roll_change = math.abs(sample.roll - motion_state.last_flip_roll)
    motion_state.last_flip_roll = sample.roll
    if roll_change > FLIP_THRESHOLD then
        motion_state.last_flip_time = hwData.time
        motion_emit("flip", FLIP_ACTION_ID, string.format("%.1f", roll_change))
        return true
    end
    return false
end

local function check_invert_motion(sample)
    if not sample or motion_state.throw_phase ~= "idle" then
        return false
    end
    local active = sample.roll >= INVERT_ROL_MIN and sample.roll <= INVERT_ROL_MAX
        and sample.pitch > INVERT_PIT_MIN and sample.pitch < INVERT_PIT_MAX
    if active and not motion_state.invert_on then
        motion_state.invert_on = true
        motion_emit("invert", INVERT_ACTION_ID, string.format("%.1f,%.1f", sample.pitch, sample.roll))
        return true
    end
    if not active then
        motion_state.invert_on = false
    end
    return false
end

local function check_reverse_motion(sample)
    if not sample or motion_state.throw_phase ~= "idle" then
        return false
    end
    local active = math.abs(sample.roll) < REVERSE_ROL_MAX and math.abs(sample.pitch) > REVERSE_PIT_MIN
    if active and not motion_state.reverse_on then
        motion_state.reverse_on = true
        motion_emit("reverse", REVERSE_ACTION_ID, string.format("%.1f,%.1f", sample.pitch, sample.roll))
        return true
    end
    if not active then
        motion_state.reverse_on = false
    end
    return false
end

local function check_pickup_motion(sample)
    if not sample or motion_state.throw_phase ~= "idle" then
        return false
    end
    local active = sample.amag > PICKUP_ACCEL_THRESHOLD and sample.gmag > PICKUP_GYRO_THRESHOLD
    if active and not motion_state.pickup_on then
        motion_state.pickup_on = true
        motion_emit("pickup", PICKUP_ACTION_ID, string.format("%.2f,%.1f", sample.amag, sample.gmag))
        return true
    end
    if not active then
        motion_state.pickup_on = false
    end
    return false
end

local function check_lift_motion()
    local accel = motion_hist.accel
    if #accel < 3 or motion_state.throw_phase ~= "idle" then
        return false
    end
    local cur = accel[1]
    local prev = accel[2]
    local active = motion_is_stand(cur) and (cur.az - prev.az) > LIFT_ACCEL_Z_DELTA
    if active and not motion_state.lift_on then
        motion_state.lift_on = true
        motion_emit("lift", LIFT_ACTION_ID, string.format("%.2f", cur.az - prev.az))
        return true
    end
    if not active then
        motion_state.lift_on = false
    end
    return false
end

local function update_motion_detection(sensor)
    local sample = motion_read_sample(sensor)
    if not sample then
        return
    end
    motion_push_sample(motion_hist.accel, sample)
    motion_push_sample(motion_hist.gyro, sample)

    check_throw_motion()
    check_drop_motion()
    check_flip_motion(sample)
    check_invert_motion(sample)
    check_reverse_motion(sample)
    check_pickup_motion(sample)
    check_lift_motion()
end

local function init_shake_sensor()
    local sensor = rawget(_G, "mpu6050")
    if not sensor or not sensor.init then
        if not shakeReadyLogged then
            log.warn("engine", "mpu6050 unavailable, shake disabled")
            shakeReadyLogged = true
        end
        return false
    end
    if sensor.is_ready and sensor.is_ready() then
        if not shakeReadyLogged then
            log.info("engine", "mpu6050 ready for shake")
            shakeReadyLogged = true
        end
        return true
    end
    if not shakeInitTried then
        log.info("engine", "mpu6050 init start")
        shakeInitTried = true
    end
    local ok, ret = pcall(sensor.init)
    if not ok then
        log.warn("engine", "mpu6050 init error", tostring(ret))
        return false
    end
    if ret then
        if sensor.reset_shake_count then
            pcall(sensor.reset_shake_count)
        end
        log.info("engine", "mpu6050 init ok, shake enabled")
        shakeReadyLogged = true
        return true
    end
    log.warn("engine", "mpu6050 init failed")
    return false
end

local function can_trigger_shake()
    if hwData.state == engine.STATE.LowPower or hwData.state == engine.STATE.OfflineLowPower then
        return false
    end
    if hwData.isPowerOff then
        return false
    end
    if hwData.time < shakePlayLockUntil then
        if hwData.time - lastShakeLockLogTime >= 1000 then
            lastShakeLockLogTime = hwData.time
            log.info("engine", "shake locked", shakePlayLockUntil - hwData.time)
        end
        return false
    end
    return true
end

local function update_shake_rearm(sensor)
    if shakeArmed then
        shakeStableSince = 0
        return
    end
    if not sensor or not sensor.read_scaled then
        return
    end

    local ok, ax, ay, az, gx, gy, gz = pcall(sensor.read_scaled)
    if not ok or not ax then
        shakeStableSince = 0
        return
    end

    local magnitude = math.sqrt(ax * ax + ay * ay + az * az)
    local stable_delta = math.abs((magnitude or 0) - 1.0)
    local gyro_magnitude = math.sqrt((gx or 0) * (gx or 0) + (gy or 0) * (gy or 0) + (gz or 0) * (gz or 0))

    if stable_delta <= SHAKE_REARM_STABLE_THRESHOLD and gyro_magnitude <= SHAKE_REARM_GYRO_THRESHOLD then
        if shakeStableSince == 0 then
            shakeStableSince = hwData.time
            if hwData.time - lastShakeStableLogTime >= 1000 then
                lastShakeStableLogTime = hwData.time
                log.info("engine", "shake stable begin", string.format("%.3f", stable_delta), string.format("%.1f", gyro_magnitude))
            end
        elseif hwData.time - shakeStableSince >= SHAKE_REARM_STABLE_MS then
            shakeArmed = true
            shakeStableSince = 0
            log.info("engine", "shake rearmed")
        end
    else
        shakeStableSince = 0
    end
end

local function check_shake_trigger()
    if hwData.time - lastShakePollTime < SHAKE_POLL_INTERVAL then
        return false
    end
    lastShakePollTime = hwData.time
    if not init_shake_sensor() then
        return false
    end
    if not shakePollLogged then
        log.info("engine", "shake poll active", hwData.state)
        shakePollLogged = true
    end
    if not can_trigger_shake() then
        shakeStableSince = 0
        return false
    end

    local sensor = rawget(_G, "mpu6050")
    update_motion_detection(sensor)
    update_shake_rearm(sensor)

    if not shakeArmed then
        return false
    end

    local ok, is_shaking, intensity = pcall(sensor.detect_shake, SHAKE_THRESHOLD)
    if not ok then
        log.warn("engine", "mpu6050 detect error", tostring(is_shaking))
        return false
    end
    if not is_shaking then
        return false
    end

    shakeArmed = false
    shakeStableSince = 0
    shakePlayLockUntil = hwData.time + SHAKE_PLAY_LOCK_MS
    log.info("engine", "shake detected", intensity or 0, "state", hwData.state, "action", SHAKE_ACTION_ID)

    if engine.triggerPAD(nil, SHAKE_ACTION_ID) then
        return true
    end

    log.warn("engine", "shake pad action unavailable, fallback current mood")
    if engine.playCurrentMoodAudio() then
        return true
    end

    log.warn("engine", "shake current mood unavailable, fallback any emotion audio")
    return engine.playAnyEmotionAudio()
end

local function normalize_light_table(light_str)
    local light_split = split(light_str or "", ",")
    local light_type = tonumber(light_split[1]) or 0
    local light_table = {}
    for k = 2, #light_split, 4 do
        light_table[#light_table + 1] = {
            time = tonumber(light_split[k]) or 0,
            r = tonumber(light_split[k + 1]) or 0,
            g = tonumber(light_split[k + 2]) or 0,
            b = tonumber(light_split[k + 3]) or 0,
        }
    end
    return light_type, light_table
end

local function normalize_motor_groups(motor_str)
    local groups = split(motor_str or "", ";")
    for i, group in ipairs(groups) do
        groups[i] = split_number_list(group, ",")
    end
    return groups
end

local function bool_flag(value)
    if value == true or value == 1 or value == "1" or value == "true" then
        return true
    end
    return false
end

local function first_non_empty(...)
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        if type(value) == "string" and value ~= "" then
            return value
        end
    end
    return ""
end

local function normalize_emotion_random_def(def)
    if type(def) ~= "table" then return nil end
    for _, v in ipairs(def) do
        v.Id = tonumber(v.Id)
        v.AudioId = tonumber(v.AudioId)
        v.AudioIdsTable = split_number_list(v.AudioIds or "", ",")
        v.LightType, v.LightTable = normalize_light_table(v.Light)
        v.MotorGroup = normalize_motor_groups(v.Motor)
        v.FamiliarityCommunicate = tonumber(v.FamiliarityCommunicate) or 0
        v.FamiliarityStandby = tonumber(v.FamiliarityStandby) or 0
    end
    return def
end

local function normalize_pad_control_def(def)
    if type(def) ~= "table" then return nil end
    for _, v in ipairs(def) do
        v.Id = tonumber(v.Id)
        v.Coordinate = tonumber(v.Coordinate)
        v.Min = tonumber(v.Min)
        v.Max = tonumber(v.Max)
        v.Origin = tonumber(v.Origin)
        v.AttenuationValue = tonumber(v.AttenuationValue) or 0
    end
    return def
end

local function normalize_emotion_control_def(def)
    if type(def) ~= "table" then return nil end
    for _, v in ipairs(def) do
        v.Id = tonumber(v.Id)
        v.EmotionType = tonumber(v.EmotionType)
        v.PCoordinate = tonumber(v.PCoordinate)
        v.ACoordinate = tonumber(v.ACoordinate)
        v.DCoordinate = tonumber(v.DCoordinate)
        v.MinStrength = tonumber(v.MinStrength)
        v.MaxStrength = tonumber(v.MaxStrength)
        v.Radius = tonumber(v.Radius) or 0
        v.Soul = tonumber(v.Soul) or 0
        v.Prob = tonumber(v.Prob) or 0
        v.EmotionName = first_non_empty(v.EmotionName, v.NameBlue)
        v.PinkEmotionName = first_non_empty(v.PinkEmotionName, v.NamePink, v.EmotionName)
    end
    return def
end

local function normalize_emotion_strength_def(def)
    if type(def) ~= "table" then return nil end
    for _, v in ipairs(def) do
        v.Id = tonumber(v.Id)
        v.EmotionStrength = tonumber(v.EmotionStrength)
        v.Min = tonumber(v.Min)
        v.Max = tonumber(v.Max)
    end
    return def
end

local function normalize_emotion_change_value_def(def)
    if type(def) ~= "table" then return nil end
    for _, v in ipairs(def) do
        v.Id = tonumber(v.Id)
        v.POffset = tonumber(v.POffset) or 0
        v.AOffset = tonumber(v.AOffset) or 0
        v.DOffset = tonumber(v.DOffset) or 0
        v.POffsetMin = tonumber(v.POffsetMin) or v.POffset
        v.POffsetMax = tonumber(v.POffsetMax) or v.POffset
        v.AOffsetMin = tonumber(v.AOffsetMin) or v.AOffset
        v.AOffsetMax = tonumber(v.AOffsetMax) or v.AOffset
        v.DOffsetMin = tonumber(v.DOffsetMin) or v.DOffset
        v.DOffsetMax = tonumber(v.DOffsetMax) or v.DOffset
        v.PPM = bool_flag(v.PPM)
        v.APM = bool_flag(v.APM)
        v.DPM = bool_flag(v.DPM)
        v.PADValueTable = {}
        for _, value in ipairs(split(v.PADValue or "", ";")) do
            v.PADValueTable[#v.PADValueTable + 1] = tonumber(value) or 0
        end
        v.DecayValueTable = {}
        for _, item in ipairs(split(v.DecayValue or "", ";")) do
            local parts = split_number_list(item, ",")
            v.DecayValueTable[#v.DecayValueTable + 1] = {
                DecayP = parts[1] or 0,
                DecayA = parts[2] or 0,
                DecayD = parts[3] or 0,
            }
        end
        v.CenterValueTable = {}
        for _, item in ipairs(split(v.CenterValue or "", ";")) do
            local parts = split_number_list(item, ",")
            v.CenterValueTable[#v.CenterValueTable + 1] = {
                CenterP = parts[1] or 0,
                CenterA = parts[2] or 0,
                CenterD = parts[3] or 0,
            }
        end
    end
    return def
end

local function init_pad_value(change_def)
    if type(padControlDef) ~= "table" or #padControlDef < 3 then
        return false
    end

    if not omiPAD.isInit then
        omiPAD.P = tonumber(padControlDef[omiPAD.AXIS.PLEASURE].Origin) or 0
        omiPAD.A = tonumber(padControlDef[omiPAD.AXIS.AROUSAL].Origin) or 0
        omiPAD.D = tonumber(padControlDef[omiPAD.AXIS.DOMINANCE].Origin) or 0
    end

    omiPAD.isInit = true
    omiPAD.ration = 1
    omiPAD.RandomSeed = 0

    if change_def and type(change_def.PADValueTable) == "table" then
        if tonumber(change_def.PADValueTable[1]) then
            omiPAD.ration = tonumber(change_def.PADValueTable[1]) or 1
        end
        if tonumber(change_def.PADValueTable[2]) then
            omiPAD.RandomSeed = math.max(0, tonumber(change_def.PADValueTable[2]) or 0)
        end
    end
    return true
end

local function pad_clamp_value(value, axis_type)
    if type(padControlDef) ~= "table" then
        return value
    end
    local control = padControlDef[axis_type]
    if not control then
        return value
    end
    if value < control.Min then
        return control.Min
    elseif value > control.Max then
        return control.Max
    end
    return value
end

local function pad_calculate_distance(p1, a1, d1, p2, a2, d2)
    return math.sqrt((math.abs(p1 - p2)) ^ 2 + (math.abs(a1 - a2)) ^ 2 + (math.abs(d1 - d2)) ^ 2)
end

local function current_emotion_name(def, use_pink)
    if use_pink then
        return first_non_empty(def.NamePink, def.PinkEmotionName, def.NameBlue, def.EmotionName)
    end
    return first_non_empty(def.NameBlue, def.EmotionName, def.NamePink, def.PinkEmotionName)
end

local function strip_emotion_intensity(name)
    if type(name) ~= "string" or name == "" then
        return ""
    end
    for _, prefix in ipairs(omiPAD.Intensity or {}) do
        if prefix ~= "" and name:sub(1, #prefix) == prefix then
            return name:sub(#prefix + 1)
        end
    end
    return name
end

local function pad_get_dominant_emotion(str_suffix)
    local min_distance = math.huge
    local emotion_ctl_def = nil

    if type(emotionControlDef) ~= "table" then
        return nil, nil, nil
    end

    for _, v in ipairs(emotionControlDef) do
        if not (str_suffix and first_non_empty(v.PinkEmotionName, v.NamePink) == "") then
            local distance = pad_calculate_distance(
                omiPAD.P, omiPAD.A, omiPAD.D,
                v.PCoordinate or 0, v.ACoordinate or 0, v.DCoordinate or 0
            )
            if distance < min_distance then
                min_distance = distance
                emotion_ctl_def = v
            end
        end
    end

    if not emotion_ctl_def then
        return nil, nil, nil
    end

    local intensity = 1
    if (emotion_ctl_def.MinStrength or 0) <= min_distance and min_distance < (emotion_ctl_def.MaxStrength or 0) then
        intensity = 2
    elseif min_distance >= (emotion_ctl_def.MaxStrength or 0) then
        intensity = 3
    end

    local emotion_name = (omiPAD.Intensity[intensity] or "") .. first_non_empty(emotion_ctl_def.EmotionName)
    if str_suffix then
        emotion_name = first_non_empty(emotion_ctl_def.PinkEmotionName, emotion_ctl_def.EmotionName) .. str_suffix
    end
    return emotion_ctl_def, intensity, emotion_name
end

local function play_matching_emotion_audio(emotion_name, use_pink)
    if type(emotionRandomDef) ~= "table" or emotion_name == nil or emotion_name == "" then
        return false
    end

    local candidates = {}
    local fallback_name = strip_emotion_intensity(emotion_name)
    for _, def in ipairs(emotionRandomDef) do
        local required_lv = tonumber(def.FamiliarityStandby) or 0
        if required_lv <= (tonumber(hwData.intimacyLv) or 0) then
            local current_name = current_emotion_name(def, use_pink)
            if current_name == emotion_name then
                candidates[#candidates + 1] = def
            end
        end
    end

    if #candidates == 0 and fallback_name ~= "" and fallback_name ~= emotion_name then
        for _, def in ipairs(emotionRandomDef) do
            local required_lv = tonumber(def.FamiliarityStandby) or 0
            if required_lv <= (tonumber(hwData.intimacyLv) or 0) then
                local current_name = current_emotion_name(def, use_pink)
                if current_name == fallback_name then
                    candidates[#candidates + 1] = def
                end
            end
        end
        if #candidates > 0 then
            log.info("engine", "fallback emotion match", emotion_name, "->", fallback_name)
        end
    end

    if #candidates == 0 then
        log.warn("engine", "no matching emotion action", emotion_name, use_pink and 1 or 0)
        return false
    end

    local picked = candidates[math.random(1, #candidates)]
    if not picked or not picked.Id then
        return false
    end
    log.info("engine", "play mood audio", emotion_name, picked.Id, "candidates", #candidates)
    return engine.playRandomEmotionAudio(picked.Id)
end

local function pad_emotion_random_action(str_suffix)
    local _, _, emotion_name = pad_get_dominant_emotion(str_suffix)
    if not emotion_name then
        return false
    end
    local use_pink = (str_suffix ~= nil and str_suffix ~= "") or hwData.state == engine.STATE.OfflineExchange
    return play_matching_emotion_audio(emotion_name, use_pink)
end

local function pad_split_random_emotion_def(str)
    if not str or str == "" or type(emotionRandomDef) ~= "table" then
        return false
    end

    local check_table = split(str, ",")
    local candidates = {}
    local use_pink = hwData.state == engine.STATE.OfflineExchange

    for _, def in ipairs(emotionRandomDef) do
        local required_lv = tonumber(def.FamiliarityStandby) or 0
        if required_lv <= (tonumber(hwData.intimacyLv) or 0) then
            local name = current_emotion_name(def, use_pink)
            if listContains(check_table, name) then
                candidates[#candidates + 1] = def
            end
        end
    end

    if #candidates == 0 then
        log.warn("engine", "no matching mood by list", str)
        return false
    end

    local picked = candidates[math.random(1, #candidates)]
    log.info("engine", "play mood list audio", str, picked.Id or -1)
    return engine.playRandomEmotionAudio(picked.Id)
end

local function pad_action(action_id, str_suffix)
    if not (hwData.state == engine.STATE.Offline or hwData.state == engine.STATE.NoneWork
            or hwData.state == engine.STATE.OfflineExchange) then
        return false
    end
    if type(emotionChangeValueDef) ~= "table" then
        return false
    end

    local def = nil
    for _, item in ipairs(emotionChangeValueDef) do
        if item.Id == action_id then
            def = item
            break
        end
    end
    if not def then
        log.warn("engine", "pad action def not found", action_id)
        return false
    end
    if not init_pad_value(def) then
        return false
    end

    local p_offset = def.PPM and (omiPAD.P < 0 and def.POffsetMin or def.POffsetMax) or (def.POffsetMin + def.POffsetMax)
    local a_offset = def.APM and (omiPAD.P < 0 and def.AOffsetMin or def.AOffsetMax) or (def.AOffsetMin + def.AOffsetMax)
    local d_offset = def.DPM and (omiPAD.P < 0 and def.DOffsetMin or def.DOffsetMax) or (def.DOffsetMin + def.DOffsetMax)
    if omiPAD.ration then
        p_offset = p_offset * omiPAD.ration
        a_offset = a_offset * omiPAD.ration
        d_offset = d_offset * omiPAD.ration
    end

    local r_p = omiPAD.RandomSeed == 0 and 0 or math.random(-omiPAD.RandomSeed, omiPAD.RandomSeed)
    local r_a = omiPAD.RandomSeed == 0 and 0 or math.random(-omiPAD.RandomSeed, omiPAD.RandomSeed)
    local r_d = omiPAD.RandomSeed == 0 and 0 or math.random(-omiPAD.RandomSeed, omiPAD.RandomSeed)

    omiPAD.P = pad_clamp_value(omiPAD.P + p_offset + r_p, omiPAD.AXIS.PLEASURE)
    omiPAD.A = pad_clamp_value(omiPAD.A + a_offset + r_a, omiPAD.AXIS.AROUSAL)
    omiPAD.D = pad_clamp_value(omiPAD.D + d_offset + r_d, omiPAD.AXIS.DOMINANCE)
    return pad_emotion_random_action(str_suffix)
end

local function build_excel_config_payload(txt1, txt2, txt3, txt4, txt5)
    return {
        emotion_random_def = txt1 or "",
        pad_control_def = txt2 or "",
        emotion_control_def = txt3 or "",
        emotion_strength_def = txt4 or "",
        emotion_change_value_def = txt5 or "",
        updated_at = os.time() or 0,
    }
end

local function persist_excel_config(payload)
    excelConfigRaw = payload
    if not payload then
        return
    end
    storage_write(STORAGE.excelConfig, payload)
end

local function load_persisted_excel_config()
    local saved = storage_read(STORAGE.excelConfig)
    if type(saved) ~= "table" then
        return false
    end
    if type(saved.emotion_random_def) ~= "string" or saved.emotion_random_def == "" then
        return false
    end
    local ok, err = pcall(
        function()
            engine.triggerEmotionDef(
                saved.emotion_random_def,
                saved.pad_control_def,
                saved.emotion_control_def,
                saved.emotion_strength_def,
                saved.emotion_change_value_def
            )
        end
    )
    if not ok then
        log.warn("engine", "load saved excel config failed", tostring(err))
        return false
    end
    return true
end

local function resetTime()
    local now = hwData.time
    for k, _ in pairs(timestamps) do
        timestamps[k] = now
    end
end

-- ========== 状态切换核心 ==========

local function listContains(list, element)
    if not list or #list == 0 then return false end
    for _, v in ipairs(list) do
        if v == element then return true end
    end
    return false
end

split = function(str, sep)
    if not str or str == "" then return {} end
    local t = {}
    for match in tostring(str):gmatch("([^" .. sep .. "]+)") do
        t[#t + 1] = match
    end
    return t
end

-- 状态切换执行
local function stateDefDoSomething(stateData, isSkipReport, isSoul)
    if not stateData then return end

    -- 有网时不允许切到 NoneWork
    if isNetWorking and stateData.ToState == engine.STATE.NoneWork then
        return
    end

    -- 未孵化限制
    if generalState.hatch == 0 then
        local blocked = {engine.STATE.Offline, engine.STATE.NoneWork, engine.STATE.OfflineExchange}
        if listContains(blocked, stateData.ToState) then
            log.info("engine", "block state change before hatch", stateData.ToState)
            return
        end
    end

    -- 灵魂未激活限制
    if generalState.soul == 0 then
        local blocked = {engine.STATE.Offline, engine.STATE.NoneWork, engine.STATE.OfflineExchange}
        if listContains(blocked, stateData.ToState) then
            log.info("engine", "block state change before soul active", stateData.ToState)
            return
        end
    end

    stateDefData = stateData
    hwData.lastState = hwData.state
    hwData.state = stateData.ToState

    if not isSoul then
        -- 播放情绪动画、灯光、舵机等（后续扩展）
        sys.publish("ENGINE_STATE_CHANGED", hwData.lastState, hwData.state)
    end

    resetTime()

    if not isSkipReport and isNetWorking then
        engine.reportSoulStatus(hwData.state)
    end

    log.info("engine", string.format("状态切换: %d -> %d (id:%s) soul=%d hatch=%d omi=%d",
        hwData.lastState, hwData.state, tostring(stateData.Id),
        generalState.soul, generalState.hatch, generalState.omiState))
end

-- 遍历 stateDef 查找匹配的转换规则
function engine.foreachStateDef(fromState, toState, isSkipReport, isSkipReturn, isSoul)
    if not stateDef then return end
    if not isSkipReturn then
        if hwData.state == engine.STATE.LowPower or hwData.state == engine.STATE.OfflineLowPower then
            return
        end
    end
    if fromState and toState and fromState == toState then return end

    for _, v in ipairs(stateDef) do
        if fromState and toState and fromState == v.FontState and toState == v.ToState then
            stateDefDoSomething(v, isSkipReport, isSoul)
            break
        end
    end
end

-- ========== 云端下发接口（替代 C 层调用 Lua 全局函数）==========

-- 灵魂状态切换（云端下发）
function engine.triggerSoulState(state, isSoul)
    if state == 0 then
        log.warn("engine", "triggerSoulState 无效状态 0")
        return
    end
    log.info("engine", "triggerSoulState:", state, "isSoul:", tostring(isSoul))

    -- 直接设置状态（不依赖 stateDef 表）
    hwData.lastState = hwData.state
    hwData.state = state
    resetTime()
    log.info("engine", string.format("状态切换: %d -> %d soul=%d hatch=%d omi=%d",
        hwData.lastState, hwData.state,
        generalState.soul, generalState.hatch, generalState.omiState))
    sys.publish("ENGINE_STATE_CHANGED", hwData.lastState, hwData.state)

    -- 同时尝试 stateDef 匹配（如果有的话）
    engine.foreachStateDef(hwData.lastState, state, true, true, isSoul)
end

-- 通用状态下发（孵化/灵魂/AR方向/omiState/睡眠）
function engine.triggerState(ids, values)
    log.info("engine", "triggerState ids:", ids, "values:", values)
    local idList = split(ids, ",")
    local valueList = split(values, ",")

    for i, v in ipairs(idList) do
        local stateId = tonumber(v)
        local stateValue = tonumber(valueList[i])
        if stateId == 1 then
            generalState.hatch = stateValue or 0
            storage_write(STORAGE.hatch, generalState.hatch)
        elseif stateId == 2 then
            generalState.soul = stateValue or 1
            if generalState.soul == 0 then
                log.info("engine", "灵魂关闭，强制切回 Online")
                engine.foreachStateDef(hwData.state, engine.STATE.Online, false, true)
            end
        elseif stateId == 3 then
            generalState.arDirection = stateValue or 0
        elseif stateId == 4 then
            generalState.omiState = stateValue or 0
        elseif stateId == 5 then
            generalState.sleep = stateValue
            -- 睡眠控制可对接 LuatOS pm 模块
        end
    end

    log.info("engine", string.format("通用状态: hatch=%d soul=%d ar=%d omi=%d sleep=%s",
        generalState.hatch, generalState.soul, generalState.arDirection,
        generalState.omiState, tostring(generalState.sleep)))
end

-- 网络状态变化
function engine.triggerNetworking(state, connType)
    hwData.connectType = connType or 0
    isNetWorking = (state == 1)

    if isNetWorking then
        isShieldLowPower = false
        -- 联网后补报离线累积的经验值
        local expAddDay = tonumber(storage_read(STORAGE.expAddDay)) or 0
        if expAddDay > 0 then
            -- TODO: 通过 WS 上报 expAddDay
            storage_write(STORAGE.expAddDay, 0)
            log.info("engine", "联网补报历史经验值", expAddDay)
        end
    else
        generalState.soul = 1
        generalState.omiState = 1
        log.info("engine", "断网，soul 和 omiState 重置为 1")
    end

    -- 断网切 Online
    if not isNetWorking and hwData.state ~= engine.STATE.LowPower then
        engine.foreachStateDef(hwData.state, engine.STATE.Online, false, true)
    end

    -- 联网由 NoneWork 切 Offline
    if isNetWorking and hwData.state == engine.STATE.NoneWork then
        engine.foreachStateDef(hwData.state, engine.STATE.Offline, false, true)
    end

    -- 联网上报当前状态
    if isNetWorking and hwData.state ~= 0 then
        engine.reportSoulStatus(hwData.state)
    end

    log.info("engine", "网络状态:", state, "连接类型:", connType)
end

function engine.triggerEmotionDef(txt1, txt2, txt3, txt4, txt5)
    if not txt1 or txt1 == "" then
        log.warn("engine", "triggerEmotionDef missing emotion_random_def")
        return false
    end

    local pad_raw = (txt2 and txt2 ~= "") and txt2 or "[]"
    local control_raw = (txt3 and txt3 ~= "") and txt3 or "[]"
    local strength_raw = (txt4 and txt4 ~= "") and txt4 or "[]"
    local change_value_raw = (txt5 and txt5 ~= "") and txt5 or "[]"

    if txt5 == nil or txt5 == "" then
        log.warn("engine", "emotion_change_value_def empty, use []")
    end

    local random_def = normalize_emotion_random_def(json_decode_table(txt1, "emotion_random_def"))
    local pad_def = normalize_pad_control_def(json_decode_table(pad_raw, "pad_control_def"))
    local control_def = normalize_emotion_control_def(json_decode_table(control_raw, "emotion_control_def"))
    local strength_def = normalize_emotion_strength_def(json_decode_table(strength_raw, "emotion_strength_def"))
    local change_value_def = normalize_emotion_change_value_def(json_decode_table(change_value_raw, "emotion_change_value_def"))

    emotionRandomDef = random_def
    emotionDef = random_def
    padControlDef = pad_def
    emotionControlDef = control_def
    emotionStrengthDef = strength_def
    emotionChangeValueDef = change_value_def
    init_pad_value(change_value_def and change_value_def[1] or nil)

    persist_excel_config(build_excel_config_payload(txt1, pad_raw, control_raw, strength_raw, change_value_raw))

    log.info(
        "engine",
        "excel config loaded",
        random_def and #random_def or 0,
        pad_def and #pad_def or 0,
        control_def and #control_def or 0,
        strength_def and #strength_def or 0,
        change_value_def and #change_value_def or 0
    )
    sys.publish("ENGINE_EXCEL_CONFIG_READY", excelConfigRaw)
    return true
end

function engine.hasEmotionConfig()
    return type(emotionRandomDef) == "table" and #emotionRandomDef > 0
end

function engine.getEmotionConfig()
    return {
        emotion_random_def = emotionRandomDef,
        pad_control_def = padControlDef,
        emotion_control_def = emotionControlDef,
        emotion_strength_def = emotionStrengthDef,
        emotion_change_value_def = emotionChangeValueDef,
        raw = excelConfigRaw,
    }
end

function engine.pickRandomAudioIdByEmotion(emotion_id)
    local id = tonumber(emotion_id)
    if not id or type(emotionRandomDef) ~= "table" then
        return nil
    end
    local target
    for _, def in ipairs(emotionRandomDef) do
        if def.Id == id then
            target = def
            break
        end
    end
    if not target then
        return nil
    end
    local ids = target.AudioIdsTable or {}
    if #ids == 0 and target.AudioId and target.AudioId > 0 then
        return target.AudioId
    end
    if #ids == 1 then
        return ids[1]
    elseif #ids > 1 then
        return ids[math.random(1, #ids)]
    end
    return nil
end

function engine.playRandomEmotionAudio(emotion_id)
    local audio_id = engine.pickRandomAudioIdByEmotion(emotion_id)
    if not audio_id then
        log.warn("engine", "no random audio for emotion", tonumber(emotion_id) or -1)
        return false
    end
    if _G.ws_audio and _G.ws_audio.play_audio_by_id then
        log.info("engine", "play random emotion audio", tonumber(emotion_id) or -1, audio_id)
        local ok = _G.ws_audio.play_audio_by_id(audio_id)
        log.info("engine", "play random emotion audio result", tonumber(emotion_id) or -1, audio_id, tostring(ok))
        return ok
    end
    log.warn("engine", "ws_audio playback unavailable", audio_id)
    return false
end

function engine.playAnyEmotionAudio()
    if type(emotionRandomDef) ~= "table" then
        return false
    end

    local candidates = {}
    for _, def in ipairs(emotionRandomDef) do
        local required_lv = tonumber(def.FamiliarityStandby) or 0
        local audio_id = engine.pickRandomAudioIdByEmotion(def.Id)
        if audio_id and required_lv <= (tonumber(hwData.intimacyLv) or 0) then
            candidates[#candidates + 1] = def.Id
        end
    end

    if #candidates == 0 then
        log.warn("engine", "no any emotion audio candidate")
        return false
    end

    local picked_id = candidates[math.random(1, #candidates)]
    log.info("engine", "play any emotion audio", picked_id, "candidates", #candidates)
    return engine.playRandomEmotionAudio(picked_id)
end

function engine.triggerEmotionAudio(emotion_id)
    local id = tonumber(emotion_id)
    if not id then
        log.warn("engine", "triggerEmotionAudio invalid emotion", tostring(emotion_id))
        return false
    end
    return engine.playRandomEmotionAudio(id)
end

function engine.triggerPAD(str, id)
    log.info("engine", "triggerPAD", str or "", tonumber(id) or -1)
    if id and tonumber(id) then
        return pad_action(tonumber(id), str)
    elseif str and str ~= "" then
        return pad_split_random_emotion_def(str)
    end
    return false
end

function engine.playCurrentMoodAudio(str_suffix)
    return pad_emotion_random_action(str_suffix)
end

function engine.triggerPadReport(p, a, d, version)
    if type(padControlDef) ~= "table" or #padControlDef < 3 then
        return false
    end
    if p == nil or a == nil or d == nil then
        log.warn("engine", "triggerPadReport missing pad value")
        return false
    end

    init_pad_value(nil)
    omiPAD.P = pad_clamp_value(tonumber(p) or 0, omiPAD.AXIS.PLEASURE)
    omiPAD.A = pad_clamp_value(tonumber(a) or 0, omiPAD.AXIS.AROUSAL)
    omiPAD.D = pad_clamp_value(tonumber(d) or 0, omiPAD.AXIS.DOMINANCE)
    log.info("engine", "pad report", omiPAD.P, omiPAD.A, omiPAD.D, tonumber(version) or 0)
    return true
end

-- 疲劳和体力
function engine.triggerTiredAndPower(isTired, stamina)
    hwData.isTired = (isTired == 1)
    hwData.stamina = stamina or 0
    log.info("engine", "疲劳:", tostring(hwData.isTired), "体力:", hwData.stamina)
end

-- 亲密度等级（云端下发）
function engine.triggerIntimacyLevel(level)
    hwData.intimacyLv = tonumber(level) or 0
    if hwData.intimacyLv < 1 then hwData.intimacyLv = 1 end
    storage_write(STORAGE.intimacyLv, hwData.intimacyLv)
    log.info("engine", "亲密度等级:", hwData.intimacyLv)
end

-- ========== 亲密度系统 ==========
local IntimacyTable = {117, 118, 140, 119, 121, 142}
local Intimacy_CountThreshold = 5
local Intimacy_Interval = 30000   -- 30 秒
local Intimacy_Num = 20
local Intimacy_Factor = 0.9       -- 衰减系数
local Intimacy_Limit = 200        -- 每日上限

local intimacyCount = 0
local intimacyTotalCount = 0
local isAddIntimacy = false
local lastIntimacyTime = 0
local lastReportTotalCount = 0

function engine.intimacyAddCount(actionId)
    if listContains(IntimacyTable, actionId) then
        intimacyCount = intimacyCount + 1
        if intimacyCount >= Intimacy_CountThreshold and not isAddIntimacy then
            intimacyTotalCount = intimacyTotalCount + 1
            isAddIntimacy = true
        end
    end
end

function engine.checkIntimacy()
    if hwData.time - lastIntimacyTime <= Intimacy_Interval then return end

    if intimacyTotalCount > 0 and intimacyTotalCount > lastReportTotalCount then
        lastReportTotalCount = intimacyTotalCount

        local expAddAll = tonumber(storage_read(STORAGE.expAdd)) or 0
        local expReportValue = tonumber(storage_read(STORAGE.expReport)) or 0

        local expAdd = math.floor(Intimacy_Num * (Intimacy_Factor ^ (intimacyTotalCount - 1)))
        expAddAll = expAddAll + expAdd

        if expAddAll + expReportValue > Intimacy_Limit then
            expAddAll = math.max(0, Intimacy_Limit - expReportValue)
        end

        expReportValue = expReportValue + expAddAll

        if isNetWorking then
            -- TODO: 通过 WS 上报 expAddAll
            storage_write(STORAGE.expAdd, 0)
            storage_write(STORAGE.expReport, expReportValue)
            log.info("engine", "亲密度上报:", expAddAll)
        else
            storage_write(STORAGE.expAdd, expAddAll)
        end

        storage_write(STORAGE.intimacyTotalCount, intimacyTotalCount)
    end

    intimacyCount = 0
    isAddIntimacy = false
    lastIntimacyTime = hwData.time
end

-- ========== 低电量关机检测 ==========
local powerOffThreshold = 30

function engine.checkPowerOff()
    if hwData.isPowerOff or hwData.chargeState > 0 then return end
    if hwData.power <= powerOffThreshold and hwData.power > 0 then
        log.warn("engine", "低电量关机, 电量:", hwData.power)
        hwData.isPowerOff = true
        if isNetWorking then
            engine.reportSoulStatus(engine.STATE.Online)
        end
        -- LuatOS 关机
        pm.shutdown()
    end
end

-- ========== 状态条件检测函数 ==========

-- 蓝灯 -> 粉灯：站立 10 秒
local blueToPinkCheckTime = 10000

function engine.checkOfflineToExchange()
    if hwData.state ~= engine.STATE.Offline then
        timestamps.blueToPink = hwData.time
        return false
    end
    -- 需要 MPU6050 姿态检测站立。优先使用姿态角，避免依赖字符串描述。
    local posture, pitch, roll = mpu6050 and mpu6050.get_posture and mpu6050.get_posture()
    local pitch_value = tonumber(pitch)
    local roll_value = tonumber(roll)
    local is_stand_posture = posture == "stand" or posture == "lean_forward" or posture == "forward"

    if not is_stand_posture and pitch_value and roll_value then
        is_stand_posture = pitch_value >= STAND_PIT_MIN
            and pitch_value <= STAND_PIT_MAX
            and math.abs(roll_value) <= STAND_ROL_ABS_MAX
    end

    if not is_stand_posture then
        timestamps.blueToPink = hwData.time
        return false
    end
    return (hwData.time - timestamps.blueToPink) > blueToPinkCheckTime
end

-- 粉灯 -> 蓝灯：无交互 120 秒
local pinkToBlueCheckTime = 120000

function engine.checkExchangeToOffline()
    if hwData.state ~= engine.STATE.OfflineExchange then
        timestamps.pinkToBlue = hwData.time
        return false
    end
    return (hwData.time - timestamps.pinkToBlue) > pinkToBlueCheckTime
end

-- 离线待机：6 分钟无交互
local onLine_interval = 360000

function engine.checkOfflineToStandby()
    if hwData.state ~= engine.STATE.Offline then return false end
    return (hwData.time - timestamps.online) >= onLine_interval
end

-- 低功耗：10 分钟无操作
local lowPowerTimeOut = 600000

function engine.checkEnterLowPower()
    if hwData.state ~= engine.STATE.Online or isShieldLowPower then
        timestamps.lowPower = hwData.time
        return false
    end
    return (hwData.time - timestamps.lowPower) >= lowPowerTimeOut
end

-- ========== 主循环 ==========
local UPDATE_INTERVAL = 50  -- 50ms

function engine.init()
    -- 从本地存储恢复
    local savedHatch = storage_read(STORAGE.hatch)
    if savedHatch then generalState.hatch = tonumber(savedHatch) or 0 end

    local savedLv = storage_read(STORAGE.intimacyLv)
    if savedLv then hwData.intimacyLv = tonumber(savedLv) or 0 end

    load_persisted_excel_config()

    log.info("engine", string.format("初始化: hatch=%d soul=%d intimacyLv=%d",
        generalState.hatch, generalState.soul, hwData.intimacyLv))

    -- 监听网络事件
    sys.subscribe("IP_READY", function()
        engine.triggerNetworking(1, 0)
    end)
    sys.subscribe("IP_LOSE", function()
        engine.triggerNetworking(0, 0)
    end)

    -- 监听 WS 连接事件
    sys.subscribe("WS_AUDIO_CONNECTED", function()
        if hwData.state ~= 0 then
            engine.reportSoulStatus(hwData.state)
        end
    end)

    sys.subscribe("ENGINE_PLAY_RANDOM_EMOTION_AUDIO", function(emotion_id)
        engine.triggerEmotionAudio(emotion_id)
    end)
    sys.subscribe("ENGINE_TRIGGER_PAD", function(str, id)
        engine.triggerPAD(str, id)
    end)
    sys.subscribe("ENGINE_PAD_REPORT", function(p, a, d, version)
        engine.triggerPadReport(p, a, d, version)
    end)
    sys.subscribe("ENGINE_PLAY_CURRENT_MOOD_AUDIO", function(str_suffix)
        engine.playCurrentMoodAudio(str_suffix)
    end)

    -- 启动主循环
    sys.taskInit(function()
        sys.wait(3000)
        log.info("engine", "行为引擎启动")
        resetTime()
        init_shake_sensor()

        while true do
            hwData.time = mcu.ticks()

            -- 电量检测（每 60 秒一次，避免 ADC 刷屏）
            if hwData.time - (hwData._lastPowerCheck or 0) > 60000 then
                hwData._lastPowerCheck = hwData.time
                if adc then
                    adc.open(adc.CH_VBAT)
                    local val = adc.get(adc.CH_VBAT)
                    adc.close(adc.CH_VBAT)
                    if val and val > 0 then hwData.power = val end
                end
            end

            -- 状态条件检测
            if engine.checkOfflineToExchange() then
                engine.foreachStateDef(hwData.state, engine.STATE.OfflineExchange, false, true)
            end
            if engine.checkExchangeToOffline() then
                engine.foreachStateDef(hwData.state, engine.STATE.Offline, false, true)
            end
            if engine.checkOfflineToStandby() then
                engine.foreachStateDef(hwData.state, engine.STATE.OfflineStandby, false, true)
            end
            if engine.checkEnterLowPower() then
                engine.foreachStateDef(hwData.state, engine.STATE.LowPower, false, true)
            end

            check_shake_trigger()
            engine.checkIntimacy()
            engine.checkPowerOff()

            sys.wait(UPDATE_INTERVAL)
        end
    end)
end

-- ========== 对外暴露 ==========
function engine.isNetWorking()
    return isNetWorking
end

function engine.getHwData()
    return hwData
end

_G.behavior_engine = engine
_G.triggerEmotionDef = function(...) return engine.triggerEmotionDef(...) end
_G.triggerEmotionAudio = function(...) return engine.triggerEmotionAudio(...) end
_G.triggerPAD = function(...) return engine.triggerPAD(...) end
_G.triggerPadReport = function(...) return engine.triggerPadReport(...) end
_G.playCurrentMoodAudio = function(...) return engine.playCurrentMoodAudio(...) end
_G.triggerState = function(...) return engine.triggerState(...) end
_G.triggerSoulState = function(...) return engine.triggerSoulState(...) end
return engine
