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
    if f then f:write(JSON.encode(t)) f:close() end
end

local kv_cache = nil

local function storage_read(key)
    if not kv_cache then kv_cache = kv_load() end
    return kv_cache[key]
end

local function storage_write(key, value)
    if not kv_cache then kv_cache = kv_load() end
    kv_cache[key] = value
    kv_save(kv_cache)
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
local nextEmotionId = 0
local lastEmotionTime = 0
local emotionDelayTime = 0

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

local function split(str, sep)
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

    -- 有网不让切到 NoneWork
    if isNetWorking and stateData.ToState == engine.STATE.NoneWork then
        return
    end

    -- 未孵化限制
    if generalState.hatch == 0 then
        local blocked = {engine.STATE.Offline, engine.STATE.NoneWork, engine.STATE.OfflineExchange}
        if listContains(blocked, stateData.ToState) then
            log.info("engine", "孵化未完成，阻止切换到", stateData.ToState)
            return
        end
    end

    -- 灵魂未激活限制
    if generalState.soul == 0 then
        local blocked = {engine.STATE.Offline, engine.STATE.NoneWork, engine.STATE.OfflineExchange}
        if listContains(blocked, stateData.ToState) then
            log.info("engine", "灵魂未激活，阻止切换到", stateData.ToState)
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

    log.info("engine", string.format("状态切换: %d → %d (id:%s) soul=%d hatch=%d omi=%d",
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
    log.info("engine", string.format("状态切换: %d → %d soul=%d hatch=%d omi=%d",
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
            log.info("engine", "联网补报历史经验值:", expAddDay)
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
        log.warn("engine", "低电量关机! 电量:", hwData.power)
        hwData.isPowerOff = true
        if isNetWorking then
            engine.reportSoulStatus(engine.STATE.Online)
        end
        -- LuatOS 关机
        pm.shutdown()
    end
end

-- ========== 状态条件检测函数 ==========

-- 蓝灯→粉灯：站立 10 秒
local blueToPinkCheckTime = 10000

function engine.checkOfflineToExchange()
    if hwData.state ~= engine.STATE.Offline then
        timestamps.blueToPink = hwData.time
        return false
    end
    -- 需要 MPU6050 姿态检测站立
    local posture = mpu6050 and mpu6050.get_posture and mpu6050.get_posture()
    if posture ~= "站立" and posture ~= "前倾" then
        timestamps.blueToPink = hwData.time
        return false
    end
    return (hwData.time - timestamps.blueToPink) > blueToPinkCheckTime
end

-- 粉灯→蓝灯：无交互 120 秒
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

    -- 启动主循环
    sys.taskInit(function()
        sys.wait(3000)  -- 等待系统稳定
        log.info("engine", "行为引擎启动")
        resetTime()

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
return engine
